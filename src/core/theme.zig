const std = @import("std");
const builtin = @import("builtin");
const test_tmp = if (builtin.os.tag == .macos) "/private/tmp" else "/tmp";

/// 皮肤文件协议名与限额：皮肤包是纯数据，只有变量、品牌资产与预留样式字段。
pub const schema_name = "freehand-theme/1";
/// 单个皮肤允许覆盖的变量上限。
pub const max_tokens = 64;
/// 单个变量值的最大长度。
pub const max_value_len = 300;
/// 皮肤 id 的最大长度。
pub const max_id_len = 64;
/// 单个品牌资产文件的最大字节数（512 KiB）。
pub const max_asset_bytes = 512 * 1024;
/// 主题文件与预留 CSS 字段的最大字节数（64 KiB / 16 KiB）。
pub const max_theme_bytes = 64 * 1024;
pub const max_css_bytes = 16 * 1024;

/// 单个可编辑外观变量：键名、CSS 变量、分组、中文说明与亮暗默认值。
pub const TokenSpec = struct {
    key: []const u8,
    css_var: []const u8,
    group: []const u8,
    title: []const u8,
    description: []const u8,
    default_light: []const u8,
    default_dark: []const u8,
};

/// 宿主壳可被皮肤覆盖的变量清单（与 FreeHand `web/app.css` 的 :root 变量对齐）。
/// 这是校验与 `theme.spec` 的单一来源，新增可换变量时只改这里。
pub const token_specs = [_]TokenSpec{
    // 表面
    .{ .key = "bg", .css_var = "--bg", .group = "surface", .title = "窗口底色", .description = "对话区与设置页的底色。", .default_light = "#ffffff", .default_dark = "#0f0f11" },
    .{ .key = "side", .css_var = "--side", .group = "surface", .title = "侧栏底色", .description = "左侧会话与工作区侧栏的底色。", .default_light = "#f7f7f8", .default_dark = "#141417" },
    .{ .key = "raised", .css_var = "--raised", .group = "surface", .title = "浮层底色", .description = "对话框、弹层与抬升卡片的底色。", .default_light = "#ffffff", .default_dark = "#18181c" },
    .{ .key = "hover", .css_var = "--hover", .group = "surface", .title = "悬停底色", .description = "鼠标悬停时行与按钮的叠加底色。", .default_light = "rgba(24, 24, 27, .05)", .default_dark = "rgba(255, 255, 255, .06)" },
    .{ .key = "press", .css_var = "--press", .group = "surface", .title = "按下底色", .description = "按下时行与按钮的叠加底色。", .default_light = "rgba(24, 24, 27, .09)", .default_dark = "rgba(255, 255, 255, .1)" },
    .{ .key = "fill", .css_var = "--fill", .group = "surface", .title = "填充底色", .description = "输入框、标签等控件的填充色。", .default_light = "rgba(24, 24, 27, .05)", .default_dark = "rgba(255, 255, 255, .07)" },
    .{ .key = "fill-strong", .css_var = "--fill-strong", .group = "surface", .title = "强填充底色", .description = "强调控件的填充色。", .default_light = "rgba(24, 24, 27, .09)", .default_dark = "rgba(255, 255, 255, .12)" },
    .{ .key = "thumb", .css_var = "--thumb", .group = "surface", .title = "滑块与选中块", .description = "滚动条滑块与开关滑块的底色。", .default_light = "#ffffff", .default_dark = "#3b3b42" },
    .{ .key = "select", .css_var = "--select", .group = "surface", .title = "文本选中", .description = "选中文本时的高亮底色。", .default_light = "rgba(107, 63, 242, .18)", .default_dark = "rgba(164, 139, 255, .28)" },
    // 文字
    .{ .key = "ink", .css_var = "--ink", .group = "text", .title = "正文文字", .description = "主要文字颜色，需与窗口底色保持足够对比。", .default_light = "#18181b", .default_dark = "#ededef" },
    .{ .key = "soft", .css_var = "--soft", .group = "text", .title = "次级文字", .description = "次要段落的文字颜色。", .default_light = "#3f3f46", .default_dark = "#c9c9cf" },
    .{ .key = "muted", .css_var = "--muted", .group = "text", .title = "弱化文字", .description = "说明文字与时间戳的颜色。", .default_light = "#5c5c65", .default_dark = "#a4a4ad" },
    .{ .key = "faint", .css_var = "--faint", .group = "text", .title = "最浅文字", .description = "最浅的可读文字颜色，默认满足 4.5:1 对比度。", .default_light = "#6e6e77", .default_dark = "#84848f" },
    // 描边
    .{ .key = "edge", .css_var = "--edge", .group = "line", .title = "强调描边", .description = "用于线条与圆点的较深浅描边，不用于文字。", .default_light = "#a1a1aa", .default_dark = "#6b6b75" },
    .{ .key = "hair", .css_var = "--hair", .group = "line", .title = "细分隔线", .description = "卡片、分区与输入框的细分隔线。", .default_light = "#e4e4e7", .default_dark = "#27272d" },
    // 强调色
    .{ .key = "violet", .css_var = "--violet", .group = "accent", .title = "主题紫", .description = "品牌强调色，用于主要交互与选中态。", .default_light = "#6b3ff2", .default_dark = "#a48bff" },
    .{ .key = "accent", .css_var = "--accent", .group = "accent", .title = "链接蓝", .description = "链接与信息类交互的强调色。", .default_light = "#2f6fed", .default_dark = "#4f8cff" },
    .{ .key = "pink", .css_var = "--pink", .group = "accent", .title = "点缀粉", .description = "次级品牌点缀色。", .default_light = "#d92a5e", .default_dark = "#ff6f9f" },
    // 语义色（只改色相，不换语义）
    .{ .key = "red", .css_var = "--red", .group = "semantic", .title = "错误红", .description = "错误与删除类提示的颜色。", .default_light = "#dc2626", .default_dark = "#f87171" },
    .{ .key = "ok", .css_var = "--ok", .group = "semantic", .title = "成功绿", .description = "成功与完成类提示的颜色。", .default_light = "#16803c", .default_dark = "#4ade80" },
    .{ .key = "amber", .css_var = "--amber", .group = "semantic", .title = "提醒琥珀", .description = "警告与提醒类提示的颜色。", .default_light = "#a16207", .default_dark = "#eab308" },
    .{ .key = "add", .css_var = "--add", .group = "semantic", .title = "新增行底色", .description = "差异对比中新增行的底色。", .default_light = "#e6f6ea", .default_dark = "#10291a" },
    .{ .key = "del", .css_var = "--del", .group = "semantic", .title = "删除行底色", .description = "差异对比中删除行的底色。", .default_light = "#fdeaea", .default_dark = "#33181c" },
    // 代码
    .{ .key = "codebg", .css_var = "--codebg", .group = "code", .title = "代码块底色", .description = "代码块与行内代码的底色。", .default_light = "#f6f6f7", .default_dark = "#151518" },
    .{ .key = "syntax-keyword", .css_var = "--syntax-keyword", .group = "code", .title = "语法·关键字", .description = "代码高亮中关键字的颜色。", .default_light = "#a33b75", .default_dark = "#e5a0cb" },
    .{ .key = "syntax-string", .css_var = "--syntax-string", .group = "code", .title = "语法·字符串", .description = "代码高亮中字符串的颜色。", .default_light = "#26734d", .default_dark = "#8bc7a3" },
    .{ .key = "syntax-number", .css_var = "--syntax-number", .group = "code", .title = "语法·数字", .description = "代码高亮中数字的颜色。", .default_light = "#956218", .default_dark = "#d7b87a" },
    .{ .key = "syntax-function", .css_var = "--syntax-function", .group = "code", .title = "语法·函数", .description = "代码高亮中函数名的颜色。", .default_light = "#6550ad", .default_dark = "#baa7ed" },
    .{ .key = "syntax-type", .css_var = "--syntax-type", .group = "code", .title = "语法·类型", .description = "代码高亮中类型名的颜色。", .default_light = "#28618b", .default_dark = "#89bddd" },
    // 形状
    .{ .key = "radius-xs", .css_var = "--radius-xs", .group = "shape", .title = "圆角·最小", .description = "行内标记等最小圆角。", .default_light = "4px", .default_dark = "4px" },
    .{ .key = "radius-s", .css_var = "--radius-s", .group = "shape", .title = "圆角·列表行", .description = "列表行圆角。", .default_light = "6px", .default_dark = "6px" },
    .{ .key = "radius-m", .css_var = "--radius-m", .group = "shape", .title = "圆角·控件", .description = "按钮与输入框圆角。", .default_light = "8px", .default_dark = "8px" },
    .{ .key = "radius-l", .css_var = "--radius-l", .group = "shape", .title = "圆角·卡片", .description = "卡片与菜单圆角。", .default_light = "12px", .default_dark = "12px" },
    .{ .key = "radius-xl", .css_var = "--radius-xl", .group = "shape", .title = "圆角·窗口", .description = "对话框与窗口圆角。", .default_light = "16px", .default_dark = "16px" },
    .{ .key = "radius-full", .css_var = "--radius-full", .group = "shape", .title = "圆角·全圆", .description = "胶囊与头像的全圆角。", .default_light = "999px", .default_dark = "999px" },
    // 字体
    .{ .key = "sans", .css_var = "--sans", .group = "font", .title = "正文字体", .description = "界面正文使用的字体族。", .default_light = "-apple-system, BlinkMacSystemFont, \"Segoe UI\", \"Inter\", \"Helvetica Neue\", \"PingFang SC\", \"Hiragino Sans GB\", \"Microsoft YaHei\", \"Noto Sans\", sans-serif", .default_dark = "-apple-system, BlinkMacSystemFont, \"Segoe UI\", \"Inter\", \"Helvetica Neue\", \"PingFang SC\", \"Hiragino Sans GB\", \"Microsoft YaHei\", \"Noto Sans\", sans-serif" },
    .{ .key = "serif", .css_var = "--serif", .group = "font", .title = "衬线字体", .description = "标题与引文使用的衬线字体族。", .default_light = "\"Iowan Old Style\", \"Palatino Linotype\", Palatino, Georgia, \"Songti SC\", serif", .default_dark = "\"Iowan Old Style\", \"Palatino Linotype\", Palatino, Georgia, \"Songti SC\", serif" },
    .{ .key = "mono", .css_var = "--mono", .group = "font", .title = "等宽字体", .description = "代码与终端使用的等宽字体族。", .default_light = "ui-monospace, \"SF Mono\", Menlo, Consolas, \"Liberation Mono\", monospace", .default_dark = "ui-monospace, \"SF Mono\", Menlo, Consolas, \"Liberation Mono\", monospace" },
    // 效果
    .{ .key = "shadow", .css_var = "--shadow", .group = "effect", .title = "浮层阴影", .description = "卡片与弹层的阴影。", .default_light = "0 1px 2px rgba(24, 24, 27, .05), 0 8px 24px rgba(24, 24, 27, .08)", .default_dark = "0 1px 2px rgba(0, 0, 0, .4), 0 10px 30px rgba(0, 0, 0, .45)" },
    .{ .key = "spectrum", .css_var = "--spectrum", .group = "effect", .title = "品牌渐变", .description = "品牌标识与进度点缀使用的渐变。", .default_light = "linear-gradient(90deg, #ffc42e 0%, #ff8a2a 14%, #ff4a4a 30%, #ff4d8d 46%, #d43dd0 62%, #7a4dff 78%, #3a78ff 90%, #22c3f3 100%)", .default_dark = "linear-gradient(90deg, #ffc42e 0%, #ff8a2a 14%, #ff4a4a 30%, #ff4d8d 46%, #d43dd0 62%, #7a4dff 78%, #3a78ff 90%, #22c3f3 100%)" },
};

/// 按变量键名查找规格；未知键返回 null。
pub fn findToken(key: []const u8) ?*const TokenSpec {
    for (&token_specs) |*spec| {
        if (std.mem.eql(u8, spec.key, key)) return spec;
    }
    return null;
}

/// 校验皮肤 id：小写字母、数字、连字符与下划线，必须以字母或数字开头，禁止路径分隔符。
pub fn validId(id: []const u8) bool {
    if (id.len == 0 or id.len > max_id_len) return false;
    const first = id[0];
    if (!((first >= 'a' and first <= 'z') or (first >= '0' and first <= '9'))) return false;
    for (id) |c| {
        const ok = (c >= 'a' and c <= 'z') or (c >= '0' and c <= '9') or c == '-' or c == '_';
        if (!ok) return false;
    }
    return true;
}

/// 校验变量值：只接受外观值，拒绝花括号、分号、尖括号与远程/脚本表达式。
pub fn validValue(value: []const u8) bool {
    if (value.len == 0 or value.len > max_value_len) return false;
    for (value) |c| {
        switch (c) {
            '{', '}', ';', '<', '>', '\\', '\n', '\r' => return false,
            else => {},
        }
    }
    const forbidden = [_][]const u8{ "url(", "expression(", "javascript:", "@import", "/*", "*/" };
    for (forbidden) |needle| {
        if (containsIgnoreCase(value, needle)) return false;
    }
    return true;
}

/// 校验资产相对路径：必须在皮肤目录内，禁止绝对路径与上级目录。
pub fn validAssetPath(path: []const u8) bool {
    if (path.len == 0 or path.len > 200) return false;
    if (path[0] == '/') return false;
    if (std.mem.indexOf(u8, path, "..") != null) return false;
    for (path) |c| {
        const ok = (c >= 'a' and c <= 'z') or (c >= 'A' and c <= 'Z') or (c >= '0' and c <= '9') or c == '.' or c == '_' or c == '-' or c == '/';
        if (!ok) return false;
    }
    return true;
}

/// 资产模式：vector 沿用笔迹描边动画，raster 关闭该段动画。
pub fn validMode(mode: []const u8) bool {
    return std.mem.eql(u8, mode, "vector") or std.mem.eql(u8, mode, "raster");
}

/// 背景动画预设：不动 / 缓慢漂移 / 呼吸缩放 / 横向平移。
pub fn validWallpaperAnimation(animation: []const u8) bool {
    return std.mem.eql(u8, animation, "static") or std.mem.eql(u8, animation, "drift")
        or std.mem.eql(u8, animation, "breathe") or std.mem.eql(u8, animation, "pan");
}

/// 皮肤外观模式：auto 跟随系统（缺暗色调色板时视为仅亮色），light 仅亮色，dark 仅暗色。
pub fn validAppearance(appearance: []const u8) bool {
    return std.mem.eql(u8, appearance, "auto") or std.mem.eql(u8, appearance, "light") or std.mem.eql(u8, appearance, "dark");
}

/// 由皮肤声明推导实际生效的外观：仅亮色皮肤接管为亮色，双调色板皮肤跟随系统。
pub fn effectiveAppearance(appearance: []const u8, has_dark: bool) []const u8 {
    if (std.mem.eql(u8, appearance, "light") or std.mem.eql(u8, appearance, "dark")) return appearance;
    return if (has_dark) "auto" else "light";
}

/// 启动图动画预设：无 / 缓慢放大 / 灯笼轻摆。
pub fn validSplashAnimation(animation: []const u8) bool {
    return std.mem.eql(u8, animation, "none") or std.mem.eql(u8, animation, "zoom") or std.mem.eql(u8, animation, "sway");
}

/// 读取 JSON 对象的数值字段；缺失或类型不符时返回 fallback。
fn numberOr(value: std.json.Value, key: []const u8, fallback: f64) f64 {
    if (value != .object) return fallback;
    const raw = value.object.get(key) orelse return fallback;
    return switch (raw) {
        .float => |v| v,
        .integer => |v| @floatFromInt(v),
        else => fallback,
    };
}

/// 启动页动画档位：标准 / 快 / 关闭。
pub fn validMotion(motion: []const u8) bool {
    return std.mem.eql(u8, motion, "standard") or std.mem.eql(u8, motion, "fast") or std.mem.eql(u8, motion, "off");
}

/// 皮肤文档：已校验并归一化的主题定义。
pub const ThemeDoc = struct {
    allocator: std.mem.Allocator,
    id: []const u8,
    name: []const u8,
    author: []const u8,
    description: []const u8,
    version: []const u8,
    /// 亮色变量覆盖的紧凑 JSON 对象文本。
    tokens_json: []const u8,
    /// 暗色变量覆盖；null 表示未适配暗色（沿用亮色值并提示）。
    dark_json: ?[]const u8,
    /// 品牌资产声明（已校验，值为相对路径或受控字段）。
    assets_json: ?[]const u8,
    /// 预留的结构样式字段：第一版只存储不执行。
    css: []const u8,
    /// 皮肤声明的外观模式：auto / light / dark。
    appearance: []const u8,
    updated_at: []const u8,

    /// 释放文档持有的全部字符串。
    pub fn deinit(self: *ThemeDoc) void {
        self.allocator.free(self.id);
        self.allocator.free(self.name);
        self.allocator.free(self.author);
        self.allocator.free(self.description);
        self.allocator.free(self.version);
        self.allocator.free(self.tokens_json);
        if (self.dark_json) |v| self.allocator.free(v);
        if (self.assets_json) |v| self.allocator.free(v);
        self.allocator.free(self.css);
        self.allocator.free(self.appearance);
        self.allocator.free(self.updated_at);
    }
};

/// 皮肤摘要：列表展示用。
pub const ThemeSummary = struct {
    allocator: std.mem.Allocator,
    id: []const u8,
    name: []const u8,
    author: []const u8,
    description: []const u8,
    version: []const u8,
    updated_at: []const u8,
    dark_adapted: bool,
    appearance: []const u8,

    /// 释放摘要持有的字符串。
    pub fn deinit(self: *ThemeSummary) void {
        self.allocator.free(self.id);
        self.allocator.free(self.name);
        self.allocator.free(self.author);
        self.allocator.free(self.description);
        self.allocator.free(self.version);
        self.allocator.free(self.updated_at);
        self.allocator.free(self.appearance);
    }
};

/// 外层不区分大小写的子串判断（用于禁用表达式关键字）。
fn containsIgnoreCase(haystack: []const u8, needle: []const u8) bool {
    if (needle.len == 0) return true;
    if (haystack.len < needle.len) return false;
    var i: usize = 0;
    while (i + needle.len <= haystack.len) : (i += 1) {
        if (std.ascii.eqlIgnoreCase(haystack[i .. i + needle.len], needle)) return true;
    }
    return false;
}

/// 读取 JSON 对象的字符串字段；缺失或类型不符时返回 fallback。
fn stringOr(value: std.json.Value, key: []const u8, fallback: []const u8) []const u8 {
    if (value != .object) return fallback;
    const raw = value.object.get(key) orelse return fallback;
    return switch (raw) {
        .string => |v| v,
        else => fallback,
    };
}

/// 校验变量覆盖对象，返回归一化的紧凑 JSON 文本；键名必须在规格表内且数量受限。
fn normalizeTokens(allocator: std.mem.Allocator, value: std.json.Value, field: []const u8) ![]u8 {
    if (value != .object) return error.InvalidTokens;
    const obj = value.object;
    if (obj.count() > max_tokens) return error.TooManyTokens;
    var buffer = std.Io.Writer.Allocating.init(allocator);
    defer buffer.deinit();
    var jw: std.json.Stringify = .{ .writer = &buffer.writer };
    try jw.beginObject();
    var it = obj.iterator();
    while (it.next()) |entry| {
        _ = field;
        if (findToken(entry.key_ptr.*) == null) return error.InvalidToken;
        const raw = entry.value_ptr.*;
        if (raw != .string) return error.InvalidValue;
        if (!validValue(raw.string)) return error.InvalidValue;
        try jw.objectField(entry.key_ptr.*);
        try jw.write(raw.string);
    }
    try jw.endObject();
    return buffer.toOwnedSlice();
}

/// 校验品牌资产声明并归一化：只允许受控的键与相对路径，welcome 只允许标题与副标题。
fn normalizeAssets(allocator: std.mem.Allocator, value: std.json.Value) ![]u8 {
    if (value != .object) return error.InvalidAssets;
    const obj = value.object;
    var buffer = std.Io.Writer.Allocating.init(allocator);
    defer buffer.deinit();
    var jw: std.json.Stringify = .{ .writer = &buffer.writer };
    try jw.beginObject();
    var it = obj.iterator();
    while (it.next()) |entry| {
        const key = entry.key_ptr.*;
        const raw = entry.value_ptr.*;
        if (std.mem.eql(u8, key, "welcome")) {
            if (raw != .object) return error.InvalidAssets;
            const title = stringOr(raw, "title", "");
            const subtitle = stringOr(raw, "subtitle", "");
            if (title.len > 200 or subtitle.len > 200) return error.InvalidAssets;
            try jw.objectField("welcome");
            try jw.beginObject();
            if (title.len > 0) {
                try jw.objectField("title");
                try jw.write(title);
            }
            if (subtitle.len > 0) {
                try jw.objectField("subtitle");
                try jw.write(subtitle);
            }
            try jw.endObject();
            continue;
        }
        if (std.mem.eql(u8, key, "splashMotion")) {
            if (raw != .string or !validMotion(raw.string)) return error.InvalidAssets;
            try jw.objectField("splashMotion");
            try jw.write(raw.string);
            continue;
        }
        if (std.mem.eql(u8, key, "splashDuration")) {
            const ms = numberOr(value, "splashDuration", 0);
            if (!(ms >= 800 and ms <= 10000)) return error.InvalidAssets;
            try jw.objectField("splashDuration");
            try jw.write(@as(i64, @intFromFloat(ms)));
            continue;
        }
        // 背景类资产：大屏壁纸与侧栏背景，只带内置动画与透明度，不接受任意 CSS。
        if (std.mem.eql(u8, key, "wallpaper") or std.mem.eql(u8, key, "wallpaperDark") or std.mem.eql(u8, key, "sidebarBackground")
            or std.mem.eql(u8, key, "welcomeBackground") or std.mem.eql(u8, key, "welcomeBackgroundDark")) {
            var file: []const u8 = "";
            var animation: []const u8 = "static";
            var opacity: f64 = 1.0;
            var blur: f64 = 0.0;
            switch (raw) {
                .string => |v| file = v,
                .object => {
                    file = stringOr(raw, "file", "");
                    animation = stringOr(raw, "animation", "static");
                    opacity = numberOr(raw, "opacity", 1.0);
                    blur = numberOr(raw, "blur", 0.0);
                },
                else => return error.InvalidAssets,
            }
            if (!validAssetPath(file)) return error.InvalidAssets;
            if (!validWallpaperAnimation(animation)) return error.InvalidAssets;
            if (!(opacity >= 0.0 and opacity <= 1.0)) return error.InvalidAssets;
            if (!(blur >= 0.0 and blur <= 24.0)) return error.InvalidAssets;
            try jw.objectField(key);
            try jw.beginObject();
            try jw.objectField("file");
            try jw.write(file);
            if (std.mem.eql(u8, key, "wallpaper") or std.mem.eql(u8, key, "wallpaperDark") or std.mem.eql(u8, key, "welcomeBackground") or std.mem.eql(u8, key, "welcomeBackgroundDark")) {
                if (!std.mem.eql(u8, animation, "static")) {
                    try jw.objectField("animation");
                    try jw.write(animation);
                }
            }
            try jw.objectField("opacity");
            try jw.write(opacity);
            try jw.objectField("blur");
            try jw.write(blur);
            try jw.endObject();
            continue;
        }
        const known = std.mem.eql(u8, key, "logo") or std.mem.eql(u8, key, "logoDark") or std.mem.eql(u8, key, "favicon")
            or std.mem.eql(u8, key, "welcomeBrand") or std.mem.eql(u8, key, "welcomeTagline") or std.mem.eql(u8, key, "splash")
            or std.mem.eql(u8, key, "composerLeft") or std.mem.eql(u8, key, "composerRight") or std.mem.eql(u8, key, "composerTop")
            or std.mem.eql(u8, key, "welcomeBrandDark") or std.mem.eql(u8, key, "welcomeTaglineDark") or std.mem.eql(u8, key, "splashDark")
            or std.mem.eql(u8, key, "composerLeftDark") or std.mem.eql(u8, key, "composerRightDark") or std.mem.eql(u8, key, "composerTopDark");
        if (!known) return error.InvalidAssets;
        // 资产条目：字符串简写（按扩展名推断模式）或 { file, mode, animation } 对象。
        var file: []const u8 = "";
        var mode: []const u8 = "";
        var splash_anim: []const u8 = "none";
        switch (raw) {
            .string => |v| {
                file = v;
            },
            .object => {
                file = stringOr(raw, "file", "");
                mode = stringOr(raw, "mode", "");
                splash_anim = stringOr(raw, "animation", "none");
            },
            else => return error.InvalidAssets,
        }
        if (!validAssetPath(file)) return error.InvalidAssets;
        if (mode.len == 0) mode = if (std.mem.endsWith(u8, file, ".svg")) "vector" else "raster";
        if (!validMode(mode)) return error.InvalidAssets;
        if (!validSplashAnimation(splash_anim)) return error.InvalidAssets;
        try jw.objectField(key);
        try jw.beginObject();
        try jw.objectField("file");
        try jw.write(file);
        try jw.objectField("mode");
        try jw.write(mode);
        if (!std.mem.eql(u8, splash_anim, "none")) {
            try jw.objectField("animation");
            try jw.write(splash_anim);
        }
        try jw.endObject();
    }
    try jw.endObject();
    return buffer.toOwnedSlice();
}

/// 校验并归一化一份皮肤定义（来自 theme.json 或 theme.save 的 theme 参数）。
pub fn parseDoc(allocator: std.mem.Allocator, value: std.json.Value, updated_at: []const u8) !ThemeDoc {
    if (value != .object) return error.InvalidTheme;
    const obj = value.object;
    const schema = stringOr(value, "schema", schema_name);
    if (!std.mem.eql(u8, schema, schema_name)) return error.UnsupportedSchema;
    const id = stringOr(value, "id", "");
    if (!validId(id)) return error.InvalidThemeId;
    const name = stringOr(value, "name", "");
    if (name.len == 0 or name.len > 80) return error.InvalidThemeName;
    const tokens_value = obj.get("tokens") orelse return error.InvalidTokens;
    const tokens_json = try normalizeTokens(allocator, tokens_value, "tokens");
    errdefer allocator.free(tokens_json);
    var dark_json: ?[]u8 = null;
    if (obj.get("dark")) |dark_value| {
        if (dark_value != .null) dark_json = try normalizeTokens(allocator, dark_value, "dark");
    }
    errdefer if (dark_json) |v| allocator.free(v);
    var assets_json: ?[]u8 = null;
    if (obj.get("assets")) |assets_value| {
        if (assets_value != .null) assets_json = try normalizeAssets(allocator, assets_value);
    }
    errdefer if (assets_json) |v| allocator.free(v);
    const css_raw = stringOr(value, "css", "");
    if (css_raw.len > max_css_bytes) return error.InvalidTheme;
    const appearance_raw = stringOr(value, "appearance", "auto");
    if (!validAppearance(appearance_raw)) return error.InvalidAppearance;
    const effective = effectiveAppearance(appearance_raw, dark_json != null);
    return .{
        .allocator = allocator,
        .id = try allocator.dupe(u8, id),
        .name = try allocator.dupe(u8, name),
        .author = try allocator.dupe(u8, stringOr(value, "author", "")),
        .description = try allocator.dupe(u8, stringOr(value, "description", "")),
        .version = try allocator.dupe(u8, stringOr(value, "version", "1.0.0")),
        .tokens_json = tokens_json,
        .dark_json = dark_json,
        .assets_json = assets_json,
        .css = try allocator.dupe(u8, css_raw),
        .appearance = try allocator.dupe(u8, effective),
        .updated_at = try allocator.dupe(u8, updated_at),
    };
}

/// 把已归一化的 JSON 文本作为值写入 Stringify（避免与 Stringify 的内部状态混写）。
fn writeRaw(jw: *std.json.Stringify, allocator: std.mem.Allocator, raw: []const u8) !void {
    const parsed = try std.json.parseFromSlice(std.json.Value, allocator, raw, .{});
    defer parsed.deinit();
    try jw.write(parsed.value);
}

/// 序列化皮肤文档为落盘的 theme.json（不含 updatedAt，该字段由目录 mtime 体现）。
pub fn docToJson(allocator: std.mem.Allocator, doc: *const ThemeDoc) ![]u8 {
    var buffer = std.Io.Writer.Allocating.init(allocator);
    defer buffer.deinit();
    var jw: std.json.Stringify = .{ .writer = &buffer.writer };
    try jw.beginObject();
    try jw.objectField("schema");
    try jw.write(schema_name);
    try jw.objectField("id");
    try jw.write(doc.id);
    try jw.objectField("name");
    try jw.write(doc.name);
    if (doc.author.len > 0) {
        try jw.objectField("author");
        try jw.write(doc.author);
    }
    if (doc.description.len > 0) {
        try jw.objectField("description");
        try jw.write(doc.description);
    }
    try jw.objectField("version");
    try jw.write(doc.version);
    try jw.objectField("tokens");
    try writeRaw(&jw, allocator, doc.tokens_json);
    if (doc.dark_json) |dark| {
        try jw.objectField("dark");
        try writeRaw(&jw, allocator, dark);
    }
    if (doc.assets_json) |assets| {
        try jw.objectField("assets");
        try writeRaw(&jw, allocator, assets);
    }
    if (doc.css.len > 0) {
        try jw.objectField("css");
        try jw.write(doc.css);
    }
    try jw.objectField("assetsDark");
    try jw.write("任一主要资产可加 Dark 后缀提供暗色变体（wallpaperDark、welcomeBackgroundDark、splashDark、welcomeBrandDark、welcomeTaglineDark、composer*Dark 等），外观为暗色或暗色模式下优先使用");
    try jw.objectField("appearance");
    try jw.write(doc.appearance);
    try jw.endObject();
    return buffer.toOwnedSlice();
}

/// 摘要的 JSON 文本（列表展示用）。
pub fn summaryToJson(allocator: std.mem.Allocator, summary: *const ThemeSummary) ![]u8 {
    var buffer = std.Io.Writer.Allocating.init(allocator);
    defer buffer.deinit();
    var jw: std.json.Stringify = .{ .writer = &buffer.writer };
    try jw.beginObject();
    try jw.objectField("id");
    try jw.write(summary.id);
    try jw.objectField("name");
    try jw.write(summary.name);
    try jw.objectField("author");
    try jw.write(summary.author);
    try jw.objectField("description");
    try jw.write(summary.description);
    try jw.objectField("version");
    try jw.write(summary.version);
    try jw.objectField("updatedAt");
    try jw.write(summary.updated_at);
    try jw.objectField("darkAdapted");
    try jw.write(summary.dark_adapted);
    try jw.objectField("appearance");
    try jw.write(summary.appearance);
    try jw.endObject();
    return buffer.toOwnedSlice();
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

/// 皮肤存储：唯一写入者，负责 `~/.freehand/themes/<id>/theme.json` 与当前激活皮肤标记。
/// 目录结构：themes/<id>/theme.json、可选的 assets/、preview.png；激活标记在 marketplace/theme/active.json。
pub const ThemeStore = struct {
    allocator: std.mem.Allocator,
    io: std.Io,
    home: []const u8,

    /// 以 FreeHand 数据根目录（`~/.freehand`）初始化存储。
    pub fn init(allocator: std.mem.Allocator, io: std.Io, home: []const u8) ThemeStore {
        return .{ .allocator = allocator, .io = io, .home = home };
    }

    /// 皮肤根目录：`<home>/themes`。
    fn themesRoot(self: *const ThemeStore) ![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}/themes", .{self.home});
    }

    /// 单个皮肤目录：`<home>/themes/<id>`。
    fn themeDir(self: *const ThemeStore, id: []const u8) ![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}/themes/{s}", .{ self.home, id });
    }

    /// 激活标记文件：`<home>/marketplace/theme/active.json`。
    fn activePath(self: *const ThemeStore) ![]u8 {
        return std.fmt.allocPrint(self.allocator, "{s}/marketplace/theme/active.json", .{self.home});
    }

    /// 原子写入文本文件：先写临时文件再重命名，避免半成品。
    fn writeAtomic(self: *const ThemeStore, path: []const u8, bytes: []const u8) !void {
        if (std.fs.path.dirname(path)) |dir| {
            try std.Io.Dir.cwd().createDirPath(self.io, dir);
        }
        const tmp_path = try std.fmt.allocPrint(self.allocator, "{s}.tmp", .{path});
        defer self.allocator.free(tmp_path);
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = tmp_path, .data = bytes });
        errdefer std.Io.Dir.cwd().deleteFile(self.io, tmp_path) catch {};
        try std.Io.Dir.renameAbsolute(tmp_path, path, self.io);
    }

    /// 读取并校验单个皮肤；不存在返回 ThemeNotFound。
    pub fn read(self: *const ThemeStore, id: []const u8) !ThemeDoc {
        if (!validId(id)) return error.InvalidThemeId;
        const dir = try self.themeDir(id);
        defer self.allocator.free(dir);
        const path = try std.fmt.allocPrint(self.allocator, "{s}/theme.json", .{dir});
        defer self.allocator.free(path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, path, self.allocator, .limited(max_theme_bytes)) catch |err| switch (err) {
            error.FileNotFound => return error.ThemeNotFound,
            else => return err,
        };
        defer self.allocator.free(bytes);
        const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, bytes, .{}) catch return error.InvalidTheme;
        defer parsed.deinit();
        const now = try nowIso(self.allocator, self.io);
        defer self.allocator.free(now);
        var doc = try parseDoc(self.allocator, parsed.value, now);
        if (!std.mem.eql(u8, doc.id, id)) {
            doc.deinit();
            return error.InvalidThemeId;
        }
        return doc;
    }

    /// 保存（新建或覆盖）一份皮肤：写归一化后的 theme.json，目录不存在则创建。
    pub fn save(self: *const ThemeStore, doc: *const ThemeDoc) !void {
        const dir = try self.themeDir(doc.id);
        defer self.allocator.free(dir);
        try std.Io.Dir.cwd().createDirPath(self.io, dir);
        const bytes = try docToJson(self.allocator, doc);
        defer self.allocator.free(bytes);
        const path = try std.fmt.allocPrint(self.allocator, "{s}/theme.json", .{dir});
        defer self.allocator.free(path);
        try self.writeAtomic(path, bytes);
    }

    /// 列出已安装皮肤摘要；目录内不合法或读取失败的皮肤跳过（详情页报错由单独诊断负责）。
    pub fn list(self: *const ThemeStore) !std.ArrayList(ThemeSummary) {
        var result: std.ArrayList(ThemeSummary) = .empty;
        errdefer {
            for (result.items) |*item| item.deinit();
            result.deinit(self.allocator);
        }
        const root = try self.themesRoot();
        defer self.allocator.free(root);
        var dir = std.Io.Dir.cwd().openDir(self.io, root, .{ .iterate = true }) catch |err| switch (err) {
            error.FileNotFound => return result,
            else => return err,
        };
        defer dir.close(self.io);
        var it = dir.iterate();
        while (try it.next(self.io)) |entry| {
            if (entry.kind != .directory) continue;
            if (!validId(entry.name)) continue;
            var doc = self.read(entry.name) catch continue;
            defer doc.deinit();
            try result.append(self.allocator, .{
                .allocator = self.allocator,
                .id = try self.allocator.dupe(u8, doc.id),
                .name = try self.allocator.dupe(u8, doc.name),
                .author = try self.allocator.dupe(u8, doc.author),
                .description = try self.allocator.dupe(u8, doc.description),
                .version = try self.allocator.dupe(u8, doc.version),
                .updated_at = try self.allocator.dupe(u8, doc.updated_at),
                .dark_adapted = doc.dark_json != null,
                .appearance = try self.allocator.dupe(u8, doc.appearance),
            });
        }
        return result;
    }

    /// 读取当前激活的皮肤 id；未激活或标记损坏时返回 null。
    pub fn activeId(self: *const ThemeStore) !?[]u8 {
        const path = try self.activePath();
        defer self.allocator.free(path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, path, self.allocator, .limited(4096)) catch |err| switch (err) {
            error.FileNotFound => return null,
            else => return err,
        };
        defer self.allocator.free(bytes);
        const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, bytes, .{}) catch return null;
        defer parsed.deinit();
        const id = stringOr(parsed.value, "id", "");
        if (!validId(id)) return null;
        return try self.allocator.dupe(u8, id);
    }

    /// 激活指定皮肤：写入激活标记；皮肤必须已安装且可读。
    pub fn activate(self: *const ThemeStore, id: []const u8) !void {
        var doc = self.read(id) catch |err| return err;
        doc.deinit();
        const path = try self.activePath();
        defer self.allocator.free(path);
        const bytes = try std.fmt.allocPrint(self.allocator, "{{\"id\":\"{s}\"}}", .{id});
        defer self.allocator.free(bytes);
        try self.writeAtomic(path, bytes);
    }

    /// 取消激活：删除标记文件（不存在视为成功）。
    pub fn deactivate(self: *const ThemeStore) !void {
        const path = try self.activePath();
        defer self.allocator.free(path);
        std.Io.Dir.cwd().deleteFile(self.io, path) catch |err| switch (err) {
            error.FileNotFound => {},
            else => return err,
        };
    }

    /// 删除皮肤目录；若删除的是当前激活皮肤则同时取消激活。
    pub fn remove(self: *const ThemeStore, id: []const u8) !void {
        if (!validId(id)) return error.InvalidThemeId;
        const dir = try self.themeDir(id);
        defer self.allocator.free(dir);
        if (!dirExists(self.io, dir)) return error.ThemeNotFound;
        try std.Io.Dir.cwd().deleteTree(self.io, dir);
        if (try self.activeId()) |active| {
            defer self.allocator.free(active);
            if (std.mem.eql(u8, active, id)) try self.deactivate();
        }
    }

    /// 从目录安装皮肤包：读取 theme.json 校验后复制到 themes/<id>，先写临时目录再原子改名。
    pub fn installDir(self: *const ThemeStore, source_dir: []const u8) !ThemeDoc {
        const manifest_path = try std.fmt.allocPrint(self.allocator, "{s}/theme.json", .{source_dir});
        defer self.allocator.free(manifest_path);
        const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, manifest_path, self.allocator, .limited(max_theme_bytes)) catch |err| switch (err) {
            error.FileNotFound => return error.InvalidTheme,
            else => return err,
        };
        defer self.allocator.free(bytes);
        const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, bytes, .{}) catch return error.InvalidTheme;
        defer parsed.deinit();
        const now = try nowIso(self.allocator, self.io);
        defer self.allocator.free(now);
        var doc = try parseDoc(self.allocator, parsed.value, now);
        errdefer doc.deinit();
        const target = try self.themeDir(doc.id);
        defer self.allocator.free(target);
        if (dirExists(self.io, target)) return error.ThemeExists;
        const root = try self.themesRoot();
        defer self.allocator.free(root);
        try std.Io.Dir.cwd().createDirPath(self.io, root);
        const stamp = std.Io.Timestamp.now(self.io, .real).toMilliseconds();
        const tmp_dir = try std.fmt.allocPrint(self.allocator, "{s}/.{s}.installing-{d}", .{ root, doc.id, stamp });
        defer self.allocator.free(tmp_dir);
        std.Io.Dir.cwd().deleteTree(self.io, tmp_dir) catch {};
        errdefer std.Io.Dir.cwd().deleteTree(self.io, tmp_dir) catch {};
        try std.Io.Dir.cwd().createDirPath(self.io, tmp_dir);
        var budget: usize = 0;
        try self.copyAssets(source_dir, tmp_dir, 0, &budget);
        const normalized = try docToJson(self.allocator, &doc);
        defer self.allocator.free(normalized);
        const tmp_theme = try std.fmt.allocPrint(self.allocator, "{s}/theme.json", .{tmp_dir});
        defer self.allocator.free(tmp_theme);
        try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = tmp_theme, .data = normalized });
        try std.Io.Dir.renameAbsolute(tmp_dir, target, self.io);
        return doc;
    }

    /// 递归复制皮肤包内的 assets/ 与 preview.png；跳过其他文件，限制总大小。
    fn copyAssets(self: *const ThemeStore, source_dir: []const u8, target_dir: []const u8, depth: usize, budget: *usize) !void {
        if (depth > 3) return;
        var dir = std.Io.Dir.cwd().openDir(self.io, source_dir, .{ .iterate = true }) catch return;
        defer dir.close(self.io);
        var it = dir.iterate();
        while (try it.next(self.io)) |entry| {
            if (entry.name.len == 0 or entry.name[0] == '.') continue;
            const src_path = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ source_dir, entry.name });
            defer self.allocator.free(src_path);
            const dst_path = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ target_dir, entry.name });
            defer self.allocator.free(dst_path);
            switch (entry.kind) {
                .directory => {
                    if (depth == 0 and !std.mem.eql(u8, entry.name, "assets")) continue;
                    try std.Io.Dir.cwd().createDirPath(self.io, dst_path);
                    try self.copyAssets(src_path, dst_path, depth + 1, budget);
                },
                .file => {
                    if (depth == 0 and !std.mem.eql(u8, entry.name, "preview.png")) continue;
                    const data = std.Io.Dir.cwd().readFileAlloc(self.io, src_path, self.allocator, .limited(max_asset_bytes)) catch continue;
                    defer self.allocator.free(data);
                    if (budget.* + data.len > max_asset_bytes * 8) return error.ThemeTooLarge;
                    budget.* += data.len;
                    try std.Io.Dir.cwd().writeFile(self.io, .{ .sub_path = dst_path, .data = data });
                },
                else => {},
            }
        }
    }

    /// 生成当前生效皮肤的 JSON（含解析成 data URL 的品牌资产）；未激活返回 {"theme":null}。
    pub fn currentJson(self: *const ThemeStore) ![]u8 {
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        const active = try self.activeId();
        defer if (active) |v| self.allocator.free(v);
        if (active) |id| {
            if (self.read(id)) |loaded| {
                var doc = loaded;
                defer doc.deinit();
                try jw.objectField("theme");
                try jw.beginObject();
                try jw.objectField("id");
                try jw.write(doc.id);
                try jw.objectField("name");
                try jw.write(doc.name);
                try jw.objectField("version");
                try jw.write(doc.version);
                try jw.objectField("tokens");
                try writeRaw(&jw, self.allocator, doc.tokens_json);
                try jw.objectField("darkAdapted");
                try jw.write(doc.dark_json != null);
                try jw.objectField("appearance");
                try jw.write(doc.appearance);
                if (doc.dark_json) |dark| {
                    try jw.objectField("dark");
                    try writeRaw(&jw, self.allocator, dark);
                }
                if (try self.resolvedAssets(&doc)) |assets| {
                    defer self.allocator.free(assets);
                    try jw.objectField("assets");
                    try writeRaw(&jw, self.allocator, assets);
                }
                try jw.endObject();
            } else |_| {
                // 激活的皮肤文件损坏：按未激活处理，宿主回到官方默认外观。
                try jw.objectField("theme");
                try jw.write(null);
            }
        } else {
            try jw.objectField("theme");
            try jw.write(null);
        }
        try jw.endObject();
        return buffer.toOwnedSlice();
    }

    /// 把皮肤声明的资产解析为 { 键: { dataUrl, mode } } 或 welcome / splashMotion 字段；缺失文件跳过。
    fn resolvedAssets(self: *const ThemeStore, doc: *const ThemeDoc) !?[]u8 {
        const raw = doc.assets_json orelse return null;
        const parsed = std.json.parseFromSlice(std.json.Value, self.allocator, raw, .{}) catch return null;
        defer parsed.deinit();
        if (parsed.value != .object) return null;
        const dir = try self.themeDir(doc.id);
        defer self.allocator.free(dir);
        var buffer = std.Io.Writer.Allocating.init(self.allocator);
        defer buffer.deinit();
        var jw: std.json.Stringify = .{ .writer = &buffer.writer };
        try jw.beginObject();
        var it = parsed.value.object.iterator();
        while (it.next()) |entry| {
            const key = entry.key_ptr.*;
            const raw_value = entry.value_ptr.*;
            if (std.mem.eql(u8, key, "welcome") or std.mem.eql(u8, key, "splashMotion") or std.mem.eql(u8, key, "splashDuration")) {
                try jw.objectField(key);
                try jw.write(raw_value);
                continue;
            }
            const file = stringOr(raw_value, "file", "");
            const mode = stringOr(raw_value, "mode", "raster");
            if (!validAssetPath(file)) continue;
            const path = try std.fmt.allocPrint(self.allocator, "{s}/{s}", .{ dir, file });
            defer self.allocator.free(path);
            const bytes = std.Io.Dir.cwd().readFileAlloc(self.io, path, self.allocator, .limited(max_asset_bytes)) catch continue;
            defer self.allocator.free(bytes);
            const mime = mimeOf(file) orelse continue;
            if (std.mem.eql(u8, mime, "image/svg+xml") and !safeSvg(bytes)) continue;
            const data_url = try encodeDataUrl(self.allocator, mime, bytes);
            defer self.allocator.free(data_url);
            const is_background = std.mem.eql(u8, key, "wallpaper") or std.mem.eql(u8, key, "wallpaperDark") or std.mem.eql(u8, key, "sidebarBackground")
                or std.mem.eql(u8, key, "welcomeBackground") or std.mem.eql(u8, key, "welcomeBackgroundDark");
            try jw.objectField(key);
            try jw.beginObject();
            try jw.objectField("dataUrl");
            try jw.write(data_url);
            if (is_background) {
                try jw.objectField("animation");
                try jw.write(stringOr(raw_value, "animation", "static"));
                try jw.objectField("opacity");
                try jw.write(numberOr(raw_value, "opacity", 1.0));
                try jw.objectField("blur");
                try jw.write(numberOr(raw_value, "blur", 0.0));
            } else {
                try jw.objectField("mode");
                try jw.write(mode);
                const splash_anim = stringOr(raw_value, "animation", "none");
                if (!std.mem.eql(u8, splash_anim, "none")) {
                    try jw.objectField("animation");
                    try jw.write(splash_anim);
                }
            }
            try jw.endObject();
        }
        try jw.endObject();
        return try buffer.toOwnedSlice();
    }
};

/// 目录是否存在。
fn dirExists(io: std.Io, path: []const u8) bool {
    var dir = std.Io.Dir.cwd().openDir(io, path, .{}) catch return false;
    dir.close(io);
    return true;
}

/// 按扩展名推断图片 MIME 类型；未知扩展名返回 null。
fn mimeOf(path: []const u8) ?[]const u8 {
    if (std.mem.endsWith(u8, path, ".svg")) return "image/svg+xml";
    if (std.mem.endsWith(u8, path, ".png")) return "image/png";
    if (std.mem.endsWith(u8, path, ".jpg") or std.mem.endsWith(u8, path, ".jpeg")) return "image/jpeg";
    if (std.mem.endsWith(u8, path, ".webp")) return "image/webp";
    return null;
}

/// 校验 SVG 资产安全：拒绝脚本、外部引用与事件属性（保守做法是整份拒绝而不是清洗）。
fn safeSvg(bytes: []const u8) bool {
    const forbidden = [_][]const u8{ "<script", "foreignobject", "javascript:", "onload=", "onerror=", "onclick=", "href=\"http", "href='http", "xlink:href=\"http", "xlink:href='http", "<iframe", "<image" };
    for (forbidden) |needle| {
        if (containsIgnoreCase(bytes, needle)) return false;
    }
    return true;
}

/// 把图片字节编码为 data URL。
fn encodeDataUrl(allocator: std.mem.Allocator, mime: []const u8, bytes: []const u8) ![]u8 {
    const encoder = std.base64.standard.Encoder;
    const encoded_len = encoder.calcSize(bytes.len);
    const prefix = try std.fmt.allocPrint(allocator, "data:{s};base64,", .{mime});
    defer allocator.free(prefix);
    const out = try allocator.alloc(u8, prefix.len + encoded_len);
    @memcpy(out[0..prefix.len], prefix);
    _ = encoder.encode(out[prefix.len..], bytes);
    return out;
}

/// 组装 `theme.spec` 响应：变量清单（含中文含义、分组、默认值与约束）与资产说明。
pub fn specJson(allocator: std.mem.Allocator) ![]u8 {
    var buffer = std.Io.Writer.Allocating.init(allocator);
    defer buffer.deinit();
    var jw: std.json.Stringify = .{ .writer = &buffer.writer };
    try jw.beginObject();
    try jw.objectField("schema");
    try jw.write(schema_name);
    try jw.objectField("tokens");
    try jw.beginArray();
    for (token_specs) |spec| {
        try jw.beginObject();
        try jw.objectField("key");
        try jw.write(spec.key);
        try jw.objectField("var");
        try jw.write(spec.css_var);
        try jw.objectField("group");
        try jw.write(spec.group);
        try jw.objectField("title");
        try jw.write(spec.title);
        try jw.objectField("description");
        try jw.write(spec.description);
        try jw.objectField("default");
        try jw.write(spec.default_light);
        try jw.objectField("defaultDark");
        try jw.write(spec.default_dark);
        try jw.endObject();
    }
    try jw.endArray();
    try jw.objectField("assets");
    try jw.beginObject();
    try jw.objectField("files");
    try jw.beginObject();
    try jw.objectField("logo");
    try jw.write("侧栏 logo（亮色），相对路径，建议 SVG 或 PNG");
    try jw.objectField("logoDark");
    try jw.write("侧栏 logo（暗色）");
    try jw.objectField("favicon");
    try jw.write("窗口图标");
    try jw.objectField("welcomeBrand");
    try jw.write("欢迎页品牌图 { file, mode }，mode 取 vector 或 raster");
    try jw.objectField("welcomeTagline");
    try jw.write("欢迎页标语图 { file, mode }");
    try jw.objectField("splash");
    try jw.write("启动页主图 { file, mode, animation }，animation 取 none/zoom/sway");
    try jw.objectField("wallpaper");
    try jw.write("大屏背景图 { file, animation, opacity, blur }，animation 取 static/drift/breathe/pan");
    try jw.objectField("wallpaperDark");
    try jw.write("暗色模式的大屏背景图，字段同 wallpaper；不填则暗色沿用 wallpaper");
    try jw.objectField("sidebarBackground");
    try jw.write("侧栏背景图 { file, opacity, blur }");
    try jw.objectField("composerLeft");
    try jw.write("输入框左侧挂件图 { file, mode }，贴主区左下角、不挡点击");
    try jw.objectField("composerRight");
    try jw.write("输入框右侧挂件图 { file, mode }，贴主区右下角、不挡点击");
    try jw.objectField("composerTop");
    try jw.write("输入框上方装饰带 { file, mode }，居中显示在输入框上方");
    try jw.endObject();
    try jw.objectField("splashMotion");
    try jw.write("启动动画档位：standard / fast / off");
    try jw.objectField("splashDuration");
    try jw.write("启动页停留毫秒数 800–10000，适合自带动画的 SVG 启动图");
    try jw.objectField("welcomeBackground");
    try jw.write("新对话欢迎页专用背景图 { file, animation, opacity, blur }，字段同 wallpaper");
    try jw.objectField("welcome");
    try jw.write("欢迎语 { title, subtitle }，各不超过 200 字");
    try jw.endObject();
    try jw.objectField("bounds");
    try jw.beginObject();
    try jw.objectField("maxTokens");
    try jw.write(max_tokens);
    try jw.objectField("maxValueLength");
    try jw.write(max_value_len);
    try jw.objectField("maxAssetBytes");
    try jw.write(max_asset_bytes);
    try jw.objectField("css");
    try jw.write("预留字段，第一版只存储不执行");
    try jw.objectField("appearance");
    try jw.write("皮肤外观模式：auto（跟随系统，缺 dark 调色板时视为 light）/ light（仅亮色）/ dark（仅暗色）");
    try jw.objectField("forbidden");
    try jw.write("禁止 JS、DOM 结构改造、布局重排、通用界面文案与远程资源");
    try jw.endObject();
    try jw.endObject();
    return buffer.toOwnedSlice();
}

test "皮肤：变量规格校验与归一化" {
    const allocator = std.testing.allocator;
    try std.testing.expect(findToken("bg") != null);
    try std.testing.expect(findToken("syntax-keyword") != null);
    try std.testing.expect(findToken("not-a-token") == null);
    try std.testing.expect(validValue("#112233"));
    try std.testing.expect(validValue("rgba(10, 20, 30, .5)"));
    try std.testing.expect(!validValue("red} body{display:none"));
    try std.testing.expect(!validValue("url(https://example.com/a.png)"));
    try std.testing.expect(!validValue("javascript:alert(1)"));
    try std.testing.expect(validId("forest-night"));
    try std.testing.expect(!validId("../escape"));
    try std.testing.expect(!validId("Forest"));

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"schema":"freehand-theme/1","id":"forest","name":"森林","tokens":{"bg":"#0b1a12","violet":"#4fd18b"},"assets":{"logo":"assets/logo.svg","welcome":{"title":"你好"}}}
    , .{});
    defer parsed.deinit();
    var doc = try parseDoc(allocator, parsed.value, "2027-01-01T00:00:00.000Z");
    defer doc.deinit();
    try std.testing.expectEqualStrings("forest", doc.id);
    try std.testing.expect(std.mem.indexOf(u8, doc.tokens_json, "#0b1a12") != null);
    try std.testing.expect(doc.dark_json == null);

    // 外观模式：只有亮色调色板 → 推导为 light 接管；有 dark 调色板默认 auto。
    const light_only = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"id":"lightonly","name":"仅亮","tokens":{"bg":"#f4f0e6"}}
    , .{});
    defer light_only.deinit();
    var light_doc = try parseDoc(allocator, light_only.value, "now");
    defer light_doc.deinit();
    try std.testing.expectEqualStrings("light", light_doc.appearance);
    const forced_dark = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"id":"darkonly","name":"仅暗","appearance":"dark","tokens":{"bg":"#101010"}}
    , .{});
    defer forced_dark.deinit();
    var dark_doc = try parseDoc(allocator, forced_dark.value, "now");
    defer dark_doc.deinit();
    try std.testing.expectEqualStrings("dark", dark_doc.appearance);
    const bad_appearance = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"id":"x","name":"坏","appearance":"sepia","tokens":{"bg":"#fff"}}
    , .{});
    defer bad_appearance.deinit();
    try std.testing.expectError(error.InvalidAppearance, parseDoc(allocator, bad_appearance.value, "now"));

    // 背景类资产：内置动画枚举与透明度/模糊范围。
    const bg = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"id":"bg","name":"背景","tokens":{"bg":"#101010"},"assets":{"wallpaper":{"file":"assets/bg.png","animation":"drift","opacity":0.6,"blur":2},"sidebarBackground":{"file":"assets/side.png","opacity":0.8}}}
    , .{});
    defer bg.deinit();
    var bg_doc = try parseDoc(allocator, bg.value, "now");
    defer bg_doc.deinit();
    try std.testing.expect(std.mem.indexOf(u8, bg_doc.assets_json.?, "\"animation\":\"drift\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, bg_doc.assets_json.?, "sidebarBackground") != null);
    const bad_bg = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"id":"bg","name":"坏背景","tokens":{"bg":"#101010"},"assets":{"wallpaper":{"file":"assets/bg.png","animation":"spin"}}}
    , .{});
    defer bad_bg.deinit();
    try std.testing.expectError(error.InvalidAssets, parseDoc(allocator, bad_bg.value, "now"));

    // 未知变量被拒绝。
    const bad = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"id":"x","name":"坏","tokens":{"body-display":"none"}}
    , .{});
    defer bad.deinit();
    try std.testing.expectError(error.InvalidToken, parseDoc(allocator, bad.value, "now"));
}

test "皮肤：保存、列表、激活、安装目录与删除" {
    const allocator = std.testing.allocator;
    const home = test_tmp ++ "/fh_theme_test_home";
    std.Io.Dir.cwd().deleteTree(std.testing.io, home) catch {};
    defer std.Io.Dir.cwd().deleteTree(std.testing.io, home) catch {};
    const store = ThemeStore.init(allocator, std.testing.io, home);

    const parsed = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"id":"forest","name":"森林","author":"titor","tokens":{"bg":"#0b1a12","ink":"#e7f5ec"},"dark":{"bg":"#08120d"}}
    , .{});
    defer parsed.deinit();
    var doc = try parseDoc(allocator, parsed.value, "2027-01-01T00:00:00.000Z");
    defer doc.deinit();
    try store.save(&doc);

    var items = try store.list();
    defer {
        for (items.items) |*item| item.deinit();
        items.deinit(allocator);
    }
    try std.testing.expectEqual(@as(usize, 1), items.items.len);
    try std.testing.expectEqualStrings("森林", items.items[0].name);
    try std.testing.expect(items.items[0].dark_adapted);

    try store.activate("forest");
    const current = try store.currentJson();
    defer allocator.free(current);
    try std.testing.expect(std.mem.indexOf(u8, current, "\"id\":\"forest\"") != null);
    try std.testing.expect(std.mem.indexOf(u8, current, "\"tokens\":{\"bg\":\"#0b1a12\"") != null);

    // splashDuration 作为数值资产必须原样透传给渲染层（否则启动层按默认时长提前关闭）。
    const with_splash = try std.json.parseFromSlice(std.json.Value, allocator,
        \\{"id":"splashy","name":"启动","tokens":{"bg":"#101010"},"assets":{"splash":{"file":"assets/s.png","mode":"raster","animation":"none"},"splashDuration":6500}}
    , .{});
    defer with_splash.deinit();
    var splash_doc = try parseDoc(allocator, with_splash.value, "now");
    defer splash_doc.deinit();
    try store.save(&splash_doc);
    try store.activate("splashy");
    const splash_current = try store.currentJson();
    defer allocator.free(splash_current);
    try std.testing.expect(std.mem.indexOf(u8, splash_current, "\"splashDuration\":6500") != null);
    try store.activate("forest");

    // 从目录安装：写入源目录后安装应复制到 themes/ 并可读取。
    const src = test_tmp ++ "/fh_theme_test_src";
    std.Io.Dir.cwd().deleteTree(std.testing.io, src) catch {};
    defer std.Io.Dir.cwd().deleteTree(std.testing.io, src) catch {};
    try std.Io.Dir.cwd().createDirPath(std.testing.io, src ++ "/assets");
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = src ++ "/theme.json", .data =
        \\{"id":"ocean","name":"海洋","tokens":{"bg":"#0a1a2a"},"assets":{"logo":"assets/logo.svg","welcome":{"title":"你好海洋"}}}
    });
    try std.Io.Dir.cwd().writeFile(std.testing.io, .{ .sub_path = src ++ "/assets/logo.svg", .data = "<svg xmlns=\"http://www.w3.org/2000/svg\"><circle cx=\"4\" cy=\"4\" r=\"4\"/></svg>" });
    var installed = try store.installDir(src);
    defer installed.deinit();
    try std.testing.expectEqualStrings("ocean", installed.id);
    try std.testing.expectError(error.ThemeExists, store.installDir(src));

    // 不安全的 SVG 资产不被解析进当前皮肤。
    try store.activate("ocean");
    const ocean_current = try store.currentJson();
    defer allocator.free(ocean_current);
    try std.testing.expect(std.mem.indexOf(u8, ocean_current, "data:image/svg+xml;base64,") != null);
    try std.testing.expect(std.mem.indexOf(u8, ocean_current, "你好海洋") != null);

    // 删除当前激活皮肤时一并取消激活。
    try store.remove("ocean");
    try std.testing.expect((try store.activeId()) == null);
    const after = try store.currentJson();
    defer allocator.free(after);
    try std.testing.expect(std.mem.indexOf(u8, after, "\"theme\":null") != null);
}
