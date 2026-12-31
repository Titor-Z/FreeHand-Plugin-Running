const builtin = @import("builtin");
const test_tmp = if (builtin.os.tag == .macos) "/private/tmp" else "/tmp";
const std = @import("std");

/// 共享状态条目：命名空间、拥有者插件、版本号与 JSON 值。
pub const StateEntry = struct {
    allocator: std.mem.Allocator,
    namespace: []const u8,
    owner: []const u8,
    revision: u64,
    updated_at: []const u8,
    value_json: []const u8,

    /// 释放条目持有的字符串。
    pub fn deinit(self: *StateEntry) void {
        self.allocator.free(self.namespace);
        self.allocator.free(self.owner);
        self.allocator.free(self.updated_at);
        self.allocator.free(self.value_json);
    }
};

/// 共享状态命名空间摘要，用于列表与事件。
pub const StateSummary = struct {
    allocator: std.mem.Allocator,
    namespace: []const u8,
    owner: []const u8,
    revision: u64,

    /// 释放摘要持有的字符串。
    pub fn deinit(self: *StateSummary) void {
        self.allocator.free(self.namespace);
        self.allocator.free(self.owner);
    }
};

/// 校验命名空间：小写字母、数字、点、下划线与连字符，最长 80 字符。
pub fn validNamespace(namespace: []const u8) bool {
    if (namespace.len == 0 or namespace.len > 80) return false;
    const first = namespace[0];
    if (!((first >= 'a' and first <= 'z') or (first >= '0' and first <= '9'))) return false;
    for (namespace) |c| {
        const ok = (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '.' or c == '_' or c == '-';
        if (!ok) return false;
    }
    return true;
}

/// 读取某个命名空间的共享状态；不存在时返回 null。
pub fn read(allocator: std.mem.Allocator, io: std.Io, root: []const u8, namespace: []const u8) !?StateEntry {
    if (!validNamespace(namespace)) return error.InvalidNamespace;
    const path = try std.fmt.allocPrint(allocator, "{s}/{s}.json", .{ root, namespace });
    defer allocator.free(path);
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, allocator, .unlimited) catch |err| switch (err) {
        error.FileNotFound => return null,
        else => return err,
    };
    defer allocator.free(bytes);
    return try parseEntry(allocator, bytes);
}

/// 列出全部共享状态命名空间摘要。
pub fn list(allocator: std.mem.Allocator, io: std.Io, root: []const u8) !std.ArrayList(StateSummary) {
    var result: std.ArrayList(StateSummary) = .empty;
    errdefer {
        for (result.items) |*item| item.deinit();
        result.deinit(allocator);
    }
    var dir = std.Io.Dir.cwd().openDir(io, root, .{ .iterate = true }) catch |err| switch (err) {
        error.FileNotFound => return result,
        else => return err,
    };
    defer dir.close(io);
    var it = dir.iterate();
    while (try it.next(io)) |entry| {
        if (entry.kind != .file) continue;
        if (!std.mem.endsWith(u8, entry.name, ".json")) continue;
        const namespace = entry.name[0 .. entry.name.len - 5];
        if (!validNamespace(namespace)) continue;
        var item = (read(allocator, io, root, namespace) catch continue) orelse continue;
        defer item.deinit();
        try result.append(allocator, .{
            .allocator = allocator,
            .namespace = try allocator.dupe(u8, item.namespace),
            .owner = try allocator.dupe(u8, item.owner),
            .revision = item.revision,
        });
    }
    return result;
}

/// 写入共享状态：已存在时只有拥有者插件可写；expectedRevision 不匹配返回 RevisionConflict。
pub fn write(
    allocator: std.mem.Allocator,
    io: std.Io,
    root: []const u8,
    plugin_id: []const u8,
    namespace: []const u8,
    value: std.json.Value,
    expected_revision: ?u64,
) !StateEntry {
    if (!validNamespace(namespace)) return error.InvalidNamespace;
    if (plugin_id.len == 0) return error.InvalidPlugin;
    try std.Io.Dir.cwd().createDirPath(io, root);

    const existing = try read(allocator, io, root, namespace);
    defer if (existing) |item| {
        var owned = item;
        owned.deinit();
    };
    const revision: u64 = if (existing) |item| blk: {
        if (!std.mem.eql(u8, item.owner, plugin_id)) return error.NotOwner;
        if (expected_revision) |expected| {
            if (expected != item.revision) return error.RevisionConflict;
        }
        break :blk item.revision + 1;
    } else blk: {
        if (expected_revision) |expected| {
            if (expected != 0) return error.RevisionConflict;
        }
        break :blk 1;
    };

    const now = try nowIso(allocator, io);
    defer allocator.free(now);
    var buffer = std.Io.Writer.Allocating.init(allocator);
    defer buffer.deinit();
    var jw: std.json.Stringify = .{ .writer = &buffer.writer };
    try jw.beginObject();
    try jw.objectField("namespace");
    try jw.write(namespace);
    try jw.objectField("owner");
    try jw.write(plugin_id);
    try jw.objectField("revision");
    try jw.write(revision);
    try jw.objectField("updatedAt");
    try jw.write(now);
    try jw.objectField("value");
    try writeValue(&jw, value);
    try jw.endObject();
    const bytes = try buffer.toOwnedSlice();
    defer allocator.free(bytes);

    const path = try std.fmt.allocPrint(allocator, "{s}/{s}.json", .{ root, namespace });
    defer allocator.free(path);
    const tmp_path = try std.fmt.allocPrint(allocator, "{s}.tmp", .{path});
    defer allocator.free(tmp_path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_path, .data = bytes });
    errdefer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};
    try std.Io.Dir.renameAbsolute(tmp_path, path, io);

    return .{
        .allocator = allocator,
        .namespace = try allocator.dupe(u8, namespace),
        .owner = try allocator.dupe(u8, plugin_id),
        .revision = revision,
        .updated_at = try allocator.dupe(u8, now),
        .value_json = try allocator.dupe(u8, "null"),
    };
}

/// 把任意 JSON 值写入 Stringify（Value 的 managed array/object 同样支持）。
fn writeValue(jw: *std.json.Stringify, value: std.json.Value) !void {
    try jw.write(value);
}

/// 解析状态文件为条目，并保留 value 的紧凑 JSON。
fn parseEntry(allocator: std.mem.Allocator, bytes: []const u8) !StateEntry {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, bytes, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidStateFile;
    const obj = parsed.value.object;
    const namespace = switch (obj.get("namespace") orelse return error.InvalidStateFile) {
        .string => |v| v,
        else => return error.InvalidStateFile,
    };
    const owner = switch (obj.get("owner") orelse return error.InvalidStateFile) {
        .string => |v| v,
        else => return error.InvalidStateFile,
    };
    const revision: u64 = switch (obj.get("revision") orelse return error.InvalidStateFile) {
        .integer => |v| @intCast(v),
        else => return error.InvalidStateFile,
    };
    const updated_at = switch (obj.get("updatedAt") orelse return error.InvalidStateFile) {
        .string => |v| v,
        else => return error.InvalidStateFile,
    };
    var value_buffer = std.Io.Writer.Allocating.init(allocator);
    defer value_buffer.deinit();
    var jw: std.json.Stringify = .{ .writer = &value_buffer.writer };
    try jw.write(obj.get("value") orelse .null);
    return .{
        .allocator = allocator,
        .namespace = try allocator.dupe(u8, namespace),
        .owner = try allocator.dupe(u8, owner),
        .revision = revision,
        .updated_at = try allocator.dupe(u8, updated_at),
        .value_json = try value_buffer.toOwnedSlice(),
    };
}

/// 生成毫秒级 ISO 8601 UTC 时间字符串。
fn nowIso(allocator: std.mem.Allocator, io: std.Io) ![]u8 {
    const millis = std.Io.Timestamp.now(io, .real).toMilliseconds();
    const seconds: u64 = @intCast(@divFloor(millis, 1000));
    const ms: u64 = @intCast(@mod(millis, 1000));
    const epoch_seconds = std.time.epoch.EpochSeconds{ .secs = seconds };
    const year_day = epoch_seconds.getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    const day_seconds = epoch_seconds.getDaySeconds();
    return std.fmt.allocPrint(allocator, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
        year_day.year,
        month_day.month.numeric(),
        month_day.day_index + 1,
        day_seconds.getHoursIntoDay(),
        day_seconds.getMinutesIntoHour(),
        day_seconds.getSecondsIntoMinute(),
        ms,
    });
}

test "共享状态：拥有者写、跨插件读、版本冲突与列表" {
    const allocator = std.testing.allocator;
    const root = test_tmp ++ "/fh_shared_state_test";
    std.Io.Dir.cwd().deleteTree(std.testing.io, root) catch {};
    defer std.Io.Dir.cwd().deleteTree(std.testing.io, root) catch {};

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, "{\"entries\":[{\"model\":\"m1\",\"input\":0.000002}]}", .{});
    defer parsed.deinit();
    var entry = try write(allocator, std.testing.io, root, "price-manager", "pricing.effective", parsed.value, null);
    defer entry.deinit();
    try std.testing.expectEqual(@as(u64, 1), entry.revision);
    try std.testing.expectError(error.NotOwner, write(allocator, std.testing.io, root, "other-plugin", "pricing.effective", parsed.value, null));
    try std.testing.expectError(error.RevisionConflict, write(allocator, std.testing.io, root, "price-manager", "pricing.effective", parsed.value, 99));

    var read_back = (try read(allocator, std.testing.io, root, "pricing.effective")).?;
    defer read_back.deinit();
    try std.testing.expect(std.mem.indexOf(u8, read_back.value_json, "0.000002") != null);
    try std.testing.expect(std.mem.eql(u8, read_back.owner, "price-manager"));

    var summaries = try list(allocator, std.testing.io, root);
    defer {
        for (summaries.items) |*item| item.deinit();
        summaries.deinit(allocator);
    }
    try std.testing.expectEqual(@as(usize, 1), summaries.items.len);
}
