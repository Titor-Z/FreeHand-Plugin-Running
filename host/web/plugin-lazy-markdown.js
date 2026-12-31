// 本地性能优化（渲染器）：视口外的助手 Markdown 先显示纯文本预览，滚动接近视口时再调用宿主 renderMarkdown 渲染。
// 由 app.js 的 [freehand-plugins hook] 接入 fillSay() 与 findTextRanges()；大量代码块/表格/图片的长会话首屏更快。
(() => {
  /** 少于该长度（字符）的消息直接渲染，延迟收益很小。 */
  const MIN_DEFER_LENGTH = 240;
  /** 视口上下提前渲染的距离（像素）。 */
  const ROOT_MARGIN = "800px 0px";
  /** 延迟占位预览的最大字符数。 */
  const PREVIEW_LENGTH = 160;

  /** 视口外 Markdown 延迟渲染器：WeakMap 语义的 Map + 共享 IntersectionObserver。 */
  class LazyMarkdown {
    constructor() {
      this.pending = new Map();       // 节点 -> 原始 Markdown 文本
      this.observer = null;
      this.installed = false;
    }

    /** 取得共享观察器。 */
    #observer() {
      if (this.observer || typeof IntersectionObserver === "undefined") return this.observer;
      this.observer = new IntersectionObserver((entries) => {
        for (const entry of entries) {
          if (entry.isIntersecting) this.#materialize(entry.target);
        }
        this.prune();
      }, { rootMargin: ROOT_MARGIN });
      return this.observer;
    }

    /** 判断节点当前是否在视口（含提前量）内；未挂载的节点视为不可见。 */
    #nearViewport(node) {
      if (!node.isConnected) return false;
      const rect = node.getBoundingClientRect();
      const margin = 800;
      return rect.bottom >= -margin && rect.top <= (window.innerHeight || 0) + margin;
    }

    /**
     * app.js fillSay() 的接入点：满足条件时只显示纯文本预览并稍后渲染，返回 true 表示已接管。
     * 流式回复（已挂载且在视口内）与短消息直接返回 false，走原生 renderMarkdown。
     */
    defer(node, text) {
      if (typeof renderMarkdown !== "function" || typeof text !== "string") return false;
      if (this.pending.has(node)) return true;
      if (text.length < MIN_DEFER_LENGTH) return false;
      if (node.isConnected && this.#nearViewport(node)) return false;
      this.pending.set(node, text);
      node.classList.add("fh-lazy-md");
      node.textContent = text.slice(0, PREVIEW_LENGTH).trimEnd() + (text.length > PREVIEW_LENGTH ? " …" : "");
      const observer = this.#observer();
      if (!observer) { this.#materialize(node); return true; }
      observer.observe(node);
      this.#ensureCleanup();
      return true;
    }

    /** 立即渲染一个延迟节点（保留 fillSay 已插入的复制按钮等节点由 renderMarkdown 自行处理）。 */
    #materialize(node) {
      const text = this.pending.get(node);
      if (text === undefined) return;
      this.pending.delete(node);
      this.observer?.unobserve(node);
      node.classList.remove("fh-lazy-md");
      if (node.isConnected && typeof renderMarkdown === "function") renderMarkdown(node, text);
    }

    /** 搜索前渲染全部延迟消息，保证页内查找能找到正文。 */
    materializeAll(scope) {
      for (const node of [...this.pending.keys()]) {
        if (scope === "work" && !node.closest(".work")) continue;
        this.#materialize(node);
      }
    }

    /** 清理已经从文档移除的延迟节点，避免切换会话后残留引用。 */
    prune() {
      for (const node of [...this.pending.keys()]) {
        if (!node.isConnected) {
          this.pending.delete(node);
          this.observer?.unobserve(node);
        }
      }
    }

    /** 监听日志容器整体替换，及时清理被移除会话的延迟节点。 */
    #ensureCleanup() {
      if (this.installed || typeof MutationObserver === "undefined") return;
      const log = document.getElementById("log");
      if (!log) return;
      this.installed = true;
      new MutationObserver(() => this.prune()).observe(log, { childList: true });
    }
  }

  const lazy = new LazyMarkdown();
  window.FreeHandLazyMarkdown = {
    defer: (node, text) => lazy.defer(node, text),
    materializeAll: (scope) => lazy.materializeAll(scope),
    prune: () => lazy.prune(),
  };
})();
