// FreeHand-Plugin-Running 插件宿主（本地加载层）：插件 sidecar 生命周期、插件 IPC、权限流转、共享状态推送与冒烟扩展。
// 属于本地新增文件，不修改官方逻辑；main.js / preload.js 仅通过 [freehand-plugins hook] 调用本模块。
// 说明与合并流程见 FreeHand-Plugin-Running/docs/UPSTREAM.md。
const fs = require("node:fs");
const os = require("node:os");
const path = require("node:path");
const { PluginRunning } = require("./plugin-running");

function install({ app, ipcMain, dialog, currentWindow, trusted, assertTrusted }) {
  // 渲染层插件窄桥：沙箱 preload 不能 require 本地文件，改由主进程通过 session.setPreloads 附加注册。
  app.whenReady().then(() => {
    const { session } = require("electron");
    const preloadFile = path.join(__dirname, "plugin-preload.js");
    const existing = session.defaultSession.getPreloads();
    if (!existing.includes(preloadFile)) session.defaultSession.setPreloads([...existing, preloadFile]);
  });
  let pluginRunning = null;                             // 插件 sidecar，随应用启动并随退出清理
  let stateWatchTimer = null;
  let stateEventSeq = 0;
  const pendingPermissionRequests = new Map();

// 插件 sidecar 状态：渲染层只读，不暴露端口与令牌。
// 皮肤启动快照：跨端口持久在 userData 下，供渲染层在页面脚本执行前同步读取。
// 页面 origin 的端口每次启动都变，localStorage 跨启动读不到，因此放主进程持久化。
const themeSnapshotPath = () => path.join(app.getPath("userData"), "theme-snapshot.json");
ipcMain.on("plugins-theme-snapshot", (event) => {
  if (!trusted(event)) { event.returnValue = null; return; }
  try { event.returnValue = JSON.parse(fs.readFileSync(themeSnapshotPath(), "utf8")); } catch { event.returnValue = null; }
});
ipcMain.handle("plugins-theme-snapshot-set", (event, snapshot) => {
  assertTrusted(event);
  try {
    if (snapshot && snapshot.theme && snapshot.assets) fs.writeFileSync(themeSnapshotPath(), JSON.stringify(snapshot));
    else fs.rmSync(themeSnapshotPath(), { force: true });
    return { ok: true };
  } catch (error) { return { ok: false, error: error.message }; }
});
ipcMain.handle("plugins-status", (event) => {
  assertTrusted(event);
  return pluginRunning ? pluginRunning.status() : { available: false, state: "stopped" };
});
// 插件窄桥统一入口：只转发固定方法，令牌与端口不下发到渲染层。
async function callPluginRunning(method, params = {}) {
  const state = pluginRunning ? pluginRunning.status() : { available: false, error: "Plugin runtime is not started." };
  if (!state.available) return { ok: false, error: state.error || "Plugin runtime is not available." };
  try {
    return { ok: true, result: await pluginRunning.call(method, params) };
  } catch (error) {
    return { ok: false, error: error.message };
  }
}
// 插件权限询问：sidecar 返回 permissionRequest 时交给渲染层弹 Android 式授权框，等待用户选择（60 秒超时按拒绝）。

function requestRendererPermission(request) {
  return new Promise((resolve) => {
    const target = currentWindow();
  if (!target || target.isDestroyed()) { resolve("deny"); return; }
    const requestId = String(request?.requestId || `permission-${Date.now()}`);
    const timer = setTimeout(() => { pendingPermissionRequests.delete(requestId); resolve("deny"); }, 60000);
    pendingPermissionRequests.set(requestId, (decision) => {
      clearTimeout(timer);
      resolve(["once", "always"].includes(decision) ? decision : "deny");
    });
    target.webContents.send("plugin-permission-request", { ...request, requestId });
  });
}
ipcMain.on("plugins-permission-response", (event, message) => {
  if (!trusted(event)) return;
  const resolver = pendingPermissionRequests.get(message?.requestId);
  if (!resolver) return;
  pendingPermissionRequests.delete(message.requestId);
  resolver(message?.decision);
});
// 执行插件调用；遇到权限询问时先弹框，再按结果拒绝、总是允许（写回权限）或仅本次允许后重试。
async function runPluginCall(id, method, params) {
  const reply = await callPluginRunning("plugin.call", { id, method, params });
  const request = reply.ok ? reply.result?.permissionRequest : null;
  if (!request) return reply;
  const decision = await requestRendererPermission(request);
  if (decision === "deny") return { ok: false, error: "PermissionDenied" };
  if (decision === "always") {
    const granted = await callPluginRunning("plugin.setPermission", { id, capability: request.capability, mode: "allow" });
    if (!granted.ok) return granted;
  }
  const retryParams = decision === "once" ? { ...params, approval: "once" } : params;
  return callPluginRunning("plugin.call", { id, method, params: retryParams });
}
// 共享状态：sidecar 内存事件日志由主进程轮询，变更经 IPC 推给渲染层的 PluginStateClient（渲染层无轮询）。


function startPluginStateWatch() {
  if (stateWatchTimer) return;
  stateWatchTimer = setInterval(async () => {
    const target = currentWindow();
    if (!pluginRunning || !target || target.isDestroyed()) return;
    try {
      const payload = await pluginRunning.call("state.events", { since: stateEventSeq });
      const seq = Number(payload?.seq ?? 0);
      const events = Array.isArray(payload?.events) ? payload.events : [];
      if (seq > stateEventSeq) stateEventSeq = seq;
      for (const value of events) target.webContents.send("plugin-state-changed", value);
    } catch { /* sidecar 重启或未就绪时下个周期再试 */ }
  }, 300);
  if (stateWatchTimer.unref) stateWatchTimer.unref();
}
ipcMain.handle("plugins-state-get", async (event, request) => {
  assertTrusted(event);
  const id = typeof request?.id === "string" ? request.id : "";
  const namespace = typeof request?.namespace === "string" ? request.namespace : "";
  if (!id || !namespace) return { ok: false, error: "InvalidRequest" };
  return callPluginRunning("state.get", { plugin_id: id, namespace });
});
ipcMain.handle("plugins-state-list", async (event, request) => {
  assertTrusted(event);
  const id = typeof request?.id === "string" ? request.id : "";
  if (!id) return { ok: false, error: "InvalidRequest" };
  return callPluginRunning("state.list", { plugin_id: id });
});
ipcMain.handle("plugins-state-set", async (event, request) => {
  assertTrusted(event);
  const id = typeof request?.id === "string" ? request.id : "";
  const namespace = typeof request?.namespace === "string" ? request.namespace : "";
  if (!id || !namespace) return { ok: false, error: "InvalidRequest" };
  const params = { plugin_id: id, namespace, value: request?.value ?? null };
  if (Number.isInteger(request?.expectedRevision)) params.expectedRevision = request.expectedRevision;
  const reply = await callPluginRunning("state.set", params);
  const prompt = reply.ok ? reply.result?.permissionRequest : null;
  if (!prompt) return reply;
  const decision = await requestRendererPermission(prompt);
  if (decision === "deny") return { ok: false, error: "PermissionDenied" };
  if (decision === "always") {
    const granted = await callPluginRunning("plugin.setPermission", { id, capability: prompt.capability, mode: "allow" });
    if (!granted.ok) return granted;
  }
  return callPluginRunning("state.set", decision === "once" ? { ...params, approval: "once" } : params);
});
// 只读能力目录。
ipcMain.handle("plugins-capabilities", async (event) => {
  assertTrusted(event);
  const reply = await callPluginRunning("capabilities.get");
  return reply.ok ? { ok: true, ...reply.result } : reply;
});
ipcMain.handle("plugins-list", async (event) => {
  assertTrusted(event);
  return callPluginRunning("plugin.list");
});
// 安装包目录选择：不写入工作目录记忆，避免影响新会话的默认文件夹。
ipcMain.handle("plugins-pick-folder", async (event) => {
  assertTrusted(event);
  const target = currentWindow();
  if (!target || target.isDestroyed()) return null;
  const picked = await dialog.showOpenDialog(target, { title: "Choose a plugin folder", properties: ["openDirectory"] });
  return picked.canceled || !picked.filePaths.length ? null : picked.filePaths[0];
});
ipcMain.handle("plugins-install", async (event, sourceDir) => {
  assertTrusted(event);
  if (typeof sourceDir !== "string" || !sourceDir || sourceDir.includes("\0")) {
    return { ok: false, error: "InvalidSource" };
  }
  return callPluginRunning("plugin.install", { source_dir: sourceDir });
});
ipcMain.handle("plugins-enable", async (event, request) => {
  assertTrusted(event);
  const id = typeof request?.id === "string" ? request.id : "";
  const grants = Array.isArray(request?.grants) ? request.grants.filter((item) => typeof item === "string") : [];
  if (!id) return { ok: false, error: "InvalidRequest" };
  return callPluginRunning("plugin.enable", { id, grants });
});
// 单个权限模式：allow 总是允许、ask 使用时提示、deny 关闭；只影响行为，不改变启用状态。
ipcMain.handle("plugins-set-permission", async (event, request) => {
  assertTrusted(event);
  const id = typeof request?.id === "string" ? request.id : "";
  const capability = typeof request?.capability === "string" ? request.capability : "";
  const mode = ["allow", "ask", "deny"].includes(request?.mode) ? request.mode : "";
  if (!id || !capability || !mode) return { ok: false, error: "InvalidRequest" };
  return callPluginRunning("plugin.setPermission", { id, capability, mode });
});
// 插件作用域 RPC：当前承载计价器（pricing.*）的数据读写与连接列表。
ipcMain.handle("plugins-call", async (event, request) => {
  assertTrusted(event);
  const id = typeof request?.id === "string" ? request.id : "";
  const method = typeof request?.method === "string" ? request.method : "";
  const params = request?.params && typeof request.params === "object" && !Array.isArray(request.params) ? request.params : {};
  if (!id || !method) return { ok: false, error: "InvalidRequest" };
  return runPluginCall(id, method, params);
});
ipcMain.handle("plugins-disable", async (event, id) => {
  assertTrusted(event);
  if (typeof id !== "string" || !id) return { ok: false, error: "InvalidRequest" };
  return callPluginRunning("plugin.disable", { id });
});
// 重新加载插件（热替换）：从插件源目录重新复制、原子切换并重载已激活插件。
ipcMain.handle("plugins-reload", async (event, id) => {
  assertTrusted(event);
  const params = typeof id === "string" && id ? { id } : {};
  return callPluginRunning("plugin.reload", params);
});
ipcMain.handle("plugins-uninstall", async (event, id) => {
  assertTrusted(event);
  if (typeof id !== "string" || !id) return { ok: false, error: "InvalidRequest" };
  return callPluginRunning("plugin.uninstall", { id });
});

  // 插件的只读状态与能力目录（见上方 ipcMain 处理）；启动 sidecar 并开始轮询共享状态事件。
  function start() {
    pluginRunning = new PluginRunning({
      home: process.env.FREEHAND_HOME || path.join(os.homedir(), ".freehand"),
      version: app.getVersion(),
    });
    void pluginRunning.start();
    startPluginStateWatch();
  }

  // 应用退出前停止事件轮询并请求 sidecar 退出；killNow 是同步兜底。
  function shutdown() {
    if (stateWatchTimer) { clearInterval(stateWatchTimer); stateWatchTimer = null; }
    if (pluginRunning) void pluginRunning.stop();
  }
  function killNow() { if (pluginRunning) pluginRunning.killNow(); }

  // 冒烟报告扩展：插件窄桥可用性、能力目录页摘要、可选的真实插件安装/权限/计价/发布/卸载闭环。
  async function augmentSmoke(win, report) {
    report.pluginsBridge = await win.webContents.executeJavaScript("typeof window.freehand?.plugins?.status");
    report.pluginRunning = await win.webContents.executeJavaScript("window.freehand?.plugins?.status?.() || null");
        // 插件能力目录页：只读加载 sidecar 发布的目录后关闭设置窗口。
        report.pluginsPane = await win.webContents.executeJavaScript(
          "(async () => { void openSettings('plugins'); const wait = (ms) => new Promise(r => setTimeout(r, ms)); " +
          "const pane = () => document.querySelector('dialog.settings .pane'); " +
          "for (let i = 0; i < 50 && !(pane()?.dataset.tab === 'plugins' && pane().querySelectorAll('.card').length); " +
          "i++) await wait(100); " +
          "const view = pane(); " +
          "const summary = {tab: view?.dataset.tab, heading: view?.querySelector('.page-head h2')?.textContent, " +
          "cards: view?.querySelectorAll('.card').length, lede: view?.querySelector('.lede')?.textContent, " +
          "names: [...(view?.querySelectorAll('.card .what b') || [])].map(n => n.textContent)}; " +
          "document.querySelector('dialog.settings .settings-close')?.click(); return summary; })()");
        // 插件市场与计价器冒烟：设置 FREEHAND_PLUGIN_SMOKE_PACKAGE 时验证权限表、权限模式、计价器页签、发布与卸载。
        if (process.env.FREEHAND_PLUGIN_SMOKE_PACKAGE) {
          report.pluginsFlow = await win.webContents.executeJavaScript(
            "(async (pkg) => { const wait = (ms) => new Promise(r => setTimeout(r, ms)); " +
            "const until = async (fn) => { for (let i = 0; i < 160; i++) { const v = fn(); if (v) return v; " +
            "await wait(50); } return null; }; " +
            "const pane = () => document.querySelector('dialog.settings .pane'); " +
            "const cardFor = (title) => [...document.querySelectorAll('dialog.settings .card')] " +
            ".find(c => c.querySelector('.what b')?.textContent === title); " +
            "const button = (root, text) => [...(root?.querySelectorAll('button') || [])] " +
            ".find(b => b.textContent === text); " +
            "const close = () => document.querySelector('dialog.settings .settings-close')?.click(); " +
            "const call = (method, params) => window.freehand.plugins.call('price-manager', method, params || {}); " +
            "const installed = await window.freehand.plugins.install(pkg); " +
            "if (!installed.ok) return {step: 'install', error: installed.error}; " +
            "void openSettings('permissions'); " +
            "const table = await until(() => document.querySelector('dialog.settings .perm-table tbody')); " +
            "if (!table) return {step: 'permissions'}; " +
            "const rows = [...table.querySelectorAll('tr')]; " +
            "const pricing = rows.find(tr => tr.querySelector('small.mono')?.textContent === 'config.bridge.pricing'); " +
            "const permissionTable = {rows: rows.length, title: pricing?.querySelector('b')?.textContent, " +
            "users: pricing?.querySelectorAll('.linklike').length, switches: table.querySelectorAll('.switch').length}; " +
            "close(); await wait(100); " +
            "void openSettings('plugins'); " +
            "const card = await until(() => cardFor('计价器')); if (!card) return {step: 'list'}; " +
            "card.querySelector('.what').click(); " +
            "const permCard = () => [...document.querySelectorAll('dialog.settings .card')] " +
            ".find(c => c.querySelector('.what .mono')?.textContent === 'config.bridge.pricing'); " +
            "if (!await until(permCard)) return {step: 'detail'}; " +
            "button(permCard(), 'Always allowed').click(); " +
            "const allowed = await until(() => button(permCard(), 'Always allowed')?.classList.contains('on') ? true : null); " +
            "if (!allowed) return {step: 'mode'}; " +
            "const switchFor = (title) => cardFor(title)?.querySelector('.switch'); " +
            "switchFor('Enabled').click(); " +
            "if (!await until(() => switchFor('Enabled')?.getAttribute('aria-checked') === 'true')) return {step: 'enable'}; " +
            "const afterEnable = await window.freehand.plugins.list(); " +
            "close(); await wait(100); " +
            "void openSettings('pricing'); " +
            "if (!await until(() => document.querySelector('dialog.settings .pricer-tabs'))) return {step: 'pricing-tab'}; " +
            "const rate = await call('pricing.upsertRate', {name: '标准价', inputMiss: 2, inputHit: 0.2, cacheWrite: 2, output: 8}); " +
            "if (!rate.ok) return {step: 'rate', error: rate.error}; " +
            "const rateId = rate.result.rates[0]._id; " +
            "const rule = await call('pricing.upsertRule', {name: '标准规则', rateId}); " +
            "if (!rule.ok) return {step: 'rule', error: rule.error}; " +
            "const ruleId = rule.result.rules[0]._id; " +
            "const plan = await call('pricing.upsertPlan', {name: 'DeepSeek 方案', alias: '默认', ruleIds: [ruleId]}); " +
            "if (!plan.ok) return {step: 'plan', error: plan.error}; " +
            "const planId = plan.result.plans[0]._id; " +
            "const model = await call('pricing.upsertModel', {model: 'deepseek-flash', provider: 'conn-smoke', planId, enabled: true}); " +
            "if (!model.ok) return {step: 'model', error: model.error}; " +
            "close(); await wait(100); " +
            "void openSettings('pricing'); " +
            "const bound = await until(() => cardFor('deepseek-flash @ conn-smoke')); " +
            "if (!bound) return {step: 'pricing-list'}; " +
            "const pricingList = bound.querySelector('.what span')?.textContent || ''; " +
            "close(); await wait(100); " +
            "const record = afterEnable.result?.[0]; " +
            "return {installed: installed.result?.status, permissionTable, " +
            "mode: record?.permissions?.find(p => p.name === 'config.bridge.pricing')?.mode, " +
            "enabled: record?.status, grants: record?.grants, pricingList, pricingTab: true}; })(" +
            JSON.stringify(process.env.FREEHAND_PLUGIN_SMOKE_PACKAGE) + ")");
          const publishedPath = path.join(process.env.FREEHAND_PRICING_PUBLISH_DIR || "", "pricing.json");
          report.pricingPublished = fs.existsSync(publishedPath);
          if (report.pricingPublished) {
            try {
              const file = JSON.parse(fs.readFileSync(publishedPath, "utf8"));
              const entry = (file.entries || [])[0] || {};
              report.pricingPublished = { schema: file.schema, entries: (file.entries || []).length,
                provider: entry.provider, model: entry.model, input: entry.pricing?.input, output: entry.pricing?.output };
            } catch (error) { report.pricingPublished = String(error); }
          }
          const cleanup = await win.webContents.executeJavaScript(
            "(async () => { const wait = (ms) => new Promise(r => setTimeout(r, ms)); " +
            "const until = async (fn) => { for (let i = 0; i < 160; i++) { const v = fn(); if (v) return v; " +
            "await wait(50); } return null; }; " +
            "const pane = () => document.querySelector('dialog.settings .pane'); " +
            "const cardFor = (title) => [...document.querySelectorAll('dialog.settings .card')] " +
            ".find(c => c.querySelector('.what b')?.textContent === title); " +
            "const button = (root, text) => [...(root?.querySelectorAll('button') || [])] " +
            ".find(b => b.textContent === text); " +
            "const switchFor = (title) => cardFor(title)?.querySelector('.switch'); " +
            "void openSettings('plugins'); " +
            "const card2 = await until(() => cardFor('计价器')); if (!card2) return {step: 'list2'}; " +
            "card2.querySelector('.what').click(); " +
            "if (!await until(() => switchFor('Enabled'))) return {step: 'detail2'}; " +
            "switchFor('Enabled').click(); " +
            "if (!await until(() => switchFor('Enabled')?.getAttribute('aria-checked') === 'false')) return {step: 'disable'}; " +
            "const afterDisable = await window.freehand.plugins.list(); " +
            "button(pane(), 'Uninstall').click(); " +
            "const ask = await until(() => [...document.querySelectorAll('dialog')] " +
            ".find(d => !d.classList.contains('settings') && button(d, 'Uninstall'))); " +
            "if (!ask) return {step: 'confirm'}; button(ask, 'Uninstall').click(); " +
            "const empty = await until(() => pane()?.querySelector('.card.empty')); " +
            "const afterUninstall = await window.freehand.plugins.list(); " +
            "document.querySelector('dialog.settings .settings-close')?.click(); await wait(100); " +
            "return {disabled: afterDisable.result?.[0]?.status, empty: Boolean(empty), " +
            "remaining: afterUninstall.result?.length}; })()");
          report.pluginsFlow = { ...report.pluginsFlow, ...cleanup };
          report.pricingPublishedAfterUninstall = fs.existsSync(publishedPath);
        }
  }

  return { start, shutdown, killNow, augmentSmoke };
}

module.exports = { install };
