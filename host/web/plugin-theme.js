// FreeHand-Plugin-Running 皮肤渲染层适配（ui.theme）：读取皮肤管理器发布的当前皮肤，
// 用 adoptedStyleSheets 覆盖壳的 CSS 变量（特异性高于官方暗色覆盖块），并替换 logo、favicon、
// 欢迎页与启动页的品牌资产。没有皮肤、管理插件停用或无权限时一律回到官方默认外观。
// 由 FreeHand index.html 与 plugins.js 通过 [freehand-plugins hook] 加载；见 FreeHand-Plugin-Running/docs/UPSTREAM.md。
(() => {
  "use strict";
  // 皮肤协议名与壳上的皮肤标记属性（不占用官方 data-theme，避免与亮/暗模式冲突）。
  const PROTOCOL = "freehand-theme/1";
  const THEME_CAPABILITY = "ui.theme";
  const SKIN_ATTR = "data-skin";
  // 适配层状态：当前皮肤、已解析的资产（data URL）与注入的样式表。
  let sheet = null;
  let active = null;          // 当前皮肤完整对象（null 表示无皮肤，使用官方默认外观）
  let assets = {};            // 当前皮肤的品牌资产（已解析为 { dataUrl, mode } / welcome / splashMotion）
  let refreshSeq = 0;         // 刷新序号：异步返回时丢弃过期结果
  let decorTimer = null;      // 装饰带对齐定时器（欢迎页/对话页切换时布局位移无 resize 事件）
  let splashPlayed = false;   // 启动层是否已播放（明暗切换重绘时不重播）
  const SNAPSHOT_KEY = "freehand.theme.snapshot.v1";   // 启动快照：同步水合，避免欢迎页先跑官方笔迹动画再被皮肤替换

  // 启动时先同步读取上次生效的皮肤快照：这样欢迎页第一次渲染就能拿到皮肤资产，
  // 官方笔迹动画因 skipsWelcomeMotion 为真而被跳过；异步 refresh() 返回后再校正/回退。
  {
    let cached = null;
    try { cached = window.freehand?.plugins?.themeSnapshot?.() ?? null; } catch { cached = null; }
    if (!cached) { try { cached = JSON.parse(localStorage.getItem(SNAPSHOT_KEY) || "null"); } catch { cached = null; } }
    if (cached?.theme?.id && cached.assets) { active = cached.theme; assets = cached.assets; }
  }

  // 快照里有皮肤启动图（或皮肤要求关闭启动动效）时，抢在官方 splash.js 之前置位它的“已播放”标记，
  // 让官方笔迹启动动画完全不启动，由皮肤自己的启动层接管（避免官方启动帧一闪而过）。
  const skipOfficialSplash = Boolean(assets.splash?.dataUrl) || assets.splashMotion === "off";
  if (skipOfficialSplash) {
    try { sessionStorage.setItem("freehand.splashed", "1"); } catch { /* 存储不可用时官方启动照旧 */ }
  }

  // 内置背景与启动动画关键帧：只提供预设，不接受皮肤自带 CSS（保持边界与安全）。
  const LAYER_CSS = `
#skin-wallpaper, #skin-composer-decor { position: fixed; inset: 0 0 0 var(--sidebar-width, 264px); pointer-events: none; z-index: 0; overflow: hidden; }
#skin-wallpaper { transform: translate3d(calc(var(--skin-px, 0) * 12px), calc(var(--skin-py, 0) * 8px), 0) scale(1.03); transition: transform .5s cubic-bezier(.2, .7, .2, 1); }
body:has(#app.noside) #skin-wallpaper, body:has(#app.noside) #skin-composer-decor { left: 0; }
#skin-composer-decor img { position: absolute; display: block; }
#skin-composer-decor .cd-left { left: 18px; bottom: 14px; max-height: 126px; width: auto; }
#skin-composer-decor .cd-right { right: 18px; bottom: 14px; max-height: 126px; width: auto; }
#skin-composer-decor .cd-top { left: 50%; transform: translateX(-50%); bottom: var(--skin-cd-top, 152px); width: min(72%, 720px); height: auto; opacity: .9; }
#skin-wallpaper img { width: 100%; height: 100%; object-fit: cover; object-position: left center; display: block; will-change: transform; }
#skin-wallpaper img.drift { animation: skin-drift 70s ease-in-out infinite alternate; }
#skin-wallpaper img.breathe { animation: skin-breathe 24s ease-in-out infinite alternate; }
#skin-wallpaper img.pan { animation: skin-pan 60s ease-in-out infinite alternate; }
@keyframes skin-drift { from { transform: scale(1.12) translate3d(-1.5%, -1%, 0); } to { transform: scale(1.18) translate3d(1.5%, 1%, 0); } }
@keyframes skin-breathe { from { transform: scale(1.02); } to { transform: scale(1.08); } }
@keyframes skin-pan { from { transform: scale(1.1) translate3d(-2.5%, 0, 0); } to { transform: scale(1.1) translate3d(2.5%, 0, 0); } }
#skin-wallpaper ~ #app main, #skin-wallpaper ~ #app #dock { background: transparent; }
#skin-wallpaper ~ #app #dock::before { display: none; }
#side.skin-side { background-size: cover; background-position: center; background-repeat: no-repeat; }
#splash img { width: min(56vw, 600px); height: auto; display: block; }
#splash img.skin-splash-zoom { animation: skin-splash-zoom var(--skin-splash-ms, 2600ms) ease-in-out both; }
#splash img.skin-splash-sway { animation: skin-splash-sway var(--skin-splash-ms, 2800ms) ease-in-out both; }
@keyframes skin-splash-zoom { 0% { opacity: 0; transform: scale(.9); } 18% { opacity: 1; } 72% { opacity: 1; transform: scale(1.03); } 100% { opacity: 0; transform: scale(1.06); } }
@keyframes skin-splash-sway { 0% { opacity: 0; transform: translateY(10px) rotate(-2.5deg); } 16% { opacity: 1; } 50% { transform: translateY(-2px) rotate(2.5deg); } 84% { opacity: 1; } 100% { opacity: 0; transform: translateY(4px) rotate(-1deg); } }
@media (prefers-reduced-motion: reduce) {
  #skin-wallpaper { transform: none !important; transition: none !important; }
  #skin-wallpaper img { animation: none !important; }
  #splash img { animation-duration: 1ms !important; }
}`;

  // 构造皮肤样式表文本：亮色覆盖 + 暗色覆盖（选择器特异性 0,3,0 压过官方暗色块）+ 背景层与启动动画预设。
  function buildCss(theme) {
    const decls = (tokens) => Object.entries(tokens || {})
      .filter(([key, value]) => /^[a-z0-9-]+$/.test(key) && typeof value === "string" && !/[;{}<>]/.test(value))
      .map(([key, value]) => `--${key}: ${value};`)
      .join(" ");
    // 外观模式：light/dark 由皮肤接管（强制 color-scheme，并用对应调色板），auto 跟随系统明暗。
    const appearance = ["light", "dark"].includes(theme.appearance)
      ? theme.appearance
      : (theme.dark && typeof theme.dark === "object" ? "auto" : "light");
    const scheme = appearance === "auto" ? "" : ` color-scheme: ${appearance};`;
    const base = `:root[${SKIN_ATTR}] { ${decls(theme.tokens)}${scheme} }`;
    const dark = appearance === "auto" && theme.dark && typeof theme.dark === "object"
      ? `
@media (prefers-color-scheme: dark) { :root[${SKIN_ATTR}]:not([data-theme="light"]) { ${decls(theme.dark)} } }
:root[${SKIN_ATTR}][data-theme="dark"] { ${decls(theme.dark)} }`
      : "";
    // 欢迎页切换：欢迎页出现时显示 welcomeBackground，其余显示 wallpaper。
    const hasWelcomeBg = Boolean(assets.welcomeBackground?.dataUrl || assets.welcomeBackgroundDark?.dataUrl);
    const welcomeToggles = hasWelcomeBg ? `
#skin-wallpaper img.wp-welcome { display: none; }
body:has(#log > .welcome) #skin-wallpaper img.wp-main { display: none; }
body:has(#log > .welcome) #skin-wallpaper img.wp-welcome { display: block; }` : "";
    const side = assets.sidebarBackground;
    const sidePct = Math.round((1 - clamp(side?.opacity, 0, 1, 1)) * 100);
    const sideCss = side?.dataUrl
      ? `
#side { background-image: linear-gradient(color-mix(in srgb, var(--side) ${sidePct}%, transparent), color-mix(in srgb, var(--side) ${sidePct}%, transparent)), url("${side.dataUrl}"); background-size: cover; background-position: center; }`
      : "";
    return `${base}${dark}${LAYER_CSS}${sideCss}${welcomeToggles}`;
  }

  // 把数值限制在区间内，非法值取 fallback。
  function clamp(value, min, max, fallback) {
    const n = Number(value);
    if (!Number.isFinite(n)) return fallback;
    return Math.min(max, Math.max(min, n));
  }

  // 当前是否为暗色：皮肤声明 dark/light 直接决定；auto 时跟随应用 data-theme 或系统偏好。
  function darkNow() {
    const appearance = active?.appearance;
    if (appearance === "dark") return true;
    if (appearance === "light") return false;
    const theme = document.documentElement.dataset ? document.documentElement.dataset.theme : null;
    if (theme === "dark") return true;
    if (theme === "light") return false;
    return typeof matchMedia === "function" && matchMedia("(prefers-color-scheme: dark)").matches;
  }

  // 取当前应使用的资产：暗色时优先 <key>Dark 变体，没有就回退亮色资产。
  function pick(key) {
    if (darkNow() && assets[`${key}Dark`]?.dataUrl) return assets[`${key}Dark`];
    return assets[key];
  }

  // 壁纸层：最底层的固定图层（放在 #app 之下），用 <img> 承载以支持自带动画的 SVG；
  // 按当前明暗选 wallpaper / wallpaperDark，欢迎页用 welcomeBackground（同样支持 Dark 变体）。
  function applyWallpaper() {
    const existing = document.getElementById("skin-wallpaper");
    const main = pick("wallpaper");
    const welcome = pick("welcomeBackground");
    if (!main?.dataUrl && !welcome?.dataUrl) {
      existing?.remove();
      return;
    }
    const layer = existing || document.createElement("div");
    layer.id = "skin-wallpaper";
    layer.setAttribute("aria-hidden", "true");
    layer.replaceChildren();
    const add = (asset, cls) => {
      if (!asset?.dataUrl) return;
      const img = document.createElement("img");
      img.src = asset.dataUrl;
      img.alt = "";
      const motion = ["drift", "breathe", "pan"].includes(asset.animation) ? asset.animation : "";
      img.className = `${cls} ${motion}`.trim();
      img.style.opacity = String(clamp(asset.opacity, 0, 1, 1));
      const blur = clamp(asset.blur, 0, 24, 0);
      if (blur) img.style.filter = `blur(${blur}px)`;
      layer.append(img);
    };
    add(main, "wp-main");
    add(welcome, "wp-welcome");
    if (!existing) document.body.prepend(layer);
  }

  // 输入框挂件层：左/右挂件与框上装饰带，放在最底层并 pointer-events:none，不遮挡输入与按钮。
  function applyComposerDecor() {
    const existing = document.getElementById("skin-composer-decor");
    const slots = [["composerLeft", "cd-left"], ["composerRight", "cd-right"], ["composerTop", "cd-top"]];
    const present = slots.filter(([key]) => pick(key)?.dataUrl);
    if (!present.length) {
      existing?.remove();
      if (decorTimer) { clearInterval(decorTimer); decorTimer = null; }
      return;
    }
    const layer = existing || document.createElement("div");
    layer.id = "skin-composer-decor";
    layer.setAttribute("aria-hidden", "true");
    layer.replaceChildren();
    for (const [key, cls] of present) {
      const img = document.createElement("img");
      img.src = pick(key).dataUrl;
      img.alt = "";
      img.className = cls;
      layer.append(img);
    }
    if (!existing) document.body.append(layer);
    layoutComposerDecor();
    if (!decorTimer && present.some(([key]) => key === "composerTop")) {
      decorTimer = setInterval(layoutComposerDecor, 400);
    }
  }

  // 把输入框上方的装饰带对齐到输入区上沿（#dock 顶边之上 6px）；欢迎页与对话页布局不同，随尺寸变化重算。
  function layoutComposerDecor() {
    const layer = document.getElementById("skin-composer-decor");
    const band = layer?.querySelector(".cd-top");
    const dock = document.getElementById("dock");
    if (!band || !dock) return;
    const rect = dock.getBoundingClientRect();
    const bottom = Math.max(0, Math.round(window.innerHeight - rect.top + 6));
    layer.style.setProperty("--skin-cd-top", `${bottom}px`);
  }
  if (typeof window !== "undefined" && typeof window.addEventListener === "function") {
    window.addEventListener("resize", layoutComposerDecor);
    if (typeof ResizeObserver === "function" && typeof document !== "undefined") {
      const observer = new ResizeObserver(() => layoutComposerDecor());
      const startObserve = () => { const dock = document.getElementById("dock"); if (dock) observer.observe(dock); };
      if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", startObserve);
      else startObserve();
    }
  }

  // 用一张构造样式表承载皮肤变量与内置动画；CSP 禁止内联 style，走 adoptedStyleSheets。
  function adopt(css) {
    if (typeof CSSStyleSheet === "undefined") return;
    if (!sheet) sheet = new CSSStyleSheet();
    if (sheet.replaceSync) sheet.replaceSync(css);
    else sheet.replace(css);
    document.adoptedStyleSheets = [...document.adoptedStyleSheets.filter((item) => item !== sheet), sheet];
  }

  // 卸载皮肤样式表并清掉皮肤标记。
  function clearSheet() {
    if (sheet) document.adoptedStyleSheets = document.adoptedStyleSheets.filter((item) => item !== sheet);
    document.documentElement.removeAttribute(SKIN_ATTR);
  }

  // 替换或恢复侧栏 logo 与窗口图标（官方资源为 logo-on-light.svg / logo-on-dark.svg / favicon.svg）。
  function applyBrand() {
    const logo = pick("logo")?.dataUrl || "";
    for (const img of document.querySelectorAll(".brand .logo img")) {
      if (img.classList.contains("on-light") || img.classList.contains("on-dark")) img.src = logo || (img.classList.contains("on-light") ? "logo-on-light.svg" : "logo-on-dark.svg");
    }
    const favicon = pick("favicon")?.dataUrl || "";
    for (const link of document.querySelectorAll('link[rel="icon"]')) link.href = favicon || "favicon.svg";
  }

  // 在启动层里放入皮肤启动图并按 splashDuration / animation 定时移除（幂等：同一节点只铺一次）。
  function showSplashImage(overlay, art) {
    const motion = assets.splashMotion;
    const animation = ["zoom", "sway"].includes(art.animation) ? art.animation : "none";
    const fast = motion === "fast";
    const custom = Number(assets.splashDuration);
    const fallback = animation === "none" ? (fast ? 800 : 1400)
      : animation === "sway" ? (fast ? 1500 : 2800) : (fast ? 1300 : 2600);
    const elapsed = custom >= 800 ? Math.min(10000, custom) : fallback;
    const img = document.createElement("img");
    img.src = art.dataUrl;
    img.alt = "";
    if (animation !== "none") {
      img.className = `skin-splash-${animation}`;
      img.style.setProperty("--skin-splash-ms", `${elapsed}ms`);
    }
    overlay.replaceChildren(img);
    const reduced = typeof matchMedia === "function" && matchMedia("(prefers-reduced-motion: reduce)").matches;
    setTimeout(() => {
      overlay.remove();
      document.documentElement.classList.remove("splashing");
      applyBrand();   // 启动层移除后侧栏 logo 已是皮肤图
    }, reduced ? Math.min(elapsed, 600) : elapsed + 150);
  }

  // 启动页：动效关闭时立即撤掉官方启动层；皮肤给出启动图时由皮肤启动层接管。
  // 启动图可以是自带动画的 SVG（内嵌 SMIL，像短视频一样播放），停留时长用 splashDuration 指定。
  function applySplash() {
    if (splashPlayed) return;
    const motion = assets.splashMotion;
    const art = pick("splash");
    if (motion === "off") {
      document.getElementById("splash")?.remove();
      document.documentElement.classList.remove("splashing");
      return;
    }
    if (!art?.dataUrl) return;
    let overlay = document.getElementById("splash");
    // 已由启动快照提前铺好（或正在播放）：不重播、不重建。
    if (overlay && overlay.dataset.skinSplash === "1") return;
    if (overlay) {
      // 官方 splash.js 的动画结束会移除它自己创建的节点；换成新节点与官方生命周期解耦。
      const own = overlay.cloneNode(false);
      overlay.replaceWith(own);
      overlay = own;
    } else {
      overlay = document.createElement("div");
      overlay.id = "splash";
      document.body.prepend(overlay);
    }
    overlay.dataset.skinSplash = "1";
    overlay.setAttribute("aria-hidden", "true");
    document.documentElement.classList.add("splashing");
    splashPlayed = true;
    showSplashImage(overlay, art);
  }

  // 启动快照提前铺层：body 一出现就挂上皮肤启动层（在应用首帧之前），避免任何官方启动画面闪现。
  function mountEarlySplash() {
    if (!assets.splash?.dataUrl || assets.splashMotion === "off") return true;
    if (!document.body) return false;
    const existing = document.getElementById("splash");
    if (existing?.dataset?.skinSplash === "1") return true;
    const overlay = document.createElement("div");
    overlay.id = "splash";
    overlay.dataset.skinSplash = "1";
    overlay.setAttribute("aria-hidden", "true");
    document.body.prepend(overlay);
    document.documentElement.classList.add("splashing");
    splashPlayed = true;
    showSplashImage(overlay, assets.splash);
    return true;
  }
  if (typeof document !== "undefined" && assets.splash?.dataUrl) {
    if (!mountEarlySplash()) {
      const early = setInterval(() => { if (mountEarlySplash()) clearInterval(early); }, 0);
    }
  }

  // 欢迎页装饰：把品牌图、标签图与欢迎语换成皮肤声明的资产（只改外观，不改结构）。
  function decorateWelcome(box) {
    if (!box || typeof box.querySelectorAll !== "function") return;
    const brand = pick("welcomeBrand")?.dataUrl;
    const tagline = pick("welcomeTagline")?.dataUrl;
    const welcome = assets.welcome;
    if (brand) for (const img of box.querySelectorAll(".welcome-brand img")) img.src = brand;
    if (tagline) for (const img of box.querySelectorAll(".welcome-tagline img")) img.src = tagline;
    if (welcome?.title) {
      const holder = box.querySelector(".welcome-tagline");
      if (holder && !tagline) {
        holder.replaceChildren(document.createTextNode(welcome.title));
        holder.classList.remove("welcome-tagline");
        if (welcome.subtitle) {
          const sub = document.createElement("p");
          sub.className = "welcome-subtitle";
          sub.textContent = welcome.subtitle;
          holder.after(sub);
        }
      }
    }
  }

  // 动画取图入口：皮肤给出 vector 资产时让官方笔迹动画使用皮肤 SVG（data URL 可直接 fetch）。
  function assetSrc(key) {
    const map = { splash: "splash", brand: "welcomeBrand", tagline: "welcomeTagline" };
    const item = pick(map[key] || key);
    if (!item?.dataUrl || item.mode !== "vector") return undefined;
    return item.dataUrl;
  }

  // 皮肤是否接管了欢迎页品牌图：接管后关闭官方笔迹动画（位图无法描边）。
  function skipsWelcomeMotion() {
    return Boolean(assets.welcomeBrand?.dataUrl || assets.welcomeBrandDark?.dataUrl || assets.welcomeTagline?.dataUrl || assets.welcomeTaglineDark?.dataUrl);
  }

  // 应用一份皮肤（theme 为 null 时回到官方默认外观）。
  function apply(payload) {
    const theme = payload?.theme || null;
    active = theme;
    assets = theme ? (theme.assets || {}) : {};
    // 记录快照供下次启动同步水合；取消皮肤时清除。
    try {
      if (theme) localStorage.setItem(SNAPSHOT_KEY, JSON.stringify({ theme, assets }));
      else localStorage.removeItem(SNAPSHOT_KEY);
    } catch { /* 存储不可用时不影响皮肤生效 */ }
    try { window.freehand?.plugins?.setThemeSnapshot?.(theme ? { theme, assets } : null); } catch { /* 主进程快照失败不影响皮肤 */ }
    if (!theme) {
      clearSheet();
      applyBrand();
      applyWallpaper();
      applyComposerDecor();
      return;
    }
    adopt(buildCss(theme));
    document.documentElement.setAttribute(SKIN_ATTR, String(theme.id || "skin"));
    applyBrand();
    applyWallpaper();
    applyComposerDecor();
    applySplash();
    // 皮肤接管了欢迎页图形时，官方笔迹动画会描官方图，这里关闭它以免画错。
    if (skipsWelcomeMotion() && typeof window.freehandWelcomeMotion === "function") window.freehandWelcomeMotion = null;
    decorateWelcome(document.querySelector(".welcome"));
  }

  // 从插件列表找到启用且允许 ui.theme 的皮肤管理器，读取当前皮肤并应用。
  async function refresh() {
    const seq = ++refreshSeq;
    const bridge = window.freehand?.plugins;
    if (!bridge?.list || !bridge?.call) return "error";
    try {
      const listed = await bridge.list();
      if (!listed?.ok) { if (seq === refreshSeq) apply(null); return "error"; }
      const records = Array.isArray(listed.result) ? listed.result : [];
      const manager = records.find((record) => {
        if (!record?.enabled || record.host_protocol !== PROTOCOL) return false;
        const permission = (record.permissions || []).find((item) => item?.name === THEME_CAPABILITY);
        return permission?.mode === "allow";
      });
      if (!manager) {
        if (seq === refreshSeq) apply(null);
        return "absent";
      }
      const reply = await bridge.call(manager.id, "theme.current", {});
      if (seq !== refreshSeq) return "stale";
      if (!reply?.ok) return "error";
      apply(reply.result);
      return "applied";
    } catch {
      if (seq === refreshSeq) apply(null);
      return "error";
    }
  }

  // 明暗变化时重绘：皮肤 auto 模式下跟随系统偏好或应用 data-theme 切换亮/暗资产与调色板。
  let schemeBound = false;
  function bindSchemeWatch() {
    if (schemeBound || typeof document === "undefined") return;
    schemeBound = true;
    if (typeof matchMedia === "function") {
      const media = matchMedia("(prefers-color-scheme: dark)");
      if (media && typeof media.addEventListener === "function") media.addEventListener("change", () => { if (active) apply({ theme: active }); });
    }
    if (typeof MutationObserver === "function" && document.documentElement) {
      new MutationObserver(() => { if (active) apply({ theme: active }); }).observe(document.documentElement, { attributes: true, attributeFilter: ["data-theme"] });
    }
  }
  bindSchemeWatch();

  // 轻量 2.5D 视差：鼠标位置驱动壁纸层微小平移（不引入 3D 引擎；减少动态效果时不生效）。
  let parallaxBound = false;
  let parallaxFrame = 0;
  let parallaxTarget = null;
  function bindParallax() {
    if (parallaxBound || typeof window === "undefined" || typeof window.addEventListener !== "function") return;
    parallaxBound = true;
    window.addEventListener("pointermove", (event) => {
      parallaxTarget = event;
      if (parallaxFrame) return;
      parallaxFrame = requestAnimationFrame(() => {
        parallaxFrame = 0;
        const layer = document.getElementById("skin-wallpaper");
        const event2 = parallaxTarget;
        if (!layer || !event2) return;
        const w = window.innerWidth || 1;
        const h = window.innerHeight || 1;
        layer.style.setProperty("--skin-px", ((event2.clientX / w - 0.5) * -1).toFixed(3));
        layer.style.setProperty("--skin-py", ((event2.clientY / h - 0.5) * -1).toFixed(3));
      });
    });
    window.addEventListener("pointerleave", () => {
      const layer = document.getElementById("skin-wallpaper");
      if (layer) { layer.style.setProperty("--skin-px", "0"); layer.style.setProperty("--skin-py", "0"); }
    });
  }
  bindParallax();

  // 页面启动时自动应用当前皮肤（不依赖先打开设置页）；sidecar 尚未就绪时按退避重试，最多 5 次。
  async function bootRefresh(attempt = 0) {
    const status = await refresh();
    if (status === "error" && attempt < 5) setTimeout(() => { void bootRefresh(attempt + 1); }, 500 * (attempt + 1));
  }
  const boot = () => { void bootRefresh(); };
  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", boot);
  else setTimeout(boot, 0);

  // 对外暴露：适配层内部使用的方法与官方文件哨兵钩子。
  window.FreeHandTheme = {
    refresh,
    apply,
    assetSrc,
    skipsWelcomeMotion,
    decorateWelcome,
    current: () => active,
    assets: () => ({ ...assets }),
  };
})();
