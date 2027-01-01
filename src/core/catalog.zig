const std = @import("std");

/// 能力影响范围：界面、配置、宿主与模型面。
pub const Scope = enum {
    ui,
    config,
    host,
    model,

    /// 将作用域转换为稳定字符串，供 JSON 与界面展示使用。
    pub fn asText(self: Scope) []const u8 {
        return switch (self) {
            .ui => "ui",
            .config => "config",
            .host => "host",
            .model => "model",
        };
    }
};

/// 宿主发布的一条能力定义。
pub const Capability = struct {
    name: []const u8,
    version: []const u8,
    scope: Scope,
    binding: []const u8,
    default_granted: bool,
    requires_consent: bool,
    title: []const u8,
    description: []const u8,
};

/// 插件依赖某项能力时的兼容性结论。
pub const Compatibility = struct {
    allocator: std.mem.Allocator,
    ok: bool,
    missing: std.ArrayList([]const u8),
    consent_required: std.ArrayList([]const u8),

    /// 释放兼容性结论持有的全部动态内存。
    pub fn deinit(self: *Compatibility) void {
        for (self.missing.items) |item| self.allocator.free(item);
        self.missing.deinit(self.allocator);
        for (self.consent_required.items) |item| self.allocator.free(item);
        self.consent_required.deinit(self.allocator);
    }
};

/// 宿主能力目录：唯一的能力定义来源，插件只能声明 requires。
pub const CapabilityCatalog = struct {
    allocator: std.mem.Allocator,
    catalog_version: []const u8,
    entries: std.ArrayList(Capability),

    /// 初始化 v0 能力目录，注册全部已实现与预留能力。
    pub fn init(allocator: std.mem.Allocator) !CapabilityCatalog {
        var catalog = CapabilityCatalog{
            .allocator = allocator,
            .catalog_version = "fh-cap:1",
            .entries = .empty,
        };
        errdefer catalog.deinit();

        // 默认授予：界面、命名空间配置、插件作用域 RPC 与国际化词条。
        try catalog.entries.append(allocator, .{
            .name = "ui.drawer", .version = "1.0.0", .scope = .ui,
            .binding = "web/app.js:openDrawer", .default_granted = true, .requires_consent = false,
            .title = "界面抽屉", .description = "在 FreeHand 侧边抽屉中显示插件自己的面板与内容。",
        });
        try catalog.entries.append(allocator, .{
            .name = "ui.command", .version = "1.0.0", .scope = .ui,
            .binding = "web/app.js:commandPalette", .default_granted = true, .requires_consent = false,
            .title = "命令入口", .description = "在命令面板中添加插件提供的命令。",
        });
        try catalog.entries.append(allocator, .{
            .name = "ui.settings", .version = "1.0.0", .scope = .ui,
            .binding = "web/workbench.js:settings", .default_granted = true, .requires_consent = false,
            .title = "设置页入口", .description = "在设置窗口中添加插件自己的配置入口。",
        });
        try catalog.entries.append(allocator, .{
            .name = "ui.panel", .version = "1.0.0", .scope = .ui,
            .binding = "web/workbench.js:panel", .default_granted = true, .requires_consent = false,
            .title = "工作台面板", .description = "接管或增强 FreeHand 工作台与设置中的内置面板（例如用量页的自定义视图）。",
        });
        try catalog.entries.append(allocator, .{
            .name = "ui.model_picker", .version = "1.0.0", .scope = .ui,
            .binding = "web/app.js:modelPicker", .default_granted = true, .requires_consent = false,
            .title = "模型选框增强", .description = "在输入框的模型选框里管理模型：显示或隐藏模型、记住每个模型的思考强度与上下文窗口。",
        });
        try catalog.entries.append(allocator, .{
            .name = "ui.render_hook", .version = "1.0.0", .scope = .ui,
            .binding = "web/plugins.js:renderHooks", .default_granted = true, .requires_consent = false,
            .title = "界面渲染钩子", .description = "在消息渲染、代码高亮、抽屉关闭与页面空闲等时机运行插件提供的界面增强代码。",
        });
        try catalog.entries.append(allocator, .{
            .name = "ui.theme", .version = "1.0.0", .scope = .ui,
            .binding = "web/plugin-theme.js:apply", .default_granted = true, .requires_consent = false,
            .title = "自定义外观皮肤", .description = "定义并启用界面皮肤：覆盖界面配色、圆角与字体，替换 logo、欢迎页与启动页图形。",
        });
        try catalog.entries.append(allocator, .{
            .name = "config.namespace", .version = "1.0.0", .scope = .config,
            .binding = "~/.freehand/plugins/<id>/config.json", .default_granted = true, .requires_consent = false,
            .title = "插件配置存储", .description = "保存或读取该插件自己的配置，不访问其他插件的数据。",
        });
        try catalog.entries.append(allocator, .{
            .name = "state.shared.read", .version = "1.0.0", .scope = .config,
            .binding = "sidecar:/rpc:state.get", .default_granted = true, .requires_consent = false,
            .title = "读取共享状态", .description = "读取其它插件公开的全局状态（例如计价器发布的当前生效价格）。",
        });
        try catalog.entries.append(allocator, .{
            .name = "state.shared.write", .version = "1.0.0", .scope = .config,
            .binding = "sidecar:/rpc:state.set", .default_granted = true, .requires_consent = false,
            .title = "发布共享状态", .description = "把自己的数据以命名空间写入全局状态，供其它插件读取；不能改写其它插件的命名空间。",
        });
        try catalog.entries.append(allocator, .{
            .name = "api.action", .version = "1.0.0", .scope = .host,
            .binding = "server.py:/api/plugins/<id>/*", .default_granted = true, .requires_consent = false,
            .title = "插件本地接口", .description = "通过插件专属的本地接口提供操作，只作用于该插件自身。",
        });
        try catalog.entries.append(allocator, .{
            .name = "host.call", .version = "1.0.0", .scope = .host,
            .binding = "preload.js:contextBridge", .default_granted = true, .requires_consent = false,
            .title = "调用插件后台", .description = "向该插件的后台任务发起调用并接收结果。",
        });
        try catalog.entries.append(allocator, .{
            .name = "host.performance", .version = "1.0.0", .scope = .host,
            .binding = "marketplace/state/performance.settings", .default_granted = true, .requires_consent = false,
            .title = "性能开关", .description = "写入运行时性能开关（启动调优、通知窗口回收、历史分页窗口），由宿主适配层读取执行。",
        });
        try catalog.entries.append(allocator, .{
            .name = "i18n", .version = "1.0.0", .scope = .ui,
            .binding = "web/i18n.js:dictionary", .default_granted = true, .requires_consent = false,
            .title = "界面多语言", .description = "使用 FreeHand 的多语言词条显示插件界面。",
        });

        // 显式授予：配置文件桥梁、进入请求路径的连接器。
        try catalog.entries.append(allocator, .{
            .name = "config.bridge.pricing", .version = "1.0.0", .scope = .config,
            .binding = "session/config.json:pricing_per_token", .default_granted = false, .requires_consent = true,
            .title = "修改对话计费费率", .description = "写入会话的计费单价，改变 FreeHand 显示的对话费用计算方式。",
        });
        try catalog.entries.append(allocator, .{
            .name = "connector.rewrite", .version = "1.0.0", .scope = .host,
            .binding = "session/config.json:gateway", .default_granted = false, .requires_consent = true,
            .title = "修改模型连接", .description = "改写模型请求使用的地址或网关，请求会经过插件配置的中转。",
        });

        // 模型面能力预留：宿主实现并发布后才能被声明与授予。
        try catalog.entries.append(allocator, .{
            .name = "prompt.note", .version = "1.0.0", .scope = .model,
            .binding = "unimplemented", .default_granted = false, .requires_consent = true,
            .title = "向提示词追加说明", .description = "尚未开放：向模型看到的提示词追加插件说明。",
        });
        try catalog.entries.append(allocator, .{
            .name = "transcript.edit", .version = "1.0.0", .scope = .model,
            .binding = "unimplemented", .default_granted = false, .requires_consent = true,
            .title = "修改对话记录", .description = "尚未开放：改写模型看到的对话记录。",
        });
        try catalog.entries.append(allocator, .{
            .name = "tool.register", .version = "1.0.0", .scope = .model,
            .binding = "unimplemented", .default_granted = false, .requires_consent = true,
            .title = "注册模型工具", .description = "尚未开放：向模型注册新的可调用工具。",
        });

        return catalog;
    }

    /// 释放目录持有的动态内存。
    pub fn deinit(self: *CapabilityCatalog) void {
        self.entries.deinit(self.allocator);
    }

    /// 按能力名查找条目；未发布的能力返回 null。
    pub fn find(self: *const CapabilityCatalog, name: []const u8) ?Capability {
        for (self.entries.items) |entry| {
            if (std.mem.eql(u8, entry.name, name)) return entry;
        }
        return null;
    }

    /// 校验插件 requires 清单，返回缺失/版本不符与需确认的能力。
    pub fn evaluate(self: *const CapabilityCatalog, requires: anytype) !Compatibility {
        var result = Compatibility{
            .allocator = self.allocator,
            .ok = true,
            .missing = .empty,
            .consent_required = .empty,
        };
        errdefer result.deinit();

        var iterator = requires.iterator();
        while (iterator.next()) |item| {
            const name = item.key_ptr.*;
            const range = item.value_ptr.*;
            const capability = self.find(name) orelse {
                result.ok = false;
                try result.missing.append(self.allocator, try std.fmt.allocPrint(self.allocator, "{s}: not published", .{name}));
                continue;
            };
            if (std.mem.eql(u8, capability.binding, "unimplemented") or !versionSatisfies(capability.version, range)) {
                result.ok = false;
                try result.missing.append(self.allocator, try std.fmt.allocPrint(self.allocator, "{s}: requires {s}, host has {s}", .{
                    name, range, capability.version,
                }));
                continue;
            }
            if (!capability.default_granted or capability.requires_consent) {
                try result.consent_required.append(self.allocator, try self.allocator.dupe(u8, name));
            }
        }
        return result;
    }

    /// 根据 requires 与显式授予清单计算本次加载生效的授予集合。
    pub fn resolveGrants(self: *const CapabilityCatalog, requires: anytype, explicit: []const []const u8) !std.ArrayList([]const u8) {
        var grants: std.ArrayList([]const u8) = .empty;
        errdefer {
            for (grants.items) |item| self.allocator.free(item);
            grants.deinit(self.allocator);
        }

        var iterator = requires.iterator();
        while (iterator.next()) |item| {
            const name = item.key_ptr.*;
            const capability = self.find(name) orelse continue;
            const explicitly_granted = blk: {
                for (explicit) |granted| {
                    if (std.mem.eql(u8, granted, name)) break :blk true;
                }
                break :blk false;
            };
            if (capability.default_granted or explicitly_granted) {
                try grants.append(self.allocator, try self.allocator.dupe(u8, name));
            }
        }
        return grants;
    }

    /// 将能力目录序列化为 JSON 字符串，供 /api/capabilities 与 capabilities.get 使用。
    pub fn toJson(self: *const CapabilityCatalog, allocator: std.mem.Allocator) ![]u8 {
        var list = std.ArrayList(CapabilityWire).empty;
        defer list.deinit(allocator);
        for (self.entries.items) |entry| {
            try list.append(allocator, .{
                .name = entry.name,
                .version = entry.version,
                .scope = entry.scope.asText(),
                .binding = entry.binding,
                .default_granted = entry.default_granted,
                .requires_consent = entry.requires_consent,
                .title = entry.title,
                .description = entry.description,
            });
        }
        return std.json.Stringify.valueAlloc(allocator, .{
            .catalog_version = self.catalog_version,
            .capabilities = list.items,
        }, .{});
    }
};

/// JSON 输出用的能力扁平结构。
const CapabilityWire = struct {
    name: []const u8,
    version: []const u8,
    scope: []const u8,
    binding: []const u8,
    default_granted: bool,
    requires_consent: bool,
    title: []const u8,
    description: []const u8,
};

/// 判断宿主能力版本是否满足插件声明的范围，支持 ^、>= 与精确版本。
pub fn versionSatisfies(host_text: []const u8, range_text: []const u8) bool {
    const host = std.SemanticVersion.parse(host_text) catch return false;
    if (std.mem.startsWith(u8, range_text, "^")) {
        const min = std.SemanticVersion.parse(range_text[1..]) catch return false;
        return min.major == host.major and min.order(host) != .gt;
    }
    if (std.mem.startsWith(u8, range_text, ">=")) {
        const min = std.SemanticVersion.parse(range_text[2..]) catch return false;
        return min.order(host) != .gt;
    }
    const exact = std.SemanticVersion.parse(range_text) catch return false;
    return exact.order(host) == .eq;
}

test "能力目录包含 v0 全部能力并可序列化" {
    var catalog = try CapabilityCatalog.init(std.testing.allocator);
    defer catalog.deinit();

    try std.testing.expectEqualStrings("fh-cap:1", catalog.catalog_version);
    try std.testing.expect(catalog.find("ui.drawer") != null);
    try std.testing.expect(catalog.find("ui.model_picker") != null);
    try std.testing.expect(catalog.find("ui.theme") != null);
    try std.testing.expect(catalog.find("config.bridge.pricing") != null);
    try std.testing.expectEqual(Scope.model, catalog.find("tool.register").?.scope);

    const json = try catalog.toJson(std.testing.allocator);
    defer std.testing.allocator.free(json);
    try std.testing.expect(std.mem.indexOf(u8, json, "\"catalog_version\":\"fh-cap:1\"") != null);
}

test "能力兼容性校验覆盖缺失、预留与需确认" {
    var catalog = try CapabilityCatalog.init(std.testing.allocator);
    defer catalog.deinit();

    var requires = std.StringHashMap([]const u8).init(std.testing.allocator);
    defer requires.deinit();
    try requires.put("ui.drawer", "^1.0.0");
    try requires.put("config.bridge.pricing", "^1.0.0");

    var compat = try catalog.evaluate(requires);
    defer compat.deinit();
    try std.testing.expect(compat.ok);
    try std.testing.expectEqual(@as(usize, 0), compat.missing.items.len);
    try std.testing.expectEqual(@as(usize, 1), compat.consent_required.items.len);
    try std.testing.expectEqualStrings("config.bridge.pricing", compat.consent_required.items[0]);

    var grants = try catalog.resolveGrants(requires, &.{"config.bridge.pricing"});
    defer {
        for (grants.items) |item| std.testing.allocator.free(item);
        grants.deinit(std.testing.allocator);
    }
    try std.testing.expectEqual(@as(usize, 2), grants.items.len);

    try requires.put("tool.register", "^1.0.0");
    var blocked = try catalog.evaluate(requires);
    defer blocked.deinit();
    try std.testing.expect(!blocked.ok);
    try std.testing.expectEqual(@as(usize, 1), blocked.missing.items.len);
}

test "版本范围判断覆盖插入符、下界与精确匹配" {
    try std.testing.expect(versionSatisfies("1.4.2", "^1.0.0"));
    try std.testing.expect(!versionSatisfies("2.0.0", "^1.0.0"));
    try std.testing.expect(versionSatisfies("1.4.2", ">=1.2.0"));
    try std.testing.expect(!versionSatisfies("1.1.0", ">=1.2.0"));
    try std.testing.expect(versionSatisfies("1.4.2", "1.4.2"));
}
