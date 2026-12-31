// 本地性能优化（渲染器）：空闲或后台时主动归还渲染进程内存，避免 V8 堆停在高点水位。
// 空闲判定：页面不可见超过 HIDDEN_DELAY，或可见但无输入且没有回合在运行超过 IDLE_DELAY。
// 释放手段：调用 --expose-gc 暴露的 window.gc() 收缩 V8 堆，并清理延迟渲染插件残留的游离节点。
(() => {
  /** 页面隐藏后首次释放的等待（毫秒）。 */
  const HIDDEN_DELAY = 60_000;
  /** 页面可见、无输入且无回合运行时的空闲等待（毫秒）。 */
  const IDLE_DELAY = 10 * 60_000;
  /** 两次释放之间的最小间隔（毫秒），隐藏期间也按它重复释放。 */
  const REPEAT_DELAY = 5 * 60_000;
  /** 检查周期（毫秒）：粒度足够粗，定时器本身几乎不占资源。 */
  const TICK = 30_000;

  let lastInput = Date.now();
  let hiddenSince = document.hidden ? Date.now() : 0;
  let releasedAt = 0;

  /** 记录用户最近一次输入，用于可见状态下的空闲判定。 */
  const touch = () => { lastInput = Date.now(); };
  for (const type of ["pointerdown", "keydown", "wheel", "touchstart", "input"]) {
    window.addEventListener(type, touch, { capture: true, passive: true });
  }

  /** 是否有回合在进行：进行中不释放，避免打断流式输出。 */
  const busy = () => typeof view !== "undefined" &&
    Boolean(view.turnStart || view.sending || view.retry || view.streaming);

  /** 判断此刻是否应当释放。 */
  function due(now) {
    if (busy() || now - releasedAt < REPEAT_DELAY) return false;
    if (document.hidden) return now - hiddenSince >= HIDDEN_DELAY;
    return now - lastInput >= IDLE_DELAY;
  }

  /** 执行一次释放：先清理插件残留引用，再触发两次完整 GC（第二次回收第一次的终结器对象）。 */
  function run() {
    const hasGc = typeof window.gc === "function";
    window.FreeHandLazyMarkdown?.prune?.();
    if (hasGc) { window.gc(); window.gc(); }
    releasedAt = Date.now();
    return hasGc;
  }

  /** 定时检查是否空闲。后台节流到每分钟一次仍足够。 */
  function tick() {
    if (due(Date.now())) run();
  }

  document.addEventListener("visibilitychange", () => {
    hiddenSince = document.hidden ? Date.now() : 0;
    if (!document.hidden) lastInput = Date.now();
  });
  setInterval(tick, TICK);

  window.FreeHandMemoryRelease = {
    run,
    state: () => ({ lastInput, hiddenSince, releasedAt, busy: busy() }),
  };
})();
