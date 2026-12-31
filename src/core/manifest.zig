const std = @import("std");

/// 插件清单：宿主按此核验身份、兼容性、能力请求与双半入口。
pub const Manifest = struct {
    allocator: std.mem.Allocator,
    id: []const u8,
    version: []const u8,
    title: ?[]const u8,
    description: ?[]const u8,
    engines_freehand: []const u8,
    engines_running: []const u8,
    engines_catalog: []const u8,
    requires: std.StringHashMap([]const u8),
    ui_entry: ?[]const u8,
    /// 插件声明接管的工作台面板名（例如 "usage"）；由宿主按 ui.panel 权限决定是否启用。
    ui_panels: std.ArrayList([]const u8),
    host_entry: ?[]const u8,
    host_protocol: ?[]const u8,
    files_sha256: ?[]const u8,

    /// 从 JSON 字节解析并持有全部字符串副本。
    pub fn parse(allocator: std.mem.Allocator, bytes: []const u8) !Manifest {
        const parsed = try std.json.parseFromSlice(std.json.Value, allocator, bytes, .{});
        defer parsed.deinit();
        const root = parsed.value;
        if (root != .object) return error.InvalidManifest;
        const obj = root.object;

        const id = stringField(obj, "id") orelse return error.MissingId;
        const version = stringField(obj, "version") orelse return error.MissingVersion;
        if (!isValidId(id)) return error.InvalidId;
        _ = std.SemanticVersion.parse(version) catch return error.InvalidVersion;

        const engines = nestedObject(obj, "engines") orelse return error.MissingEngines;
        const freehand = stringField(engines, "freehand") orelse return error.MissingEngineFreehand;
        const running = stringField(engines, "running") orelse ">=0.0.0";
        const catalog = stringField(engines, "catalog") orelse "^1";

        var manifest = Manifest{
            .allocator = allocator,
            .id = try allocator.dupe(u8, id),
            .version = try allocator.dupe(u8, version),
            .title = try optionalDupe(allocator, stringField(obj, "title")),
            .description = try optionalDupe(allocator, stringField(obj, "description")),
            .engines_freehand = try allocator.dupe(u8, freehand),
            .engines_running = try allocator.dupe(u8, running),
            .engines_catalog = try allocator.dupe(u8, catalog),
            .requires = std.StringHashMap([]const u8).init(allocator),
            .ui_entry = null,
            .ui_panels = .empty,
            .host_entry = null,
            .host_protocol = null,
            .files_sha256 = null,
        };
        errdefer manifest.deinit();

        const requires = nestedObject(obj, "requires") orelse return error.MissingRequires;
        var it = requires.iterator();
        while (it.next()) |entry| {
            if (entry.value_ptr.* != .string) return error.InvalidRequires;
            try manifest.requires.put(
                try allocator.dupe(u8, entry.key_ptr.*),
                try allocator.dupe(u8, entry.value_ptr.*.string),
            );
        }

        if (nestedObject(obj, "ui")) |ui| {
            manifest.ui_entry = try optionalDupe(allocator, stringField(ui, "entry"));
            if (ui.get("panels")) |panels| {
                if (panels != .array) return error.InvalidManifest;
                for (panels.array.items) |item| {
                    if (item != .string or !isValidPanelName(item.string)) return error.InvalidManifest;
                    for (manifest.ui_panels.items) |existing| {
                        if (std.mem.eql(u8, existing, item.string)) return error.InvalidManifest;
                    }
                    try manifest.ui_panels.append(allocator, try allocator.dupe(u8, item.string));
                }
            }
        }
        if (manifest.ui_panels.items.len > 0 and manifest.ui_entry == null) return error.InvalidManifest;
        if (nestedObject(obj, "host")) |host| {
            manifest.host_entry = try optionalDupe(allocator, stringField(host, "entry"));
            manifest.host_protocol = try optionalDupe(allocator, stringField(host, "protocol"));
        }
        if (nestedObject(obj, "files")) |files| {
            manifest.files_sha256 = try optionalDupe(allocator, stringField(files, "sha256"));
        }
        return manifest;
    }

    /// 释放清单持有的全部动态内存。
    pub fn deinit(self: *Manifest) void {
        self.allocator.free(self.id);
        self.allocator.free(self.version);
        if (self.title) |v| self.allocator.free(v);
        if (self.description) |v| self.allocator.free(v);
        self.allocator.free(self.engines_freehand);
        self.allocator.free(self.engines_running);
        self.allocator.free(self.engines_catalog);
        var it = self.requires.iterator();
        while (it.next()) |entry| {
            self.allocator.free(entry.key_ptr.*);
            self.allocator.free(entry.value_ptr.*);
        }
        self.requires.deinit();
        if (self.ui_entry) |v| self.allocator.free(v);
        for (self.ui_panels.items) |item| self.allocator.free(item);
        self.ui_panels.deinit(self.allocator);
        if (self.host_entry) |v| self.allocator.free(v);
        if (self.host_protocol) |v| self.allocator.free(v);
        if (self.files_sha256) |v| self.allocator.free(v);
    }
};

/// 从 JSON 对象中提取字符串字段。
fn stringField(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .string => |text| text,
        else => null,
    };
}

/// 从 JSON 对象中提取子对象。
fn nestedObject(obj: std.json.ObjectMap, key: []const u8) ?std.json.ObjectMap {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .object => |child| child,
        else => null,
    };
}

/// 按需复制可选字符串。
fn optionalDupe(allocator: std.mem.Allocator, text: ?[]const u8) !?[]const u8 {
    return if (text) |value| try allocator.dupe(u8, value) else null;
}

/// 面板名只允许小写字母、数字与连字符（例如 usage）。
pub fn isValidPanelName(text: []const u8) bool {
    if (text.len == 0 or text.len > 32) return false;
    for (text) |ch| {
        const valid = (ch >= 'a' and ch <= 'z') or (ch >= '0' and ch <= '9') or ch == '-';
        if (!valid) return false;
    }
    return true;
}

/// 插件 id 只允许小写字母、数字与连字符，避免路径穿越。
pub fn isValidId(text: []const u8) bool {
    if (text.len == 0 or text.len > 64) return false;
    for (text) |ch| {
        const valid = (ch >= 'a' and ch <= 'z') or (ch >= '0' and ch <= '9') or ch == '-';
        if (!valid) return false;
    }
    return true;
}

test "清单解析覆盖双半入口与能力请求" {
    const bytes =
        \\{
        \\  "id": "price-manager",
        \\  "version": "1.2.0",
        \\  "engines": { "freehand": ">=0.2.0", "catalog": "^1" },
        \\  "requires": { "ui.drawer": "^1.0.0", "config.bridge.pricing": "^1.0.0" },
        \\  "ui": { "entry": "ui/index.js" },
        \\  "host": { "entry": "host/price_engine.wasm", "protocol": "zig-rpc/1" }
        \\}
    ;
    var manifest = try Manifest.parse(std.testing.allocator, bytes);
    defer manifest.deinit();

    try std.testing.expectEqualStrings("price-manager", manifest.id);
    try std.testing.expectEqualStrings("ui/index.js", manifest.ui_entry.?);
    try std.testing.expectEqualStrings("zig-rpc/1", manifest.host_protocol.?);
    try std.testing.expectEqualStrings("^1.0.0", manifest.requires.get("config.bridge.pricing").?);
}

test "清单拒绝非法 id、路径穿越与缺字段" {
    const bad_id =
        \\{"id":"../evil","version":"1.0.0","engines":{"freehand":">=0.2.0"},"requires":{}}
    ;
    try std.testing.expectError(error.InvalidId, Manifest.parse(std.testing.allocator, bad_id));

    const missing =
        \\{"id":"ok-plugin","engines":{"freehand":">=0.2.0"},"requires":{}}
    ;
    try std.testing.expectError(error.MissingVersion, Manifest.parse(std.testing.allocator, missing));
    try std.testing.expect(!isValidId("Upper"));
}
