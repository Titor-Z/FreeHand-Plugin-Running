// 本地插件性能调优（Electron 主进程）：Chromium/V8 启动参数、窗口 webPreferences 与通知窗口空闲回收。
// 开关由「性能优化」插件写入共享状态 performance.settings，本模块在应用启动时读取；未安装或停用插件时全部不启用。
// [freehand-plugins hook] 全部实现集中在本文件，官方文件只保留单行哨兵调用，见 FreeHand-Plugin-Running/docs/UPSTREAM.md。
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");


/** 读取性能优化插件的开关快照；插件未启用或文件缺失时返回空对象。 */
function performanceSettings() {
  const home = process.env.FREEHAND_HOME || path.join(os.homedir(), ".freehand");
  const statePath = path.join(home, "marketplace", "state.json");
  const settingsPath = path.join(home, "marketplace", "state", "performance.settings.json");
  try {
    const state = JSON.parse(fs.readFileSync(statePath, "utf8"));
    const record = (state.installed || {}).performance || {};
    if (record.enabled !== true || !["active", "loaded"].includes(record.status)) return {};
    const value = (JSON.parse(fs.readFileSync(settingsPath, "utf8")).value || {}).enabled || {};
    return Object.fromEntries(Object.entries(value).filter(([, flag]) => typeof flag === "boolean"));
  } catch {
    return {};
  }
}

/** 通知窗口空闲回收器：通知清空隐藏后延迟销毁窗口，释放渲染进程与音频服务内存。 */
class NoticeReleaser {
  /** 每个通知窗口的回收状态：{ timer, wired }。 */
  static #states = new WeakMap();

  /** 通知窗口隐藏后安排空闲销毁；再次显示时自动取消。 */
  static schedule(win, delayMs = 60_000) {
    if (!win || win.isDestroyed()) return;
    const state = NoticeReleaser.#getState(win);
    NoticeReleaser.#clear(state);
    state.timer = setTimeout(() => {
      state.timer = null;
      if (!win.isDestroyed() && !win.isVisible()) win.destroy();
    }, delayMs);
    if (typeof state.timer.unref === "function") state.timer.unref();
  }

  /** 取得或初始化窗口状态，并只绑定一次 show/closed 事件。 */
  static #getState(win) {
    const existing = NoticeReleaser.#states.get(win);
    if (existing) return existing;
    const state = { timer: null, wired: true };
    NoticeReleaser.#states.set(win, state);
    // 通知再次弹出时取消待执行的销毁，避免用户正看着卡片时窗口消失。
    win.on("show", () => NoticeReleaser.#clear(state));
    win.on("closed", () => {
      NoticeReleaser.#clear(state);
      NoticeReleaser.#states.delete(win);
    });
    return state;
  }

  /** 清理定时器。 */
  static #clear(state) {
    if (!state.timer) return;
    clearTimeout(state.timer);
    state.timer = null;
  }
}

/** 性能调优入口：集中管理启动开关与窗口偏好，避免散落官方文件。 */
class PerformanceTuner {
  /** 安装启动参数（须在 app ready 前调用）。 */
  static install(app) {
    if (app.__freehandPerformanceInstalled) return;
    const settings = performanceSettings();
    if (settings.startupTuning !== true && settings.lowEndMode !== true && process.env.FREEHAND_LOW_END !== "1") return;
    app.__freehandPerformanceInstalled = true;
    if (settings.startupTuning === true) {
      PerformanceTuner.#appendTokens(app, "js-flags", ["--expose-gc", "--optimize-for-size", "--max-old-space-size=256"]);
      PerformanceTuner.#appendTokens(app, "disable-features", [
        "SpareRendererForSitePerProcess", "Translate", "BackForwardCache", "MediaRouter",
        "OptimizationHints", "AutofillServerCommunication", "InterestFeedContentSuggestions",
      ]);
    }
    // 实测 low-end device mode 在本应用反而抬高 GPU footprint，默认关闭，仅开关或环境变量开启。
    if (settings.lowEndMode === true || process.env.FREEHAND_LOW_END === "1") app.commandLine.appendSwitch("enable-low-end-device-mode");
  }

  /** 主窗口 webPreferences 的额外偏好：关闭拼写检查与 WebSQL，减少渲染器常驻数据。 */
  static windowPreferences() {
    return performanceSettings().startupTuning === true ? { spellcheck: false, enableWebSQL: false } : {};
  }

  /** 通知窗口隐藏后安排空闲回收（delayMs 供测试覆盖，默认 60 秒）。 */
  static releaseNotice(win, delayMs = 60_000) {
    if (performanceSettings().noticeRecycle !== true) return;
    NoticeReleaser.schedule(win, delayMs);
  }

  /** 合并追加开关词元，避免覆盖 Electron/官方已设置的同名开关值。 */
  static #appendTokens(app, name, tokens) {
    const current = app.commandLine.getSwitchValue(name);
    const existing = current ? current.split(/\s+/).filter(Boolean) : [];
    const merged = [...new Set([...existing, ...tokens])];
    app.commandLine.appendSwitch(name, merged.join(" "));
  }
}

module.exports = PerformanceTuner;
