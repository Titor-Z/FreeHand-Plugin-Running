const std = @import("std");
const builtin = @import("builtin");
const test_tmp = if (builtin.os.tag == .macos) "/private/tmp" else "/tmp";
const hash = @import("hash.zig");

/// 插件在运行生命周期中的状态。
pub const Status = enum {
    installed,
    enabled,
    loaded,
    active,
    @"error",

    /// 转换为 state.json 中使用的稳定字符串。
    pub fn asText(self: Status) []const u8 {
        return switch (self) {
            .installed => "installed",
            .enabled => "enabled",
            .loaded => "loaded",
            .active => "active",
            .@"error" => "error",
        };
    }

    /// 从 state.json 的字符串解析状态，未知值报 InvalidStatus。
    pub fn fromText(text: []const u8) !Status {
        if (std.mem.eql(u8, text, "installed")) return .installed;
        if (std.mem.eql(u8, text, "enabled")) return .enabled;
        if (std.mem.eql(u8, text, "loaded")) return .loaded;
        if (std.mem.eql(u8, text, "active")) return .active;
        if (std.mem.eql(u8, text, "error")) return .@"error";
        return error.InvalidStatus;
    }
};

/// 单个权限的用户配置模式：关闭、使用时提示、总是允许。
pub const PermissionMode = enum {
    deny,
    ask,
    allow,

    /// 转换为 state.json 与界面使用的稳定字符串。
    pub fn asText(self: PermissionMode) []const u8 {
        return switch (self) {
            .deny => "deny",
            .ask => "ask",
            .allow => "allow",
        };
    }

    /// 从字符串解析权限模式，未知值返回 InvalidPermissionMode。
    pub fn fromText(text: []const u8) !PermissionMode {
        if (std.mem.eql(u8, text, "deny")) return .deny;
        if (std.mem.eql(u8, text, "ask")) return .ask;
        if (std.mem.eql(u8, text, "allow")) return .allow;
        return error.InvalidPermissionMode;
    }
};

/// 单条插件安装记录，字段与 docs/CONTRACTS.md 的 state.json 对齐。
pub const PluginRecord = struct {
    allocator: std.mem.Allocator,
    id: []const u8,
    version: []const u8,
    source_path: []const u8,
    sha256: []const u8,
    enabled: bool,
    grants: std.ArrayList([]const u8),
    modes: std.StringHashMap(PermissionMode),
    status: Status,
    previous_version: ?[]const u8,
    last_error: ?[]const u8,

    /// 从外部字符串构造一条完全自有的安装记录。
    pub fn initOwned(
        allocator: std.mem.Allocator,
        id: []const u8,
        version: []const u8,
        source_path: []const u8,
        sha256: []const u8,
        enabled: bool,
        status: Status,
    ) !PluginRecord {
        return .{
            .allocator = allocator,
            .id = try allocator.dupe(u8, id),
            .version = try allocator.dupe(u8, version),
            .source_path = try allocator.dupe(u8, source_path),
            .sha256 = try allocator.dupe(u8, sha256),
            .enabled = enabled,
            .grants = .empty,
            .modes = std.StringHashMap(PermissionMode).init(allocator),
            .status = status,
            .previous_version = null,
            .last_error = null,
        };
    }

    /// 复制构造，用于替换旧记录前保留独立副本。
    pub fn clone(self: *const PluginRecord, allocator: std.mem.Allocator) !PluginRecord {
        var grants: std.ArrayList([]const u8) = .empty;
        errdefer {
            for (grants.items) |item| allocator.free(item);
            grants.deinit(allocator);
        }
        for (self.grants.items) |item| try grants.append(allocator, try allocator.dupe(u8, item));
        var modes = std.StringHashMap(PermissionMode).init(allocator);
        var mode_it = self.modes.iterator();
        while (mode_it.next()) |entry| {
            try modes.put(try allocator.dupe(u8, entry.key_ptr.*), entry.value_ptr.*);
        }
        return .{
            .allocator = allocator,
            .id = try allocator.dupe(u8, self.id),
            .version = try allocator.dupe(u8, self.version),
            .source_path = try allocator.dupe(u8, self.source_path),
            .sha256 = try allocator.dupe(u8, self.sha256),
            .enabled = self.enabled,
            .grants = grants,
            .modes = modes,
            .status = self.status,
            .previous_version = if (self.previous_version) |v| try allocator.dupe(u8, v) else null,
            .last_error = if (self.last_error) |v| try allocator.dupe(u8, v) else null,
        };
    }

    /// 替换当前能力授予清单。
    pub fn setGrants(self: *PluginRecord, grants: []const []const u8) !void {
        for (self.grants.items) |item| self.allocator.free(item);
        self.grants.clearRetainingCapacity();
        for (grants) |item| try self.grants.append(self.allocator, try self.allocator.dupe(u8, item));
    }

    /// 设置某个权限的用户模式；重复设置覆盖旧值。
    pub fn setMode(self: *PluginRecord, capability: []const u8, mode: PermissionMode) !void {
        if (self.modes.getPtr(capability)) |slot| {
            slot.* = mode;
            return;
        }
        try self.modes.put(try self.allocator.dupe(u8, capability), mode);
    }

    /// 读取某个权限的用户模式；未配置时返回 null。
    pub fn modeOf(self: *const PluginRecord, capability: []const u8) ?PermissionMode {
        return self.modes.get(capability);
    }

    /// 设置最近一次错误摘要。
    pub fn setError(self: *PluginRecord, message: ?[]const u8) !void {
        if (self.last_error) |old| self.allocator.free(old);
        self.last_error = if (message) |text| try self.allocator.dupe(u8, text) else null;
    }

    /// 释放记录持有的全部动态内存。
    pub fn deinit(self: *PluginRecord) void {
        self.allocator.free(self.id);
        self.allocator.free(self.version);
        self.allocator.free(self.source_path);
        self.allocator.free(self.sha256);
        for (self.grants.items) |item| self.allocator.free(item);
        self.grants.deinit(self.allocator);
        var mode_it = self.modes.iterator();
        while (mode_it.next()) |entry| self.allocator.free(entry.key_ptr.*);
        self.modes.deinit();
        if (self.previous_version) |v| self.allocator.free(v);
        if (self.last_error) |v| self.allocator.free(v);
    }
};

/// 安装态仓储：唯一的 state.json 写入者，使用乐观锁与原子写。
pub const StateStore = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    root_dir: []const u8,
    state_path: []const u8,
    catalog_version: []const u8,
    records: std.StringHashMap(PluginRecord),
    lock_hash: []const u8,

    /// 打开或初始化 marketplace 目录，并读取现有 state.json。
    pub fn open(allocator: std.mem.Allocator, io: std.Io, root_dir: []const u8, catalog_version: []const u8) !StateStore {
        try std.Io.Dir.cwd().createDirPath(io, root_dir);
        const state_path = try std.fmt.allocPrint(allocator, "{s}/state.json", .{root_dir});
        errdefer allocator.free(state_path);

        var store = StateStore{
            .allocator = allocator,
            .io = io,
            .root_dir = try allocator.dupe(u8, root_dir),
            .state_path = state_path,
            .catalog_version = try allocator.dupe(u8, catalog_version),
            .records = std.StringHashMap(PluginRecord).init(allocator),
            .lock_hash = undefined,
        };
        errdefer store.deinit();

        const existing = std.Io.Dir.cwd().readFileAlloc(io, state_path, allocator, .unlimited) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
        if (existing) |bytes| {
            defer allocator.free(bytes);
            store.lock_hash = try hash.sha256Hex(allocator, bytes);
            try store.decode(bytes);
        } else {
            store.lock_hash = try hash.sha256Hex(allocator, "");
        }
        return store;
    }

    /// 释放仓储与全部安装记录。
    pub fn deinit(self: *StateStore) void {
        var it = self.records.iterator();
        while (it.next()) |entry| {
            entry.value_ptr.deinit();
            self.allocator.free(entry.key_ptr.*);
        }
        self.records.deinit();
        self.allocator.free(self.lock_hash);
        self.allocator.free(self.catalog_version);
        self.allocator.free(self.root_dir);
        self.allocator.free(self.state_path);
    }

    /// 查询一条安装记录。
    pub fn get(self: *StateStore, id: []const u8) ?*PluginRecord {
        return self.records.getPtr(id);
    }

    /// 插入或替换安装记录，旧记录随 key 一并释放。
    pub fn put(self: *StateStore, record: PluginRecord) !void {
        const key = try self.allocator.dupe(u8, record.id);
        errdefer self.allocator.free(key);
        if (self.records.fetchRemove(key)) |old| {
            self.allocator.free(old.key);
            var old_value = old.value;
            old_value.deinit();
        }
        try self.records.put(key, record);
    }

    /// 移除并返回一条安装记录，调用方负责释放。
    pub fn remove(self: *StateStore, id: []const u8) ?PluginRecord {
        const entry = self.records.fetchRemove(id) orelse return null;
        self.allocator.free(entry.key);
        return entry.value;
    }

    /// 校验乐观锁后原子落盘；文件被外部改动则拒绝保存。
    pub fn save(self: *StateStore) !void {
        const current = std.Io.Dir.cwd().readFileAlloc(self.io, self.state_path, self.allocator, .unlimited) catch |err| switch (err) {
            error.FileNotFound => "",
            else => return err,
        };
        defer if (current.len > 0) self.allocator.free(current);

        const disk_hash = try hash.sha256Hex(self.allocator, current);
        defer self.allocator.free(disk_hash);
        if (!std.mem.eql(u8, disk_hash, self.lock_hash)) return error.StateConflict;

        const bytes = try self.encode();
        defer self.allocator.free(bytes);
        const tmp_path = try std.fmt.allocPrint(self.allocator, "{s}.tmp", .{self.state_path});
        defer self.allocator.free(tmp_path);

        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = tmp_path, .data = bytes });
        errdefer std.Io.Dir.cwd().deleteFile(self.io, tmp_path) catch {};
        try std.Io.Dir.renameAbsolute(tmp_path, self.state_path, self.io);

        const new_hash = try hash.sha256Hex(self.allocator, bytes);
        self.allocator.free(self.lock_hash);
        self.lock_hash = new_hash;
    }

    /// 将全部安装记录序列化为 state.json 格式。
    fn encode(self: *const StateStore) ![]u8 {
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };

        try jw.beginObject();
        try jw.objectField("version");
        try jw.write(@as(u32, 1));
        try jw.objectField("catalog_version");
        try jw.write(self.catalog_version);
        try jw.objectField("installed");
        try jw.beginObject();

        var it = self.records.iterator();
        while (it.next()) |entry| {
            const rec = entry.value_ptr;
            try jw.objectField(rec.id);
            try jw.beginObject();
            try jw.objectField("version");
            try jw.write(rec.version);
            try jw.objectField("source_path");
            try jw.write(rec.source_path);
            try jw.objectField("sha256");
            try jw.write(rec.sha256);
            try jw.objectField("enabled");
            try jw.write(rec.enabled);
            try jw.objectField("grants");
            try jw.write(rec.grants.items);
            try jw.objectField("modes");
            try jw.beginObject();
            var mode_it = rec.modes.iterator();
            while (mode_it.next()) |mode_entry| {
                try jw.objectField(mode_entry.key_ptr.*);
                try jw.write(mode_entry.value_ptr.asText());
            }
            try jw.endObject();
            try jw.objectField("status");
            try jw.write(rec.status.asText());
            if (rec.previous_version) |v| {
                try jw.objectField("previous_version");
                try jw.write(v);
            }
            if (rec.last_error) |msg| {
                try jw.objectField("last_error");
                try jw.write(msg);
            }
            try jw.endObject();
        }
        try jw.endObject();
        try jw.endObject();
        return buffer.toOwnedSlice();
    }

    /// 从 state.json 字节恢复安装记录。
    fn decode(self: *StateStore, bytes: []const u8) !void {
        const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, bytes, .{});
        defer parsed.deinit();
        if (parsed.value != .object) return error.InvalidState;
        const root = parsed.value.object;
        const installed = root.get("installed") orelse return error.InvalidState;
        if (installed != .object) return error.InvalidState;

        var it = installed.object.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* != .object) return error.InvalidState;
            const obj = entry.value_ptr.*.object;
            const version = str(obj, "version") orelse return error.InvalidState;
            const source_path = str(obj, "source_path") orelse return error.InvalidState;
            const digest = str(obj, "sha256") orelse return error.InvalidState;
            const status_text = str(obj, "status") orelse return error.InvalidState;
            const enabled = obj.get("enabled") orelse return error.InvalidState;
            if (enabled != .bool) return error.InvalidState;

            var rec = PluginRecord{
                .allocator = self.allocator,
                .id = try self.allocator.dupe(u8, entry.key_ptr.*),
                .version = try self.allocator.dupe(u8, version),
                .source_path = try self.allocator.dupe(u8, source_path),
                .sha256 = try self.allocator.dupe(u8, digest),
                .enabled = enabled.bool,
                .grants = .empty,
                .modes = std.StringHashMap(PermissionMode).init(self.allocator),
                .status = try Status.fromText(status_text),
                .previous_version = if (str(obj, "previous_version")) |v| try self.allocator.dupe(u8, v) else null,
                .last_error = if (str(obj, "last_error")) |v| try self.allocator.dupe(u8, v) else null,
            };
            errdefer rec.deinit();

            if (obj.get("grants")) |grants_value| {
                if (grants_value == .array) {
                    for (grants_value.array.items) |item| {
                        if (item == .string) try rec.grants.append(self.allocator, try self.allocator.dupe(u8, item.string));
                    }
                }
            }
            if (obj.get("modes")) |modes_value| {
                if (modes_value == .object) {
                    var modes_it = modes_value.object.iterator();
                    while (modes_it.next()) |mode_entry| {
                        if (mode_entry.value_ptr.* == .string) {
                            const mode = try PermissionMode.fromText(mode_entry.value_ptr.*.string);
                            try rec.setMode(mode_entry.key_ptr.*, mode);
                        }
                    }
                }
            }
            try self.put(rec);
        }
    }
};

/// 从 JSON 对象读取字符串字段。
fn str(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .string => |text| text,
        else => null,
    };
}

test "安装态仓储支持原子读写、重载与乐观锁" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    const root = test_tmp ++ "/fh_state_test";
    defer std.Io.Dir.cwd().deleteTree(io, root) catch {};

    var store = try StateStore.open(allocator, io, root, "fh-cap:1");
    defer store.deinit();

    var rec = try PluginRecord.initOwned(
        allocator, "price-manager", "1.0.0", "/tmp/price-manager", "abcd", true, .active,
    );
    try rec.setGrants(&.{"ui.drawer"});
    try store.put(rec);
    try store.save();

    var reopened = try StateStore.open(allocator, io, root, "fh-cap:1");
    defer reopened.deinit();
    const loaded = reopened.get("price-manager").?;
    try std.testing.expectEqualStrings("1.0.0", loaded.version);
    try std.testing.expectEqual(Status.active, loaded.status);
    try std.testing.expectEqual(@as(usize, 1), loaded.grants.items.len);

    // 外部修改 state.json 后，旧实例的写操作必须因乐观锁失败。
    try std.Io.Dir.cwd().writeFile(io, .{
        .sub_path = reopened.state_path,
        .data = "{\"version\":1,\"catalog_version\":\"fh-cap:1\",\"installed\":{}}",
    });
    try std.testing.expectError(error.StateConflict, reopened.save());
}
