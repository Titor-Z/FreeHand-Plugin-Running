// 用量聚合服务（Zig sidecar 侧）：复用会话投影索引（sessions.zig）中的事件与费率，按时间桶与模型
// 在服务端完成全部聚合与费用构成计算，前端只负责渲染返回的紧凑 JSON；日志读取与缓存由索引负责。
const std = @import("std");
const pricing = @import("pricing.zig");
const builtin = @import("builtin");
const test_tmp = if (builtin.os.tag == .macos) "/private/tmp" else "/tmp";
const sessions = @import("sessions.zig");

/// 周期：今天（24 小时桶）、最近 7 天、本月、本年。
pub const Period = enum {
    today,
    week,
    month,
    year,

    fn parse(text: []const u8) ?Period {
        if (std.mem.eql(u8, text, "today")) return .today;
        if (std.mem.eql(u8, text, "week")) return .week;
        if (std.mem.eql(u8, text, "month")) return .month;
        if (std.mem.eql(u8, text, "year")) return .year;
        return null;
    }

    fn granularityText(self: Period) []const u8 {
        return switch (self) {
            .today => "hour",
            .week, .month => "day",
            .year => "month",
        };
    }
};

/// 事件与费率结构由会话投影索引统一持有，用量服务直接复用。
const Event = sessions.UsageEvent;
const Rates = sessions.Rates;

/// 时间桶聚合：费用、调用次数、tokens 与费用构成。
const Bucket = struct {
    cost: f64 = 0,
    calls: u64 = 0,
    cached: u64 = 0,
    plain: u64 = 0,
    written: u64 = 0,
    output: u64 = 0,
    input_hit: f64 = 0,
    input_miss: f64 = 0,
    cache_write: f64 = 0,
    out_cost: f64 = 0,
    other: f64 = 0,
};

/// 模型聚合结果。
const ModelAgg = struct {
    name: []const u8,
    buckets: []Bucket,
    total: Bucket = .{},
    sessions: u64 = 0,
};

/// 发布文件条目（provider + model + 费率）。
const PublishedEntry = struct {
    provider: []const u8,
    model: []const u8,
    rates: Rates,
};

/// 发布文件读取结果：货币符号/代码与条目。explicit 表示发布文件明确设置了货币（否则只是默认 $）。
const Published = struct {
    symbol: []const u8 = "$",
    code: []const u8 = "USD",
    entries: []PublishedEntry = &.{},
    explicit: bool = false,
};

/// 用量服务：持有跨请求的 journal 解析缓存。
pub const UsageService = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    home: []const u8,
    publish_path: ?[]const u8,
    index: *sessions.SessionIndex,

    /// 创建服务；home 为 FreeHand 数据目录，publish_root 为计价器发布目录（null 表示无发布文件）。
    pub fn init(allocator: std.mem.Allocator, io: std.Io, home: []const u8, publish_root: ?[]const u8, index: *sessions.SessionIndex) !UsageService {
        const publish_path = if (publish_root) |root|
            try std.fmt.allocPrint(allocator, "{s}/pricing.json", .{root})
        else
            null;
        return .{
            .allocator = allocator,
            .io = io,
            .home = try allocator.dupe(u8, home),
            .publish_path = publish_path,
            .index = index,
        };
    }

    /// 释放缓存与自身资源。
    pub fn deinit(self: *UsageService) void {
        self.allocator.free(self.home);
        if (self.publish_path) |path| self.allocator.free(path);
    }

    /// 执行一次用量查询：args 支持 period（today/week/month/year）、timezone（IANA 名）、service（可选）。
    /// 返回 JSON 结果（由调用方释放）。
    pub fn query(self: *UsageService, args: std.json.ObjectMap, now_epoch: i64) ![]u8 {
        var arena_state = std.heap.ArenaAllocator.init(self.allocator);
        defer arena_state.deinit();
        const arena = arena_state.allocator();

        const period = Period.parse(stringField(args, "period") orelse "week") orelse return error.InvalidPeriod;
        const timezone = stringField(args, "timezone") orelse "UTC";
        if (timezone.len > 64) return error.InvalidRequest;
        const service_filter = stringField(args, "service") orelse "";

        var published = readPublished(arena, self.io, self.publish_path) catch Published{};

        // 时间范围与桶标签。
        const now_offset = pricing.timezoneOffsetSeconds(self.io, timezone, now_epoch);
        const local_now = localParts(now_epoch, now_offset);
        const bucket_count: usize = switch (period) {
            .today => 24,
            .week => 7,
            .month => @intCast(local_now.day),
            .year => 12,
        };
        const labels = try allocatorStrings(arena, bucket_count);
        const tips = try allocatorStrings(arena, bucket_count);
        for (labels, 0..) |_, i| {
            labels[i] = switch (period) {
                .today => try std.fmt.allocPrint(arena, "{d:0>2}:00", .{i}),
                .week => blk: {
                    const day = localDayFromEpochDay(local_now.epoch_day - @as(i64, @intCast(bucket_count - 1 - i)));
                    break :blk try std.fmt.allocPrint(arena, "{d}月{d}日", .{ day.month, day.day });
                },
                .month => try std.fmt.allocPrint(arena, "{d}日", .{i + 1}),
                .year => try std.fmt.allocPrint(arena, "{d}月", .{i + 1}),
            };
            // 小时桶的悬浮标题为区间（00:00~01:00），其余周期与坐标轴标签一致。
            tips[i] = if (period == .today)
                try std.fmt.allocPrint(arena, "{d:0>2}:00~{d:0>2}:00", .{ i, i + 1 })
            else
                labels[i];
        }

        const total_buckets = try arena.alloc(Bucket, bucket_count);
        @memset(total_buckets, .{});
        var models: std.ArrayList(ModelAgg) = .empty;
        var model_index = std.StringHashMap(usize).init(arena);
        var services: std.ArrayList([]const u8) = .empty;
        var service_seen = std.StringHashMap(void).init(arena);
        var offset_cache = std.AutoHashMap(i64, i64).init(arena);
        try offset_cache.put(@divFloor(now_epoch, 3600), now_offset);
        var saw_journal = false;
        var saw_meta = false;
        // 事件自带币种（网关回传）的费用累计：发布文件未明确设置货币时用它决定展示符号。
        var currency_cost = std.StringHashMap(f64).init(arena);

        try self.index.refresh();
        for (self.index.sessions()) |*projection| {
            const service = projection.service;
            if (service.len > 0 and !service_seen.contains(service)) {
                try service_seen.put(service, {});
                try services.append(arena, service);
            }
            if (service_filter.len > 0 and !std.mem.eql(u8, service, service_filter)) continue;
            const rates = projection.rates orelse findPublishedRates(published.entries, projection.connection_id, projection.model);
            const session_dir = try std.fmt.allocPrint(arena, "{s}/sessions/{s}", .{ self.home, projection.id });
            if (projection.events.items.len == 0) {
                const fallback = try metaFallback(arena, self.io, session_dir, projection.model);
                if (fallback.len == 0) continue;
                saw_meta = true;
                var touched = std.StringHashMap(void).init(arena);
                for (fallback) |event| try self.applyEvent(arena, event, rates, period, timezone, local_now, bucket_count, total_buckets, &models, &model_index, &offset_cache, &touched, &currency_cost, published.symbol);
                continue;
            }
            saw_journal = true;
            var touched = std.StringHashMap(void).init(arena);
            for (projection.events.items) |event| {
                try self.applyEvent(arena, event, rates, period, timezone, local_now, bucket_count, total_buckets, &models, &model_index, &offset_cache, &touched, &currency_cost, published.symbol);
            }
            var touched_it = touched.iterator();
            while (touched_it.next()) |kv| {
                const idx = model_index.get(kv.key_ptr.*) orelse continue;
                models.items[idx].sessions += 1;
            }
        }

        // 发布文件未明确设置货币时，按费用占比最大的事件币种决定展示符号（无币种事件沿用默认符号）。
        if (!published.explicit and currency_cost.count() > 0) {
            var best_symbol = published.symbol;
            var best_cost: f64 = -1;
            var currency_it = currency_cost.iterator();
            while (currency_it.next()) |entry| {
                if (entry.value_ptr.* > best_cost) {
                    best_cost = entry.value_ptr.*;
                    best_symbol = entry.key_ptr.*;
                }
            }
            published.symbol = best_symbol;
            published.code = currencyCodeForSymbol(best_symbol) orelse published.code;
        }

        // 按模型费用降序排序。
        std.mem.sort(ModelAgg, models.items, {}, struct {
            fn lessThan(_: void, a: ModelAgg, b: ModelAgg) bool {
                return a.total.cost > b.total.cost;
            }
        }.lessThan);

        const body = try writeReport(arena, period, timezone, published, labels, tips, total_buckets, models.items, services.items, saw_journal, saw_meta);
        return try self.allocator.dupe(u8, body);
    }

    /// 把一条事件计入总桶与对应模型桶（按周期索引；范围外跳过）。
    fn applyEvent(
        self: *UsageService,
        arena: std.mem.Allocator,
        event: Event,
        rates: ?Rates,
        period: Period,
        timezone: []const u8,
        local_now: LocalParts,
        bucket_count: usize,
        total_buckets: []Bucket,
        models: *std.ArrayList(ModelAgg),
        model_index: *std.StringHashMap(usize),
        offset_cache: *std.AutoHashMap(i64, i64),
        touched: *std.StringHashMap(void),
        currency_cost: *std.StringHashMap(f64),
        default_symbol: []const u8,
    ) !void {
        const hour_key = @divFloor(event.ts, 3600);
        const offset = offset_cache.get(hour_key) orelse blk: {
            const value = pricing.timezoneOffsetSeconds(self.io, timezone, event.ts);
            try offset_cache.put(hour_key, value);
            break :blk value;
        };
        const ev = localParts(event.ts, offset);
        const index: usize = switch (period) {
            .today => if (ev.epoch_day != local_now.epoch_day) return else @intCast(@divFloor(ev.day_seconds, 3600)),
            .week => blk: {
                const diff = local_now.epoch_day - ev.epoch_day;
                if (diff < 0 or diff > 6) return;
                break :blk @intCast(6 - diff);
            },
            .month => if (ev.year != local_now.year or ev.month != local_now.month or ev.day > local_now.day) return else @as(usize, ev.day) - 1,
            .year => if (ev.year != local_now.year) return else @as(usize, ev.month) - 1,
        };
        if (index >= bucket_count) return;

        // 费用构成：优先使用事件自带分项（网关回传 cost_parts）；否则按本地费率估算后归一到该事件的 cost_usd；
        // 无分项且无费率/未知费用归入「其他」或忽略。
        var parts = [5]f64{ 0, 0, 0, 0, 0 };
        if (event.cost > 0) {
            if (event.cost_known) {
                if (event.has_cost_parts) {
                    const given = event.cost_parts[0] + event.cost_parts[1] + event.cost_parts[2] + event.cost_parts[3];
                    parts = .{ event.cost_parts[1], event.cost_parts[0], event.cost_parts[2], event.cost_parts[3],
                               if (event.cost > given) event.cost - given else 0 };
                } else if (rates) |rate| {
                    const raw_hit = @as(f64, @floatFromInt(event.cached)) * rate.cached;
                    const raw_miss = @as(f64, @floatFromInt(event.plain)) * rate.input;
                    const raw_write = @as(f64, @floatFromInt(event.written)) * rate.cache_write;
                    const raw_out = @as(f64, @floatFromInt(event.output)) * rate.output;
                    const raw_total = raw_hit + raw_miss + raw_write + raw_out;
                    if (raw_total > 0) {
                        const scale = event.cost / raw_total;
                        parts = .{ raw_hit * scale, raw_miss * scale, raw_write * scale, raw_out * scale, 0 };
                    } else parts[4] = event.cost;
                } else parts[4] = event.cost;
            }
        }
        addToBucket(&total_buckets[index], event, parts);
        if (event.cost > 0) {
            const symbol = if (event.currency.len > 0) event.currency else default_symbol;
            const total = currency_cost.get(symbol) orelse 0;
            try currency_cost.put(symbol, total + event.cost);
        }

        const existing = model_index.get(event.model);
        const idx = if (existing) |value| value else blk: {
            const new_index = models.items.len;
            const buckets = try arena.alloc(Bucket, bucket_count);
            @memset(buckets, .{});
            const name = try arena.dupe(u8, event.model);
            try models.append(arena, .{ .name = name, .buckets = buckets });
            try model_index.put(name, new_index);
            break :blk new_index;
        };
        addToBucket(&models.items[idx].buckets[index], event, parts);
        addToBucket(&models.items[idx].total, event, parts);
        try touched.put(event.model, {});
    }
};


/// 币种符号反查代码（展示时与货币符号成对输出；CNY 与 JPY 同为 ¥，按币种表顺序取 CNY）。
fn currencyCodeForSymbol(symbol: []const u8) ?[]const u8 {
    for (pricing.currency_table) |entry| {
        if (std.mem.eql(u8, entry.symbol, symbol)) return entry.code;
    }
    return null;
}

/// 本地日期时间信息（由 Unix 秒加时区偏移得到）。
const LocalParts = struct {
    epoch_day: i64,
    day_seconds: i64,
    year: u32,
    month: u32,
    day: u32,
};

/// 把 Unix 秒换算到本地日期时间。
fn localParts(epoch: i64, offset: i64) LocalParts {
    const local = epoch + offset;
    const epoch_day = @divFloor(local, 86_400);
    const day_seconds = @mod(local, 86_400);
    const seconds: u64 = if (local > 0) @intCast(local) else 0;
    const year_day = (std.time.epoch.EpochSeconds{ .secs = seconds }).getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    return .{
        .epoch_day = epoch_day,
        .day_seconds = day_seconds,
        .year = year_day.year,
        .month = month_day.month.numeric(),
        .day = month_day.day_index + 1,
    };
}

/// 由 epoch 天数取本地月/日（用于生成时间桶标签）。
fn localDayFromEpochDay(epoch_day: i64) struct { month: u32, day: u32 } {
    const seconds: u64 = if (epoch_day > 0) @intCast(epoch_day * 86_400) else 0;
    const year_day = (std.time.epoch.EpochSeconds{ .secs = seconds }).getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    return .{ .month = month_day.month.numeric(), .day = month_day.day_index + 1 };
}

/// 分配字符串数组（每个元素后续填充）。
fn allocatorStrings(arena: std.mem.Allocator, count: usize) ![][]const u8 {
    const list = try arena.alloc([]const u8, count);
    @memset(list, "");
    return list;
}

/// 会话配置解析结果：模型、连接 id、服务标签与可选费率。
/// 从 JSON 值解析费率对象（每 token 单价）；缺少 input/output 视为无费率。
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

/// 读取并解析计价器发布文件（schema freehand-pricing/1）：货币与条目费率。
fn readPublished(arena: std.mem.Allocator, io: std.Io, publish_path: ?[]const u8) !Published {
    const path = publish_path orelse return Published{};
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, path, arena, .limited(16 * 1024 * 1024)) catch return Published{};
    const parsed = std.json.parseFromSlice(std.json.Value, arena, bytes, .{}) catch return Published{};
    if (parsed.value != .object) return Published{};
    const obj = parsed.value.object;
    if (!std.mem.eql(u8, stringField(obj, "schema") orelse "", "freehand-pricing/1")) return Published{};
    var result = Published{};
    if (obj.get("currency")) |currency| {
        if (currency == .object) {
            if (stringField(currency.object, "symbol")) |symbol| {
                if (symbol.len > 0) {
                    result.symbol = symbol;
                    result.explicit = true;
                }
            }
            if (stringField(currency.object, "code")) |code| {
                if (code.len > 0) result.code = code;
            }
        }
    }
    if (obj.get("entries")) |entries| {
        if (entries == .array) {
            var list: std.ArrayList(PublishedEntry) = .empty;
            for (entries.array.items) |entry| {
                if (entry != .object) continue;
                const item = entry.object;
                const provider = stringField(item, "provider") orelse continue;
                const model = stringField(item, "model") orelse continue;
                if (item.get("pricing")) |pricing_value| {
                    if (ratesFromValue(pricing_value)) |rates| {
                        try list.append(arena, .{ .provider = provider, .model = model, .rates = rates });
                    }
                }
            }
            result.entries = list.items;
        }
    }
    return result;
}

/// 在发布条目中按 (连接 id, 模型名) 查找费率。
fn findPublishedRates(entries: []const PublishedEntry, connection_id: []const u8, model: []const u8) ?Rates {
    if (connection_id.len == 0 or model.len == 0) return null;
    for (entries) |entry| {
        if (std.mem.eql(u8, entry.provider, connection_id) and std.mem.eql(u8, entry.model, model)) return entry.rates;
    }
    return null;
}

/// 解析一行 journal.jsonl；只保留 model_call 与 cache_keepalive。事件模型字符串由调用方 allocator 持有。
/// 会话没有 journal 时的回退：用 .state/meta.json 的累计值构造一条事件（时间取 meta 修改时间）。
fn metaFallback(arena: std.mem.Allocator, io: std.Io, session_dir: []const u8, model: []const u8) ![]const Event {
    const meta_path = try std.fmt.allocPrint(arena, "{s}/.state/meta.json", .{session_dir});
    const stat = std.Io.Dir.cwd().statFile(io, meta_path, .{}) catch return &.{};
    const bytes = std.Io.Dir.cwd().readFileAlloc(io, meta_path, arena, .limited(4 * 1024 * 1024)) catch return &.{};
    const parsed = std.json.parseFromSlice(std.json.Value, arena, bytes, .{}) catch return &.{};
    if (parsed.value != .object) return &.{};
    const obj = parsed.value.object;
    const input = uintField(obj, "input_tokens");
    const cached = uintField(obj, "cached_tokens");
    const written = uintField(obj, "cache_write_tokens");
    const output = uintField(obj, "output_tokens");
    const cost = numberField(obj, "cost_usd") orelse 0;
    const cost_known = if (obj.get("cost_known")) |value| switch (value) {
        .bool => |v| v,
        else => true,
    } else true;
    const calls = uintField(obj, "model_calls");
    const currency = if (stringField(obj, "cost_currency")) |code| pricing.currencySymbol(code) orelse "" else "";
    var parts: [4]f64 = .{ 0, 0, 0, 0 };
    var has_parts = false;
    if (obj.get("cost_parts")) |parts_value| {
        if (parts_value == .object) {
            const keys = [_][]const u8{ "input_miss", "input_hit", "cache_write", "output" };
            has_parts = true;
            for (keys, 0..) |key, i| {
                parts[i] = numberField(parts_value.object, key) orelse {
                    has_parts = false;
                    break;
                };
            }
        }
    }
    if (input == 0 and output == 0 and cost == 0) return &.{};
    const list = try arena.alloc(Event, 1);
    list[0] = .{
        .ts = stat.mtime.toSeconds(),
        .model = try arena.dupe(u8, if (model.len > 0) model else "未知模型"),
        .calls = @intCast(@min(calls, std.math.maxInt(u32))),
        .cached = cached,
        .plain = if (input > cached + written) input - cached - written else 0,
        .written = written,
        .output = output,
        .cost = cost,
        .cost_known = cost_known,
        .currency = currency,
        .cost_parts = parts,
        .has_cost_parts = has_parts,
    };
    return list;
}

/// 把一条事件的费用、调用次数、tokens 与构成累加进桶。
fn addToBucket(bucket: *Bucket, event: Event, parts: [5]f64) void {
    bucket.cost += event.cost;
    bucket.calls += event.calls;
    bucket.cached += event.cached;
    bucket.plain += event.plain;
    bucket.written += event.written;
    bucket.output += event.output;
    bucket.input_hit += parts[0];
    bucket.input_miss += parts[1];
    bucket.cache_write += parts[2];
    bucket.out_cost += parts[3];
    bucket.other += parts[4];
}

/// 读取 JSON 字符串字段。
fn stringField(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .string => |text| text,
        else => null,
    };
}

/// 读取 JSON 数值字段（整数或浮点）。
fn numberField(obj: std.json.ObjectMap, key: []const u8) ?f64 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .integer => |v| @floatFromInt(v),
        .float => |v| v,
        else => null,
    };
}

/// 读取 JSON 非负整数字段（缺失或负数按 0）。
fn uintField(obj: std.json.ObjectMap, key: []const u8) u64 {
    const value = obj.get(key) orelse return 0;
    return switch (value) {
        .integer => |v| if (v > 0) @intCast(v) else 0,
        .float => |v| if (v > 0) @intFromFloat(v) else 0,
        else => 0,
    };
}

/// 生成最终 JSON 报告（写入 arena，调用方再复制到基础分配器）。
fn writeReport(
    arena: std.mem.Allocator,
    period: Period,
    timezone: []const u8,
    published: Published,
    labels: []const []const u8,
    tips: []const []const u8,
    total_buckets: []const Bucket,
    models: []const ModelAgg,
    services: []const []const u8,
    saw_journal: bool,
    saw_meta: bool,
) ![]const u8 {
    var buffer = std.Io.Writer.Allocating.init(arena);
    var jw: std.json.Stringify = .{ .writer = &buffer.writer };
    var totals = Bucket{};
    for (total_buckets) |bucket| {
        totals.cost += bucket.cost;
        totals.calls += bucket.calls;
        totals.cached += bucket.cached;
        totals.plain += bucket.plain;
        totals.written += bucket.written;
        totals.output += bucket.output;
        totals.input_hit += bucket.input_hit;
        totals.input_miss += bucket.input_miss;
        totals.cache_write += bucket.cache_write;
        totals.out_cost += bucket.out_cost;
        totals.other += bucket.other;
    }
    try jw.beginObject();
    try jw.objectField("period");
    try jw.write(@tagName(period));
    try jw.objectField("granularity");
    try jw.write(period.granularityText());
    try jw.objectField("timezone");
    try jw.write(timezone);
    try jw.objectField("currency");
    try jw.write(published.symbol);
    try jw.objectField("currencyCode");
    try jw.write(published.code);
    try jw.objectField("services");
    try jw.write(services);
    try jw.objectField("totals");
    try writeBucket(&jw, totals, false);
    try jw.objectField("buckets");
    try jw.beginArray();
    for (total_buckets, 0..) |bucket, i| {
        try jw.beginObject();
        try jw.objectField("label");
        try jw.write(labels[i]);
        try jw.objectField("tip");
        try jw.write(tips[i]);
        try writeBucketFields(&jw, bucket);
        try jw.endObject();
    }
    try jw.endArray();
    try jw.objectField("models");
    try jw.beginArray();
    for (models) |model| {
        try jw.beginObject();
        try jw.objectField("model");
        try jw.write(model.name);
        try jw.objectField("sessions");
        try jw.write(model.sessions);
        try writeBucketFields(&jw, model.total);
        try jw.objectField("buckets");
        try jw.beginArray();
        for (model.buckets, 0..) |bucket, i| {
            try jw.beginObject();
            try jw.objectField("label");
            try jw.write(labels[i]);
            try jw.objectField("tip");
            try jw.write(tips[i]);
            try writeBucketFields(&jw, bucket);
            try jw.endObject();
        }
        try jw.endArray();
        try jw.endObject();
    }
    try jw.endArray();
    try jw.objectField("source");
    try jw.write(if (saw_journal and saw_meta) "mixed" else if (saw_journal) "journal" else if (saw_meta) "meta" else "none");
    try jw.endObject();
    return buffer.toOwnedSlice();
}

/// 写出桶对象（含 tokens 与 parts 子对象）。
fn writeBucket(jw: *std.json.Stringify, bucket: Bucket, with_label: bool) !void {
    _ = with_label;
    try jw.beginObject();
    try writeBucketFields(jw, bucket);
    try jw.endObject();
}

/// 写出桶字段：cost/calls/tokens/parts。
fn writeBucketFields(jw: *std.json.Stringify, bucket: Bucket) !void {
    try jw.objectField("cost");
    try jw.write(bucket.cost);
    try jw.objectField("calls");
    try jw.write(bucket.calls);
    try jw.objectField("tokens");
    try jw.beginObject();
    try jw.objectField("cached");
    try jw.write(bucket.cached);
    try jw.objectField("plain");
    try jw.write(bucket.plain);
    try jw.objectField("written");
    try jw.write(bucket.written);
    try jw.objectField("output");
    try jw.write(bucket.output);
    try jw.endObject();
    try jw.objectField("parts");
    try jw.beginObject();
    try jw.objectField("inputHit");
    try jw.write(bucket.input_hit);
    try jw.objectField("inputMiss");
    try jw.write(bucket.input_miss);
    try jw.objectField("cacheWrite");
    try jw.write(bucket.cache_write);
    try jw.objectField("output");
    try jw.write(bucket.out_cost);
    try jw.objectField("other");
    try jw.write(bucket.other);
    try jw.endObject();
}

test "用量服务：小时/天分桶、费用构成、模型聚合与 meta 回退" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const root = test_tmp ++ "/fh_usage_service_test";
    std.Io.Dir.cwd().deleteTree(io, root) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, root) catch {};

    const home = root ++ "/home";
    const publish_root = root ++ "/publish";
    try std.Io.Dir.cwd().createDirPath(io, home ++ "/sessions/s1/log");
    try std.Io.Dir.cwd().createDirPath(io, home ++ "/sessions/s1/.state");
    try std.Io.Dir.cwd().createDirPath(io, home ++ "/sessions/s2/.state");
    try std.Io.Dir.cwd().createDirPath(io, publish_root);

    // 发布文件：CNY/¥ 与一条按连接命中的费率（给没有 pricing_per_token 的会话）。
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = publish_root ++ "/pricing.json", .data =
        \\{"schema":"freehand-pricing/1","currency":{"code":"CNY","symbol":"¥"},"entries":[
        \\  {"provider":"connP","model":"m1","pricing":{"input":0.000001,"cached_input":0.0000001,"cache_write":0.000001,"output":0.000002}}
        \\]}
    });

    // 时间基准：真实当前时间 + Asia/Shanghai 本地日。
    const now_epoch = std.Io.Timestamp.now(io, .real).toSeconds();
    const offset = pricing.timezoneOffsetSeconds(io, "Asia/Shanghai", now_epoch);
    const local_now = localParts(now_epoch, offset);
    const day_start = now_epoch - @mod(now_epoch + offset, 86_400);
    const ts_10 = day_start + 10 * 3600; // 今天 10:00 本地
    const ts_14 = day_start + 14 * 3600; // 今天 14:00 本地
    const ts_yesterday = ts_10 - 86_400;

    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = home ++ "/sessions/s1/session.json", .data = "{\"id\":\"s1\"}" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = home ++ "/sessions/s1/config.json", .data =
        \\{"model":"deepseek-flash","connection_id":"conn1","provider":"openai-chat","api_base":"https://api.deepseek.com/v1",
        \\ "pricing_per_token":{"input":0.000002,"cached_input":0.0000002,"cache_write":0.000002,"output":0.000008}}
    });
    const journal = try std.fmt.allocPrint(allocator,
        \\{{"ts":{d}.5,"kind":"model_call","request_model":"deepseek-flash","input_tokens":1000000,"cached_tokens":800000,"cache_write_tokens":0,"output_tokens":50000,"cost_usd":0.96}}
        \\{{"ts":{d}.5,"kind":"cache_keepalive","input_tokens":1000000,"cached_tokens":1000000,"cache_write_tokens":0,"output_tokens":0,"cost_usd":0.2}}
        \\{{"ts":{d}.5,"kind":"model_call","request_model":"deepseek-flash","input_tokens":500000,"cached_tokens":400000,"cache_write_tokens":0,"output_tokens":10000,"cost_usd":0.36}}
        \\{{"ts":{d}.5,"kind":"model_call","request_model":"deepseek-flash","input_tokens":100000,"cached_tokens":0,"cache_write_tokens":0,"output_tokens":1000,"cost_usd":0.208}}
        \\{{"ts":{d}.5,"kind":"tool_call","tool":"bash"}}
    , .{ ts_10, ts_10 + 120, ts_14, ts_yesterday, ts_10 + 60 });
    defer allocator.free(journal);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = home ++ "/sessions/s1/log/journal.jsonl", .data = journal });

    // s2：没有 journal，只有 meta（回退到会话级累计，服务标签不同）。
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = home ++ "/sessions/s2/session.json", .data = "{\"id\":\"s2\"}" });
    // s2 没有 pricing_per_token：费率应来自发布文件条目 (connP, m1)。
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = home ++ "/sessions/s2/config.json", .data =
        \\{"model":"m1","connection_id":"connP","provider":"openai-chat","api_base":"https://other.example/v1"}
    });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = home ++ "/sessions/s2/.state/meta.json", .data =
        \\{"input_tokens":200000,"cached_tokens":100000,"cache_write_tokens":0,"output_tokens":10000,"cost_usd":0.5,"cost_known":true,"model_calls":2}
    });

    var index = try sessions.SessionIndex.init(allocator, io, home);
    defer index.deinit();
    var service = try UsageService.init(allocator, io, home, publish_root, &index);
    defer service.deinit();

    // --- 今天（按小时，只看 api.deepseek.com 服务）---
    var args_today = try testArgs(allocator, "today", "Asia/Shanghai", "api.deepseek.com");
    defer args_today.deinit(allocator);
    const today_json = try service.query(args_today, now_epoch);
    defer allocator.free(today_json);
    try std.testing.expect(std.mem.indexOf(u8, today_json, "\"currency\":\"¥\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, today_json, "\"currencyCode\":\"CNY\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, today_json, "\"granularity\":\"hour\"") != null);
    // 调用的解析：10 点桶 = ¥0.96 调用 + ¥0.20 keepalive 费用；14 点桶 = ¥0.36。
    const parsed_today = try std.json.parseFromSlice(std.json.Value, allocator, today_json, .{});
    defer parsed_today.deinit();
    const today_obj = parsed_today.value.object;
    const totals_today = today_obj.get("totals").?.object;
    try std.testing.expectApproxEqAbs(@as(f64, 1.52), totals_today.get("cost").?.float, 1e-9);
    try std.testing.expectEqual(@as(i64, 2), totals_today.get("calls").?.integer);
    const buckets_today = today_obj.get("buckets").?.array.items;
    try std.testing.expectEqual(@as(usize, 24), buckets_today.len);
    try std.testing.expectApproxEqAbs(@as(f64, 1.16), buckets_today[localHour(ts_10, offset)].object.get("cost").?.float, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.36), buckets_today[localHour(ts_14, offset)].object.get("cost").?.float, 1e-9);
    try std.testing.expectEqualStrings("10:00~11:00", buckets_today[10].object.get("tip").?.string);
    try std.testing.expectEqualStrings("10:00", buckets_today[10].object.get("label").?.string);
    const parts_14 = buckets_today[localHour(ts_14, offset)].object.get("parts").?.object;
    try std.testing.expectApproxEqAbs(@as(f64, 0.2), parts_14.get("inputMiss").?.float, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.08), parts_14.get("inputHit").?.float, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.08), parts_14.get("output").?.float, 1e-9);

    // --- 最近 7 天：包含昨天 10 点的 ¥0.208 ---
    var args_week = try testArgs(allocator, "week", "Asia/Shanghai", "api.deepseek.com");
    defer args_week.deinit(allocator);
    const week_json = try service.query(args_week, now_epoch);
    defer allocator.free(week_json);
    const parsed_week = try std.json.parseFromSlice(std.json.Value, allocator, week_json, .{});
    defer parsed_week.deinit();
    const week_totals = parsed_week.value.object.get("totals").?.object;
    try std.testing.expectApproxEqAbs(@as(f64, 1.728), week_totals.get("cost").?.float, 1e-9);
    try std.testing.expectEqual(@as(i64, 3), week_totals.get("calls").?.integer);

    // --- 最近 7 天不过滤服务：s2 的 meta 回退（deepseek-chat，¥0.5，2 次）也计入 ---
    var args_all = try testArgs(allocator, "week", "Asia/Shanghai", "");
    defer args_all.deinit(allocator);
    const all_json = try service.query(args_all, now_epoch);
    defer allocator.free(all_json);
    const parsed_all = try std.json.parseFromSlice(std.json.Value, allocator, all_json, .{});
    defer parsed_all.deinit();
    const models = parsed_all.value.object.get("models").?.array.items;
    try std.testing.expectEqual(@as(usize, 2), models.len);
    try std.testing.expect(std.mem.eql(u8, models[0].object.get("model").?.string, "deepseek-flash"));
    try std.testing.expect(std.mem.eql(u8, models[1].object.get("model").?.string, "m1"));
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), models[1].object.get("cost").?.float, 1e-9);
    try std.testing.expectEqual(@as(i64, 2), models[1].object.get("calls").?.integer);
    // 发布文件费率 (connP, m1)：plain 100k×1e-6 + cached 100k×1e-7 + output 10k×2e-6 = 0.13，归一到 cost 0.5；
    // 不应整体落入 other（否则说明读取会话配置/发布条目失败）。
    const m1_parts = models[1].object.get("parts").?.object;
    try std.testing.expectApproxEqAbs(@as(f64, 0.5 * 0.1 / 0.13), m1_parts.get("inputMiss").?.float, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), testNumber(m1_parts.get("other").?), 1e-9);
    // 使用 pricing_per_token 的 deepseek-flash 会话同样分出构成，不落入 other。
    try std.testing.expectApproxEqAbs(@as(f64, 0.8), models[0].object.get("parts").?.object.get("inputMiss").?.float, 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.0), testNumber(models[0].object.get("parts").?.object.get("other").?), 1e-9);
    _ = local_now;
}

/// 用全新索引执行一次查询（模拟重启：已有投影从 checkpoint 载入）。
fn queryWithFreshIndex(allocator: std.mem.Allocator, io: std.Io, home: []const u8, publish_root: ?[]const u8, args: std.json.ObjectMap, now_epoch: i64) ![]u8 {
    var index = try sessions.SessionIndex.init(allocator, io, home);
    defer index.deinit();
    var service = try UsageService.init(allocator, io, home, publish_root, &index);
    defer service.deinit();
    return service.query(args, now_epoch);
}

test "用量服务：事件币种与分项决定默认展示，发布文件显式货币优先" {
    const allocator = std.testing.allocator;
    const io = std.testing.io;
    const root = test_tmp ++ "/fh_usage_currency_test";
    std.Io.Dir.cwd().deleteTree(io, root) catch {};
    defer std.Io.Dir.cwd().deleteTree(io, root) catch {};

    const home = root ++ "/home";
    try std.Io.Dir.cwd().createDirPath(io, home ++ "/sessions/gw/log");
    try std.Io.Dir.cwd().createDirPath(io, home ++ "/sessions/gw/.state");
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = home ++ "/sessions/gw/session.json", .data = "{\"id\":\"gw\"}" });
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = home ++ "/sessions/gw/config.json", .data =
        \\{"model":"glm-5.3-flash","connection_id":"connGW","provider":"openai-chat","api_base":"http://localhost:8787/v1"}
    });
    const now_epoch = std.Io.Timestamp.now(io, .real).toSeconds();
    const offset = pricing.timezoneOffsetSeconds(io, "Asia/Shanghai", now_epoch);
    const day_start = now_epoch - @mod(now_epoch + offset, 86_400);
    const ts = day_start + 10 * 3600;
    // 第一行：网关回传（CNY + cost_parts 四项）；第二行：普通上游（无币种、无分项）。
    const journal = try std.fmt.allocPrint(allocator,
        \\{{"ts":{d}.5,"kind":"model_call","request_model":"glm-5.3-flash","input_tokens":1000,"output_tokens":100,"cost_usd":0.9,"cost_currency":"CNY","cost_credits":9,"cost_parts":{{"input_miss":0.5,"input_hit":0.1,"cache_write":0.05,"output":0.25}}}}
        \\{{"ts":{d}.6,"kind":"model_call","request_model":"deepseek-flash","input_tokens":1000,"output_tokens":100,"cost_usd":0.1}}
        ++ "\n", .{ ts, ts + 1 });
    defer allocator.free(journal);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = home ++ "/sessions/gw/log/journal.jsonl", .data = journal });

    var args = try testArgs(allocator, "today", "Asia/Shanghai", "");
    defer args.deinit(allocator);

    // 1) 没有发布文件：网关事件（CNY，费用占比更大）决定展示币种为 ¥ / CNY；分项直接取 cost_parts。
    const json = try queryWithFreshIndex(allocator, io, home, null, args, now_epoch);
    defer allocator.free(json);
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, json, .{});
    defer parsed.deinit();
    const report = parsed.value.object;
    try std.testing.expectEqualStrings("¥", report.get("currency").?.string);
    try std.testing.expectEqualStrings("CNY", report.get("currencyCode").?.string);
    const totals = report.get("totals").?.object;
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), testNumber(totals.get("cost").?), 1e-9);
    const parts = totals.get("parts").?.object;
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), testNumber(parts.get("inputMiss").?), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.1), testNumber(parts.get("inputHit").?), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.05), testNumber(parts.get("cacheWrite").?), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.25), testNumber(parts.get("output").?), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.1), testNumber(parts.get("other").?), 1e-9);

    // 2) 重启后从 checkpoint 载入：事件币种与分项保持。
    const json_reload = try queryWithFreshIndex(allocator, io, home, null, args, now_epoch);
    defer allocator.free(json_reload);
    const parsed_reload = try std.json.parseFromSlice(std.json.Value, allocator, json_reload, .{});
    defer parsed_reload.deinit();
    const reload_report = parsed_reload.value.object;
    try std.testing.expectEqualStrings("¥", reload_report.get("currency").?.string);
    const reload_parts = reload_report.get("totals").?.object.get("parts").?.object;
    try std.testing.expectApproxEqAbs(@as(f64, 0.5), testNumber(reload_parts.get("inputMiss").?), 1e-9);
    try std.testing.expectApproxEqAbs(@as(f64, 0.25), testNumber(reload_parts.get("output").?), 1e-9);

    // 3) 发布文件明确设置了 USD：以发布文件为准（全局口径由计价器决定）。
    const publish_root = root ++ "/publish";
    try std.Io.Dir.cwd().createDirPath(io, publish_root);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = publish_root ++ "/pricing.json", .data =
        \\{"schema":"freehand-pricing/1","currency":{"code":"USD","symbol":"$"},"entries":[]}
    });
    const json2 = try queryWithFreshIndex(allocator, io, home, publish_root, args, now_epoch);
    defer allocator.free(json2);
    const parsed2 = try std.json.parseFromSlice(std.json.Value, allocator, json2, .{});
    defer parsed2.deinit();
    try std.testing.expectEqualStrings("$", parsed2.value.object.get("currency").?.string);
    try std.testing.expectEqualStrings("USD", parsed2.value.object.get("currencyCode").?.string);
}

/// 测试辅助：把参数表写入 JSON 对象（period/timezone/service）。
fn testArgs(allocator: std.mem.Allocator, period: []const u8, timezone: []const u8, service: []const u8) !std.json.ObjectMap {
    var map = try std.json.ObjectMap.init(allocator, &.{}, &.{});
    try map.put(allocator, "period", .{ .string = period });
    try map.put(allocator, "timezone", .{ .string = timezone });
    try map.put(allocator, "service", .{ .string = service });
    return map;
}

/// 测试辅助：把 JSON 数值统一转成 f64（整数或浮点）。
fn testNumber(value: std.json.Value) f64 {
    return switch (value) {
        .integer => |v| @floatFromInt(v),
        .float => |v| v,
        else => 0,
    };
}

/// 测试辅助：某 Unix 秒在给定时区下的本地小时（0-23）。
fn localHour(epoch: i64, offset: i64) usize {
    return @intCast(@divFloor(@mod(epoch + offset, 86_400), 3600));
}
