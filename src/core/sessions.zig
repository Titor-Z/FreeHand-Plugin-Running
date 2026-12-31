// 会话投影缓存/索引（Zig sidecar 侧）：一次解析 journal 得到会话摘要、用量事件与可搜索文本，
// 后续列表/用量/搜索只读缓存（文件未变时零日志读取，追加时只读新增字节）；缓存按 LRU 与容量上限有界，
// 并把投影持久化为 checkpoint，重启后未变化的会话也无需重读日志。
const std = @import("std");
const builtin = @import("builtin");
const test_tmp = if (builtin.os.tag == .macos) "/private/tmp" else "/tmp";
const pricing = @import("pricing.zig");

/// checkpoint 格式版本：事件字段变化（新增币种 / 费用分项）时递增，旧缓存自动失效并全量重解析。
pub const CHECKPOINT_VERSION: u32 = 2;
/// 内存缓存上限：会话数、事件总数、可搜索文本字节数。
pub const MAX_SESSIONS: usize = 64;
pub const MAX_EVENTS: usize = 100_000;
pub const MAX_SEARCH_BYTES: usize = 16 * 1024 * 1024;
/// 单条可搜索消息的存储上限与最后一条用户消息预览上限（字节）。
const MAX_SEGMENT_TEXT: usize = 4096;
const MAX_LAST_USER: usize = 240;

/// 费率（每 token）：来自会话 config.pricing_per_token 或发布文件条目。
pub const Rates = struct {
    input: f64,
    cached: f64,
    cache_write: f64,
    output: f64,
};

/// 一条调用事件（与 usage.zig 的事件字段一致，供用量聚合直接复用）。
pub const UsageEvent = struct {
    ts: i64,
    model: []u8,
    calls: u32,
    cached: u64,
    plain: u64,
    written: u64,
    output: u64,
    cost: f64,
    cost_known: bool,
    /// 事件自带币种符号（网关回传 cost_currency 映射而来，空串表示沿用发布文件币种）。
    currency: []const u8 = "",
    /// 网关回传的费用分项（顺序：输入未命中、输入命中、缓存写、输出）；has_cost_parts 为真时构成直接使用。
    cost_parts: [4]f64 = .{ 0, 0, 0, 0 },
    has_cost_parts: bool = false,
};

/// 可搜索文本片段：ts 为事件时间，role 为 0 用户 / 1 助手，text 为截断后的消息正文。
pub const SearchSegment = struct {
    ts: i64,
    role: u8,
    text: []u8,
};

/// 单个会话的投影：摘要 + 用量事件 + 可搜索片段 + 文件指纹。
pub const SessionProjection = struct {
    id: []u8,
    title: []u8,
    created: []u8,
    cwd: []u8,
    project: []u8,
    model: []u8,
    connection_id: []u8,
    service: []u8,
    rates: ?Rates = null,
    calls: u64 = 0,
    cost: f64 = 0,
    cached: u64 = 0,
    plain: u64 = 0,
    written: u64 = 0,
    output: u64 = 0,
    user_messages: u64 = 0,
    assistant_messages: u64 = 0,
    tool_calls: u64 = 0,
    last_user: []u8,
    last_ts: i64 = 0,
    events: std.ArrayList(UsageEvent) = .empty,
    segments: std.ArrayList(SearchSegment) = .empty,
    journal_mtime_ms: i64 = -1,
    journal_size: u64 = 0,
    parse_offset: u64 = 0,
    config_mtime_ms: i64 = -1,
    config_size: u64 = 0,
    session_mtime_ms: i64 = -1,
    session_size: u64 = 0,
    last_used: u64 = 0,

    /// 释放投影拥有的全部内存。
    fn deinit(self: *SessionProjection, allocator: std.mem.Allocator) void {
        allocator.free(self.id);
        allocator.free(self.title);
        allocator.free(self.created);
        allocator.free(self.cwd);
        allocator.free(self.project);
        allocator.free(self.model);
        allocator.free(self.connection_id);
        allocator.free(self.service);
        allocator.free(self.last_user);
        freeEvents(allocator, self.events.items);
        self.events.deinit(allocator);
        freeSegments(allocator, self.segments.items);
        self.segments.deinit(allocator);
    }

};

/// 会话投影缓存/索引：持有全部投影并负责刷新、有界淘汰与 checkpoint 持久化。
pub const SessionIndex = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    home: []u8,
    checkpoint_path: []u8,
    items: std.ArrayList(SessionProjection) = .empty,
    clock: u64 = 0,
    dirty: bool = false,
    checkpoint_loaded: bool = false,

    /// 创建索引：载入 checkpoint（仅还原元数据与投影，指纹在刷新时校验）。
    pub fn init(allocator: std.mem.Allocator, io: std.Io, home: []const u8) !SessionIndex {
        const owned_home = try allocator.dupe(u8, home);
        errdefer allocator.free(owned_home);
        const path = try std.fmt.allocPrint(allocator, "{s}/marketplace/cache/session-index.json", .{home});
        errdefer allocator.free(path);
        var index = SessionIndex{
            .allocator = allocator,
            .io = io,
            .home = owned_home,
            .checkpoint_path = path,
        };
        index.loadCheckpoint() catch {};
        return index;
    }

    /// 释放索引并尝试保存 checkpoint（仅在脏时写盘）。
    pub fn deinit(self: *SessionIndex) void {
        if (self.dirty) self.saveCheckpoint() catch {};
        for (self.items.items) |*item| item.deinit(self.allocator);
        self.items.deinit(self.allocator);
        self.allocator.free(self.home);
        self.allocator.free(self.checkpoint_path);
    }

    /// 刷新索引：扫描会话目录、按指纹增量更新、淘汰超限的旧会话并按需落盘。
    pub fn refresh(self: *SessionIndex) !void {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const sessions_path = try std.fmt.allocPrint(arena, "{s}/sessions", .{self.home});
        var dir = std.Io.Dir.cwd().openDir(self.io, sessions_path, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => return,
            else => return err,
        };
        defer dir.close(self.io);

        var seen = std.StringHashMap(void).init(arena);
        var it = dir.iterate();
        while (try it.next(self.io)) |entry| {
            if (entry.kind != .directory) continue;
            const session_dir = try std.fmt.allocPrint(arena, "{s}/{s}", .{ sessions_path, entry.name });
            const session_file = try std.fmt.allocPrint(arena, "{s}/session.json", .{session_dir});
            _ = std.Io.Dir.cwd().statFile(self.io, session_file, .{}) catch continue;
            try seen.put(entry.name, {});
            const existing_index = self.findIndex(entry.name);
            self.clock += 1;
            if (existing_index) |idx| {
                self.items.items[idx].last_used = self.clock;
                try self.updateSession(&self.items.items[idx], entry.name, session_dir);
            } else {
                var projection = try self.createProjection(entry.name);
                errdefer projection.deinit(self.allocator);
                projection.last_used = self.clock;
                try self.updateSession(&projection, entry.name, session_dir);
                try self.items.append(self.allocator, projection);
            }
        }

        // 清理已删除的会话目录。
        var i: usize = 0;
        while (i < self.items.items.len) {
            if (!seen.contains(self.items.items[i].id)) {
                var removed = self.items.orderedRemove(i);
                removed.deinit(self.allocator);
                self.dirty = true;
            } else i += 1;
        }
        try self.enforceLimits();
        if (self.dirty) self.saveCheckpoint() catch {};
    }

    /// 返回全部投影（调用前应先 refresh）。
    pub fn sessions(self: *SessionIndex) []SessionProjection {
        return self.items.items;
    }

    /// 列表查询：按最近活动时间倒序输出摘要，支持 limit/offset。
    pub fn listJson(self: *SessionIndex, arena: std.mem.Allocator, args: std.json.ObjectMap) ![]u8 {
        try self.refresh();
        const offset = @max(0, intField(args, "offset") orelse 0);
        const limit = clampLimit(intField(args, "limit") orelse 100, 1, 200);
        var order: std.ArrayList(usize) = .empty;
        for (self.items.items, 0..) |_, idx| try order.append(arena, idx);
        const Ctx = struct {
            items: []SessionProjection,
            fn lessThan(ctx: @This(), a: usize, b: usize) bool {
                return ctx.items[a].last_ts > ctx.items[b].last_ts;
            }
        };
        std.mem.sort(usize, order.items, Ctx{ .items = self.items.items }, Ctx.lessThan);

        var buffer = std.Io.Writer.Allocating.init(arena);
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        try jw.objectField("total");
        try jw.write(self.items.items.len);
        try jw.objectField("sessions");
        try jw.beginArray();
        var written: usize = 0;
        for (order.items[offset..]) |idx| {
            if (written >= limit) break;
            try self.writeSummary(&jw, &self.items.items[idx]);
            written += 1;
        }
        try jw.endArray();
        try jw.objectField("index");
        try jw.beginObject();
        try jw.objectField("sessions");
        try jw.write(self.items.items.len);
        try jw.objectField("events");
        try jw.write(self.totalEvents());
        try jw.objectField("searchBytes");
        try jw.write(self.totalSearchBytes());
        try jw.endObject();
        try jw.endObject();
        return buffer.toOwnedSlice();
    }

    /// 搜索查询：在缓存的可搜索片段中做大小写不敏感的子串匹配，返回带上下文的片段。
    pub fn searchJson(self: *SessionIndex, arena: std.mem.Allocator, args: std.json.ObjectMap) ![]u8 {
        try self.refresh();
        const query = stringField(args, "query") orelse return error.InvalidRequest;
        if (query.len == 0) return error.InvalidRequest;
        const limit = clampLimit(intField(args, "limit") orelse 50, 1, 200);
        const session_filter = stringField(args, "sessionId") orelse "";
        const Hit = struct { session: *SessionProjection, seg: *SearchSegment, at: usize };
        var hits: std.ArrayList(Hit) = .empty;
        for (self.items.items) |*projection| {
            if (session_filter.len > 0 and !std.mem.eql(u8, projection.id, session_filter)) continue;
            for (projection.segments.items) |*segment| {
                if (findIgnoreCase(segment.text, query)) |at| try hits.append(arena, .{ .session = projection, .seg = segment, .at = at });
            }
        }
        std.mem.sort(Hit, hits.items, {}, struct {
            fn lessThan(_: void, a: Hit, b: Hit) bool {
                return a.seg.ts > b.seg.ts;
            }
        }.lessThan);

        var buffer = std.Io.Writer.Allocating.init(arena);
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        try jw.objectField("query");
        try jw.write(query);
        try jw.objectField("total");
        try jw.write(hits.items.len);
        try jw.objectField("hits");
        try jw.beginArray();
        for (hits.items[0..@min(hits.items.len, limit)]) |hit| {
            try jw.beginObject();
            try jw.objectField("sessionId");
            try jw.write(hit.session.id);
            try jw.objectField("title");
            try jw.write(if (hit.session.title.len > 0) hit.session.title else hit.session.last_user);
            try jw.objectField("role");
            try jw.write(if (hit.seg.role == 0) "user" else "assistant");
            try jw.objectField("at");
            try jw.write(hit.seg.ts);
            try jw.objectField("snippet");
            try jw.write(snippetAround(hit.seg.text, hit.at, query.len));
            try jw.endObject();
        }
        try jw.endArray();
        try jw.endObject();
        return buffer.toOwnedSlice();
    }

    /// 按 id 找投影下标。
    fn findIndex(self: *SessionIndex, id: []const u8) ?usize {
        for (self.items.items, 0..) |item, idx| {
            if (std.mem.eql(u8, item.id, id)) return idx;
        }
        return null;
    }

    /// 新建空投影（仅复制 id）。
    fn createProjection(self: *SessionIndex, id: []const u8) !SessionProjection {
        return .{
            .id = try self.allocator.dupe(u8, id),
            .title = try self.allocator.dupe(u8, ""),
            .created = try self.allocator.dupe(u8, ""),
            .cwd = try self.allocator.dupe(u8, ""),
            .project = try self.allocator.dupe(u8, ""),
            .model = try self.allocator.dupe(u8, ""),
            .connection_id = try self.allocator.dupe(u8, ""),
            .service = try self.allocator.dupe(u8, ""),
            .last_user = try self.allocator.dupe(u8, ""),
        };
    }

    /// 更新单个会话：元数据与 journal 各自按指纹判断是否变化，追加时只读新增完整行。
    fn updateSession(self: *SessionIndex, projection: *SessionProjection, id: []const u8, session_dir: []const u8) !void {
        _ = id;
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        // 元数据：session.json（标题/创建时间/目录）
        const session_path = try std.fmt.allocPrint(arena, "{s}/session.json", .{session_dir});
        if (std.Io.Dir.cwd().statFile(self.io, session_path, .{})) |stat| {
            const mtime_ms = stat.mtime.toMilliseconds();
            if (stat.size != projection.session_size or mtime_ms != projection.session_mtime_ms) {
                const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, session_path, arena, .limited(256 * 1024)) catch "";
                try applySessionMeta(self.allocator, projection, bytes);
                projection.session_size = stat.size;
                projection.session_mtime_ms = mtime_ms;
                self.dirty = true;
            }
        } else |_| {}

        // 配置：config.json（模型/连接/服务/费率）
        const config_path = try std.fmt.allocPrint(arena, "{s}/config.json", .{session_dir});
        if (std.Io.Dir.cwd().statFile(self.io, config_path, .{})) |stat| {
            const mtime_ms = stat.mtime.toMilliseconds();
            if (stat.size != projection.config_size or mtime_ms != projection.config_mtime_ms) {
                const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, config_path, arena, .limited(1024 * 1024)) catch "";
                try applySessionConfig(self.allocator, projection, bytes);
                projection.config_size = stat.size;
                projection.config_mtime_ms = mtime_ms;
                self.dirty = true;
            }
        } else |_| {}

        // journal：未变则零读取；追加则只读新增部分；缩短或重写则全量重解析。
        const journal_path = try std.fmt.allocPrint(arena, "{s}/log/journal.jsonl", .{session_dir});
        const stat = std.Io.Dir.cwd().statFile(self.io, journal_path, .{}) catch |err| switch (err) {
            error.FileNotFound => return,
            else => return err,
        };
        const mtime_ms = stat.mtime.toMilliseconds();
        if (stat.size == projection.journal_size and mtime_ms == projection.journal_mtime_ms) return;
        if (stat.size >= projection.parse_offset and projection.parse_offset > 0 and stat.size >= projection.journal_size) {
            const delta_len: usize = @intCast(stat.size - projection.parse_offset);
            if (delta_len > 0 and delta_len <= 16 * 1024 * 1024) {
                var delta = try arena.alloc(u8, delta_len);
                var file = std.Io.Dir.cwd().openFile(self.io, journal_path, .{}) catch return;
                defer file.close(self.io);
                const read = file.readPositionalAll(self.io, delta, projection.parse_offset) catch 0;
                delta = delta[0..read];
                const consumed = try parseJournalChunk(self.allocator, projection, delta);
                projection.parse_offset += consumed;
                projection.journal_size = stat.size;
                projection.journal_mtime_ms = mtime_ms;
                self.dirty = true;
                return;
            }
        }
        try self.reloadJournal(projection, journal_path, stat.size, mtime_ms, arena);
    }

    /// 全量重新解析 journal（清空旧派生数据）。
    fn reloadJournal(self: *SessionIndex, projection: *SessionProjection, journal_path: []const u8, size: u64, mtime_ms: i64, arena: std.mem.Allocator) !void {
        self.resetJournal(projection);
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, journal_path, arena, .limited(64 * 1024 * 1024)) catch "";
        if (bytes.len == 0) {
            projection.journal_size = size;
            projection.journal_mtime_ms = mtime_ms;
            projection.parse_offset = 0;
            return;
        }
        const consumed = try parseJournalChunk(self.allocator, projection, bytes);
        projection.parse_offset = consumed;
        projection.journal_size = size;
        projection.journal_mtime_ms = mtime_ms;
        self.dirty = true;
    }

    /// 清空 journal 派生数据并释放原有字符串。
    fn resetJournal(self: *SessionIndex, projection: *SessionProjection) void {
        freeEvents(self.allocator, projection.events.items);
        projection.events.clearRetainingCapacity();
        freeSegments(self.allocator, projection.segments.items);
        projection.segments.clearRetainingCapacity();
        projection.calls = 0;
        projection.cost = 0;
        projection.cached = 0;
        projection.plain = 0;
        projection.written = 0;
        projection.output = 0;
        projection.user_messages = 0;
        projection.assistant_messages = 0;
        projection.tool_calls = 0;
        projection.last_ts = 0;
        self.allocator.free(projection.last_user);
        projection.last_user = self.allocator.dupe(u8, "") catch "";
    }

    /// 淘汰超出容量上限的会话（按 last_used 最旧优先）。
    fn enforceLimits(self: *SessionIndex) !void {
        while (self.items.items.len > MAX_SESSIONS or self.totalEvents() > MAX_EVENTS or self.totalSearchBytes() > MAX_SEARCH_BYTES) {
            if (self.items.items.len <= 1 and self.items.items.len > 0 and (self.totalEvents() > MAX_EVENTS or self.totalSearchBytes() > MAX_SEARCH_BYTES)) {
                // 单个会话自身超限：丢弃其 journal 派生数据，保留摘要与元数据。
                const item = &self.items.items[0];
                self.resetJournal(item);
                item.journal_mtime_ms = -1;
                self.dirty = true;
                break;
            }
            var oldest: usize = 0;
            for (self.items.items, 0..) |item, idx| {
                if (item.last_used < self.items.items[oldest].last_used) oldest = idx;
            }
            var removed = self.items.orderedRemove(oldest);
            removed.deinit(self.allocator);
            self.dirty = true;
        }
    }

    /// 汇总全部缓存事件数。
    fn totalEvents(self: *SessionIndex) usize {
        var total: usize = 0;
        for (self.items.items) |item| total += item.events.items.len;
        return total;
    }

    /// 汇总全部可搜索文本字节数。
    fn totalSearchBytes(self: *SessionIndex) usize {
        var total: usize = 0;
        for (self.items.items) |item| {
            for (item.segments.items) |seg| total += seg.text.len;
        }
        return total;
    }

    /// 写单个会话摘要 JSON。
    fn writeSummary(self: *SessionIndex, jw: *std.json.Stringify, projection: *const SessionProjection) !void {
        _ = self;
        try jw.beginObject();
        try jw.objectField("id");
        try jw.write(projection.id);
        try jw.objectField("title");
        try jw.write(if (projection.title.len > 0) projection.title else projection.last_user);
        try jw.objectField("created");
        try jw.write(projection.created);
        try jw.objectField("updatedAt");
        try jw.write(if (projection.last_ts > 0) projection.last_ts else @divFloor(projection.journal_mtime_ms, 1000));
        try jw.objectField("cwd");
        try jw.write(projection.cwd);
        try jw.objectField("project");
        try jw.write(projection.project);
        try jw.objectField("model");
        try jw.write(projection.model);
        try jw.objectField("connectionId");
        try jw.write(projection.connection_id);
        try jw.objectField("service");
        try jw.write(projection.service);
        try jw.objectField("calls");
        try jw.write(projection.calls);
        try jw.objectField("cost");
        try jw.write(projection.cost);
        try jw.objectField("tokens");
        try jw.beginObject();
        try jw.objectField("cached");
        try jw.write(projection.cached);
        try jw.objectField("plain");
        try jw.write(projection.plain);
        try jw.objectField("written");
        try jw.write(projection.written);
        try jw.objectField("output");
        try jw.write(projection.output);
        try jw.endObject();
        try jw.objectField("userMessages");
        try jw.write(projection.user_messages);
        try jw.objectField("assistantMessages");
        try jw.write(projection.assistant_messages);
        try jw.objectField("toolCalls");
        try jw.write(projection.tool_calls);
        try jw.objectField("lastUser");
        try jw.write(projection.last_user);
        try jw.endObject();
    }

    /// 保存 checkpoint 到磁盘（原子写，只保留最近使用的 MAX_SESSIONS 个会话）。
    fn saveCheckpoint(self: *SessionIndex) !void {
        if (!self.dirty) return;
        if (std.fs.path.dirname(self.checkpoint_path)) |dir| {
            if (dir.len > 0) std.Io.Dir.cwd().createDirPath(self.io, dir) catch {};
        }
        const arena_allocator = self.allocator;
        var buffer = std.Io.Writer.Allocating.init(arena_allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        try jw.objectField("version");
        try jw.write(CHECKPOINT_VERSION);
        // 按 last_used 倒序截取最多 MAX_SESSIONS 个。
        var order: std.ArrayList(usize) = .empty;
        defer order.deinit(arena_allocator);
        for (self.items.items, 0..) |_, idx| try order.append(arena_allocator, idx);
        const Ctx = struct {
            items: []SessionProjection,
            fn lessThan(ctx: @This(), a: usize, b: usize) bool {
                return ctx.items[a].last_used > ctx.items[b].last_used;
            }
        };
        std.mem.sort(usize, order.items, Ctx{ .items = self.items.items }, Ctx.lessThan);
        try jw.objectField("sessions");
        try jw.beginArray();
        for (order.items[0..@min(order.items.len, MAX_SESSIONS)]) |idx| {
            try self.writeCheckpointEntry(&jw, &self.items.items[idx]);
        }
        try jw.endArray();
        try jw.endObject();
        const tmp_path = try std.fmt.allocPrint(arena_allocator, "{s}.tmp", .{self.checkpoint_path});
        defer arena_allocator.free(tmp_path);
        const bytes = buffer.written();
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = tmp_path, .data = bytes });
        try std.Io.Dir.renameAbsolute(tmp_path, self.checkpoint_path, self.io);
        self.dirty = false;
    }

    /// 写一条 checkpoint 记录（包含事件与搜索片段，加载后可直接零日志读取）。
    fn writeCheckpointEntry(self: *SessionIndex, jw: *std.json.Stringify, projection: *const SessionProjection) !void {
        _ = self;
        try jw.beginObject();
        try jw.objectField("id");
        try jw.write(projection.id);
        try jw.objectField("title");
        try jw.write(projection.title);
        try jw.objectField("created");
        try jw.write(projection.created);
        try jw.objectField("cwd");
        try jw.write(projection.cwd);
        try jw.objectField("project");
        try jw.write(projection.project);
        try jw.objectField("model");
        try jw.write(projection.model);
        try jw.objectField("connectionId");
        try jw.write(projection.connection_id);
        try jw.objectField("service");
        try jw.write(projection.service);
        if (projection.rates) |rates| {
            try jw.objectField("rates");
            try jw.beginObject();
            try jw.objectField("input");
            try jw.write(rates.input);
            try jw.objectField("cached");
            try jw.write(rates.cached);
            try jw.objectField("cacheWrite");
            try jw.write(rates.cache_write);
            try jw.objectField("output");
            try jw.write(rates.output);
            try jw.endObject();
        }
        try writeUintField(jw, "calls", projection.calls);
        try jw.objectField("cost");
        try jw.write(projection.cost);
        try writeUintField(jw, "cached", projection.cached);
        try writeUintField(jw, "plain", projection.plain);
        try writeUintField(jw, "written", projection.written);
        try writeUintField(jw, "output", projection.output);
        try writeUintField(jw, "userMessages", projection.user_messages);
        try writeUintField(jw, "assistantMessages", projection.assistant_messages);
        try writeUintField(jw, "toolCalls", projection.tool_calls);
        try jw.objectField("lastUser");
        try jw.write(projection.last_user);
        try jw.objectField("lastTs");
        try jw.write(projection.last_ts);
        try jw.objectField("journalMtimeMs");
        try jw.write(projection.journal_mtime_ms);
        try writeUintField(jw, "journalSize", projection.journal_size);
        try writeUintField(jw, "parseOffset", projection.parse_offset);
        try jw.objectField("configMtimeMs");
        try jw.write(projection.config_mtime_ms);
        try writeUintField(jw, "configSize", projection.config_size);
        try jw.objectField("sessionMtimeMs");
        try jw.write(projection.session_mtime_ms);
        try writeUintField(jw, "sessionSize", projection.session_size);
        try jw.objectField("events");
        try jw.beginArray();
        for (projection.events.items) |event| {
            try jw.beginArray();
            try jw.write(event.ts);
            try jw.write(event.model);
            try jw.write(event.calls);
            try jw.write(event.cached);
            try jw.write(event.plain);
            try jw.write(event.written);
            try jw.write(event.output);
            try jw.write(event.cost);
            try jw.write(event.cost_known);
            try jw.write(event.currency);
            try jw.write(event.has_cost_parts);
            for (event.cost_parts) |part| try jw.write(part);
            try jw.endArray();
        }
        try jw.endArray();
        try jw.objectField("segments");
        try jw.beginArray();
        for (projection.segments.items) |segment| {
            try jw.beginArray();
            try jw.write(segment.ts);
            try jw.write(segment.role);
            try jw.write(segment.text);
            try jw.endArray();
        }
        try jw.endArray();
        try jw.endObject();
    }

    /// 载入 checkpoint（尽力而为：损坏或版本不符时忽略）。
    fn loadCheckpoint(self: *SessionIndex) !void {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, self.checkpoint_path, arena, .limited(64 * 1024 * 1024)) catch return;
        const parsed = std.json.parseFromSlice(std.json.Value, arena, bytes, .{}) catch return;
        if (parsed.value != .object) return;
        const root = parsed.value.object;
        const version = root.get("version") orelse return;
        if (version != .integer or version.integer != CHECKPOINT_VERSION) return;
        const sessions_value = root.get("sessions") orelse return;
        if (sessions_value != .array) return;
        for (sessions_value.array.items) |entry| {
            if (entry != .object) continue;
            const projection = parseCheckpointEntry(self.allocator, entry.object) catch continue;
            try self.items.append(self.allocator, projection);
        }
        self.checkpoint_loaded = true;
        // 加载不视为修改，后续 refresh 仅对变化会话标脏。
        self.dirty = false;
    }
};

/// 解析 checkpoint 中的单个会话条目（字段缺失按默认值）。
fn parseCheckpointEntry(allocator: std.mem.Allocator, obj: std.json.ObjectMap) !SessionProjection {
    const id = stringField(obj, "id") orelse return error.InvalidRequest;
    var projection = SessionProjection{
        .id = try allocator.dupe(u8, id),
        .title = try allocator.dupe(u8, stringField(obj, "title") orelse ""),
        .created = try allocator.dupe(u8, stringField(obj, "created") orelse ""),
        .cwd = try allocator.dupe(u8, stringField(obj, "cwd") orelse ""),
        .project = try allocator.dupe(u8, stringField(obj, "project") orelse ""),
        .model = try allocator.dupe(u8, stringField(obj, "model") orelse ""),
        .connection_id = try allocator.dupe(u8, stringField(obj, "connectionId") orelse ""),
        .service = try allocator.dupe(u8, stringField(obj, "service") orelse ""),
        .last_user = try allocator.dupe(u8, stringField(obj, "lastUser") orelse ""),
        .calls = uintField(obj, "calls"),
        .cost = numberField(obj, "cost") orelse 0,
        .cached = uintField(obj, "cached"),
        .plain = uintField(obj, "plain"),
        .written = uintField(obj, "written"),
        .output = uintField(obj, "output"),
        .user_messages = uintField(obj, "userMessages"),
        .assistant_messages = uintField(obj, "assistantMessages"),
        .tool_calls = uintField(obj, "toolCalls"),
        .last_ts = intField(obj, "lastTs") orelse 0,
        .journal_mtime_ms = intField(obj, "journalMtimeMs") orelse -1,
        .journal_size = uintField(obj, "journalSize"),
        .parse_offset = uintField(obj, "parseOffset"),
        .config_mtime_ms = intField(obj, "configMtimeMs") orelse -1,
        .config_size = uintField(obj, "configSize"),
        .session_mtime_ms = intField(obj, "sessionMtimeMs") orelse -1,
        .session_size = uintField(obj, "sessionSize"),
    };
    errdefer projection.deinit(allocator);
    if (obj.get("rates")) |rates_value| {
        if (rates_value == .object) {
            const r = rates_value.object;
            if (numberField(r, "input")) |input| {
                if (numberField(r, "output")) |output| {
                    projection.rates = .{
                        .input = input,
                        .cached = numberField(r, "cached") orelse 0,
                        .cache_write = numberField(r, "cacheWrite") orelse input,
                        .output = output,
                    };
                }
            }
        }
    }
    if (obj.get("events")) |events_value| {
        if (events_value == .array) {
            for (events_value.array.items) |event_value| {
                if (event_value != .array or event_value.array.items.len < 9) continue;
                const a = event_value.array.items;
                const event = UsageEvent{
                    .ts = asInt(a[0]) orelse continue,
                    .model = try allocator.dupe(u8, asString(a[1]) orelse ""),
                    .calls = @intCast(@max(0, asInt(a[2]) orelse 0)),
                    .cached = asUint(a[3]),
                    .plain = asUint(a[4]),
                    .written = asUint(a[5]),
                    .output = asUint(a[6]),
                    .cost = asNumber(a[7]) orelse 0,
                    .cost_known = switch (a[8]) { .bool => |v| v, else => true },
                    .currency = if (a.len > 9) staticCurrencySymbol(asString(a[9]) orelse "") else "",
                    .has_cost_parts = if (a.len > 10) (a[10] == .bool and a[10].bool) else false,
                    .cost_parts = if (a.len > 14) .{
                        asNumber(a[11]) orelse 0, asNumber(a[12]) orelse 0, asNumber(a[13]) orelse 0, asNumber(a[14]) orelse 0,
                    } else .{ 0, 0, 0, 0 },
                };
                try projection.events.append(allocator, event);
            }
        }
    }
    if (obj.get("segments")) |segments_value| {
        if (segments_value == .array) {
            for (segments_value.array.items) |segment_value| {
                if (segment_value != .array or segment_value.array.items.len < 3) continue;
                const a = segment_value.array.items;
                const segment = SearchSegment{
                    .ts = asInt(a[0]) orelse continue,
                    .role = @intCast(@min(255, @max(0, asInt(a[1]) orelse 0))),
                    .text = try allocator.dupe(u8, asString(a[2]) orelse ""),
                };
                try projection.segments.append(allocator, segment);
            }
        }
    }
    return projection;
}

/// 解析 journal 字节流中的完整行，返回消费的字节数（不含未完成的末行）。
fn parseJournalChunk(allocator: std.mem.Allocator, projection: *SessionProjection, bytes: []const u8) !u64 {
    var consumed: u64 = 0;
    var start: usize = 0;
    while (std.mem.indexOfScalarPos(u8, bytes, start, '\n')) |nl| {
        const line = bytes[start..nl];
        if (line.len > 8) applyJournalLine(allocator, projection, line) catch {};
        start = nl + 1;
        consumed = start;
    }
    return consumed;
}

/// 把一行 journal 事件计入投影：调用事件、搜索片段与摘要计数。
fn applyJournalLine(allocator: std.mem.Allocator, projection: *SessionProjection, line: []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const parsed = std.json.parseFromSlice(std.json.Value, arena, line, .{}) catch return;
    if (parsed.value != .object) return;
    const obj = parsed.value.object;
    const kind = stringField(obj, "kind") orelse return;
    const ts = numberField(obj, "ts") orelse 0;
    const ts_int: i64 = @intFromFloat(@floor(ts));
    if (ts_int > projection.last_ts) projection.last_ts = ts_int;

    if (std.mem.eql(u8, kind, "model_call") or std.mem.eql(u8, kind, "cache_keepalive")) {
        const is_call = std.mem.eql(u8, kind, "model_call");
        const model = stringField(obj, "request_model") orelse stringField(obj, "model") orelse projection.model;
        const cost_value = obj.get("cost_usd");
        var cost: f64 = 0;
        var cost_known = false;
        if (cost_value) |value| switch (value) {
            .integer => |v| {
                cost = @floatFromInt(v);
                cost_known = true;
            },
            .float => |v| {
                cost = v;
                cost_known = true;
            },
            else => {},
        };
        const input = uintField(obj, "input_tokens");
        const cached = uintField(obj, "cached_tokens");
        const written = uintField(obj, "cache_write_tokens");
        const output = uintField(obj, "output_tokens");
        const plain = if (input > cached + written) input - cached - written else 0;
        // 网关回传的 cost_currency 映射为静态币种符号；普通上游没有该字段时为空串。
        const currency = if (stringField(obj, "cost_currency")) |code| pricing.currencySymbol(code) orelse "" else "";
        const parsed_parts = journalCostParts(obj);
        const has_parts = hasJournalCostParts(obj);
        const event = UsageEvent{
            .ts = ts_int,
            .model = try allocator.dupe(u8, model),
            .calls = if (is_call) 1 else 0,
            .cached = cached,
            .plain = plain,
            .written = written,
            .output = output,
            .cost = cost,
            .cost_known = cost_known,
            .currency = currency,
            .cost_parts = parsed_parts,
            .has_cost_parts = has_parts,
        };
        try projection.events.append(allocator, event);
        if (is_call) projection.calls += 1;
        projection.cost += cost;
        projection.cached += cached;
        projection.plain += plain;
        projection.written += written;
        projection.output += output;
        return;
    }
    if (std.mem.eql(u8, kind, "user") or std.mem.eql(u8, kind, "assistant")) {
        const text = stringField(obj, "text") orelse return;
        if (text.len == 0) return;
        const is_user = std.mem.eql(u8, kind, "user");
        if (is_user) projection.user_messages += 1 else projection.assistant_messages += 1;
        if (is_user) {
            const preview = clipText(arena, text, MAX_LAST_USER);
            allocator.free(projection.last_user);
            projection.last_user = try allocator.dupe(u8, preview);
        }
        const clipped = clipText(arena, text, MAX_SEGMENT_TEXT);
        try projection.segments.append(allocator, .{
            .ts = ts_int,
            .role = if (is_user) 0 else 1,
            .text = try allocator.dupe(u8, clipped),
        });
        return;
    }
    if (std.mem.eql(u8, kind, "tool_call")) projection.tool_calls += 1;
}

/// 应用 session.json 元数据（标题、创建时间、目录、项目）。
fn applySessionMeta(allocator: std.mem.Allocator, projection: *SessionProjection, bytes: []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const parsed = std.json.parseFromSlice(std.json.Value, arena, bytes, .{}) catch return;
    if (parsed.value != .object) return;
    const obj = parsed.value.object;
    const title = stringField(obj, "title") orelse "";
    if (title.len > 0) {
        allocator.free(projection.title);
        projection.title = try allocator.dupe(u8, title);
    }
    const created = stringField(obj, "created") orelse "";
    if (created.len > 0) {
        allocator.free(projection.created);
        projection.created = try allocator.dupe(u8, created);
    }
    const cwd = stringField(obj, "cwd") orelse "";
    if (cwd.len > 0) {
        allocator.free(projection.cwd);
        projection.cwd = try allocator.dupe(u8, cwd);
    }
    const project = stringField(obj, "project") orelse "";
    if (project.len > 0) {
        allocator.free(projection.project);
        projection.project = try allocator.dupe(u8, project);
    }
    // 标题缺失时用最后一条用户消息兜底（已在 journal 解析时更新，此处不覆盖）。
    if (projection.title.len == 0 and projection.last_user.len > 0) {
        allocator.free(projection.title);
        projection.title = try allocator.dupe(u8, projection.last_user);
    }
}

/// 应用 config.json 字段（模型、连接 id、服务标签、会话级费率）。
fn applySessionConfig(allocator: std.mem.Allocator, projection: *SessionProjection, bytes: []const u8) !void {
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    const parsed = std.json.parseFromSlice(std.json.Value, arena, bytes, .{}) catch return;
    if (parsed.value != .object) return;
    const obj = parsed.value.object;
    const model = stringField(obj, "model") orelse "";
    allocator.free(projection.model);
    projection.model = try allocator.dupe(u8, model);
    const connection = stringField(obj, "connection_id") orelse "";
    allocator.free(projection.connection_id);
    projection.connection_id = try allocator.dupe(u8, connection);
    const provider = stringField(obj, "provider") orelse "";
    const api_base = stringField(obj, "api_base") orelse "";
    const auth_kind = stringField(obj, "auth") orelse "";
    const service = blk: {
        if (std.mem.eql(u8, auth_kind, "chatgpt")) break :blk "ChatGPT";
        if (api_base.len > 0) {
            var host = api_base;
            if (std.mem.startsWith(u8, host, "https://")) host = host["https://".len..] else if (std.mem.startsWith(u8, host, "http://")) host = host["http://".len..];
            if (std.mem.indexOfScalar(u8, host, '/')) |slash| host = host[0..slash];
            if (host.len > 0) break :blk host;
        }
        break :blk provider;
    };
    allocator.free(projection.service);
    projection.service = try allocator.dupe(u8, service);
    projection.rates = ratesFromValue(obj.get("pricing_per_token"));
}

/// 从 JSON 值解析会话级费率。
fn ratesFromValue(value: ?std.json.Value) ?Rates {
    const raw = value orelse return null;
    if (raw != .object) return null;
    const obj = raw.object;
    const input = numberField(obj, "input") orelse return null;
    const output = numberField(obj, "output") orelse return null;
    return .{
        .input = input,
        .cached = numberField(obj, "cached_input") orelse 0,
        .cache_write = numberField(obj, "cache_write") orelse input,
        .output = output,
    };
}

/// 解析 journal 事件里的费用分项对象 cost_parts（四键齐全且均为数值才算有效）。
fn journalCostParts(obj: std.json.ObjectMap) [4]f64 {
    var result: [4]f64 = .{ 0, 0, 0, 0 };
    const value = obj.get("cost_parts") orelse return result;
    if (value != .object) return result;
    const keys = [_][]const u8{ "input_miss", "input_hit", "cache_write", "output" };
    for (keys, 0..) |key, i| {
        result[i] = numberField(value.object, key) orelse return .{ 0, 0, 0, 0 };
    }
    return result;
}

/// journal 事件是否带有有效的 cost_parts 分项对象。
fn hasJournalCostParts(obj: std.json.ObjectMap) bool {
    const value = obj.get("cost_parts") orelse return false;
    if (value != .object) return false;
    const keys = [_][]const u8{ "input_miss", "input_hit", "cache_write", "output" };
    for (keys) |key| {
        if (numberField(value.object, key) == null) return false;
    }
    return true;
}

/// 币种符号 → 币种表里的静态字面量（checkpoint 载入时避免事件持有临时 arena 内存；未知符号按空串）。
fn staticCurrencySymbol(symbol: []const u8) []const u8 {
    for (pricing.currency_table) |entry| {
        if (std.mem.eql(u8, entry.symbol, symbol)) return entry.symbol;
    }
    return "";
}

/// 释放事件数组中的模型名字符串。
fn freeEvents(allocator: std.mem.Allocator, events: []UsageEvent) void {
    for (events) |event| allocator.free(event.model);
}

/// 释放搜索片段数组中的文本。
fn freeSegments(allocator: std.mem.Allocator, segments: []SearchSegment) void {
    for (segments) |segment| allocator.free(segment.text);
}

/// 按 UTF-8 字符边界截断文本到 max_bytes 以内。
fn clipText(arena: std.mem.Allocator, text: []const u8, max_bytes: usize) []const u8 {
    if (text.len <= max_bytes) return text;
    var end = max_bytes;
    while (end > 0 and (text[end] & 0xC0) == 0x80) end -= 1;
    _ = arena;
    return text[0..end];
}

/// 在文本中做 ASCII 大小写不敏感子串查找，返回命中起始下标。
fn findIgnoreCase(haystack: []const u8, needle: []const u8) ?usize {
    if (needle.len == 0 or haystack.len < needle.len) return null;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        var matched = true;
        for (needle, 0..) |ch, j| {
            if (lowerAscii(haystack[i + j]) != lowerAscii(ch)) {
                matched = false;
                break;
            }
        }
        if (matched) return i;
    }
    return null;
}

/// ASCII 小写化（非 ASCII 字节原样返回）。
fn lowerAscii(ch: u8) u8 {
    return if (ch >= 'A' and ch <= 'Z') ch + 32 else ch;
}

/// 生成命中位置前后各约 48 字节的片段文本（去除换行为空格）。
fn snippetAround(text: []const u8, at: usize, query_len: usize) []const u8 {
    const radius: usize = 48;
    var start = if (at > radius) at - radius else 0;
    var end = @min(text.len, at + query_len + radius);
    while (start < text.len and (text[start] & 0xC0) == 0x80) start += 1;
    while (end > start and end < text.len and (text[end] & 0xC0) == 0x80) end -= 1;
    return text[start..end];
}

/// 读取字符串字段。
pub fn stringField(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .string => |s| s,
        else => null,
    };
}

/// 读取数值字段（整数或浮点）。
pub fn numberField(obj: std.json.ObjectMap, key: []const u8) ?f64 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .integer => |v| @floatFromInt(v),
        .float => |v| v,
        else => null,
    };
}

/// 读取无符号整数字段。
pub fn uintField(obj: std.json.ObjectMap, key: []const u8) u64 {
    const value = obj.get(key) orelse return 0;
    return asUint(value);
}

/// 读取整数字段（缺省返回 null）。
fn intField(obj: std.json.ObjectMap, key: []const u8) ?i64 {
    const value = obj.get(key) orelse return null;
    return asInt(value);
}

/// JSON 值转 i64。
fn asInt(value: std.json.Value) ?i64 {
    return switch (value) {
        .integer => |v| v,
        .float => |v| @intFromFloat(@floor(v)),
        else => null,
    };
}

/// JSON 值转 u64。
fn asUint(value: std.json.Value) u64 {
    return switch (value) {
        .integer => |v| if (v > 0) @intCast(v) else 0,
        .float => |v| if (v > 0) @intFromFloat(@floor(v)) else 0,
        else => 0,
    };
}

/// JSON 值转 f64。
fn asNumber(value: std.json.Value) ?f64 {
    return switch (value) {
        .integer => |v| @floatFromInt(v),
        .float => |v| v,
        else => null,
    };
}

/// JSON 值转字符串切片。
fn asString(value: std.json.Value) ?[]const u8 {
    return switch (value) {
        .string => |s| s,
        else => null,
    };
}

/// 写无符号整数字段。
fn writeUintField(jw: *std.json.Stringify, name: []const u8, value: u64) !void {
    try jw.objectField(name);
    try jw.write(value);
}

/// 限幅 limit/offset 等分页参数。
fn clampLimit(value: i64, min: i64, max: i64) usize {
    return @intCast(@min(max, @max(min, value)));
}


test "会话投影索引：列表、搜索、增量追加、checkpoint 与有界淘汰" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const root = test_tmp ++ "/fh_sessions_index_test";
    std.Io.Dir.cwd().deleteTree(io, root) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, root) catch {};

    // --- 构造两个会话：s1 有 journal，s2 只有 session.json（无 journal）---
    try std.Io.Dir.cwd().createDirPath(io, root ++ "/sessions/s1/log");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = root ++ "/sessions/s1/session.json", .data =
        \\{"id":"s1","title":"会话一","created":"2026-12-29T10:00:00+0800","cwd":"/tmp/proj1"}
    });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = root ++ "/sessions/s1/config.json", .data =
        \\{"model":"m1","provider":"openai-chat","api_base":"https://api.deepseek.com/v1"}
    });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = root ++ "/sessions/s1/log/journal.jsonl", .data =
        \\{"ts":1000,"kind":"user","text":"Hello 世界"}
        \\{"ts":1001,"kind":"model_call","model":"m1","input_tokens":100,"cached_tokens":10,"output_tokens":5,"cost_usd":0.01}
        \\{"ts":1002,"kind":"assistant","text":"Answer about Zig PERFORMANCE"}
        \\{"ts":1003,"kind":"tool_call","name":"bash"}
        \\
    });
    try std.Io.Dir.cwd().createDirPath(io, root ++ "/sessions/s2");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = root ++ "/sessions/s2/session.json", .data = "{\"id\":\"s2\"}" });

    var index = try SessionIndex.init(allocator, io, root);

    // 列表：两会话按 updatedAt 倒序（s1 有事件时间 1003，s2 用 journal mtime），s1 统计正确。
    var arena_state = std.heap.ArenaAllocator.init(allocator);
    defer arena_state.deinit();
    const arena = arena_state.allocator();
    var list_args = try testEmptyArgs(allocator);
    defer list_args.deinit(allocator);
    const list_json = try index.listJson(arena, list_args);
    try std.testing.expect(std.mem.indexOf(u8, list_json, "\"total\":2") != null);
    try std.testing.expect(std.mem.indexOf(u8, list_json, "\"title\":\"会话一\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, list_json, "\"calls\":1") != null);
    try std.testing.expect(std.mem.indexOf(u8, list_json, "\"toolCalls\":1") != null);
    try std.testing.expect(std.mem.indexOf(u8, list_json, "\"userMessages\":1") != null);
    try std.testing.expect(std.mem.indexOf(u8, list_json, "\"assistantMessages\":1") != null);
    try std.testing.expect(std.mem.indexOf(u8, list_json, "\"service\":\"api.deepseek.com\"") != null);
    const s1 = index.findIndex("s1").?;
    try std.testing.expectEqual(@as(usize, 1), index.items.items[s1].events.items.len);
    try std.testing.expect(index.items.items[s1].parse_offset > 0);

    // 搜索：大小写不敏感、命中 assistant 片段，且零日志读取（缓存命中）。
    var search_args = try testArgs(allocator, "performance");
    defer search_args.deinit(allocator);
    const search_json = try index.searchJson(arena, search_args);
    try std.testing.expect(std.mem.indexOf(u8, search_json, "\"total\":1") != null);
    try std.testing.expect(std.mem.indexOf(u8, search_json, "\"role\":\"assistant\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, search_json, "Zig PERFORMANCE") != null);
    var zh_args = try testArgs(allocator, "世界");
    defer zh_args.deinit(allocator);
    const zh_json = try index.searchJson(arena, zh_args);
    try std.testing.expect(std.mem.indexOf(u8, zh_json, "\"role\":\"user\"") != null);

    // 增量追加：只解析新增完整行，统计与搜索同步更新；未完成的末行不消费。
    const old_offset = index.items.items[s1].parse_offset;
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = root ++ "/sessions/s1/log/journal.jsonl", .data =
        \\{"ts":1000,"kind":"user","text":"Hello 世界"}
        \\{"ts":1001,"kind":"model_call","model":"m1","input_tokens":100,"cached_tokens":10,"output_tokens":5,"cost_usd":0.01}
        \\{"ts":1002,"kind":"assistant","text":"Answer about Zig PERFORMANCE"}
        \\{"ts":1003,"kind":"tool_call","name":"bash"}
        \\{"ts":1004,"kind":"assistant","text":"追加的新内容 unique-token"}
        \\{"ts":1005,"kind":"model_call","model":"m1","input_tokens":50,"output_tokens":2,"cost_usd":0.02}
        \\{"ts":1006,"kind":"user","text":"partial
    });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = root ++ "/sessions/s2/session.json", .data = "{\"id\":\"s2\"}" });
    _ = try index.listJson(arena, list_args);
    try std.testing.expect(index.items.items[s1].parse_offset > old_offset);
    try std.testing.expectEqual(@as(usize, 2), index.items.items[s1].events.items.len);
    try std.testing.expectEqual(@as(u64, 2), index.items.items[s1].calls);
    var new_args = try testArgs(allocator, "unique-token");
    defer new_args.deinit(allocator);
    const new_json = try index.searchJson(arena, new_args);
    try std.testing.expect(std.mem.indexOf(u8, new_json, "追加的新内容 unique-token") != null);

    // checkpoint：deinit 写盘后重建索引；删除日志文件，列表与搜索仍可零日志读取。
    index.deinit();
    std.Io.Dir.cwd().deleteFile(io, root ++ "/sessions/s1/log/journal.jsonl") catch {};
    var index2 = try SessionIndex.init(allocator, io, root);
    defer index2.deinit();
    var arena_state2 = std.heap.ArenaAllocator.init(allocator);
    defer arena_state2.deinit();
    const arena2 = arena_state2.allocator();
    const list2 = try index2.listJson(arena2, list_args);
    try std.testing.expect(std.mem.indexOf(u8, list2, "\"title\":\"会话一\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, list2, "\"calls\":2") != null);
    const search2 = try index2.searchJson(arena2, new_args);
    try std.testing.expect(std.mem.indexOf(u8, search2, "unique-token") != null);

    // 有界淘汰：再创建超过 MAX_SESSIONS 的会话，刷新后缓存不超过上限。
    var i: usize = 0;
    while (i < MAX_SESSIONS + 6) : (i += 1) {
        const dir = try std.fmt.allocPrint(arena2, "{s}/sessions/extra{d}", .{ root, i });
        try std.Io.Dir.cwd().createDirPath(io, dir);
        const session_path = try std.fmt.allocPrint(arena2, "{s}/session.json", .{dir});
        try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = session_path, .data = "{\"id\":\"extra\"}" });
    }
    try index2.refresh();
    try std.testing.expect(index2.items.items.len <= MAX_SESSIONS);
}

/// 构造空参数对象（测试用）。
fn testEmptyArgs(allocator: std.mem.Allocator) !std.json.ObjectMap {
    return std.json.ObjectMap.init(allocator, &.{}, &.{});
}

/// 构造只含 query 的搜索参数（测试用）。
fn testArgs(allocator: std.mem.Allocator, query: []const u8) !std.json.ObjectMap {
    var map = try std.json.ObjectMap.init(allocator, &.{}, &.{});
    try map.put(allocator, "query", .{ .string = query });
    return map;
}
