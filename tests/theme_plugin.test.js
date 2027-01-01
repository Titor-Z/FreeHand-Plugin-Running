// 皮肤插件冒烟：真实 Zig sidecar 上安装 skin-manager → 保存/启用/停用皮肤 → 删除回默认 → 随包 skill 同步与移除。
const { test, expect } = require("bun:test");
const { spawn } = require("node:child_process");
const fs = require("node:fs");
const net = require("node:net");
const os = require("node:os");
const path = require("node:path");

const binary = path.join(__dirname, "..", "zig-out", "bin", "freehand-plugin-running");
const TOKEN = "theme-smoke-token";

/// 在临时目录构造一个最小的皮肤管理器插件包（自包含，不依赖兄弟仓库）：清单 + 协议 + 随包 skill。
function makePluginFixture(home) {
  const dir = fs.mkdtempSync(path.join(os.tmpdir(), "freehand-skin-plugin-"));
  fs.mkdirSync(path.join(dir, "host"));
  fs.mkdirSync(path.join(dir, "skills", "theme"), { recursive: true });
  fs.writeFileSync(path.join(dir, "manifest.json"), JSON.stringify({
    id: "skin-manager", title: "皮肤", version: "0.1.0",
    engines: { freehand: ">=0.2.0", catalog: "^1", running: ">=0.2.0" },
    requires: { "ui.settings": "^1.0.0", "ui.theme": "^1.0.0", "state.shared.read": "^1.0.0", "state.shared.write": "^1.0.0" },
    host: { entry: "host/theme.json", protocol: "freehand-theme/1" },
  }));
  fs.writeFileSync(path.join(dir, "host", "theme.json"), "{}");
  fs.writeFileSync(path.join(dir, "skills", "theme", "SKILL.md"), "---\nname: theme\ndescription: 皮肤测试\n---\n内容\n");
  return dir;
}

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
  const home = fs.mkdtempSync(path.join(os.tmpdir(), "freehand-theme-"));
  const port = await freePort();
  const child = spawn(binary, ["--home", home, "--port", String(port), "--token", TOKEN, "--freehand-version", "0.2.0"], { stdio: "ignore" });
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

/// 调用 sidecar RPC。
async function rpc(ctx, method, params = {}) {
  const response = await fetch(`${ctx.url}/rpc`, {
    method: "POST",
    headers: { "content-type": "application/json", "x-freehand-token": TOKEN },
    body: JSON.stringify({ method, params }),
  });
  return response.json();
}

test("皮肤插件：安装启用、保存激活、当前皮肤与随包 skill 同步", async () => {
  const ctx = await startSidecar();
  try {
    expect(ctx.healthy).toBe(true);
    const pluginDir = makePluginFixture(ctx.home);
    const installed = await rpc(ctx, "plugin.install", { source_dir: pluginDir, grants: ["ui.settings", "ui.theme", "state.shared.read", "state.shared.write"] });
    expect(installed.ok).toBe(true);
    expect(installed.result.host_protocol).toBe("freehand-theme/1");

    const enabled = await rpc(ctx, "plugin.enable", { id: "skin-manager", grants: ["ui.settings", "ui.theme", "state.shared.read", "state.shared.write"] });
    expect(enabled.ok).toBe(true);
    expect(enabled.result.status).toBe("active");

    // 随包 theme skill 同步到 <home>/skills/theme。
    const skillFile = path.join(ctx.home, "skills", "theme", "SKILL.md");
    expect(fs.existsSync(skillFile)).toBe(true);
    expect(fs.readFileSync(skillFile, "utf8")).toContain("name: theme");
    expect(fs.readFileSync(path.join(ctx.home, "skills", "theme", ".freehand-plugin"), "utf8")).toBe("skin-manager");

    const spec = await rpc(ctx, "plugin.call", { id: "skin-manager", method: "theme.spec", params: {} });
    expect(spec.ok).toBe(true);
    expect(spec.result.tokens.length).toBe(40);
    expect(spec.result.tokens.some((item) => item.key === "violet")).toBe(true);

    const saved = await rpc(ctx, "plugin.call", { id: "skin-manager", method: "theme.save", params: { theme: {
      schema: "freehand-theme/1", id: "forest", name: "森林", tokens: { bg: "#0c1b14", violet: "#4fd18b" }, dark: { bg: "#08120d" },
      assets: { welcome: { title: "你好森林" } },
    } } });
    expect(saved.ok).toBe(true);
    expect(fs.existsSync(path.join(ctx.home, "themes", "forest", "theme.json"))).toBe(true);

    // 非法变量被拒绝，不落盘。
    const bad = await rpc(ctx, "plugin.call", { id: "skin-manager", method: "theme.save", params: { theme: { id: "bad", name: "坏", tokens: { "display-none": "1" } } } });
    expect(bad.ok).toBe(false);
    expect(bad.error.code).toBe("InvalidToken");

    const activated = await rpc(ctx, "plugin.call", { id: "skin-manager", method: "theme.activate", params: { id: "forest" } });
    expect(activated.ok).toBe(true);
    const current = await rpc(ctx, "plugin.call", { id: "skin-manager", method: "theme.current", params: {} });
    expect(current.ok).toBe(true);
    expect(current.result.theme.id).toBe("forest");
    expect(current.result.theme.tokens.bg).toBe("#0c1b14");
    expect(current.result.theme.darkAdapted).toBe(true);
    expect(current.result.theme.assets.welcome.title).toBe("你好森林");

    // 列表包含当前激活 id。
    const listed = await rpc(ctx, "plugin.call", { id: "skin-manager", method: "theme.list", params: {} });
    expect(listed.result.active).toBe("forest");
    expect(listed.result.themes.length).toBe(1);

    // 停用回默认；删除皮肤。
    expect((await rpc(ctx, "plugin.call", { id: "skin-manager", method: "theme.deactivate", params: {} })).ok).toBe(true);
    const none = await rpc(ctx, "plugin.call", { id: "skin-manager", method: "theme.current", params: {} });
    expect(none.result.theme).toBe(null);
    expect((await rpc(ctx, "plugin.call", { id: "skin-manager", method: "theme.delete", params: { id: "forest" } })).ok).toBe(true);
    expect(fs.existsSync(path.join(ctx.home, "themes", "forest"))).toBe(false);

    // 从目录安装示例皮肤（含校验与防覆盖）。
    const source = fs.mkdtempSync(path.join(os.tmpdir(), "freehand-theme-src-"));
    fs.writeFileSync(path.join(source, "theme.json"), JSON.stringify({ schema: "freehand-theme/1", id: "ocean", name: "海洋", tokens: { bg: "#0a1a2a" } }));
    const installedTheme = await rpc(ctx, "plugin.call", { id: "skin-manager", method: "theme.install", params: { sourceDir: source } });
    expect(installedTheme.ok).toBe(true);
    expect(fs.existsSync(path.join(ctx.home, "themes", "ocean", "theme.json"))).toBe(true);
    const again = await rpc(ctx, "plugin.call", { id: "skin-manager", method: "theme.install", params: { sourceDir: source } });
    expect(again.ok).toBe(false);
    expect(again.error.code).toBe("ThemeExists");
    fs.rmSync(source, { recursive: true, force: true });

    // 停用插件：随包 skill 移除，皮肤权限停用后 RPC 被拒绝。
    await rpc(ctx, "plugin.disable", { id: "skin-manager" });
    expect(fs.existsSync(skillFile)).toBe(false);
    const denied = await rpc(ctx, "plugin.call", { id: "skin-manager", method: "theme.list", params: {} });
    expect(denied.ok).toBe(false);
    expect(denied.error.code).toBe("PluginDisabled");
  } finally {
    await stopSidecar(ctx);
  }
});
