// 皮肤渲染层适配：注入变量覆盖样式表（含暗色特异性）、设置皮肤标记、无皮肤时完整回退。
const { test, expect } = require("bun:test");
const { pathToFileURL } = require("node:url");
const path = require("node:path");

/// 构造最小 DOM 桩：只覆盖 plugin-theme.js 用到的节点操作。
function stubDom() {
  const attrs = new Map();
  const sheetList = [];
  const root = {
    setAttribute: (name, value) => attrs.set(name, value),
    removeAttribute: (name) => attrs.delete(name),
    classList: { add: () => {}, remove: () => {} },
  };
  const documentStub = {
    documentElement: root,
    adoptedStyleSheets: sheetList,
    querySelectorAll: () => [],
    querySelector: () => null,
    getElementById: () => null,
    createElement: () => ({ style: {}, set textContent(v) {}, set className(v) {}, set innerHTML(v) {} }),
    createTextNode: (text) => ({ textContent: text }),
  };
  class CSSStyleSheetStub {
    constructor() { this.css = ""; }
    replaceSync(css) { this.css = css; }
    replace(css) { this.css = css; }
  }
  return { documentStub, sheetList, attrs, CSSStyleSheetStub };
}

test("皮肤渲染层：应用变量覆盖、暗色特异性与回退默认", async () => {
  const dom = stubDom();
  globalThis.document = dom.documentStub;
  globalThis.CSSStyleSheet = dom.CSSStyleSheetStub;
  const store = new Map();
  globalThis.localStorage = { getItem: (k) => (store.has(k) ? store.get(k) : null), setItem: (k, v) => store.set(k, String(v)), removeItem: (k) => store.delete(k) };
  globalThis.window = { addEventListener() {} };
  await import(pathToFileURL(path.join(__dirname, "..", "host", "web", "plugin-theme.js")).href);
  const theme = globalThis.window.FreeHandTheme;
  expect(typeof theme.apply).toBe("function");

  theme.apply({ theme: {
    id: "forest", name: "森林",
    tokens: { bg: "#0c1b14", violet: "#4fd18b" },
    dark: { bg: "#08120d" },
    assets: { welcome: { title: "你好森林" } },
  } });
  expect(dom.attrs.get("data-skin")).toBe("forest");
  expect(dom.documentStub.adoptedStyleSheets.length).toBe(1);
  const css = dom.documentStub.adoptedStyleSheets[0].css;
  expect(css).toContain(":root[data-skin]");
  expect(css).toContain("--bg: #0c1b14;");
  // 暗色覆盖使用更高特异性，压过官方 prefers-color-scheme 块。
  expect(css).toContain(':root[data-skin]:not([data-theme="light"])');
  expect(css).toContain(':root[data-skin][data-theme="dark"]');
  expect(theme.current().id).toBe("forest");

  // 非法变量键/值被过滤，不会写进样式表。
  theme.apply({ theme: { id: "x", tokens: { "bad key; }": "1", bg: "#fff; } body{display:none" } } });
  const filtered = dom.documentStub.adoptedStyleSheets[0].css;
  expect(filtered).not.toContain("display:none");
  expect(filtered).not.toContain("bad key");

  // 外观模式：仅亮色皮肤强制 color-scheme: light 且不生成暗色覆盖；auto 双调色板跟随系统。
  theme.apply({ theme: { id: "l", appearance: "light", tokens: { bg: "#f4f0e6" } } });
  const lightCss = dom.documentStub.adoptedStyleSheets[0].css;
  expect(lightCss).toContain(":root[data-skin] { --bg: #f4f0e6; color-scheme: light; }");
  expect(lightCss).not.toContain("prefers-color-scheme: dark) { :root[data-skin]");
  theme.apply({ theme: { id: "d", appearance: "dark", tokens: { bg: "#101010" } } });
  expect(dom.documentStub.adoptedStyleSheets[0].css).toContain("color-scheme: dark;");
  theme.apply({ theme: { id: "a", appearance: "auto", tokens: { bg: "#fff" }, dark: { bg: "#000" } } });
  expect(dom.documentStub.adoptedStyleSheets[0].css).toContain(':root[data-skin][data-theme="dark"] { --bg: #000; }');

  // 壁纸层（img 槽位）、侧栏背景、欢迎页背景与启动动画预设。
  const created = [];
  const nodes = [];
  dom.documentStub.createElement = (tag) => {
    const node = { tagName: tag.toUpperCase(), id: "", className: "", attrs: {}, dataset: {}, src: "", style: { props: {}, setProperty(k, v) { this.props[k] = v; } },
      children: [],
      setAttribute(k, v) { this.attrs[k] = v; },
      append(...items) { this.children.push(...items); },
      replaceChildren(...items) { this.children = [...items]; },
      remove() { this.removed = true; } };
    created.push(node);
    return node;
  };
  dom.documentStub.body = { prepend(node) { nodes.push(node); } };
  let splashRemoved = 0;
  let splashReplaced = null;
  const makeSplashStub = () => ({
    innerHTML: "", dataset: {}, setAttribute() {},
    replaceChildren(node) { splashImg.className = node.className; },
    append(node) { splashImg.className = node.className; },
    remove() { splashRemoved += 1; },
    cloneNode() { return makeSplashStub(); },
    replaceWith(next) { splashReplaced = next; },
  });
  const splashImg = { style: { props: {}, setProperty(k, v) { this.props[k] = v; } }, className: "" };
  dom.documentStub.getElementById = (id) => {
    if (id === "skin-wallpaper") return nodes.find((node) => node.id === "skin-wallpaper" && !node.removed) || null;
    if (id === "splash") return makeSplashStub();
    return null;
  };
  theme.apply({ theme: {
    id: "bg", tokens: { bg: "#fff6f0" },
    assets: {
      wallpaper: { dataUrl: "data:image/svg+xml;base64,AAAA", animation: "drift", opacity: 0.9, blur: 0 },
      wallpaperDark: { dataUrl: "data:image/svg+xml;base64,DDDD", animation: "static", opacity: 1, blur: 0 },
      welcomeBackground: { dataUrl: "data:image/svg+xml;base64,EEEE", animation: "breathe", opacity: 1, blur: 2 },
      sidebarBackground: { dataUrl: "data:image/png;base64,BBBB", opacity: 0.8, blur: 0 },
      splash: { dataUrl: "data:image/svg+xml;base64,CCCC", mode: "raster", animation: "none" },
      splashMotion: "standard",
      splashDuration: 4200,
    },
  } });
  const bgCss = dom.documentStub.adoptedStyleSheets[0].css;
  expect(bgCss).toContain("#skin-wallpaper img { width: 100%; height: 100%; object-fit: cover;");
  expect(bgCss).toContain("@keyframes skin-drift");
  expect(bgCss).toContain("body:has(#log > .welcome) #skin-wallpaper img.wp-welcome { display: block; }");
  expect(bgCss).toContain("#side { background-image: linear-gradient(");
  // 当前为亮色（无 data-theme 且非暗系统）：壁纸与欢迎页背景取亮色资产。
  const layer = nodes.find((node) => node.id === "skin-wallpaper");
  expect(layer?.children.map((img) => img.className)).toEqual(["wp-main drift", "wp-welcome breathe"]);
  expect(layer.children[0].src).toBe("data:image/svg+xml;base64,AAAA");
  expect(layer.children[0].style.opacity).toBe("0.9");
  expect(layer.children[1].style.filter).toBe("blur(2px)");

  // 暗色（应用 data-theme=dark）：同名 Dark 变体优先。
  dom.documentStub.documentElement.dataset = { theme: "dark" };
  theme.apply({ theme: {
    id: "bg", tokens: { bg: "#0f131a" }, dark: { bg: "#0f131a" }, appearance: "auto",
    assets: {
      wallpaper: { dataUrl: "data:image/svg+xml;base64,LIGHT", animation: "static" },
      wallpaperDark: { dataUrl: "data:image/svg+xml;base64,DARK", animation: "static" },
      welcomeBackgroundDark: { dataUrl: "data:image/svg+xml;base64,WELCDARK", animation: "static" },
    },
  } });
  const darkLayer = nodes.find((node) => node.id === "skin-wallpaper");
  expect(darkLayer.children.map((img) => img.src)).toEqual(["data:image/svg+xml;base64,DARK", "data:image/svg+xml;base64,WELCDARK"]);
  dom.documentStub.documentElement.dataset = {};

  // 未知动画名降级为空（不执行任意动画）；无壁纸时移除图层。
  theme.apply({ theme: { id: "bg2", tokens: { bg: "#fff" }, assets: { wallpaper: { dataUrl: "data:image/png;base64,AAAA", animation: "spin" } } } });
  const layer2 = nodes.find((node) => node.id === "skin-wallpaper");
  expect(layer2?.children.length).toBe(1);
  expect(layer2.children[0].className).toBe("wp-main");
  theme.apply({ theme: { id: "plain", tokens: { bg: "#fff" } } });
  expect(layer2?.removed).toBe(true);

  // 快照：应用皮肤后写入 localStorage，取消后清除（供下次启动同步水合）。
  globalThis.window.freehandWelcomeMotion = () => true;
  theme.apply({ theme: { id: "snap", tokens: { bg: "#fff" }, assets: { welcomeBrand: { dataUrl: "data:image/png;base64,AAAA", mode: "raster" } } } });
  expect(JSON.parse(globalThis.localStorage.getItem("freehand.theme.snapshot.v1")).theme.id).toBe("snap");
  expect(theme.skipsWelcomeMotion()).toBe(true);
  expect(globalThis.window.freehandWelcomeMotion).toBe(null);
  globalThis.localStorage.removeItem("freehand.theme.snapshot.v1");

  // 回退默认外观：移除皮肤标记与样式表。
  theme.apply(null);
  expect(dom.attrs.has("data-skin")).toBe(false);
  expect(dom.documentStub.adoptedStyleSheets.length).toBe(0);
  expect(theme.current()).toBe(null);
});
