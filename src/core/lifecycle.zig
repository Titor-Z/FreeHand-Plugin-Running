const std = @import("std");
const catalog_mod = @import("catalog.zig");
const effects_mod = @import("effects.zig");
const host_effects = @import("host_effects.zig");
const pricing = @import("pricing.zig");
const local_source = @import("local_source.zig");
const manifest_mod = @import("manifest.zig");
const version_mod = @import("version.zig");
const state_mod = @import("state.zig");
const builtin = @import("builtin");
const test_tmp = if (builtin.os.tag == .macos) "/private/tmp" else "/tmp";
const PermissionMode = state_mod.PermissionMode;

const CapabilityCatalog = catalog_mod.CapabilityCatalog;
const Effect = effects_mod.Effect;
const EffectScope = effects_mod.EffectScope;
const LocalSource = local_source.LocalSource;
const Manifest = manifest_mod.Manifest;
const PluginRecord = state_mod.PluginRecord;
const StateStore = state_mod.StateStore;
const Status = state_mod.Status;

/// 宿主适配钩子：真实挂载与撤销由 Electron/Python 适配层实现，测试可注入桩。
pub const HostHooks = struct {
    ctx: ?*anyopaque = null,
    activate_fn: ?*const fn (ctx: ?*anyopaque, record: *const PluginRecord, manifest: *const Manifest) anyerror!void = null,
    undo_fn: effects_mod.UndoFn = defaultUndo,

    /// 默认撤销为空操作，仅释放账本条目。
    fn defaultUndo(_: ?*anyopaque, _: Effect) void {}
};

/// 生命周期管理器：安装态唯一写入者，驱动状态机与可逆挂载。
pub const LifecycleManager = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    home: []const u8,
    plugins_root: []const u8,
    freehand_version: []const u8,
    catalog: CapabilityCatalog,
    store: StateStore,
    effects: EffectScope,
    source: LocalSource,
    hooks: HostHooks,
    /// 计价器发布目录（真实用户主目录下的 FreeHand）；为空时不写发布文件，便于测试隔离。
    publish_root: ?[]const u8,

    /// 打开运行目录并恢复能力目录与安装态仓储。
    pub fn init(allocator: std.mem.Allocator, io: std.Io, home: []const u8, freehand_version: []const u8) !LifecycleManager {
        var catalog = try CapabilityCatalog.init(allocator);
        errdefer catalog.deinit();

        const marketplace_dir = try std.fmt.allocPrint(allocator, "{s}/marketplace", .{home});
        defer allocator.free(marketplace_dir);
        var store = try StateStore.open(allocator, io, marketplace_dir, catalog.catalog_version);
        errdefer store.deinit();

        const plugins_root = try std.fmt.allocPrint(allocator, "{s}/plugins", .{home});
        errdefer allocator.free(plugins_root);
        try std.Io.Dir.cwd().createDirPath(io, plugins_root);

        return .{
            .allocator = allocator,
            .io = io,
            .home = try allocator.dupe(u8, home),
            .plugins_root = plugins_root,
            .freehand_version = try allocator.dupe(u8, freehand_version),
            .catalog = catalog,
            .store = store,
            .effects = EffectScope.init(allocator),
            .source = .{ .allocator = allocator, .io = io },
            .hooks = .{},
            .publish_root = null,
        };
    }

    /// 释放全部运行时资源。
    pub fn deinit(self: *LifecycleManager) void {
        self.effects.deinit();
        self.store.deinit();
        self.catalog.deinit();
        self.allocator.free(self.home);
        self.allocator.free(self.plugins_root);
        self.allocator.free(self.freehand_version);
        if (self.publish_root) |value| self.allocator.free(value);
    }

    /// 配置计价器发布目录；发布文件固定为该目录下的 pricing.json。
    pub fn setPublishRoot(self: *LifecycleManager, root: []const u8) !void {
        if (self.publish_root) |old| self.allocator.free(old);
        self.publish_root = null;
        self.publish_root = try self.allocator.dupe(u8, root);
    }

    /// 查询安装记录，供 API 返回状态。
    pub fn getRecord(self: *LifecycleManager, id: []const u8) ?*PluginRecord {
        return self.store.get(id);
    }

    /// 安装本地目录包：校验清单、兼容性、哈希后原子移入插件目录，默认处于未启用状态。
    pub fn installLocal(self: *LifecycleManager, source_dir: []const u8, explicit_grants: []const []const u8) !void {
        var peek = try self.peekManifest(source_dir);
        defer peek.deinit();
        if (self.store.get(peek.id) != null) return error.AlreadyInstalled;

        var manifest = try self.readAndValidateManifest(source_dir);
        defer manifest.deinit();

        const staged = try self.stagingDir(manifest.id);
        defer self.allocator.free(staged);
        const installed = try self.pluginDir(manifest.id);
        defer self.allocator.free(installed);
        try self.removeTreeIfExists(staged);
        errdefer self.removeTreeIfExists(staged) catch {};

        try self.source.copyInto(source_dir, staged);
        const digest = try self.source.directoryHash(staged);
        defer self.allocator.free(digest);
        if (manifest.files_sha256) |expected| {
            if (!std.mem.eql(u8, expected, digest)) return error.ChecksumMismatch;
        }
        if (self.store.get(manifest.id) != null) return error.AlreadyInstalled;
        try std.Io.Dir.renameAbsolute(staged, installed, self.io);

        var record = try PluginRecord.initOwned(
            self.allocator, manifest.id, manifest.version, source_dir, digest, false, .installed,
        );
        errdefer record.deinit();
        try self.resolvePermissions(&record, &manifest, explicit_grants);
        try self.store.put(record);
        try self.store.save();
    }

    /// 启用插件：复核兼容性与授予清单，按“宿主半先、界面半后”挂载并登记可逆 effect。
    pub fn enable(self: *LifecycleManager, id: []const u8, explicit_grants: []const []const u8) !void {
        const record = self.store.get(id) orelse return error.NotInstalled;
        if (record.status == .active) return;

        const dir = try self.pluginDir(id);
        defer self.allocator.free(dir);
        var manifest = self.readAndValidateManifest(dir) catch |err| {
            try record.setError(@errorName(err));
            record.status = .@"error";
            _ = try self.store.save();
            return err;
        };
        defer manifest.deinit();

        var compat = try self.catalog.evaluate(manifest.requires);
        defer compat.deinit();
        if (!compat.ok) {
            try record.setError("incompatible capabilities");
            record.status = .@"error";
            _ = try self.store.save();
            return error.Incompatible;
        }

        // 权限不足不再阻止启用，只限制对应行为；显式授予的能力直接设为总是允许。
        try self.resolvePermissions(record, &manifest, explicit_grants);
        record.enabled = true;
        record.status = .enabled;
        try self.store.save();
        try self.loadAndActivate(id);
    }

    /// 停用插件：逆序撤销全部 effect，保留文件、配置与授予清单。
    pub fn disable(self: *LifecycleManager, id: []const u8) !void {
        const record = self.store.get(id) orelse return error.NotInstalled;
        _ = self.effects.revokeAll(id, self.hooks.undo_fn, self.hooks.ctx);
        try self.revertHostEffects(id);
        record.enabled = false;
        record.status = .installed;
        try self.store.save();
    }

    /// 从本地目录更新插件：暂存并核验后原子切换，激活失败自动回滚上一版本。
    pub fn updateLocal(self: *LifecycleManager, id: []const u8, source_dir: []const u8, explicit_grants: []const []const u8) !void {
        const record = self.store.get(id) orelse return error.NotInstalled;
        var manifest = try self.readAndValidateManifest(source_dir);
        defer manifest.deinit();
        if (!std.mem.eql(u8, manifest.id, id)) return error.IdMismatch;

        var old_record = try record.clone(self.allocator);
        var old_transferred = false;
        defer if (!old_transferred) old_record.deinit();
        const was_enabled = record.enabled;

        // 先保持旧版本完整，避免失败时无法恢复。
        _ = self.effects.revokeAll(id, self.hooks.undo_fn, self.hooks.ctx);
        try self.revertHostEffects(id);

        const staged = try self.stagingDir(id);
        defer self.allocator.free(staged);
        const installed = try self.pluginDir(id);
        defer self.allocator.free(installed);
        const backup = try std.fmt.allocPrint(self.allocator, "{s}.previous", .{installed});
        defer self.allocator.free(backup);

        try self.removeTreeIfExists(staged);
        errdefer self.removeTreeIfExists(staged) catch {};
        try self.source.copyInto(source_dir, staged);
        const digest = try self.source.directoryHash(staged);
        defer self.allocator.free(digest);

        try self.removeTreeIfExists(backup);
        try std.Io.Dir.renameAbsolute(installed, backup, self.io);

        // 切换失败时把旧目录放回原位。
        std.Io.Dir.renameAbsolute(staged, installed, self.io) catch |err| {
            std.Io.Dir.renameAbsolute(backup, installed, self.io) catch {};
            return err;
        };

        record.version = try self.dupeReplace(record.version, manifest.version);
        record.source_path = try self.dupeReplace(record.source_path, source_dir);
        record.sha256 = try self.dupeReplace(record.sha256, digest);
        record.previous_version = try self.dupeOptionalReplace(record.previous_version, old_record.version);
        try self.resolvePermissions(record, &manifest, explicit_grants);
        record.enabled = was_enabled;
        record.status = .installed;
        try self.store.save();

        if (!was_enabled) return;
        self.loadAndActivate(id) catch |err| {
            // 新版本失败：恢复旧目录与旧记录，并重新激活旧版本。
            _ = self.effects.revokeAll(id, self.hooks.undo_fn, self.hooks.ctx);
            try self.removeTreeIfExists(installed);
            try std.Io.Dir.renameAbsolute(backup, installed, self.io);
            old_transferred = true;
            try self.store.put(old_record);
            try self.store.save();
            self.loadAndActivate(id) catch {};
            return err;
        };
    }

    /// 重新加载插件实现热替换：优先从记录的 source_path 重新复制并原子切换，源目录缺失时只重新激活已安装副本。
    pub fn reload(self: *LifecycleManager, id: []const u8) !void {
        const record = self.store.get(id) orelse return error.NotInstalled;
        var grants: std.ArrayList([]const u8) = .empty;
        defer {
            for (grants.items) |item| self.allocator.free(item);
            grants.deinit(self.allocator);
        }
        for (record.grants.items) |name| try grants.append(self.allocator, try self.allocator.dupe(u8, name));
        const source_exists = blk: {
            const stat = std.Io.Dir.cwd().statFile(self.io, record.source_path, .{}) catch break :blk false;
            break :blk stat.kind == .directory;
        };
        if (source_exists) {
            const source_path = try self.allocator.dupe(u8, record.source_path);
            defer self.allocator.free(source_path);
            try self.updateLocal(id, source_path, grants.items);
            return;
        }
        _ = self.effects.revokeAll(id, self.hooks.undo_fn, self.hooks.ctx);
        try self.revertHostEffects(id);
        const fresh = self.store.get(id) orelse return error.NotInstalled;
        fresh.status = .installed;
        try self.store.save();
        if (fresh.enabled) try self.loadAndActivate(id);
    }

    /// 卸载插件：先撤销挂载，再删除插件目录、安装记录与命名空间配置。
    pub fn uninstall(self: *LifecycleManager, id: []const u8) !void {
        if (self.store.get(id) == null) return error.NotInstalled;
        _ = self.effects.revokeAll(id, self.hooks.undo_fn, self.hooks.ctx);
        try self.revertHostEffects(id);

        const installed = try self.pluginDir(id);
        defer self.allocator.free(installed);
        const backup = try std.fmt.allocPrint(self.allocator, "{s}.previous", .{installed});
        defer self.allocator.free(backup);
        try self.removeTreeIfExists(installed);
        try self.removeTreeIfExists(backup);

        var removed = self.store.remove(id) orelse return error.NotInstalled;
        removed.deinit();
        try self.store.save();
    }

    /// 启动时恢复所有启用态插件，返回成功激活的数量。
    pub fn restore(self: *LifecycleManager) !usize {
        var ids: std.ArrayList([]const u8) = .empty;
        defer {
            for (ids.items) |item| self.allocator.free(item);
            ids.deinit(self.allocator);
        }
        var it = self.store.records.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.enabled) try ids.append(self.allocator, try self.allocator.dupe(u8, idOf(entry.value_ptr)));
        }
        var active: usize = 0;
        for (ids.items) |id| {
            self.loadAndActivate(id) catch continue;
            active += 1;
        }
        return active;
    }

    /// 加载并激活指定插件，任何一步失败都进入 error 状态且不遗留 effect。
    fn loadAndActivate(self: *LifecycleManager, id: []const u8) !void {
        const record = self.store.get(id) orelse return error.NotInstalled;
        const dir = try self.pluginDir(id);
        defer self.allocator.free(dir);

        const actual = try self.source.directoryHash(dir);
        defer self.allocator.free(actual);
        if (!std.mem.eql(u8, actual, record.sha256)) {
            try self.fail(id, "integrity: installed files changed");
            return error.IntegrityError;
        }

        var manifest = self.readAndValidateManifest(dir) catch |err| {
            try self.fail(id, @errorName(err));
            return err;
        };
        defer manifest.deinit();

        var compat = try self.catalog.evaluate(manifest.requires);
        defer compat.deinit();
        if (!compat.ok) {
            try self.fail(id, "incompatible capabilities");
            return error.Incompatible;
        }
        try self.resolvePermissions(record, &manifest, &.{});
        self.syncSkills(record.id, dir);   // 随包 skill 同步到 ~/.freehand/skills/（不覆盖用户同名 skill）

        // 宿主半先启动，界面半后挂载；撤销时逆序即界面先、宿主后。
        if (manifest.host_entry) |entry| {
            self.syncHostEffects(record, &manifest, dir) catch |err| {
                try self.fail(id, @errorName(err));
                return err;
            };
            try self.effects.register(id, "host.entry", entry);
        }
        if (manifest.ui_entry) |entry| try self.effects.register(id, "ui.entry", entry);

        record.status = .loaded;
        if (self.hooks.activate_fn) |activate| {
            activate(self.hooks.ctx, record, &manifest) catch |err| {
                _ = self.effects.revokeAll(id, self.hooks.undo_fn, self.hooks.ctx);
                try self.fail(id, @errorName(err));
                return err;
            };
        }
        record.status = .active;
        try record.setError(null);
        try self.store.save();
    }

    /// 设置单个权限模式：插件保持启用，只同步受该能力控制的行为；非法能力拒绝修改。
    pub fn setPermission(self: *LifecycleManager, id: []const u8, capability: []const u8, mode: PermissionMode) !void {
        const record = self.store.get(id) orelse return error.NotInstalled;
        const dir = try self.pluginDir(id);
        defer self.allocator.free(dir);
        var manifest = try self.source.readManifest(dir);
        defer manifest.deinit();
        if (!manifest.requires.contains(capability)) return error.CapabilityNotDeclared;

        try record.setMode(capability, mode);
        try self.resolvePermissions(record, &manifest, &.{});
        if (record.enabled and (record.status == .active or record.status == .loaded)) {
            try self.syncHostEffects(record, &manifest, dir);
        }
        try self.store.save();
    }

    /// 解析插件权限模式与有效授予清单：保留用户选择，未配置时按目录默认与旧授予推导。
    fn resolvePermissions(self: *LifecycleManager, record: *PluginRecord, manifest: *const Manifest, explicit_allows: []const []const u8) !void {
        var allowed: std.ArrayList([]const u8) = .empty;
        defer {
            for (allowed.items) |item| self.allocator.free(item);
            allowed.deinit(self.allocator);
        }
        var it = manifest.requires.iterator();
        while (it.next()) |entry| {
            const name = entry.key_ptr.*;
            const explicit = contains(explicit_allows, name);
            const mode = if (explicit) PermissionMode.allow
                else record.modeOf(name) orelse self.defaultPermissionMode(name, record.grants.items);
            try record.setMode(name, mode);
            if (mode == .allow) try allowed.append(self.allocator, try self.allocator.dupe(u8, name));
        }
        try record.setGrants(allowed.items);
    }

    /// 计算未显式配置时的权限默认模式：默认能力总是允许，敏感能力优先提示或沿用旧授予。
    fn defaultPermissionMode(self: *LifecycleManager, capability: []const u8, legacy_grants: []const []const u8) PermissionMode {
        const entry = self.catalog.find(capability) orelse return .ask;
        if (entry.default_granted) return .allow;
        if (contains(legacy_grants, capability)) return .allow;
        return if (entry.requires_consent) .ask else .allow;
    }

    /// 按当前授予同步声明式宿主效果：允许时应用，关闭或提示时撤销回原值，插件本身保持运行。
    fn syncHostEffects(self: *LifecycleManager, record: *const PluginRecord, manifest: *const Manifest, dir: []const u8) !void {
        if (isPricingProtocol(manifest.host_protocol)) {
            try self.syncPricingBridge(record, manifest.id);
            return;
        }
        const entry = manifest.host_entry orelse return;
        if (!host_effects.isEffectsProtocol(manifest.host_protocol)) return;
        if (contains(record.grants.items, "config.bridge.pricing")) {
            try host_effects.apply(self.allocator, self.io, self.home, dir, record.id, entry, record.grants.items);
        } else {
            try host_effects.revert(self.allocator, self.io, self.home, record.id);
        }
    }

    /// 同步计价器发布文件：插件启用且计费权限为总是允许时按自有数据发布，否则移除。
    fn syncPricingBridge(self: *LifecycleManager, record: *const PluginRecord, plugin_id: []const u8) !void {
        const root = self.publish_root orelse return;
        const publish_path = try std.fmt.allocPrint(self.allocator, "{s}/pricing.json", .{root});
        defer self.allocator.free(publish_path);
        if (!record.enabled or !contains(record.grants.items, "config.bridge.pricing")) {
            pricing.removePublished(self.io, publish_path);
            return;
        }
        const store_path = try self.pricingDataPath(plugin_id);
        defer self.allocator.free(store_path);
        try pricing.publishTo(self.allocator, self.io, store_path, publish_path);
    }

    /// 计价器插件数据文件路径：`<home>/marketplace/data/<plugin-id>.json`。
    pub fn pricingDataPath(self: *LifecycleManager, plugin_id: []const u8) ![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}/marketplace/data/{s}.json", .{ self.home, plugin_id });
    }

    /// 供 sidecar 在计价数据变更后刷新发布文件；插件未启用或无权限时移除发布。
    pub fn refreshPricing(self: *LifecycleManager, plugin_id: []const u8) !void {
        const record = self.store.get(plugin_id) orelse return error.NotInstalled;
        try self.syncPricingBridge(record, plugin_id);
    }

    /// 定时任务：为全部启用中的计价器插件按当前时刻重新发布生效价（峰谷/日历边界到点切换）。
    pub fn republishPricing(self: *LifecycleManager) void {
        if (self.publish_root == null) return;
        var it = self.store.records.iterator();
        while (it.next()) |entry| {
            const record = entry.value_ptr;
            if (!record.enabled) continue;
            const dir = self.pluginDir(record.id) catch continue;
            defer self.allocator.free(dir);
            var manifest = self.source.readManifest(dir) catch continue;
            defer manifest.deinit();
            if (!isPricingProtocol(manifest.host_protocol)) continue;
            self.syncPricingBridge(record, record.id) catch continue;
        }
    }

    /// 移除当前计价器发布文件（仅当发布目录已配置）。
    fn removePricingPublish(self: *LifecycleManager) void {
        const root = self.publish_root orelse return;
        const publish_path = std.fmt.allocPrint(self.allocator, "{s}/pricing.json", .{root}) catch return;
        defer self.allocator.free(publish_path);
        pricing.removePublished(self.io, publish_path);
    }

    /// 将插件标记为 error 并保存，避免故障扩散。
    fn fail(self: *LifecycleManager, id: []const u8, message: []const u8) !void {
        const record = self.store.get(id) orelse return;
        _ = self.effects.revokeAll(id, self.hooks.undo_fn, self.hooks.ctx);
        self.removePricingPublish();
        host_effects.revert(self.allocator, self.io, self.home, id) catch {};
        try record.setError(message);
        record.status = .@"error";
        try self.store.save();
    }

    /// 撤销插件声明的宿主半效果；无备份文件时为空操作。
    fn revertHostEffects(self: *LifecycleManager, id: []const u8) !void {
        const dir = try self.pluginDir(id);
        defer self.allocator.free(dir);
        const installed = self.source.readManifest(dir) catch null;
        if (installed) |manifest_value| {
            var manifest = manifest_value;
            defer manifest.deinit();
            if (isPricingProtocol(manifest.host_protocol)) self.removePricingPublish();
        }
        self.revertSkills(id);
        return host_effects.revert(self.allocator, self.io, self.home, id);
    }

    /// 同步插件随包的 `skills/<name>/` 到 `<home>/skills/<name>/`：目标不存在或属于本插件时覆盖复制，
    /// 目标已存在且属于用户自己的同名 skill 时跳过（不覆盖用户 skill）。
    fn syncSkills(self: *LifecycleManager, plugin_id: []const u8, plugin_dir: []const u8) void {
        const src_root = std.fmt.allocPrint(self.allocator, "{s}/skills", .{plugin_dir}) catch return;
        defer self.allocator.free(src_root);
        var src = std.Io.Dir.cwd().openDir(self.io, src_root, .{ .iterate = true }) catch return;
        defer src.close(self.io);
        var it = src.iterate();
        while (it.next(self.io) catch null) |entry| {
            if (entry.kind != .directory) continue;
            if (entry.name.len == 0 or entry.name[0] == '.') continue;
            const src_path = std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ src_root, entry.name }) catch continue;
            defer self.allocator.free(src_path);
            const dst_path = std.fmt.allocPrint(self.allocator, "{s}/skills/{s}", .{ self.home, entry.name }) catch continue;
            defer self.allocator.free(dst_path);
            const owned = self.skillOwnedBy(dst_path, plugin_id);
            if (!owned and skillDirExists(self.io, dst_path)) continue;   // 用户自己的同名 skill 不覆盖
            if (owned) std.Io.Dir.cwd().deleteTree(self.io, dst_path) catch continue;
            self.copySkillTree(src_path, dst_path, 0) catch continue;
            const marker = std.fmt.allocPrint(self.allocator, "{s}/.freehand-plugin", .{dst_path}) catch continue;
            defer self.allocator.free(marker);
            std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = marker, .data = plugin_id }) catch continue;
        }
    }

    /// 移除由该插件同步的 skill：按 `.freehand-plugin` 标记匹配，不清除用户自己的 skill。
    fn revertSkills(self: *LifecycleManager, plugin_id: []const u8) void {
        const root = std.fmt.allocPrint(self.allocator, "{s}/skills", .{self.home}) catch return;
        defer self.allocator.free(root);
        var dir = std.Io.Dir.cwd().openDir(self.io, root, .{ .iterate = true }) catch return;
        defer dir.close(self.io);
        var it = dir.iterate();
        while (it.next(self.io) catch null) |entry| {
            if (entry.kind != .directory) continue;
            const path = std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ root, entry.name }) catch continue;
            defer self.allocator.free(path);
            if (self.skillOwnedBy(path, plugin_id)) std.Io.Dir.cwd().deleteTree(self.io, path) catch {};
        }
    }

    /// 判断 skill 目录是否由指定插件同步：读取 `.freehand-plugin` 标记并与插件 id 比对。
    fn skillOwnedBy(self: *LifecycleManager, path: []const u8, plugin_id: []const u8) bool {
        const marker = std.fmt.allocPrint(self.allocator, "{s}/.freehand-plugin", .{path}) catch return false;
        defer self.allocator.free(marker);
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, marker, self.allocator, .limited(256)) catch return false;
        defer self.allocator.free(bytes);
        return std.mem.eql(u8, bytes, plugin_id);
    }

    /// 递归复制 skill 目录（最多 3 层），用于把随包 skill 同步到用户目录。
    fn copySkillTree(self: *LifecycleManager, src: []const u8, dst: []const u8, depth: usize) !void {
        if (depth > 3) return;
        try std.Io.Dir.cwd().createDirPath(self.io, dst);
        var dir = std.Io.Dir.cwd().openDir(self.io, src, .{ .iterate = true }) catch return;
        defer dir.close(self.io);
        var it = dir.iterate();
        while (try it.next(self.io)) |entry| {
            if (entry.name.len == 0 or entry.name[0] == '.') continue;
            const from = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ src, entry.name });
            defer self.allocator.free(from);
            const to = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ dst, entry.name });
            defer self.allocator.free(to);
            switch (entry.kind) {
                .directory => try self.copySkillTree(from, to, depth + 1),
                .file => {
                    const data = std.Io.Dir.cwd().readFileAlloc(self.io, from, self.allocator, .limited(256 * 1024)) catch continue;
                    defer self.allocator.free(data);
                    try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = to, .data = data });
                },
                else => {},
            }
        }
    }

    /// 读取清单并校验宿主版本兼容性与能力兼容性；返回的清单由调用方释放。
    fn readAndValidateManifest(self: *LifecycleManager, source_dir: []const u8) !Manifest {
        var manifest = try self.source.readManifest(source_dir);
        errdefer manifest.deinit();
        if (!catalog_mod.versionSatisfies(self.freehand_version, manifest.engines_freehand)) return error.FreehandIncompatible;
        if (!catalog_mod.versionSatisfies(version_mod.plugin_running_version, manifest.engines_running)) return error.RuntimeIncompatible;
        var compat = try self.catalog.evaluate(manifest.requires);
        defer compat.deinit();
        if (!compat.ok) return error.Incompatible;
        return manifest;
    }

    /// 仅读取来源清单，用于重复安装前置判断。
    fn peekManifest(self: *LifecycleManager, source_dir: []const u8) !Manifest {
        return self.source.readManifest(source_dir);
    }

    /// 计算某插件安装目录路径，调用方释放。
    fn pluginDir(self: *LifecycleManager, id: []const u8) ![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ self.plugins_root, id });
    }

    /// 计算某插件暂存目录路径，调用方释放。
    fn stagingDir(self: *LifecycleManager, id: []const u8) ![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}/.staging-{s}", .{ self.plugins_root, id });
    }

    /// 存在则删除目录树，不存在不报错。
    fn removeTreeIfExists(self: *LifecycleManager, path: []const u8) !void {
        try std.Io.Dir.cwd().deleteTree(self.io, path);
    }

    /// 用新值替换记录中的自有字符串，旧值释放。
    fn dupeReplace(self: *LifecycleManager, old: []const u8, new: []const u8) ![]const u8 {
        const copy = try self.allocator.dupe(u8, new);
        self.allocator.free(old);
        return copy;
    }

    /// 用新值替换可选自有字符串，旧值释放。
    fn dupeOptionalReplace(self: *LifecycleManager, old: ?[]const u8, new: []const u8) !?[]const u8 {
        if (old) |value| self.allocator.free(value);
        return try self.allocator.dupe(u8, new);
    }
};

/// 判断字符串切片中是否包含目标值。
fn contains(items: []const []const u8, target: []const u8) bool {
    for (items) |item| {
        if (std.mem.eql(u8, item, target)) return true;
    }
    return false;
}

/// 读取记录 id，供迭代时使用。
fn idOf(record: *const PluginRecord) []const u8 {
    return record.id;
}

/// 测试用宿主钩子：按插件版本注入激活失败并记录调用次数。
const TestHook = struct {
    var fail_on_version: ?[]const u8 = null;
    var activations: usize = 0;

    fn activate(_: ?*anyopaque, record: *const PluginRecord, _: *const Manifest) anyerror!void {
        activations += 1;
        if (fail_on_version) |version| {
            if (std.mem.eql(u8, record.version, version)) return error.ActivationFailed;
        }
    }
};

const TestEnv = struct {
    allocator: std.mem.Allocator,
    /// 堆上持有 Threaded，避免结构体值拷贝导致 io.userdata 指针失效。
    threaded: *std.Io.Threaded,
    io: std.Io,
    root: []const u8,

    fn init(root: []const u8) !TestEnv {
        const allocator = std.testing.allocator;
        const threaded = try allocator.create(std.Io.Threaded);
        errdefer allocator.destroy(threaded);
        threaded.* = std.Io.Threaded.init(allocator, .{});
        errdefer threaded.deinit();
        const io = threaded.io();
        std.Io.Dir.cwd().deleteTree(io, root) catch {};
        return .{ .allocator = allocator, .threaded = threaded, .io = io, .root = root };
    }

    fn deinit(self: *TestEnv) void {
        std.Io.Dir.cwd().deleteTree(self.io, self.root) catch {};
        self.threaded.deinit();
        self.allocator.destroy(self.threaded);
    }
};

/// 在 root 下写入一个最小本地插件包，返回包目录路径（调用方释放）。
fn writePackage(
    allocator: std.mem.Allocator,
    io: std.Io,
    root: []const u8,
    name: []const u8,
    manifest_json: []const u8,
    script: []const u8,
) ![]u8 {
    const dir = try std.fmt.allocPrint(allocator, "{s}/{s}", .{ root, name });
    defer allocator.free(dir);
    const ui_dir = try std.fmt.allocPrint(allocator, "{s}/ui", .{dir});
    defer allocator.free(ui_dir);
    try std.Io.Dir.cwd().createDirPath(io, ui_dir);
    const manifest_path = try std.fmt.allocPrint(allocator, "{s}/manifest.json", .{dir});
    defer allocator.free(manifest_path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = manifest_path, .data = manifest_json });
    const script_path = try std.fmt.allocPrint(allocator, "{s}/index.js", .{ui_dir});
    defer allocator.free(script_path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = script_path, .data = script });
    return std.fmt.allocPrint(allocator, "{s}", .{dir});
}

/// 判断目录是否存在（用于 skill 同步判断是否为用户已有目录）。
fn skillDirExists(io: std.Io, path: []const u8) bool {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{}) catch return false;
    dir.close(io);
    return true;
}

test "生命周期：安装、启用、停用、卸载与 effect 逆序" {
    var env = try TestEnv.init(test_tmp ++ "/fh_life_cycle");
    defer env.deinit();
    TestHook.fail_on_version = null;
    TestHook.activations = 0;

    const pkg = try writePackage(env.allocator, env.io, env.root, "pkg-v1",
        \\{"id":"price-manager","version":"1.0.0","engines":{"freehand":">=0.2.0","catalog":"^1"},
        \\ "requires":{"ui.drawer":"^1.0.0"},"ui":{"entry":"ui/index.js"},"host":{"entry":"host/engine.wasm","protocol":"zig-rpc/1"}}
    , "v1");
    defer env.allocator.free(pkg);

    var manager = try LifecycleManager.init(env.allocator, env.io, env.root, "0.2.0");
    defer manager.deinit();
    manager.hooks.activate_fn = TestHook.activate;

    try manager.installLocal(pkg, &.{});
    const installed = manager.getRecord("price-manager").?;
    try std.testing.expectEqual(Status.installed, installed.status);
    try std.testing.expect(!installed.enabled);
    try std.testing.expectError(error.AlreadyInstalled, manager.installLocal(pkg, &.{}));

    try manager.enable("price-manager", &.{});
    const active = manager.getRecord("price-manager").?;
    try std.testing.expectEqual(Status.active, active.status);
    try std.testing.expect(active.enabled);
    try std.testing.expectEqual(@as(usize, 2), manager.effects.countFor("price-manager"));
    try std.testing.expectEqualStrings("host.entry", manager.effects.entries.items[0].kind);
    try std.testing.expectEqualStrings("ui.entry", manager.effects.entries.items[1].kind);

    try manager.disable("price-manager");
    try std.testing.expectEqual(Status.installed, manager.getRecord("price-manager").?.status);
    try std.testing.expectEqual(@as(usize, 0), manager.effects.countFor("price-manager"));

    try manager.uninstall("price-manager");
    try std.testing.expect(manager.getRecord("price-manager") == null);
    try std.testing.expectError(error.NotInstalled, manager.enable("price-manager", &.{}));
}

test "生命周期：权限不足不阻止启用，仅限制行为" {
    var env = try TestEnv.init(test_tmp ++ "/fh_life_consent");
    defer env.deinit();
    TestHook.fail_on_version = null;

    const pkg = try writePackage(env.allocator, env.io, env.root, "pkg-consent",
        \\{"id":"pricer","version":"1.0.0","engines":{"freehand":">=0.2.0"},
        \\ "requires":{"ui.drawer":"^1.0.0","config.bridge.pricing":"^1.0.0"},"ui":{"entry":"ui/index.js"}}
    , "consent");
    defer env.allocator.free(pkg);

    var manager = try LifecycleManager.init(env.allocator, env.io, env.root, "0.2.0");
    defer manager.deinit();

    try manager.installLocal(pkg, &.{});
    try manager.enable("pricer", &.{});
    const rec = manager.getRecord("pricer").?;
    try std.testing.expectEqual(Status.active, rec.status);
    try std.testing.expect(!contains(rec.grants.items, "config.bridge.pricing"));
    try std.testing.expectEqual(PermissionMode.ask, rec.modeOf("config.bridge.pricing").?);

    // 用户切换权限模式不改变插件运行状态，只改变有效授予。
    try manager.setPermission("pricer", "config.bridge.pricing", .allow);
    try std.testing.expectEqual(Status.active, rec.status);
    try std.testing.expect(contains(rec.grants.items, "config.bridge.pricing"));
    try manager.setPermission("pricer", "config.bridge.pricing", .deny);
    try std.testing.expectEqual(Status.active, rec.status);
    try std.testing.expect(!contains(rec.grants.items, "config.bridge.pricing"));
    try std.testing.expectError(error.CapabilityNotDeclared, manager.setPermission("pricer", "ui.command", .allow));
}

test "生命周期：不兼容能力与预留模型面能力在安装时拒绝" {
    var env = try TestEnv.init(test_tmp ++ "/fh_life_incompat");
    defer env.deinit();

    const pkg = try writePackage(env.allocator, env.io, env.root, "pkg-bad",
        \\{"id":"bad-plugin","version":"1.0.0","engines":{"freehand":">=0.2.0"},"requires":{"tool.register":"^1.0.0"}}
    , "bad");
    defer env.allocator.free(pkg);

    var manager = try LifecycleManager.init(env.allocator, env.io, env.root, "0.2.0");
    defer manager.deinit();
    try std.testing.expectError(error.Incompatible, manager.installLocal(pkg, &.{}));
    try std.testing.expect(manager.getRecord("bad-plugin") == null);
}

test "生命周期：更新激活失败自动回滚上一版本并恢复启用态" {
    var env = try TestEnv.init(test_tmp ++ "/fh_life_update");
    defer env.deinit();
    TestHook.fail_on_version = "2.0.0";
    defer TestHook.fail_on_version = null;

    const pkg_v1 = try writePackage(env.allocator, env.io, env.root, "pkg-v1",
        \\{"id":"font-picker","version":"1.0.0","engines":{"freehand":">=0.2.0"},"requires":{"ui.settings":"^1.0.0"},"ui":{"entry":"ui/index.js"}}
    , "v1");
    defer env.allocator.free(pkg_v1);
    const pkg_v2 = try writePackage(env.allocator, env.io, env.root, "pkg-v2",
        \\{"id":"font-picker","version":"2.0.0","engines":{"freehand":">=0.2.0"},"requires":{"ui.settings":"^1.0.0"},"ui":{"entry":"ui/index.js"}}
    , "v2");
    defer env.allocator.free(pkg_v2);

    var manager = try LifecycleManager.init(env.allocator, env.io, env.root, "0.2.0");
    defer manager.deinit();
    manager.hooks.activate_fn = TestHook.activate;

    try manager.installLocal(pkg_v1, &.{});
    try manager.enable("font-picker", &.{});
    try std.testing.expectEqual(Status.active, manager.getRecord("font-picker").?.status);

    try std.testing.expectError(error.ActivationFailed, manager.updateLocal("font-picker", pkg_v2, &.{}));
    const rolled = manager.getRecord("font-picker").?;
    try std.testing.expectEqualStrings("1.0.0", rolled.version);
    try std.testing.expectEqual(Status.active, rolled.status);
    try std.testing.expect(rolled.enabled);
    try std.testing.expectEqual(@as(usize, 1), manager.effects.countFor("font-picker"));

    // 成功更新到 2.0.0 后旧版本保留在 .previous，校验摘要与新目录一致。
    TestHook.fail_on_version = null;
    try manager.updateLocal("font-picker", pkg_v2, &.{});
    const upgraded = manager.getRecord("font-picker").?;
    try std.testing.expectEqualStrings("2.0.0", upgraded.version);
    try std.testing.expectEqualStrings("1.0.0", upgraded.previous_version.?);
    try std.testing.expectEqual(Status.active, upgraded.status);
}

test "生命周期：安装目录被篡改后拒绝激活并进入 error" {
    var env = try TestEnv.init(test_tmp ++ "/fh_life_integrity");
    defer env.deinit();
    TestHook.fail_on_version = null;

    const pkg = try writePackage(env.allocator, env.io, env.root, "pkg-v1",
        \\{"id":"tamper-plugin","version":"1.0.0","engines":{"freehand":">=0.2.0"},"requires":{"ui.drawer":"^1.0.0"},"ui":{"entry":"ui/index.js"}}
    , "clean");
    defer env.allocator.free(pkg);

    var manager = try LifecycleManager.init(env.allocator, env.io, env.root, "0.2.0");
    defer manager.deinit();

    try manager.installLocal(pkg, &.{});
    const script_path = try std.fmt.allocPrint(env.allocator, "{s}/plugins/tamper-plugin/ui/index.js", .{env.root});
    defer env.allocator.free(script_path);
    try std.Io.Dir.cwd().writeFile(env.io, .{ .sub_path = script_path, .data = "tampered" });

    try std.testing.expectError(error.IntegrityError, manager.enable("tamper-plugin", &.{}));
    const rec = manager.getRecord("tamper-plugin").?;
    try std.testing.expectEqual(Status.@"error", rec.status);
    try std.testing.expectEqual(@as(usize, 0), manager.effects.countFor("tamper-plugin"));
}

test "不变量：默认能力插件启停不改变会话模型面文件" {
    var env = try TestEnv.init(test_tmp ++ "/fh_life_invariant");
    defer env.deinit();
    TestHook.fail_on_version = null;

    const session_dir = try std.fmt.allocPrint(env.allocator, "{s}/session", .{env.root});
    defer env.allocator.free(session_dir);
    try std.Io.Dir.cwd().createDirPath(env.io, session_dir);
    const protected = [_][]const u8{ "transcript.json", "prompt.md", "tool_specs.json", "config.json" };
    for (protected) |name| {
        const path = try std.fmt.allocPrint(env.allocator, "{s}/{s}", .{ session_dir, name });
        defer env.allocator.free(path);
        try std.Io.Dir.cwd().writeFile(env.io, .{ .sub_path = path, .data = name });
    }

    var before: [4][]u8 = undefined;
    for (protected, 0..) |name, i| {
        const path = try std.fmt.allocPrint(env.allocator, "{s}/{s}", .{ session_dir, name });
        defer env.allocator.free(path);
        before[i] = try @import("hash.zig").sha256File(env.allocator, env.io, path);
    }
    defer for (before) |digest| env.allocator.free(digest);

    const pkg = try writePackage(env.allocator, env.io, env.root, "pkg-ui",
        \\{"id":"ui-only","version":"1.0.0","engines":{"freehand":">=0.2.0"},"requires":{"ui.drawer":"^1.0.0","i18n":"^1.0.0"},"ui":{"entry":"ui/index.js"}}
    , "ui");
    defer env.allocator.free(pkg);

    var manager = try LifecycleManager.init(env.allocator, env.io, env.root, "0.2.0");
    defer manager.deinit();
    try manager.installLocal(pkg, &.{});
    try manager.enable("ui-only", &.{});
    try manager.disable("ui-only");
    try manager.uninstall("ui-only");

    for (protected, 0..) |name, i| {
        const path = try std.fmt.allocPrint(env.allocator, "{s}/{s}", .{ session_dir, name });
        defer env.allocator.free(path);
        const after = try @import("hash.zig").sha256File(env.allocator, env.io, path);
        defer env.allocator.free(after);
        try std.testing.expectEqualStrings(before[i], after);
    }
}

test "生命周期：价格桥梁权限切换限制行为、重启保持、停用恢复原值" {
    var env = try TestEnv.init(test_tmp ++ "/fh_life_pricing");
    defer env.deinit();
    TestHook.fail_on_version = null;

    const global_path = try std.fmt.allocPrint(env.allocator, "{s}/config.json", .{env.root});
    defer env.allocator.free(global_path);
    const session_path = try std.fmt.allocPrint(env.allocator, "{s}/sessions/s1/config.json", .{env.root});
    defer env.allocator.free(session_path);
    const session_dir = try std.fmt.allocPrint(env.allocator, "{s}/sessions/s1", .{env.root});
    defer env.allocator.free(session_dir);
    try std.Io.Dir.cwd().createDirPath(env.io, session_dir);
    try std.Io.Dir.cwd().writeFile(env.io, .{ .sub_path = global_path,
        .data = "{\"web_theme\":\"dark\",\"model\":\"deepseek-flash\"}" });
    try std.Io.Dir.cwd().writeFile(env.io, .{ .sub_path = session_path,
        .data = "{\"model\":\"deepseek-flash\",\"pricing_per_token\":{\"input\":0.5}}" });

    const pkg = try writePackage(env.allocator, env.io, env.root, "pkg-bridge",
        \\{"id":"price-manager","version":"1.0.0","engines":{"freehand":">=0.2.0","catalog":"^1"},
        \\ "requires":{"ui.drawer":"^1.0.0","config.bridge.pricing":"^1.0.0"},"ui":{"entry":"ui/index.js"},
        \\ "host":{"entry":"host/effects.json","protocol":"freehand-effects/1"}}
    , "price");
    defer env.allocator.free(pkg);
    const host_dir = try std.fmt.allocPrint(env.allocator, "{s}/host", .{pkg});
    defer env.allocator.free(host_dir);
    try std.Io.Dir.cwd().createDirPath(env.io, host_dir);
    const plan_path = try std.fmt.allocPrint(env.allocator, "{s}/effects.json", .{host_dir});
    defer env.allocator.free(plan_path);
    try std.Io.Dir.cwd().writeFile(env.io, .{ .sub_path = plan_path,
        .data =
        \\{"protocol":"freehand-effects/1","effects":[{"capability":"config.bridge.pricing",
        \\ "key":"pricing_per_token","value":{"input":0.000001,"cached_input":0.0000001,"output":0.000004}}]}
        ,
    });
    const backup_path = try std.fmt.allocPrint(env.allocator, "{s}/marketplace/effects/price-manager.json", .{env.root});
    defer env.allocator.free(backup_path);

    {
        var manager = try LifecycleManager.init(env.allocator, env.io, env.root, "0.2.0");
        defer manager.deinit();
        try manager.installLocal(pkg, &.{});
        // 未授权时插件照常启用，但定价桥梁不生效。
        try manager.enable("price-manager", &.{});
        try std.testing.expectEqual(Status.active, manager.getRecord("price-manager").?.status);
        var global = try std.Io.Dir.cwd().readFileAlloc(env.io, global_path, env.allocator, .unlimited);
        try std.testing.expect(std.mem.indexOf(u8, global, "pricing_per_token") == null);
        env.allocator.free(global);
        try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().statFile(env.io, backup_path, .{}));

        // 切换为总是允许：写入桥梁且插件保持运行。
        try manager.setPermission("price-manager", "config.bridge.pricing", .allow);
        try std.testing.expectEqual(Status.active, manager.getRecord("price-manager").?.status);
        global = try std.Io.Dir.cwd().readFileAlloc(env.io, global_path, env.allocator, .unlimited);
        defer env.allocator.free(global);
        try std.testing.expect(std.mem.indexOf(u8, global, "pricing_per_token") != null);
        try std.testing.expect(std.mem.indexOf(u8, global, "0.000004") != null);
        var session = try std.Io.Dir.cwd().readFileAlloc(env.io, session_path, env.allocator, .unlimited);
        defer env.allocator.free(session);
        try std.testing.expect(std.mem.indexOf(u8, session, "0.000004") != null);
        try std.testing.expect(std.mem.indexOf(u8, session, "0.5") == null);

        // 切换为使用时提示：撤销桥梁，插件仍为启用态。
        try manager.setPermission("price-manager", "config.bridge.pricing", .ask);
        try std.testing.expectEqual(Status.active, manager.getRecord("price-manager").?.status);
        env.allocator.free(session);
        session = try std.Io.Dir.cwd().readFileAlloc(env.io, session_path, env.allocator, .unlimited);
        try std.testing.expect(std.mem.indexOf(u8, session, "0.5") != null);
        try manager.setPermission("price-manager", "config.bridge.pricing", .allow);
    }

    // 重启后恢复启用态插件与模式，备份仍保留最初原值；关闭权限后恢复原值但插件不停用。
    {
        var manager = try LifecycleManager.init(env.allocator, env.io, env.root, "0.2.0");
        defer manager.deinit();
        try std.testing.expectEqual(@as(usize, 1), try manager.restore());
        try std.testing.expectEqual(Status.active, manager.getRecord("price-manager").?.status);
        try std.testing.expectEqual(PermissionMode.allow, manager.getRecord("price-manager").?.modeOf("config.bridge.pricing").?);
        var global = try std.Io.Dir.cwd().readFileAlloc(env.io, global_path, env.allocator, .unlimited);
        try std.testing.expect(std.mem.indexOf(u8, global, "pricing_per_token") != null);
        env.allocator.free(global);

        try manager.setPermission("price-manager", "config.bridge.pricing", .deny);
        try std.testing.expectEqual(Status.active, manager.getRecord("price-manager").?.status);
        global = try std.Io.Dir.cwd().readFileAlloc(env.io, global_path, env.allocator, .unlimited);
        defer env.allocator.free(global);
        try std.testing.expect(std.mem.indexOf(u8, global, "pricing_per_token") == null);
        try std.testing.expect(std.mem.indexOf(u8, global, "\"web_theme\": \"dark\"") != null);
        const session = try std.Io.Dir.cwd().readFileAlloc(env.io, session_path, env.allocator, .unlimited);
        defer env.allocator.free(session);
        try std.testing.expect(std.mem.indexOf(u8, session, "0.5") != null);
        try std.testing.expectError(error.FileNotFound, std.Io.Dir.cwd().statFile(env.io, backup_path, .{}));

        try manager.disable("price-manager");
        try std.testing.expectEqual(Status.installed, manager.getRecord("price-manager").?.status);
    }
}

/// 判断宿主半协议是否为计价器发布协议。
fn isPricingProtocol(protocol: ?[]const u8) bool {
    const value = protocol orelse return false;
    return std.mem.eql(u8, value, "freehand-pricing/1");
}
