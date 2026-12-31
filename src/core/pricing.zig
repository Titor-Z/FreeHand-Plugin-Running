const std = @import("std");
const hash = @import("hash.zig");

/// 计价器文档主键长度：16 位十六进制（4B 秒级时间戳 + 2B 随机 + 2B 自增）。
pub const id_length: usize = 16;

/// 价格表文档：名称与每百万 token 单价（美元口径）。
pub const Rate = struct {
    id: []const u8,
    name: []const u8,
    created_at: []const u8,
    updated_at: ?[]const u8,
    input_miss: f64,
    input_hit: f64,
    cache_write: ?f64,
    output: f64,

    /// 释放文档持有的字符串。
    pub fn deinit(self: *Rate, allocator: std.mem.Allocator) void {
        allocator.free(self.id);
        allocator.free(self.name);
        allocator.free(self.created_at);
        if (self.updated_at) |v| allocator.free(v);
    }
};

/// 日历文档：命名日期集合，日期为 "YYYY-MM-DD"（精确）或 "MM-DD"（每年循环）。
pub const Calendar = struct {
    id: []const u8,
    name: []const u8,
    created_at: []const u8,
    updated_at: ?[]const u8,
    region: ?[]const u8,
    dates: std.ArrayList([]const u8),

    /// 释放文档持有的字符串与日期列表。
    pub fn deinit(self: *Calendar, allocator: std.mem.Allocator) void {
        allocator.free(self.id);
        allocator.free(self.name);
        allocator.free(self.created_at);
        if (self.updated_at) |v| allocator.free(v);
        if (self.region) |v| allocator.free(v);
        for (self.dates.items) |item| allocator.free(item);
        self.dates.deinit(allocator);
    }
};

/// 时段区间：半开区间 [start, end)，格式 "HH:MM"。
pub const TimeRange = struct {
    start: []const u8,
    end: []const u8,

    /// 释放时段字符串。
    pub fn deinit(self: *TimeRange, allocator: std.mem.Allocator) void {
        allocator.free(self.start);
        allocator.free(self.end);
    }
};

/// 规则文档：时间条件（全部取交集）+ 引用一张价格表；为空的条件不限制。
pub const Rule = struct {
    id: []const u8,
    name: []const u8,
    created_at: []const u8,
    updated_at: ?[]const u8,
    rate_id: []const u8,
    /// IANA 时区名，规则条件按该时区的本地时间求值。
    timezone: []const u8,
    /// 星期（1=周一 … 7=周日），空 = 任意星期。
    weekdays: std.ArrayList(u8),
    /// 时段列表，空 = 全天。
    ranges: std.ArrayList(TimeRange),
    /// 包含日历集合（任一命中即算包含），空 = 不启用。
    include_calendars: std.ArrayList([]const u8),
    /// 排除日历集合（任一命中即不匹配）。
    exclude_calendars: std.ArrayList([]const u8),
    /// 指定日期（非空时必须在列表内）。
    include_dates: std.ArrayList([]const u8),
    /// 排除日期。
    exclude_dates: std.ArrayList([]const u8),
    /// 有效期截止日（YYYY-MM-DD），过期即不参与匹配。
    valid_until: ?[]const u8,

    /// 释放规则持有的全部字段。
    pub fn deinit(self: *Rule, allocator: std.mem.Allocator) void {
        allocator.free(self.id);
        allocator.free(self.name);
        allocator.free(self.created_at);
        if (self.updated_at) |v| allocator.free(v);
        allocator.free(self.rate_id);
        allocator.free(self.timezone);
        self.weekdays.deinit(allocator);
        for (self.ranges.items) |*range| range.deinit(allocator);
        self.ranges.deinit(allocator);
        freeStringList(allocator, &self.include_calendars);
        freeStringList(allocator, &self.exclude_calendars);
        freeStringList(allocator, &self.include_dates);
        freeStringList(allocator, &self.exclude_dates);
        if (self.valid_until) |v| allocator.free(v);
    }
};

/// 释放字符串列表的每一项与容器。
fn freeStringList(allocator: std.mem.Allocator, list: *std.ArrayList([]const u8)) void {
    for (list.items) |item| allocator.free(item);
    list.deinit(allocator);
}

/// 方案文档：名称、别名与包含的规则 ID 列表；规则优先级由创建时间决定。
pub const Plan = struct {
    id: []const u8,
    name: []const u8,
    alias: ?[]const u8,
    created_at: []const u8,
    updated_at: ?[]const u8,
    rule_ids: std.ArrayList([]const u8),

    /// 释放文档持有的字符串与规则引用。
    pub fn deinit(self: *Plan, allocator: std.mem.Allocator) void {
        allocator.free(self.id);
        allocator.free(self.name);
        if (self.alias) |v| allocator.free(v);
        allocator.free(self.created_at);
        if (self.updated_at) |v| allocator.free(v);
        for (self.rule_ids.items) |item| allocator.free(item);
        self.rule_ids.deinit(allocator);
    }
};

/// 模型绑定文档：模型名 + 可选厂商（FreeHand 连接 id）+ 方案 + 模型级启停。
pub const Model = struct {
    id: []const u8,
    model: []const u8,
    provider: ?[]const u8,
    plan_id: []const u8,
    enabled: bool,
    created_at: []const u8,
    updated_at: ?[]const u8,

    /// 释放文档持有的字符串。
    pub fn deinit(self: *Model, allocator: std.mem.Allocator) void {
        allocator.free(self.id);
        allocator.free(self.model);
        if (self.provider) |v| allocator.free(v);
        allocator.free(self.plan_id);
        allocator.free(self.created_at);
        if (self.updated_at) |v| allocator.free(v);
    }
};

/// 一份生效价格：模型绑定 ID、FreeHand 连接 id、模型名与每 token 单价。
pub const EffectivePrice = struct {
    id: []const u8,
    provider: []const u8,
    model: []const u8,
    input: f64,
    cached_input: f64,
    cache_write: f64,
    output: f64,
};

/// 支持的计费货币：代码 → 符号（只切换显示单位，不做汇率换算）。
pub const currency_table = [_]struct { code: []const u8, symbol: []const u8 }{
    .{ .code = "USD", .symbol = "$" },
    .{ .code = "CNY", .symbol = "¥" },
    .{ .code = "EUR", .symbol = "€" },
    .{ .code = "GBP", .symbol = "£" },
    .{ .code = "JPY", .symbol = "¥" },
    .{ .code = "HKD", .symbol = "HK$" },
};

/// 计费货币设置：存在即表示启用自定义货币，null 表示使用 FreeHand 默认美元。
pub const CurrencySetting = struct {
    code: []const u8,

    /// 释放货币代码字符串。
    pub fn deinit(self: *CurrencySetting, allocator: std.mem.Allocator) void {
        allocator.free(self.code);
    }
};

/// 判断货币代码是否受支持。
pub fn isSupportedCurrency(code: []const u8) bool {
    for (currency_table) |entry| {
        if (std.mem.eql(u8, entry.code, code)) return true;
    }
    return false;
}

/// 取货币符号；未知代码返回 null。
pub fn currencySymbol(code: []const u8) ?[]const u8 {
    for (currency_table) |entry| {
        if (std.mem.eql(u8, entry.code, code)) return entry.symbol;
    }
    return null;
}

/// 五集合计价数据（calendars 与规则条件见各自类型注释，骨架与 pi-pricer v5 兼容）。
pub const PricingData = struct {
    allocator: std.mem.Allocator,
    rates: std.ArrayList(Rate),
    calendars: std.ArrayList(Calendar),
    rules: std.ArrayList(Rule),
    plans: std.ArrayList(Plan),
    models: std.ArrayList(Model),
    /// null = 未启用自定义货币（FreeHand 默认 $）；非空 = 全局按该货币显示计费单位。
    currency: ?CurrencySetting,

    /// 创建空数据集。
    pub fn init(allocator: std.mem.Allocator) PricingData {
        return .{
            .allocator = allocator,
            .rates = .empty,
            .calendars = .empty,
            .rules = .empty,
            .plans = .empty,
            .models = .empty,
            .currency = null,
        };
    }

    /// 释放全部文档。
    pub fn deinit(self: *PricingData) void {
        if (self.currency) |*item| item.deinit(self.allocator);
        for (self.rates.items) |*item| item.deinit(self.allocator);
        for (self.calendars.items) |*item| item.deinit(self.allocator);
        for (self.rules.items) |*item| item.deinit(self.allocator);
        for (self.plans.items) |*item| item.deinit(self.allocator);
        for (self.models.items) |*item| item.deinit(self.allocator);
        self.rates.deinit(self.allocator);
        self.calendars.deinit(self.allocator);
        self.rules.deinit(self.allocator);
        self.plans.deinit(self.allocator);
        self.models.deinit(self.allocator);
    }

    /// 查找价格表。
    pub fn findRate(self: *const PricingData, id: []const u8) ?*const Rate {
        for (self.rates.items) |*item| {
            if (std.mem.eql(u8, item.id, id)) return item;
        }
        return null;
    }

    /// 查找日历。
    pub fn findCalendar(self: *const PricingData, id: []const u8) ?*const Calendar {
        for (self.calendars.items) |*item| {
            if (std.mem.eql(u8, item.id, id)) return item;
        }
        return null;
    }

    /// 查找规则。
    pub fn findRule(self: *const PricingData, id: []const u8) ?*const Rule {
        for (self.rules.items) |*item| {
            if (std.mem.eql(u8, item.id, id)) return item;
        }
        return null;
    }

    /// 查找方案。
    pub fn findPlan(self: *const PricingData, id: []const u8) ?*Plan {
        for (self.plans.items) |*item| {
            if (std.mem.eql(u8, item.id, id)) return item;
        }
        return null;
    }

    /// 查找模型绑定。
    pub fn findModel(self: *const PricingData, id: []const u8) ?*Model {
        for (self.models.items) |*item| {
            if (std.mem.eql(u8, item.id, id)) return item;
        }
        return null;
    }

    /// 查找可写价格表。
    pub fn rateMut(self: *PricingData, id: []const u8) ?*Rate {
        for (self.rates.items) |*item| {
            if (std.mem.eql(u8, item.id, id)) return item;
        }
        return null;
    }

    /// 查找可写日历。
    pub fn calendarMut(self: *PricingData, id: []const u8) ?*Calendar {
        for (self.calendars.items) |*item| {
            if (std.mem.eql(u8, item.id, id)) return item;
        }
        return null;
    }

    /// 查找可写规则。
    pub fn ruleMut(self: *PricingData, id: []const u8) ?*Rule {
        for (self.rules.items) |*item| {
            if (std.mem.eql(u8, item.id, id)) return item;
        }
        return null;
    }

    /// 查找可写方案。
    pub fn planMut(self: *PricingData, id: []const u8) ?*Plan {
        for (self.plans.items) |*item| {
            if (std.mem.eql(u8, item.id, id)) return item;
        }
        return null;
    }

    /// 查找可写模型绑定。
    pub fn modelMut(self: *PricingData, id: []const u8) ?*Model {
        for (self.models.items) |*item| {
            if (std.mem.eql(u8, item.id, id)) return item;
        }
        return null;
    }

    /// 全量校验：ID 唯一、名称集合内唯一、(厂商, 模型) 唯一、引用闭合、数值非负有限。
    pub fn validate(self: *const PricingData) !void {
        for (self.rates.items, 0..) |rate, i| {
            try validateId(rate.id);
            try validateName(rate.name);
            try validateAmount(rate.input_miss);
            try validateAmount(rate.input_hit);
            try validateAmount(rate.output);
            if (rate.cache_write) |value| try validateAmount(value);
            for (self.rates.items[0..i]) |other| {
                if (std.mem.eql(u8, other.id, rate.id)) return error.DuplicateId;
                if (std.mem.eql(u8, other.name, rate.name)) return error.DuplicateName;
            }
        }
        if (self.currency) |currency| {
            if (!isSupportedCurrency(currency.code)) return error.InvalidCurrency;
        }
        for (self.calendars.items, 0..) |calendar, i| {
            try validateId(calendar.id);
            try validateName(calendar.name);
            for (calendar.dates.items) |date| {
                if (!isValidDateString(date)) return error.InvalidDate;
            }
            for (self.calendars.items[0..i]) |other| {
                if (std.mem.eql(u8, other.id, calendar.id)) return error.DuplicateId;
                if (std.mem.eql(u8, other.name, calendar.name)) return error.DuplicateName;
            }
        }
        for (self.rules.items, 0..) |rule, i| {
            try validateId(rule.id);
            try validateName(rule.name);
            if (self.findRate(rule.rate_id) == null) return error.DanglingRef;
            if (!isValidTimezoneName(rule.timezone)) return error.InvalidTimezone;
            for (rule.weekdays.items) |weekday| {
                if (weekday < 1 or weekday > 7) return error.InvalidWeekday;
            }
            for (rule.ranges.items) |range| {
                if (!isValidTimeString(range.start) or !isValidTimeString(range.end)) return error.InvalidTime;
                if (std.mem.order(u8, range.start, range.end) != .lt) return error.InvalidTime;
            }
            for (rule.include_calendars.items) |calendar_id| {
                if (self.findCalendar(calendar_id) == null) return error.DanglingRef;
            }
            for (rule.exclude_calendars.items) |calendar_id| {
                if (self.findCalendar(calendar_id) == null) return error.DanglingRef;
            }
            for (rule.include_dates.items) |date| {
                if (!isValidDateString(date)) return error.InvalidDate;
            }
            for (rule.exclude_dates.items) |date| {
                if (!isValidDateString(date)) return error.InvalidDate;
            }
            if (rule.valid_until) |limit| {
                if (limit.len != 10 or !isValidDateString(limit)) return error.InvalidDate;
            }
            for (self.rules.items[0..i]) |other| {
                if (std.mem.eql(u8, other.id, rule.id)) return error.DuplicateId;
                if (std.mem.eql(u8, other.name, rule.name)) return error.DuplicateName;
            }
        }
        for (self.plans.items, 0..) |plan, i| {
            try validateId(plan.id);
            try validateName(plan.name);
            for (plan.rule_ids.items) |rule_id| {
                if (self.findRule(rule_id) == null) return error.DanglingRef;
            }
            for (self.plans.items[0..i]) |other| {
                if (std.mem.eql(u8, other.id, plan.id)) return error.DuplicateId;
                if (std.mem.eql(u8, other.name, plan.name)) return error.DuplicateName;
            }
        }
        for (self.models.items, 0..) |model, i| {
            try validateId(model.id);
            if (model.model.len == 0) return error.InvalidModel;
            if (self.findPlan(model.plan_id) == null) return error.DanglingRef;
            for (self.models.items[0..i]) |other| {
                if (std.mem.eql(u8, other.id, model.id)) return error.DuplicateId;
                if (sameIdentity(&model, &other)) return error.DuplicateIdentity;
            }
        }
    }

    /// 解析全部模型：启用且已关联厂商，按 now_epoch 时刻评估方案内规则，得出每 token 单价。
    pub fn resolveAll(self: *const PricingData, allocator: std.mem.Allocator, io: std.Io, now_epoch: i64) !std.ArrayList(EffectivePrice) {
        var result: std.ArrayList(EffectivePrice) = .empty;
        errdefer {
            for (result.items) |item| {
                allocator.free(item.id);
                allocator.free(item.provider);
                allocator.free(item.model);
            }
            result.deinit(allocator);
        }
        for (self.models.items) |*model| {
            if (!model.enabled) continue;
            const provider = model.provider orelse continue;
            if (provider.len == 0) continue;
            const rate = self.effectiveRateFor(io, model, now_epoch) orelse continue;
            try result.append(allocator, .{
                .id = try allocator.dupe(u8, model.id),
                .provider = try allocator.dupe(u8, provider),
                .model = try allocator.dupe(u8, model.model),
                .input = rate.input_miss / 1_000_000.0,
                .cached_input = rate.input_hit / 1_000_000.0,
                .cache_write = (rate.cache_write orelse rate.input_miss) / 1_000_000.0,
                .output = rate.output / 1_000_000.0,
            });
        }
        return result;
    }

    /// 解析单个模型在 now_epoch 时刻命中的价格表：方案内规则按创建时间升序评估，后命中的覆盖先命中的。
    fn effectiveRateFor(self: *const PricingData, io: std.Io, model: *const Model, now_epoch: i64) ?*const Rate {
        const rule = self.matchedRule(io, model, now_epoch) orelse return null;
        return self.findRate(rule.rate_id);
    }

    /// 某模型在指定时刻命中的规则（方案内后创建覆盖先创建）；无命中返回 null。
    pub fn matchedRule(self: *const PricingData, io: std.Io, model: *const Model, now_epoch: i64) ?*const Rule {
        if (!model.enabled) return null;
        const plan = self.findPlan(model.plan_id) orelse return null;
        var winner: ?*const Rule = null;
        for (plan.rule_ids.items) |rule_id| {
            const rule = self.findRule(rule_id) orelse continue;
            if (!self.matchesRule(io, rule, now_epoch)) continue;
            if (winner) |current| {
                if (std.mem.order(u8, rule.created_at, current.created_at) == .gt) winner = rule;
            } else {
                winner = rule;
            }
        }
        return winner;
    }

    /// 生成当前时刻全部模型的解析报告 JSON 数组，供插件界面显示「此刻生效」与调试。
    pub fn resolveReportJson(self: *const PricingData, allocator: std.mem.Allocator, io: std.Io, now_epoch: i64) ![]u8 {
        var buffer = std.Io.Writer.Allocating.init(allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginArray();
        for (self.models.items) |*model| {
            const plan = self.findPlan(model.plan_id);
            const rule = self.matchedRule(io, model, now_epoch);
            const rate = if (rule) |matched| self.findRate(matched.rate_id) else null;
            try jw.beginObject();
            try jw.objectField("id");
            try jw.write(model.id);
            try jw.objectField("model");
            try jw.write(model.model);
            if (model.provider) |v| {
                try jw.objectField("provider");
                try jw.write(v);
            }
            try jw.objectField("matched");
            try jw.write(rate != null);
            try jw.objectField("isPeak");
            try jw.write(if (rule) |matched| (matched.weekdays.items.len > 0 or matched.ranges.items.len > 0) else false);
            if (plan) |value| {
                try jw.objectField("planId");
                try jw.write(value.id);
                try jw.objectField("planName");
                try jw.write(value.name);
                if (value.alias) |alias| {
                    try jw.objectField("planAlias");
                    try jw.write(alias);
                }
            }
            if (rule) |matched| {
                try jw.objectField("ruleId");
                try jw.write(matched.id);
                try jw.objectField("ruleName");
                try jw.write(matched.name);
            }
            if (rate) |value| {
                try jw.objectField("rateId");
                try jw.write(value.id);
                try jw.objectField("rateName");
                try jw.write(value.name);
                try jw.objectField("inputMiss");
                try jw.write(value.input_miss);
                try jw.objectField("inputHit");
                try jw.write(value.input_hit);
                try jw.objectField("cacheWrite");
                try jw.write(value.cache_write orelse value.input_miss);
                try jw.objectField("output");
                try jw.write(value.output);
            }
            try jw.endObject();
        }
        try jw.endArray();
        return buffer.toOwnedSlice();
    }

    /// 单条规则在指定时刻是否命中：各条件取交集，空条件不限制。
    fn matchesRule(self: *const PricingData, io: std.Io, rule: *const Rule, now_epoch: i64) bool {
        const info = localTimeInfo(io, rule.timezone, now_epoch);
        if (rule.valid_until) |limit| {
            if (std.mem.order(u8, &info.date_key, limit) == .gt) return false;
        }
        if (dateListHits(rule.exclude_dates.items, info)) return false;
        for (rule.exclude_calendars.items) |calendar_id| {
            const calendar = self.findCalendar(calendar_id) orelse continue;
            if (dateListHits(calendar.dates.items, info)) return false;
        }
        if (rule.include_calendars.items.len > 0) {
            var hit = false;
            for (rule.include_calendars.items) |calendar_id| {
                const calendar = self.findCalendar(calendar_id) orelse continue;
                if (dateListHits(calendar.dates.items, info)) {
                    hit = true;
                    break;
                }
            }
            if (!hit) return false;
        }
        if (rule.include_dates.items.len > 0 and !dateListHits(rule.include_dates.items, info)) return false;
        if (rule.weekdays.items.len > 0) {
            var weekday_ok = false;
            for (rule.weekdays.items) |weekday| {
                if (weekday == info.weekday) {
                    weekday_ok = true;
                    break;
                }
            }
            if (!weekday_ok) return false;
        }
        if (rule.ranges.items.len > 0) {
            var range_ok = false;
            for (rule.ranges.items) |range| {
                if (info.minutes >= timeToMinutes(range.start) and info.minutes < timeToMinutes(range.end)) {
                    range_ok = true;
                    break;
                }
            }
            if (!range_ok) return false;
        }
        return true;
    }
};

/// 规则在某时区下的本地时间信息，供条件匹配使用；weekday 为 1=周一 … 7=周日。
const LocalTimeInfo = struct {
    date_key: [10]u8,
    mmdd: [5]u8,
    weekday: u8,
    minutes: u16,
};

/// 把 Unix 秒换算到规则时区的本地日历日、星期与当天分钟数；时区数据缺失时按 UTC 处理。
fn localTimeInfo(io: std.Io, timezone: []const u8, epoch_seconds: i64) LocalTimeInfo {
    const offset = timezoneOffsetSeconds(io, timezone, epoch_seconds);
    const local = epoch_seconds + offset;
    const days = @divFloor(local, 86_400);
    const day_seconds = @mod(local, 86_400);
    const seconds: u64 = @intCast(local);
    const year_day = (std.time.epoch.EpochSeconds{ .secs = seconds }).getEpochDay().calculateYearDay();
    const month_day = year_day.calculateMonthDay();
    var info: LocalTimeInfo = undefined;
    _ = std.fmt.bufPrint(&info.date_key, "{d:0>4}-{d:0>2}-{d:0>2}", .{
        year_day.year, month_day.month.numeric(), month_day.day_index + 1,
    }) catch {};
    _ = std.fmt.bufPrint(&info.mmdd, "{d:0>2}-{d:0>2}", .{
        month_day.month.numeric(), month_day.day_index + 1,
    }) catch {};
    // 1970-01-01 是周四（4），按 1=周一 … 7=周日 换算。
    info.weekday = @intCast(@mod(days + 3, 7) + 1);
    info.minutes = @intCast(@divFloor(day_seconds, 60));
    return info;
}

/// 读取系统时区数据库，返回指定时刻相对 UTC 的偏移秒数；读不到时返回 0（UTC）。
pub fn timezoneOffsetSeconds(io: std.Io, timezone: []const u8, epoch_seconds: i64) i64 {
    if (timezone.len == 0 or std.mem.eql(u8, timezone, "UTC") or std.mem.eql(u8, timezone, "Etc/UTC")) return 0;
    if (!isValidTimezoneName(timezone)) return 0;
    var path_buffer: [256]u8 = undefined;
    const path = std.fmt.bufPrint(&path_buffer, "/usr/share/zoneinfo/{s}", .{timezone}) catch return 0;
    var file_buffer: [64 * 1024]u8 = undefined;
    const file = std.Io.Dir.cwd().openFile(io, path, .{}) catch return 0;
    defer file.close(io);
    const count = file.readPositionalAll(io, &file_buffer, 0) catch return 0;
    var reader: std.Io.Reader = .fixed(file_buffer[0..count]);
    var tz = std.tz.Tz.parse(std.heap.page_allocator, &reader) catch return 0;
    defer tz.deinit();
    if (tz.timetypes.len == 0) return 0;
    var chosen: *const std.tz.Timetype = &tz.timetypes[0];
    for (tz.transitions) |transition| {
        if (transition.ts > epoch_seconds) break;
        chosen = transition.timetype;
    }
    return chosen.offset;
}

/// 日期列表命中判断：支持 "YYYY-MM-DD" 精确日期与 "MM-DD" 每年循环。
fn dateListHits(list: []const []const u8, info: LocalTimeInfo) bool {
    for (list) |date| {
        if (std.mem.eql(u8, date, &info.date_key) or std.mem.eql(u8, date, &info.mmdd)) return true;
    }
    return false;
}

/// 把 "HH:MM" 转为当天分钟数；解析失败返回 0。
fn timeToMinutes(text: []const u8) u16 {
    if (text.len != 5 or text[2] != ':') return 0;
    const hour = std.fmt.parseInt(u16, text[0..2], 10) catch return 0;
    const minute = std.fmt.parseInt(u16, text[3..5], 10) catch return 0;
    return hour * 60 + minute;
}

/// 校验 IANA 时区名只含合法字符，避免路径穿越。
fn isValidTimezoneName(name: []const u8) bool {
    if (name.len == 0 or name.len > 64) return false;
    if (std.mem.startsWith(u8, name, "/") or std.mem.indexOf(u8, name, "..") != null) return false;
    for (name) |c| {
        const ok = (c >= 'A' and c <= 'Z') or (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9')
            or c == '/' or c == '_' or c == '-' or c == '+';
        if (!ok) return false;
    }
    return true;
}

/// 校验日期格式："YYYY-MM-DD" 或 "MM-DD"。
fn isValidDateString(text: []const u8) bool {
    return parseDateParts(text) != null;
}

/// 解析日期并校验月日范围；返回 (月, 日)。
fn parseDateParts(text: []const u8) ?struct { month: u8, day: u8 } {
    var month_text: []const u8 = undefined;
    var day_text: []const u8 = undefined;
    if (text.len == 10 and text[4] == '-' and text[7] == '-') {
        for (text[0..4]) |c| if (c < '0' or c > '9') return null;
        month_text = text[5..7];
        day_text = text[8..10];
    } else if (text.len == 5 and text[2] == '-') {
        month_text = text[0..2];
        day_text = text[3..5];
    } else return null;
    for (month_text) |c| if (c < '0' or c > '9') return null;
    for (day_text) |c| if (c < '0' or c > '9') return null;
    const month = std.fmt.parseInt(u8, month_text, 10) catch return null;
    const day = std.fmt.parseInt(u8, day_text, 10) catch return null;
    if (month < 1 or month > 12 or day < 1 or day > 31) return null;
    return .{ .month = month, .day = day };
}

/// 校验时间格式："HH:MM"，小时 0-23、分钟 0-59。
fn isValidTimeString(text: []const u8) bool {
    if (text.len != 5 or text[2] != ':') return false;
    for (text[0..2]) |c| if (c < '0' or c > '9') return false;
    for (text[3..5]) |c| if (c < '0' or c > '9') return false;
    const hour = std.fmt.parseInt(u8, text[0..2], 10) catch return false;
    const minute = std.fmt.parseInt(u8, text[3..5], 10) catch return false;
    return hour <= 23 and minute <= 59;
}

/// 判断两条模型绑定是否指向同一（厂商, 模型）身份；空厂商也占用唯一槽位。
fn sameIdentity(a: *const Model, b: *const Model) bool {
    const ap = a.provider orelse "";
    const bp = b.provider orelse "";
    return std.mem.eql(u8, ap, bp) and std.mem.eql(u8, a.model, b.model);
}

/// 校验 16 位十六进制 ID。
fn validateId(id: []const u8) !void {
    if (id.len != id_length) return error.InvalidId;
    for (id) |c| {
        const ok = (c >= '0' and c <= '9') or (c >= 'a' and c <= 'f');
        if (!ok) return error.InvalidId;
    }
}

/// 校验名称非空且去除首尾空白后不变。
fn validateName(name: []const u8) !void {
    if (name.len == 0) return error.InvalidName;
    if (!std.mem.eql(u8, std.mem.trim(u8, name, " \t"), name)) return error.InvalidName;
}

/// 校验单价为非负有限数字。
fn validateAmount(value: f64) !void {
    if (!std.math.isFinite(value) or value < 0) return error.InvalidAmount;
}

/// 规则条件草稿：解析 upsertRule 参数后暂存，成功校验后移交给规则文档。
const RuleConditions = struct {
    timezone: ?[]const u8 = null,
    weekdays: std.ArrayList(u8) = .empty,
    ranges: std.ArrayList(TimeRange) = .empty,
    include_calendars: std.ArrayList([]const u8) = .empty,
    exclude_calendars: std.ArrayList([]const u8) = .empty,
    include_dates: std.ArrayList([]const u8) = .empty,
    exclude_dates: std.ArrayList([]const u8) = .empty,
    valid_until: ?[]const u8 = null,

    /// 释放草稿持有的全部资源。
    fn deinit(self: *RuleConditions, allocator: std.mem.Allocator) void {
        if (self.timezone) |v| allocator.free(v);
        self.weekdays.deinit(allocator);
        for (self.ranges.items) |*range| range.deinit(allocator);
        self.ranges.deinit(allocator);
        freeStringList(allocator, &self.include_calendars);
        freeStringList(allocator, &self.exclude_calendars);
        freeStringList(allocator, &self.include_dates);
        freeStringList(allocator, &self.exclude_dates);
        if (self.valid_until) |v| allocator.free(v);
    }

    /// 把草稿内容复制移交给规则文档的条件字段（先释放旧条件）。
    fn into(self: *RuleConditions, allocator: std.mem.Allocator, rule: *Rule) !void {
        freeRuleConditions(rule, allocator);
        rule.timezone = try allocator.dupe(u8, self.timezone orelse "UTC");
        rule.weekdays = .empty;
        try rule.weekdays.appendSlice(allocator, self.weekdays.items);
        rule.ranges = .empty;
        for (self.ranges.items) |range| {
            try rule.ranges.append(allocator, .{
                .start = try allocator.dupe(u8, range.start),
                .end = try allocator.dupe(u8, range.end),
            });
        }
        rule.include_calendars = .empty;
        for (self.include_calendars.items) |item| try rule.include_calendars.append(allocator, try allocator.dupe(u8, item));
        rule.exclude_calendars = .empty;
        for (self.exclude_calendars.items) |item| try rule.exclude_calendars.append(allocator, try allocator.dupe(u8, item));
        rule.include_dates = .empty;
        for (self.include_dates.items) |item| try rule.include_dates.append(allocator, try allocator.dupe(u8, item));
        rule.exclude_dates = .empty;
        for (self.exclude_dates.items) |item| try rule.exclude_dates.append(allocator, try allocator.dupe(u8, item));
        rule.valid_until = if (self.valid_until) |v| try allocator.dupe(u8, v) else null;
    }
};

/// 释放规则上除基础字段外的条件字段，供更新前清理旧值。
pub fn freeRuleConditions(rule: *Rule, allocator: std.mem.Allocator) void {
    allocator.free(rule.timezone);
    rule.weekdays.deinit(allocator);
    for (rule.ranges.items) |*range| range.deinit(allocator);
    rule.ranges.deinit(allocator);
    freeStringList(allocator, &rule.include_calendars);
    freeStringList(allocator, &rule.exclude_calendars);
    freeStringList(allocator, &rule.include_dates);
    freeStringList(allocator, &rule.exclude_dates);
    if (rule.valid_until) |v| allocator.free(v);
}

/// 读取星期数组：仅接受 1-7 的整数。
fn readWeekdays(allocator: std.mem.Allocator, params: std.json.ObjectMap, out: *std.ArrayList(u8)) !void {
    const raw = params.get("weekdays") orelse return;
    if (raw != .array) return error.InvalidRequest;
    for (raw.array.items) |entry| {
        const number = numberOf(entry) orelse return error.InvalidRequest;
        if (number < 1 or number > 7 or @floor(number) != number) return error.InvalidWeekday;
        const weekday: u8 = @intFromFloat(number);
        for (out.items) |existing| {
            if (existing == weekday) return error.InvalidWeekday;
        }
        try out.append(allocator, weekday);
    }
}

/// 读取时段数组：每项为 ["HH:MM", "HH:MM"] 且 start < end。
fn readRanges(allocator: std.mem.Allocator, params: std.json.ObjectMap, out: *std.ArrayList(TimeRange)) !void {
    const raw = params.get("ranges") orelse return;
    if (raw != .array) return error.InvalidRequest;
    for (raw.array.items) |entry| {
        if (entry != .array or entry.array.items.len != 2) return error.InvalidRequest;
        const start_value = entry.array.items[0];
        const end_value = entry.array.items[1];
        if (start_value != .string or end_value != .string) return error.InvalidRequest;
        const start = std.mem.trim(u8, start_value.string, " \t");
        const end = std.mem.trim(u8, end_value.string, " \t");
        if (!isValidTimeString(start) or !isValidTimeString(end)) return error.InvalidTime;
        if (std.mem.order(u8, start, end) != .lt) return error.InvalidTime;
        try out.append(allocator, .{ .start = try allocator.dupe(u8, start), .end = try allocator.dupe(u8, end) });
    }
}

/// 读取字符串数组参数（日历 ID 或日期）；validate_dates 为真时校验日期格式。
fn readStringListParam(allocator: std.mem.Allocator, params: std.json.ObjectMap, key: []const u8, out: *std.ArrayList([]const u8), validate_dates: bool) !void {
    const raw = params.get(key) orelse return;
    if (raw != .array) return error.InvalidRequest;
    for (raw.array.items) |entry| {
        if (entry != .string) return error.InvalidRequest;
        const text = std.mem.trim(u8, entry.string, " \t");
        if (text.len == 0) continue;
        if (validate_dates and !isValidDateString(text)) return error.InvalidDate;
        var duplicate = false;
        for (out.items) |existing| {
            if (std.mem.eql(u8, existing, text)) duplicate = true;
        }
        if (duplicate) continue;
        try out.append(allocator, try allocator.dupe(u8, text));
    }
}

/// 计价数据仓储：负责加载、事务式写入、校验与持久化。
pub const PricingStore = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    path: []const u8,
    data: PricingData,
    lock_hash: ?[]u8,
    id_counter: u16,
    /// 上一次生成的时间戳（毫秒），保证同一毫秒内的连续写入也严格递增。
    last_millis: i64,

    /// 打开数据文件；不存在时返回空数据集，不主动创建文件。
    pub fn open(allocator: std.mem.Allocator, io: std.Io, path: []const u8) !PricingStore {
        var store = PricingStore{
            .allocator = allocator,
            .io = io,
            .path = try allocator.dupe(u8, path),
            .data = PricingData.init(allocator),
            .lock_hash = null,
            .id_counter = 1,
            .last_millis = 0,
        };
        errdefer store.deinit();
        try store.reload();
        return store;
    }

    /// 释放仓储与数据。
    pub fn deinit(self: *PricingStore) void {
        self.data.deinit();
        self.allocator.free(self.path);
        if (self.lock_hash) |value| self.allocator.free(value);
    }

    /// 从磁盘重新加载；文件缺失时视为空库。
    pub fn reload(self: *PricingStore) !void {
        const current = std.Io.Dir.cwd().readFileAlloc(self.io, self.path, self.allocator, .unlimited) catch |err| switch (err) {
            error.FileNotFound => null,
            else => return err,
        };
        if (self.lock_hash) |value| {
            self.allocator.free(value);
            self.lock_hash = null;
        }
        self.data.deinit();
        self.data = PricingData.init(self.allocator);
        if (current) |bytes| {
            defer self.allocator.free(bytes);
            self.data = try decode(self.allocator, bytes);
            self.lock_hash = try hash.sha256Hex(self.allocator, bytes);
        }
    }

    /// 将当前数据序列化为五集合 JSON。
    pub fn stateJson(self: *const PricingStore) ![]u8 {
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try writeData(&jw, &self.data);
        return buffer.toOwnedSlice();
    }

    /// 设置计费货币：enabled 为 false 时关闭自定义并回到 FreeHand 默认美元；开启时必须提供受支持的 code。
    pub fn setCurrency(self: *PricingStore, params: std.json.ObjectMap) !void {
        const enabled = switch (params.get("enabled") orelse return error.InvalidRequest) {
            .bool => |b| b,
            else => return error.InvalidRequest,
        };
        if (!enabled) {
            if (self.data.currency) |*old| old.deinit(self.allocator);
            self.data.currency = null;
            try self.commitOrRollback();
            return;
        }
        const raw_code = stringField(params, "code") orelse return error.InvalidRequest;
        const code = std.mem.trim(u8, raw_code, " \t");
        if (!isSupportedCurrency(code)) return error.InvalidCurrency;
        if (self.data.currency) |*old| old.deinit(self.allocator);
        self.data.currency = .{ .code = try self.allocator.dupe(u8, code) };
        try self.commitOrRollback();
    }

    /// 新增或更新价格表；name 不重复，返回文档 ID。
    pub fn upsertRate(self: *PricingStore, params: std.json.ObjectMap) ![]u8 {
        const name = try requiredName(self.allocator, params, "name");
        defer self.allocator.free(name);
        const input_miss = try requiredAmount(params, "inputMiss");
        const input_hit = try requiredAmount(params, "inputHit");
        const output = try requiredAmount(params, "output");
        const cache_write = optionalAmount(params, "cacheWrite");
        const existing_id = stringField(params, "id");
        const now = try self.nowIso();
        defer self.allocator.free(now);
        const id = if (existing_id) |value| blk: {
            const slot = self.data.rateMut(value) orelse return error.NotFound;
            self.allocator.free(slot.name);
            slot.name = try self.allocator.dupe(u8, name);
            slot.input_miss = input_miss;
            slot.input_hit = input_hit;
            slot.cache_write = cache_write;
            slot.output = output;
            try replaceOptional(self.allocator, &slot.updated_at, now);
            break :blk try self.allocator.dupe(u8, value);
        } else blk: {
            const new_id = try self.newId();
            try self.data.rates.append(self.allocator, .{
                .id = new_id,
                .name = try self.allocator.dupe(u8, name),
                .created_at = try self.allocator.dupe(u8, now),
                .updated_at = null,
                .input_miss = input_miss,
                .input_hit = input_hit,
                .cache_write = cache_write,
                .output = output,
            });
            break :blk try self.allocator.dupe(u8, new_id);
        };
        errdefer self.allocator.free(id);
        try self.commitOrRollback();
        return id;
    }

    /// 删除价格表；被规则引用时拒绝并返回 DanglingRef。
    pub fn deleteRate(self: *PricingStore, id: []const u8) !void {
        _ = self.data.findRate(id) orelse return error.NotFound;
        for (self.data.rules.items) |rule| {
            if (std.mem.eql(u8, rule.rate_id, id)) return error.DanglingRef;
        }
        try removeRate(&self.data, self.allocator, id);
        try self.commitOrRollback();
    }

    /// 新增或更新日历：name 唯一，日期支持 "YYYY-MM-DD" 与 "MM-DD"。
    pub fn upsertCalendar(self: *PricingStore, params: std.json.ObjectMap) ![]u8 {
        const name = try requiredName(self.allocator, params, "name");
        defer self.allocator.free(name);
        const region = try optionalTrimmed(self.allocator, params, "region");
        defer if (region) |v| self.allocator.free(v);
        var dates: std.ArrayList([]const u8) = .empty;
        defer freeStringList(self.allocator, &dates);
        if (params.get("dates")) |value| {
            if (value != .array) return error.InvalidRequest;
            for (value.array.items) |entry| {
                if (entry != .string) return error.InvalidRequest;
                const date = std.mem.trim(u8, entry.string, " \t");
                if (!isValidDateString(date)) return error.InvalidDate;
                for (dates.items) |existing| {
                    if (std.mem.eql(u8, existing, date)) continue;
                }
                try dates.append(self.allocator, try self.allocator.dupe(u8, date));
            }
        }
        const existing_id = stringField(params, "id");
        const now = try self.nowIso();
        defer self.allocator.free(now);
        const id = if (existing_id) |value| blk: {
            const slot = self.data.calendarMut(value) orelse return error.NotFound;
            self.allocator.free(slot.name);
            slot.name = try self.allocator.dupe(u8, name);
            if (slot.region) |old| self.allocator.free(old);
            slot.region = if (region) |v| try self.allocator.dupe(u8, v) else null;
            freeStringList(self.allocator, &slot.dates);
            slot.dates = .empty;
            for (dates.items) |item| try slot.dates.append(self.allocator, try self.allocator.dupe(u8, item));
            try replaceOptional(self.allocator, &slot.updated_at, now);
            break :blk try self.allocator.dupe(u8, value);
        } else blk: {
            const new_id = try self.newId();
            var owned: std.ArrayList([]const u8) = .empty;
            for (dates.items) |item| try owned.append(self.allocator, try self.allocator.dupe(u8, item));
            try self.data.calendars.append(self.allocator, .{
                .id = new_id,
                .name = try self.allocator.dupe(u8, name),
                .created_at = try self.allocator.dupe(u8, now),
                .updated_at = null,
                .region = if (region) |v| try self.allocator.dupe(u8, v) else null,
                .dates = owned,
            });
            break :blk try self.allocator.dupe(u8, new_id);
        };
        errdefer self.allocator.free(id);
        try self.commitOrRollback();
        return id;
    }

    /// 删除日历；被规则引用时拒绝。
    pub fn deleteCalendar(self: *PricingStore, id: []const u8) !void {
        _ = self.data.findCalendar(id) orelse return error.NotFound;
        for (self.data.rules.items) |rule| {
            for (rule.include_calendars.items) |calendar_id| {
                if (std.mem.eql(u8, calendar_id, id)) return error.DanglingRef;
            }
            for (rule.exclude_calendars.items) |calendar_id| {
                if (std.mem.eql(u8, calendar_id, id)) return error.DanglingRef;
            }
        }
        try removeCalendar(&self.data, self.allocator, id);
        try self.commitOrRollback();
    }

    /// 读取规则的可选条件字段并填充到新规则草稿；返回自有的列表与字符串。
    fn readRuleConditions(self: *PricingStore, params: std.json.ObjectMap) !RuleConditions {
        var cond: RuleConditions = .{};
        errdefer cond.deinit(self.allocator);
        const timezone_text = stringField(params, "timezone") orelse "UTC";
        const trimmed_tz = std.mem.trim(u8, timezone_text, " \t");
        cond.timezone = try self.allocator.dupe(u8, if (trimmed_tz.len == 0) "UTC" else trimmed_tz);
        try readWeekdays(self.allocator, params, &cond.weekdays);
        try readRanges(self.allocator, params, &cond.ranges);
        try readStringListParam(self.allocator, params, "includeCalendars", &cond.include_calendars, false);
        try readStringListParam(self.allocator, params, "excludeCalendars", &cond.exclude_calendars, false);
        try readStringListParam(self.allocator, params, "includeDates", &cond.include_dates, true);
        try readStringListParam(self.allocator, params, "excludeDates", &cond.exclude_dates, true);
        cond.valid_until = try optionalTrimmed(self.allocator, params, "validUntil");
        return cond;
    }

    /// 新增或更新规则：引用价格表，条件字段为空表示始终生效。
    pub fn upsertRule(self: *PricingStore, params: std.json.ObjectMap) ![]u8 {
        const name = try requiredName(self.allocator, params, "name");
        defer self.allocator.free(name);
        const rate_id = stringField(params, "rateId") orelse return error.InvalidRequest;
        if (self.data.findRate(rate_id) == null) return error.DanglingRef;
        var cond = try self.readRuleConditions(params);
        defer cond.deinit(self.allocator);
        const existing_id = stringField(params, "id");
        const now = try self.nowIso();
        defer self.allocator.free(now);
        const id = if (existing_id) |value| blk: {
            const slot = self.data.ruleMut(value) orelse return error.NotFound;
            self.allocator.free(slot.name);
            slot.name = try self.allocator.dupe(u8, name);
            self.allocator.free(slot.rate_id);
            slot.rate_id = try self.allocator.dupe(u8, rate_id);
            try cond.into(self.allocator, slot);
            try replaceOptional(self.allocator, &slot.updated_at, now);
            break :blk try self.allocator.dupe(u8, value);
        } else blk: {
            const new_id = try self.newId();
            var rule = Rule{
                .id = new_id,
                .name = try self.allocator.dupe(u8, name),
                .created_at = try self.allocator.dupe(u8, now),
                .updated_at = null,
                .rate_id = try self.allocator.dupe(u8, rate_id),
                .timezone = try self.allocator.dupe(u8, "UTC"),
                .weekdays = .empty,
                .ranges = .empty,
                .include_calendars = .empty,
                .exclude_calendars = .empty,
                .include_dates = .empty,
                .exclude_dates = .empty,
                .valid_until = null,
            };
            errdefer rule.deinit(self.allocator);
            try cond.into(self.allocator, &rule);
            try self.data.rules.append(self.allocator, rule);
            break :blk try self.allocator.dupe(u8, new_id);
        };
        errdefer self.allocator.free(id);
        try self.commitOrRollback();
        return id;
    }

    /// 删除规则；被方案引用时拒绝。
    pub fn deleteRule(self: *PricingStore, id: []const u8) !void {
        _ = self.data.findRule(id) orelse return error.NotFound;
        for (self.data.plans.items) |plan| {
            for (plan.rule_ids.items) |rule_id| {
                if (std.mem.eql(u8, rule_id, id)) return error.DanglingRef;
            }
        }
        try removeRule(&self.data, self.allocator, id);
        try self.commitOrRollback();
    }

    /// 新增或更新方案：name、alias 与 ruleIds；ID 缺省为新建。
    pub fn upsertPlan(self: *PricingStore, params: std.json.ObjectMap) ![]u8 {
        const name = try requiredName(self.allocator, params, "name");
        defer self.allocator.free(name);
        const alias = try optionalTrimmed(self.allocator, params, "alias");
        defer if (alias) |v| self.allocator.free(v);
        var rule_ids: std.ArrayList([]const u8) = .empty;
        defer {
            for (rule_ids.items) |item| self.allocator.free(item);
            rule_ids.deinit(self.allocator);
        }
        if (params.get("ruleIds")) |value| {
            if (value != .array) return error.InvalidRequest;
            for (value.array.items) |entry| {
                if (entry != .string) return error.InvalidRequest;
                for (rule_ids.items) |existing| {
                    if (std.mem.eql(u8, existing, entry.string)) return error.InvalidRequest;
                }
                try rule_ids.append(self.allocator, try self.allocator.dupe(u8, entry.string));
            }
        }
        const existing_id = stringField(params, "id");
        const now = try self.nowIso();
        defer self.allocator.free(now);
        const id = if (existing_id) |value| blk: {
            const slot = self.data.planMut(value) orelse return error.NotFound;
            self.allocator.free(slot.name);
            slot.name = try self.allocator.dupe(u8, name);
            if (slot.alias) |old| self.allocator.free(old);
            slot.alias = if (alias) |v| try self.allocator.dupe(u8, v) else null;
            for (slot.rule_ids.items) |item| self.allocator.free(item);
            slot.rule_ids.clearRetainingCapacity();
            for (rule_ids.items) |item| try slot.rule_ids.append(self.allocator, try self.allocator.dupe(u8, item));
            try replaceOptional(self.allocator, &slot.updated_at, now);
            break :blk try self.allocator.dupe(u8, value);
        } else blk: {
            const new_id = try self.newId();
            var owned: std.ArrayList([]const u8) = .empty;
            for (rule_ids.items) |item| try owned.append(self.allocator, try self.allocator.dupe(u8, item));
            try self.data.plans.append(self.allocator, .{
                .id = new_id,
                .name = try self.allocator.dupe(u8, name),
                .alias = if (alias) |v| try self.allocator.dupe(u8, v) else null,
                .created_at = try self.allocator.dupe(u8, now),
                .updated_at = null,
                .rule_ids = owned,
            });
            break :blk try self.allocator.dupe(u8, new_id);
        };
        errdefer self.allocator.free(id);
        try self.commitOrRollback();
        return id;
    }

    /// 删除方案；被模型绑定时拒绝。
    pub fn deletePlan(self: *PricingStore, id: []const u8) !void {
        _ = self.data.findPlan(id) orelse return error.NotFound;
        for (self.data.models.items) |model| {
            if (std.mem.eql(u8, model.plan_id, id)) return error.DanglingRef;
        }
        try removePlan(&self.data, self.allocator, id);
        try self.commitOrRollback();
    }

    /// 新增或更新模型绑定：provider 为空表示未关联厂商（解析时关闭）。
    pub fn upsertModel(self: *PricingStore, params: std.json.ObjectMap) ![]u8 {
        const model_name = try requiredName(self.allocator, params, "model");
        defer self.allocator.free(model_name);
        const provider_opt = try optionalTrimmed(self.allocator, params, "provider");
        defer if (provider_opt) |v| self.allocator.free(v);
        const plan_id = stringField(params, "planId") orelse return error.InvalidRequest;
        if (self.data.findPlan(plan_id) == null) return error.DanglingRef;
        const existing_id = stringField(params, "id");
        const enabled = if (params.get("enabled")) |value| switch (value) {
            .bool => |b| b,
            else => return error.InvalidRequest,
        } else true;
        const now = try self.nowIso();
        defer self.allocator.free(now);
        const id = if (existing_id) |value| blk: {
            const slot = self.data.modelMut(value) orelse return error.NotFound;
            self.allocator.free(slot.model);
            slot.model = try self.allocator.dupe(u8, model_name);
            if (slot.provider) |old| self.allocator.free(old);
            slot.provider = if (provider_opt) |v| try self.allocator.dupe(u8, v) else null;
            self.allocator.free(slot.plan_id);
            slot.plan_id = try self.allocator.dupe(u8, plan_id);
            slot.enabled = enabled;
            try replaceOptional(self.allocator, &slot.updated_at, now);
            break :blk try self.allocator.dupe(u8, value);
        } else blk: {
            const new_id = try self.newId();
            try self.data.models.append(self.allocator, .{
                .id = new_id,
                .model = try self.allocator.dupe(u8, model_name),
                .provider = if (provider_opt) |v| try self.allocator.dupe(u8, v) else null,
                .plan_id = try self.allocator.dupe(u8, plan_id),
                .enabled = enabled,
                .created_at = try self.allocator.dupe(u8, now),
                .updated_at = null,
            });
            break :blk try self.allocator.dupe(u8, new_id);
        };
        errdefer self.allocator.free(id);
        try self.commitOrRollback();
        return id;
    }

    /// 删除模型绑定。
    pub fn deleteModel(self: *PricingStore, id: []const u8) !void {
        _ = self.data.findModel(id) orelse return error.NotFound;
        try removeModel(&self.data, self.allocator, id);
        try self.commitOrRollback();
    }

    /// 生成发布文件 `freehand-pricing/1` 内容：仅含启用、已关联厂商且此刻解析到价格的模型。
    pub fn publishJson(self: *PricingStore, now_epoch: i64) ![]u8 {
        var effective = try self.data.resolveAll(self.allocator, self.io, now_epoch);
        defer {
            for (effective.items) |item| {
                self.allocator.free(item.id);
                self.allocator.free(item.provider);
                self.allocator.free(item.model);
            }
            effective.deinit(self.allocator);
        }
        const now = try self.nowIso();
        defer self.allocator.free(now);
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        try jw.objectField("schema");
        try jw.write("freehand-pricing/1");
        try jw.objectField("publishedAt");
        try jw.write(now);
        if (self.data.currency) |currency| {
            if (currencySymbol(currency.code)) |symbol| {
                try jw.objectField("currency");
                try jw.beginObject();
                try jw.objectField("code");
                try jw.write(currency.code);
                try jw.objectField("symbol");
                try jw.write(symbol);
                try jw.endObject();
            }
        }
        try jw.objectField("entries");
        try jw.beginArray();
        for (effective.items) |item| {
            try jw.beginObject();
            try jw.objectField("id");
            try jw.write(item.id);
            try jw.objectField("provider");
            try jw.write(item.provider);
            try jw.objectField("model");
            try jw.write(item.model);
            try jw.objectField("pricing");
            try jw.beginObject();
            try jw.objectField("input");
            try jw.write(item.input);
            try jw.objectField("cached_input");
            try jw.write(item.cached_input);
            try jw.objectField("cache_write");
            try jw.write(item.cache_write);
            try jw.objectField("output");
            try jw.write(item.output);
            try jw.endObject();
            try jw.endObject();
        }
        try jw.endArray();
        try jw.endObject();
        return buffer.toOwnedSlice();
    }

    /// 校验并原子提交；失败时回滚内存到磁盘状态。
    fn commitOrRollback(self: *PricingStore) !void {
        self.data.validate() catch |err| {
            self.reload() catch {};
            return err;
        };
        const bytes = try self.stateJson();
        defer self.allocator.free(bytes);
        const current = std.Io.Dir.cwd().readFileAlloc(self.io, self.path, self.allocator, .unlimited) catch |err| switch (err) {
            error.FileNotFound => "",
            else => return err,
        };
        defer if (current.len > 0) self.allocator.free(current);
        const disk_hash = try hash.sha256Hex(self.allocator, current);
        defer self.allocator.free(disk_hash);
        if (self.lock_hash) |locked| {
            if (!std.mem.eql(u8, disk_hash, locked)) {
                self.reload() catch {};
                return error.ConcurrencyError;
            }
        } else if (current.len > 0) {
            self.reload() catch {};
            return error.ConcurrencyError;
        }
        if (std.fs.path.dirname(self.path)) |dir| {
            if (dir.len > 0) try std.Io.Dir.cwd().createDirPath(self.io, dir);
        }
        const tmp_path = try std.fmt.allocPrint(self.allocator, "{s}.tmp", .{self.path});
        defer self.allocator.free(tmp_path);
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = tmp_path, .data = bytes });
        errdefer std.Io.Dir.cwd().deleteFile(self.io, tmp_path) catch {};
        try std.Io.Dir.renameAbsolute(tmp_path, self.path, self.io);
        const new_hash = try hash.sha256Hex(self.allocator, bytes);
        if (self.lock_hash) |value| self.allocator.free(value);
        self.lock_hash = new_hash;
    }

    /// 读取必定存在的字段为去首尾空白名称。
    fn requiredName(allocator: std.mem.Allocator, params: std.json.ObjectMap, key: []const u8) ![]u8 {
        const raw = stringField(params, key) orelse return error.InvalidRequest;
        const trimmed = std.mem.trim(u8, raw, " \t");
        if (trimmed.len == 0) return error.InvalidName;
        return allocator.dupe(u8, trimmed);
    }

    /// 读取必填非负单价。
    fn requiredAmount(params: std.json.ObjectMap, key: []const u8) !f64 {
        const value = optionalAmount(params, key) orelse return error.InvalidRequest;
        if (!std.math.isFinite(value) or value < 0) return error.InvalidAmount;
        return value;
    }

    /// 读取可选单价参数。
    fn optionalAmount(params: std.json.ObjectMap, key: []const u8) ?f64 {
        const raw = params.get(key) orelse return null;
        return switch (raw) {
            .integer => |v| @floatFromInt(v),
            .float => |v| v,
            else => null,
        };
    }

    /// 读取可选字符串参数并去除首尾空白，空串视作 null；返回值由调用方释放。
    fn optionalTrimmed(allocator: std.mem.Allocator, params: std.json.ObjectMap, key: []const u8) !?[]u8 {
        const raw = stringField(params, key) orelse return null;
        const trimmed = std.mem.trim(u8, raw, " \t");
        if (trimmed.len == 0) return null;
        return try allocator.dupe(u8, trimmed);
    }

    /// 生成 16 位十六进制文档 ID：秒级时间戳 + 随机 + 自增，保证同一秒内不冲突。
    fn newId(self: *PricingStore) ![]u8 {
        const millis = std.Io.Timestamp.now(self.io, .real).toMilliseconds();
        const seconds: u32 = @intCast(@divFloor(millis, 1000));
        var random_bytes: [2]u8 = undefined;
        self.io.randomSecure(&random_bytes) catch self.io.random(&random_bytes);
        const counter = self.id_counter;
        self.id_counter +%= 1;
        if (self.id_counter == 0) self.id_counter = 1;
        var buffer: [id_length]u8 = undefined;
        _ = std.fmt.bufPrint(&buffer, "{x:0>8}{x:0>2}{x:0>2}{x:0>4}", .{
            seconds, random_bytes[0], random_bytes[1], counter,
        }) catch return error.InvalidId;
        return self.allocator.dupe(u8, &buffer);
    }

    /// 生成毫秒级 ISO 8601 UTC 时间字符串，作为规则覆盖顺序依据；同一毫秒内强制递增。
    fn nowIso(self: *PricingStore) ![]u8 {
        var millis = std.Io.Timestamp.now(self.io, .real).toMilliseconds();
        if (millis <= self.last_millis) millis = self.last_millis + 1;
        self.last_millis = millis;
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
};

/// 将计价库当前生效价格发布到 FreeHand 读取的文件；没有任何生效条目时移除发布文件。
pub fn publishTo(allocator: std.mem.Allocator, io: std.Io, store_path: []const u8, publish_path: []const u8) !void {
    var store = try PricingStore.open(allocator, io, store_path);
    defer store.deinit();
    const now_epoch = std.Io.Timestamp.now(io, .real).toSeconds();
    var effective = try store.data.resolveAll(allocator, io, now_epoch);
    defer {
        for (effective.items) |item| {
            allocator.free(item.id);
            allocator.free(item.provider);
            allocator.free(item.model);
        }
        effective.deinit(allocator);
    }
    if (effective.items.len == 0) {
        removePublished(io, publish_path);
        return;
    }
    const bytes = try store.publishJson(now_epoch);
    defer allocator.free(bytes);
    if (std.fs.path.dirname(publish_path)) |dir| {
        if (dir.len > 0) try std.Io.Dir.cwd().createDirPath(io, dir);
    }
    // 除 publishedAt 外内容未变化时不重写文件，避免 FreeHand 每次 tick 都因修改时间变化而重读。
    if (std.Io.Dir.cwd().readFileAlloc(io, publish_path, allocator, .unlimited)) |existing| {
        defer allocator.free(existing);
        if (sameApartFromPublishedAt(existing, bytes)) return;
    } else |_| {}
    const tmp_path = try std.fmt.allocPrint(allocator, "{s}.tmp", .{publish_path});
    defer allocator.free(tmp_path);
    try std.Io.Dir.cwd().writeFile(io, .{ .sub_path = tmp_path, .data = bytes });
    errdefer std.Io.Dir.cwd().deleteFile(io, tmp_path) catch {};
    try std.Io.Dir.renameAbsolute(tmp_path, publish_path, io);
}

/// 取 publishedAt 字段值的起止位置，用于忽略时间戳比较两份发布内容。
fn publishedAtSpan(json: []const u8) ?struct { start: usize, end: usize } {
    const marker = "\"publishedAt\":\"";
    const index = std.mem.indexOf(u8, json, marker) orelse return null;
    const start = index + marker.len;
    const end = std.mem.indexOfScalarPos(u8, json, start, '"') orelse return null;
    return .{ .start = start, .end = end };
}

/// 两份发布 JSON 是否除 publishedAt 外完全一致。
fn sameApartFromPublishedAt(a: []const u8, b: []const u8) bool {
    const span_a = publishedAtSpan(a) orelse return false;
    const span_b = publishedAtSpan(b) orelse return false;
    const kept_len_a = a.len - (span_a.end - span_a.start);
    const kept_len_b = b.len - (span_b.end - span_b.start);
    if (kept_len_a != kept_len_b) return false;
    if (!std.mem.eql(u8, a[0..span_a.start], b[0..span_b.start])) return false;
    return std.mem.eql(u8, a[span_a.end..], b[span_b.end..]);
}

/// 移除发布文件；文件不存在时为空操作。
pub fn removePublished(io: std.Io, publish_path: []const u8) void {
    std.Io.Dir.cwd().deleteFile(io, publish_path) catch {};
}

/// 把可选字符串指针对齐到新值（复制）。
fn replaceOptional(allocator: std.mem.Allocator, slot: *?[]const u8, value: []const u8) !void {
    if (slot.*) |old| allocator.free(old);
    slot.* = try allocator.dupe(u8, value);
}

/// 读取 JSON 对象里的字符串字段。
fn stringField(obj: std.json.ObjectMap, key: []const u8) ?[]const u8 {
    const value = obj.get(key) orelse return null;
    return switch (value) {
        .string => |text| text,
        else => null,
    };
}

/// 读取可选数值字段（整数或浮点）。
fn numberOf(value: std.json.Value) ?f64 {
    return switch (value) {
        .integer => |v| @floatFromInt(v),
        .float => |v| v,
        else => null,
    };
}

/// 从 JSON 字节解码五集合数据；字段缺失按空处理。
fn decode(allocator: std.mem.Allocator, bytes: []const u8) !PricingData {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, bytes, .{});
    defer parsed.deinit();
    if (parsed.value != .object) return error.InvalidData;
    const root = parsed.value.object;
    const version = numberOf(root.get("version") orelse return error.InvalidData) orelse return error.InvalidData;
    if (version != 5) return error.UnsupportedVersion;

    var data = PricingData.init(allocator);
    errdefer data.deinit();

    if (root.get("currency")) |value| {
        if (value != .object) return error.InvalidData;
        const obj = value.object;
        const enabled = if (obj.get("enabled")) |enabled_value| switch (enabled_value) {
            .bool => |b| b,
            else => return error.InvalidData,
        } else false;
        if (enabled) {
            const code = stringField(obj, "code") orelse return error.InvalidData;
            if (!isSupportedCurrency(code)) return error.InvalidData;
            data.currency = .{ .code = try allocator.dupe(u8, code) };
        }
    }
    if (root.get("rates")) |value| {
        if (value != .array) return error.InvalidData;
        for (value.array.items) |entry| {
            if (entry != .object) return error.InvalidData;
            const obj = entry.object;
            try data.rates.append(allocator, .{
                .id = try allocator.dupe(u8, stringField(obj, "_id") orelse return error.InvalidData),
                .name = try allocator.dupe(u8, stringField(obj, "name") orelse return error.InvalidData),
                .created_at = try allocator.dupe(u8, stringField(obj, "createdAt") orelse return error.InvalidData),
                .updated_at = try optionalDupe(allocator, stringField(obj, "updatedAt")),
                .input_miss = numberOf(obj.get("inputMiss") orelse return error.InvalidData) orelse return error.InvalidData,
                .input_hit = numberOf(obj.get("inputHit") orelse return error.InvalidData) orelse return error.InvalidData,
                .cache_write = if (obj.get("cacheWrite")) |v| numberOf(v) else null,
                .output = numberOf(obj.get("output") orelse return error.InvalidData) orelse return error.InvalidData,
            });
        }
    }
    if (root.get("calendars")) |value| {
        if (value != .array) return error.InvalidData;
        for (value.array.items) |entry| {
            if (entry != .object) return error.InvalidData;
            try data.calendars.append(allocator, try decodeCalendar(allocator, entry.object));
        }
    }
    if (root.get("rules")) |value| {
        if (value != .array) return error.InvalidData;
        for (value.array.items) |entry| {
            if (entry != .object) return error.InvalidData;
            try data.rules.append(allocator, try decodeRule(allocator, entry.object));
        }
    }
    if (root.get("plans")) |value| {
        if (value != .array) return error.InvalidData;
        for (value.array.items) |entry| {
            if (entry != .object) return error.InvalidData;
            const obj = entry.object;
            var rule_ids: std.ArrayList([]const u8) = .empty;
            errdefer {
                for (rule_ids.items) |item| allocator.free(item);
                rule_ids.deinit(allocator);
            }
            if (obj.get("ruleIds")) |ids| {
                if (ids != .array) return error.InvalidData;
                for (ids.array.items) |id_value| {
                    if (id_value != .string) return error.InvalidData;
                    try rule_ids.append(allocator, try allocator.dupe(u8, id_value.string));
                }
            }
            try data.plans.append(allocator, .{
                .id = try allocator.dupe(u8, stringField(obj, "_id") orelse return error.InvalidData),
                .name = try allocator.dupe(u8, stringField(obj, "name") orelse return error.InvalidData),
                .alias = try optionalDupe(allocator, stringField(obj, "alias")),
                .created_at = try allocator.dupe(u8, stringField(obj, "createdAt") orelse return error.InvalidData),
                .updated_at = try optionalDupe(allocator, stringField(obj, "updatedAt")),
                .rule_ids = rule_ids,
            });
        }
    }
    if (root.get("models")) |value| {
        if (value != .array) return error.InvalidData;
        for (value.array.items) |entry| {
            if (entry != .object) return error.InvalidData;
            const obj = entry.object;
            try data.models.append(allocator, .{
                .id = try allocator.dupe(u8, stringField(obj, "_id") orelse return error.InvalidData),
                .model = try allocator.dupe(u8, stringField(obj, "model") orelse return error.InvalidData),
                .provider = try optionalDupe(allocator, stringField(obj, "provider")),
                .plan_id = try allocator.dupe(u8, stringField(obj, "planId") orelse return error.InvalidData),
                .enabled = switch (obj.get("enabled") orelse return error.InvalidData) {
                    .bool => |b| b,
                    else => return error.InvalidData,
                },
                .created_at = try allocator.dupe(u8, stringField(obj, "createdAt") orelse return error.InvalidData),
                .updated_at = try optionalDupe(allocator, stringField(obj, "updatedAt")),
            });
        }
    }
    try data.validate();
    return data;
}

/// 解码日历文档：区域可空，日期集合缺失按空处理。
fn decodeCalendar(allocator: std.mem.Allocator, obj: std.json.ObjectMap) !Calendar {
    var dates: std.ArrayList([]const u8) = .empty;
    errdefer freeStringList(allocator, &dates);
    try appendStringList(allocator, &dates, obj.get("dates"));
    return .{
        .id = try allocator.dupe(u8, stringField(obj, "_id") orelse return error.InvalidData),
        .name = try allocator.dupe(u8, stringField(obj, "name") orelse return error.InvalidData),
        .created_at = try allocator.dupe(u8, stringField(obj, "createdAt") orelse return error.InvalidData),
        .updated_at = try optionalDupe(allocator, stringField(obj, "updatedAt")),
        .region = try optionalDupe(allocator, stringField(obj, "region")),
        .dates = dates,
    };
}

/// 解码规则文档：旧数据缺失条件字段时按「无条件」处理，时区默认 UTC。
fn decodeRule(allocator: std.mem.Allocator, obj: std.json.ObjectMap) !Rule {
    var weekdays: std.ArrayList(u8) = .empty;
    errdefer weekdays.deinit(allocator);
    if (obj.get("weekdays")) |value| {
        if (value != .array) return error.InvalidData;
        for (value.array.items) |entry| {
            const number = numberOf(entry) orelse return error.InvalidData;
            try weekdays.append(allocator, @intFromFloat(number));
        }
    }
    var ranges: std.ArrayList(TimeRange) = .empty;
    errdefer {
        for (ranges.items) |*range| range.deinit(allocator);
        ranges.deinit(allocator);
    }
    if (obj.get("ranges")) |value| {
        if (value != .array) return error.InvalidData;
        for (value.array.items) |entry| {
            if (entry != .array or entry.array.items.len != 2) return error.InvalidData;
            const start_value = entry.array.items[0];
            const end_value = entry.array.items[1];
            if (start_value != .string or end_value != .string) return error.InvalidData;
            try ranges.append(allocator, .{
                .start = try allocator.dupe(u8, start_value.string),
                .end = try allocator.dupe(u8, end_value.string),
            });
        }
    }
    var include_calendars: std.ArrayList([]const u8) = .empty;
    errdefer freeStringList(allocator, &include_calendars);
    var exclude_calendars: std.ArrayList([]const u8) = .empty;
    errdefer freeStringList(allocator, &exclude_calendars);
    var include_dates: std.ArrayList([]const u8) = .empty;
    errdefer freeStringList(allocator, &include_dates);
    var exclude_dates: std.ArrayList([]const u8) = .empty;
    errdefer freeStringList(allocator, &exclude_dates);
    try appendStringList(allocator, &include_calendars, obj.get("includeCalendars"));
    try appendStringList(allocator, &exclude_calendars, obj.get("excludeCalendars"));
    try appendStringList(allocator, &include_dates, obj.get("includeDates"));
    try appendStringList(allocator, &exclude_dates, obj.get("excludeDates"));
    const timezone_text = stringField(obj, "timezone") orelse "UTC";
    return .{
        .id = try allocator.dupe(u8, stringField(obj, "_id") orelse return error.InvalidData),
        .name = try allocator.dupe(u8, stringField(obj, "name") orelse return error.InvalidData),
        .created_at = try allocator.dupe(u8, stringField(obj, "createdAt") orelse return error.InvalidData),
        .updated_at = try optionalDupe(allocator, stringField(obj, "updatedAt")),
        .rate_id = try allocator.dupe(u8, stringField(obj, "rateId") orelse return error.InvalidData),
        .timezone = try allocator.dupe(u8, timezone_text),
        .weekdays = weekdays,
        .ranges = ranges,
        .include_calendars = include_calendars,
        .exclude_calendars = exclude_calendars,
        .include_dates = include_dates,
        .exclude_dates = exclude_dates,
        .valid_until = try optionalDupe(allocator, stringField(obj, "validUntil")),
    };
}

/// 读取 JSON 字符串数组并复制进列表；缺失时保持空列表。
fn appendStringList(allocator: std.mem.Allocator, list: *std.ArrayList([]const u8), value: ?std.json.Value) !void {
    const raw = value orelse return;
    if (raw != .array) return error.InvalidData;
    for (raw.array.items) |entry| {
        if (entry != .string) return error.InvalidData;
        try list.append(allocator, try allocator.dupe(u8, entry.string));
    }
}

/// 复制可选字符串。
fn optionalDupe(allocator: std.mem.Allocator, value: ?[]const u8) !?[]const u8 {
    const text = value orelse return null;
    return try allocator.dupe(u8, text);
}

/// 将五集合数据写入 JSON 输出。
fn writeData(jw: *std.json.Stringify, data: *const PricingData) !void {
    try jw.beginObject();
    try jw.objectField("version");
    try jw.write(@as(u32, 5));
    if (data.currency) |currency| {
        try jw.objectField("currency");
        try jw.beginObject();
        try jw.objectField("enabled");
        try jw.write(true);
        try jw.objectField("code");
        try jw.write(currency.code);
        try jw.endObject();
    }
    try jw.objectField("rates");
    try jw.beginArray();
    for (data.rates.items) |rate| {
        try jw.beginObject();
        try jw.objectField("_id");
        try jw.write(rate.id);
        try jw.objectField("createdAt");
        try jw.write(rate.created_at);
        if (rate.updated_at) |v| {
            try jw.objectField("updatedAt");
            try jw.write(v);
        }
        try jw.objectField("name");
        try jw.write(rate.name);
        try jw.objectField("inputMiss");
        try jw.write(rate.input_miss);
        try jw.objectField("inputHit");
        try jw.write(rate.input_hit);
        if (rate.cache_write) |v| {
            try jw.objectField("cacheWrite");
            try jw.write(v);
        }
        try jw.objectField("output");
        try jw.write(rate.output);
        try jw.endObject();
    }
    try jw.endArray();
    try jw.objectField("calendars");
    try jw.beginArray();
    for (data.calendars.items) |calendar| {
        try jw.beginObject();
        try jw.objectField("_id");
        try jw.write(calendar.id);
        try jw.objectField("createdAt");
        try jw.write(calendar.created_at);
        if (calendar.updated_at) |v| {
            try jw.objectField("updatedAt");
            try jw.write(v);
        }
        try jw.objectField("name");
        try jw.write(calendar.name);
        if (calendar.region) |v| {
            try jw.objectField("region");
            try jw.write(v);
        }
        try jw.objectField("dates");
        try jw.write(calendar.dates.items);
        try jw.endObject();
    }
    try jw.endArray();
    try jw.objectField("rules");
    try jw.beginArray();
    for (data.rules.items) |rule| {
        try jw.beginObject();
        try jw.objectField("_id");
        try jw.write(rule.id);
        try jw.objectField("createdAt");
        try jw.write(rule.created_at);
        if (rule.updated_at) |v| {
            try jw.objectField("updatedAt");
            try jw.write(v);
        }
        try jw.objectField("name");
        try jw.write(rule.name);
        try jw.objectField("rateId");
        try jw.write(rule.rate_id);
        try jw.objectField("timezone");
        try jw.write(rule.timezone);
        try jw.objectField("weekdays");
        try jw.beginArray();
        for (rule.weekdays.items) |weekday| try jw.write(weekday);
        try jw.endArray();
        try jw.objectField("ranges");
        try jw.beginArray();
        for (rule.ranges.items) |range| {
            try jw.beginArray();
            try jw.write(range.start);
            try jw.write(range.end);
            try jw.endArray();
        }
        try jw.endArray();
        try jw.objectField("includeCalendars");
        try jw.write(rule.include_calendars.items);
        try jw.objectField("excludeCalendars");
        try jw.write(rule.exclude_calendars.items);
        try jw.objectField("includeDates");
        try jw.write(rule.include_dates.items);
        try jw.objectField("excludeDates");
        try jw.write(rule.exclude_dates.items);
        if (rule.valid_until) |v| {
            try jw.objectField("validUntil");
            try jw.write(v);
        }
        try jw.endObject();
    }
    try jw.endArray();
    try jw.objectField("plans");
    try jw.beginArray();
    for (data.plans.items) |plan| {
        try jw.beginObject();
        try jw.objectField("_id");
        try jw.write(plan.id);
        try jw.objectField("createdAt");
        try jw.write(plan.created_at);
        if (plan.updated_at) |v| {
            try jw.objectField("updatedAt");
            try jw.write(v);
        }
        try jw.objectField("name");
        try jw.write(plan.name);
        if (plan.alias) |v| {
            try jw.objectField("alias");
            try jw.write(v);
        }
        try jw.objectField("ruleIds");
        try jw.write(plan.rule_ids.items);
        try jw.endObject();
    }
    try jw.endArray();
    try jw.objectField("models");
    try jw.beginArray();
    for (data.models.items) |model| {
        try jw.beginObject();
        try jw.objectField("_id");
        try jw.write(model.id);
        try jw.objectField("createdAt");
        try jw.write(model.created_at);
        if (model.updated_at) |v| {
            try jw.objectField("updatedAt");
            try jw.write(v);
        }
        try jw.objectField("model");
        try jw.write(model.model);
        if (model.provider) |v| {
            try jw.objectField("provider");
            try jw.write(v);
        }
        try jw.objectField("planId");
        try jw.write(model.plan_id);
        try jw.objectField("enabled");
        try jw.write(model.enabled);
        try jw.endObject();
    }
    try jw.endArray();
    try jw.endObject();
}

/// 从集合中移除并释放价格表。
fn removeRate(data: *PricingData, allocator: std.mem.Allocator, id: []const u8) !void {
    for (data.rates.items, 0..) |*item, index| {
        if (std.mem.eql(u8, item.id, id)) {
            item.deinit(allocator);
            _ = data.rates.orderedRemove(index);
            return;
        }
    }
}

/// 从集合中移除并释放日历。
fn removeCalendar(data: *PricingData, allocator: std.mem.Allocator, id: []const u8) !void {
    for (data.calendars.items, 0..) |*item, index| {
        if (std.mem.eql(u8, item.id, id)) {
            item.deinit(allocator);
            _ = data.calendars.orderedRemove(index);
            return;
        }
    }
}

/// 从集合中移除并释放规则。
fn removeRule(data: *PricingData, allocator: std.mem.Allocator, id: []const u8) !void {
    for (data.rules.items, 0..) |*item, index| {
        if (std.mem.eql(u8, item.id, id)) {
            item.deinit(allocator);
            _ = data.rules.orderedRemove(index);
            return;
        }
    }
}

/// 从集合中移除并释放方案。
fn removePlan(data: *PricingData, allocator: std.mem.Allocator, id: []const u8) !void {
    for (data.plans.items, 0..) |*item, index| {
        if (std.mem.eql(u8, item.id, id)) {
            item.deinit(allocator);
            _ = data.plans.orderedRemove(index);
            return;
        }
    }
}

/// 从集合中移除并释放模型绑定。
fn removeModel(data: *PricingData, allocator: std.mem.Allocator, id: []const u8) !void {
    for (data.models.items, 0..) |*item, index| {
        if (std.mem.eql(u8, item.id, id)) {
            item.deinit(allocator);
            _ = data.models.orderedRemove(index);
            return;
        }
    }
}

const Pair = struct { []const u8, std.json.Value };

/// 测试辅助：由键值对构造 JSON 参数对象。
fn testParams(allocator: std.mem.Allocator, pairs: []const Pair) !std.json.ObjectMap {
    var map = try std.json.ObjectMap.init(allocator, &.{}, &.{});
    for (pairs) |pair| try map.put(allocator, pair[0], pair[1]);
    return map;
}

/// 测试辅助：释放测试参数对象。
fn freeParams(allocator: std.mem.Allocator, map: *std.json.ObjectMap) void {
    map.deinit(allocator);
}

test "计价器：五集合 CRUD、引用保护、解析与发布" {
    const allocator = std.testing.allocator;
    const root = "/private/var/folders/44/vcyf6zqn5r93mxrm59cc8plh0000gn/T/opencode/fh_pricing_test";
    std.Io.Dir.cwd().deleteTree(std.testing.io, root) catch {};
    defer std.Io.Dir.cwd().deleteTree(std.testing.io, root) catch {};
    const path = root ++ "/price-manager.json";

    var store = try PricingStore.open(allocator, std.testing.io, path);
    defer store.deinit();
    try std.testing.expectEqual(@as(usize, 0), store.data.rates.items.len);

    var p1 = try testParams(allocator, &.{
        .{ "name", .{ .string = "标准价" } }, .{ "inputMiss", .{ .float = 2.0 } },
        .{ "inputHit", .{ .float = 0.2 } }, .{ "cacheWrite", .{ .float = 2.0 } }, .{ "output", .{ .float = 8.0 } },
    });
    defer freeParams(allocator, &p1);
    const rate_id = try store.upsertRate(p1);
    defer allocator.free(rate_id);
    try std.testing.expectEqual(@as(usize, id_length), rate_id.len);

    var p2 = try testParams(allocator, &.{ .{ "name", .{ .string = "标准规则" } }, .{ "rateId", .{ .string = rate_id } } });
    defer freeParams(allocator, &p2);
    const rule_id = try store.upsertRule(p2);
    defer allocator.free(rule_id);
    try std.testing.expectError(error.DanglingRef, store.deleteRate(rate_id));

    var plan_rules = std.json.Array.init(allocator);
    defer plan_rules.deinit();
    try plan_rules.append(.{ .string = rule_id });
    var p3 = try testParams(allocator, &.{
        .{ "name", .{ .string = "DeepSeek 方案" } }, .{ "alias", .{ .string = "默认" } },
        .{ "ruleIds", .{ .array = plan_rules } },
    });
    defer freeParams(allocator, &p3);
    const plan_id = try store.upsertPlan(p3);
    defer allocator.free(plan_id);
    try std.testing.expectError(error.DanglingRef, store.deleteRule(rule_id));

    // 未关联厂商：不发布。
    var p4 = try testParams(allocator, &.{
        .{ "model", .{ .string = "deepseek-flash" } }, .{ "planId", .{ .string = plan_id } }, .{ "enabled", .{ .bool = true } },
    });
    defer freeParams(allocator, &p4);
    const unbound_id = try store.upsertModel(p4);
    defer allocator.free(unbound_id);
    const test_now: i64 = 1_798_000_000;
    var published = try store.publishJson(test_now);
    try std.testing.expect(std.mem.indexOf(u8, published, "\"entries\":[]") != null);
    allocator.free(published);

    // 关联厂商后按每 token 发布；同名模型在不同厂商各占一条。
    var p5 = try testParams(allocator, &.{
        .{ "id", .{ .string = unbound_id } }, .{ "model", .{ .string = "deepseek-flash" } },
        .{ "provider", .{ .string = "connA" } }, .{ "planId", .{ .string = plan_id } }, .{ "enabled", .{ .bool = true } },
    });
    defer freeParams(allocator, &p5);
    const bound_id = try store.upsertModel(p5);
    defer allocator.free(bound_id);
    var p6 = try testParams(allocator, &.{
        .{ "model", .{ .string = "deepseek-flash" } }, .{ "provider", .{ .string = "connA" } },
        .{ "planId", .{ .string = plan_id } }, .{ "enabled", .{ .bool = true } },
    });
    defer freeParams(allocator, &p6);
    try std.testing.expectError(error.DuplicateIdentity, store.upsertModel(p6));

    published = try store.publishJson(test_now);
    try std.testing.expect(std.mem.indexOf(u8, published, "\"provider\":\"connA\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, published, "\"input\":0.000002") != null);
    try std.testing.expect(std.mem.indexOf(u8, published, "\"cached_input\":0.0000002") != null);
    try std.testing.expect(std.mem.indexOf(u8, published, "\"output\":0.000008") != null);
    allocator.free(published);

    // 重新打开后数据保持，并可按 ID 改名保留引用。
    store.deinit();
    store = try PricingStore.open(allocator, std.testing.io, path);
    try std.testing.expectEqual(@as(usize, 1), store.data.models.items.len);
    try std.testing.expectError(error.DanglingRef, store.deletePlan(plan_id));
}

test "计价器：后创建的规则覆盖先创建的规则" {
    const allocator = std.testing.allocator;
    const root = "/private/var/folders/44/vcyf6zqn5r93mxrm59cc8plh0000gn/T/opencode/fh_pricing_order_test";
    std.Io.Dir.cwd().deleteTree(std.testing.io, root) catch {};
    defer std.Io.Dir.cwd().deleteTree(std.testing.io, root) catch {};
    const path = root ++ "/price-manager.json";
    var store = try PricingStore.open(allocator, std.testing.io, path);
    defer store.deinit();

    var r1 = try testParams(allocator, &.{
        .{ "name", .{ .string = "底价" } }, .{ "inputMiss", .{ .integer = 1 } },
        .{ "inputHit", .{ .integer = 1 } }, .{ "output", .{ .integer = 1 } },
    });
    defer freeParams(allocator, &r1);
    const base_rate = try store.upsertRate(r1);
    defer allocator.free(base_rate);
    var r2 = try testParams(allocator, &.{
        .{ "name", .{ .string = "促销价" } }, .{ "inputMiss", .{ .integer = 2 } },
        .{ "inputHit", .{ .integer = 2 } }, .{ "output", .{ .integer = 2 } },
    });
    defer freeParams(allocator, &r2);
    const promo_rate = try store.upsertRate(r2);
    defer allocator.free(promo_rate);
    var r3 = try testParams(allocator, &.{ .{ "name", .{ .string = "底价规则" } }, .{ "rateId", .{ .string = base_rate } } });
    defer freeParams(allocator, &r3);
    const base_rule = try store.upsertRule(r3);
    defer allocator.free(base_rule);
    var r4 = try testParams(allocator, &.{ .{ "name", .{ .string = "促销规则" } }, .{ "rateId", .{ .string = promo_rate } } });
    defer freeParams(allocator, &r4);
    const promo_rule = try store.upsertRule(r4);
    defer allocator.free(promo_rule);
    var mixed_rules = std.json.Array.init(allocator);
    defer mixed_rules.deinit();
    try mixed_rules.append(.{ .string = base_rule });
    try mixed_rules.append(.{ .string = promo_rule });
    var r5 = try testParams(allocator, &.{
        .{ "name", .{ .string = "混合方案" } },
        .{ "ruleIds", .{ .array = mixed_rules } },
    });
    defer freeParams(allocator, &r5);
    const plan_id = try store.upsertPlan(r5);
    defer allocator.free(plan_id);
    var r6 = try testParams(allocator, &.{
        .{ "model", .{ .string = "m1" } }, .{ "provider", .{ .string = "connX" } }, .{ "planId", .{ .string = plan_id } },
    });
    defer freeParams(allocator, &r6);
    const model_id = try store.upsertModel(r6);
    defer allocator.free(model_id);

    var effective = try store.data.resolveAll(allocator, std.testing.io, 1_798_000_000);
    defer {
        for (effective.items) |item| {
            allocator.free(item.id);
            allocator.free(item.provider);
            allocator.free(item.model);
        }
        effective.deinit(allocator);
    }
    try std.testing.expectEqual(@as(usize, 1), effective.items.len);
    try std.testing.expectApproxEqAbs(@as(f64, 0.000002), effective.items[0].input, 1e-12);
}

test "计价器：日历与规则时间条件解析（星期、时段、时区、排除日历、有效期）" {
    const allocator = std.testing.allocator;
    const root = "/private/var/folders/44/vcyf6zqn5r93mxrm59cc8plh0000gn/T/opencode/fh_pricing_cond_test";
    std.Io.Dir.cwd().deleteTree(std.testing.io, root) catch {};
    defer std.Io.Dir.cwd().deleteTree(std.testing.io, root) catch {};
    const path = root ++ "/price-manager.json";
    var store = try PricingStore.open(allocator, std.testing.io, path);
    defer store.deinit();

    // 两张价格表：底价 1、峰价 2（美元/百万 token）
    var rate_base_params = try testParams(allocator, &.{
        .{ "name", .{ .string = "底价" } }, .{ "inputMiss", .{ .float = 1.0 } },
        .{ "inputHit", .{ .float = 1.0 } }, .{ "output", .{ .float = 1.0 } },
    });
    defer freeParams(allocator, &rate_base_params);
    const base_rate = try store.upsertRate(rate_base_params);
    defer allocator.free(base_rate);
    var rate_peak_params = try testParams(allocator, &.{
        .{ "name", .{ .string = "峰价" } }, .{ "inputMiss", .{ .float = 2.0 } },
        .{ "inputHit", .{ .float = 2.0 } }, .{ "output", .{ .float = 2.0 } },
    });
    defer freeParams(allocator, &rate_peak_params);
    const peak_rate = try store.upsertRate(rate_peak_params);
    defer allocator.free(peak_rate);

    // 节假日日历：2026-12-28 为元旦调休样例
    var cal_dates = std.json.Array.init(allocator);
    defer cal_dates.deinit();
    try cal_dates.append(.{ .string = "2026-12-28" });
    var cal_params = try testParams(allocator, &.{
        .{ "name", .{ .string = "调休日" } }, .{ "region", .{ .string = "CN" } }, .{ "dates", .{ .array = cal_dates } },
    });
    defer freeParams(allocator, &cal_params);
    const calendar_id = try store.upsertCalendar(cal_params);
    defer allocator.free(calendar_id);

    // 底价规则：无任何条件，始终命中（先创建）
    var base_rule_params = try testParams(allocator, &.{ .{ "name", .{ .string = "全时底价" } }, .{ "rateId", .{ .string = base_rate } } });
    defer freeParams(allocator, &base_rule_params);
    const base_rule = try store.upsertRule(base_rule_params);
    defer allocator.free(base_rule);

    // 峰价规则：周一至周五 09:00-12:00（Asia/Shanghai），排除调休日（后创建，覆盖底价）
    var weekdays = std.json.Array.init(allocator);
    defer weekdays.deinit();
    for (1..6) |day| try weekdays.append(.{ .integer = @intCast(day) });
    var range = std.json.Array.init(allocator);
    defer range.deinit();
    try range.append(.{ .string = "09:00" });
    try range.append(.{ .string = "12:00" });
    var ranges = std.json.Array.init(allocator);
    defer ranges.deinit();
    try ranges.append(.{ .array = range });
    var excluded = std.json.Array.init(allocator);
    defer excluded.deinit();
    try excluded.append(.{ .string = calendar_id });
    var peak_rule_params = try testParams(allocator, &.{
        .{ "name", .{ .string = "工作日高峰" } }, .{ "rateId", .{ .string = peak_rate } },
        .{ "timezone", .{ .string = "Asia/Shanghai" } }, .{ "weekdays", .{ .array = weekdays } },
        .{ "ranges", .{ .array = ranges } }, .{ "excludeCalendars", .{ .array = excluded } },
    });
    defer freeParams(allocator, &peak_rule_params);
    const peak_rule = try store.upsertRule(peak_rule_params);
    defer allocator.free(peak_rule);
    try std.testing.expectError(error.DanglingRef, store.deleteCalendar(calendar_id));

    var plan_rule_ids = std.json.Array.init(allocator);
    defer plan_rule_ids.deinit();
    try plan_rule_ids.append(.{ .string = base_rule });
    try plan_rule_ids.append(.{ .string = peak_rule });
    var plan_params = try testParams(allocator, &.{
        .{ "name", .{ .string = "混合方案" } }, .{ "ruleIds", .{ .array = plan_rule_ids } },
    });
    defer freeParams(allocator, &plan_params);
    const plan_id = try store.upsertPlan(plan_params);
    defer allocator.free(plan_id);
    var model_params = try testParams(allocator, &.{
        .{ "model", .{ .string = "m1" } }, .{ "provider", .{ .string = "connP" } }, .{ "planId", .{ .string = plan_id } },
    });
    defer freeParams(allocator, &model_params);
    const model_id = try store.upsertModel(model_params);
    defer allocator.free(model_id);

    // 解析某时刻的每百万 token 输入价：返回 1（底价）或 2（峰价）或 0（无命中）。
    const Probe = struct {
        fn inputAt(st: *PricingStore, epoch: i64) f64 {
            var effective = st.data.resolveAll(std.testing.allocator, std.testing.io, epoch) catch return 0;
            defer {
                for (effective.items) |item| {
                    std.testing.allocator.free(item.id);
                    std.testing.allocator.free(item.provider);
                    std.testing.allocator.free(item.model);
                }
                effective.deinit(std.testing.allocator);
            }
            if (effective.items.len == 0) return 0;
            return effective.items[0].input * 1_000_000.0;
        }
    };
    // 2026-12-28 周一 10:00 Asia/Shanghai：命中峰价规则（但被排除日历否决）→ 底价
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), Probe.inputAt(&store, 1_798_423_200), 1e-9);
    // 去掉排除日历后，同一时刻命中峰价
    var peak_without_cal = try testParams(allocator, &.{
        .{ "id", .{ .string = peak_rule } }, .{ "name", .{ .string = "工作日高峰" } }, .{ "rateId", .{ .string = peak_rate } },
        .{ "timezone", .{ .string = "Asia/Shanghai" } }, .{ "weekdays", .{ .array = weekdays } },
        .{ "ranges", .{ .array = ranges } },
    });
    defer freeParams(allocator, &peak_without_cal);
    const updated_peak = try store.upsertRule(peak_without_cal);
    allocator.free(updated_peak);
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), Probe.inputAt(&store, 1_798_423_200), 1e-9);
    // 12:00 为半开区间右端，不命中峰价 → 底价
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), Probe.inputAt(&store, 1_798_430_400), 1e-9);
    // 09:59 命中峰价
    try std.testing.expectApproxEqAbs(@as(f64, 2.0), Probe.inputAt(&store, 1_798_423_140), 1e-9);
    // 周六 10:00 不命中峰价 → 底价
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), Probe.inputAt(&store, 1_798_855_200), 1e-9);
    // 有效期截止 2026-12-27：周一 10:00 不再命中峰价 → 底价
    var expired_params = try testParams(allocator, &.{
        .{ "id", .{ .string = peak_rule } }, .{ "name", .{ .string = "工作日高峰" } }, .{ "rateId", .{ .string = peak_rate } },
        .{ "timezone", .{ .string = "Asia/Shanghai" } }, .{ "weekdays", .{ .array = weekdays } },
        .{ "ranges", .{ .array = ranges } }, .{ "validUntil", .{ .string = "2026-12-27" } },
    });
    defer freeParams(allocator, &expired_params);
    const expired_peak = try store.upsertRule(expired_params);
    allocator.free(expired_peak);
    try std.testing.expectApproxEqAbs(@as(f64, 1.0), Probe.inputAt(&store, 1_798_423_200), 1e-9);
}

test "计价器：计费货币设置持久化、发布与校验" {
    const allocator = std.testing.allocator;
    const root = "/private/var/folders/44/vcyf6zqn5r93mxrm59cc8plh0000gn/T/opencode/fh_pricing_currency_test";
    std.Io.Dir.cwd().deleteTree(std.testing.io, root) catch {};
    defer std.Io.Dir.cwd().deleteTree(std.testing.io, root) catch {};
    const path = root ++ "/price-manager.json";
    var store = try PricingStore.open(allocator, std.testing.io, path);
    defer store.deinit();

    // 默认未启用：发布文件不带 currency。
    var rate_params = try testParams(allocator, &.{
        .{ "name", .{ .string = "标准价" } }, .{ "inputMiss", .{ .float = 100.0 } },
        .{ "inputHit", .{ .float = 10.0 } }, .{ "output", .{ .float = 200.0 } },
    });
    defer freeParams(allocator, &rate_params);
    const rate_id = try store.upsertRate(rate_params);
    defer allocator.free(rate_id);
    var rule_params = try testParams(allocator, &.{ .{ "name", .{ .string = "规则" } }, .{ "rateId", .{ .string = rate_id } } });
    defer freeParams(allocator, &rule_params);
    const rule_id = try store.upsertRule(rule_params);
    defer allocator.free(rule_id);
    var plan_rules = std.json.Array.init(allocator);
    defer plan_rules.deinit();
    try plan_rules.append(.{ .string = rule_id });
    var plan_params = try testParams(allocator, &.{ .{ "name", .{ .string = "方案" } }, .{ "ruleIds", .{ .array = plan_rules } } });
    defer freeParams(allocator, &plan_params);
    const plan_id = try store.upsertPlan(plan_params);
    defer allocator.free(plan_id);
    var model_params = try testParams(allocator, &.{
        .{ "model", .{ .string = "m1" } }, .{ "provider", .{ .string = "connC" } }, .{ "planId", .{ .string = plan_id } },
    });
    defer freeParams(allocator, &model_params);
    const model_id = try store.upsertModel(model_params);
    defer allocator.free(model_id);

    var published = try store.publishJson(1_798_000_000);
    try std.testing.expect(std.mem.indexOf(u8, published, "\"currency\"") == null);
    allocator.free(published);

    // 开启人民币：状态与发布文件都带 CNY / ¥，数字不做换算。
    var set_cny = try testParams(allocator, &.{ .{ "enabled", .{ .bool = true } }, .{ "code", .{ .string = "CNY" } } });
    defer freeParams(allocator, &set_cny);
    try store.setCurrency(set_cny);
    const state = try store.stateJson();
    defer allocator.free(state);
    try std.testing.expect(std.mem.indexOf(u8, state, "\"code\":\"CNY\"") != null);
    published = try store.publishJson(1_798_000_000);
    try std.testing.expect(std.mem.indexOf(u8, published, "\"currency\":{\"code\":\"CNY\",\"symbol\":\"¥\"}") != null);
    try std.testing.expect(std.mem.indexOf(u8, published, "\"input\":0.0001") != null);
    allocator.free(published);

    // 不支持的货币代码被拒绝。
    var set_bad = try testParams(allocator, &.{ .{ "enabled", .{ .bool = true } }, .{ "code", .{ .string = "XXX" } } });
    defer freeParams(allocator, &set_bad);
    try std.testing.expectError(error.InvalidCurrency, store.setCurrency(set_bad));

    // 重新打开后货币设置保持。
    store.deinit();
    store = try PricingStore.open(allocator, std.testing.io, path);
    try std.testing.expect(store.data.currency != null and std.mem.eql(u8, store.data.currency.?.code, "CNY"));

    // 关闭自定义货币：状态与发布文件回到默认（无 currency 字段）。
    var set_off = try testParams(allocator, &.{.{ "enabled", .{ .bool = false } }});
    defer freeParams(allocator, &set_off);
    try store.setCurrency(set_off);
    published = try store.publishJson(1_798_000_000);
    try std.testing.expect(std.mem.indexOf(u8, published, "\"currency\"") == null);
    allocator.free(published);
}
