// FreeHand-Plugin-Running 插件窄桥（本地加载层）：只暴露 window.freehand.plugins 的固定方法与事件订阅，
// 不暴露 sidecar 端口、令牌或任意 RPC。作为 session 附加 preload 独立执行（plugin-host 通过 session.setPreloads 注册），
// 因为沙箱 preload 不能 require 本地文件；说明与合并流程见 FreeHand-Plugin-Running/docs/UPSTREAM.md。
const { contextBridge, ipcRenderer } = require("electron");

contextBridge.exposeInMainWorld("freehand", {
    plugins: {
      status: () => ipcRenderer.invoke("plugins-status"),
      capabilities: () => ipcRenderer.invoke("plugins-capabilities"),
      list: () => ipcRenderer.invoke("plugins-list"),
      pickFolder: () => ipcRenderer.invoke("plugins-pick-folder"),
      install: (sourceDir) => ipcRenderer.invoke("plugins-install", String(sourceDir || "")),
      enable: (id, grants) => ipcRenderer.invoke("plugins-enable", { id: String(id || ""), grants: grants || [] }),
      setPermission: (id, capability, mode) => ipcRenderer.invoke("plugins-set-permission", {
        id: String(id || ""), capability: String(capability || ""), mode: String(mode || ""),
      }),
      call: (id, method, params) => ipcRenderer.invoke("plugins-call", {
        id: String(id || ""), method: String(method || ""), params: params || {},
      }),
      disable: (id) => ipcRenderer.invoke("plugins-disable", String(id || "")),
      onPermissionRequest: (handler) => {
        const listener = (_event, request) => handler(request);
        ipcRenderer.on("plugin-permission-request", listener);
        return () => ipcRenderer.removeListener("plugin-permission-request", listener);
      },
      stateGet: (id, namespace) => ipcRenderer.invoke("plugins-state-get", { id: String(id || ""), namespace: String(namespace || "") }),
      stateList: (id) => ipcRenderer.invoke("plugins-state-list", { id: String(id || "") }),
      stateSet: (id, namespace, value, expectedRevision) => ipcRenderer.invoke("plugins-state-set", {
        id: String(id || ""), namespace: String(namespace || ""), value,
        ...(Number.isInteger(expectedRevision) ? { expectedRevision } : {}),
      }),
      onStateChanged: (handler) => {
        const listener = (_event, change) => handler(change);
        ipcRenderer.on("plugin-state-changed", listener);
        return () => ipcRenderer.removeListener("plugin-state-changed", listener);
      },
      respondPermission: (requestId, decision) => ipcRenderer.send("plugins-permission-response", {
        requestId: String(requestId || ""), decision: String(decision || "deny"),
      }),
      themeSnapshot: () => ipcRenderer.sendSync("plugins-theme-snapshot"),
      setThemeSnapshot: (snapshot) => ipcRenderer.invoke("plugins-theme-snapshot-set", snapshot),
      reload: (id) => ipcRenderer.invoke("plugins-reload", id ? String(id) : ""),
      uninstall: (id) => ipcRenderer.invoke("plugins-uninstall", String(id || "")),
  },
});
