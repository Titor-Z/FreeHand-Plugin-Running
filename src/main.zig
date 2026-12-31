const std = @import("std");
const runtime = @import("runtime");

/// sidecar 命令行参数解析结果。
const Options = struct {
    home: []const u8,
    port: u16,
    token: []const u8,
    freehand_version: []const u8,
};

/// 入口：加载生命周期核心、恢复启用插件并启动 loopback RPC 服务。
pub fn main(init: std.process.Init) !void {
    const allocator = init.gpa;
    const args = try init.minimal.args.toSlice(init.arena.allocator());
    const options = parseOptions(args, init.environ_map) catch |err| {
        std.debug.print("freehand-plugin-running: {s}\n", .{@errorName(err)});
        std.process.exit(2);
    };

    const manager = try allocator.create(runtime.lifecycle.LifecycleManager);
    defer allocator.destroy(manager);
    manager.* = try runtime.lifecycle.LifecycleManager.init(allocator, init.io, options.home, options.freehand_version);
    defer manager.deinit();

    // 计价器发布文件位于真实用户主目录的 .FreeHand 下；冒烟测试可用环境变量改到临时目录。
    if (init.environ_map.get("FREEHAND_PRICING_PUBLISH_DIR")) |override_dir| {
        try manager.setPublishRoot(override_dir);
    } else if (init.environ_map.get("HOME")) |user_home| {
        const publish_root = try std.fmt.allocPrint(allocator, "{s}/.FreeHand", .{user_home});
        defer allocator.free(publish_root);
        try manager.setPublishRoot(publish_root);
    }

    // 应用启动时恢复启用态插件，单个失败不阻塞其余插件。
    _ = try manager.restore();

    // 会话投影索引先于用量服务创建并保持地址稳定（用量服务持有其指针）。
    const session_index = try allocator.create(runtime.sessions.SessionIndex);
    session_index.* = try runtime.sessions.SessionIndex.init(allocator, init.io, options.home);
    defer {
        session_index.deinit();
        allocator.destroy(session_index);
    }
    var sidecar = runtime.sidecar.Sidecar{
        .allocator = allocator,
        .io = init.io,
        .manager = manager,
        .index = session_index,
        .usage = try runtime.usage.UsageService.init(allocator, init.io, options.home, manager.publish_root, session_index),
        .token = options.token,
        .port = options.port,
    };
    defer sidecar.usage.deinit();
    try sidecar.serve();
}

/// 解析命令行参数：--home、--port、--token、--freehand-version。
fn parseOptions(args: []const [:0]const u8, environ: *std.process.Environ.Map) !Options {
    var home: ?[]const u8 = null;
    var port: u16 = 48231;
    var token: ?[]const u8 = null;
    var version: []const u8 = "0.2.0";

    var i: usize = 1;
    while (i < args.len) : (i += 1) {
        const arg = args[i];
        const next: ?[]const u8 = if (i + 1 < args.len) args[i + 1] else null;
        if (std.mem.eql(u8, arg, "--home")) {
            home = next orelse return error.MissingHome;
            i += 1;
        } else if (std.mem.eql(u8, arg, "--port")) {
            port = try std.fmt.parseInt(u16, next orelse return error.MissingPort, 10);
            i += 1;
        } else if (std.mem.eql(u8, arg, "--token")) {
            token = next orelse return error.MissingToken;
            i += 1;
        } else if (std.mem.eql(u8, arg, "--freehand-version")) {
            version = next orelse return error.MissingVersion;
            i += 1;
        }
    }

    const resolved_home = home orelse environ.get("FREEHAND_HOME") orelse return error.MissingHome;
    const resolved_token = token orelse environ.get("FREEHAND_PLUGIN_TOKEN") orelse return error.MissingToken;
    if (resolved_token.len < 8) return error.TokenTooShort;
    return .{ .home = resolved_home, .port = port, .token = resolved_token, .freehand_version = version };
}
