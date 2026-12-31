// 本地性能优化（渲染器）：用完即丢——设置对话框关闭后清空其 DOM、抽屉关闭后丢弃工作台面板 DOM，
// 避免隐藏界面长期占用渲染内存。由 app.js closeDrawer() 一行哨兵钩子接入；对话框通过监听 close 事件处理。
(() => {
  /** 关闭对话框后释放其子树（下一次 openDialog 本来也会重建）。 */
  function disposeDialog(dialog) {
    if (!dialog || dialog.open) return;
    setTimeout(() => { if (!dialog.open) dialog.replaceChildren(); }, 0);
  }

  /** 监听所有 dialog 的 close 事件（捕获阶段，document 级）。 */
  document.addEventListener("close", (event) => disposeDialog(event.target), true);
  /** 页面初始化时已打开的隐藏对话框也处理一次。 */
  document.addEventListener("DOMContentLoaded", () => {
    document.querySelectorAll("dialog").forEach((dialog) => { if (!dialog.open) disposeDialog(dialog); });
  }, { once: true });

  window.FreeHandLifecycle = {
    /** 抽屉关闭：移除工作台面板 DOM（终端等其它面板由各自生命周期管理）。 */
    onDrawerClosed() {
      const body = document.getElementById("drawer-body");
      if (!body) return;
      for (const node of body.querySelectorAll(".workbench")) node.remove();
    },
  };
})();
