/// FreeHand-Custom 插件运行时核心模块导出。
pub const catalog = @import("core/catalog.zig");
pub const manifest = @import("core/manifest.zig");
pub const hash = @import("core/hash.zig");
pub const effects = @import("core/effects.zig");
pub const state = @import("core/state.zig");
pub const local_source = @import("core/local_source.zig");
pub const lifecycle = @import("core/lifecycle.zig");
pub const sidecar = @import("server/sidecar.zig");
pub const host_effects = @import("core/host_effects.zig");
pub const pricing = @import("core/pricing.zig");
pub const shared_state = @import("core/shared_state.zig");
pub const usage = @import("core/usage.zig");
pub const sessions = @import("core/sessions.zig");
pub const theme = @import("core/theme.zig");

test {
    _ = catalog;
    _ = manifest;
    _ = hash;
    _ = effects;
    _ = state;
    _ = local_source;
    _ = lifecycle;
    _ = sidecar;
    _ = host_effects;
    _ = pricing;
    _ = shared_state;
    _ = usage;
    _ = sessions;
    _ = theme;
}
