// 本地性能优化（渲染器）：大代码块先以纯文本渲染，滚动进入视口后再做语法高亮，避免长会话首屏主线程阻塞。
// 由 md.js 的 [freehand-plugins hook] 调用 window.FreeHandCodeHighlight.render(code, lang) 接入。
(() => {
  /** 触发延迟高亮的代码长度阈值（字符）。 */
  const THRESHOLD = 4000;

  /** 用共享 IntersectionObserver 观察占位节点，进入视口后高亮并永久解除观察。 */
  class LazyCodeHighlighter {
    constructor() {
      this.observer = null;
    }

    /** 取得文档级观察器（仅在有占位节点时创建）。 */
    #observer() {
      if (this.observer || typeof IntersectionObserver === "undefined") return this.observer;
      this.observer = new IntersectionObserver((entries) => {
        for (const entry of entries) {
          if (!entry.isIntersecting) continue;
          this.observer.unobserve(entry.target);
          this.#highlight(entry.target);
        }
      }, { rootMargin: "600px 0px" });
      return this.observer;
    }

    /** 把占位节点所在的 code 元素替换为真正的高亮 HTML。 */
    #highlight(placeholder) {
      const code = placeholder.closest("code");
      if (!code || !placeholder.isConnected) return;
      const source = placeholder.textContent || "";
      const lang = placeholder.dataset.fhLang || "";
      try {
        code.innerHTML = typeof highlight === "function" ? highlight(source, lang) : "";
      } catch { /* 高亮失败时保留纯文本，不影响阅读 */ }
    }

    /** 观察一个占位节点；无 IntersectionObserver 时立即高亮。 */
    observe(placeholder) {
      const observer = this.#observer();
      if (!observer) { this.#highlight(placeholder); return; }
      observer.observe(placeholder);
    }

    /** 扫描新插入的 DOM 子树中的占位节点。 */
    scan(root) {
      if (!root || root.nodeType !== 1) return;
      if (root.matches("span.fh-hl")) this.observe(root);
      for (const node of root.querySelectorAll("span.fh-hl")) this.observe(node);
    }

    /** 安装 DOM 变更观察，覆盖消息增量渲染与历史分页插入。 */
    install() {
      this.scan(document.body);
      if (typeof MutationObserver === "undefined") return;
      new MutationObserver((mutations) => {
        for (const mutation of mutations) {
          for (const node of mutation.addedNodes) if (node.nodeType === 1) this.scan(node);
        }
      }).observe(document.body, { childList: true, subtree: true });
    }
  }

  const highlighter = new LazyCodeHighlighter();

  /** md.js 的接入点：小代码块走原生高亮，大代码块返回占位 span 延迟处理。 */
  window.FreeHandCodeHighlight = {
    render(code, lang) {
      if (code.length < THRESHOLD || typeof esc !== "function") return highlight(code, lang);
      return `<span class="fh-hl" data-fh-lang="${esc(lang || "")}">${esc(code)}</span>`;
    },
  };

  if (document.readyState === "loading") document.addEventListener("DOMContentLoaded", () => highlighter.install(), { once: true });
  else highlighter.install();
})();
