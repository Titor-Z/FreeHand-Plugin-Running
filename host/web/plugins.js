// FreeHand-Plugin-Running 插件设置界面层（本地增量）：Plugins / Permissions 设置页、插件详情、计费货币、
// 动态插件分组与插件页宿主（同源动态 import 插件 ui/index.js）、共享状态客户端与权限询问框。
// 由 index.html / app.js 通过 [freehand-plugins hook] 加载；不改官方业务逻辑。见 FreeHand-Plugin-Running/docs/UPSTREAM.md。
(() => {
  // 共享工具：由 app.js 的 FreeHandPlugins.install() 注入（el、card、toggle、seg、toast、confirmDialog、openDialog、api、withTicket）。
  let H = null;
  // 当前设置对话框上下文（pane、nav、select、page、draw、alive 与 tab 读写）与插件页状态。
  let C = null;
  let state = null;
  let pluginSettings = null;
  const PLUGIN_TAB_PREFIX = "plugin:";
  // 当前选中的是插件页签时返回插件 id，否则返回 null。
  const pluginTabOf = (value) => (typeof value === "string" && value.startsWith(PLUGIN_TAB_PREFIX) ? value.slice(PLUGIN_TAB_PREFIX.length) : null);
  const el = (...a) => H.el(...a);
  const card = (...a) => H.card(...a);
  const toggle = (...a) => H.toggle(...a);
  const toast = (...a) => H.toast(...a);
  const confirmDialog = (...a) => H.confirmDialog(...a);
  const openDialog = (...a) => H.openDialog(...a);
  const api = (...a) => H.api(...a);
  const withTicket = (...a) => H.withTicket(...a);

// MVVM 基类：ViewModel 持有订阅者，数据变化时 notify；插件界面可继承它组织自己的 ViewModel。
class ViewModel {
  constructor() { this.listeners = new Set(); }
  /** 订阅变化，返回取消订阅函数。 */
  subscribe(listener) { this.listeners.add(listener); return () => this.listeners.delete(listener); }
  /** 通知全部订阅者；单个订阅者异常不影响其它订阅者。 */
  notify(change) { for (const listener of [...this.listeners]) { try { listener(change); } catch { /* 视图异常不阻断其它订阅者 */ } } }
  /** 释放全部订阅。 */
  dispose() { this.listeners.clear(); }
}
// 全局共享状态客户端：所有插件共用 sidecar 的命名空间状态，所有插件可读、各自只能写自己的命名空间，变更由主进程推送。
class PluginStateClient extends ViewModel {
  static clients = new Set();
  /** 主进程推送变更时广播给所有已创建的客户端。 */
  static dispatch(change) { for (const client of PluginStateClient.clients) client.notify(change); }
  constructor(pluginId) {
    super();
    this.pluginId = pluginId;
    this.snapshots = new Map();
    PluginStateClient.clients.add(this);
  }
  /** 读取命名空间并将条目快照写入缓存。 */
  async get(namespace) {
    const reply = await window.freehand.plugins.stateGet(this.pluginId, namespace);
    if (!reply?.ok) throw new Error(typeof reply?.error === "string" ? reply.error : reply?.error?.code || "StateReadFailed");
    if (reply.result) this.snapshots.set(namespace, reply.result);
    else this.snapshots.delete(namespace);
    return reply.result;
  }
  /** 写入自己的命名空间；可带 expectedRevision 做乐观锁。 */
  async set(namespace, value, expectedRevision) {
    const reply = await window.freehand.plugins.stateSet(this.pluginId, namespace, value, expectedRevision);
    if (!reply?.ok) throw new Error(typeof reply?.error === "string" ? reply.error : reply?.error?.code || "StateWriteFailed");
    if (reply.result?.namespace) this.snapshots.set(namespace, { ...(this.snapshots.get(namespace) ?? {}), ...reply.result });
    return reply.result;
  }
  /** 列出全部命名空间摘要。 */
  async list() {
    const reply = await window.freehand.plugins.stateList(this.pluginId);
    if (!reply?.ok) throw new Error(typeof reply?.error === "string" ? reply.error : reply?.error?.code || "StateListFailed");
    return Array.isArray(reply.result) ? reply.result : [];
  }
  /** 取缓存中的命名空间值。 */
  snapshot(namespace) { return this.snapshots.get(namespace)?.value; }
  /** 释放客户端并停止接收推送。 */
  dispose() { super.dispose(); PluginStateClient.clients.delete(this); }
}
// Android 式插件权限询问框：仅此一次 / 总是允许 / 拒绝；60 秒未选择按拒绝处理。
function permissionDialog(request) {
  const minutes = 60000;
  return openDialog((box, done) => {
    const timer = setTimeout(() => done("deny"), minutes);
    const finish = (decision) => { clearTimeout(timer); done(decision); };
    const heading = `「${request?.pluginTitle || request?.pluginId || "插件"}」请求权限`;
    box.append(el("h2", "", heading), el("p", "", `${request?.title || request?.capability || ""}`),
      el("p", "", request?.description || ""),
      el("p", "lede hand", "仅此一次只对本次操作生效；总是允许会写入该插件的权限设置，以后不再询问。"));
    const row = el("div", "row");
    const deny = el("button", "btn danger", "拒绝");
    const once = el("button", "btn", "仅此一次");
    const always = el("button", "btn ink", "总是允许");
    deny.type = once.type = always.type = "button";
    deny.addEventListener("click", () => finish("deny"));
    once.addEventListener("click", () => finish("once"));
    always.addEventListener("click", () => finish("always"));
    row.append(deny, once, always);
    box.append(row);
  }).then((decision) => (["once", "always"].includes(decision) ? decision : "deny"));
}

  // 插件运行状态与 sidecar 错误码到界面文案的映射。
  const PLUGIN_STATUS_TEXT = { installed: "Installed", enabled: "Enabled", loaded: "Loaded", active: "Active",
    error: "Error" };
  const PLUGIN_ERROR_TEXT = {
    AlreadyInstalled: "That plugin is already installed.",
    NotInstalled: "That plugin is not installed.",
    ConsentRequired: "Approve every requested capability before enabling.",
    Incompatible: "This plugin needs capabilities this app does not provide.",
    FreehandIncompatible: "This plugin needs a different Freehand version.",
    InvalidManifest: "The folder does not contain a valid plugin manifest.",
    MissingId: "The plugin manifest has no id.",
    MissingVersion: "The plugin manifest has no version.",
    MissingEngines: "The plugin manifest has no engines field.",
    MissingEngineFreehand: "The plugin manifest has no Freehand version range.",
    MissingRequires: "The plugin manifest has no requires field.",
    InvalidId: "The plugin id may contain only lowercase letters, digits and hyphens.",
    InvalidVersion: "The plugin version is not valid semantic versioning.",
    InvalidRequires: "The plugin manifest has an invalid requires field.",
    ChecksumMismatch: "The package checksum does not match its manifest.",
    IntegrityError: "Installed files changed since installation. Reinstall the plugin.",
    InvalidSource: "Choose a plugin folder to install.",
  };
  function pluginStatusText(status) {
    return PLUGIN_STATUS_TEXT[status] || status;
  }
  function pluginTitle(record) {
    return record.title || record.id;
  }
  function pluginErrorMessage(code) {
    return PLUGIN_ERROR_TEXT[code] || code || "The plugin runtime did not answer.";
  }

  let listenersInstalled = false;
  // 注入共享工具并注册一次全局监听（共享状态推送、插件权限询问与回执）。
  function install(helpers) {
    H = helpers;
    if (listenersInstalled) return;
    listenersInstalled = true;
  if (window.freehand?.plugins?.onStateChanged) {
    window.freehand.plugins.onStateChanged((change) => {
      PluginStateClient.dispatch(change);
      window.FreeHandRenderHooks?.handleStateChange?.(change);
    });
  }
  void refreshRenderHooks();
  // 全局只注册一次：主进程收到 sidecar 的权限询问后转发到渲染层，用户选择再回执。
  if (window.freehand?.plugins?.onPermissionRequest) {
    window.freehand.plugins.onPermissionRequest(async (request) => {
      const decision = await permissionDialog(request);
      window.freehand.plugins.respondPermission(request?.requestId ?? "", decision);
    });
  }
  }


  // 在 TABS / SETTINGS_HEADS / SETTINGS_GROUPS 中注册 Plugins 与 Permissions 两个设置页。
  function extendSettings(tabs, heads, groups) {
    tabs.splice(tabs.findIndex(([id]) => id === "usage"), 0, ["plugins", "Plugins"], ["permissions", "Permissions"]);
    heads.plugins = ["Plugins", "Install and manage plugins, and choose what each one may do."];
    heads.permissions = ["Permissions", "What installed plugins may do. Each permission can be switched off, asked about when used, or always allowed."];
  }

  // 绑定当前打开的设置对话框：返回给 app.js 钩子使用的控制器（head / handleTab / extendPanes / refreshTabs）。
  function attachSettings(context) {
    C = context;
    const pane = context.pane, nav = context.nav, select = context.select, page = context.page;
    const draw = () => C.draw();
    const alive = () => C.alive();
    state = { phase: "idle", catalog: null, installed: [], error: "", busy: "", detail: null,
      currency: { id: "", phase: "idle", enabled: false, code: "CNY" } };

      // 读取能力目录与已安装列表；失败保留在插件页内显示，不阻塞其他设置页。
      const loadPlugins = async () => {
        const bridge = window.freehand?.plugins;
        state.phase = "loading";
        if (C.alive()) C.draw();
        try {
          const [caps, list] = await Promise.all([bridge.capabilities(), bridge.list()]);
          if (!caps?.ok) throw new Error(pluginErrorMessage(caps?.error));
          if (!list?.ok) throw new Error(pluginErrorMessage(list?.error));
          state.catalog = caps;
          state.installed = Array.isArray(list.result) ? list.result : [];
          // 列表刷新后重新读取当前详情插件的计费货币状态（启用、停用或权限变化都会影响它）。
          if (state.currency.id) state.currency = { id: "", phase: "idle", enabled: false, code: "CNY" };
          state.phase = "ready";
          state.error = "";
        } catch (error) {
          state.error = error.message || String(error);
          state.phase = "error";
        }
        if (C.alive()) C.draw();
        void refreshPluginTabs?.();
        void refreshRenderHooks();                  // 渲染钩子随插件列表刷新（启用/停用/权限变化立即生效）
        window.FreeHandModelPicker?.refresh?.();   // 模型选框插件随插件列表刷新（启用/停用/权限变化立即生效）
        window.FreeHandTheme?.refresh?.();         // 皮肤随插件列表刷新（启用/停用/权限变化立即生效）
      };
      // 重新加载插件（热替换）：sidecar 从记录的源目录重新复制并原子切换，已激活插件自动重启，界面模块缓存失效。
      const reloadPlugins = async () => {
        state.busy = "reload";
        if (C.alive()) C.draw();
        try {
          const reply = await window.freehand.plugins.reload();
          if (!reply?.ok) throw new Error(pluginErrorMessage(reply?.error));
          pluginSettings.invalidate();
          toast("Plugins reloaded");
        } catch (error) {
          toast(error.message || String(error));
        }
        state.busy = "";
        await loadPlugins();
      };
      // 执行一次插件操作，成功后重新读取列表；失败用 toast 提示。
      const runPluginAction = async (label, run, success) => {
        state.busy = label;
        if (C.alive()) C.draw();
        try {
          const reply = await run();
          if (!reply?.ok) throw new Error(pluginErrorMessage(reply?.error));
          if (success) toast(success);
        } catch (error) {
          toast(error.message || String(error));
        }
        state.busy = "";
        await loadPlugins();
      };
      // 选择本地插件目录后安装；取消选择不改变列表。
      const installFromFolder = async () => {
        try {
          const dir = await window.freehand.plugins.pickFolder();
          if (dir) await runPluginAction("install", () => window.freehand.plugins.install(dir), "Plugin installed");
        } catch (error) {
          toast(error.message || String(error));
        }
      };
      // 设置单个权限模式：插件保持启用，仅同步受限行为。
      const setPluginPermission = async (id, capability, mode) => {
        state.busy = `permission:${id}:${capability}`;
        if (C.alive()) C.draw();
        try {
          const reply = await window.freehand.plugins.setPermission(id, capability, mode);
          if (!reply?.ok) throw new Error(pluginErrorMessage(reply?.error));
        } catch (error) {
          toast(error.message || String(error));
        }
        state.busy = "";
        await loadPlugins();
      };
      // 全局权限开关：对使用该权限的全部已安装插件统一设为允许或关闭。
      const setGlobalPermission = async (capability, mode) => {
        const users = state.installed.filter((item) => (item.permissions || []).some((p) => p.name === capability));
        state.busy = `global:${capability}`;
        if (C.alive()) C.draw();
        try {
          for (const record of users) {
            const current = (record.permissions || []).find((p) => p.name === capability)?.mode;
            if (current === mode) continue;
            const reply = await window.freehand.plugins.setPermission(record.id, capability, mode);
            if (!reply?.ok) throw new Error(pluginErrorMessage(reply?.error));
          }
        } catch (error) {
          toast(error.message || String(error));
        }
        state.busy = "";
        await loadPlugins();
      };
      // 插件主开关：切换启用与停用。
      const togglePlugin = (record, next) => {
        if (state.busy) return;
        if (next) {
          void runPluginAction(`enable:${record.id}`, () => window.freehand.plugins.enable(record.id, []), "Plugin enabled");
        } else {
          void runPluginAction(`disable:${record.id}`, () => window.freehand.plugins.disable(record.id), "Plugin disabled");
        }
      };
      // 权限模式胶囊：关闭 / 使用时提示 / 总是允许。
      const permissionModes = (record, permission) => seg(
        [["deny", "Off"], ["ask", "Ask when used"], ["allow", "Always allowed"]],
        permission.mode,
        (mode) => {
          if (state.busy || mode === permission.mode) return;
          void setPluginPermission(record.id, permission.name, mode);
        },
      );
      // 删除插件：确认后卸载并返回列表。
      const uninstallPlugin = async (record) => {
        const ok = await confirmDialog(`Uninstall ${pluginTitle(record)}?`,
          "Its files and granted capabilities are removed. Conversations are not changed.", "Uninstall", { danger: true });
        if (!ok) return;
        state.detail = null;
        void runPluginAction(`uninstall:${record.id}`, () => window.freehand.plugins.uninstall(record.id), "Plugin uninstalled");
      };
      // 计费货币选项：与计价器受支持的货币一致（只切换显示单位与符号，不做汇率换算）。
      const CURRENCY_OPTIONS = [["CNY", "¥ 人民币（CNY）"], ["USD", "$ 美元（USD）"], ["EUR", "€ 欧元（EUR）"],
        ["GBP", "£ 英镑（GBP）"], ["JPY", "¥ 日元（JPY）"], ["HKD", "HK$ 港币（HKD）"]];
      // 读取支持计价协议的插件（如计价器）的计费货币设置；其它插件不支持 pricing.state，不显示该区块。
      const loadPluginCurrency = async (record) => {
        state.currency = { id: record.id, phase: "loading", enabled: false, code: "CNY" };
        try {
          const reply = await window.freehand.plugins.call(record.id, "pricing.state", {});
          const pricing = reply?.ok ? reply.result : null;
          state.currency = { id: record.id, phase: pricing ? "ready" : "hidden",
            enabled: Boolean(pricing?.currency?.enabled), code: pricing?.currency?.code || "CNY" };
        } catch {
          state.currency = { id: record.id, phase: "hidden", enabled: false, code: "CNY" };
        }
        if (C.alive() && state.detail === record.id) C.draw();
      };
      // 保存计费货币设置并刷新详情页；权限询问由主进程的插件调用流程处理。
      const setPluginCurrency = async (record, enabled, code) => {
        state.busy = `currency:${record.id}`;
        if (C.alive()) C.draw();
        try {
          const reply = await window.freehand.plugins.call(record.id, "pricing.setCurrency",
            enabled ? { enabled: true, code } : { enabled: false });
          if (!reply?.ok) throw new Error(pluginErrorMessage(reply?.error?.code || reply?.error));
          const current = state.currency;
          state.currency = { ...current, phase: "ready", enabled, code: enabled ? code : current.code };
          toast(enabled ? "Currency saved" : "Default $ restored");
        } catch (error) {
          toast(error.message || String(error));
        }
        state.busy = "";
        if (C.alive()) C.draw();
      };
      // 插件详情：说明、主开关、逐项权限模式、计费货币（计价类插件）与卸载。
      const renderPluginDetail = (record) => {
        const title = pluginTitle(record);
        const active = record.status === "active" || record.status === "loaded";
        const busy = Boolean(state.busy);
        const back = el("button", "btn", "← Plugins");
        back.type = "button";
        back.addEventListener("click", () => { state.detail = null; C.draw(); });
        pane.append(back, el("h3", "", title));
        if (record.description) pane.append(el("p", "lede", record.description));
        pane.append(el("p", "lede hand", `${record.id} · v${record.version} · ${pluginStatusText(record.status)}`));
        const master = toggle(active, (next) => togglePlugin(record, next), `Enable ${title}`);
        master.disabled = busy;
        pane.append(card("Enabled", active ? "Plugin is running." : "Plugin is not running.", master));
        pane.append(el("h3", "", "Permissions"));
        const permissions = Array.isArray(record.permissions) ? record.permissions : [];
        for (const permission of permissions) {
          const entry = (state.catalog.capabilities || []).find((item) => item.name === permission.name);
          const row = card(entry?.title || permission.name, entry?.description || "", permissionModes(record, permission));
          row.querySelector(".what")?.append(el("span", "mono", permission.name));
          pane.append(row);
        }
        if (!permissions.length) pane.append(el("div", "card empty", "This plugin asks for no permissions."));
        // 计费货币设置：只有实现 freehand-pricing/1 的插件（如计价器）才显示。
        if (state.currency.id !== record.id) void loadPluginCurrency(record);
        if (state.currency.id === record.id && state.currency.phase === "ready") {
          const currency = state.currency;
          pane.append(el("h3", "", "Billing currency"));
          const currencySwitch = toggle(currency.enabled, (next) => {
            if (state.busy || next === currency.enabled) return;
            void setPluginCurrency(record, next, currency.code);
          }, "Enable custom currency");
          currencySwitch.disabled = busy;
          pane.append(card("Enable custom currency", "Off: costs use the default $. On: costs are shown in the currency below.", currencySwitch));
          if (currency.enabled) {
            const select = el("select");
            for (const [code, label] of CURRENCY_OPTIONS) {
              const option = el("option", "", label);
              option.value = code;
              select.append(option);
            }
            select.value = currency.code;
            select.disabled = busy;
            select.setAttribute("aria-label", "Default currency");
            select.addEventListener("change", () => void setPluginCurrency(record, true, select.value));
            pane.append(card("Default currency", "Price tables are read in this currency. Switch the symbol only; no exchange conversion.", select));
          }
        }
        pane.append(el("h3", "", "Uninstall"));
        const removeRow = el("div", "row settings-actions");
        const remove = el("button", "btn danger", "Uninstall");
        remove.type = "button";
        remove.disabled = busy;
        remove.addEventListener("click", () => void uninstallPlugin(record));
        removeRow.append(remove);
        pane.append(removeRow);
      };

      /**
       * 插件设置页宿主：从已安装插件列表生成「插件」分组条目，每个条目加载自己的 ui/index.js，
       * 宿主只提供 RPC 窄桥、提示与确认对话框，不内置插件业务界面。
       */
      class PluginSettingsHost {
        /** @param {{ alive: () => boolean, draw: () => void }} options */
        constructor({ alive, draw }) {
          this.alive = alive;
          this.draw = draw;
          /** 可用插件入口：插件 id → { label, module, loading, loadError }。 */
          this.entries = new Map();
          /** 每个插件的共享状态客户端，保证同一插件界面复用同一缓存与订阅。 */
          this.stateClients = new Map();
        }

        /** 插件启用、允许 ui.settings 且清单带 ui.entry 时提供设置入口。 */
        isEligible(record) {
          const modes = Object.fromEntries((record?.permissions ?? []).map((p) => [p.name, p.mode]));
          return Boolean(record && (record.status === "active" || record.status === "loaded")
            && record.has_settings_ui && modes["ui.settings"] === "allow");
        }

        /** 按最新安装列表重建入口表，保留已加载的插件界面模块。 */
        setRecords(records) {
          const next = new Map();
          for (const record of records) {
            if (!this.isEligible(record)) continue;
            const previous = this.entries.get(record.id);
            next.set(record.id, previous ?? { label: record.title || record.id, module: null, loading: null, loadError: "" });
            next.get(record.id).label = record.title || record.id;
          }
          this.entries = next;
        }

        /** 取某个插件的入口。 */
        entry(id) {
          return this.entries.get(id) ?? null;
        }

        /** 让全部或指定插件的界面模块失效，下一次打开时重新读取 ui/index.js（热替换）。 */
        invalidate(id = null) {
          for (const [key, entry] of this.entries) {
            if (id && key !== id) continue;
            entry.module = null;
            entry.loading = null;
            entry.loadError = "";
          }
        }

        /** 以 ES 模块动态 import 同源的插件界面资源（用一次性资源票据鉴权，避免 eval 触发 CSP）。 */
        async loadUi(id) {
          const path = `/api/plugins/${encodeURIComponent(id)}/ui/index.js`;
          const { ticket } = await api(`/api/ticket?scope=${encodeURIComponent(path)}`);
          let loaded = null;
          try {
            loaded = await import(withTicket(path, ticket));
          } catch (error) {
            throw new Error(`无法加载插件界面：${error?.message || error}`);
          }
          if (!loaded || typeof loaded.mount !== "function") throw new Error("插件界面没有导出 mount。");
          return loaded;
        }

        /** 按需加载指定插件的界面模块。 */
        ensureModule(id) {
          const entry = this.entry(id);
          if (!entry || entry.module || entry.loading) return entry?.loading ?? null;
          entry.loading = (async () => {
            try {
              entry.module = await this.loadUi(id);
              entry.loadError = "";
            } catch (error) {
              entry.loadError = error.message || String(error);
            }
            entry.loading = null;
            if (this.alive()) this.draw();
          })();
          return entry.loading;
        }

        /** 提供给插件界面的窄桥 API，含共享状态客户端与 MVVM 基类。 */
        hostApi(id) {
          if (!this.stateClients.has(id)) this.stateClients.set(id, new PluginStateClient(id));
          return {
            call: async (method, params) => {
              const reply = await window.freehand.plugins.call(id, method, params ?? {});
              if (!reply?.ok) throw new Error(typeof reply.error === "string" ? reply.error : reply?.error?.code);
              return reply.result;
            },
            toast: (message) => toast(message),
            confirm: (title, detail, action) => confirmDialog(title, detail, action, { danger: true }),
            state: this.stateClients.get(id),
            PluginStateClient,
            ViewModel,
          };
        }

        /** 把指定插件的界面挂载到当前设置页容器；加载中与失败时给出对应提示。 */
        mount(pane, id) {
          const entry = this.entry(id);
          if (!entry) { pane.append(el("p", "lede", "正在检查插件…")); return; }
          if (!entry.module) {
            if (entry.loadError) {
              pane.append(el("p", "lede warn", entry.loadError));
              const retry = el("button", "btn", "重试");
              retry.type = "button";
              retry.addEventListener("click", () => { entry.loadError = ""; void this.ensureModule(id); });
              pane.append(retry);
              return;
            }
            pane.append(el("p", "lede", "加载插件界面…"));
            void this.ensureModule(id);
            return;
          }
          try {
            entry.module.mount(pane, this.hostApi(id));
          } catch (error) {
            pane.append(el("p", "lede warn", error.message || String(error)));
          }
        }
      }

      // 类声明完成后再实例化（类声明在求值前处于 TDZ）。
    pluginSettings = new PluginSettingsHost({ alive: () => C.alive(), draw: () => C.draw() });

    function renderPluginsPage() {
          const bridge = window.freehand?.plugins;
          if (!bridge?.capabilities || !bridge?.list) {
            pane.append(el("p", "lede", "Plugins are available in the Freehand desktop app."));
            return;
          }
          if (state.phase === "idle") { void loadPlugins(); return; }
          if (state.phase === "loading") { pane.append(el("p", "lede", "Loading…")); return; }
          if (state.phase === "error") {
            pane.append(el("p", "lede warn", state.error));
            const retry = el("button", "btn", "Try again");
            retry.type = "button";
            retry.addEventListener("click", () => void loadPlugins());
            pane.append(retry);
            return;
          }
          const { installed } = state;
          const detail = state.detail ? installed.find((item) => item.id === state.detail) : null;
          if (detail) { renderPluginDetail(detail); return; }
          const install = el("button", "btn", state.busy === "install" ? "Installing…" : "Install from folder…");
          install.type = "button";
          install.disabled = Boolean(state.busy);
          install.addEventListener("click", () => void installFromFolder());
          const reload = el("button", "btn", state.busy === "reload" ? "Reloading…" : "Reload plugins");
          reload.type = "button";
          reload.title = "Reload plugin files from their source folders and restart enabled plugins";
          reload.disabled = Boolean(state.busy);
          reload.addEventListener("click", () => void reloadPlugins());
          // 标题与操作按钮同一行：标题靠左，按钮靠右对齐，占用设置页统一的 section-head 间距。
          const installRow = el("div", "section-head");
          const installTools = el("div", "section-tools");
          installTools.append(install, reload);
          installRow.append(el("h3", "", "Installed"), installTools);
          pane.append(installRow);
          if (!installed.length) pane.append(el("div", "card empty", "No plugins installed yet."));
          for (const record of installed) {
            const active = record.status === "active" || record.status === "loaded";
            const control = toggle(active, (next) => togglePlugin(record, next), `Enable ${pluginTitle(record)}`);
            control.disabled = Boolean(state.busy);
            control.addEventListener("click", (event) => event.stopPropagation());
            const row = card(pluginTitle(record), "", control);
            const what = row.querySelector(".what");
            if (record.description) what.append(el("span", "", record.description));
            const meta = `${pluginStatusText(record.status)} · v${record.version}`
              + (record.last_error ? ` · ${record.last_error}` : "");
            what.append(el("span", "hand", meta));
            row.classList.add("plugin-row");
            row.title = "Open plugin details";
            row.addEventListener("click", () => { state.detail = record.id; draw(); });
            pane.append(row);
          }
      }
      function renderPermissionsPage() {
          const bridge = window.freehand?.plugins;
          if (!bridge?.capabilities || !bridge?.list) {
            pane.append(el("p", "lede", "Plugins are available in the Freehand desktop app."));
            return;
          }
          if (state.phase === "idle") { void loadPlugins(); return; }
          if (state.phase === "loading") { pane.append(el("p", "lede", "Loading…")); return; }
          if (state.phase === "error") {
            pane.append(el("p", "lede warn", state.error));
            const retry = el("button", "btn", "Try again");
            retry.type = "button";
            retry.addEventListener("click", () => void loadPlugins());
            pane.append(retry);
            return;
          }
          const { catalog, installed } = state;
          const busy = Boolean(state.busy);
          pane.append(el("h3", "", "Permissions"));
          pane.append(el("p", "lede", "A switch applies to every installed plugin that asks for this permission. "
            + "Open a plugin to choose Off, Ask when used or Always allowed."));
          const table = el("table", "perm-table");
          const thead = el("thead");
          const headRow = el("tr");
          for (const label of ["Permission", "Description", "Used by", "On"]) headRow.append(el("th", "", label));
          thead.append(headRow);
          const tbody = el("tbody");
          for (const cap of catalog.capabilities) {
            const users = installed.filter((record) => (record.permissions || []).some((p) => p.name === cap.name));
            const on = users.some((record) => (record.permissions || []).some((p) => p.name === cap.name && p.mode === "allow"));
            const unimplemented = cap.binding === "unimplemented";
            const tr = el("tr");
            tr.classList.toggle("off", !users.length || unimplemented);
            const nameCell = el("td");
            nameCell.append(el("b", "", cap.title || cap.name), el("small", "mono", cap.name));
            const descCell = el("td", "", cap.description);
            const usersCell = el("td");
            for (const record of users) {
              const link = el("button", "linklike", pluginTitle(record));
              link.type = "button";
              link.title = "Open plugin details";
              link.addEventListener("click", () => {
                C.setTab("plugins");
                state.detail = record.id;
                page.scrollTop = 0;
                draw();
              });
              usersCell.append(link);
            }
            if (!users.length) usersCell.append(el("span", "hand", "—"));
            const switchCell = el("td", "switch-cell");
            const control = toggle(on, (next) => {
              if (busy) return;
              void setGlobalPermission(cap.name, next ? "allow" : "deny");
            }, `Allow ${cap.title || cap.name}`);
            control.disabled = busy || unimplemented || !users.length;
            switchCell.append(control);
            tr.append(nameCell, descCell, usersCell, switchCell);
            tbody.append(tr);
          }
          table.append(thead, tbody);
          pane.append(table);
      }

      // 动态「插件」分组：每个启用且允许 ui.settings 的插件一项，点击进入插件自己的界面。
      const refreshPluginTabs = async () => {
        let records = [];
        try {
          const reply = await window.freehand?.plugins?.list?.();
          records = reply?.ok ? (reply.result ?? []) : [];
        } catch { records = []; }
        pluginSettings.setRecords(records);
        for (const node of nav.querySelectorAll(".plugins-group, [data-tab^='plugin:']")) node.remove();
        for (const option of [...select.options]) if (option.value.startsWith(PLUGIN_TAB_PREFIX)) option.remove();
        const entries = [...pluginSettings.entries.entries()];
        if (entries.length) {
          const heading = el("h3", "settings-group plugins-group", "插件");
          const anchor = nav.querySelector('[data-tab="permissions"]');
          if (anchor) anchor.after(heading); else nav.append(heading);
          let cursor = heading;
          for (const [id, entry] of entries) {
            const tabId = `${PLUGIN_TAB_PREFIX}${id}`;
            const button = el("button", "", entry.label);
            button.type = "button";
            button.dataset.tab = tabId;
            button.addEventListener("click", () => { C.setTab(tabId); C.clearConfirming(); page.scrollTop = 0; C.draw(); void refreshPluginTabs(); });
            cursor.after(button);
            cursor = button;
            const option = el("option", "", entry.label);
            option.value = tabId;
            select.append(option);
          }
        }
        const activePluginTab = pluginTabOf(C.getTab());
        if (activePluginTab && !pluginSettings.entry(activePluginTab)) C.setTab("defaults");
        if (alive()) C.draw();
      };

    return {
      // 插件页签的标题与说明（非插件页签返回 null，由 app.js 回退到官方 SETTINGS_HEADS）。
      head(tab) {
        const pluginTab = pluginTabOf(tab);
        return pluginTab ? [pluginSettings.entry(pluginTab)?.label ?? "插件", "由插件提供的设置页面。"] : null;
      },
      // 插件页签挂载插件自己的界面；返回是否已处理。
      handleTab(tab, target) {
        const pluginTab = pluginTabOf(tab);
        if (!pluginTab) return false;
        pluginSettings.mount(target, pluginTab);
        return true;
      },
      // 把 Plugins / Permissions 两个页面注册进官方 panes 表。
      extendPanes(panes) {
        panes.plugins = renderPluginsPage;
        panes.permissions = renderPermissionsPage;
      },
      // 刷新动态「插件」分组（在设置页切换或插件操作后调用）。
      refreshTabs() { void refreshPluginTabs(); },
    };
  }

  // 工作台面板接管：按已安装列表找启用、允许 ui.panel 且声明了该面板的插件，动态 import 其 ui 模块并调用 panel(key, host)。
  // 返回 true 表示已由插件绘制；任何失败返回 false，回退官方默认面板。
  const panelModules = new Map();
  async function loadPanelModule(record) {
    const cacheKey = `${record.id}@${record.sha256 || record.version || ""}`;
    if (panelModules.has(cacheKey)) return panelModules.get(cacheKey);
    const path = `/api/plugins/${encodeURIComponent(record.id)}/ui/index.js`;
    const { ticket } = await api(`/api/ticket?scope=${encodeURIComponent(path)}`);
    const loaded = await import(withTicket(path, ticket));
    panelModules.set(cacheKey, loaded);
    return loaded;
  }
  async function renderWorkbenchPanel(key, body) {
    const bridge = window.freehand?.plugins;
    if (!bridge?.list) return false;
    try {
      const reply = await bridge.list();
      if (!reply?.ok) return false;
      const record = (reply.result || []).find((item) => {
        if (!(item.status === "active" || item.status === "loaded")) return false;
        const modes = Object.fromEntries((item.permissions || []).map((p) => [p.name, p.mode]));
        return Array.isArray(item.ui_panels) && item.ui_panels.includes(key) && modes["ui.panel"] === "allow";
      });
      if (!record) return false;
      const module = await loadPanelModule(record);
      const draw = module.panel || module.renderPanel;
      if (typeof draw !== "function") return false;
      // 用量数据由 Zig sidecar 解析 journal 并聚合（usage.query），页面只渲染返回结果。
      const host = {
        usage: async (params = {}) => {
          const reply = await window.freehand.plugins.call(record.id, "usage.query", params);
          if (!reply?.ok) throw new Error(typeof reply.error === "string" ? reply.error : reply?.error?.code || "UsageQueryFailed");
          return reply.result;
        },
        // 只读会话索引方法白名单（Zig sidecar 投影缓存：列表/搜索零日志读取）。
        call: async (method, params = {}) => {
          if (!["sessions.list", "sessions.search"].includes(method)) throw new Error("MethodNotAllowed");
          const reply = await window.freehand.plugins.call(record.id, method, params);
          if (!reply?.ok) throw new Error(typeof reply.error === "string" ? reply.error : reply?.error?.code || "SessionsQueryFailed");
          return reply.result;
        },
        toast: (message) => toast(message),
      };
      const view = await draw(key, host);
      if (!view) return false;
      body.replaceChildren(view);
      return true;
    } catch (error) {
      console.warn("[freehand-plugins] panel override failed:", error);
      return false;
    }
  }


  // 渲染 Hook 宿主（ui.render_hook）：按已安装列表找启用且允许该能力的插件，加载其界面模块并调用 renderHook(host)，
  // 为官方界面提供消息渲染、查找前、代码高亮、抽屉关闭等通用时机；任何失败回退官方行为。
  const renderHookState = { hook: null, recordKey: "", loading: null };

  /** 动态 import 插件的界面模块（一次性资源票据鉴权，避免 eval）。 */
  async function importPluginUi(record) {
    const path = `/api/plugins/${encodeURIComponent(record.id)}/ui/index.js`;
    const { ticket } = await api(`/api/ticket?scope=${encodeURIComponent(path)}`);
    return import(withTicket(path, ticket));
  }

  /** 重新查找合格插件并重建渲染 Hook；插件停用、卸载或权限关闭时释放 Hook。 */
  async function refreshRenderHooks() {
    if (!window.freehand?.plugins?.list) return;
    if (renderHookState.loading) return renderHookState.loading;
    renderHookState.loading = (async () => {
      try {
        const reply = await window.freehand.plugins.list();
        const records = reply?.ok && Array.isArray(reply.result) ? reply.result : [];
        const record = records.find((item) => {
          if (!(item.status === "active" || item.status === "loaded")) return false;
          const modes = Object.fromEntries((item.permissions || []).map((p) => [p.name, p.mode]));
          return item.requires?.["ui.render_hook"] && modes["ui.render_hook"] === "allow";
        });
        const key = record ? `${record.id}@${record.version || record.sha256 || ""}` : "";
        if (!record) {
          renderHookState.hook?.dispose?.();
          renderHookState.hook = null;
          renderHookState.recordKey = "";
          return;
        }
        if (key === renderHookState.recordKey && renderHookState.hook) return;
        renderHookState.hook?.dispose?.();
        renderHookState.hook = null;
        const module = await importPluginUi(record);
        if (typeof module.renderHook !== "function") return;
        const host = {
          id: record.id,
          stateGet: async (namespace) => {
            const reply2 = await window.freehand.plugins.stateGet(record.id, namespace);
            if (!reply2?.ok) throw new Error(typeof reply2?.error === "string" ? reply2.error : reply2?.error?.code || "StateReadFailed");
            return reply2.result ?? null;
          },
          stateSet: async (namespace, value, expectedRevision) => {
            const reply2 = await window.freehand.plugins.stateSet(record.id, namespace, value, expectedRevision);
            if (!reply2?.ok) throw new Error(typeof reply2?.error === "string" ? reply2.error : reply2?.error?.code || "StateWriteFailed");
            return reply2.result ?? null;
          },
          toast: (message) => toast(message),
        };
        const hook = module.renderHook(host);
        await hook.init?.();
        renderHookState.hook = hook;
        renderHookState.recordKey = key;
      } catch (error) {
        console.warn("[freehand-plugins] render hook unavailable:", error);
        renderHookState.hook?.dispose?.();
        renderHookState.hook = null;
        renderHookState.recordKey = "";
      } finally {
        renderHookState.loading = null;
      }
    })();
    return renderHookState.loading;
  }

  // 官方文件只通过该门面调用渲染钩子；没有合格插件时全部退化为官方原样。
  window.FreeHandRenderHooks = {
    refresh: () => void refreshRenderHooks(),
    message: (node, text) => {
      try { return Boolean(renderHookState.hook?.message?.(node, text)); } catch { return false; }
    },
    beforeFind: (scope) => {
      try { renderHookState.hook?.beforeFind?.(scope); } catch { /* 钩子异常不影响查找 */ }
    },
    code: (code, lang) => {
      try { return renderHookState.hook?.code?.(code, lang); } catch { return undefined; }
    },
    drawerClosed: () => {
      try { renderHookState.hook?.drawerClosed?.(); } catch { /* 钩子异常不影响关闭 */ }
    },
    handleStateChange: (change) => {
      if (change?.namespace && change.namespace !== "performance.settings") return;
      // 开关变更后必须销毁并按最新快照重建渲染 Hook（同一插件版本 key 相同，不能直接跳过）。
      renderHookState.hook?.dispose?.();
      renderHookState.hook = null;
      renderHookState.recordKey = "";
      void refreshRenderHooks();
    },
  };

  window.FreeHandPlugins = { install, extendSettings, attachSettings, renderWorkbenchPanel,
    isPluginTab: (tab) => pluginTabOf(tab) !== null };
})();
