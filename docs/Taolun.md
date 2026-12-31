# 讨论记录

> 会议秘书口吻，陈述句与知识点提炼，剔除情感语句与语气词。TaolunID 与进度、更新历史双向追溯。

## TL20261228T053134

### 纪要

1. 目标环境为 macOS 12.7.6（x86_64），无 Node，本地工具链为 Bun 1.4.3、uv 0.12.1。官方 Freehand-0.2.0.dmg 的 `LSMinimumSystemVersion` 为 13.0，原因是 `desktop/package-lock.json` 锁定 electron 45.3.4；Electron 44 起移除 macOS 12 支持，最后支持版本为 43.x。
2. 将 `desktop/package.json` 与 `desktop/package-lock.json` 的 electron 定为 43.10.1，使用 Bun 1.4.3 安装依赖。`bun install` 不触发 electron 二进制下载；electron-builder 26.18.0 在 Bun 下无依赖树 CLI，回退手工遍历 `node_modules`，打包阶段耗时显著。
3. 官方 GitHub 二进制下载超时；采用 npmmirror CDN 设置 `ELECTRON_MIRROR` 与 `ELECTRON_CUSTOM_DIR` 后完成下载与缓存，SHA256 与官方一致。绕开 electron-builder 遍历，从已解压的 `Electron.app` 组装 ad-hoc 签名的 `desktop/dist/mac/Freehand.app`，`LSMinimumSystemVersion` 为 12.0；smoke 与实际启动验证通过， Bundled CLI 启动 `freehand web --daemon`。
4. 对 `/context` 截图与源码进行对照。`showContext()`（`web/app.js:6391`）调用 `GET /api/sessions/<id>/context`，后端 `Controller.context()`（`control.py:1366`）返回 `self.agent.items` 的逐条摘要；`item_summary()`（`control.py:252`）将条目归类为 You / The model / Thinking / Commands / Output / Notes，并将以 `[harness]` 开头的用户消息归入 Notes。`[harness] turn N | context X / Y tokens` 来自 `Agent.status_line()`（`runtime/agent.py:1827`）。单条 token 由 API 返回的 `last_context_tokens` 按序列化字符占比分摊。`web/i18n.js` 存在 UI chrome 中文字典，context 抽屉英文属于覆盖缺口。
5. 维护策略确定：本地跟随上游源码，保留薄补丁层；Electron 43.10.1 锁定作为本地常驻补丁。
6. 对照 `/Users/titor/projects/pi-pricer`：pi-pricer v0.15.0 通过 `ExtensionAPI` 挂载 `/price` 六组子命令、自绘 TUI 抽屉与草稿事务、注册 5 个默认不激活的 AI 工具，并导出 `/pricing`、`/store`、`/types`、`/db` 跨扩展 API；数据模型为 Schema v5 五集合（rates/calendars/rules/plans/models），支持时区、星期、时段、日历、有效期、后创建覆盖，以人民币 ¥/百万 token 计价。结论：FreeHand 无 ExtensionAPI；扩展区分模型面与 UI/配置面，UI/配置面连接器与 FreeHand 的模型自主设计不冲突。
7. 对照 `/Users/titor/deepseek-harness`：底层为 vendor 的 Cordis 插件框架，插件以 Service 对象实现，通过 `ctx.<key>` 定位服务、`inject` 声明依赖、`ctx.effect()` 做可逆注册；包声明 `dsh.bundle` patch，`dsh-plugin-manager` 通过 pnpm 安装启停，`plugin-market-generator` 生成 `index.json` 市场索引。采用双半架构：`cordis-host-runner` 运行于宿主进程，`cordis-client-runner` 运行于浏览器页面；浏览器半为受限纯 JS async 函数求值，不可 import，无 `fetch`/`setTimeout`，仅获得 `React`、`console`、`styles`、`host`，通过 `host.call()` 与宿主半通信。
8. FreeHand-Custom 插件体系设计：Zig 作为 host 半独立 sidecar 进程，提供 loopback HTTP 白名单，承担价表计算、插件配置与后续连接器服务；浏览器半由 `desktop/preload.js` 的 `contextBridge` 注入，静态资源由 `server.py` 在 `/api/plugins/<id>/` 下提供。Electron 43 的窗口配置为 `contextIsolation: true`、`nodeIntegration: false`、`sandbox: true`。
9. 能力目录由 FreeHand 宿主定义并版本化发布，通过 `GET /api/capabilities` 暴露能力名、版本、参数 schema 与模型面标记；v0 目录包括 `ui.drawer`、`ui.command`、`ui.settings`、`config.namespace`、`api.action`、`host.call`、`i18n`，预留 `prompt.note`、`transcript.edit`、`tool.register`、`connector.rewrite`。插件 manifest 写 `requires` 与 `engines.freehand`，加载时宿主查表注入；市场索引采集声明并按宿主目录版本过滤。能力层级为默认策略，不是绝对禁令，确有需求时显式开启模型面能力。
10. 自建计价的必要性：FreeHand 内置 `PRICING` 与 `models.dev` 同步目录均为美元静态单价，不支持内部积分结算、峰谷分时、节假日日历与人民币口径。`Agent._rates()` 读取 `config.json` 的 `pricing_per_token` 与 `models.json` 的 `pricing`，该配置文件作为桥梁：Zig 按规则写入当前费率，FreeHand 自身 `_rates()` 与 `status_line()` 据此计价并将结果 append 进 transcript，无需修改 `runtime/`。`status_line()` 硬编码 `$` 与 `cost_usd`； ¥/$ 切换由插件配置开关控制，启用 ¥ 时配合本地格式开关。
11. 项目根目录定为 `/Users/titor/harness/FreeHand-Custom`，采用本地开发规范与进度看板，`AGENTS.md` 不上传 GitHub。

### 知识点提炼

- Electron 44 移除 macOS 12 支持；Electron 43.x 为最后支持版本。
- Electron 包无 postinstall；Bun 下 electron-builder 回退手工依赖树遍历。
- FreeHand 页面由 Python `freehand web` 服务提供，Electron 为薄壳；`preload.js` 是注入扩展桥的位置。
- `/context` 为只读 transcript 透视，按字符占比分摊 API 总 token；`[harness]` 标记区分注入备注。
- 模型面与 UI/配置面分离：默认能力不进入 `agent.items` / `prompt.md` / `tool_specs` / `config.json`。
- 配置文件桥梁：`pricing_per_token` 是计费规则与 `status_line` 之间的接口，不替代内部实现。
- 能力目录归宿主所有；插件只声明 `requires`，市场索引只做元数据发现与版本过滤。
- 价格规则引擎的数据模型采用五集合 document + `_id` 引用，规则交集匹配、后创建覆盖先创建。

### 决议与计划

TodoIDs[]:
- TDb0113bd4-90a7-4de7-b377-bd8795ac3566（本地 FreeHand macOS 12 适配构建，已完成）
- TD1de0194e-2c2c-4245-807f-42fa27246fb2（FreeHand-Custom 项目骨架与文档规范落地，已完成）
- TD7fadf22f-ff0d-4700-812c-e4253b623899（插件加载器与 manifest 能力契约，计划中）
- TDe2d1cc67-4ef2-40fd-8997-1da8b5d38978（Zig sidecar host 半运行时，计划中）
- TDdaded499-3f71-44ad-ba6d-96aa3bc2e46e（价格管理器插件，计划中）
- TDffce0b0b-35c7-4c8b-b4b3-7247eebd6d61（context 抽屉增强，计划中）
- TDf9592397-b1cb-43ef-963b-7706a2f71c40（插件市场索引与能力过滤，计划中）
- TDa8d021c4-590d-4477-a6a5-46deab9c5b8e（界面字体选择器插件，计划中）
- TD00313f16-fefa-4e3e-96fb-1df06fa7f0fa（免费模型中转连接器插件，计划中）

## TL20261228T053636

### 纪要

1. 确立开发顺序：先完成插件市场的架构设计，作为后续加载器、Zig 运行时、价格管理器与各插件的生命周期底座；后续所有开发基于该设计层展开。
2. 参考 DSH 的插件市场实现：索引为格式 1 的静态 JSON，由生成器从 npm 包名与 Git 仓库列表采集，只读取与校验元数据，不安装或运行代码；`dsh-plugin-market` 服务校验索引、按配置索引源检索、标注安装状态与兼容性；安装经由 `plugin-manager` 以精确版本（npm `name@version` 或 Git 固定 commit）执行。索引源默认不内置，由用户添加，HTTP/HTTPS 与 Git 源均支持，https 为推荐协议。
3. 确立市场结构的核心归属：能力目录由 FreeHand 宿主实现并版本化发布，插件 manifest 仅声明 `requires`；索引只承载元数据与兼容性声明；安装态记录由本地单一写入者维护。
4. 确立生命周期状态的唯一写入者为 Zig sidecar 运行时。Electron 浏览器半通过 `preload.js` 的 `contextBridge` 发送命令并订阅事件；Python `server.py` 保留既有 `/api/*` 与静态资源接缝，不承担生命周期状态；`src/freehand/runtime/` 保持原样。
5. 确立双半加载与可逆注册：插件包同时携带 `ui/`（JS/HTML/CSS/WASM）与可选 `host/`（Zig 运行时模块）；激活顺序为宿主半先于界面半，卸载顺序相反；每次挂载登记为可逆 effect，停用或更新时完整撤销。
6. 确立能力授予为默认策略而非禁令：默认授予 UI、命名空间配置、插件作用域 RPC 与 i18n；进入 `config.json` 计价桥梁、请求路径或模型上下文的能力需显式开启并记录在授予清单中。
7. 确立可靠性策略：索引校验与包校验分离，安装使用精确版本与 SHA256 校验，更新经暂存目录与原子切换，失败可回滚到上一可用版本；单个插件故障隔离在 `error` 状态，不影响主应用。
8. 形成 `docs/ARCHITECTURE.md`（架构与生命周期）与 `docs/CONTRACTS.md`（数据契约与接口）两份设计交付物。

### 知识点提炼

- 市场索引是元数据清单，不是执行入口；索引阶段校验格式，安装阶段核验精确来源与哈希。
- 宿主发布能力目录，市场按目录版本过滤插件；兼容判断由 `engines.freehand` 与 `requires` 共同决定。
- 生命周期状态机必须有单一写入者，避免浏览器半、Python 服务与 Zig 运行时多头写状态。
- 可逆 effect 是热启停与热更新的前提；激活与卸载顺序相反。
- 配置文件桥梁（如 `pricing_per_token`）属于显式能力，安装与启用时向用户展示其影响范围。
- 默认克制与显式开启并存，不把默认策略写成不可越过的限制。

### 决议与计划

TodoIDs[]:
- TD7178f778-f3c2-425f-b7e8-85298417164c（插件市场生命周期底座架构设计，已完成）
- TD7fadf22f-ff0d-4700-812c-e4253b623899（插件加载器与 manifest 能力契约，计划中，依本讨论实现）
- TDe2d1cc67-4ef2-40fd-8997-1da8b5d38978（Zig sidecar host 半运行时，计划中，依本讨论实现）
- TDf9592397-b1cb-43ef-963b-7706a2f71c40（插件市场索引与能力过滤，计划中，依本讨论实现）

## TL20261228T054220

### 纪要

1. 决定实施顺序调整为：先完成 Zig sidecar 与 manifest/能力目录契约的可运行核心，再做 FreeHand 加载器薄适配，最后以价格管理器跑通首个真实插件闭环。架构文档 §10 中前两步顺序据此对调。
2. 顺序调整依据：sidecar 是生命周期状态唯一写入者，加载器、市场 UI 与插件均依赖其接口；sidecar 可经 `zig build test` 与 loopback HTTP 独立验证，无需重复组装 Electron .app；FreeHand 侧补丁收敛为进程拉起、窄桥和两个路由。
3. 首批范围确定为 Zig 0.17.1 技术探针、领域模型与状态机、loopback API 首切（安装来源先仅支持本地目录包）、headless 验收测试。npm/Git 来源与索引生成器延后。
4. 本机工具链确认：Zig 0.17.1（`/usr/local/bin/zig`）、Bun 1.4.3。

### 知识点提炼

- 先实现单一事实来源的写入者，再接适配层，可避免对未实现接口写死适配代码。
- Zig 0.17 的 `std.http`、`std.json`、`std.Io` 与旧版 API 存在差异，需先以最小探针确认接口再铺开模块。
- 首切仅支持本地目录包安装，可先排除网络与归档校验复杂度，验证生命周期闭环。

### 决议与计划

TodoIDs[]:
- TD01582afd-fc53-41e8-9c05-404408e4140a（Zig 0.17.1 技术探针：loopback HTTP、JSON、原子写，计划中）
- TDf94ead4a-eb97-4f95-b3d3-5aeb4e2e64cb（sidecar 领域模型与生命周期状态机，计划中）
- TD37835884-c6ca-4244-b5da-e19eca85b2f7（sidecar loopback API 与本地包安装闭环，计划中）
- TD90f79a64-e593-46a5-ba54-b3cb9c914bdf（headless 验收测试与不变量校验，计划中）

## TL20261228T060034

### 纪要

1. 确认后续按最小 MVP 竖切推进：横向底座（Zig sidecar 核心、本地包生命周期、loopback RPC）已完成并作为基础；之后每个 MVP 只交付一条可演示、可验收的纵切，做完即提交并更新看板。
2. MVP 拆分确定：MVP1 侧车随 FreeHand 起停；MVP2 能力目录只读展示；MVP3 本地包管理界面；MVP4 价格管理器最小闭环（第一刀先固定单价，验证启用写 `pricing_per_token`、FreeHand 重算费用、停用还原）；MVP5+ 再迁移 v5 峰谷/日历/套餐规则、¥/$ 显示切换、索引源与 `market.search`、npm/Git 来源、`events.subscribe` 与通用 `plugin.call`。
3. 接入通道确定：界面经 `preload` 窄桥调用主进程，由主进程转发到 sidecar；`server.py` 的 `/api/capabilities` 仅在确需 HTTP 时增加，避免端口与令牌扩散到 Python 服务。
4. MVP1 实施：新增 `desktop/plugin-sidecar.js` 管理子进程，随机回环端口、一次性令牌、`/health` 与 `capabilities.get` 握手，退出负责清理；`main.js` 在应用就绪时拉起并通过 `plugins-status` IPC 返回只读状态；`preload.js` 暴露 `window.freehand.plugins.status()`；`package.json` 的 `build.files` 纳入新模块。首刀明确不做 UI、`server.py` 路由与打包分发路径。
5. MVP1 验收：`zig build`、`bun test tests/plugin_sidecar.test.js` 3 项通过（真实 sidecar 握手与停止后进程消失、重复启停、缺失二进制优雅降级）；重新组装 `Freehand.app` 后 Electron smoke 报告 `pluginsBridge: "function"`、`pluginSidecar: {available: true, state: "running", catalogVersion: "fh-cap:1", capabilities: 12}`，退出后无残留 sidecar；`desktop_build_dependencies` 与 45 项 update 测试通过。`npm_audit.py` 因本机无 Node/npm 未执行。

### 知识点提炼

- 竖切 MVP 把“能演示、能验收”放在每刀首位，避免一次性铺开加载器、界面与插件导致难以定位问题。
- Electron 的 `app.exit()` 跳过常规退出事件，孤儿进程防护必须覆盖 `process.on("exit")`。
- 打包态与开发态的 sidecar 路径不同，解析顺序与降级行为需要一起设计，且失败不得阻塞主界面。

### 决议与计划

TodoIDs[]:
- TD0d33f14f-1f87-4da5-8592-e2ce565e72bb（MVP1 侧车随 FreeHand 起停，已完成）
- TD12c41a7e-a696-4227-9405-6ab425d67b69（MVP2 能力目录只读展示，计划中）
- TD12549140-b75d-44b8-9f39-eee6f2ede040（MVP3 本地包管理界面，计划中）
- TD7fadf22f-ff0d-4700-812c-e4253b623899（插件加载器与 manifest 能力契约，父项，计划中）
- TDdaded499-3f71-44ad-ba6d-96aa3bc2e46e（价格管理器插件，计划中，对应 MVP4）

## TL20261228T060733

### 纪要

1. MVP2 实施：主进程新增 `plugins-capabilities` IPC，经 `assertTrusted` 校验后调用 sidecar 的 `capabilities.get`，失败返回 `{ok:false,error}`；令牌与端口不下发渲染层。`preload.js` 在 `window.freehand.plugins` 下新增 `capabilities()`。
2. 界面：FreeHand 设置窗口新增 Plugins 页（Tools 分组），进入时只读加载能力目录一次，顶部显示 `Catalog <version> · N capabilities`，按 Interface / Configuration / Host / Model 分组列出能力名、绑定点与状态（Default / Needs approval / Not yet available）；sidecar 不可用显示错误与 Try again，不白屏；浏览器模式提示仅在桌面应用可用。`web/i18n.js` 补齐对应中文词条与 Catalog 模式。
3. 验收：重新组装 `Freehand.app` 后以 `FREEHAND_BIN` 指向源码 CLI 运行 Electron smoke，报告 `pluginsBridge:"function"`、`pluginSidecar.state:"running"`、`pluginsPane:{tab:"plugins",cards:12,lede:"Catalog fh-cap:1 · 12 capabilities"}` 并列出 12 项能力名；退出后无残留 sidecar。`desktop_build_dependencies`、45 项 update 测试与 Zig 18 项单测继续通过。

### 知识点提炼

- 渲染层只应拿到能力目录快照，不应接触 sidecar 端口与令牌；IPC 主进程是唯一转发点。
- 打包验证新 UI 时，Freehand.app 内嵌 CLI 带旧静态资源且 `development.install` 仅在非打包态启用；smoke 以 `FREEHAND_BIN` 指向源码 CLI 即可加载工作区 UI，无需为测试扩大生产补丁。
- 只读目录页先分组再列条目，状态用文字与既有样式表达，避免给用户“可点击授予”的错觉。

### 决议与计划

TodoIDs[]:
- TD12c41a7e-a696-4227-9405-6ab425d67b69（MVP2 能力目录只读展示，已完成）
- TD12549140-b75d-44b8-9f39-eee6f2ede040（MVP3 本地包管理界面，计划中）
- TD7fadf22f-ff0d-4700-812c-e4253b623899（插件加载器与 manifest 能力契约，父项，计划中）

## TL20261228T060953

### 纪要

1. MVP3 实施：sidecar 的 `plugin.list`/`plugin.status` 等记录响应读取已安装目录 `manifest.json`，新增 `requires` 与 `consent_required` 字段，界面据此知道启用前需确认哪些能力；授予仍以 `plugin.enable` 传入的 `grants` 为准。
2. 桥接：主进程新增 `plugins-list`、`plugins-pick-folder`、`plugins-install`、`plugins-enable`、`plugins-disable`、`plugins-uninstall` IPC，统一经 `callPluginSidecar` 转发固定方法并校验参数；`preload.js` 在 `window.freehand.plugins` 下暴露对应方法。插件目录选择使用独立对话框，不写入 FreeHand 的“上次工作文件夹”记忆。
3. 界面：Plugins 页新增 Installed 区块，支持从文件夹安装本地包、启用、停用、卸载（确认对话框）；需确认能力的插件在卡片下方展开能力勾选面板，全部勾选后才能点击 Enable plugin；状态与错误码映射为可读文案，操作后以 sidecar 返回列表重绘。`web/app.css` 与 `web/i18n.js` 同步补齐。
4. 验收：`zig build test` 18 项通过（新增断言：安装响应含 `requires` 与 `consent_required:["config.bridge.pricing"]`）。以本地 `price-manager` 假包运行 Electron smoke 的界面流程：`installed → consent:true → enabled:active（grants:["ui.drawer","config.bridge.pricing"]）→ disabled:installed → empty:true, remaining:0`，退出后无残留 sidecar。FreeHand `desktop_build_dependencies` 与 45 项 update 测试继续通过。

### 知识点提炼

- 需确认能力的勾选项必须来自插件清单声明，不能把全部目录能力都摆给用户勾选。
- 操作类 IPC 应逐个方法显式暴露并校验入参，不把任意方法名与参数透传给 sidecar。
- 插件目录选择与工作目录选择分开，避免局部功能污染会话默认值。

### 决议与计划

TodoIDs[]:
- TD12549140-b75d-44b8-9f39-eee6f2ede040（MVP3 本地包管理界面，已完成）
- TD7fadf22f-ff0d-4700-812c-e4253b623899（插件加载器与能力契约父项，剩余静态资源路由并入 MVP4）
- TDdaded499-3f71-44ad-ba6d-96aa3bc2e46e（价格管理器插件，计划中，对应 MVP4）

## TL20261228T061355

### 纪要

1. MVP4 宿主半协议定为声明式效果计划 `freehand-effects/1`：插件 `manifest.host` 指向 `host/effects.json`，计划声明 `capability: "config.bridge.pricing"`、`key: "pricing_per_token"` 与费率对象（必填 `input`、`cached_input`、`output`，可选 `cache_write`）。sidecar 激活时先核对授予清单包含该能力，再执行效果；路径拒绝绝对路径、反斜杠与 `..` 穿越。
2. 写入范围：全局设置 `$FREEHAND_HOME/config.json` 与现有 `$FREEHAND_HOME/sessions/*/config.json`。修改前将每个目标原值（是否已有该键及原值 JSON 文本）备份到 `$FREEHAND_HOME/marketplace/effects/<plugin-id>.json`，先落盘备份再改目标，任一目标失败自动回退；重复启用保留最初原值；停用、更新、卸载、激活失败按备份恢复原值并删除备份；sidecar 重启恢复启用态插件时沿用已有备份。
3. FreeHand 仅做一处本地补丁：`session.py` 的 `USER_SETTINGS` 加入 `pricing_per_token`，让新会话从全局设置继承费率；不改 `runtime/`。运行中的会话内存配置不会热重载，新建会话立即生效，已有会话需重载配置或重启服务。
4. 示例插件 `plugin/price-manager/`：manifest 声明 `ui.drawer` 与 `config.bridge.pricing`，`host/effects.json` 使用固定单价（`input 0.000002`、`cached_input 0.0000002`、`cache_write 0.000002`、`output 0.000008`），`ui/index.js` 暂为占位；v5 峰谷/日历规则与 ¥/$ 货币切换留在父项 TDdaded499。
5. 验收：`zig build test` 21 项全绿（新增 host_effects 备份/恢复/拒绝非法授予与路径、生命周期集成含重启后停用恢复）；curl 实测真实插件包安装→未授拒绝→授予启用→全局与会话配置写入且保留原字段→备份存在→停用恢复全局删键、会话原 0.5 费率、备份删除；Python 校验 `session.new_config()` 继承费率且 `Agent._rates()` 返回新费率（示例成本 0.00185）；Electron smoke 用真实插件包完成界面闭环 `installed → active → installed → 空列表`，退出后无残留 sidecar。`desktop_build_dependencies`、45 项 update 测试通过；`pyflakes` 与 `npm_audit` 因本机缺少工具未执行。

### 知识点提炼

- 宿主半效果必须是可逆的：备份原值并持久化，才能跨重启在停用时准确还原，而不是粗暴删除用户原有配置。
- 修改 JSON 配置文件应复制对象后重新序列化并原子落盘，避免直接改解析 arena 中的映射导致内存错误。
- 全局设置写入只有被 FreeHand 的新会话配置白名单接受才会传给新会话；现有会话与运行中会话是不同生效边界。

### 决议与计划

TodoIDs[]:
- TDf96c466c-c52a-440c-8226-e11616221901（MVP4 价格管理器最小闭环，已完成）
- TDdaded499-3f71-44ad-ba6d-96aa3bc2e46e（价格管理器父项：v5 规则模型与 ¥/$ 切换，计划中）
- TD7fadf22f-ff0d-4700-812c-e4253b623899（插件加载器与能力契约父项，剩余 `/api/plugins/<id>/` 静态资源路由，计划中）

## TL20261228T062722

### 纪要

1. 用户指出原 Plugins 页把内部能力目录直接当产品界面：按“界面/配置/宿主/模型”分组展示 `default_granted`、`requires_consent` 与绑定点，缺少中文说明，也没有“插件市场 + 插件详情权限 + 权限总表”的结构。
2. 用户确定权限交互遵循 Android 式模型：关闭权限不自动停用插件，只限制对应行为；每个权限可配置“关闭 / 使用时提示 / 总是允许”；未开放的模型面权限不折叠隐藏，统一显示在权限总表并配开关胶囊按钮。
3. 实施：能力目录新增中文 `title` 与 `description`；`PluginRecord` 新增 `modes` 映射持久化三态模式，默认能力默认 `allow`、敏感能力默认 `ask`；`plugin.enable` 不再因权限未授予拒绝，插件可带 `ask/deny` 权限启用；新增 `plugin.setPermission` RPC、`plugins-set-permission` IPC 与 `setPermission` 桥接；`resolvePermissions` 统一计算有效授予；`syncHostEffects` 在权限为 `allow` 时应用定价桥梁、为 `ask/deny` 时撤销并保留插件 active。
4. 界面重构：Plugins 页为插件列表（中文名、简介、状态、启用胶囊开关），点击进入插件详情（简介、主开关、逐项权限中文说明与三态胶囊、卸载）；新增 Permissions 页表格列出全部 12 项权限，列包含权限（中文名+内部名）、说明、使用插件、胶囊开关，开关批量调整所有已安装使用者的允许/关闭状态，插件名可跳转详情；补充中文 i18n 与表格/胶囊样式。示例插件 `price-manager` 补充中文标题与简介。
5. 验收：Zig 21 项单测全绿（新增：权限模式切换不改变 active、定价桥梁随 allow/ask/deny 生效或撤销、模式跨重启保留、未声明能力拒绝修改）；Electron smoke 使用真实插件包：权限总表 12 行，`config.bridge.pricing` 中文标题为「修改对话计费费率」、使用插件 1 个、开关 12 个；插件详情切到「总是允许」后接口返回 `mode:"allow"`，启用后 `active` 且 `grants` 含 `config.bridge.pricing`，停用后 `installed`，卸载后列表为空且无残留 sidecar。`desktop_build_dependencies`、45 项 update 测试通过。

### 知识点提炼

- 权限是能力开关，不是插件运行开关；宿主必须在能力被使用的那一刻检查授予，而不是在启用时一刀切。
- 三态权限需要持久化用户选择，并与旧版仅保存授予清单的记录兼容；默认值应由能力目录元数据决定。
- 能力目录要带面向用户的中文名称与说明，内部绑定点只作为辅助信息或开发信息。

### 决议与计划

TodoIDs[]:
- TDa23e597e-9872-461b-8882-92b948b91362（权限模式与插件市场界面改版，已完成）
- TDdaded499-3f71-44ad-ba6d-96aa3bc2e46e（价格管理器父项：v5 规则模型与 ¥/$ 切换，计划中）
- TDf9592397-b1cb-43ef-963b-7706a2f71c40（插件市场索引与能力过滤，计划中）

## TL20261228T065222

### 纪要

1. 用户要求开始做模型计价器，并指出 pi-pricer 的配置方式是经多版凝练的最优解：不做深嵌套，全部扁平、模块拆装；同时纠正按模型名计价会令不同厂商同名模型冲突，要求每条模型记录有自己的唯一 ID。
2. 方案讨论后确定：计价器自己维护数据并把只读结果暴露给 FreeHand，避免耦合；先做设置页；第一版范围为模型库 + 绑定 + 生效 + 界面；不做每项目一份价格，全局统一价格；厂商不单独建库，而是每条模型绑定里可选关联哪个厂商，不关联厂商即该模型关闭（走 FreeHand 内置价）。发布文件固定为 `~/FreeHand/pricing.json`，设置页签名为「计价器」。
3. 实施：`src/core/pricing.zig` 实现 pi-pricer v5 风格五集合（rates/calendars/rules/plans/models）、16 位 hex `_id`、校验、乐观锁、原子写、删除引用保护、后创建规则覆盖先创建；第一版规则 `rateId` 恒真，`calendars` 留空。`provider` 为空/模型停用/方案无规则均不发布。生命周期在启用、权限切换、停用、卸载、失败时同步发布文件；`plugin.call` 承载 `pricing.*` 与 `pricing.connections`，要求计费权限为总是允许；FreeHand `Agent._rates()` 增加按 mtime 缓存的 `external_pricing()`，仅按 `connection_id + model` 命中。设置页新增「计价器」页签与模型/方案/规则/价格表四栏表单；`plugin/price-manager` 升级 0.2.0 并使用 `freehand-pricing/1`。
4. 验收：Zig 23 项单测；Python `external_pricing` 命中/未命中检查；Electron smoke 走完安装、权限设置、启用、创建价格表/规则/方案/模型绑定（`conn-smoke/deepseek-flash`）、发布 `~/FreeHand/pricing.json`（测试改到临时目录，1 条，`input=0.000002`、`output=0.000008`）、停用、卸载且发布文件被移除、无残留 sidecar。

### 知识点提炼

- 配置模块化来自扁平集合 + 不透明 ID 引用；嵌套会把模块锁死在父结构里。
- 模型身份要用 FreeHand 的 `connection_id + model`，连接 id 是本机随机 12 位 hex，只在本机唯一且删除重建会变化，因此计价器自己的 `_id` 必须独立。
- 插件数据与宿主消费物分离：插件拥有源数据，宿主只读派生快照，撤销只需移除快照。

### 决议与计划

TodoIDs[]:
- TDecb4a039-83db-494a-84cc-8c8bd0510de3（计价器第一版，已完成）
- TDdaded499-3f71-44ad-ba6d-96aa3bc2e46e（父项剩余：时段/日历规则、AI 配置、¥/$ 切换，计划中）

### TL20261228T065927 补充

用户指出插件界面应归插件包、源码应在项目内，不该把界面写死在 FreeHand 设置页，也不该把源码装进 `~/.freehand`。处理：将插件包迁至 `plugin/price-manager/`；把「计价器」界面完整移入 `plugin/price-manager/ui/index.js`（`definePlugin` + `mount(root, host)`），FreeHand 只保留 `plugins-ui-source` 通用加载与 `call/toast/confirm` 窄桥；卸载并清理真实档案中的临时安装副本。

## TL20261229T021500

### 纪要

1. 用户反馈设置页「计价器」内点击「＋ 新建方案 / 模型绑定 / 规则 / 价格表」没有任何交互与界面。定位为 `plugin/price-manager/ui/index.js` 四个表单渲染器中把 `this.dom` 的类方法解构后当普通函数调用，`this` 丢失，ES 模块严格模式下抛 `TypeError`，`render()` 已清空根节点后中断。修复为 `const dom = this.dom;` 后以 `dom.row()/dom.input()/dom.select()/dom.el()/dom.switchButton()` 正常调用，并新增 Bun 界面回归测试（DOM 桩，覆盖四类新建表单与保存 RPC）。
2. 用户要求计价器标签顺序参考 pi-pricer；对齐为「模型 → 价格表 → 日历 → 规则 → 方案」（数据依赖从左到右：价格表 → 日历/规则 → 方案 → 模型）。
3. 用户要求补齐 pi-pricer v5 缺失的界面与规则能力（AI 辅助暂缓）：Zig 核心新增 `calendars` 集合（`name`、`region?`、`dates[]`，日期必须两位补零：`YYYY-MM-DD` 或 `MM-DD`）与规则全条件（`timezone`、`weekdays`、`ranges`、`includeCalendars`、`excludeCalendars`、`includeDates`、`excludeDates`、`validUntil`），条件取交集、方案内 `createdAt` 后建覆盖先建（同一毫秒内强制递增）、按系统 `/usr/share/zoneinfo` 的 TZif 求值；新增 RPC `pricing.upsertCalendar/deleteCalendar`、只读 `pricing.resolve`（此刻生效预览）、只读 `pricing.models`（从 `<home>/models.json` 检索注册表，最多 30 条）；sidecar 主循环改为 `poll` 20 秒超时，空转时对启用中的计价器按当前时刻重发布，发布内容除 `publishedAt` 外未变则不重写文件。界面新增日历页、规则条件编辑（星期胶囊、时段行、时区候选、包含/排除日历、指定/排除日期、有效期）与中文摘要、模型名称输入防抖检索候选、模型卡片显示「此刻 $x 入 / $y 出（价格表 · 峰时规则? · 规则名）」。
4. 用户指出日期格式应明确要求补零；界面加严格正则校验与行内格式提示（`2026-10-01` / `10-01`），服务端 `InvalidDate` 文案同步。
5. 用户反馈多处排版瑕疵。根因是此前追加的计价器样式优先级低于 FreeHand 设置页全局规则（`dialog.settings :is(.card,.wb-field,…)` 行卡片样式、`.wb-field input { width: 100% }` 把复选框拉宽、`.wb-field > span` 挤压标签）。重写整段样式并限定在 `dialog.settings .pricer-form` 下：统一卡片容器与行分隔线、日期/时间输入统一尺寸、复选框恢复原生宽度、星期胶囊与添加按钮宽度约束、标签/候选人样式统一；用无头 Chromium + 假插件桥逐页截图复检。另修复 Plugins 页动作行紧贴卡片（`.pane > .settings-actions { margin-bottom: 12px }`）。

### 知识点提炼

- JS 类方法解构后调用会丢失 `this`，在 ES 模块严格模式下直接抛 `TypeError`；渲染器清空 DOM 后再抛错会表现为“点击无反应且页面空白”。
- 修改宿主页面里的插件样式必须压过设置页全局选择器（含 `:has()` 与 `input{width:100%}` 一类的隐性覆盖），并限定作用域（`dialog.settings .pricer-form …`）；视觉回归可用无头 Chromium 注入假 `window.freehand.plugins` 桥截图。
- 规则条件与 pi-pricer v5 完全对齐：单条规则条件为交集，规则间后创建覆盖先创建；时区求值读系统 TZif（`std.tz`）并换算本地日历日/星期/分钟数。
- 时间窗规则需要按时刻切换生效价：发布侧定时 tick（20 秒）重算并保持发布去重（忽略 `publishedAt`），FreeHand 消费侧无需改动。

### 决议与计划

TodoIDs[]:
- TD3c9e1a2-7b6f-4a10-9d3e-3f0b2c4a5e61（计价器 v5 条件引擎、日历与界面补齐，已完成）
- TDdaded499-3f71-44ad-ba6d-96aa3bc2e46e（价格管理器父项：剩余 AI 辅助、兜底价、导入导出，计划中）

## TL20261229T022500

### 纪要

1. 用户回忆并确认设计：在计价器设置里增加「启用货币种类自定义」开关与默认货币下拉框，用于切换全局计费货币（人民币 ¥ / 美元 $）。
2. 定案：只切换计费单位与显示符号，不做汇率换算（价格表数字按所选货币解释）；数据文件根新增可选 `currency: {enabled, code}`，支持 USD/CNY/EUR/GBP/JPY/HKD；新增 RPC `pricing.setCurrency`（走既有计费权限与授权弹框）；发布文件根输出 `currency: {code, symbol}`，未启用时不写；FreeHand `runtime/agent.py` 新增 `published_currency()`（mtime 缓存，默认 `$`），驱动 `status_line`、会话结束日志、`ui.cost_text`、会话列表、记录末尾与导出中的费用符号；停用插件、卸载或撤销计费权限时发布文件移除即回到 `$`。计价器自身文案（价格表单位、卡片符号）只读跟随当前货币。
3. 用户明确设置 UI 应放在「设置 → 工具 → 插件 → 计价器」的插件管理详情页（主开关/权限/卸载那一页），而非计价器业务页顶部。实现：FreeHand `renderPluginDetail` 在 Permissions 与 Uninstall 之间加「计费货币 / Billing currency」区块（仅对支持 `pricing.state` 的 `freehand-pricing/1` 插件显示；开关 + 条件显示的下拉框；i18n 补齐中文词条）；插件页移除货币设置块，仅保留只读符号跟随；插件列表刷新或详情打开时重新读取货币状态。
4. 用户指出 Plugins 页「从文件夹安装… / 重新加载插件」按钮应和左侧「已安装」标题对齐。改为设置页统一的 `section-head`（标题左、工具按钮右、同一水平线），删除原独立标题行；并给设置页动作行与下方卡片留 12px 间距。
5. 验收：Zig 26 项单测（含货币持久化/校验/发布/回退）；Bun 6 项测试；真实 sidecar 冒烟（条件规则、日历引用保护、非法日期、`pricing.resolve`、`pricing.models`、`setCurrency` 发布 CNY/¥ 且数字不变、关闭后字段消失）；FreeHand 侧脚本验证 `published_currency()` 与 `ui.cost_text()`；无头 Chromium 截图表单、货币区块与 Plugins 页。

### 知识点提炼

- 货币切换只需在“宿主读取的发布快照”上携带 `symbol`，由消费侧统一替换显示符号；源数据与发布快照都写 `currency`，停用/卸载/撤销权限即自动回退，无需额外清理。
- 插件特有但属于宿主管理界面的设置（如计费货币）放在插件详情页时，用一次只读 `pricing.state` 调用探测协议支持（`UnknownMethod` 即隐藏），避免在记录里新增协议字段。
- 设置页动作行与标题同行对齐应复用现有 `section-head` / `section-tools` 结构，而不是自建行布局。

### 决议与计划

TodoIDs[]:
- TDc4f2b8e-1a6d-4c9e-8b72-5d3a9e0f2c47（计费货币切换与设置落点，已完成）
- TDdaded499-3f71-44ad-ba6d-96aa3bc2e46e（价格管理器父项：剩余 AI 辅助、兜底价、导入导出，计划中）

## TL20261229T030649

### 纪要

1. 用户指出后续需要自行合并 FreeHand 官方上游更新，要求把对官方源码的修改降到最小、无侵入式。现状体检：`../FreeHand` 12 个官方文件被改、+1188/-26 行、49 个 hunk，其中 `web/app.js`（+608，13 hunk）与 `desktop/main.js`（+297，9 hunk）冲突风险最高。
2. 用户同意执行「三层隔离 + 薄钩子」重构：官方文件只保留带 `[freehand-plugins hook]` 哨兵的单行钩子；新增文件承载全部插件代码。实施：`desktop/main.js` 的 sidecar/IPC/权限流转/冒烟扩展拆入新文件 `desktop/plugin-host.js`，`desktop/preload.js` 窄桥拆入 `desktop/plugin-preload.js`；`web/app.js` 的 Plugins/Permissions 页、插件详情（含计费货币）、动态插件分组、`PluginSettingsHost`、`ViewModel`/`PluginStateClient`、权限询问框拆入 `web/plugins.js`，样式拆入 `web/plugins.css`，中文词条拆入 `web/plugins-i18n.js`（`i18n.js` 仅一行合并钩子），`index.html` 三行引入；`runtime/agent.py`、`ui.py`、`session.py`、`export.py`、`server.py` 中的计价桥逻辑集中到新文件 `src/freehand/pricing_bridge.py`（`external_pricing`、`published_currency`、插件 `ui/` 静态资源与票据）。
3. 结果：对官方文件的改动收敛为 13 个文件 +257/-18（其中 182 行为新增的 `plugin-sidecar.js`），每个文件 1–8 个 hunk，全部带哨兵；新增 7 个独立文件。`FreeHand` 本地分支 `local/plugins`（`main` 保持上游）；新增 `docs/UPSTREAM.md`、`scripts/check_hooks.py`、`scripts/sync_upstream.sh`（fetch → 概览 → rebase → 钩子检查 → 回归）。
4. 用户更正：计价器数据桥位置应为 `~/.FreeHand/pricing.json`（原为 `~/FreeHand/pricing.json`）。已修改 sidecar 默认发布根（`src/main.zig`）、`pricing_bridge.py` 读取路径与全部文档，并把现有发布文件迁移到新路径。
5. 验证：`check_hooks.py` 通过（10 个官方文件、7 个新增文件、22 处哨兵）；无头 Chromium 冒烟确认 Plugins 页、插件详情计费货币下拉（CNY）、Permissions 表（3 行）、动态插件页签（模型/价格表/日历/规则/方案）与模型卡片（此刻 ¥2 入 / ¥8 出）均正常；`pricing_bridge` 货币符号脚本检查通过；`py_compile` 全部通过。

### 知识点提炼

- 对活跃上游（每周多次改 `app.js`/`main.js`）的最小侵入做法是「新文件承载业务 + 官方文件单行哨兵钩子」，配合 `git rerun`/`rerere`、钩子检查脚本与回归命令；冲突时以上游为准重贴钩子。
- 把插件宿主逻辑从闭包中抽出时需显式注入上下文（pane/nav/select/page/draw/alive 与 tab 读写），并注意类声明 TDZ（先定义类再实例化）与同名局部变量遮蔽模块状态。
- 数据桥放在用户主目录隐藏目录 `~/.FreeHand/pricing.json`，避免在用户主目录暴露业务文件夹；路径只在 sidecar 发布根与 `pricing_bridge.py` 两处定义。

### 决议与计划

TodoIDs[]:
- TDdaded499-3f71-44ad-ba6d-96aa3bc2e46e（价格管理器父项）

## TL20261229T031943

### 纪要

1. 用户提议通过自定义插件改造默认「用量」图：首先让用量页跟随计价器的货币种类；其次增加输入（缓存命中 / 未命中缓存）、输出等价格占比，参考 DeepSeek 官方用量页的汇总卡片 + 堆叠柱状图 + 悬浮明细 + 按模型拆分的观感。
2. 架构扩展：能力目录新增 `ui.panel`（UI 作用域、默认 `allow`、无需确认，能力数 14 → 15）；插件清单 `ui.panels` 声明要接管的工作台面板名（当前 `usage`），`plugin.list` 记录附带 `ui_panels`、`has_ui_entry`；`workbench.js` 的 `render()` 开头新增钩子 `FreeHandPlugins.renderWorkbenchPanel(key, body, options)`，在 `plugins.js` 中查找启用、`ui.panel` 为 `allow`、声明该面板的插件，动态 import 其 `ui/index.js` 并调用 `panel(key, host)`，返回 DOM 元素则替换默认面板，否则回退官方页；`host` 提供 `usage()`、`limits()`、`toast()`。
3. 数据层：`workbench.py` 的 usage 响应新增 `currency`/`currencyCode`，每个会话行经 `pricing_bridge.augment_usage_row()` 补充 `cached`、`written`、`calls` 与 `costParts`（输入命中缓存/未命中缓存/缓存写/输出，按当前生效费率估算 plain = input − cached − written 后按比例缩放到会话 `cost_usd`；无费率或订阅制为 `null`）。
4. 新增示例插件 `plugin/usage-view/`（id `usage-view`，声明 `ui.panel` 与 `ui.panels: ["usage"]`）：顶部三张汇总卡（消费金额 + 货币代码、API 请求次数、Tokens）；消费金额按时间桶（7 天/本月/本年）堆叠柱状图，分段为输入命中缓存（浅橙）、输入未命中缓存（橙）、缓存写（粉红）、输出（蓝），悬浮提示给出该桶各项金额与合计；费用构成图例含金额与占比；按模型卡片显示费用占比条、命中/未命中/输出 tokens 与请求/会话数。样式使用可构造样式表（`adoptedStyleSheets`）注入，因为页面 CSP `default-src 'self'` 会拦截内联 `<style>`。
5. 验证：Zig 26 项单测通过；钩子检查通过（12 官方文件 / 7 新文件 / 24 哨兵）；真实 sidecar 冒烟确认目录含 `ui.panel`、`usage-view` 可安装并启用、record `ui_panels=["usage"]`、权限 `ui.panel:allow`；无头 Chromium 以种子会话渲染用量页并截图：三卡 `¥2.14 CNY / 20 次 / 3,330,000`、图例 `命中缓存 ¥0.30 14% · 未命中 ¥0.80 38% · 缓存写 ¥<0.01 0% · 输出 ¥1.03 48%`、模型 `deepseek-flash 80% / deepseek-chat 20%`、柱状图与悬浮提示正常，无 JS 异常。

### 知识点提炼

- FreeHand 页面 CSP 为 `default-src 'self'`，插件不能靠内联 `<style>` 注入样式；应用 `new CSSStyleSheet()` + `document.adoptedStyleSheets` 的 CSSOM 方式。
- 面板接管采用「插件声明 `ui.panels` + 能力 `ui.panel` + 宿主渲染钩子」：插件返回空或异常时回退官方实现，停用或撤销权限即恢复默认用量页。
- 费用构成的精度：会话 meta 只累计总 `cost_usd`，分项需按会话 tokens 与费率估算，再按比例归一到已记录的 `cost_usd`，既保证占比正确又不破坏官方总计。

### 决议与计划

TodoIDs[]:
- TD7b2e4f1a-9c3d-4f8e-b1a6-6d0c5e9a2f83（用量视图插件与工作台面板接管，已完成）
- TDdaded499-3f71-44ad-ba6d-96aa3bc2e46e（价格管理器父项）

## TL20261229T032926

### 纪要

1. 用户提供桌面上的 `DeepSeek 开放平台.webarchive`（Safari 网页归档，platform.deepseek.com/usage），要求对照借鉴改进用量视图插件。
2. 解析归档（plistlib 读取 WebMainResource/WebSubresources，含 HTML、ECharts 渲染出的 SVG、CSS 与主 JS）：提炼设计规范——汇总卡标签 14px、数值 29px/500/36px、单位 16px 次要色；卡片圆角 16px、内边距约 23/20；图表网格 3 条线（0 / 中值 / 最大值）透明度 12%、轴文字 12px `#969696`；柱状图高度 272px；tooltip 圆角 24px、内边距 12×24、标题 16px 加粗 + 行项 14px（名称次要色、数值主色等宽数字）；配色：费用橙 `#FD8D3C`、Tokens 三段蓝 `#A0DCFD`（输入命中缓存）/ `#60B3FE`（输入未命中缓存）/ `#0C70F3`（输出）、请求次数面积 `#70B2FE`(70% 透明填充)+`#0C70F3` 线；每模型区块含「API 请求次数」与「Tokens」两张图，标题右附合计。
3. 重写 `plugin/usage-view/ui/index.js`：抽象通用 `TimeChart`（堆叠柱 / 面积折线、3 网格线、悬浮命中层、圆角 tooltip）；主图改为 DeepSeek 风格消费金额堆叠柱（费用构成保留：命中缓存 / 未命中缓存 / 缓存写 / 输出），图例带金额与占比；按模型区块改为「标题 + 占比与金额 + 费用构成迷你条与图例 + API 请求次数面积图 + Tokens 三段蓝堆叠图」；x 轴修正到绘图区下方并按图表宽度控制刻度数（主图 4、模型图 2）；Tabs/汇总卡字号、圆角、tooltip 样式对齐归档；插件样式仍用 `adoptedStyleSheets`。
4. 验证：无头 Chromium 种子会话截图——三卡 `¥2.14 CNY / 20 次 / 3,330,000`、主图 4 刻度日期、消费金额悬浮（12月25日 ¥0.18 三行分项）、模型区块（deepseek-flash 80%·¥1.72、请求面积图 15、Tokens 2,450,000 堆叠与悬浮 200,000/100,000/30,000）均正常，无 JS 异常。

### 知识点提炼

- Safari webarchive 是 plist（`WebMainResource` + `WebSubresources`），可直接提取 HTML/CSS/JS 与 ECharts 生成的 SVG，用于还原设计规范（字号、间距、颜色、tooltip 形态）；ECharts 图表可按 SVG 里 `fill`/`stroke` 取精确色值。
- DeepSeek 用量页信息层级：汇总卡 → 时间/筛选 → 单指标堆叠柱（高 272）→ 按模型区块（每模型两张 2 列小图 + 标题合计）；图表坐标轴为 3 条横线、柱与 tooltip 分离渲染，tooltip 用大圆角浮层。
- 自绘图表用 DOM 柱 + SVG 面积折线 + 绝对定位 tooltip 即可贴近 ECharts 观感，且无需引入图表库依赖（符合插件轻量约束与 CSP）。

### 决议与计划

TodoIDs[]:
- TD7b2e4f1a-9c3d-4f8e-b1a6-6d0c5e9a2f83（用量视图插件与工作台面板接管；对照 DeepSeek 归档重做视觉与按模型图表，已完成）
- TDdaded499-3f71-44ad-ba6d-96aa3bc2e46e（价格管理器父项）

## TL20261229T034409

### 纪要

1. 用户确认按此前讨论落地：保留多服务时的「服务」筛选；新增「今天（按小时）」时间跨度；时间维度采用页面顶部统一切换（不按图拆分）；并对性能提出要求——把庞大的解析与计算放到 Zig 底层服务，页面 JS 只负责渲染，必要时再评估 WASM，目标是让 Harness 保持极速。
2. 数据源确认：每会话 `log/journal.jsonl` 记录了每次 `model_call`/`cache_keepalive` 的 `ts`、模型、input/cached/cache_write/output tokens 与 `cost_usd`（当前会话 321 条）；无 journal 的会话回退 `.state/meta.json`。
3. 新增 Zig 模块 `src/core/usage.zig` 与 sidecar RPC `usage.query`（`plugin.call`）：只要求插件已启用、声明 `ui.panel` 且权限为 `allow`；服务端完成会话扫描、journal 解析（按 mtime+size 缓存，Fast-path 跳过非调用行）、费率优先级（`config.pricing_per_token` → 发布文件条目）、费用构成估算与归一、按小时/天/月分桶（今天 24 桶 / 7 天 / 本月每天 / 12 月，时区用系统 TZif）、按模型聚合与服务标签过滤，直接输出前端渲染所需的紧凑 JSON（totals/buckets/models/services/currency）。`pricing.timezoneOffsetSeconds` 改为公开供复用。
4. 前端：`plugins.js` 的 `host.usage(params)` 改为调用 `plugin.call(record.id, "usage.query", params)`；`usage-view` 插件去掉全部聚合逻辑，仅渲染 sidecar 结果并加上「今天」周期与「服务」下拉（统一在顶部，切换即重新查询）；服务下拉限宽 180px。
5. Python 侧回退以进一步减少侵入：`workbench.py` 恢复为官方上游原样（删除用量行增强/货币字段钩子），`pricing_bridge` 移除 `augment_usage_row`/`_rates_for`/`published_currency_code`；钩子检查清单同步移除 `workbench.py`（11 个官方文件 / 7 新建文件 / 24 哨兵）。
6. 验证：Zig 27 项单测（新增 usage 服务：小时/天分桶、费用构成、keepalive、发布费率、meta 回退、服务过滤、模型排序）；真实 sidecar 冒烟（安装 usage-view、seed 3 会话 journal/meta、`usage.query` 今天/7 天/服务过滤/发布费率/meta 回退全通过；20 次查询中位数 **4.54 ms**、最大 8.43 ms）；无头 Chromium 以 sidecar 实际输出渲染：周视图 `¥3.43 CNY / 6 次 / 3,971,000`、3 个模型、服务下拉 4 项；今天视图 x 轴 `00:00 / 08:00 / 15:00 / 23:00`、24 桶（72 段柱）、14 点悬浮「¥1.56 / 命中 ¥0.08 · 未命中 ¥1.20 · 输出 ¥0.28」，无 JS 异常。

### 知识点提炼

- 用量页的重计算（日志扫描/解析/分桶/费率+构成归一/按模型聚合）放 Zig sidecar：常驻进程 + 文件 mtime/size 缓存 + Fast-path 行过滤，实测缓存命中后单次查询 ~4.5ms；页面 JS 退化为纯渲染，不阻塞渲染线程（也无需 WASM）。
- journal 提供 `ts` 级粒度与每次调用 `cost_usd`，比会话级 meta 更准确；meta 仍作为无 journal 会话的回退来源。
- 「今天」按小时、其余周期按天/月的分桶与统一时间维度切换，与 DeepSeek 用量页的交互一致；服务筛选与时间维度同排、多于一个服务才显示。
- 把计算下沉后，官方 `workbench.py`/Python 侧不再需要任何用量改动，上游侵入面进一步缩小到 11 个文件薄钩子。

### 决议与计划

TodoIDs[]:
- TD7b2e4f1a-9c3d-4f8e-b1a6-6d0c5e9a2f83（用量视图插件与工作台面板接管：Zig `usage.query` 聚合、今天小时视图、统一顶部切换，已完成）
- TDdaded499-3f71-44ad-ba6d-96aa3bc2e46e（价格管理器父项）

## TL20261229T035022（用量视图修复补充）

用户反馈两处问题：① 7 天视图全为「其他/未分类」灰色、没有费用构成颜色；② Tokens 图看不出命中缓存/未命中缓存/输出色差，且小时 tooltip 应显示区间（如 00:00~01:00）。处理：
- 根因：`parseSessionConfig` 对 arena 内的 `std.json` 解析结果调用 `deinit()`，ArenaAllocator 可能回收最后分配的内存，导致 `connection_id`/`model` 切片失效 → 发布文件费率查不到 → 费用全部归入 `other`。修复为不提前释放（解析结果生命周期跟随查询 arena）；单测补充「无 `pricing_per_token` 会话按发布条目解析出资费构成」用例。
- 小时桶新增 `tip` 字段（`00:00~01:00`，其余周期同 `label`），前端 tooltip 标题优先使用 `tip`。
- 堆叠柱对非零分段设最小 3% 可见高度（按比例归一剩余空间），保证占比极小的未命中/输出分段可见；Tokens 图下方新增三段蓝图例与各自 token 数。
- 验证：Zig 27 项单测通过；真实 sidecar 冒烟通过（中位数 6.7ms）；无头 Chromium 确认 7 天图例 `命中 ¥0.44 13% / 未命中 ¥2.22 65% / 输出 ¥0.77 23%`、Tokens 三段色与图例、小时 tooltip `14:00~15:00 ¥1.56`；已重新同步 sidecar 二进制与已安装插件界面。

## TL20261229T035505（Tokens 统计胶囊补充）

用户要求：去掉 Tokens 图下方的三段图例，把面板右上角的 Tokens 合计做成类似胶囊的无背景按钮，点击后弹出卡片显示命中缓存/未命中缓存/输出三项统计总和。实现：`buildTokensPanel()` 用 `.uv-pill` 无背景胶囊按钮取代纯文本合计，点击切换 `.uv-pop` 圆角卡片（三段蓝图例行 + 各自 token 数与合计说明），点击空白处自动关闭并同步 `aria-expanded`；删除模型卡片里的 `.uv-legend`。验证：无头 Chromium 确认模型内图例数量为 0、点击胶囊弹出 `输入（命中缓存）2,200,000 / 输入（未命中缓存）400,000 / 输出 61,000 / 合计 2,661,000 tokens（含缓存写）`、点击空白关闭；已同步已安装插件界面。

## TL20261229T035822（Tokens 胶囊交互修正）

用户反馈：点击后关闭仍残留胶囊背景色；希望改为鼠标经过或键盘聚焦即显示卡片，移出/失焦自动淡出。修复：封装 `.uv-pill-wrap`，卡片显隐完全交给 CSS `:hover` 与 `:focus-within`（`opacity/transform/visibility` 过渡 160ms，卡片顶部加 10px 透明桥避免指针经过间隙闪断），胶囊背景只在 `hover`/`focus-visible` 时出现；移除 JS 点击切换与 `aria-expanded` 状态，补充 `aria-controls`/`role=tooltip`。验证：无头 Chromium 焦点进入后 `popVisibility=visible, opacity=1`，失焦后 `hidden, opacity=0` 且胶囊背景恢复透明；鼠标移入显示并高亮胶囊，移出恢复；无 JS 异常。已同步已安装插件界面。


## TL20261229T045000

### 纪要

1. 用户要求以最小侵入方式把 GUI 性能做到极致，优先优化低配 4GB 内存机器：先做 Electron 进程层与渲染层低垂果实，再考虑会话索引与 WASM。
2. 第一轮落地：`plugin-performance.js` 集中 V8/Chromium 开关与通知窗口空闲销毁；发现并修复沙箱 preload 无法 `require` 本地文件的问题，插件窄桥改由 `session.setPreloads` 注册；渲染层新增 `content-visibility:auto` 与大代码块延迟高亮。
3. 借鉴 deepseek-harness：真正有效的是分页/投影缓存/视口懒渲染/基准门禁，而不是 WASM；FreeHand 上游已有 32 轮 512KB 分页、工具折叠与懒图，本轮只补缺口。

### 知识点提炼

- Electron 43 沙箱 preload 的 `require` 受限；`session.defaultSession.setPreloads` 可附加本地 preload 脚本，脚本内只能 `require("electron")`。
- 通知窗口只 hide 不销毁会长期保留一个 renderer 与 AudioService 进程；空闲 `destroy()` 后可回收。
- `content-visibility:auto` + `contain-intrinsic-size:auto <h>` 让长会话视口外 DOM 跳过布局/绘制；大代码块延迟到进入视口再高亮可降低首屏主线程阻塞。

### TodoIDs

- TDb2c94f60-perf-4a7e-9c3f-1e8a6d905b11


## TL20261229T050500

### 纪要

1. 用户确定先做 Zig sidecar 会话投影缓存/索引，目标：列表、用量、搜索零日志读取且缓存有界。
2. 新增 `src/core/sessions.zig` SessionIndex：摘要 + 用量事件 + 搜索片段投影，文件指纹增量更新，LRU 上限与容量上限，原子 checkpoint；用量服务复用该索引；`plugin.call` 增加只读 `sessions.list` / `sessions.search`。
3. 真实数据副本实测：冷解析 520ms（Debug 构建），热查询 5.8ms，列表 4.7ms，搜索 9ms，重启后从 checkpoint 零日志读取 6–9ms，checkpoint 154KB。

### 知识点提炼

- 投影缓存以文件指纹（mtime+size）失效，journal 追加只解析新增完整行；未完成末行不消费。
- 缓存必须同时限制会话数、事件总数、搜索文本字节数，并按 LRU 淘汰。
- checkpoint 原子写 + 启动校验指纹，可让重启后的列表/用量/搜索仍零日志读取。

### TodoIDs

- TDc3e8a1f72-perf-index-4b7e-9c3f-1e8a6d905b22


## TL20261229T051500

### 纪要

1. 用户要求给用量视图增加「会话列表/搜索」入口，直接复用 Zig sidecar 的会话投影索引。
2. `plugins.js` 面板宿主新增 `host.call(method, params)` 白名单（仅 `sessions.list` / `sessions.search`）；`usage-view` UI 顶部新增「用量分析 / 会话」页签，会话页签展示列表与搜索高亮结果，点击行打开会话。
3. 无头浏览器验证列表、搜索、高亮与请求次数均符合预期。

### 知识点提炼

- 插件面板宿主应只暴露显式白名单的方法，避免把任意 `plugin.call` 能力直接下放给界面插件。
- 搜索高亮用 `textContent` + `<mark>` 分段拼装，避免拼接 HTML 造成注入风险。

### TodoIDs

- TDa4f7c2e91-sessions-ui-4b7e-9c3f-1e8a6d905b33


## TL20261229T052500

### 纪要

1. 完成渲染器两项优化：视口外 Markdown 延迟渲染（`plugin-lazy-markdown.js` + app.js 两处哨兵钩子）与性能预算常规验证（`perf_report.py --compare/--save-baseline`、`docs/perf-baseline.json`、`scripts/verify.py`）。
2. headless 验证延迟占位、查找前渲染、滚动进入视口后渲染、可见节点立即渲染均通过；`scripts/verify.py` 全流程通过（钩子 12 官方/10 新增/33 哨兵、Zig 28 项、bun 9 项、空闲性能预算通过）。

### 知识点提炼

- 延迟渲染必须兼顾页内查找：`findTextRanges` 前先 `materializeAll`，避免搜索漏掉尚未渲染的消息。
- 性能预算比较需预留 RSS 噪声容差（15% + 10MB 级），否则单次测量抖动会误报。

### TodoIDs

- TDe6b1c4a80-lazy-md-verify-4b7e-9c3f-1e8a6d905b44


## TL20261229T061000

### 纪要

1. 用户问是否需要自动释放渲染内存、避免内存只涨不降。实测空闲实例 renderer 物理占用 72MB、JS 堆仅约 2–3MB（大头是 Chromium 基线而非泄漏）；但 `--expose-gc` 下把堆推到 107MB 再调 `window.gc()` 可回到 2.3MB，说明高点水位确实需要主动回收。
2. 新增 `src/freehand/web/plugin-memory-release.js`：页面隐藏 60 秒、或可见且 10 分钟无输入且无进行中回合时调用 `window.gc()` 两次并清理延迟 Markdown 的游离节点；5 分钟内不重复释放。`plugin-performance.js` 的 js-flags 增加 `--expose-gc`；`plugin-lazy-markdown.js` 暴露 `prune()`。
3. 打包应用实测：`FreeHandMemoryRelease.run()` 把 82.3MB 堆拉回 2.3MB；新增 4 项渲染器单测与 `--expose-gc` 断言，`check_hooks.py` 通过。

### 知识点提炼

- Electron 的 `app.commandLine.appendSwitch("js-flags", "--expose-gc")` 也会作用于渲染进程，渲染器可直接调用 `window.gc()`，无需 DevTools 协议。
- `performance.memory` 不实时；测量 V8 堆应使用 CDP `Runtime.getHeapUsage`。
- V8 的 `"x".repeat(1MB)` 可能是 rope 字符串（不立即分配字符内存），做堆增长实验要用数值数组或真正展平的字符串。

### TodoIDs

- TDf9a3c2b87-memory-release-4b7e-9c3f-1e8a6d905b55



## TL20261229T053500

### 纪要

1. 用户指出视口外懒渲染收益有限，提出「没打开的窗口/页面用完即丢，只渲染当前视窗部分」的方向。
2. 落地：服务端历史分页窗口默认收缩为 10 轮 / 160 行 / 200KB（可覆盖），减少每次挂载到 `#log` 的 DOM；新增 `plugin-lifecycle.js` 在设置对话框关闭后清空 DOM、抽屉关闭后移除 `.workbench` 面板 DOM（终端等保留）。
3. 验证：HistoryIndex 页大小测试与 headless 关闭/抽屉释放测试通过；`verify.py --skip-perf` 通过。

### 知识点提炼

- 长会话 DOM 规模首先取决于一次挂载多少轮消息；收缩分页窗口比单纯延迟渲染更直接。
- 隐藏的对话框/抽屉若不清空子树会持续持有 DOM 与事件监听，应在关闭时释放。

### TodoIDs

- TDf9a2b7e13-window-limit-4b7e-9c3f-1e8a6d905b55



## TL20261231T191657

### 纪要

1. 网关侧已在 `POST /v1/chat/completions` 的 `usage` 中回传 `credits`（积分）、`cost`（折合人民币，元）、`cost_currency`（固定 `CNY`），非流式在完整响应、流式在最后一个携带 `usage` 的 SSE chunk；网关侧价格表、规则、活动期与积分记账口径为计价唯一权威。
2. 确定 FreeHand-Custom 侧走「来源分流」：连接网关的模型以网关回报费用为准，直连厂商仍走本地计价器；不做插件注入计价器，也不再为网关模型在本地建价格表。
3. 落地：`pricing_bridge.py` 新增 `attach_reported_cost` / `reported_cost_info` / `remember_reported_cost` / `reported_cost_fields`，`published_currency(meta)` 支持会话币种优先；`providers.py` `Chat.usage()` 带入币种与积分；`agent.py` `account()` 网关回报费用优先于本地费率并写入 `meta`/journal；费用展示各钩子改传 `meta`。
4. 用量服务（Zig）：会话索引 `UsageEvent` 增加事件币种（由 journal `cost_currency` 映射，checkpoint 同步），`usage.query` 在发布文件未显式设置货币时按费用占比最大的事件币种决定展示符号；发布文件显式货币仍优先。
5. 验证：`scripts/check_gateway_cost.py` 端到端冒烟（流式/非流式网关费用优先、元符号、积分入账；普通上游仍走本地费率；口径未设时 `cost=0` 且积分照常入账）；`zig build test` 29 项通过（含新增事件币种用例）；`check_hooks.py` 通过（13 官方文件 / 12 新增文件 / 21 哨兵）。

### 知识点提炼

- 上游 `usage.cost` 在 FreeHand 里被映射为 `cost_usd` 且只在无本地费率时兜底；网关费用要生效必须带币种标记并在 `account()` 中优先于本地费率。
- FreeHand 费用展示符号原为全局发布符号；按会话 `meta.cost_symbol` 覆盖可同时支持网关人民币与本地计价器其他币种。
- 网关 `cost` 是口径折算值而非官方汇率；口径为 0 时 `cost=0`，应保留 `credits` 供后续展示。
- 用量视图币种取事件费用占比最大者可在未配置计价器货币时正确显示网关人民币；计价器显式货币设置始终优先。

### TodoIDs

- TDf78079fc-dfea-4075-8ab9-73f53f5c4c44



## TL20261231T194100

### 纪要

1. 明确计价器为「选择性覆盖」：计价器显式配置了（连接, 模型）费率的用本地换算；未配置的模型透传上游回报费用（网关 `cost`）；两者都无时沿用 FreeHand 内置美元费率，未来可接入自动汇率换算。
2. 优先级修正：此前网关回报优先于全部本地价格；现改为 `pricing_per_token` / `external_pricing()` 显式配置优先，未配置才用网关回报并置空本地 rate（避免内置 `PRICING` / `models.json` 误覆盖网关费用）。
3. 网关 `usage` 新增 `cost_parts` / `credits_parts`（`input_miss` / `input_hit` / `cache_write` / `output` 四项，和分别等于 `cost` / `credits`）。FreeHand 侧把它们带入规范化 usage、写入会话 `meta.cost_parts` 与 journal 事件 `cost_parts`；Zig 会话索引的 `UsageEvent` 保存币种与四项分项（checkpoint 兼容旧格式），`usage.query` 费用构成优先用事件自带分项，无分项时回退本地费率估算，仍无则计入「其他」。用量视图不再把网关连接全部归入「其他/未分类」。
4. 验证：`scripts/check_gateway_cost.py` 5 个场景通过（未配置计价器透传网关费用/币种/分项；计价器已配置时本地优先；普通上游不受影响；口径未设 cost=0 时积分与分项照常入账；非流式一致）；`zig build test` 29 项通过（含事件分项、币种回退与 checkpoint 重载断言）；`check_hooks.py` 通过。

### 知识点提炼

- 「谁出账谁报账」不等于「永远用上游回报」：本地计价器是选择性覆盖，显式配置优先，未配置透传。
- 费用构成无需再靠本地单价 × token 反推：上游直接回传四项分项即可精确归类，估算逻辑只作为无分项时的回退。
- 事件级币种与分项随 checkpoint 持久化，重启后用量视图仍正确显示币种与构成。
- 解析字段变化时必须递增 checkpoint 版本（`CHECKPOINT_VERSION`），否则旧缓存按文件指纹命中、不会重解析，新字段看起来永远缺失。

### TodoIDs

- TDf78079fc-dfea-4075-8ab9-73f53f5c4c44




## TL20270101T041500

### 纪要

1. 用户提出扩展方向：借鉴 Qoder 的模型偏好面板改造 FreeHand 输入框上的模型选框，并明确做成插件，用户可自行开启或关闭。
2. 面板借鉴的语义：表格按模型列出「思考（开关）」「思考强度」「显示状态（显示/隐藏）」「上下文窗口（按模型能力上限的滑块，如 512K / 1M）」，底部约束「至少保留一个可见且可用的模型」与说明「偏好全局生效，运行中的回复保持当前设置，下一轮开始生效」。
3. 用户确认三点：上下文窗口指每个模型自身提供的上下文大小（如 512K / 1M）；偏好全局生效（对所有会话统一）；入口采用「模型弹层 + 管理模型对话框」两段式。
4. 架构落点：新增界面能力 `ui.model_picker`（UI 作用域、默认允许、无需确认）；插件包 `plugin/model-prefs` 声明该能力，通过 `ui/index.js` 导出 `modelPicker(host)` 提供偏好读写与偏好管理对话框，偏好存共享状态命名空间 `model-prefs.prefs`；FreeHand 仅新增通用适配文件 `plugin-model-picker.js` 与哨兵钩子，官方静态文件不承载业务界面。
5. 生效机制：偏好按「连接 + 模型」记录；模型列表过滤隐藏项（当前使用中的模型始终可见，至少保留一个可见模型）；选中模型/打开会话时按偏好应用思考强度与上下文窗口（忙时走既有 `pending` 下一轮生效）；手动切换思考强度同步写回该模型偏好；会话 `config` 接口放开 `context_window` 整数校验，新会话创建时一并应用。插件停用、关闭或无权限时所有钩子退化为官方行为。

### 知识点提炼

- 插件扩展点的最小形态：新增能力 + 清单声明 + `ui/index.js` 导出约定 + 新增适配文件 + 官方文件单行哨兵钩子，与 `ui.panel` 的工作台面板接管保持一致的模式。
- 模型偏好属于「连接 + 模型」维度：模型名归属于连接，作用域取全局（所有会话）而不是单个会话；偏好数据放插件命名空间，避免污染 FreeHand 配置。
- 上下文窗口是模型能力上限内的会话配置 `context_window`，只能往下调不能超过模型真实上限；压缩阈值依赖该值。
- `context_window` 在 FreeHand 中既受 provider 上限约束，又是新会话 `model_changes()` 的派生字段，要全局生效必须让会话配置接口可写且新会话创建时携带。

### TodoIDs

- TD5a7c2e91-model-prefs-4b7e-9c3f-1e8a6d905b66


## TL20270101T053500

### 纪要

1. 确立四仓结构与仓库名：`Titor-Z/FreeHand`（官方 fork 与插件宿主壳，负责 GitHub Actions 编译发布修改版 FreeHand）、`Titor-Z/FreeHand-Plugin-Running`（插件运行时本体，Zig sidecar、能力目录、契约与测试）、`Titor-Z/FreeHand-Plugins`（官方插件集合）、`Titor-Z/FreeHand-Dev-Workspace`（全局开发入口，只放文档不写版本）。
2. 插件集合不维护索引文件与集合元数据：每个插件是一级目录（如 `price-manager/`、`model-prefs/`、`usage-view/`），每个目录像独立仓库一样维护自己的版本号（`manifest.version`）与最低支持运行时版本（`manifest.engines.running`），互不依赖、独立迭代。
3. 两个项目解除耦合：FreeHand 仓库只承载插件运行时嵌入点（Electron 注入、Python 接缝、单行哨兵钩子）与发行版构建；运行时源码迁至 `FreeHand-Plugin-Running`，插件源码迁至 `FreeHand-Plugins`，开发态 sidecar 路径由 `../FreeHand-Custom/` 改为 `../FreeHand-Plugin-Running/`。
4. 运行时新增版本常量 `plugin_running_version = "0.1.0"`（`src/core/version.zig`）；清单解析新增可选 `engines.running`（缺省 `>=0.0.0` 保持旧清单兼容）；生命周期校验增加 `RuntimeIncompatible`，不满足时拒绝加载。三个官方插件清单均声明 `"running": ">=0.1.0"`。
5. 开发规范与文档结构固化到每个仓库：根目录 `AGENTS.md`（进度看板：计划中 / 已完成 / 已发布；认知修正；开发规范；备注）、`docs/Taolun.md`（会议纪要 + 知识点提炼 + TodoIDs[]）、`docs/Release.md`（按版本倒序）、`CHANGELOG`（仅最新版本发布内容）；`AGENTS.md` 不上传 GitHub，`.gitignore` 忽略；其余文档随仓库提交。
6. 拆仓结果与验证：运行时仓库 `zig build test` 与 2 项 sidecar 冒烟通过；插件仓库 8 项界面测试通过；FreeHand 仓库钩子检查通过（14 官方文件 / 13 新增文件 / 70 哨兵）与 10 项插件宿主测试通过；FreeHand 工作区改动已提交到 `local/plugins` 分支。
7. 已知遗留：FreeHand 官方源码内仍保留性能优化四项、网关回传费用、模型选框适配等非运行时改动，登记为计划中任务后续迁出或提交上游；GitHub Actions 编译发布流水线尚未建立，登记为计划中任务。

### 知识点提炼

- 一切皆插件的边界：fork 仓库只保留「插件宿主运行时 + 单行哨兵钩子」，其余功能必须经插件能力实现；能力目录应提供通用宿主扩展点，而不是按功能命名的专用协议。
- 插件集合不需要市场索引：目录即插件，版本与兼容性由目录内 `manifest.json` 的 `version` 与 `engines.running` 自描述。
- 清单兼容采用 SemVer 范围：`engines.freehand` 面向宿主版本，`engines.running` 面向运行时版本，`engines.catalog` 面向能力目录版本；三者分别校验。
- 运行时与宿主的开发态路径约定：FreeHand 从 `../FreeHand-Plugin-Running/zig-out/bin/` 查找 sidecar，打包态从 `resources/freehand/` 查找。
- 文档规范：讨论记录以会议秘书口吻陈述句书写，TaolunID 贯穿讨论、进度与发布；`AGENTS.md` 为内部看板不上传；`CHANGELOG` 仅保留最新发布内容供 GitHub Actions 使用。

### TodoIDs[]

- TD1b9188f7-c9c5-409c-877b-0205ab4e5167（运行时仓库 FreeHand-Plugin-Running 独立，已完成）
- TDa8c56055-b0f8-400e-814e-77fa75b4c5af（插件集合仓库 FreeHand-Plugins 独立，已完成）
- TD5c9305e0-5745-4164-b4c3-0dbcc21fc67f（FreeHand fork 仓库迁移与宿主壳整理，已完成）
- TDdba89fe0-5474-441c-8b7c-6d9999e37cb3（FreeHand-Dev-Workspace 与四仓文档规范，已完成）
- TD74c10853-bb62-4b93-9243-73804dec5e14（插件清单 engines.running 运行时版本校验，已完成）
- TD3195eb5a-e05e-4776-b624-805b52fd5cde（GitHub Actions 编译与发布流水线，计划中）
- TDe8ccaff0-7128-4ecf-9a7f-789c1630d16b（能力目录 v2 通用界面插槽，计划中）
- TD5a2830ef-4097-4e36-acaa-a029a4aad679（迁出 FreeHand 非运行时改动，计划中）
- TDa51d83cb-4dd3-4c87-bbe8-024272a3bebc（无索引插件安装来源与兼容机制，计划中）


## TL20270101T054500

### 纪要

1. 非运行时改动的迁移分流确定：宿主/进程/账务层（Electron 启动调优、通知窗口空闲销毁、历史分页窗口限制、网关回传费用、模型选框适配）内置到运行时宿主适配层；渲染层性能优化（视口外 Markdown 延迟渲染、大代码块延迟高亮、渲染器空闲内存释放、关闭设置/抽屉释放 DOM）迁出为官方插件。
2. 新建官方插件 `performance`（中文名「性能优化」），作为独立插件安装与启停；插件设置页参考插件详情页 UI，逐项列出每项性能优化（名称、说明、当前状态、开关），可单独关闭任意一项；插件停用或卸载时所有优化回到官方默认行为。
3. 性能插件采用「插件界面 + 运行时执行」架构：插件保存开关到共享状态命名空间（或插件配置），运行时宿主适配层读取并按开关应用；渲染层 Hook 由新增能力 `ui.render_hook` 提供，主进程与历史分页开关由新增宿主能力 `host.performance` 提供。
4. 开关生效时机：渲染层四项可即时热切换；Electron 启动参数（V8 flags / Chromium feature）与窗口偏好需在应用启动前应用，界面标注「重启后生效」；通知窗口回收、历史分页即时生效。
5. 迁移顺序：先做宿主层内置迁移（FreeHand 只保留单行哨兵，宿主适配层归运行时所有），再补能力目录 v2 的通用渲染 Hook，最后把四项渲染优化迁入 `performance` 插件并删除 FreeHand 中的旧实现文件。
6. 网关回传费用与性能优化成熟后向 FreeHand 官方提上游 PR，进一步缩小 fork 体积。

### 知识点提炼

- 性能优化插件不是直接改 FreeHand，而是「插件只负责配置与 UI，运行时负责执行」：插件写配置，宿主适配层按配置挂载/卸载优化实现。
- 能热切换的优化与需重启生效的优化要在界面区分标注，避免用户误以为开关即时生效。
- 可卸载插件的宿主能力必须存在「无插件时的默认行为」：默认全部关闭，回到官方原样。
- 渲染层扩展需要通用 `ui.render_hook` 能力，而不是为每项优化在官方文件里新增专用 Hook。

### TodoIDs[]

- TDe4b0c2f1-8a7d-4c63-b5e9-2f1a9d6c3b70（官方性能优化插件 performance，计划中）
- TD9a7e5d13-4c2b-4f86-a1d0-6b3e8f2c5a94（宿主适配层内置迁移，计划中）
- TDc2f8a6b4-7d1e-4a39-9e5c-0a6d3b1f8e72（能力目录 v2：ui.render_hook 与 host.performance，计划中）
