# 宿主适配层（host）

插件运行时在 FreeHand 各宿主进程中的适配代码。源码归本仓库所有，FreeHand 仓库只保留官方文件的单行哨兵钩子，构建前用 `FreeHand/scripts/sync_host_adapters.sh` 同步。

| 目录 | 同步目标 | 内容 |
|---|---|---|
| `host/desktop/` | `FreeHand/desktop/` | `plugin-host.js`（Electron 插件宿主与 IPC）、`plugin-running.js`（sidecar 拉起与握手）、`plugin-preload.js`（窄桥 preload）、`plugin-performance.js`（Electron 启动调优与通知窗口回收） |
| `host/python/` | `FreeHand/src/freehand/` | `pricing_bridge.py`（计价发布读取、网关回传费用、插件资源票据、历史分页限制、模型上下文窗口） |
| `host/web/` | `FreeHand/src/freehand/web/` | `plugins.js` / `plugins.css` / `plugins-i18n.js`（插件管理界面）、`plugin-model-picker.js`（模型选框适配）、`plugin-theme.js`（皮肤渲染层适配：变量覆盖、品牌资产与启动/欢迎页）、`plugin-code-highlight.js`、`plugin-lazy-markdown.js`、`plugin-lifecycle.js`、`plugin-memory-release.js`（渲染层性能适配，后续迁入 performance 插件） |
