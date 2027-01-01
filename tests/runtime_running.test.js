// 运行时冒烟：拉起真实 Zig sidecar，验证健康检查、令牌鉴权、能力目录握手与插件列表。
const { test, expect } = require("bun:test");
const { spawn } = require("node:child_process");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");

const binary = path.join(__dirname, "..", "zig-out", "bin", "freehand-plugin-running");
const TOKEN = "runtime-smoke-token";

/// 获取本机空闲端口，避免测试间端口冲突。
function freePort() {
  return new Promise((resolve, reject) => {
    const server = net.createServer();
    server.once("error", reject);
    server.listen(0, "127.0.0.1", () => {
      const { port } = server.address();
      server.close(() => resolve(port));
    });
  });
}

/// 轮询健康检查直到 sidecar 就绪或超时。
async function waitHealthy(url, attempts = 50) {
  for (let i = 0; i < attempts; i += 1) {
    try {
      const response = await fetch(`${url}/health`);
      if (response.ok) return true;
    } catch {}
    await new Promise((resolve) => setTimeout(resolve, 100));
  }
  return false;
}

/// 启动一次性 sidecar 并返回上下文。
async function startSidecar() {
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "freehand-running-"));
  const port = await freePort();
  const child = spawn(binary, ["--home", home, "--port", String(port), "--token", TOKEN, "--freehand-version", "0.2.0"], {
    stdio: "ignore",
  });
  const url = `http://127.0.0.1:${port}`;
  const healthy = await waitHealthy(url);
  return { home, child, url, healthy };
}

/// 释放 sidecar 进程与临时目录。
async function stopSidecar(ctx) {
  if (ctx.child.exitCode === null) {
    ctx.child.kill("SIGTERM");
    await new Promise((resolve) => ctx.child.once("exit", resolve));
  }
  fs.rmSync(ctx.home, { recursive: true, force: true });
}

test("sidecar 健康检查与能力目录握手", async () => {
  const ctx = await startSidecar();
  try {
    expect(ctx.healthy).toBe(true);
    const response = await fetch(`${ctx.url}/rpc`, {
      method: "POST",
      headers: { "content-type": "application/json", "x-freehand-token": TOKEN },
      body: JSON.stringify({ method: "capabilities.get" }),
    });
    const body = await response.json();
    expect(body.ok).toBe(true);
    expect(body.result.catalog_version).toBe("fh-cap:1");
    expect(body.result.capabilities.length).toBe(19);

    const listed = await fetch(`${ctx.url}/rpc`, {
      method: "POST",
      headers: { "content-type": "application/json", "x-freehand-token": TOKEN },
      body: JSON.stringify({ method: "plugin.list" }),
    }).then((res) => res.json());
    expect(listed).toEqual({ ok: true, result: [] });
  } finally {
    await stopSidecar(ctx);
  }
});

test("缺少令牌的 RPC 被拒绝", async () => {
  const ctx = await startSidecar();
  try {
    const response = await fetch(`${ctx.url}/rpc`, {
      method: "POST",
      headers: { "content-type": "application/json" },
      body: JSON.stringify({ method: "capabilities.get" }),
    });
    expect(response.status).toBe(401);
  } finally {
    await stopSidecar(ctx);
  }
});
