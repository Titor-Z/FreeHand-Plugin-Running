# FreeHand-Plugin-Running

FreeHand 插件运行时：Zig sidecar 负责插件生命周期（安装态唯一写入者）、能力目录（`fh-cap:1`）、共享状态与宿主半协议。运行时版本见 `src/core/version.zig`（当前 `0.1.0`）。

## 构建与测试

```sh
zig build test      # Zig 单测
zig build           # 生成 zig-out/bin/freehand-plugin-sidecar
bun test            # sidecar 冒烟（健康检查 / 令牌鉴权 / 能力目录）
python3 scripts/verify.py   # 一键验证
```

## 运行

```sh
./zig-out/bin/freehand-plugin-sidecar \
  --home ~/.freehand --port 48231 --token <不少于 8 位> --freehand-version 0.2.0
```

RPC：`POST /rpc`，请求头 `x-freehand-token`。能力目录：`capabilities.get`；插件生命周期：`plugin.*`；共享状态：`state.*`；插件作用域 RPC：`plugin.call`（`pricing.*`、`usage.query`、`sessions.list/search`）。

## 插件兼容约定

- `engines.running`：最低支持的运行时版本，生命周期校验不满足时返回 `RuntimeIncompatible`。
- `engines.freehand`：最低支持的 FreeHand 版本。
- `engines.catalog`：能力目录版本范围。

## 宿主适配层

`host/` 目录保存插件运行时在 FreeHand 宿主中的适配代码（Electron 主进程、Python 宿主桥、Web 界面适配）。FreeHand 仓库不跟踪这些文件，只保留官方源码中的单行哨兵钩子，并通过 `scripts/sync_host_adapters.sh` 从本仓库同步。详见 `host/README.md`。

## 文档

- `docs/ARCHITECTURE.md`：架构与生命周期状态机。
- `docs/CONTRACTS.md`：数据格式与接口契约。
- `AGENTS.md`：进度看板与开发规范（不上传 GitHub）。
- 全局入口：`Titor-Z/FreeHand-Dev-Workspace`。
