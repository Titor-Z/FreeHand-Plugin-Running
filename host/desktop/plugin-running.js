// 管理 FreeHand 插件 sidecar 子进程：随机端口、一次性令牌，只监听 127.0.0.1。
// 生命周期状态的唯一写入者是 sidecar；Electron 主进程只负责拉起、健康探测与退出清理。
const { spawn } = require("node:child_process");
const crypto = require("node:crypto");
const fs = require("node:fs");
const net = require("node:net");
const path = require("node:path");

const START_TIMEOUT_MS = 5000;
const POLL_INTERVAL_MS = 100;

// 解析 sidecar 可执行文件：环境变量优先，其次开发态同级仓库与打包资源目录。
function resolveBinary(env, resourcesPath) {
  const name = process.platform === "win32" ? "freehand-plugin-running.exe" : "freehand-plugin-running";
  const candidates = [
    env.FREEHAND_PLUGIN_RUNNING,
    path.join(__dirname, "..", "..", "FreeHand-Plugin-Running", "zig-out", "bin", name),
    resourcesPath ? path.join(resourcesPath, "freehand", name) : null,
  ].filter(Boolean);
  return candidates.find((candidate) => {
    try { fs.accessSync(candidate, fs.constants.X_OK); return true; } catch { return false; }
  }) || null;
}

// 向系统申请一个临时回环端口并立即释放，交给 sidecar 绑定。
function reserveLoopbackPort() {
  return new Promise((resolve, reject) => {
    const server = net.createServer();
    server.unref();
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => {
      const { port } = server.address();
      server.close(() => resolve(port));
    });
  });
}

// 延迟指定毫秒，用于启动阶段轮询健康检查。
function delay(ms) {
  return new Promise((resolve) => setTimeout(resolve, ms));
}

// sidecar 子进程控制器：启动后保持运行，退出时清理，失败不阻塞主应用。
class PluginRunning {
  // home 为 FreeHand 数据目录，version 为宿主版本，binary 可覆盖默认路径。
  constructor({ home, version, binary = null, env = process.env, resourcesPath = process.resourcesPath } = {}) {
    this.home = home;
    this.version = version;
    this.env = env;
    this.resourcesPath = resourcesPath;
    this.explicitBinary = binary;
    this.child = null;
    this.baseUrl = null;
    this.token = null;
    this.info = { available: false, state: "stopped" };
  }

  // 返回当前状态快照，供 preload 窄桥读取。
  status() {
    return { ...this.info };
  }

  // 启动 sidecar 并等待健康检查与能力目录就绪；任何失败只记录状态。
  async start() {
    if (this.child) return this.status();
    const binary = this.explicitBinary || resolveBinary(this.env, this.resourcesPath);
    if (!binary) return this.markUnavailable("plugin sidecar binary not found");

    let port;
    try {
      port = await reserveLoopbackPort();
    } catch (error) {
      return this.markUnavailable(`plugin sidecar port allocation failed: ${error.message}`);
    }
    const token = crypto.randomBytes(24).toString("hex");
    this.baseUrl = `http://127.0.0.1:${port}`;
    this.token = token;
    this.info = { available: false, state: "starting" };

    const args = ["--home", this.home, "--port", String(port), "--token", token,
                  "--freehand-version", this.version];
    const child = spawn(binary, args, { stdio: ["ignore", "pipe", "pipe"], windowsHide: true });
    this.child = child;
    let stderr = "";
    child.stderr.on("data", (chunk) => { stderr = (stderr + chunk).slice(-2000); });
    child.stdout.on("data", () => {});   // 监听日志不影响协议，丢弃避免管道写满
    child.once("error", (error) => this.handleExit(child, `plugin sidecar failed to launch: ${error.message}`));
    child.once("exit", (code, signal) => {
      this.handleExit(child, `plugin sidecar exited (${signal || code})${stderr.trim() ? `: ${stderr.trim()}` : ""}`);
    });

    const ready = await this.waitReady(child);
    if (!ready) return this.status();
    try {
      const catalog = await this.call("capabilities.get", {});
      this.info = {
        available: true,
        state: "running",
        catalogVersion: catalog.catalog_version,
        capabilities: catalog.capabilities.length,
      };
    } catch (error) {
      this.handleExit(child, `plugin sidecar handshake failed: ${error.message}`);
    }
    return this.status();
  }

  // 轮询健康检查直到子进程就绪、退出或超时。
  async waitReady(child) {
    const deadline = Date.now() + START_TIMEOUT_MS;
    while (Date.now() < deadline) {
      if (this.child !== child) return false;
      try {
        const response = await fetch(`${this.baseUrl}/health`, { signal: AbortSignal.timeout(1000) });
        if (response.ok) return true;
      } catch {
        // 进程尚未开始监听
      }
      await delay(POLL_INTERVAL_MS);
    }
    this.handleExit(child, "plugin sidecar startup timed out");
    return false;
  }

  // 通过令牌调用 sidecar RPC，返回 result 字段；失败抛出错误。
  async call(method, params = {}) {
    if (!this.baseUrl || !this.token) throw new Error("plugin sidecar is not running");
    const response = await fetch(`${this.baseUrl}/rpc`, {
      method: "POST",
      headers: { "content-type": "application/json", "x-freehand-token": this.token },
      body: JSON.stringify({ method, params }),
      signal: AbortSignal.timeout(5000),
    });
    const payload = await response.json();
    if (!response.ok || !payload.ok) {
      throw new Error(payload?.error?.code || payload?.error?.message || `sidecar HTTP ${response.status}`);
    }
    return payload.result;
  }

  // 子进程异常退出时更新状态；已被主动停止的旧进程不覆盖新状态。
  handleExit(child, message) {
    if (this.child !== child) return;
    this.child = null;
    this.baseUrl = null;
    this.token = null;
    this.info = { available: false, state: "unavailable", error: message };
    console.warn(`[plugins] ${message}`);
  }

  // 记录不可用状态并返回快照，供启动失败路径复用。
  markUnavailable(message) {
    this.info = { available: false, state: "unavailable", error: message };
    console.warn(`[plugins] ${message}`);
    return this.status();
  }

  // 停止 sidecar：先 SIGTERM，超时后 SIGKILL，等待进程真正退出。
  stop() {
    const child = this.child;
    this.child = null;
    this.baseUrl = null;
    this.token = null;
    this.info = { available: false, state: "stopped" };
    if (!child || child.exitCode !== null || child.signalCode !== null) return Promise.resolve();
    return new Promise((resolve) => {
      const timer = setTimeout(() => { try { child.kill("SIGKILL"); } catch { /* already gone */ } }, 1500);
      child.once("exit", () => { clearTimeout(timer); resolve(); });
      try { child.kill("SIGTERM"); } catch { clearTimeout(timer); resolve(); }
    });
  }

  // 进程退出钩子：同步发送终止信号，避免留下孤儿 sidecar。
  killNow() {
    const child = this.child;
    this.child = null;
    if (!child || child.exitCode !== null || child.signalCode !== null) return;
    try { child.kill("SIGKILL"); } catch { /* already gone */ }
  }
}

module.exports = { PluginRunning };
