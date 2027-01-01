const std = @import("std");
const lifecycle_mod = @import("../core/lifecycle.zig");
const state_mod = @import("../core/state.zig");
const PermissionMode = state_mod.PermissionMode;
const pricing_mod = @import("../core/pricing.zig");
const usage_mod = @import("../core/usage.zig");
const sessions_mod = @import("../core/sessions.zig");
const PricingStore = pricing_mod.PricingStore;
const builtin = @import("builtin");
const test_tmp = if (builtin.os.tag == .macos) "/private/tmp" else "/tmp";
const shared_state = @import("../core/shared_state.zig");
const theme_mod = @import("../core/theme.zig");

const LifecycleManager = lifecycle_mod.LifecycleManager;
const PluginRecord = state_mod.PluginRecord;

/// loopback 响应：状态码、内容类型与响应体。
pub const Response = struct {
    status: std.http.Status,
    body: []u8,

    /// 释放响应体。
    pub fn deinit(self: *Response, allocator: std.mem.Allocator) void {
        allocator.free(self.body);
    }
};

/// 插件 sidecar：仅监听 127.0.0.1，承载生命周期 RPC 与健康检查。
pub const Sidecar = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    manager: *LifecycleManager,
    /// 用量聚合服务（解析会话 journal 并按时间桶/模型聚合，缓存解析结果）。
    usage: usage_mod.UsageService,
    /// 会话投影缓存/索引（列表、用量、搜索共用，有界 LRU + checkpoint）。
    index: *sessions_mod.SessionIndex,
    token: []const u8,
    port: u16,
    /// 共享状态变更事件日志（内存），供主进程按 since 拉取后推送到渲染层。
    state_events: std.ArrayList(StateEvent) = .empty,
    state_event_seq: u64 = 0,
    /// 最大请求体 1 MiB，防止失控客户端占满内存。
    const max_body_bytes: usize = 1024 * 1024;

    /// 处理单个 RPC 请求体，返回 JSON 响应字符串（调用方释放）。
    pub fn dispatch(self: *Sidecar, body: []const u8) ![]u8 {
        const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, body, .{}) catch {
            return self.errorBody("InvalidRequest", "request body is not valid JSON");
        };
        defer parsed.deinit();
        if (parsed.value != .object) return self.errorBody("InvalidRequest", "request must be an object");
        const root = parsed.value.object;
        const method = stringField(root, "method") orelse return self.errorBody("InvalidRequest", "missing method");
        const params = if (root.get("params")) |value| switch (value) {
            .object => |obj| obj,
            else => return self.errorBody("InvalidRequest", "params must be an object"),
        } else try std.json.ObjectMap.init(self.allocator, &.{}, &.{});

        if (std.mem.eql(u8, method, "capabilities.get")) return self.capabilitiesGet();
        if (std.mem.eql(u8, method, "plugin.list")) return self.pluginList();
        if (std.mem.eql(u8, method, "plugin.status")) return self.pluginStatus(params);
        if (std.mem.eql(u8, method, "plugin.install")) return self.pluginInstall(params);
        if (std.mem.eql(u8, method, "plugin.enable")) return self.pluginEnable(params);
        if (std.mem.eql(u8, method, "plugin.disable")) return self.pluginDisable(params);
        if (std.mem.eql(u8, method, "plugin.update")) return self.pluginUpdate(params);
        if (std.mem.eql(u8, method, "plugin.uninstall")) return self.pluginUninstall(params);
        if (std.mem.eql(u8, method, "plugin.setPermission")) return self.pluginSetPermission(params);
        if (std.mem.eql(u8, method, "plugin.call")) return self.pluginCall(params);
        if (std.mem.eql(u8, method, "plugin.reload")) return self.pluginReload(params);
        if (std.mem.eql(u8, method, "state.get")) return self.stateGet(params);
        if (std.mem.eql(u8, method, "state.set")) return self.stateSet(params);
        if (std.mem.eql(u8, method, "state.list")) return self.stateList(params);
        if (std.mem.eql(u8, method, "state.events")) return self.stateEvents(params);
        return self.errorBody("UnknownMethod", method);
    }

    /// 读取一个 HTTP 请求并返回响应，负责令牌校验、路由与 JSON 包装。
    pub fn handleHttp(self: *Sidecar, request_body: []const u8, target: []const u8, token_header: ?[]const u8) !Response {
        if (std.mem.eql(u8, target, "/health")) {
            return .{ .status = .ok, .body = try self.allocator.dupe(u8, "{\"ok\":true}") };
        }
        if (!std.mem.eql(u8, target, "/rpc")) {
            return .{ .status = .not_found, .body = try self.allocator.dupe(u8, "{\"ok\":false,\"error\":{\"code\":\"NotFound\"}}") };
        }
        const presented = token_header orelse "";
        if (!constantTimeEql(presented, self.token)) {
            return .{ .status = .unauthorized, .body = try self.allocator.dupe(u8, "{\"ok\":false,\"error\":{\"code\":\"Unauthorized\"}}") };
        }
        return .{ .status = .ok, .body = try self.dispatch(request_body) };
    }

    /// 启动 loopback 服务：逐连接读取、处理并关闭，确保单连接不阻塞其他请求。
    pub fn serve(self: *Sidecar) !void {
        const address = try std.Io.net.IpAddress.parse("127.0.0.1", self.port);
        var server = try address.listen(self.io, .{ .reuse_address = true });
        defer server.deinit(self.io);
        std.debug.print("{{\"event\":\"listening\",\"address\":\"127.0.0.1:{d}\"}}\n", .{self.port});

        if (builtin.os.tag == .windows) {
            // Windows 没有 POSIX poll：阻塞 accept，每次请求后按当前时刻刷新发布（时钟边界由请求或下一次启动触发）。
            while (true) {
                const stream = server.accept(self.io) catch continue;
                self.serveConnection(stream) catch {};
                stream.close(self.io);
                self.manager.republishPricing();
            }
        } else {
            while (true) {
                // 每 20 秒唤醒一次，为峰谷/日历规则到点重发布生效价。
                var descriptors = [_]std.posix.pollfd{.{
                    .fd = server.socket.handle,
                    .events = std.posix.POLL.IN,
                    .revents = 0,
                }};
                const ready = std.posix.poll(&descriptors, 20_000) catch 0;
                if (ready == 0) {
                    self.manager.republishPricing();
                    continue;
                }
                const stream = server.accept(self.io) catch continue;
                self.serveConnection(stream) catch {};
                stream.close(self.io);
            }
        }
    }

    /// 处理单条连接上的一个 HTTP 请求。
    fn serveConnection(self: *Sidecar, stream: std.Io.net.Stream) !void {
        var in_buffer: [8192]u8 = undefined;
        var out_buffer: [8192]u8 = undefined;
        var in = stream.reader(self.io, &in_buffer);
        var out = stream.writer(self.io, &out_buffer);
        var http_server = std.http.Server.init(&in.interface, &out.interface);
        var req = http_server.receiveHead() catch return;

        const target = try self.allocator.dupe(u8, req.head.target);
        defer self.allocator.free(target);
        const token_header = headerValue(&req, "x-freehand-token");
        const token_copy = if (token_header) |value| try self.allocator.dupe(u8, value) else null;
        defer if (token_copy) |value| self.allocator.free(value);

        var body: []u8 = &.{};
        defer if (body.len > 0) self.allocator.free(body);
        if (req.head.method == .POST) {
            var body_buffer: [4096]u8 = undefined;
            const reader = req.readerExpectNone(&body_buffer);
            body = reader.readAllocShort(self.allocator, max_body_bytes) catch return;
        }

        var response = try self.handleHttp(body, target, token_copy);
        defer response.deinit(self.allocator);
        try req.respond(response.body, .{
            .status = response.status,
            .keep_alive = false,
            .extra_headers = &.{
                .{ .name = "content-type", .value = "application/json; charset=utf-8" },
                .{ .name = "cache-control", .value = "no-store" },
            },
        });
    }

    /// 返回能力目录。
    fn capabilitiesGet(self: *Sidecar) ![]u8 {
        const catalog_json = try self.manager.catalog.toJson(self.allocator);
        defer self.allocator.free(catalog_json);
        return std.fmt.allocPrint(self.allocator, "{{\"ok\":true,\"result\":{s}}}", .{catalog_json});
    }

    /// 列出全部安装记录。
    fn pluginList(self: *Sidecar) ![]u8 {
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        try jw.objectField("ok");
        try jw.write(true);
        try jw.objectField("result");
        try jw.beginArray();
        var it = self.manager.store.records.iterator();
        while (it.next()) |entry| try self.writeRecord(&jw, entry.value_ptr);
        try jw.endArray();
        try jw.endObject();
        return buffer.toOwnedSlice();
    }

    /// 重新加载已安装插件（热替换）：不传 id 时刷新全部；返回刷新后的安装列表。
    fn pluginReload(self: *Sidecar, params: std.json.ObjectMap) ![]u8 {
        if (stringField(params, "id")) |id| {
            self.manager.reload(id) catch |err| return self.errorBody(@errorName(err), @errorName(err));
            return self.pluginList();
        }
        var ids: std.ArrayList([]const u8) = .empty;
        defer {
            for (ids.items) |item| self.allocator.free(item);
            ids.deinit(self.allocator);
        }
        var it = self.manager.store.records.iterator();
        while (it.next()) |entry| try ids.append(self.allocator, try self.allocator.dupe(u8, entry.key_ptr.*));
        for (ids.items) |id| {
            self.manager.reload(id) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        }
        return self.pluginList();
    }

    /// 查询单条安装记录。
    fn pluginStatus(self: *Sidecar, params: std.json.ObjectMap) ![]u8 {
        const id = stringField(params, "id") orelse return self.errorBody("InvalidRequest", "missing id");
        const record = self.manager.getRecord(id) orelse return self.errorBody("NotInstalled", id);
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        try jw.objectField("ok");
        try jw.write(true);
        try jw.objectField("result");
        try self.writeRecord(&jw, record);
        try jw.endObject();
        return buffer.toOwnedSlice();
    }

    /// 安装本地目录包。
    fn pluginInstall(self: *Sidecar, params: std.json.ObjectMap) ![]u8 {
        const source_dir = stringField(params, "source_dir") orelse return self.errorBody("InvalidRequest", "missing source_dir");
        var grants = parseGrants(self.allocator, params) catch return self.errorBody("InvalidRequest", "grants must be a string array");
        defer freeGrants(self.allocator, &grants);
        self.manager.installLocal(source_dir, grants.items) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        var manifest = self.manager.source.readManifest(source_dir) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        defer manifest.deinit();
        return self.recordBody(manifest.id);
    }

    /// 启用插件，可携带本次显式授予清单。
    fn pluginEnable(self: *Sidecar, params: std.json.ObjectMap) ![]u8 {
        const id = stringField(params, "id") orelse return self.errorBody("InvalidRequest", "missing id");
        var grants = parseGrants(self.allocator, params) catch return self.errorBody("InvalidRequest", "grants must be a string array");
        defer freeGrants(self.allocator, &grants);
        self.manager.enable(id, grants.items) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        return self.recordBody(id);
    }

    /// 停用插件并逆序撤销挂载。
    fn pluginDisable(self: *Sidecar, params: std.json.ObjectMap) ![]u8 {
        const id = stringField(params, "id") orelse return self.errorBody("InvalidRequest", "missing id");
        self.manager.disable(id) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        return self.recordBody(id);
    }

    /// 从本地目录更新插件。
    fn pluginUpdate(self: *Sidecar, params: std.json.ObjectMap) ![]u8 {
        const id = stringField(params, "id") orelse return self.errorBody("InvalidRequest", "missing id");
        const source_dir = stringField(params, "source_dir") orelse return self.errorBody("InvalidRequest", "missing source_dir");
        var grants = parseGrants(self.allocator, params) catch return self.errorBody("InvalidRequest", "grants must be a string array");
        defer freeGrants(self.allocator, &grants);
        self.manager.updateLocal(id, source_dir, grants.items) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        return self.recordBody(id);
    }

    /// 卸载插件并删除安装目录与记录。
    fn pluginUninstall(self: *Sidecar, params: std.json.ObjectMap) ![]u8 {
        const id = stringField(params, "id") orelse return self.errorBody("InvalidRequest", "missing id");
        self.manager.uninstall(id) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        return self.allocator.dupe(u8, "{\"ok\":true,\"result\":null}");
    }

    /// 设置插件单个权限模式；插件保持运行，仅同步受限行为。
    fn pluginSetPermission(self: *Sidecar, params: std.json.ObjectMap) ![]u8 {
        const id = stringField(params, "id") orelse return self.errorBody("InvalidRequest", "missing id");
        const capability = stringField(params, "capability") orelse return self.errorBody("InvalidRequest", "missing capability");
        const mode_text = stringField(params, "mode") orelse return self.errorBody("InvalidRequest", "missing mode");
        const mode = PermissionMode.fromText(mode_text) catch return self.errorBody("InvalidPermissionMode", "mode must be allow, ask or deny");
        self.manager.setPermission(id, capability, mode) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        return self.recordBody(id);
    }

    /// 皮肤管理器宿主半（freehand-theme/1）：皮肤目录读写、单激活与当前生效皮肤。
    /// 要求插件已启用、声明 ui.theme 且权限为总是允许；皮肤包是纯数据，不执行脚本。
    fn themeCall(self: *Sidecar, record: *const PluginRecord, manifest: *const @import("../core/manifest.zig").Manifest, method: []const u8, args: std.json.ObjectMap) ![]u8 {
        if (!record.enabled) return self.errorBody("PluginDisabled", "plugin is not enabled");
        if (!manifest.requires.contains("ui.theme")) return self.errorBody("PermissionDenied", "ui.theme");
        if (self.permissionMode(record, "ui.theme") != .allow) return self.errorBody("PermissionDenied", "ui.theme");
        const store = theme_mod.ThemeStore.init(self.allocator, self.io, self.manager.home);

        if (std.mem.eql(u8, method, "theme.spec")) {
            const json = try theme_mod.specJson(self.allocator);
            defer self.allocator.free(json);
            return self.okResult(json);
        }
        if (std.mem.eql(u8, method, "theme.current")) {
            const json = try store.currentJson();
            defer self.allocator.free(json);
            return self.okResult(json);
        }
        if (std.mem.eql(u8, method, "theme.list")) return self.themeListBody(&store);
        if (std.mem.eql(u8, method, "theme.deactivate")) {
            store.deactivate() catch |err| return self.errorBody(@errorName(err), @errorName(err));
            return self.okResult("null");
        }
        if (std.mem.eql(u8, method, "theme.activate")) {
            const id = stringField(args, "id") orelse return self.errorBody("InvalidRequest", "missing id");
            store.activate(id) catch |err| return self.errorBody(@errorName(err), @errorName(err));
            return self.okResult("null");
        }
        if (std.mem.eql(u8, method, "theme.delete")) {
            const id = stringField(args, "id") orelse return self.errorBody("InvalidRequest", "missing id");
            store.remove(id) catch |err| return self.errorBody(@errorName(err), @errorName(err));
            return self.okResult("null");
        }
        if (std.mem.eql(u8, method, "theme.get")) {
            const id = stringField(args, "id") orelse return self.errorBody("InvalidRequest", "missing id");
            var doc = store.read(id) catch |err| return self.errorBody(@errorName(err), @errorName(err));
            defer doc.deinit();
            const json = try theme_mod.docToJson(self.allocator, &doc);
            defer self.allocator.free(json);
            return self.okResult(json);
        }
        if (std.mem.eql(u8, method, "theme.save")) {
            const raw = args.get("theme") orelse return self.errorBody("InvalidRequest", "missing theme");
            const now = try self.nowIso();
            defer self.allocator.free(now);
            var doc = theme_mod.parseDoc(self.allocator, raw, now) catch |err| return self.errorBody(@errorName(err), @errorName(err));
            defer doc.deinit();
            store.save(&doc) catch |err| return self.errorBody(@errorName(err), @errorName(err));
            const json = try theme_mod.docToJson(self.allocator, &doc);
            defer self.allocator.free(json);
            return self.okResult(json);
        }
        if (std.mem.eql(u8, method, "theme.install")) {
            const source = stringField(args, "sourceDir") orelse return self.errorBody("InvalidRequest", "missing sourceDir");
            var doc = store.installDir(source) catch |err| return self.errorBody(@errorName(err), @errorName(err));
            defer doc.deinit();
            const json = try theme_mod.docToJson(self.allocator, &doc);
            defer self.allocator.free(json);
            return self.okResult(json);
        }
        return self.errorBody("UnknownMethod", method);
    }

    /// 当前毫秒级 ISO 时间，供皮肤保存时写入 updatedAt。
    fn nowIso(self: *Sidecar) ![]u8 {
        const millis = std.Io.Timestamp.now(self.io, .real).toMilliseconds();
        const seconds: u64 = @intCast(@divFloor(millis, 1000));
        const ms: u64 = @intCast(@mod(millis, 1000));
        const epoch_seconds = std.time.epoch.EpochSeconds{ .secs = seconds };
        const year_day = epoch_seconds.getEpochDay().calculateYearDay();
        const month_day = year_day.calculateMonthDay();
        const day_seconds = epoch_seconds.getDaySeconds();
        return std.fmt.allocPrint(self.allocator, "{d:0>4}-{d:0>2}-{d:0>2}T{d:0>2}:{d:0>2}:{d:0>2}.{d:0>3}Z", .{
            year_day.year,
            month_day.month.numeric(),
            month_day.day_index + 1,
            day_seconds.getHoursIntoDay(),
            day_seconds.getMinutesIntoHour(),
            day_seconds.getSecondsIntoMinute(),
            ms,
        });
    }

    /// 皮肤列表响应：当前激活 id 与已安装皮肤摘要数组。
    fn themeListBody(self: *Sidecar, store: *const theme_mod.ThemeStore) ![]u8 {
        var items = store.list() catch |err| return self.errorBody(@errorName(err), @errorName(err));
        defer {
            for (items.items) |*item| item.deinit();
            items.deinit(self.allocator);
        }
        const active = try store.activeId();
        defer if (active) |v| self.allocator.free(v);
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        try jw.objectField("active");
        if (active) |id| try jw.write(id) else try jw.write(null);
        try jw.objectField("themes");
        try jw.beginArray();
        for (items.items) |*item| {
            const json = try theme_mod.summaryToJson(self.allocator, item);
            defer self.allocator.free(json);
            const parsed = try std.json.parseFromSlice(std.json.Value, self.allocator, json, .{});
            defer parsed.deinit();
            try jw.write(parsed.value);
        }
        try jw.endArray();
        try jw.endObject();
        const body = try buffer.toOwnedSlice();
        defer self.allocator.free(body);
        return self.okResult(body);
    }

    /// 插件作用域 RPC 入口：第一版承载计价器宿主半（freehand-pricing/1）的数据读写与发布。
    fn pluginCall(self: *Sidecar, params: std.json.ObjectMap) ![]u8 {
        const id = stringField(params, "id") orelse return self.errorBody("InvalidRequest", "missing id");
        const method = stringField(params, "method") orelse return self.errorBody("InvalidRequest", "missing method");
        var empty = try std.json.ObjectMap.init(self.allocator, &.{}, &.{});
        defer empty.deinit(self.allocator);
        const args = if (params.get("params")) |value| switch (value) {
            .object => |obj| obj,
            else => return self.errorBody("InvalidRequest", "params must be an object"),
        } else empty;

        const record = self.manager.getRecord(id) orelse return self.errorBody("NotInstalled", id);
        var manifest = self.readInstalledManifest(id) orelse return self.errorBody("NotInstalled", id);
        defer manifest.deinit();
        // 只读会话/用量查询：不要求计价协议，但要求声明 ui.panel 且权限为 allow。
        const is_sessions_method = std.mem.startsWith(u8, method, "sessions.");
        if (std.mem.eql(u8, method, "usage.query") or is_sessions_method) {
            if (!record.enabled) return self.errorBody("PluginDisabled", "plugin is not enabled");
            if (!manifest.requires.contains("ui.panel")) return self.errorBody("PermissionDenied", "ui.panel");
            if (self.permissionMode(record, "ui.panel") != .allow) return self.errorBody("PermissionDenied", "ui.panel");
            if (is_sessions_method) {
                var arena_state = std.heap.ArenaAllocator.init(self.allocator);
                defer arena_state.deinit();
                const arena = arena_state.allocator();
                const result = if (std.mem.eql(u8, method, "sessions.list"))
                    self.index.listJson(arena, args)
                else if (std.mem.eql(u8, method, "sessions.search"))
                    self.index.searchJson(arena, args)
                else
                    return self.errorBody("UnknownMethod", method);
                const body = result catch |err| return self.errorBody(@errorName(err), @errorName(err));
                return self.okResult(body);
            }
            const now_epoch = std.Io.Timestamp.now(self.io, .real).toSeconds();
            const result = self.usage.query(args, now_epoch) catch |err| return self.errorBody(@errorName(err), @errorName(err));
            defer self.allocator.free(result);
            return self.okResult(result);
        }
        const protocol = manifest.host_protocol orelse "";
        if (std.mem.eql(u8, protocol, "freehand-theme/1")) return self.themeCall(record, &manifest, method, args);
        if (!std.mem.eql(u8, protocol, "freehand-pricing/1")) return self.errorBody("UnknownMethod", method);
        const read_only = std.mem.eql(u8, method, "pricing.state") or std.mem.eql(u8, method, "pricing.connections")
            or std.mem.eql(u8, method, "pricing.access") or std.mem.eql(u8, method, "pricing.resolve")
            or std.mem.eql(u8, method, "pricing.models");
        if (!record.enabled) return self.errorBody("PluginDisabled", "plugin is not enabled");
        const pricing_mode = self.permissionMode(record, "config.bridge.pricing");
        const pricing_allowed = pricing_mode == .allow;
        if (!read_only) {
            if (pricing_mode == .deny) return self.errorBody("PermissionDenied", "config.bridge.pricing");
            // 使用时提示：主进程先弹 Android 式授权框；仅本次允许时由主进程带入 approval=once 重试。
            if (pricing_mode == .ask) {
                const approved_once = if (stringField(args, "approval")) |value| std.mem.eql(u8, value, "once") else false;
                if (!approved_once) return self.permissionRequestBody(id, manifest.title orelse id, "config.bridge.pricing");
            }
        }

        const store_path = try self.manager.pricingDataPath(id);
        defer self.allocator.free(store_path);
        var store = PricingStore.open(self.allocator, self.io, store_path) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        defer store.deinit();

        if (std.mem.eql(u8, method, "pricing.access")) {
            const json = try std.fmt.allocPrint(self.allocator, "{{\"allowed\":{s},\"mode\":\"{s}\"}}", .{
                if (pricing_allowed) "true" else "false", pricing_mode.asText(),
            });
            defer self.allocator.free(json);
            return self.okResult(json);
        }
        if (std.mem.eql(u8, method, "pricing.state")) return self.pricingStateBody(&store);
        if (std.mem.eql(u8, method, "pricing.connections")) return self.pricingConnections();
        if (std.mem.eql(u8, method, "pricing.resolve")) return self.pricingResolve(&store);
        if (std.mem.eql(u8, method, "pricing.models")) return self.pricingModels(args);

        if (std.mem.eql(u8, method, "pricing.setCurrency")) {
            store.setCurrency(args) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        } else if (std.mem.eql(u8, method, "pricing.upsertRate")) {
            const created = store.upsertRate(args) catch |err| return self.errorBody(@errorName(err), @errorName(err));
            self.allocator.free(created);
        } else if (std.mem.eql(u8, method, "pricing.deleteRate")) {
            const target = stringField(args, "id") orelse return self.errorBody("InvalidRequest", "missing id");
            store.deleteRate(target) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        } else if (std.mem.eql(u8, method, "pricing.upsertCalendar")) {
            const created = store.upsertCalendar(args) catch |err| return self.errorBody(@errorName(err), @errorName(err));
            self.allocator.free(created);
        } else if (std.mem.eql(u8, method, "pricing.deleteCalendar")) {
            const target = stringField(args, "id") orelse return self.errorBody("InvalidRequest", "missing id");
            store.deleteCalendar(target) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        } else if (std.mem.eql(u8, method, "pricing.upsertRule")) {
            const created = store.upsertRule(args) catch |err| return self.errorBody(@errorName(err), @errorName(err));
            self.allocator.free(created);
        } else if (std.mem.eql(u8, method, "pricing.deleteRule")) {
            const target = stringField(args, "id") orelse return self.errorBody("InvalidRequest", "missing id");
            store.deleteRule(target) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        } else if (std.mem.eql(u8, method, "pricing.upsertPlan")) {
            const created = store.upsertPlan(args) catch |err| return self.errorBody(@errorName(err), @errorName(err));
            self.allocator.free(created);
        } else if (std.mem.eql(u8, method, "pricing.deletePlan")) {
            const target = stringField(args, "id") orelse return self.errorBody("InvalidRequest", "missing id");
            store.deletePlan(target) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        } else if (std.mem.eql(u8, method, "pricing.upsertModel")) {
            const created = store.upsertModel(args) catch |err| return self.errorBody(@errorName(err), @errorName(err));
            self.allocator.free(created);
        } else if (std.mem.eql(u8, method, "pricing.deleteModel")) {
            const target = stringField(args, "id") orelse return self.errorBody("InvalidRequest", "missing id");
            store.deleteModel(target) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        } else {
            return self.errorBody("UnknownMethod", method);
        }
        self.manager.refreshPricing(id) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        return self.pricingStateBody(&store);
    }

    /// 读取 FreeHand 已配置的连接列表，供计价器选择厂商；只读且不返回密钥等敏感字段。
    fn pricingConnections(self: *Sidecar) ![]u8 {
        const config_path = try std.fmt.allocPrint(self.allocator, "{s}/config.json", .{self.manager.home});
        defer self.allocator.free(config_path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, config_path, self.allocator, .unlimited) catch {
            return self.connectionListBody(&.{});
        };
        defer self.allocator.free(bytes);
        const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, bytes, .{}) catch {
            return self.connectionListBody(&.{});
        };
        defer parsed.deinit();
        if (parsed.value != .object) return self.connectionListBody(&.{});
        var list: std.ArrayList(ConnectionInfo) = .empty;
        defer list.deinit(self.allocator);
        const root = parsed.value.object;
        if (root.get("connections")) |connections| {
            if (connections == .object) {
                var it = connections.object.iterator();
                while (it.next()) |entry| {
                    if (entry.value_ptr.* != .object) continue;
                    const profile = entry.value_ptr.object;
                    const name = stringField(profile, "name") orelse entry.key_ptr.*;
                    var config_obj: ?std.json.ObjectMap = null;
                    if (profile.get("config")) |cfg| {
                        if (cfg == .object) config_obj = cfg.object;
                    }
                    const source = config_obj orelse profile;
                    try list.append(self.allocator, .{
                        .id = entry.key_ptr.*,
                        .name = name,
                        .provider = stringField(source, "provider") orelse "",
                        .api_base = stringField(source, "api_base") orelse "",
                        .model = stringField(source, "model") orelse "",
                    });
                }
            }
        } else if (root.get("model") != null) {
            // 旧式扁平配置：视为固定连接 id "current"。
            try list.append(self.allocator, .{
                .id = "current",
                .name = stringField(root, "provider") orelse "current",
                .provider = stringField(root, "provider") orelse "",
                .api_base = stringField(root, "api_base") orelse "",
                .model = stringField(root, "model") orelse "",
            });
        }
        return self.connectionListBody(list.items);
    }

    /// 计价器解析预览：返回当前时刻每个模型命中的规则与价格表，供界面显示「此刻生效」。
    fn pricingResolve(self: *Sidecar, store: *const PricingStore) ![]u8 {
        const now_epoch = std.Io.Timestamp.now(self.io, .real).toSeconds();
        const report = store.data.resolveReportJson(self.allocator, self.io, now_epoch) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        defer self.allocator.free(report);
        return self.okResult(report);
    }

    /// 模型注册表检索：从 `<home>/models.json` 按关键字过滤模型名，返回最多 30 条候选。
    fn pricingModels(self: *Sidecar, args: std.json.ObjectMap) ![]u8 {
        const models_path = try std.fmt.allocPrint(self.allocator, "{s}/models.json", .{self.manager.home});
        defer self.allocator.free(models_path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, models_path, self.allocator, .unlimited) catch {
            return self.okResult("{\"models\":[]}");
        };
        defer self.allocator.free(bytes);
        const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, bytes, .{}) catch {
            return self.okResult("{\"models\":[]}");
        };
        defer parsed.deinit();
        if (parsed.value != .object) return self.okResult("{\"models\":[]}");
        const registry = if (parsed.value.object.get("models")) |value| switch (value) {
            .object => |obj| obj,
            else => return self.okResult("{\"models\":[]}"),
        } else return self.okResult("{\"models\":[]}");
        const query = stringField(args, "query") orelse "";
        var needle_buffer: [128]u8 = undefined;
        const needle_text = query[0..@min(query.len, needle_buffer.len)];
        for (needle_text, 0..) |c, index| needle_buffer[index] = std.ascii.toLower(c);
        const needle = needle_buffer[0..needle_text.len];

        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        try jw.objectField("models");
        try jw.beginArray();
        var emitted: usize = 0;
        var it = registry.iterator();
        while (it.next()) |entry| {
            if (emitted >= 30) break;
            const model_name = entry.key_ptr.*;
            var lowered: [256]u8 = undefined;
            const slice = model_name[0..@min(model_name.len, lowered.len)];
            for (slice, 0..) |c, index| lowered[index] = std.ascii.toLower(c);
            if (needle.len > 0 and std.mem.indexOf(u8, lowered[0..slice.len], needle) == null) continue;
            try jw.beginObject();
            try jw.objectField("model");
            try jw.write(model_name);
            if (entry.value_ptr.* == .object) {
                const info = entry.value_ptr.object;
                if (stringField(info, "display_name")) |display| {
                    try jw.objectField("displayName");
                    try jw.write(display);
                }
                if (info.get("pricing")) |pricing_value| {
                    if (pricing_value == .object) {
                        const pricing_obj = pricing_value.object;
                        try jw.objectField("pricing");
                        try jw.beginObject();
                        if (jsonNumber(pricing_obj.get("input"))) |input| {
                            try jw.objectField("input");
                            try jw.write(input);
                        }
                        if (jsonNumber(pricing_obj.get("output"))) |output| {
                            try jw.objectField("output");
                            try jw.write(output);
                        }
                        try jw.endObject();
                    }
                }
            }
            try jw.endObject();
            emitted += 1;
        }
        try jw.endArray();
        try jw.endObject();
        const inner = try buffer.toOwnedSlice();
        defer self.allocator.free(inner);
        return self.okResult(inner);
    }

    /// 将连接列表包装为 ok 响应。
    fn connectionListBody(self: *Sidecar, items: []const ConnectionInfo) ![]u8 {
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        try jw.objectField("ok");
        try jw.write(true);
        try jw.objectField("result");
        try jw.beginObject();
        try jw.objectField("connections");
        try jw.beginArray();
        for (items) |item| {
            try jw.beginObject();
            try jw.objectField("id");
            try jw.write(item.id);
            try jw.objectField("name");
            try jw.write(item.name);
            try jw.objectField("provider");
            try jw.write(item.provider);
            try jw.objectField("apiBase");
            try jw.write(item.api_base);
            try jw.objectField("model");
            try jw.write(item.model);
            try jw.endObject();
        }
        try jw.endArray();
        try jw.endObject();
        try jw.endObject();
        return buffer.toOwnedSlice();
    }

    /// 共享状态目录：`<home>/marketplace/state`。
    fn stateRoot(self: *Sidecar) ![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}/marketplace/state", .{self.manager.home});
    }

    /// 校验插件共享状态能力模式：deny 拒绝，ask 在写操作时返回授权请求，allow 放行。
    fn statePermission(self: *Sidecar, plugin_id: []const u8, capability: []const u8, for_write: bool, args: std.json.ObjectMap) !?[]u8 {
        const record = self.manager.getRecord(plugin_id) orelse return try self.errorBody("NotInstalled", plugin_id);
        if (!record.enabled) return try self.errorBody("PluginDisabled", "plugin is not enabled");
        const mode = self.permissionMode(record, capability);
        if (mode == .deny) return try self.errorBody("PermissionDenied", capability);
        if (for_write and mode == .ask) {
            const approved_once = if (stringField(args, "approval")) |value| std.mem.eql(u8, value, "once") else false;
            if (!approved_once) {
                var manifest = self.readInstalledManifest(plugin_id) orelse return try self.errorBody("NotInstalled", plugin_id);
                defer manifest.deinit();
                return try self.permissionRequestBody(plugin_id, manifest.title orelse plugin_id, capability);
            }
        }
        return null;
    }

    /// 读取一个共享状态命名空间；插件需启用且有读取权限。
    fn stateGet(self: *Sidecar, params: std.json.ObjectMap) ![]u8 {
        const plugin_id = stringField(params, "plugin_id") orelse return self.errorBody("InvalidRequest", "missing plugin_id");
        const namespace = stringField(params, "namespace") orelse return self.errorBody("InvalidRequest", "missing namespace");
        if (try self.statePermission(plugin_id, "state.shared.read", false, params)) |denied| return denied;
        const root = try self.stateRoot();
        defer self.allocator.free(root);
        var entry = (shared_state.read(self.allocator, self.io, root, namespace) catch |err| return self.errorBody(@errorName(err), @errorName(err))) orelse {
            return self.okResult("null");
        };
        defer entry.deinit();
        const json = try std.fmt.allocPrint(self.allocator, "{{\"namespace\":\"{s}\",\"owner\":\"{s}\",\"revision\":{d},\"updatedAt\":\"{s}\",\"value\":{s}}}", .{
            entry.namespace, entry.owner, entry.revision, entry.updated_at, entry.value_json,
        });
        defer self.allocator.free(json);
        return self.okResult(json);
    }

    /// 写入自己的共享状态命名空间；成功后记录变更事件。
    fn stateSet(self: *Sidecar, params: std.json.ObjectMap) ![]u8 {
        const plugin_id = stringField(params, "plugin_id") orelse return self.errorBody("InvalidRequest", "missing plugin_id");
        const namespace = stringField(params, "namespace") orelse return self.errorBody("InvalidRequest", "missing namespace");
        const value = params.get("value") orelse return self.errorBody("InvalidRequest", "missing value");
        if (try self.statePermission(plugin_id, "state.shared.write", true, params)) |denied| return denied;
        var expected: ?u64 = null;
        if (params.get("expectedRevision")) |raw| {
            expected = switch (raw) {
                .integer => |v| if (v >= 0) @intCast(v) else return self.errorBody("InvalidRequest", "expectedRevision must be >= 0"),
                else => return self.errorBody("InvalidRequest", "expectedRevision must be an integer"),
            };
        }
        const root = try self.stateRoot();
        defer self.allocator.free(root);
        var entry = shared_state.write(self.allocator, self.io, root, plugin_id, namespace, value, expected) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        defer entry.deinit();
        try self.recordStateEvent(namespace, entry.revision, plugin_id);
        const json = try std.fmt.allocPrint(self.allocator, "{{\"namespace\":\"{s}\",\"owner\":\"{s}\",\"revision\":{d},\"updatedAt\":\"{s}\"}}", .{
            entry.namespace, entry.owner, entry.revision, entry.updated_at,
        });
        defer self.allocator.free(json);
        return self.okResult(json);
    }

    /// 列出全部共享状态命名空间摘要。
    fn stateList(self: *Sidecar, params: std.json.ObjectMap) ![]u8 {
        const plugin_id = stringField(params, "plugin_id") orelse return self.errorBody("InvalidRequest", "missing plugin_id");
        if (try self.statePermission(plugin_id, "state.shared.read", false, params)) |denied| return denied;
        const root = try self.stateRoot();
        defer self.allocator.free(root);
        var items = shared_state.list(self.allocator, self.io, root) catch |err| return self.errorBody(@errorName(err), @errorName(err));
        defer {
            for (items.items) |*item| item.deinit();
            items.deinit(self.allocator);
        }
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginArray();
        for (items.items) |item| {
            try jw.beginObject();
            try jw.objectField("namespace");
            try jw.write(item.namespace);
            try jw.objectField("owner");
            try jw.write(item.owner);
            try jw.objectField("revision");
            try jw.write(item.revision);
            try jw.endObject();
        }
        try jw.endArray();
        const body = try buffer.toOwnedSlice();
        defer self.allocator.free(body);
        return self.okResult(body);
    }

    /// 记录一次共享状态变更事件。
    fn recordStateEvent(self: *Sidecar, namespace: []const u8, revision: u64, owner: []const u8) !void {
        self.state_event_seq += 1;
        const event = StateEvent{
            .seq = self.state_event_seq,
            .namespace = try self.allocator.dupe(u8, namespace),
            .revision = revision,
            .owner = try self.allocator.dupe(u8, owner),
        };
        try self.state_events.append(self.allocator, event);
        if (self.state_events.items.len > 256) {
            const removed = self.state_events.orderedRemove(0);
            self.allocator.free(removed.namespace);
            self.allocator.free(removed.owner);
        }
    }

    /// 返回 since 之后的变更事件与当前序号，主进程据此推送渲染层。
    fn stateEvents(self: *Sidecar, params: std.json.ObjectMap) ![]u8 {
        var since: u64 = 0;
        if (params.get("since")) |raw| {
            since = switch (raw) {
                .integer => |v| if (v >= 0) @intCast(v) else 0,
                else => 0,
            };
        }
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        try jw.objectField("seq");
        try jw.write(self.state_event_seq);
        try jw.objectField("events");
        try jw.beginArray();
        for (self.state_events.items) |event| {
            if (event.seq <= since) continue;
            try jw.beginObject();
            try jw.objectField("seq");
            try jw.write(event.seq);
            try jw.objectField("namespace");
            try jw.write(event.namespace);
            try jw.objectField("revision");
            try jw.write(event.revision);
            try jw.objectField("owner");
            try jw.write(event.owner);
            try jw.endObject();
        }
        try jw.endArray();
        try jw.endObject();
        const body = try buffer.toOwnedSlice();
        defer self.allocator.free(body);
        return self.okResult(body);
    }

    /// 返回授权询问请求：主进程据此弹出 Android 式权限框，用户允许后重试原调用。
    fn permissionRequestBody(self: *Sidecar, plugin_id: []const u8, plugin_title: []const u8, capability: []const u8) ![]u8 {
        const entry = self.manager.catalog.find(capability);
        const cap_title = if (entry) |item| item.title else capability;
        const cap_desc = if (entry) |item| item.description else "";
        const request_id = try std.fmt.allocPrint(self.allocator, "{s}:{d}", .{ capability, std.Io.Timestamp.now(self.io, .real).toMilliseconds() });
        defer self.allocator.free(request_id);
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        try jw.objectField("ok");
        try jw.write(true);
        try jw.objectField("result");
        try jw.beginObject();
        try jw.objectField("permissionRequest");
        try jw.beginObject();
        try jw.objectField("requestId");
        try jw.write(request_id);
        try jw.objectField("pluginId");
        try jw.write(plugin_id);
        try jw.objectField("pluginTitle");
        try jw.write(plugin_title);
        try jw.objectField("capability");
        try jw.write(capability);
        try jw.objectField("title");
        try jw.write(cap_title);
        try jw.objectField("description");
        try jw.write(cap_desc);
        try jw.endObject();
        try jw.endObject();
        try jw.endObject();
        return buffer.toOwnedSlice();
    }

    /// 包装一段已有 JSON 为 ok 响应。
    fn okResult(self: *Sidecar, json: []const u8) ![]u8 {
        return std.fmt.allocPrint(self.allocator, "{{\"ok\":true,\"result\":{s}}}", .{json});
    }

    /// 返回带当前五集合状态的 ok 响应。
    fn pricingStateBody(self: *Sidecar, store: *const PricingStore) ![]u8 {
        const state = try store.stateJson();
        defer self.allocator.free(state);
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        try buffer.writer.writeAll("{\"ok\":true,\"result\":");
        try buffer.writer.writeAll(state);
        try buffer.writer.writeAll("}");
        return buffer.toOwnedSlice();
    }

    /// 构造单条安装记录的 ok 响应。
    fn recordBody(self: *Sidecar, id: []const u8) ![]u8 {
        const record = self.manager.getRecord(id) orelse return self.errorBody("NotInstalled", id);
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        try jw.objectField("ok");
        try jw.write(true);
        try jw.objectField("result");
        try self.writeRecord(&jw, record);
        try jw.endObject();
        return buffer.toOwnedSlice();
    }

    /// 构造统一错误响应体。
    fn errorBody(self: *Sidecar, code: []const u8, message: []const u8) ![]u8 {
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        try jw.objectField("ok");
        try jw.write(false);
        try jw.objectField("error");
        try jw.beginObject();
        try jw.objectField("code");
        try jw.write(code);
        try jw.objectField("message");
        try jw.write(message);
        try jw.endObject();
        try jw.endObject();
        return buffer.toOwnedSlice();
    }

    /// 将安装记录写入 JSON 对象，并附带已安装清单的 requires 与需确认能力，供界面展示。
    fn writeRecord(self: *Sidecar, jw: *std.json.Stringify, record: *const PluginRecord) !void {
        try jw.beginObject();
        try jw.objectField("id");
        try jw.write(record.id);
        try jw.objectField("version");
        try jw.write(record.version);
        try jw.objectField("source_path");
        try jw.write(record.source_path);
        try jw.objectField("sha256");
        try jw.write(record.sha256);
        try jw.objectField("enabled");
        try jw.write(record.enabled);
        try jw.objectField("grants");
        try jw.write(record.grants.items);
        try jw.objectField("status");
        try jw.write(record.status.asText());
        if (record.previous_version) |v| {
            try jw.objectField("previous_version");
            try jw.write(v);
        }
        if (record.last_error) |v| {
            try jw.objectField("last_error");
            try jw.write(v);
        }
        if (self.readInstalledManifest(record.id)) |loaded| {
            var manifest = loaded;
            defer manifest.deinit();
            try jw.objectField("title");
            try jw.write(manifest.title orelse manifest.id);
            try jw.objectField("description");
            try jw.write(manifest.description orelse "");
            try jw.objectField("has_settings_ui");
            try jw.write(manifest.ui_entry != null and manifest.requires.contains("ui.settings"));
            try jw.objectField("ui_panels");
            try jw.write(manifest.ui_panels.items);
            try jw.objectField("has_ui_entry");
            try jw.write(manifest.ui_entry != null);
            if (manifest.host_protocol) |protocol| {
                try jw.objectField("host_protocol");
                try jw.write(protocol);
            }
            try jw.objectField("requires");
            try jw.beginObject();
            var it = manifest.requires.iterator();
            while (it.next()) |entry| {
                try jw.objectField(entry.key_ptr.*);
                try jw.write(entry.value_ptr.*);
            }
            try jw.endObject();
            try jw.objectField("permissions");
            try jw.beginArray();
            var perm_it = manifest.requires.iterator();
            while (perm_it.next()) |entry| {
                try jw.beginObject();
                try jw.objectField("name");
                try jw.write(entry.key_ptr.*);
                try jw.objectField("mode");
                try jw.write(self.permissionMode(record, entry.key_ptr.*).asText());
                try jw.endObject();
            }
            try jw.endArray();
            if (self.manager.catalog.evaluate(manifest.requires)) |value| {
                var compat = value;
                defer compat.deinit();
                try jw.objectField("consent_required");
                try jw.write(compat.consent_required.items);
            } else |_| {}
        }
        try jw.endObject();
    }

    /// 读取插件某能力的当前模式；旧记录未保存模式时按能力目录默认与授予清单推导。
    fn permissionMode(self: *Sidecar, record: *const PluginRecord, capability: []const u8) PermissionMode {
        if (record.modeOf(capability)) |mode| return mode;
        const entry = self.manager.catalog.find(capability) orelse return .ask;
        if (entry.default_granted) return .allow;
        if (containsString(record.grants.items, capability)) return .allow;
        return if (entry.requires_consent) .ask else .allow;
    }

    /// 从已安装目录读取插件清单，失败时返回 null，不影响列表接口。
    fn readInstalledManifest(self: *Sidecar, id: []const u8) ?@import("../core/manifest.zig").Manifest {
        const dir = std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ self.manager.plugins_root, id }) catch return null;
        defer self.allocator.free(dir);
        return self.manager.source.readManifest(dir) catch null;
    }
};

/// 解析 params.grants 字符串数组，缺省为空。
fn parseGrants(allocator: std.mem.Allocator, params: std.json.ObjectMap) !std.ArrayList([]const u8) {
    var grants: std.ArrayList([]const u8) = .empty;
    const value = params.get("grants") orelse return grants;
    if (value != .array) return error.InvalidGrants;
    for (value.array.items) |item| {
        if (item != .string) return error.InvalidGrants;
        try grants.append(allocator, try allocator.dupe(u8, item.string));
    }
    return grants;
}

/// 释放授予清单副本。
fn freeGrants(allocator: std.mem.Allocator, grants: *std.ArrayList([]const u8)) void {
    for (grants.items) |item| allocator.free(item);
    grants.deinit(allocator);
}

/// 读取 JSON 对象中的字符串字段。
/// 读取 JSON 数值（整数或浮点）；其它类型返回 null。
fn jsonNumber(value: ?std.json.Value) ?f64 {
    const raw = value orelse return null;
    return switch (raw) {
        .integer => |v| @floatFromInt(v),
        .float => |v| v,
        else => null,
    };
}

fn stringField(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .string => |text| text,
        else => null,
    };
}

/// 常量时间比较令牌，避免时序侧信道。
fn constantTimeEql(a: []const u8, b: []const u8) bool {
    if (a.len != b.len) return false;
    var diff: u8 = 0;
    for (a, b) |x, y| diff |= x ^ y;
    return diff == 0;
}

/// 按名称读取请求头，值仅在请求体读取前有效。
fn headerValue(req: *std.http.Server.Request, name: []const u8) ?[]const u8 {
    var it = req.iterateHeaders();
    while (it.next()) |header| {
        if (std.ascii.eqlIgnoreCase(header.name, name)) return header.value;
    }
    return null;
}

/// 测试用 sidecar 环境：堆上持有 Threaded 与 LifecycleManager，避免值拷贝。
const SidecarTestEnv = struct {
    allocator: std.mem.Allocator,
    threaded: *std.Io.Threaded,
    io: std.Io,
    manager: *LifecycleManager,
    sidecar: Sidecar,
    root: []const u8,

    fn init(root: []const u8) !SidecarTestEnv {
        const allocator = std.testing.allocator;
        const threaded = try allocator.create(std.Io.Threaded);
        threaded.* = std.Io.Threaded.init(allocator, .{});
        const io = threaded.io();
        std.Io.Dir.cwd().deleteTree(io, root) catch {};

        const manager = try allocator.create(LifecycleManager);
        manager.* = try LifecycleManager.init(allocator, io, root, "0.2.0");
        const index = try allocator.create(sessions_mod.SessionIndex);
        index.* = try sessions_mod.SessionIndex.init(allocator, io, test_tmp ++ "/fh-usage-test-home");
        return .{
            .allocator = allocator,
            .threaded = threaded,
            .io = io,
            .manager = manager,
            .sidecar = .{ .allocator = allocator, .io = io, .manager = manager, .index = index, .usage = usage_mod.UsageService.init(allocator, io, test_tmp ++ "/fh-usage-test-home", null, index) catch unreachable, .token = "secret-token", .port = 0 },
            .root = root,
        };
    }

    fn deinit(self: *SidecarTestEnv) void {
        self.sidecar.usage.deinit();
        self.sidecar.index.deinit();
        self.allocator.destroy(self.sidecar.index);
        self.manager.deinit();
        self.allocator.destroy(self.manager);
        std.Io.Dir.cwd().deleteTree(self.io, self.root) catch {};
        self.threaded.deinit();
        self.allocator.destroy(self.threaded);
    }
};

test "sidecar HTTP 入口校验令牌并路由健康检查" {
    var env = try SidecarTestEnv.init(test_tmp ++ "/fh_sidecar_http");
    defer env.deinit();

    var health = try env.sidecar.handleHttp("", "/health", null);
    defer health.deinit(env.allocator);
    try std.testing.expectEqual(std.http.Status.ok, health.status);

    var denied = try env.sidecar.handleHttp("{\"method\":\"plugin.list\"}", "/rpc", "wrong");
    defer denied.deinit(env.allocator);
    try std.testing.expectEqual(std.http.Status.unauthorized, denied.status);

    var ok = try env.sidecar.handleHttp("{\"method\":\"plugin.list\"}", "/rpc", "secret-token");
    defer ok.deinit(env.allocator);
    try std.testing.expectEqual(std.http.Status.ok, ok.status);
    try std.testing.expect(std.mem.indexOf(u8, ok.body, "\"ok\":true") != null);
}

test "sidecar RPC 覆盖能力目录与本地包完整生命周期" {
    var env = try SidecarTestEnv.init(test_tmp ++ "/fh_sidecar_rpc");
    defer env.deinit();

    const pkg_dir = try std.fmt.allocPrint(env.allocator, "{s}/pkg", .{env.root});
    defer env.allocator.free(pkg_dir);
    const ui_dir = try std.fmt.allocPrint(env.allocator, "{s}/ui", .{pkg_dir});
    defer env.allocator.free(ui_dir);
    try std.Io.Dir.cwd().createDirPath(env.io, ui_dir);
    const manifest_path = try std.fmt.allocPrint(env.allocator, "{s}/manifest.json", .{pkg_dir});
    defer env.allocator.free(manifest_path);
    try std.Io.Dir.cwd().writeFile(env.io, .{
        .sub_path = manifest_path,
        .data =
        \\{"id":"price-manager","version":"1.0.0","engines":{"freehand":">=0.2.0"},
        \\ "requires":{"ui.drawer":"^1.0.0","config.bridge.pricing":"^1.0.0"},"ui":{"entry":"ui/index.js"}}
        ,
    });

    const caps = try env.sidecar.dispatch("{\"method\":\"capabilities.get\"}");
    defer env.allocator.free(caps);
    try std.testing.expect(std.mem.indexOf(u8, caps, "fh-cap:1") != null);
    try std.testing.expect(std.mem.indexOf(u8, caps, "config.bridge.pricing") != null);

    const install_request = try std.fmt.allocPrint(env.allocator, "{{\"method\":\"plugin.install\",\"params\":{{\"source_dir\":\"{s}\"}}}}", .{pkg_dir});
    defer env.allocator.free(install_request);
    const installed = try env.sidecar.dispatch(install_request);
    defer env.allocator.free(installed);
    try std.testing.expect(std.mem.indexOf(u8, installed, "\"status\":\"installed\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, installed, "\"requires\":{") != null);
    try std.testing.expect(std.mem.indexOf(u8, installed, "\"consent_required\":[\"config.bridge.pricing\"]") != null);

    // 未授权也可启用，只是敏感能力处于“使用时提示”且不生效。
    const enabled_ask = try env.sidecar.dispatch("{\"method\":\"plugin.enable\",\"params\":{\"id\":\"price-manager\"}}");
    defer env.allocator.free(enabled_ask);
    try std.testing.expect(std.mem.indexOf(u8, enabled_ask, "\"status\":\"active\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, enabled_ask, "\"grants\":[\"ui.drawer\"]") != null);
    try std.testing.expect(std.mem.indexOf(u8, enabled_ask, "\"permissions\":[") != null);
    try std.testing.expect(std.mem.indexOf(u8, enabled_ask, "\"mode\":\"ask\"") != null);

    // 切换为总是允许后授予清单更新，插件保持 active。
    const allowed = try env.sidecar.dispatch("{\"method\":\"plugin.setPermission\",\"params\":{\"id\":\"price-manager\",\"capability\":\"config.bridge.pricing\",\"mode\":\"allow\"}}");
    defer env.allocator.free(allowed);
    try std.testing.expect(std.mem.indexOf(u8, allowed, "\"status\":\"active\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, allowed, "\"mode\":\"allow\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, allowed, "\"grants\":[\"ui.drawer\",\"config.bridge.pricing\"]") != null);

    const bad_mode = try env.sidecar.dispatch("{\"method\":\"plugin.setPermission\",\"params\":{\"id\":\"price-manager\",\"capability\":\"config.bridge.pricing\",\"mode\":\"sometimes\"}}");
    defer env.allocator.free(bad_mode);
    try std.testing.expect(std.mem.indexOf(u8, bad_mode, "InvalidPermissionMode") != null);

    const listed = try env.sidecar.dispatch("{\"method\":\"plugin.list\"}");
    defer env.allocator.free(listed);
    try std.testing.expect(std.mem.indexOf(u8, listed, "price-manager") != null);

    const disabled = try env.sidecar.dispatch("{\"method\":\"plugin.disable\",\"params\":{\"id\":\"price-manager\"}}");
    defer env.allocator.free(disabled);
    try std.testing.expect(std.mem.indexOf(u8, disabled, "\"status\":\"installed\"") != null);

    const removed = try env.sidecar.dispatch("{\"method\":\"plugin.uninstall\",\"params\":{\"id\":\"price-manager\"}}");
    defer env.allocator.free(removed);
    try std.testing.expect(std.mem.indexOf(u8, removed, "\"ok\":true") != null);

    const missing = try env.sidecar.dispatch("{\"method\":\"plugin.status\",\"params\":{\"id\":\"price-manager\"}}");
    defer env.allocator.free(missing);
    try std.testing.expect(std.mem.indexOf(u8, missing, "NotInstalled") != null);

    const bad = try env.sidecar.dispatch("not json");
    defer env.allocator.free(bad);
    try std.testing.expect(std.mem.indexOf(u8, bad, "InvalidRequest") != null);
}

/// 判断字符串列表中是否包含目标字符串。
fn containsString(items: []const []const u8, target: []const u8) bool {
    for (items) |item| {
        if (std.mem.eql(u8, item, target)) return true;
    }
    return false;
}

/// 计价器选择厂商时使用的 FreeHand 连接摘要。
const ConnectionInfo = struct {
    id: []const u8,
    name: []const u8,
    provider: []const u8,
    api_base: []const u8,
    model: []const u8,
};

/// 共享状态变更事件。
const StateEvent = struct {
    seq: u64,
    namespace: []const u8,
    revision: u64,
    owner: []const u8,
};
