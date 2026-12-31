# 插件市场架构设计 — 生命周期底座

> 来源讨论：TL20261228T053134、TL20261228T053636。
> 本文定义 FreeHand-Custom 插件市场的核心结构、角色边界与生命周期。后续加载器、Zig 运行时、价格管理器及各插件均以此为准。

## 1. 定位

插件市场由三部分组成：**宿主发布的能力目录**、**可托管的元数据索引**、**本机生命周期运行时**。

用户可以从索引中发现插件，安装后启停、更新或卸载；宿主按能力目录决定插件能用哪些接口。所有插件的安装态与运行状态由本机运行时统一管理，不依赖中心化服务。

设计目标按优先级排列：

1. 上游 FreeHand 可随时拉取与编译，插件体系不进入 `src/freehand/runtime/`。
2. 插件的启停与更新可逆，故障不拖垮主应用。
3. 能力由宿主定义并版本化，默认克制，确有必要即可显式放开。
4. 索引与安装包分离，索引只描述，不执行。

## 2. 运行时角色与边界

| 角色 | 所在位置 | 职责 | 不负责 |
|---|---|---|---|
| Zig sidecar 运行时 | `desktop/main.js` 按需拉起的独立进程 | 生命周期状态唯一写入者；索引读取校验、包下载核验、安装态持久化、插件宿主半执行、配置桥梁写入 | 不渲染界面，不持有 Electron 窗口 |
| Electron 浏览器半 | `desktop/preload.js` + 插件 `ui/` | 通过 `contextBridge` 发送市场命令、订阅生命周期事件、加载插件界面资源 | 不直接写磁盘状态，不拿 Node 权限 |
| FreeHand Python 服务 | `src/freehand/server.py`、`workbench.py` | 保留 `/api/capabilities`、`/api/plugins/<id>/` 静态路由与既有设置入口的接缝 | 不维护插件生命周期状态 |
| 索引生成器 | FreeHand-Custom 仓库内的离线工具 | 读取包来源，生成并校验 `index.json` | 不安装、不执行任何包代码 |
| FreeHand `runtime/` | `src/freehand/runtime/` | 保持原样 | 不感知插件存在 |

`desktop/main.js` 的窗口为 `contextIsolation: true`、`nodeIntegration: false`、`sandbox: true`。浏览器半的全部宿主能力经由 `preload.js` 暴露的一条窄桥传递，命令经主进程转发到 Zig sidecar 的 loopback 接口。

## 3. 核心对象模型

### 3.1 能力目录（CapabilityCatalog）

宿主实现并发布的能力清单，带目录版本号 `fh-cap:1`。插件不能自定义或扩展能力名。

每条能力包含：名称、版本范围、作用域（`ui` / `config` / `host` / `model`）、宿主绑定位置、参数 schema、默认是否授予、是否需要用户确认。

作用域用于展示影响范围，不是绝对拦截。`model` 与请求路径相关能力默认关闭，用户在安装或详情中显式开启后写入授予清单。

### 3.2 市场索引（MarketIndex）

格式 1 的静态 JSON，可放在任意 HTTPS 静态主机或 Git 仓库中。用户自行添加索引源，宿主不内置任何索引源。

每个插件条目列出名称、标题、描述、图标、作者、版本列表；每个版本携带精确来源（npm 版本、Git 提交、本地包）、发布时间、`engines.freehand` 与 `requires`。

索引不执行代码，也不保证包内容可信；安装确认界面展示精确来源与能力请求。

### 3.3 插件包（PluginPackage）

一个目录或压缩包，包含：

- `manifest.json`：id、版本、`engines.freehand`、`requires`、界面入口、宿主入口、资源清单、校验值。
- `ui/`：JS / HTML / CSS / WASM，浏览器半资源。
- `host/`（可选）：Zig 运行时模块或 WASM，宿主半实现。
- `config.json`（可选）：插件命名空间配置。

### 3.4 安装记录（PluginRecord）

本机的唯一事实来源，记录精确版本、来源与哈希、启用开关、能力授予清单、运行状态、上一可用版本路径。以原子写与乐观锁持久化，避免并发修改丢失。

### 3.5 可逆挂载（EffectScope）

插件每次向宿主注册命令、抽屉页、设置页、API action、样式或配置桥梁，都登记为一条可逆 effect。停用、更新、卸载时按注册的逆序全部撤销。

## 4. 生命周期状态机

状态：`discovered`、`installed`、`enabled`、`loaded`、`active`、`error`、`absent`。

| 转换 | 前置状态 | 守卫条件 | 副作用 | 失败处理 |
|---|---|---|---|---|
| `discover` | `absent` | 索引源已配置且格式校验通过 | 写入索引缓存，标注兼容性与已安装状态 | 保留上次成功缓存，记录源错误 |
| `install` | `discovered` / `absent` | 用户确认来源与能力请求；版本与能力兼容 | 精确来源下载 → SHA256 核验 → 解压至暂存目录 → 原子移入 `plugins/<id>` → 写入记录 | 清理暂存目录，状态回到转换前 |
| `enable` | `installed` | manifest 校验通过；授予清单完整 | 标记开机加载 | 状态回到 `installed` |
| `load` | `enabled` | 宿主半启动成功；能力按表授予 | 读取 manifest → 启动 Zig 宿主半 → 注册浏览器半资源 → 建立 effect 作用域 | 进入 `error`，记录原因，不影响其他插件 |
| `activate` | `loaded` | 界面入口可用 | 挂载命令、抽屉页、设置页；订阅事件 | 撤销已登记 effect，回退到 `loaded` 或 `error` |
| `disable` | `active` / `loaded` | 无 | 逆序撤销 effect → 卸载界面 → 停止宿主半 → 保留记录 | 强制清理残留 effect 后落 `installed` |
| `update` | `installed` / `active` | 目标版本兼容且哈希核验通过 | 先停用并暂存旧版本 → 安装新版本 → 重新 `load` 与 `activate` | 原子切回旧版本目录并恢复启用态 |
| `uninstall` | `installed` / `disabled` / `error` | 无 | 先停用 → 删除插件目录与命名空间配置 → 删除记录（保留用户数据需显式选择） | 保留目录与记录，报告失败原因 |
| `quarantine` | 任意运行态 | 宿主半崩溃或 effect 抛错 | 逆序撤销 effect，标记 `error` 与错误摘要 | 用户可选择重试、停用或回滚 |

启动顺序与卸载顺序严格相反：**宿主半先启动、界面半后挂载；界面半先撤销、宿主半后停止**。

## 5. 关键流程

### 5.1 应用启动

1. `desktop/main.js` 拉起 Zig sidecar，传入 FreeHand 数据目录与能力目录版本。
2. Sidecar 读取安装记录，仅加载启用态插件。
3. 对每个插件验证版本、校验 manifest、授予能力、启动宿主半，产出界面挂载清单。
4. `preload.js` 建立窄桥，主页面按清单注入样式与命令入口。
5. 任一插件加载失败进入 `error`，其余插件与主应用正常启动。

### 5.2 发现与安装

1. 用户添加索引源；sidecar 校验 URL 与格式，缓存解析结果。
2. 兼容性解析器用 `engines.freehand` 与 `requires` 对每个版本求值，输出：兼容、不兼容原因、需用户确认的能力。
3. 用户选择版本并确认来源与能力请求后执行安装。
4. 安装只接受精确版本与 SHA256 核验，完成后写入安装记录，默认处于已安装未启用状态。

### 5.3 启用与停用

启用触发 `load` 与 `activate`；停用触发逆序 effect 撤销。停用不删除文件与配置，恢复启用不需要重新下载。

### 5.4 更新与回滚

更新始终使用精确目标版本，先安装到 `<id>.next` 暂存目录；核验通过后原子切换，旧版本目录保留一份作为回滚目标。新版本加载或激活失败自动切回旧版本。

## 6. 能力目录与授予策略

v0 能力目录由宿主实现并随迭代扩充：

| 能力 | 作用域 | 默认授予 | 说明 |
|---|---|---|---|
| `ui.drawer` / `ui.command` / `ui.settings` / `ui.panel` / `ui.model_picker` / `ui.render_hook` | `ui` | `allow` | 抽屉页、命令面板项、设置页、工作台/设置面板接管（`ui.panel`）、模型选框增强（`ui.model_picker`）、通用界面渲染钩子（`ui.render_hook`：消息渲染、代码高亮、查找前、抽屉关闭） |
| `config.namespace` | `config` | `allow` | 仅插件自身 `config.json` 命名空间 |
| `state.shared.read` / `state.shared.write` | `config` | `allow` | 全局共享命名空间状态（任意插件可读，命名空间只有拥有者可写） |
| `api.action` | `host` | `allow` | 注册限定前缀的 `/api/*` action |
| `host.call` | `host` | `allow` | 插件作用域的 Zig sidecar RPC |
| `host.performance` | `host` | `allow` | 写入运行时性能开关（启动调优、通知窗口回收、历史分页窗口），由宿主适配层读取执行 |
| `i18n` | `ui` | `allow` | 追加 UI chrome 词条 |
| `config.bridge.pricing` | `config` | `ask` | 写入 `pricing_per_token`、发布计价文件等配置桥梁 |
| `connector.rewrite` | `host` | `ask` | 进入请求路径的连接预设与中转 |
| `prompt.note` / `transcript.edit` / `tool.register` | `model` | `ask` | 预留模型面能力，待宿主实现后进入目录 |

共 18 项能力；每项权限按插件持久化三态模式 `allow`（总是允许）/ `ask`（使用时提示，弹 Android 式授权框）/ `deny`（关闭），并写入 `state.json` 的 `modes`。关闭或提示某项权限只限制依赖该能力的行为，不停用插件；默认模式来自能力目录（默认能力 `allow`，敏感能力 `ask`）。新增模型面能力时先由宿主实现并发布到目录，再由插件声明。

## 7. 模块结构与设计模式

生命周期核心由 Zig sidecar 实现；`FreeHand-Custom` 中的 TypeScript 类承担客户端 SDK、索引校验与离线索引生成。

| 模块 | 模式 | 职责 |
|---|---|---|
| `CapabilityCatalog` | 注册表 | 宿主能力目录的版本化注册与查询 |
| `IndexSource` / `HttpIndexSource` / `GitIndexSource` / `LocalIndexSource` | 策略 | 索引源读取与格式校验 |
| `CompatibilityResolver` | 规格说明 | `engines.freehand` 与 `requires` 的兼容求值 |
| `PackageSource` / `NpmPackageSource` / `GitPackageSource` / `LocalPackageSource` | 策略 | 精确版本获取与 SHA256 核验 |
| `PluginRepository` | 仓储 | 安装目录与 `state.json` 的原子读写、乐观锁 |
| `LifecycleManager` | 状态机 | 安装、启停、更新、回滚、卸载与故障隔离 |
| `EffectScope` | 可逆命令 | 登记与逆序撤销插件挂载 |
| `HostAdapter` / `ElectronBridgeAdapter` / `FreeHandServerAdapter` / `ZigSidecarAdapter` | 适配器 | 统一宿主侧注入与通信接口 |
| `MarketplaceFacade` | 外观 | 向界面与桥暴露统一命令与事件 |
| `MarketplaceController` / `MarketplaceView` / `PluginRecord` | MVC | 插件抽屉页的交互与呈现 |

## 8. 不变量与验证

以下条目作为后续实现的验收条件：

1. 仅启用默认能力时，加载插件前后 `transcript.json`、`prompt.md`、`tool_specs` 与会话 `config.json` 的哈希不变。
2. 索引读取阶段不下载并执行包代码；安装阶段未在哈希核验通过前不进入插件目录。
3. 生命周期状态只有 Zig sidecar 一个写入者；浏览器半与 Python 服务只发命令或读取状态。
4. 停用或更新失败后，effect 数量归零，上一可用版本可恢复。
5. 单个插件的加载或运行异常被隔离为 `error` 状态，不阻塞主应用与其他插件。
6. FreeHand 上游pull 后，仅需重新应用 `desktop/` 与 `server.py` 的少量加载钩子；`~/.freehand/plugins/` 与 `~/.freehand/marketplace/` 不受影响。

## 9. 演进策略

- 能力目录主版本内只增不删；废弃能力标记弃用并保留兼容窗口。
- 索引格式与 `state.json` 均带版本号，读取旧版本时执行幂等迁移。
- 插件版本锁定到精确来源与哈希，不使用浮动标签作为安装目标。
- 市场索引按宿主能力目录版本过滤展示，不兼容版本仍可见但标注原因。

## 10. 落地顺序

| 顺序 | 内容 | TodoID |
|---|---|---|
| 1 | 本架构与数据契约 | TD7178f778-f3c2-425f-b7e8-85298417164c |
| 2 | Zig sidecar 运行时与生命周期状态机（含 manifest/能力目录契约） | TDe2d1cc67-4ef2-40fd-8997-1da8b5d38978 |
| 3 | 加载器与 manifest 能力契约（薄适配层） | TD7fadf22f-ff0d-4700-812c-e4253b623899 |
| 4 | 价格管理器插件（首个闭环） | TDdaded499-3f71-44ad-ba6d-96aa3bc2e46e |
| 5 | 市场索引生成器与能力过滤 | TDf9592397-b1cb-43ef-963b-7706a2f71c40 |
| 6 | context 抽屉增强、字体选择器、中转连接器 | 对应各自 TodoID |
