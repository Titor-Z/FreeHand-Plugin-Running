const std = @import("std");

/// 一条已挂载的可逆副作用，例如命令面板项、抽屉页或 API action。
pub const Effect = struct {
    plugin_id: []const u8,
    kind: []const u8,
    target: []const u8,
};

/// 撤销回调：宿主适配器按 effect 内容撤销真实挂载。
pub const UndoFn = *const fn (ctx: ?*anyopaque, effect: Effect) void;

/// 可逆挂载账本：停用、更新与故障隔离时按注册逆序全部撤销。
pub const EffectScope = struct {
    allocator: std.mem.Allocator,
    entries: std.ArrayList(Effect),

    /// 初始化空账本。
    pub fn init(allocator: std.mem.Allocator) EffectScope {
        return .{ .allocator = allocator, .entries = .empty };
    }

    /// 释放账本全部条目。
    pub fn deinit(self: *EffectScope) void {
        self.clearAll();
        self.entries.deinit(self.allocator);
    }

    /// 登记一条已完成的挂载，全部字符串复制后持有。
    pub fn register(self: *EffectScope, plugin_id: []const u8, kind: []const u8, target: []const u8) !void {
        try self.entries.append(self.allocator, .{
            .plugin_id = try self.allocator.dupe(u8, plugin_id),
            .kind = try self.allocator.dupe(u8, kind),
            .target = try self.allocator.dupe(u8, target),
        });
    }

    /// 统计某个插件当前持有的挂载数量。
    pub fn countFor(self: *const EffectScope, plugin_id: []const u8) usize {
        var count: usize = 0;
        for (self.entries.items) |entry| {
            if (std.mem.eql(u8, entry.plugin_id, plugin_id)) count += 1;
        }
        return count;
    }

    /// 按逆序撤销指定插件的全部挂载，返回撤销条数。
    pub fn revokeAll(self: *EffectScope, plugin_id: []const u8, undo: UndoFn, ctx: ?*anyopaque) usize {
        var count: usize = 0;
        var i: usize = self.entries.items.len;
        while (i > 0) {
            i -= 1;
            const entry = self.entries.items[i];
            if (!std.mem.eql(u8, entry.plugin_id, plugin_id)) continue;
            undo(ctx, entry);
            self.releaseAt(i);
            count += 1;
        }
        return count;
    }

    /// 清空全部挂载，不调用撤销回调，用于进程退出前释放账本。
    pub fn clearAll(self: *EffectScope) void {
        var i: usize = self.entries.items.len;
        while (i > 0) {
            i -= 1;
            self.releaseAt(i);
        }
    }

    /// 释放指定下标持有的字符串并移除条目。
    fn releaseAt(self: *EffectScope, index: usize) void {
        const entry = self.entries.orderedRemove(index);
        self.allocator.free(entry.plugin_id);
        self.allocator.free(entry.kind);
        self.allocator.free(entry.target);
    }
};

test "effect 账本按逆序撤销且不误伤其他插件" {
    var scope = EffectScope.init(std.testing.allocator);
    defer scope.deinit();

    var order: [3][]const u8 = undefined;
    var count: usize = 0;
    var ctx = struct {
        order: *[3][]const u8,
        count: *usize,
        allocator: std.mem.Allocator,
    }{ .order = &order, .count = &count, .allocator = std.testing.allocator };

    const recorder = struct {
        fn undo(raw: ?*anyopaque, effect: Effect) void {
            const state: *@TypeOf(ctx) = @ptrCast(@alignCast(raw.?));
            state.order[state.count.*] = state.allocator.dupe(u8, effect.target) catch unreachable;
            state.count.* += 1;
        }
    }.undo;

    try scope.register("price", "ui.drawer", "drawer:1");
    try scope.register("price", "ui.command", "command:1");
    try scope.register("font", "ui.settings", "settings:1");

    try std.testing.expectEqual(@as(usize, 3), scope.entries.items.len);
    try std.testing.expectEqual(@as(usize, 2), scope.revokeAll("price", recorder, &ctx));
    try std.testing.expectEqualStrings("command:1", order[0]);
    try std.testing.expectEqualStrings("drawer:1", order[1]);
    try std.testing.expectEqual(@as(usize, 0), scope.countFor("price"));
    try std.testing.expectEqual(@as(usize, 1), scope.countFor("font"));
    for (order[0..count]) |text| std.testing.allocator.free(text);
}
