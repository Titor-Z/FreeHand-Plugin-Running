// FreeHand-Plugin-Running 模型选框适配层（本地新增文件，见 FreeHand-Plugin-Running/docs/UPSTREAM.md）。
// 声明 ui.model_picker 的插件启用时，接管输入框上的模型选框：一个统一列表展示所有连接的模型，
// 按连接分组、顶部搜索、骨架屏、分组滚动到视口才拉取模型、关闭时释放弹层与观察器；悬浮卡片显示
// 思考强度与上下文窗口并可直接切换（写入插件偏好）；底部入口打开插件的批量偏好对话框。
// 插件未启用、无权限或加载失败时全部方法为空操作，恢复官方模型选框。
(function () {
  "use strict";

  const WINDOW_TICKS = [200000, 400000, 512000, 1000000, 2000000];
  const EFFORT_TEXT = { low: "低", medium: "中", high: "高", xhigh: "超高", max: "最高", persistent: "持久", none: "关闭" };
  const CHUNK = 40;                             // 每次懒渲染的模型行数

  /** 上下文窗口刻度文案：200K / 512K / 1M。 */
  function windowText(tokens) {
    const value = Number(tokens) || 0;
    if (value >= 1000000) return `${+(value / 1000000).toFixed(1)}M`;
    if (value >= 1000) return `${Math.round(value / 1000)}K`;
    return String(value);
  }

  /** 生成模型上限以内的窗口刻度（常用档位 + 上限本身）。 */
  function windowTicks(limit) {
    const cap = Number(limit) || 0;
    if (cap <= 0) return [];
    const ticks = WINDOW_TICKS.filter((tick) => tick < cap);
    ticks.push(cap);
    return ticks;
  }

  /** 选框与悬浮卡片的样式：只注入一次（CSP 禁止内联 style 标签）。 */
  let pickerSheet = null;
  function installPickerStyles() {
    if (pickerSheet || typeof CSSStyleSheet === "undefined") return;
    pickerSheet = new CSSStyleSheet();
    pickerSheet.replaceSync(`
      .pop.mp-picker { width: min(430px, calc(100vw - 16px)); padding: 6px; display: flex; flex-direction: column; gap: 4px; }
      .mp-picker input.mp-search { width: 100%; padding: 7px 10px; border: 1px solid var(--hair); border-radius: var(--radius-s);
        background: var(--bg); color: var(--ink); }
      .mp-picker input.mp-search:focus { outline: none; border-color: var(--muted); box-shadow: var(--ring); }
      .mp-picker .mp-list { flex: 1 1 auto; min-height: 0; overflow-y: auto; overscroll-behavior: contain;
        display: flex; flex-direction: column; gap: 2px; }
      .mp-picker .mp-footer, .mp-picker .mp-search { flex: none; }
      .mp-picker .mp-group-title { padding: 8px 10px 3px; color: var(--muted); font-size: var(--text-s); font-weight: 500;
        position: sticky; top: 0; background: var(--raised); z-index: 1; }
      .mp-picker .mp-row { display: flex; align-items: center; gap: 8px; width: 100%; padding: 7px 10px; border-radius: var(--radius-s);
        text-align: left; color: var(--ink); font: inherit; }
      .mp-picker .mp-row:hover, .mp-picker .mp-row.on { background: var(--hover); }
      .mp-picker .mp-row.current { font-weight: 600; }
      .mp-picker .mp-row .mp-name { flex: 1; min-width: 0; overflow: hidden; text-overflow: ellipsis; white-space: nowrap; }
      .mp-picker .mp-row .mp-badge { font-size: var(--text-xs); color: var(--muted); padding: 1px 6px; border-radius: var(--radius-full);
        background: var(--fill); flex: none; }
      .mp-picker .mp-row .mp-check { color: var(--ok); flex: none; display: inline-flex; }
      .mp-picker .mp-row.disabled { opacity: .5; }
      .mp-picker .mp-empty { padding: 10px; color: var(--muted); font-size: var(--text-m); }
      .mp-picker .mp-skeleton { padding: 4px 10px; display: flex; flex-direction: column; gap: 8px; }
      .mp-picker .mp-skeleton i { display: block; height: 12px; border-radius: var(--radius-full);
        background: linear-gradient(90deg, var(--fill) 25%, var(--hover) 37%, var(--fill) 63%); background-size: 400% 100%;
        animation: mp-shimmer 1.4s ease infinite; }
      .mp-picker .mp-skeleton i:nth-child(2n) { width: 62%; }
      @keyframes mp-shimmer { 0% { background-position: 100% 0; } 100% { background-position: 0 0; } }
      .mp-picker .mp-more { padding: 6px 10px; color: var(--faint); font-size: var(--text-s); }
      .mp-picker .mp-footer { display: flex; gap: 6px; border-top: 1px solid var(--hair); padding-top: 4px; }
      .mp-picker .mp-config { display: flex; align-items: center; gap: 8px; width: 100%; padding: 8px 10px; color: var(--ink);
        border-radius: var(--radius-s); text-align: left; font: inherit; }
      .mp-picker .mp-config:hover { background: var(--hover); }
      .mp-picker .mp-detail { position: absolute; right: calc(100% + 16px); top: 0; width: 320px; padding: 14px 16px;
        border: 1px solid var(--hair); border-radius: var(--radius-l); background: var(--raised); box-shadow: var(--shadow);
        color: var(--ink); display: flex; flex-direction: column; gap: 8px; z-index: 3; }
      .mp-picker .mp-detail.right { right: auto; left: calc(100% + 16px); }
      .mp-picker .mp-detail h3 { margin: 0; font-size: var(--text-xl); font-weight: 600; display: flex; align-items: center;
        gap: 8px; flex-wrap: wrap; }
      .mp-picker .mp-detail .mp-id { color: var(--muted); font-size: var(--text-s); word-break: break-all; }
      .mp-picker .mp-detail .mp-tag { font-size: var(--text-xs); color: var(--ok); border: 1px solid color-mix(in srgb, var(--ok) 40%, transparent);
        border-radius: var(--radius-full); padding: 1px 6px; font-weight: 500; }
      .mp-picker .mp-detail .mp-prop { display: flex; align-items: center; justify-content: space-between; gap: 12px;
        padding: 8px 0; border-top: 1px solid var(--hair); font-size: var(--text-m); }
      .mp-picker .mp-detail .mp-prop > span:first-child { flex: none; white-space: nowrap; }
      .mp-picker .mp-detail .mp-prop .mp-value { color: var(--muted); display: inline-flex; align-items: center; gap: 4px; }
      .mp-picker .mp-detail .mp-prop button.mp-choice { color: var(--muted); font: inherit; display: inline-flex; align-items: center;
        gap: 4px; white-space: nowrap; flex: none; width: auto; padding: 2px 6px; border-radius: var(--radius-s); }
      .mp-picker .mp-detail .mp-prop button.mp-choice:hover { background: transparent; color: var(--ink); }
      .mp-picker .mp-detail .mp-prop button.mp-choice:hover { color: var(--ink); }
      .mp-picker .mp-detail .mp-options { display: flex; flex-wrap: wrap; gap: 6px; padding: 2px 0 8px; }
      .mp-picker .mp-detail .mp-option { display: inline-flex; width: auto; flex: none; justify-content: center;
        padding: 4px 10px; gap: 4px; border: 1px solid var(--hair); border-radius: var(--radius-full);
        font-size: var(--text-s); color: var(--soft); background: var(--bg); }
      .mp-picker .mp-detail .mp-option:hover { background: var(--hover); }
      .mp-picker .mp-detail .mp-option.on { border-color: var(--ok); color: var(--ok); }
    `);
    document.adoptedStyleSheets = [...document.adoptedStyleSheets, pickerSheet];
  }

  /** 适配层单例：缓存插件控制器与偏好快照，接管统一模型选框并协调会话状态。 */
  class ModelPickerAdapter {
    constructor() {
      this.ops = null;
      this.controller = null;
      this.pluginId = null;
      this.recordKey = "";
      this.prefs = null;
      this.loading = null;
      this.reconciled = "";
      this.reconciling = false;
      this.writing = Promise.resolve();
      this.picker = null;                        // 当前打开的选框状态；关闭即释放
    }

    /** 注入宿主操作集合（由 app.js 的哨兵钩子调用）。 */
    attach(ops) {
      this.ops = ops;
      void this.refresh();
    }

    /** 重新查找插件并刷新偏好快照；返回偏好是否变化。 */
    async refresh() {
      if (!this.ops || !window.freehand?.plugins?.list) return false;
      if (this.loading) return this.loading;
      this.loading = this.reload().then(async (changed) => {
        const state = this.ops?.view?.().state;
        if (state && this.controller) await this.reconcile(state);
        if (changed && state) this.ops?.drawModel?.();
        return changed;
      }).catch((error) => {
        console.warn("[freehand-plugins] model picker plugin unavailable:", error);
        this.reset();
        return Boolean(this.prefs);
      }).finally(() => { this.loading = null; });
      return this.loading;
    }

    /** 读取插件列表，加载合格插件的界面模块并读取最新偏好。 */
    async reload() {
      const reply = await window.freehand.plugins.list();
      const records = reply?.ok && Array.isArray(reply.result) ? reply.result : [];
      const record = records.find((item) => {
        if (!(item.status === "active" || item.status === "loaded")) return false;
        const modes = Object.fromEntries((item.permissions || []).map((p) => [p.name, p.mode]));
        return item.has_ui_entry && item.requires?.["ui.model_picker"] && modes["ui.model_picker"] === "allow";
      });
      if (!record) {
        const had = Boolean(this.controller || this.prefs);
        this.reset();
        return had;
      }
      const key = `${record.id}@${record.version || record.sha256 || ""}`;
      if (key !== this.recordKey || !this.controller) {
        const path = `/api/plugins/${encodeURIComponent(record.id)}/ui/index.js`;
        const { ticket } = await this.ops.api(`/api/ticket?scope=${encodeURIComponent(path)}`);
        const module = await import(this.ops.withTicket(path, ticket));
        if (typeof module.modelPicker !== "function") throw new Error("插件界面没有导出 modelPicker。");
        this.controller = module.modelPicker(this.pluginHost(record.id));
        this.pluginId = record.id;
        this.recordKey = key;
        this.prefs = null;
      }
      const before = JSON.stringify(this.prefs);
      this.prefs = await this.controller.load();
      return before !== JSON.stringify(this.prefs);
    }

    /** 构造给插件控制器的窄桥：仅插件自己的共享状态读写与提示。 */
    pluginHost(pluginId) {
      return {
        id: pluginId,
        stateGet: async (namespace) => {
          const reply = await window.freehand.plugins.stateGet(pluginId, namespace);
          if (!reply?.ok) throw new Error(typeof reply?.error === "string" ? reply.error : reply?.error?.code || "StateReadFailed");
          return reply.result ?? null;
        },
        stateSet: async (namespace, value, expectedRevision) => {
          const reply = await window.freehand.plugins.stateSet(pluginId, namespace, value, expectedRevision);
          if (!reply?.ok) throw new Error(typeof reply?.error === "string" ? reply.error : reply?.error?.code || "StateWriteFailed");
          return reply.result ?? null;
        },
        toast: (message) => this.ops?.toast?.(message),
      };
    }

    /** 清空插件控制器与偏好缓存（插件停用/卸载/无权限时恢复官方行为）。 */
    reset() {
      this.controller = null;
      this.pluginId = null;
      this.recordKey = "";
      this.prefs = null;
      this.reconciled = "";
      this.closePicker();
    }

    /** 过滤模型列表：隐藏未显示的模型；当前使用中的模型始终保留。 */
    filterList(connection, available, current) {
      if (!this.controller || !this.prefs) return;
      for (const name of [...available]) {
        if (name !== current && this.controller.hidden(this.prefs, connection, name)) available.delete(name);
      }
    }

    /** 取某连接某模型的偏好；插件未启用或没有记录返回 null。 */
    preference(connection, model) {
      if (!this.controller || !this.prefs) return null;
      return this.controller.preference(this.prefs, connection, model);
    }

    /** 选中模型后应用其偏好（思考强度与上下文窗口）：新会话页写入草稿，已有会话写会话配置。 */
    async applyModel(connection, model) {
      if (!this.ops) return;
      const pref = this.preference(connection, model);
      if (!pref || connection !== this.ops.pickerConnection()) return;
      try {
        const offered = this.ops.effortsFor(model) || [];
        const effort = pref.effort && offered.length ? this.ops.fitEffort(pref.effort, offered) : null;
        const targetWindow = Number.isInteger(pref.window) && pref.window > 0 ? pref.window : null;
        const state = this.ops.view().state;
        if (!state) {
          if (effort && effort !== this.ops.effortNow()) this.ops.chooseNext("reasoning_effort", effort);
          const next = this.ops.view();
          const windowNow = next.next?.context_window ?? next.overview?.context_window;
          if (targetWindow && targetWindow !== windowNow) this.ops.chooseNext("context_window", targetWindow);
          return;
        }
        const changes = [];
        if (effort && effort !== this.ops.effortNow()) changes.push(["reasoning_effort", effort]);
        const windowNow = state.pending?.context_window ?? state.context_window;
        if (targetWindow && targetWindow !== windowNow) changes.push(["context_window", targetWindow]);
        for (const [key, value] of changes) await this.ops.applyConfig(key, value);
      } catch (error) {
        console.warn("[freehand-plugins] apply model preference failed:", error);
      }
    }

    /** 写回某模型偏好（详情卡片或手动切换思考强度）：只合并给定字段，空值表示删除。 */
    async setPreference(connection, model, patch) {
      if (!this.controller || !this.prefs) return;
      const next = structuredClone(this.prefs);
      const connections = (next.connections ||= {});
      const models = (connections[connection] ||= {});
      const entry = { ...(models[model] || {}) };
      for (const [key, value] of Object.entries(patch)) {
        if (value == null) delete entry[key];
        else entry[key] = value;
      }
      if (Object.keys(entry).length) models[model] = entry;
      else delete models[model];
      if (!Object.keys(models).length) delete connections[connection];
      const previous = this.prefs;
      this.prefs = next;
      this.writing = this.writing.then(async () => {
        try {
          await this.controller.save(next);
        } catch (error) {
          this.prefs = previous;
          console.warn("[freehand-plugins] save model preference failed:", error);
        }
      });
      await this.writing;
      this.reconciled = "";
    }

    /** 手动切换思考强度后写回该模型偏好。 */
    async rememberEffort(connection, model, effort) {
      if (!this.controller || !this.prefs || !effort) return;
      await this.setPreference(connection, model, { effort });
    }

    // ---- 统一模型选框（插件启用时接管） -------------------------------------------------------------------------- #

    /** 插件启用且偏好就绪时接管模型选框；返回是否已接管。 */
    takeoverPicker(anchor) {
      if (!this.ops || !this.controller || !this.prefs) return false;
      try {
        this.openPicker(anchor).catch((error) => {
          console.warn("[freehand-plugins] model picker failed:", error);
          this.closePicker();
        });
        return true;
      } catch (error) {
        console.warn("[freehand-plugins] model picker failed:", error);
        return false;
      }
    }

    /** 关闭当前选框并释放观察器、DOM 与模型缓存。 */
    closePicker() {
      const picker = this.picker;
      this.picker = null;
      if (!picker) return;
      picker.observer?.disconnect();
      picker.pop?.remove();
    }

    /** 打开统一模型列表：先画搜索框与骨架屏，再并行取连接与当前连接模型，其余分组滚动到视口才拉取。 */
    async openPicker(anchor) {
      const ops = this.ops;
      installPickerStyles();
      ops.beginMenu(anchor);
      const pop = document.createElement("div");
      pop.className = "pop models mp-picker";
      pop.setAttribute("role", "dialog");
      pop.setAttribute("aria-label", "模型");
      const search = document.createElement("input");
      search.className = "mp-search";
      search.type = "search";
      search.placeholder = "搜索模型…";
      search.setAttribute("aria-label", "搜索模型");
      search.autocomplete = "off";
      const list = document.createElement("div");
      list.className = "mp-list";
      const detail = document.createElement("div");
      detail.className = "mp-detail";
      detail.hidden = true;
      const footer = document.createElement("div");
      footer.className = "mp-footer";
      const config = document.createElement("button");
      config.type = "button";
      config.className = "mp-config";
      config.textContent = "配置模型偏好…";
      footer.append(config);
      pop.append(search, list, detail, footer);

      const picker = {
        pop, anchor, search, list, detail, footer,
        groups: [], loaded: new Map(), observer: null, active: null, rows: [], detailFor: null, sign: 0,
      };
      this.picker = picker;
      document.body.append(pop);
      this.placePicker(pop, anchor);
      ops.watchMenu(pop, anchor);
      const baseCleanup = pop._cleanup;
      pop._cleanup = () => { baseCleanup?.(); picker.observer?.disconnect(); picker.observer = null; if (picker.hideTimer) clearTimeout(picker.hideTimer); picker.hideTimer = null; if (this.picker === picker) this.picker = null; };

      picker.observer = new IntersectionObserver((entries) => {
        for (const entry of entries) {
          if (!entry.isIntersecting) continue;
          const target = entry.target;
          if (target.dataset.group) void this.loadGroup(picker, target.dataset.group);
          if (target.dataset.more) this.showMore(picker, target.dataset.more);
        }
      }, { root: list, rootMargin: "160px 0px" });

      config.addEventListener("click", () => {
        const group = this.currentGroup(picker);
        ops.closeMenus();
        if (group) void this.openManagerForGroup(group);
      });
      search.addEventListener("input", () => {
        picker.filterText = search.value.trim().toLowerCase();
        this.renderPicker(picker);
        if (picker.filterText) for (const group of picker.groups) if (!picker.loaded.has(group.id)) void this.loadGroup(picker, group.id);
      });
      search.addEventListener("keydown", (event) => this.onPickerKey(picker, event));
      list.addEventListener("keydown", (event) => this.onPickerKey(picker, event));
      list.addEventListener("scroll", () => {
        if (!picker.detailFor) return;
        const active = picker.rows.find((r) => r.group.id === picker.detailFor.connection && r.model === picker.detailFor.model);
        if (active) {
          picker.detailRow = active.row;
          this.placeDetail(picker);
        }
      }, { passive: true });
      const cancelHide = () => {
        if (picker.hideTimer) clearTimeout(picker.hideTimer);
        picker.hideTimer = null;
      };
      const scheduleHide = () => {
        cancelHide();
        picker.hideTimer = setTimeout(() => {
          picker.hideTimer = null;
          if (this.picker !== picker) return;
          picker.detail.hidden = true;
          picker.detailFor = null;
          picker.detailRow = null;
          for (const row of picker.list.querySelectorAll(".mp-row.on")) row.classList.remove("on");
        }, 280);
      };
      picker.cancelHide = cancelHide;
      pop.addEventListener("pointerleave", scheduleHide);
      detail.addEventListener("pointerenter", cancelHide);
      detail.addEventListener("pointerleave", scheduleHide);
      pop.addEventListener("keydown", (event) => {
        if (event.key === "Escape") {
          event.preventDefault();
          event.stopPropagation();
          ops.endMenu?.();
        }
      });

      this.renderPicker(picker);                 // 打开立即显示骨架屏
      search.focus({ preventScroll: true });
      await this.loadConnections(picker);
    }

    /** 弹层定位：按锚点位置固定在模型按钮上方或下方，限定高度让列表内部滚动，内容变化不溢出窗口。 */
    placePicker(pop, anchor) {
      const box = anchor.getBoundingClientRect();
      const spaceAbove = box.top - 12;
      const spaceBelow = innerHeight - box.bottom - 12;
      // 空间大的一侧优先；下方足够放下估算高度时用下方，否则用上方（输入框在底部通常走上方）。
      const above = spaceAbove > spaceBelow;
      const room = Math.max(140, Math.min(560, above ? spaceAbove : spaceBelow));
      pop.style.maxHeight = `${room}px`;
      const left = Math.min(Math.max(box.right - 430, 8), innerWidth - 430 - 8);
      pop.style.left = `${Math.max(8, left)}px`;
      if (above) {
        pop.style.top = "auto";
        pop.style.bottom = `${innerHeight - box.top + 6}px`;
      } else {
        pop.style.bottom = "auto";
        pop.style.top = `${box.bottom + 6}px`;
      }
      pop.querySelector(".mp-detail")?.classList.toggle("right", left < 320);
    }

    /** 读取连接列表并初始化分组；当前连接优先。 */
    async loadConnections(picker) {
      const ops = this.ops;
      let items = [];
      try {
        const data = await ops.api("/api/workbench/connections");
        items = Array.isArray(data?.items) ? data.items : [];
      } catch (error) {
        console.warn("[freehand-plugins] load connections failed:", error);
      }
      if (this.picker !== picker) return;
      const current = ops.pickerConnection();
      const usable = items.filter((item) => item.credential?.ready || item.config?.provider === "openai-chat");
      const ordered = usable.slice().sort((a, b) => (a.id === current ? -1 : 0) - (b.id === current ? -1 : 0));
      picker.groups = ordered.map((item) => ({ id: item.id, name: item.name || item.id, item, data: null, status: "idle", shown: CHUNK }));
      picker.connectionName = (id) => picker.groups.find((g) => g.id === id)?.name || id;
      this.renderPicker(picker);
      if (!picker.groups.length) return;
      // 当前连接（或第一条可用连接）立即加载，其余交给 IntersectionObserver。
      const first = picker.groups.find((g) => g.id === current) || picker.groups[0];
      if (first) await this.loadGroup(picker, first.id);
    }

    /** 拉取某个连接的模型列表（加载中显示骨架屏，失败在组内提示）。 */
    async loadGroup(picker, id) {
      if (!picker || this.picker !== picker) return null;
      if (picker.loaded.has(id)) return picker.loaded.get(id);
      const group = picker.groups.find((g) => g.id === id);
      if (!group) return null;
      const promise = (async () => {
        group.status = "loading";
        this.renderPicker(picker);
        try {
          const data = group.id === this.ops.pickerConnection()
            ? await this.ops.fetchModels()
            : await this.ops.api(this.ops.withCwd(`/api/models?connection=${encodeURIComponent(group.id)}`));
          group.data = {
            models: Array.isArray(data.models) ? data.models : [],
            efforts: data.efforts || {},
            contextWindows: data.context_windows || {},
          };
          group.status = "done";
        } catch (error) {
          group.status = "error";
          group.error = error?.message || String(error);
          group.data = { models: [], efforts: {}, contextWindows: {} };
        }
        if (this.picker === picker) this.renderPicker(picker);
        return group.data;
      })();
      picker.loaded.set(id, promise);
      return promise;
    }

    /** 当前连接分组（用于底部偏好配置与详情卡片）。 */
    currentGroup(picker) {
      const current = this.ops.pickerConnection();
      return picker.groups.find((g) => g.id === current) || picker.groups.find((g) => g.status === "done") || picker.groups[0] || null;
    }

    /** 按筛选词与已加载数据渲染分组：未加载分组画骨架屏，行数按块懒渲染。 */
    renderPicker(picker) {
      if (this.picker !== picker) return;
      const q = picker.filterText || "";
      const list = picker.list;
      list.replaceChildren();
      picker.rows = [];
      const ops = this.ops;
      const currentConnection = ops.pickerConnection();
      const currentModel = ops.modelNow();
      const needle = q;
      if (!picker.groups.length) {
        const sk = this.skeleton();
        list.append(sk);
        return;
      }
      for (const group of picker.groups) {
        const visible = group.status === "done"
          ? this.visibleModels(group, currentConnection === group.id ? currentModel : null)
          : [];
        const matched = visible.filter((model) => !q || `${model} ${ops.modelLabel(model)} ${group.name}`.toLowerCase().includes(q));
        if (q && group.status === "done" && !matched.length) continue;
        const heading = document.createElement("div");
        heading.className = "mp-group-title";
        heading.textContent = group.name;
        list.append(heading);
        if (group.status === "error") {
          const row = document.createElement("div");
          row.className = "mp-empty";
          row.textContent = group.error || "模型列表读取失败";
          list.append(row);
          continue;
        }
        if (group.status !== "done") {
          const sk = this.skeleton();
          sk.dataset.group = group.id;
          list.append(sk);
          picker.observer?.observe(sk);
          continue;
        }
        if (!visible.length) {
          const row = document.createElement("div");
          row.className = "mp-empty";
          row.textContent = "这个连接没有可用模型。";
          list.append(row);
          continue;
        }
        const shown = matched.slice(0, group.shown);
        for (const model of shown) list.append(this.buildRow(picker, group, model, currentConnection === group.id && model === currentModel));
        if (matched.length > shown.length) {
          const more = document.createElement("div");
          more.className = "mp-more";
          more.dataset.more = group.id;
          more.textContent = `继续加载（还有 ${matched.length - shown.length} 个）…`;
          list.append(more);
          picker.observer?.observe(more);
        }
      }
      if (!list.childElementCount) {
        const empty = document.createElement("p");
        empty.className = "mp-empty";
        empty.textContent = q ? "没有匹配的模型。" : "没有可用模型。";
        list.append(empty);
      }
      this.placePicker(picker.pop, picker.anchor);
    }

    /** 某分组里应显示的模型：插件偏好隐藏的模型不显示，但当前使用中的模型始终显示。 */
    visibleModels(group, currentModel) {
      return (group.data?.models || []).filter((model) => model === currentModel
        || !this.controller?.hidden(this.prefs, group.id, model));
    }

    /** 生成骨架屏占位（3 行灰条）。 */
    skeleton() {
      const wrap = document.createElement("div");
      wrap.className = "mp-skeleton";
      wrap.setAttribute("aria-hidden", "true");
      for (let i = 0; i < 3; i += 1) wrap.append(document.createElement("i"));
      return wrap;
    }

    /** 构建一行模型：点击选择，悬浮/聚焦显示详情卡片。 */
    buildRow(picker, group, model, current) {
      const ops = this.ops;
      const row = document.createElement("button");
      row.type = "button";
      row.className = `mp-row${current ? " current on" : ""}`;
      row.dataset.connection = group.id;
      row.dataset.model = model;
      const name = document.createElement("span");
      name.className = "mp-name";
      name.textContent = ops.modelLabel(model);
      name.title = model;
      row.append(name);
      const pref = this.preference(group.id, model);
      const badges = [];
      if (group.id === ops.pickerConnection() && model === ops.modelNow()) badges.push("当前");
      if (pref?.window && group.data?.contextWindows?.[model] && pref.window !== group.data.contextWindows[model]) {
        badges.push(windowText(pref.window));
      }
      for (const text of badges) {
        const badge = document.createElement("span");
        badge.className = "mp-badge";
        badge.textContent = text;
        row.append(badge);
      }
      if (current) {
        const check = document.createElement("span");
        check.className = "mp-check";
        check.textContent = "✓";
        row.append(check);
      }
      row.addEventListener("pointerenter", () => {
        picker.cancelHide?.();
        picker.activeKey = `${group.id}|${model}`;
        this.showDetail(picker, group, model, row);
      });
      row.addEventListener("focus", () => {
        picker.cancelHide?.();
        picker.activeKey = `${group.id}|${model}`;
        this.showDetail(picker, group, model, row);
      });
      row.addEventListener("click", () => void this.pickRow(picker, group, model));
      picker.rows.push({ group, model, row });
      return row;
    }

    /** 懒渲染更多行：每次增加一个分块并重画。 */
    showMore(picker, id) {
      if (!picker || this.picker !== picker) return;
      const group = picker.groups.find((g) => g.id === id);
      if (!group) return;
      group.shown += CHUNK;
      this.renderPicker(picker);
    }

    /** 选中模型：走官方同一条切换路径（当前连接、跨连接或新会话默认连接），成功后关闭选框。 */
    async pickRow(picker, group, model) {
      const ops = this.ops;
      try {
        ops.closeMenus();
        await ops.pickModel(group.item, model);
        ops.focusInput?.();
      } catch (error) {
        ops.toast?.(error?.message || String(error));
      }
    }

    /** 键盘导航：上下移动高亮行，回车选中。 */
    onPickerKey(picker, event) {
      if (!picker.rows.length) return;
      if (event.key !== "ArrowDown" && event.key !== "ArrowUp" && event.key !== "Enter") return;
      event.preventDefault();
      if (!picker.detailFor) {
        const first = picker.rows.find((r) => r.row.matches(".current")) || picker.rows[0];
        picker.activeKey = `${first.group.id}|${first.model}`;
        this.showDetail(picker, first.group, first.model, first.row);
        if (event.key === "Enter") void this.pickRow(picker, first.group, first.model);
        return;
      }
      const index = picker.rows.findIndex((r) => r.group.id === picker.detailFor.connection && r.model === picker.detailFor.model);
      if (event.key === "Enter") {
        const row = picker.rows[index];
        if (row) void this.pickRow(picker, row.group, row.model);
        return;
      }
      const step = event.key === "ArrowDown" ? 1 : -1;
      const next = picker.rows[(index + step + picker.rows.length) % picker.rows.length];
      picker.activeKey = `${next.group.id}|${next.model}`;
      this.showDetail(picker, next.group, next.model, next.row);
    }

    /** 显示模型详情卡片：思考强度与上下文窗口可直接切换（写入插件偏好并对当前模型立即生效）。 */
    showDetail(picker, group, model, rowEl = null) {
      const ops = this.ops;
      if (this.picker !== picker) return;
      for (const row of picker.list.querySelectorAll(".mp-row.on")) row.classList.remove("on");
      const row = rowEl || picker.list.querySelector(`.mp-row[data-connection="${CSS.escape(group.id)}"][data-model="${CSS.escape(model)}"]`);
      row?.classList.add("on");
      picker.detailRow = row;
      picker.detailFor = { connection: group.id, model };
      const detail = picker.detail;
      detail.hidden = false;
      detail.replaceChildren();

      const title = document.createElement("h3");
      title.append(document.createTextNode(ops.modelLabel(model)));
      const tag = document.createElement("span");
      tag.className = "mp-tag";
      tag.textContent = group.name;
      title.append(tag);
      const id = document.createElement("div");
      id.className = "mp-id";
      id.textContent = model;
      detail.append(title, id);

      const pref = this.preference(group.id, model) || {};
      const offered = this.offeredFor(group, model);
      const isCurrent = group.id === ops.pickerConnection() && model === ops.modelNow();

      // 思考强度
      const levels = offered.filter((effort) => effort !== "none");
      const supportsOff = offered.includes("none");
      const thinkRow = document.createElement("div");
      thinkRow.className = "mp-prop";
      const thinkLabel = document.createElement("span");
      thinkLabel.textContent = "思考强度";
      const thinkButton = document.createElement("button");
      thinkButton.type = "button";
      thinkButton.className = "mp-choice";
      let effortNow = null;
      if (levels.length) {
        const fallback = levels.includes("high") ? "high" : levels[Math.floor((levels.length - 1) / 2)];
        effortNow = pref.effort || (isCurrent && offered.includes(ops.effortNow?.()) ? ops.effortNow() : fallback);
        if (!offered.includes(effortNow)) effortNow = fallback;
      }
      const drawThink = (open) => {
        thinkButton.textContent = levels.length ? `${EFFORT_TEXT[effortNow] || effortNow} ›` : "–";
        thinkButton.disabled = !levels.length && !supportsOff;
        const old = detail.querySelector(".mp-think-options");
        old?.remove();
        if (!open || (!levels.length && !supportsOff)) return;
        const options = document.createElement("div");
        options.className = "mp-options mp-think-options";
        const choices = supportsOff ? ["none", ...levels] : [...levels];
        for (const level of choices) {
          const button = document.createElement("button");
          button.type = "button";
          button.className = `mp-option${level === effortNow ? " on" : ""}`;
          button.textContent = EFFORT_TEXT[level] || level;
          button.addEventListener("click", async (event) => {
            event.stopPropagation();
            effortNow = level;
            await this.setPreference(group.id, model, { effort: level });
            if (isCurrent) await this.applyModel(group.id, model);
            ops.drawModel?.();
            drawThink(false);
            ops.toast?.(`${ops.modelLabel(model)}：思考强度 ${EFFORT_TEXT[level] || level}`);
          });
          options.append(button);
        }
        thinkRow.after(options);
        this.placeDetail(picker);
      };
      drawThink(false);
      thinkButton.addEventListener("click", (event) => { event.stopPropagation(); drawThink(!detail.querySelector(".mp-think-options")); });
      thinkRow.append(thinkLabel, thinkButton);
      detail.append(thinkRow);

      // 上下文窗口
      const cap = Number(group.data?.contextWindows?.[model]) || 0;
      const ticks = windowTicks(cap);
      const windowRow = document.createElement("div");
      windowRow.className = "mp-prop";
      const windowLabel = document.createElement("span");
      windowLabel.textContent = "上下文窗口";
      const windowButton = document.createElement("button");
      windowButton.type = "button";
      windowButton.className = "mp-choice";
      let windowNow = Number.isInteger(pref.window) && pref.window > 0 ? pref.window : cap;
      const drawWindow = (open) => {
        windowButton.textContent = ticks.length ? `${windowText(windowNow)} ›` : "–";
        windowButton.disabled = !ticks.length;
        const old = detail.querySelector(".mp-window-options");
        old?.remove();
        if (!open || !ticks.length) return;
        const options = document.createElement("div");
        options.className = "mp-options mp-window-options";
        for (const tick of ticks) {
          const button = document.createElement("button");
          button.type = "button";
          button.className = `mp-option${tick === windowNow ? " on" : ""}`;
          button.textContent = windowText(tick);
          button.addEventListener("click", async (event) => {
            event.stopPropagation();
            windowNow = tick;
            await this.setPreference(group.id, model, { window: tick === cap ? null : tick });
            if (isCurrent) await this.applyModel(group.id, model);
            ops.drawModel?.();
            drawWindow(false);
            ops.toast?.(`${ops.modelLabel(model)}：上下文窗口 ${windowText(tick)}`);
          });
          options.append(button);
        }
        windowRow.after(options);
        this.placeDetail(picker);
      };
      drawWindow(false);
      windowButton.addEventListener("click", (event) => { event.stopPropagation(); drawWindow(!detail.querySelector(".mp-window-options")); });
      windowRow.append(windowLabel, windowButton);
      detail.append(windowRow);
      this.placeDetail(picker);
    }

    /** 详情卡片跟随触发它的模型行：卡片顶与当前行顶对齐（列表左侧浮出，随行移动）。 */
    placeDetail(picker) {
      if (this.picker !== picker) return;
      const { detail, pop, detailRow } = picker;
      if (!detail || detail.hidden || !detailRow?.isConnected) return;
      const popRect = pop.getBoundingClientRect();
      const rowRect = detailRow.getBoundingClientRect();
      const base = popRect.top + 1;                         // 绝对定位基准为弹层边框盒顶部
      detail.style.top = `${Math.round(rowRect.top - base - 4)}px`;
    }

    /** 读取某模型在该连接下可用的思考强度列表。 */
    offeredFor(group, model) {
      const offered = group.data?.efforts?.[model];
      if (Array.isArray(offered)) return offered;
      if (group.id === this.ops.pickerConnection() && model === this.ops.modelNow()) {
        const stateOffered = this.ops.view().state?.efforts;
        if (Array.isArray(stateOffered) && stateOffered.length) return stateOffered;
      }
      return this.ops.effortsFor(model) || [];
    }

    /** 底部入口：用当前分组数据构造上下文，打开插件的模型偏好对话框。 */
    async openManagerForGroup(group) {
      const data = await (this.picker?.loaded.get(group.id) || Promise.resolve(group.data));
      const models = (data?.models || group.data?.models || []).slice();
      if (!models.length) {
        this.ops.toast?.("当前连接没有可用模型。");
        return;
      }
      const efforts = data?.efforts || group.data?.efforts || {};
      const windows = data?.contextWindows || group.data?.contextWindows || {};
      const connection = group.id;
      const current = group.id === this.ops.pickerConnection() ? this.ops.modelNow() : null;
      const context = {
        connection,
        connectionName: group.name,
        models,
        current,
        effortFor: (model) => (Array.isArray(efforts[model]) ? efforts[model] : (this.ops.effortsFor(model) || [])),
        windowFor: (model) => windows[model] ?? null,
        labelFor: (model) => this.ops.modelLabel(model),
        preferences: this.prefs,
      };
      let saved = null;
      try {
        saved = await this.controller.manage(context);
      } catch (error) {
        this.ops.toast?.(error?.message || "模型偏好保存失败");
        return;
      }
      if (!saved) return;
      this.prefs = saved;
      this.reconciled = "";
      if (current) await this.applyModel(connection, current);
      await this.reconcile(this.ops.view().state);
      this.ops.drawModel?.();
      this.ops.toast?.("模型偏好已保存");
    }

    /** 打开偏好对话框（官方选框回退路径用；统一选框不走这里）。 */
    async openManager(descriptor) {
      let changed = false;
      try {
        changed = await this.refresh();
      } catch { /* 刷新失败时保留旧缓存 */ }
      if (!this.controller) {
        this.ops?.toast?.("模型偏好插件未启用");
        return;
      }
      if (changed) descriptor.onChange?.();
      const connection = descriptor.connection();
      const current = descriptor.current();
      const context = {
        connection,
        connectionName: descriptor.connectionName?.() || "",
        models: descriptor.models(),
        current,
        effortFor: (model) => descriptor.effortsFor(model) || [],
        windowFor: (model) => descriptor.windowFor(model) ?? null,
        labelFor: (model) => descriptor.labelFor?.(model) || model,
        preferences: this.prefs,
      };
      let saved = null;
      try {
        saved = await this.controller.manage(context);
      } catch (error) {
        this.ops?.toast?.(error?.message || "模型偏好保存失败");
        return;
      }
      if (!saved) return;
      this.prefs = saved;
      this.reconciled = "";
      await this.applyModel(connection, current);
      await this.reconcile(this.ops?.view?.().state);
      this.ops?.drawModel?.();
      this.ops?.toast?.("模型偏好已保存");
    }

    /** 官方选框回退时的弹层入口（插件启用时统一选框已接管，通常不会走到这里）。 */
    extendPicker(pop, descriptor) {
      if (!this.ops || this.controller) return;
      void this.refresh().then((changed) => {
        if (changed) descriptor.onChange?.();
      });
    }

    /** 会话状态变化时校准偏好：思考强度或上下文窗口与偏好不一致则应用（忙时由服务端下一轮生效）。 */
    async reconcile(state) {
      if (!state || !this.ops || !this.controller || !this.prefs || this.reconciling) return;
      const connection = state.connection || "current";
      const pref = this.preference(connection, state.model);
      if (!pref) return;
      const pending = state.pending || {};
      const offered = Array.isArray(state.efforts) ? state.efforts : [];
      const changes = [];
      if (pref.effort && offered.length && !pending.reasoning_effort) {
        const target = this.ops.fitEffort(pref.effort, offered);
        if (target && state.reasoning_effort !== target) changes.push(["reasoning_effort", target]);
      }
      if (Number.isInteger(pref.window) && pref.window > 0 && !pending.context_window) {
        if (state.context_window !== pref.window) changes.push(["context_window", pref.window]);
      }
      if (!changes.length) {
        this.reconciled = "";
        return;
      }
      const signature = [state.id, state.model, ...changes.map(([key, value]) => `${key}=${value}`)].join("|");
      if (this.reconciled === signature) return;
      this.reconciled = signature;
      this.reconciling = true;
      try {
        for (const [key, value] of changes) await this.ops.applyConfig(key, value);
      } catch (error) {
        console.warn("[freehand-plugins] reconcile model preference failed:", error);
      } finally {
        this.reconciling = false;
      }
    }
  }

  window.FreeHandModelPicker = new ModelPickerAdapter();
})();
