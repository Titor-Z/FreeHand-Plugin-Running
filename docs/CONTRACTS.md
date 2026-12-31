# 数据契约与接口

> 来源讨论：TL20261228T053636。
> 本文定义 `docs/ARCHITECTURE.md` 中各层之间的数据格式与调用接口。字段名一律使用英文，文档说明使用中文。

## 1. 目录布局

```text
~/.freehand/
  marketplace/
    indexes.json            # 用户配置的索引源列表
    cache/<hash>/index.json # 索引解析缓存
    state.json              # 安装记录、启用开关、能力授予、版本锁定
  plugins/<id>/
    manifest.json
    ui/                     # JS / HTML / CSS / WASM
    host/                   # 可选，Zig 运行时模块或 WASM
    config.json             # 插件命名空间配置
    .previous/              # 更新时保留的上一可用版本
```

## 2. 能力目录条目

由宿主实现并发布，通过 `GET /api/capabilities` 与 sidecar `capabilities.get` 暴露。

```json
{
  "catalogVersion": "fh-cap:1",
  "capabilities": [
    {
      "name": "ui.drawer",
      "version": "1.0.0",
      "scope": "ui",
      "binding": "web/app.js:openDrawer",
      "schema": {},
      "defaultGranted": true,
      "requiresConsent": false
    }
  ]
}
```

字段说明：

| 字段 | 含义 |
|---|---|
| `catalogVersion` | 能力目录版本，插件按此判断宿主代际 |
| `name` | 稳定能力名，宿主所有，插件不可自定义 |
| `version` | 能力实现版本，遵循 SemVer |
| `scope` | `ui` / `config` / `host` / `model`，表示影响范围 |
| `binding` | 宿主侧实现位置或接口标识 |
| `schema` | 该能力接受的参数 schema |
| `defaultGranted` | 默认是否授予 |
| `requiresConsent` | 授予前是否需要用户确认 |

## 3. 插件清单 manifest.json

```json
{
  "id": "price-manager",
  "version": "1.0.0",
  "engines": { "freehand": ">=0.2.0", "catalog": "^1" },
  "requires": {
    "ui.drawer": "^1.0.0",
    "config.bridge.pricing": "^1.0.0"
  },
  "ui": { "entry": "ui/index.js", "styles": ["ui/style.css"] },
  "host": { "entry": "host/price_engine.wasm", "protocol": "zig-rpc/1" },
  "display": { "title": { "en": "Price Manager", "zh": "价格管理器" } },
  "files": { "sha256": "<manifest 与资源清单的校验和>" }
}
```

`requires` 是插件对宿主能力的请求清单，不是权限自述；加载时按能力目录逐项核对。默认不授予的能力需在授予清单中显式开启。

## 4. 市场索引 index.json（格式 1）

索引是纯元数据，可托管在任意 HTTPS 静态主机或 Git 仓库。

```json
{
  "format": 1,
  "title": { "en": "Local Plugins", "zh": "本地插件" },
  "plugins": [
    {
      "name": "price-manager",
      "title": { "en": "Price Manager", "zh": "价格管理器" },
      "versions": [
        {
          "version": "1.0.0",
          "publishTimestamp": 1798420000,
          "source": { "type": "git", "url": "https://example.com/plugins.git", "commit": "<40 位 SHA>", "path": "plugin/price-manager" },
          "engines": { "freehand": ">=0.2.0", "catalog": "^1" },
          "requires": { "ui.drawer": "^1.0.0", "config.bridge.pricing": "^1.0.0" },
          "sha256": "<包归档校验和>"
        }
      ]
    }
  ]
}
```

索引校验规则：

- `format` 必须为 `1`；版本在同一插件内唯一，`source.type` 必须为已知类型。
- 索引只列出精确来源（npm 精确版本、Git 固定提交或本地包），不接受浮动标签作为安装目标。
- 索引校验失败时拒绝整个索引，保留上次成功缓存并报告 JSON 路径。
- 索引大小上限 128 MiB；图标内联上限 32 KiB。

## 5. 安装态 state.json

由 Zig sidecar 单一写入，写入采用临时文件与原子 rename，并带乐观锁。

```json
{
  "version": 1,
  "catalog_version": "fh-cap:1",
  "installed": {
    "price-manager": {
      "version": "1.0.0",
      "source_path": "/path/to/local/package",
      "sha256": "<目录确定性摘要>",
      "enabled": true,
      "grants": ["ui.drawer", "config.bridge.pricing"],
      "modes": { "ui.drawer": "allow", "config.bridge.pricing": "allow" },
      "status": "active",
      "previous_version": "0.9.0",
      "last_error": null
    }
  }
}
```

`status` 取值：`installed` / `enabled` / `loaded` / `active` / `error`。首切来源为本地目录包，`source_path` 记录来源目录，`sha256` 为目录内容按相对路径排序后的确定性摘要；后续接入 npm/Git 来源时在记录中扩展 `source` 字段。`modes` 保存每个权限的用户模式：`allow`（总是允许）/ `ask`（使用时提示）/ `deny`（关闭）；`grants` 为当前有效允许的能力清单（由 `modes` 派生，保留兼容）；默认能力默认 `allow`，敏感能力默认 `ask`。`plugin.*` RPC 返回的记录在磁盘字段之外附带已安装清单的 `title`、`description`、`requires`、`permissions`（`[{name, mode}]`）与 `consent_required`，供界面展示；磁盘 `state.json` 不保存这些派生字段。

能力目录条目在 `name`、`version`、`scope`、`binding`、`default_granted`、`requires_consent` 之外包含中文 `title` 与 `description`，供 Plugins 与 Permissions 页面直接展示，不再由界面硬编码说明。

## 6. Zig sidecar loopback 接口

主进程经 IPC 转发到本机回环地址，仅监听 127.0.0.1，请求头 `x-freehand-token` 携带启动时传入的令牌鉴权（`--token` 或环境变量 `FREEHAND_PLUGIN_TOKEN`）。`POST /rpc` 请求体为 `{"method":"...","params":{...}}`，响应为 `{"ok":true,"result":...}` 或 `{"ok":false,"error":{"code":"...","message":"..."}}`；`GET /health` 用于存活探测。

| 方法 | 状态 | 用途 |
|---|---|---|
| `capabilities.get` | 已实现 | 返回能力目录与版本 |
| `plugin.install` / `plugin.update` / `plugin.uninstall` | 已实现 | 变更安装态（首切 `source_dir` 本地目录包） |
| `plugin.enable` / `plugin.disable` | 已实现 | 启停插件；`grants` 传入本次显式设为 `allow` 的能力，权限不足不再阻止启用 |
| `plugin.setPermission` | 已实现 | 设置单个权限模式 `allow`（总是允许）/ `ask`（使用时提示）/ `deny`（关闭）；插件保持运行，只同步受限行为 |
| `plugin.list` / `plugin.status` | 已实现 | 查询安装记录与运行状态（附带 `title`、`description`、`requires`、`permissions`、`has_settings_ui`、`consent_required`） |
| `plugin.reload` | 已实现 | 热替换：从 `source_path` 重新复制并原子切换、重新激活；界面模块缓存失效 |
| `plugin.call` | 已实现 | 插件作用域 RPC：当前承载 `freehand-pricing/1` 的 `pricing.*`（含 `pricing.resolve`、`pricing.models`、`pricing.setCurrency`）；`state.*` 为独立顶层 RPC |
| `state.get` / `state.set` / `state.list` / `state.events` | 已实现 | 全局共享命名空间状态（见下） |
| `indexes.list` / `indexes.add` / `indexes.remove` | 计划中 | 管理索引源 |
| `market.search` | 计划中 | 按索引查询插件与兼容状态 |
| `events.subscribe` | 计划中 | 订阅生命周期事件流 |

生命周期事件类型（待 `events.subscribe` 落地）：`plugin.installed`、`plugin.enabled`、`plugin.disabled`、`plugin.activated`、`plugin.error`、`plugin.uninstalled`、`capabilities.changed`。

## 7. FreeHand 宿主接缝

| 接缝 | 位置 | 用途 |
|---|---|---|
| `GET /api/capabilities` | `src/freehand/server.py` | 向页面暴露能力目录（MVP2 评估经窄桥替代，确需 HTTP 时再增） |
| `GET /api/plugins/<id>/<asset>` | `src/freehand/server.py` | 提供插件 `ui/` 静态资源 |
| `/api/plugins/*` action | `src/freehand/workbench.py` | 插件注册的限定前缀 action |
| `window.freehand.plugins.*` | `desktop/preload.js` | 浏览器半窄桥：已实现 `status` / `capabilities` / `list` / `pickFolder` / `install` / `enable` / `setPermission` / `disable` / `uninstall` / `reload` / `call` / `onPermissionRequest` / `respondPermission` / `stateGet` / `stateSet` / `stateList` / `onStateChanged`；生命周期事件订阅待后续 |
| `PAGE_COMMANDS` / `openDrawer()` | `src/freehand/server.py` / `web/app.js` | 插件命令与抽屉页的注入点 |

## 8. 宿主半声明式效果协议（v0）

协议名：`freehand-effects/1`。插件 `manifest.host` 为 `{ "entry": "host/effects.json", "protocol": "freehand-effects/1" }`；`host.entry` 必须是插件目录内相对路径，拒绝绝对路径、反斜杠与 `..`。

```json
{
  "protocol": "freehand-effects/1",
  "effects": [
    {
      "capability": "config.bridge.pricing",
      "key": "pricing_per_token",
      "value": { "input": 0.000002, "cached_input": 0.0000002, "cache_write": 0.000002, "output": 0.000008 }
    }
  ]
}
```

- v0 只支持一条 `config.bridge.pricing` 效果、只允许写 `pricing_per_token`；`input`、`cached_input`、`output` 必填且为数字，`cache_write` 可选。
- 权限模式为 `allow` 时应用效果；为 `ask` 或 `deny` 时撤销效果但插件保持启用态（不阻止插件运行）。激活时同样按当前模式同步。
- 写入目标：`$FREEHAND_HOME/config.json`（全局设置，不存在则创建）与已存在的 `$FREEHAND_HOME/sessions/*/config.json`；保留其他字段。
- 备份：修改前把每个目标原值（`present` 与 `value_json`）写入 `$FREEHAND_HOME/marketplace/effects/<plugin-id>.json`；重复启用保留最初原值。停用、更新、卸载、激活失败时按备份恢复原值并删除备份；sidecar 重启恢复启用态插件沿用已有备份。
- FreeHand 本地补丁：`src/freehand/session.py` 的 `USER_SETTINGS` 包含 `pricing_per_token`，新会话从全局设置继承；运行中的会话需重载配置或重启服务后生效。

## 9. 索引生成器命令

离线工具读取来源列表，只下载与读取元数据，不安装、不执行包代码。

```sh
bun run src/cli.ts --input plugins.txt --output site/index.json --title "Local Plugins"
```

来源列表每行一个 npm 包名、Git 仓库 URL 或本地包路径；空行与 `#` 开头的行忽略。输出前用索引校验器校验，缓存未变更版本与提交。

## 计价器宿主协议 `freehand-pricing/1`

插件清单 `host = { "entry": "host/pricing.json", "protocol": "freehand-pricing/1" }`。宿主半由 sidecar 通用计价仓储承载，插件数据文件为 `<FREEHAND_HOME>/marketplace/data/<plugin-id>.json`（五集合，`version: 5`）：

- `rates[]`：`_id`、`name`、`inputMiss`、`inputHit`、`cacheWrite?`、`output`（美元 / 百万 token）
- `calendars[]`：`_id`、`name`、`region?`、`dates[]`（`YYYY-MM-DD` 精确日期或 `MM-DD` 每年循环；月、日必须两位数字，不足补 0，如 `2026-10-01`、`10-01`，否则返回 `InvalidDate`）
- `rules[]`：`_id`、`name`、`rateId`、`timezone`（IANA 时区名，默认 `UTC`）、`weekdays[]`（1=周一…7=周日，空=任意）、`ranges[]`（`["HH:MM","HH:MM"]` 半开区间 `[start,end)`，空=全天）、`includeCalendars[]` / `excludeCalendars[]`（日历 `_id`）、`includeDates[]` / `excludeDates[]`（同日历日期格式）、`validUntil?`（`YYYY-MM-DD`，过期不匹配）
- `plans[]`：`_id`、`name`、`alias?`、`ruleIds[]`
- `models[]`：`_id`、`model`、`provider?`（FreeHand 连接 id；空 = 未关联厂商，不参与计价）、`planId`、`enabled`

插件管理详情页（设置 → 工具 → 插件 → 计价器）的「计费货币」区块提供「启用货币种类自定义」开关与默认货币下拉；数据文件根上可选 `currency`：`{ "enabled": true, "code": "CNY" }` 表示启用自定义计费货币；缺省或 `enabled: false` 使用 FreeHand 默认美元。支持代码：`USD` `$`、`CNY` `¥`、`EUR` `€`、`GBP` `£`、`JPY` `¥`、`HKD` `HK$`（只切换显示单位与符号，不做汇率换算，价格表数字按所选货币解释）。发布文件在根上写出 `"currency": { "code": "CNY", "symbol": "¥" }`（未启用时不写该字段）；FreeHand 的 `published_currency()` 按修改时间缓存读取该符号，用于 `status_line`、会话状态栏、会话列表、记录末尾与导出中的费用显示；停用插件、关闭计费权限或改为 `ask/deny` 时发布文件被移除，费用符号自动回到 `$`。

所有 `_id` 为 16 位十六进制；`createdAt` 为毫秒级 ISO 8601 UTC（同一毫秒内连续写入强制递增），方案内后创建的规则覆盖先创建的规则。解析顺序：模型启用且有 `provider` → 方案 → 规则按 `createdAt` 升序评估，命中条件者覆盖前者 → 价格表；无命中不发布（FreeHand 回退内置价）。单条规则匹配为各条件交集：有效期 → 排除日期 → 排除日历 → 包含日历（非空时任一命中）→ 指定日期（非空时必须在列表内）→ 星期 → 时段；`validUntil` 与日期均按规则 `timezone` 的本地日历日比较。时区数据读系统 `/usr/share/zoneinfo/<name>`（TZif），缺失时按 UTC。

发布时机：每次计价写操作后立即刷新；sidecar 主循环每 20 秒按当前时刻重算一次（峰谷/日历边界到点切换），条目未变化时不重写文件。发布文件固定为 `~/.FreeHand/pricing.json`：

```json
{ "schema": "freehand-pricing/1", "publishedAt": "…", "entries": [
  { "id": "<模型 _id>", "provider": "<connection_id>", "model": "<model>",
    "pricing": { "input": 0.000002, "cached_input": 0.0000002, "cache_write": 0.000002, "output": 0.000008 } }
] }
```

单价为每 token（百万 token 单价除以 1,000,000）。只有插件启用且 `config.bridge.pricing` 权限为 `allow` 时发布；停用、卸载、失败或权限改为 `ask/deny` 时移除发布文件。FreeHand `Agent._rates()` 先看会话自身 `pricing_per_token`，其次读该文件（按修改时间缓存，仅按 `config.connection_id + config.model` 命中），再回退内置 `PRICING`/`models.json`。

### `plugin.call` RPC 与桥接

| 方法 | 说明 |
|---|---|
| `pricing.state` | 返回五集合完整状态；要求插件已启用且计费权限为 `allow` |
| `pricing.connections` | 只读列出 `<home>/config.json` 中已配置连接（`id`、`name`、`provider`、`apiBase`、`model`），不含密钥 |
| `pricing.setCurrency` | 计费货币设置：`{ enabled, code? }`；关闭时移除自定义、开启时必须为受支持代码 |
| `pricing.upsertRate` / `pricing.deleteRate` | 价格表 CRUD（删除被规则引用时返回 `DanglingRef`） |
| `pricing.upsertCalendar` / `pricing.deleteCalendar` | 日历 CRUD（删除被规则包含/排除引用时返回 `DanglingRef`） |
| `pricing.upsertRule` / `pricing.deleteRule` | 规则 CRUD（删除被方案引用时返回 `DanglingRef`；条件字段见上，缺省为空条件） |
| `pricing.upsertPlan` / `pricing.deletePlan` | 方案 CRUD（删除被模型引用时返回 `DanglingRef`） |
| `pricing.upsertModel` / `pricing.deleteModel` | 模型绑定 CRUD（`(provider, model)` 唯一，空厂商也占用唯一槽位） |
| `pricing.resolve` | 只读；按当前时刻返回每个模型绑定的解析报告（`matched`、`isPeak`、`planName`、`ruleName`、`rateName`、每百万 token 四项单价），供界面显示「此刻生效」 |
| `pricing.models` | 只读；从 `<home>/models.json` 模型注册表按 `query` 检索模型名，返回最多 30 条 `{model, displayName?, pricing?}` |

每次成功变更后 sidecar 立即刷新发布文件，并返回最新五集合状态。错误码：`InvalidRequest`、`InvalidName`、`InvalidAmount`、`InvalidId`、`InvalidModel`、`InvalidDate`、`InvalidTime`、`InvalidTimezone`、`InvalidWeekday`、`InvalidCurrency`、`DuplicateName`、`DuplicateIdentity`、`DuplicateId`、`DanglingRef`、`NotFound`、`ConcurrencyError`、`PermissionDenied`、`UnknownMethod`。`plugin.setPermission` 效果：协议为 `freehand-pricing/1` 的插件在权限为 `allow` 时发布，否则移除。

### 插件界面加载

插件清单声明 `ui.settings` 后，其浏览器半源码位于插件包 `ui/index.js`，由宿主设置页加载，不在 FreeHand 的 `app.js` 中内置业务界面。`ui/index.js` 是 ES 模块，导出 `mount(root, host)` 并自行重绘本页内容；`host` 提供 `call(method, params)`（转发 `plugin.call`）、`toast` 与 `confirm`。FreeHand 设置页先向 `/api/ticket` 申请该资源的单次票据，再 `import("/api/plugins/<id>/ui/index.js?ticket=…")`，不执行 `eval`/`new Function`，符合 CSP `default-src 'self'`。Python 服务新增 `GET /api/plugins/<id>/ui/<asset>` 静态路由（票据校验、仅限已安装插件的 `ui/` 目录）。计价器界面位于 `plugin/price-manager/ui/index.js`，设置页签仅在插件启用且 `ui.settings`、`config.bridge.pricing` 均为 `allow` 时出现；标签顺序为 模型 → 价格表 → 日历 → 规则 → 方案。计费货币设置在插件管理详情页（设置 → 工具 → 插件 → 计价器）的「计费货币」区块：宿主通过只读 `pricing.state` 探测插件是否支持该协议（不支持则隐藏），保存调用 `pricing.setCurrency`，权限为 `ask` 时走同一授权弹框。

### 模型选框增强（`ui.model_picker`）与 `model-prefs` 插件

能力 `ui.model_picker`（UI 作用域、默认 `allow`、无需确认）允许插件增强输入框上的模型选框。插件清单声明该能力并提供 `ui/index.js`，导出 `modelPicker(host)` 返回控制器：`load()` 读取偏好、`save(prefs, revision)` 保存、`hidden(prefs, connection, model)` 判断隐藏、`preference(prefs, connection, model)` 返回 `{ effort?, window? }`、`manage(context)` 打开偏好对话框并返回新偏好或 `null`。`host` 提供 `stateGet` / `stateSet`（绑定该插件的共享状态）与 `toast`。

宿主侧新增文件 `src/freehand/web/plugin-model-picker.js`（`window.FreeHandModelPicker`）承接通用的接入逻辑：插件启用且偏好就绪时 `app.js` 在 `pickModelAndEffort` 顶部调用 `takeoverPicker(anchor)` 接管为**统一模型列表选框**——所有连接的模型按连接分组同屏展示、顶部搜索、加载时骨架屏（shimmer）、分组滚动进入视口才拉取模型（IntersectionObserver）与分块懒渲染、关闭弹层即断开观察器并释放 DOM 与模型缓存；悬浮/聚焦模型行显示详情卡片（思考强度与上下文窗口可直接切换并写回偏好，当前模型立即生效）；底部「配置模型偏好…」打开插件的批量偏好对话框。其余钩子：`attach`（注入宿主操作）、`filterList`、`applyModel`、`rememberEffort`、`reconcile`、`extendPicker`（回退路径）；`plugins.js` 在插件列表刷新后调用 `refresh()`。插件未启用、关闭 `ui.model_picker` 权限或卸载时适配层为空操作，模型选框保持官方行为。

偏好数据位于共享状态命名空间 `model-prefs.prefs`：`{ connections: { <connectionId>: { <model>: { hidden?, effort?, window? } } } }`，按「连接 + 模型」全局生效（对所有会话）。对话框布局借鉴 Qoder：列「模型名称 / 思考 / 思考强度 / 显示状态 / 上下文窗口（模型能力上限内刻度）」，当前使用中的模型不可隐藏，至少保留一个可见且可用的模型，底部说明「对所有对话生效，运行中的回复保持当前设置，下一轮开始使用新设置」。

生效路径：`/api/models` 与 `/api/sessions/<id>/models` 的响应新增 `context_windows`（来自模型目录，`pricing_bridge.model_context_windows`）；会话配置动作 `POST /api/sessions/<id>/config` 允许 `key="context_window"`（正整数 1–100,000,000，只写会话配置、不写入全局默认），忙时进入 `pending` 下一轮生效；新会话创建时 `ensureSession` 一并应用草稿中的 `context_window`。插件示例包为 `plugin/model-prefs/`。

### 工作台面板接管（`ui.panel`）与 `usage.query`

插件清单 `ui.panels` 声明要接管的工作台面板名（目前为 `usage`），并请求能力 `ui.panel`（UI 作用域、默认允许、无需确认）。`plugin.list` 记录附带 `ui_panels`（来自已安装清单）与 `has_ui_entry`。宿主在 `workbench.js` 的 `render()` 开头调用 `FreeHandPlugins.renderWorkbenchPanel(key, body, options)`：查找启用、`ui.panel` 为 `allow` 且 `ui_panels` 含该 key 的插件，动态 import 其 `ui/index.js` 并调用导出的 `panel(key, host)`；返回 DOM 元素则替换默认面板，返回空或出错则回退官方面板。`host` 提供 `usage(params)` 与 `toast(message)`。

**`usage.query`（Zig sidecar 聚合）**：`host.usage(params)` 经 `plugin.call { method: "usage.query", params }` 到 sidecar；sidecar 仅要求插件已启用、清单声明 `ui.panel` 且该权限为 `allow`（不要求 `freehand-pricing/1`）。sidecar 直接读取 `<home>/sessions/*/`：优先解析 `log/journal.jsonl` 的 `model_call` / `cache_keepalive` 记录（`ts`、模型、input/cached/cache_write/output tokens、`cost_usd`），无 journal 的会话回退到 `.state/meta.json` 的累计值（时间取 meta mtime）；journal 解析结果按 mtime+size 缓存在 sidecar 内存。

请求参数：`period`（`today` 24 个小时桶 / `week` 最近 7 天 / `month` 本月 / `year` 12 个月）、`timezone`（IANA 名，前端传浏览器时区）、可选 `service`（按会话 config 推导的服务标签过滤：`auth=chatgpt` → ChatGPT，否则 `api_base` 主机名，否则 provider）。费率优先级与会话一致：`config.pricing_per_token` → 发布文件 `~/.FreeHand/pricing.json` 的 `(connection_id, model)` 条目；费用构成（`inputHit`/`inputMiss`/`cacheWrite`/`output`）按 `plain = input - cached - written` 与费率估算后归一到该次调用 `cost_usd`，无费率或未知费用计入 `other`。

响应（全部前端所需数据，页面 JS 只渲染）：`period`、`granularity`、`timezone`、`currency`、`currencyCode`、`services[]`、`totals`（`cost`、`calls`、`tokens{cached,plain,written,output}`、`parts{...}`）、`buckets[]`（`label` + 同上字段）、`models[]`（`model`、`sessions`、`cost`、`calls`、`tokens`、`parts`、`buckets[]`，按 `cost` 降序）、`source`（`journal`/`meta`/`mixed`/`none`）。官方 `/api/workbench/usage` 保持上游实现不变（不再由插件使用）。

`plugin/usage-view/` 是首个使用该能力的示例插件：视觉对照 DeepSeek 开放平台用量页——汇总卡（消费金额 + 货币代码、API 请求次数、Tokens）、消费金额堆叠柱状图与费用构成图例、按模型区块（费用构成条、API 请求次数面积折线图、Tokens 三段蓝堆叠图）；时间范围统一在顶部切换（今天按小时 / 7 天 / 本月 / 本年），多服务时可筛服务。

### 会话投影缓存/索引（`sessions.*`）

- sidecar 新增 `src/core/sessions.zig`：扫描 `<home>/sessions/*`，每个会话按文件指纹（`journal.jsonl`/`config.json`/`session.json` 的 mtime+size）解析并缓存「摘要 + 用量事件 + 可搜索片段」投影；文件未变时零日志读取，journal 追加时只读新增字节，缩短/重写时全量重解析。
- 缓存有界：最多 64 个会话、10 万条事件、16 MB 可搜索文本，超限按 LRU 淘汰；投影原子写入 `<home>/marketplace/cache/session-index.json`（`version:1`），重启后指纹未变的会话直接复用 checkpoint。
- `plugin.call` 只读方法（与 `usage.query` 相同门槛：插件已启用、声明 `ui.panel` 且权限为 `allow`）：
  - `sessions.list`：`{limit?, offset?}` → `{total, sessions:[{id,title,created,updatedAt,cwd,project,model,connectionId,service,calls,cost,tokens{cached,plain,written,output},userMessages,assistantMessages,toolCalls,lastUser}], index:{sessions,events,searchBytes}}`，按最近活动时间倒序。
  - `sessions.search`：`{query, limit?, sessionId?}` → `{query,total,hits:[{sessionId,title,role:"user"|"assistant",at,snippet}]}`，ASCII 大小写不敏感的子串匹配，按时间倒序。
- `usage.query` 改为复用同一投影索引中的事件与费率；无 journal 的会话仍回退 `.state/meta.json`。

- 面板宿主 `host.call(method, params)`：白名单仅放行 `sessions.list` / `sessions.search`（内部经 `plugin.call`），供 `ui.panel` 插件直接使用会话索引；用量视图「会话」页签即用其渲染会话列表与内容搜索（点击会话关闭设置并打开该会话）。

### 动态插件设置入口与热重载

- `plugin.list` 记录新增 `has_settings_ui`（清单有 `ui.entry` 且声明 `ui.settings`）。设置页宿主按已安装记录动态生成「插件」分组与入口：启用（`active`/`loaded`）、`ui.settings` 为 `allow` 且有设置界面即可见，入口名称取插件 `title`，不再在 FreeHand 中硬编码。
- 插件设置页以 `plugin:<id>` 作为页签 id，宿主 `PluginSettingsHost` 通过同源动态 import 加载 `ui/index.js`、缓存模块、提供 `call/toast/confirm` 窄桥；模块失效后可重新加载。
- 新增 `plugin.reload` RPC（参数 `{id?}`，缺省刷新全部已安装插件）：优先从记录 `source_path` 重新复制、原子切换并重新激活；源目录缺失时重新激活已安装副本。Electron 暴露 `plugins-reload` IPC 与 `window.freehand.plugins.reload(id?)`；Plugins 页提供「重新加载插件」按钮并清空界面模块缓存，实现热替换。
- `plugin.call` 的计价只读方法 `pricing.state`、`pricing.connections`、`pricing.access` 在插件启用时放行；写操作仍要求 `config.bridge.pricing` 为 `allow`。未允许时 `pricing.state` 返回空五集合，`pricing.access` 返回 `{allowed: false}`，插件界面展示只读提示并禁用编辑。

### 使用时提示（Android 式授权弹框）

- 权限模式为 `ask` 时，计价写操作不再直接拒绝：sidecar 的 `plugin.call` 返回 `{ permissionRequest: { requestId, pluginId, pluginTitle, capability, title, description } }`，不执行写操作。
- 主进程 `runPluginCall` 收到后经 `plugin-permission-request` 发给渲染层，渲染层弹出模态框（拒绝 / 仅此一次 / 总是允许，60 秒超时按拒绝）。`plugins-permission-response` 回执后：拒绝返回 `PermissionDenied`；仅此一次带 `approval:"once"` 重试原调用（该参数只由主进程注入）；总是允许先 `plugin.setPermission` 写为 `allow` 再重试。插件 UI 无法自行传 `approval` 绕过。
- `pricing.access` 返回 `{ allowed, mode }`（`allow/ask/deny`）；`pricing.state` / `pricing.connections` 在插件启用时始终可读。插件界面每次进入都重新查询 `pricing.access`，模式为 `ask` 时可编辑并提示会弹框，为 `deny` 时只读并提示去开启。

## 全局共享状态（`state.*`）与 MVVM

- 能力目录新增 `state.shared.read`、`state.shared.write`（默认允许、无需确认）。所有启用插件可读任意命名空间；命名空间只有拥有者插件（首次写入者）可写，事件带 `owner`。
- sidecar 顶层 RPC：`state.get {plugin_id, namespace}`、`state.set {plugin_id, namespace, value, expectedRevision?}`、`state.list {plugin_id}`、`state.events {since}`。状态文件位于 `<home>/marketplace/state/<namespace>.json`，结构 `{namespace, owner, revision, updatedAt, value}`，原子写；`expectedRevision` 不匹配返回 `RevisionConflict`，非拥有者返回 `NotOwner`；写操作在 `state.shared.write` 为 `ask` 时返回 `permissionRequest` 走同一授权弹框。
- 主进程每 300ms 拉取 `state.events` 并将新事件经 `webContents.send("plugin-state-changed")` 推给渲染层；渲染层不轮询。preload 暴露 `stateGet/stateSet/stateList/onStateChanged`。
- 渲染层提供 `ViewModel`（订阅/通知基类）与 `PluginStateClient`（每个插件一个，实例注册到全局表，主进程推送时广播 `notify(change)`；方法 `get/set/list/snapshot/dispose`）。插件界面通过 `host.state` 取得自己的客户端，通过 `host.ViewModel` 继承。
- 计价器在加载与保存后把自己的当前生效价写入命名空间 `pricing.effective`（`{ entries: [{ id, provider, model, pricing: { input, cached_input, cache_write, output } }] }`），作为跨插件共享示例。

## 网关回传费用协议（`freehand-pricing-usage/1`）

- 适用连接：FreeHand 以 `openai-chat` 连接 Ai-Gateway（`api_base` 指向网关 `/v1`）。计价唯一权威在网关：模型 → 方案 → 规则 → 价格表 计算积分，再按厂商「积分记账口径」折算人民币。
- 网关在 `POST /v1/chat/completions` 响应的 `usage` 中追加字段（非流式在完整响应 JSON，流式在最后一个携带 `usage` 的 SSE chunk）：
  - `credits`（消耗积分）、`cost`（折合人民币，元）、`cost_currency`（固定 `"CNY"`）；`cost` 是口径折算值，口径未设置时为 0，此时仅 `credits` 有效。
  - `cost_parts`：人民币费用分项 `{input_miss, input_hit, cache_write, output}`，四项之和等于 `cost`，不含 other。
  - `credits_parts`：积分分项（字段同上），四项之和等于 `credits`。
- 判定方式：**按响应自报识别**（存在 `cost_currency` 即视为上游明确报账），不按连接或 URL 硬编码网关；不带该字段的上游行为完全不变（`usage.cost` 仍只作无费率时的旧式兜底）。
- 优先级（选择性覆盖）：会话 `pricing_per_token` 或计价器发布条目 `external_pricing(cfg)` 存在（计价器显式配置了该连接+模型）→ **本地换算优先**；未配置 → **透传网关回传的 `cost` 与 `cost_currency`**；两者都无 → 沿用 FreeHand 内置 `PRICING` / `models.json` 缓存价（默认美元，后续可接入自动汇率换算）。
- FreeHand 侧读取（`pricing_bridge.py` 集中实现，官方文件仅钩子）：
  - `Chat.usage()` 把 `cost_currency` / `credits` / `cost_parts` / `credits_parts` 带入规范化 usage（`cost_currency`、`cost_credits`、`cost_parts`、`cost_credits_parts`）。
  - `Agent.account()`：`reported_cost_info(u)` 解析网关回报；`explicit_local_pricing(cfg)` 为真时忽略网关价走本地费率，否则用网关 `cost`（并置空本地 `rate`）；随后 `remember_reported_cost()` 把币种代码/符号/累计积分/累计 `cost_parts` 写入会话 `meta`，`reported_cost_fields()` 把 `cost_currency`/`cost_credits`/`cost_parts` 写入 `model_call`/`cache_keepalive` journal 事件。
  - 本地换算胜出时不写 `cost_symbol`，显示符号沿用计价器发布文件 `currency.symbol`；网关胜出时 `published_currency(meta)` 取会话符号（如 `¥`）。
  - 用量服务（Zig）：事件解析 `cost_currency`（币种符号）与 `cost_parts`（四项分项）并随事件保存进 checkpoint；费用构成**优先用事件自带 `cost_parts`**（`other = max(cost - 四项和, 0)`，网关四项和恒等于 cost 故为 0），无分项时才回退本地费率 × token 估算再缩放，仍无费率则计入「其他」。发布文件未显式设置货币时，展示币种取费用占比最大的事件币种；显式设置时以发布文件为准。
- 本地计价器（price-manager）只管直连厂商与显式配置过的模型；未配置的网关模型直接透传网关费用。

## 性能开关与渲染钩子（性能优化插件）

- 能力：`ui.render_hook`（界面作用域，默认允许）与 `host.performance`（宿主作用域，默认允许）。
- 插件界面模块导出 `renderHook(host)`，返回对象可包含 `message(node, text)`、`beforeFind(scope)`、`code(code, lang)`、`drawerClosed()` 与 `dispose()`；宿主在插件启用且权限允许时加载，停用或权限关闭即释放并回退官方行为。
- 性能开关保存在共享状态命名空间 `performance.settings`：`{ "enabled": { "lazyMarkdown": true, "lazyCodeHighlight": true, "idleMemoryRelease": true, "disposeDom": true, "historyPageLimits": true, "noticeRecycle": true, "startupTuning": true, "lowEndMode": false } }`。
- 宿主适配层读取该文件时同时校验 `state.json` 中 `performance` 插件处于启用且 `active/loaded`；插件停用、卸载或文件缺失时全部按官方默认（不启用任何优化）。
- `startupTuning` 与 `lowEndMode` 在应用启动前读取，修改后需重启生效；其余开关即时生效。
- 宿主适配层文件位于 `FreeHand-Plugin-Running/host/`（desktop / python / web），FreeHand 仓库只保留官方源码中的单行哨兵钩子。
