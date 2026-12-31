const builtin = @import("builtin");
const test_tmp = if (builtin.os.tag == .macos) "/private/tmp" else "/tmp";
const std = @import("std");

/// 宿主半声明式效果协议：插件在 `host.effects.json` 中声明要挂载的配置桥梁效果。
pub const protocol = "freehand-effects/1";

/// 判断清单声明的宿主协议是否为 v0 声明式效果计划。
pub fn isEffectsProtocol(text: ?[]const u8) bool {
    const value = text orelse return false;
    return std.mem.eql(u8, value, protocol);
}

/// 单条备份记录：某个目标配置文件在效果挂载前是否已有 pricing_per_token 及其 JSON 文本。
const BackupEntry = struct {
    path: []u8,
    present: bool,
    value_json: ?[]u8,
};

/// 备份文件序列化结构；value_json 保存原值的 JSON 文本，避免嵌套解析丢字段。
const BackupWire = struct {
    version: u32,
    targets: []const BackupEntryWire,
};

const BackupEntryWire = struct {
    path: []const u8,
    present: bool,
    value_json: ?[]const u8,
};

/// 备份文件集合：负责内存条目释放与逐目标查询。
const Backup = struct {
    allocator: std.mem.Allocator,
    entries: std.ArrayList(BackupEntry),

    /// 初始化空备份集合。
    fn init(allocator: std.mem.Allocator) Backup {
        return .{ .allocator = allocator, .entries = .empty };
    }

    /// 释放全部备份条目。
    fn deinit(self: *Backup) void {
        for (self.entries.items) |entry| {
            self.allocator.free(entry.path);
            if (entry.value_json) |text| self.allocator.free(text);
        }
        self.entries.deinit(self.allocator);
    }

    /// 查找目标路径是否已有备份记录，保证重复启用不覆盖最初原值。
    fn find(self: *const Backup, path: []const u8) ?*const BackupEntry {
        for (self.entries.items) |*entry| {
            if (std.mem.eql(u8, entry.path, path)) return entry;
        }
        return null;
    }

    /// 追加一条备份记录并接管字符串所有权。
    fn append(self: *Backup, path: []const u8, present: bool, value_json: ?[]const u8) !void {
        try self.entries.append(self.allocator, .{
            .path = try self.allocator.dupe(u8, path),
            .present = present,
            .value_json = if (value_json) |text| try self.allocator.dupe(u8, text) else null,
        });
    }
};

/// 应用插件的声明式效果计划：v0 仅支持 `config.bridge.pricing` 写入 `pricing_per_token`。
pub fn apply(
    allocator: std.mem.Allocator,
    io: std.Io,
    home: []const u8,
    plugin_dir: []const u8,
    plugin_id: []const u8,
    host_entry: []const u8,
    grants: []const []const u8,
) !void {
    if (!contains(grants, "config.bridge.pricing")) return error.CapabilityNotGranted;

    const plan_path = try safeJoin(allocator, plugin_dir, host_entry);
    defer allocator.free(plan_path);
    const plan_bytes = try std.Io.Dir.cwd().readFileAlloc(io, plan_path, allocator, .limited(1024 * 1024));
    defer allocator.free(plan_bytes);
    var plan = try std.json.parseFromSlice(std.json.Value, allocator, plan_bytes, .{});
    defer plan.deinit();
    const value = try validatePlan(plan.value);

    var targets = try collectTargets(allocator, io, home);
    defer freeStrings(allocator, &targets);

    const backup_path = try backupPath(allocator, home, plugin_id);
    defer allocator.free(backup_path);
    const effects_dir = try std.fmt.allocPrint(allocator, "{s}/marketplace/effects", .{home});
    defer allocator.free(effects_dir);
    try std.Io.Dir.cwd().createDirPath(io, effects_dir);

    var backup = try loadBackup(allocator, io, backup_path);
    defer backup.deinit();

    // 先补齐并落盘备份，再修改任何目标文件；重复启用时保留最初原值。
    for (targets.items) |target| {
        if (backup.find(target) != null) continue;
        const original = try readKeyAt(allocator, io, target, "pricing_per_token");
        defer if (original) |text| allocator.free(text);
        try backup.append(target, original != null, original);
    }
    try saveBackup(allocator, io, backup_path, &backup);

    for (targets.items) |target| {
        setKey(allocator, io, target, "pricing_per_token", value) catch |err| {
            restoreAll(allocator, io, &backup) catch {};
            std.Io.Dir.cwd().deleteFile(io, backup_path) catch {};
            return err;
        };
    }
}

/// 撤销插件的声明式效果：按备份恢复各目标原值并删除备份文件。
pub fn revert(
    allocator: std.mem.Allocator,
    io: std.Io,
    home: []const u8,
    plugin_id: []const u8,
) !void {
    const backup_path = try backupPath(allocator, home, plugin_id);
    defer allocator.free(backup_path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, backup_path, allocator, .limited(4 * 1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer allocator.free(bytes);

    var parsed = try std.json.parseFromSlice(BackupWire, allocator, bytes, .{});
    defer parsed.deinit();
    for (parsed.value.targets) |entry| {
        if (entry.present) {
            const value_text = entry.value_json orelse return error.InvalidBackup;
            var value = try std.json.parseFromSlice(std.json.Value, allocator, value_text, .{});
            defer value.deinit();
            try setKey(allocator, io, entry.path, "pricing_per_token", value.value);
        } else {
            try removeKey(allocator, io, entry.path, "pricing_per_token");
        }
    }
    try std.Io.Dir.cwd().deleteFile(io, backup_path);
}

/// 校验效果计划，返回写入用的 pricing_per_token 对象值。
fn validatePlan(root: std.json.Value) !std.json.Value {
    if (root != .object) return error.InvalidEffectPlan;
    const protocol_value = root.object.get("protocol") orelse return error.InvalidEffectPlan;
    if (protocol_value != .string or !std.mem.eql(u8, protocol_value.string, protocol)) return error.InvalidEffectPlan;

    const effects = root.object.get("effects") orelse return error.InvalidEffectPlan;
    if (effects != .array or effects.array.items.len != 1) return error.InvalidEffectPlan;
    const effect = effects.array.items[0];
    if (effect != .object) return error.InvalidEffectPlan;

    const capability = requiredString(effect.object, "capability") orelse return error.InvalidEffectPlan;
    if (!std.mem.eql(u8, capability, "config.bridge.pricing")) return error.UnsupportedEffectCapability;
    const key = requiredString(effect.object, "key") orelse return error.InvalidEffectPlan;
    if (!std.mem.eql(u8, key, "pricing_per_token")) return error.UnsupportedEffectKey;

    const value = effect.object.get("value") orelse return error.InvalidEffectPlan;
    if (value != .object) return error.InvalidPricingValue;
    for ([_][]const u8{ "input", "cached_input", "output" }) |field| {
        const field_value = value.object.get(field) orelse return error.InvalidPricingValue;
        if (!isNumber(field_value)) return error.InvalidPricingValue;
    }
    if (value.object.get("cache_write")) |extra| {
        if (!isNumber(extra)) return error.InvalidPricingValue;
    }
    return value;
}

/// 收集配置桥梁目标：全局设置 config.json 与已存在的会话 config.json。
fn collectTargets(allocator: std.mem.Allocator, io: std.Io, home: []const u8) !std.ArrayList([]u8) {
    var targets: std.ArrayList([]u8) = .empty;
    errdefer freeStrings(allocator, &targets);

    try targets.append(allocator, try std.fmt.allocPrint(allocator, "{s}/config.json", .{home}));
    const sessions_dir = try std.fmt.allocPrint(allocator, "{s}/sessions", .{home});
    defer allocator.free(sessions_dir);
    var dir = std.Io.Dir.cwd().openDir(io, sessions_dir, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return targets,
        else => return err,
    };
    defer dir.close(io);

    var it = std.Io.Dir.iterate(dir);
    while (try it.next(io)) |entry| {
        if (entry.kind != .directory) continue;
        const path = try std.fmt.allocPrint(allocator, "{s}/{s}/config.json", .{ sessions_dir, entry.name });
        if (fileExists(io, path)) {
            try targets.append(allocator, path);
        } else {
            allocator.free(path);
        }
    }
    return targets;
}

/// 读取某目标文件中指定键的 JSON 文本；文件缺失、无该键或内容无效都按“原本没有”处理。
fn readKeyAt(allocator: std.mem.Allocator, io: std.Io, path: []const u8, key: []const u8) !?[]u8 {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(4 * 1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer allocator.free(bytes);
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, bytes, .{}) catch return null;
    defer parsed.deinit();
    if (parsed.value != .object) return null;
    const existing = parsed.value.object.get(key) orelse return null;
    return try std.json.Stringify.valueAlloc(allocator, existing, .{});
}

/// 在目标 JSON 对象中写入或替换指定键，保留其他字段并原子落盘。
fn setKey(allocator: std.mem.Allocator, io: std.Io, path: []const u8, key: []const u8, value: std.json.Value) !void {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(4 * 1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => null,
        else => return err,
    };
    defer if (bytes) |text| allocator.free(text);

    var parsed: ?std.json.Parsed(std.json.Value) = null;
    defer if (parsed) |*doc| doc.deinit();
    var map = try std.json.ObjectMap.init(allocator, &.{}, &.{});
    defer map.deinit(allocator);
    if (bytes) |text| {
        parsed = std.json.parseFromSlice(std.json.Value, allocator, text, .{}) catch return error.InvalidConfigFile;
        if (parsed.?.value != .object) return error.InvalidConfigFile;
        var it = parsed.?.value.object.iterator();
        while (it.next()) |entry| try map.put(allocator, entry.key_ptr.*, entry.value_ptr.*);
    }
    try map.put(allocator, key, value);
    const output = try std.json.Stringify.valueAlloc(allocator, std.json.Value{ .object = map }, .{ .whitespace = .indent_1 });
    defer allocator.free(output);
    try writeAtomic(allocator, io, path, output);
}

/// 从目标 JSON 对象移除指定键；文件或键不存在时不做修改。
fn removeKey(allocator: std.mem.Allocator, io: std.Io, path: []const u8, key: []const u8) !void {
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(4 * 1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return,
        else => return err,
    };
    defer allocator.free(bytes);
    var parsed = std.json.parseFromSlice(std.json.Value, allocator, bytes, .{}) catch return error.InvalidConfigFile;
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidConfigFile;
    if (parsed.value.object.get(key) == null) return;
    var map = try std.json.ObjectMap.init(allocator, &.{}, &.{});
    defer map.deinit(allocator);
    var it = parsed.value.object.iterator();
    while (it.next()) |entry| {
        if (std.mem.eql(u8, entry.key_ptr.*, key)) continue;
        try map.put(allocator, entry.key_ptr.*, entry.value_ptr.*);
    }
    const output = try std.json.Stringify.valueAlloc(allocator, std.json.Value{ .object = map }, .{ .whitespace = .indent_1 });
    defer allocator.free(output);
    try writeAtomic(allocator, io, path, output);
}

/// 按备份逐目标恢复原值，供应用失败时回退与停用撤销共用。
fn restoreAll(allocator: std.mem.Allocator, io: std.Io, backup: *const Backup) !void {
    for (backup.entries.items) |entry| {
        if (entry.present) {
            const value_text = entry.value_json orelse return error.InvalidBackup;
            var value = try std.json.parseFromSlice(std.json.Value, allocator, value_text, .{});
            defer value.deinit();
            try setKey(allocator, io, entry.path, "pricing_per_token", value.value);
        } else {
            try removeKey(allocator, io, entry.path, "pricing_per_token");
        }
    }
}

/// 读取已有备份文件；不存在时返回空集合。
fn loadBackup(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !Backup {
    var backup = Backup.init(allocator);
    errdefer backup.deinit();
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .limited(4 * 1024 * 1024)) catch |err| switch (err) {
        error.FileNotFound => return backup,
        else => return err,
    };
    defer allocator.free(bytes);
    var parsed = try std.json.parseFromSlice(BackupWire, allocator, bytes, .{});
    defer parsed.deinit();
    for (parsed.value.targets) |entry| try backup.append(entry.path, entry.present, entry.value_json);
    return backup;
}

/// 原子写入备份文件，保留最初原值供后续停用或卸载恢复。
fn saveBackup(allocator: std.mem.Allocator, io: std.Io, path: []const u8, backup: *const Backup) !void {
    var wires = std.ArrayList(BackupEntryWire).empty;
    defer wires.deinit(allocator);
    for (backup.entries.items) |entry| {
        try wires.append(allocator, .{ .path = entry.path, .present = entry.present, .value_json = entry.value_json });
    }
    const output = try std.json.Stringify.valueAlloc(allocator, BackupWire{
        .version = 1,
        .targets = wires.items,
    }, .{ .whitespace = .indent_1 });
    defer allocator.free(output);
    try writeAtomic(allocator, io, path, output);
}

/// 临时文件写入后原子重命名，避免半写 JSON 被 FreeHand 读到。
fn writeAtomic(allocator: std.mem.Allocator, io: std.Io, path: []const u8, bytes: []const u8) !void {
    const tmp_path = try std.fmt.allocPrint(allocator, "{s}.fh-tmp", .{path});
    defer allocator.free(tmp_path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_path, .data = bytes });
    errdefer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};
    try std.Io.Dir.renameAbsolute(tmp_path, path, io);
}

/// 计算插件效果备份文件路径，调用方释放。
fn backupPath(allocator: std.mem.Allocator, home: []const u8, plugin_id: []const u8) ![]u8 {
    return std.fmt.allocPrint(allocator, "{s}/marketplace/effects/{s}.json", .{ home, plugin_id });
}

/// 安全拼接插件目录内相对路径，拒绝绝对路径、反斜杠与 `..` 穿越。
fn safeJoin(allocator: std.mem.Allocator, dir: []const u8, entry: []const u8) ![]u8 {
    if (entry.len == 0 or entry[0] == '/' or std.mem.indexOfScalar(u8, entry, '\\') != null) return error.InvalidHostEntry;
    var segments = std.mem.splitScalar(u8, entry, '/');
    while (segments.next()) |segment| {
        if (segment.len == 0 or std.mem.eql(u8, segment, ".") or std.mem.eql(u8, segment, "..")) return error.InvalidHostEntry;
    }
    return std.fmt.allocPrint(allocator, "{s}/{s}", .{ dir, entry });
}

/// 读取 JSON 对象必填字符串字段。
fn requiredString(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .string => |text| text,
        else => null,
    };
}

/// 判断 JSON 值是否为数字。
fn isNumber(value: std.json.Value) bool {
    return switch (value) {
        .integer, .float, .number_string => true,
        else => false,
    };
}

/// 判断授予清单中是否包含指定能力。
fn contains(items: []const []const u8, target: []const u8) bool {
    for (items) |item| {
        if (std.mem.eql(u8, item, target)) return true;
    }
    return false;
}

/// 判断文件是否存在。
fn fileExists(io: std.Io, path: []const u8) bool {
    _ = std.Io.Dir.cwd().statFile(io, path, .{}) catch return false;
    return true;
}

/// 释放字符串列表及其内容。
fn freeStrings(allocator: std.mem.Allocator, list: *std.ArrayList([]u8)) void {
    for (list.items) |item| allocator.free(item);
    list.deinit(allocator);
}

test "声明式价格桥梁：写入全局与会话配置，撤销后按原值恢复" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    const root = test_tmp ++ "/fh_host_effects";
    defer std.Io.Dir.cwd().deleteTree(io, root) catch {};
    std.Io.Dir.cwd().deleteTree(io, root) catch {};

    try std.Io.Dir.cwd().createDirPath(io, root ++ "/home/sessions/s1");
    try std.Io.Dir.cwd().createDirPath(io, root ++ "/home/sessions/s2");
    try std.Io.Dir.cwd().createDirPath(io, root ++ "/plugin/host");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = root ++ "/home/config.json",
        .data = "{\"model\":\"deepseek-flash\",\"web_theme\":\"dark\"}" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = root ++ "/home/sessions/s1/config.json",
        .data = "{\"model\":\"deepseek-flash\",\"pricing_per_token\":{\"input\":0.5}}" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = root ++ "/home/sessions/s2/config.json",
        .data = "{\"model\":\"deepseek-flash\"}" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = root ++ "/plugin/host/effects.json",
        .data =
        \\{"protocol":"freehand-effects/1","effects":[{"capability":"config.bridge.pricing",
        \\ "key":"pricing_per_token","value":{"input":0.000001,"cached_input":0.0000001,"output":0.000004}}]}
        ,
    });
    const plugin_dir = root ++ "/plugin";
    const home = root ++ "/home";

    try apply(allocator, io, home, plugin_dir, "price-manager", "host/effects.json", &.{"config.bridge.pricing"});
    const global = try std.Io.Dir.cwd().readFileAlloc(io, root ++ "/home/config.json", allocator, .unlimited);
    defer allocator.free(global);
    try std.testing.expect(std.mem.indexOf(u8, global, "\"pricing_per_token\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, global, "\"web_theme\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, global, "0.000004") != null);
    const session = try std.Io.Dir.cwd().readFileAlloc(io, root ++ "/home/sessions/s2/config.json", allocator, .unlimited);
    defer allocator.free(session);
    try std.testing.expect(std.mem.indexOf(u8, session, "\"pricing_per_token\"") != null);

    // 重复启用不覆盖最初备份。
    try apply(allocator, io, home, plugin_dir, "price-manager", "host/effects.json", &.{"config.bridge.pricing"});
    try revert(allocator, io, home, "price-manager");

    const global_after = try std.Io.Dir.cwd().readFileAlloc(io, root ++ "/home/config.json", allocator, .unlimited);
    defer allocator.free(global_after);
    try std.testing.expect(std.mem.indexOf(u8, global_after, "pricing_per_token") == null);
    try std.testing.expect(std.mem.indexOf(u8, global_after, "\"web_theme\"") != null);
    const s1_after = try std.Io.Dir.cwd().readFileAlloc(io, root ++ "/home/sessions/s1/config.json", allocator, .unlimited);
    defer allocator.free(s1_after);
    try std.testing.expect(std.mem.indexOf(u8, s1_after, "0.5") != null);
    const s2_after = try std.Io.Dir.cwd().readFileAlloc(io, root ++ "/home/sessions/s2/config.json", allocator, .unlimited);
    defer allocator.free(s2_after);
    try std.testing.expect(std.mem.indexOf(u8, s2_after, "pricing_per_token") == null);
    // 撤销后备份删除，再次撤销为空操作。
    try revert(allocator, io, home, "price-manager");
}

test "声明式价格桥梁：未授予能力或非法路径时拒绝执行" {
    const allocator = std.testing.allocator;
    var threaded = std.Io.Threaded.init(allocator, .{});
    defer threaded.deinit();
    const io = threaded.io();
    try std.testing.expectError(error.CapabilityNotGranted, apply(allocator, io, "/tmp", "/tmp", "p", "host/effects.json", &.{}));
    try std.testing.expectError(error.InvalidHostEntry, safeJoin(allocator, "/plugin", "../effects.json"));
    try std.testing.expectError(error.InvalidHostEntry, safeJoin(allocator, "/plugin", "/abs.json"));
    try std.testing.expectError(error.InvalidEffectPlan, validatePlan(.{ .string = "bad" }));
}
