"""FreeHand-Plugin-Running 计价器桥接（本地加载层）。

集中放置插件体系对官方运行时的全部新增逻辑，官方文件只保留 [freehand-plugins hook] 一行调用：
- external_pricing(): 读取计价器发布的 ~/.FreeHand/pricing.json（按连接 id + 模型名命中，mtime 缓存）；
- published_currency(meta): 会话网关币种优先，否则读取计价器发布文件 currency.symbol（默认 $）；
- attach_reported_cost()/reported_cost_info()/remember_reported_cost()/reported_cost_fields(): 网关在 usage
  里回传的 credits / cost / cost_currency / cost_parts / credits_parts（freehand-pricing-usage/1）；
- explicit_local_pricing(): 计价器显式配置的价格优先，未配置的模型才透传网关回传费用；
- serve_plugin_asset() / ticket_scope_allowed() / ticket_allows_plugin(): 插件界面静态资源与一次性票据；
- history_page_limits(): 会话历史分页窗口上限（默认 10 轮 / 160 行 / 200KB），只渲染最近视窗附近的消息。

说明与上游合并流程见 FreeHand-Plugin-Running/docs/UPSTREAM.md。
"""
from __future__ import annotations

import json
import os
import re
from typing import Any

from freehand.runtime import osutil

# 计价器发布文件的固定位置（用户主目录下的 .FreeHand）。
PUBLISH_FILENAME = "pricing.json"
PUBLISH_DIRNAME = ".FreeHand"
SCHEMA = "freehand-pricing/1"
PLUGIN_ASSET_SCOPE = re.compile(r"/api/plugins/[a-z0-9][a-z0-9-]*/ui/[A-Za-z0-9_.-]+")

# 发布价格表缓存：路径、修改时间（纳秒）与 (连接 id, 模型名) 到每 token 单价的映射。
_PRICING_TABLE_CACHE: dict[str, Any] = {"path": None, "mtime_ns": None, "entries": {}}
# 发布货币缓存：路径、修改时间（纳秒）与显示符号。
_CURRENCY_CACHE: dict[str, Any] = {"path": None, "mtime_ns": None, "symbol": "$"}

# 网关回传费用携带的币种代码到显示符号的映射（与计价器 currency_table 保持一致）。
CURRENCY_SYMBOLS: dict[str, str] = {"USD": "$", "CNY": "¥", "EUR": "€", "GBP": "£", "JPY": "¥", "HKD": "HK$"}



# 性能优化插件开关：共享状态命名空间 performance.settings，由插件写入、宿主适配层读取。
PERF_SETTINGS_NAMESPACE = "performance.settings"
_PERF_SETTINGS_CACHE: dict[str, Any] = {"stamp": None, "enabled": {}}


def performance_settings() -> dict[str, bool]:
    """读取性能优化插件开关；插件未启用或开关文件缺失时返回空字典（全部按官方默认）。"""
    home = os.environ.get("FREEHAND_HOME") or os.path.join(os.path.expanduser("~"), ".freehand")
    state_path = os.path.join(home, "marketplace", "state.json")
    settings_path = os.path.join(home, "marketplace", "state", PERF_SETTINGS_NAMESPACE + ".json")
    try:
        stamp = (state_path, os.stat(state_path).st_mtime_ns, settings_path, os.stat(settings_path).st_mtime_ns)
    except OSError:
        return {}
    if _PERF_SETTINGS_CACHE["stamp"] == stamp:
        return _PERF_SETTINGS_CACHE["enabled"]
    enabled: dict[str, bool] = {}
    try:
        with open(state_path, encoding="utf-8") as handle:
            state = json.load(handle)
        record = (state.get("installed") or {}).get("performance") or {}
        if record.get("enabled") is True and record.get("status") in ("active", "loaded"):
            with open(settings_path, encoding="utf-8") as handle:
                value = (json.load(handle).get("value") or {}).get("enabled") or {}
            enabled = {key: bool(flag) for key, flag in value.items() if isinstance(flag, bool)}
    except (OSError, ValueError, AttributeError):
        enabled = {}
    _PERF_SETTINGS_CACHE.update(stamp=stamp, enabled=enabled)
    return enabled


def performance_enabled(key: str) -> bool:
    """某个性能开关是否开启；未安装性能优化插件时为 False。"""
    return performance_settings().get(key) is True


def publish_path() -> str:
    """计价器发布文件的绝对路径：~/.FreeHand/pricing.json。"""
    return os.path.join(os.path.expanduser("~"), PUBLISH_DIRNAME, PUBLISH_FILENAME)


def external_pricing(cfg: dict[str, Any]) -> dict[str, Any] | None:
    """Per-token pricing published by a pricing plugin at ~/.FreeHand/pricing.json, keyed by connection id and model.

    The file is global: every conversation using the same configured connection and model gets the same rate.
    It is re-read only when its modification time changes; a missing or malformed file falls back silently.
    """
    connection = str(cfg.get("connection_id") or "")
    model = str(cfg.get("model") or "")
    if not connection or not model:
        return None
    path = publish_path()
    try:
        mtime_ns = os.stat(path).st_mtime_ns
    except OSError:
        return None
    cache = _PRICING_TABLE_CACHE
    if cache["path"] != path or cache["mtime_ns"] != mtime_ns:
        entries: dict[tuple[str, str], dict[str, float]] = {}
        try:
            data = json.loads(osutil.read_text(path))
            if isinstance(data, dict) and data.get("schema") == SCHEMA:
                for entry in data.get("entries") or []:
                    if not isinstance(entry, dict):
                        continue
                    provider, name, pricing = entry.get("provider"), entry.get("model"), entry.get("pricing")
                    if not isinstance(provider, str) or not isinstance(name, str) or not isinstance(pricing, dict):
                        continue
                    try:
                        entries[(provider, name)] = {key: float(pricing[key]) for key in
                                                     ("input", "cached_input", "cache_write", "output")}
                    except (KeyError, TypeError, ValueError):
                        continue
        except (OSError, ValueError):
            entries = {}
        cache.update(path=path, mtime_ns=mtime_ns, entries=entries)
    return cache["entries"].get((connection, model))


def published_currency(meta: dict[str, Any] | None = None) -> str:
    """Cost display symbol: the session's gateway-reported currency wins; else the pricing plugin's published symbol
    from ~/.FreeHand/pricing.json; defaults to $."""
    if isinstance(meta, dict):
        reported = meta.get("cost_symbol")
        if isinstance(reported, str) and reported:
            return reported
    path = publish_path()
    try:
        mtime_ns = os.stat(path).st_mtime_ns
    except OSError:
        return "$"
    cache = _CURRENCY_CACHE
    if cache["path"] != path or cache["mtime_ns"] != mtime_ns:
        symbol = "$"
        try:
            data = json.loads(osutil.read_text(path))
            currency = data.get("currency") if isinstance(data, dict) and data.get("schema") == SCHEMA else None
            if isinstance(currency, dict) and isinstance(currency.get("symbol"), str) and currency["symbol"]:
                symbol = currency["symbol"]
        except (OSError, ValueError):
            pass
        cache.update(path=path, mtime_ns=mtime_ns, symbol=symbol)
    return cache["symbol"]


def attach_reported_cost(raw: dict[str, Any], out: dict[str, Any]) -> None:
    """把上游（Ai-Gateway）在 usage 里回传的 cost_currency / credits 带入 FreeHand 规范化的 usage。

    仅当 usage.cost_currency 是非空字符串且 usage.cost 为数值时生效；其他上游不带这两个字段，行为不变。
    由 providers.py 的 Chat.usage() 钩子调用。
    """
    code = raw.get("cost_currency")
    if not isinstance(code, str) or not code:
        return
    if not isinstance(raw.get("cost"), (int, float)):
        return
    out["cost_currency"] = code
    credits = raw.get("credits")
    if isinstance(credits, (int, float)):
        out["cost_credits"] = float(credits)
    parts = reported_parts(raw.get("cost_parts"))
    if parts is not None:
        out["cost_parts"] = parts
    credits_parts = reported_parts(raw.get("credits_parts"))
    if credits_parts is not None:
        out["cost_credits_parts"] = credits_parts


# 网关费用分项的四个键（与 FreeHand 用量构成的四项一一对应）。
COST_PART_KEYS = ("input_miss", "input_hit", "cache_write", "output")


def reported_parts(raw: Any) -> dict[str, float] | None:
    """把网关回传的分项对象规范为四键浮点字典；缺任一键或非数值返回 None。"""
    if not isinstance(raw, dict):
        return None
    parts: dict[str, float] = {}
    for key in COST_PART_KEYS:
        value = raw.get(key)
        if not isinstance(value, (int, float)):
            return None
        parts[key] = float(value)
    return parts


def reported_cost_info(u: dict[str, Any]) -> dict[str, Any] | None:
    """解析规范化 usage 里上游回传的带币种费用：{cost, code, symbol, credits, parts}；无则返回 None。

    带 cost_currency 即表示该费用由上游明确报账（freehand-pricing-usage/1）。
    parts 为网关给的费用分项（四项之和等于 cost），没有时按本地费率/归入「其他」估算。
    """
    code = u.get("cost_currency")
    cost = u.get("cost_usd")
    if not isinstance(code, str) or not code or not isinstance(cost, (int, float)):
        return None
    credits = u.get("cost_credits")
    return {"cost": float(cost), "code": code, "symbol": CURRENCY_SYMBOLS.get(code, code),
            "credits": float(credits) if isinstance(credits, (int, float)) else None,
            "parts": reported_parts(u.get("cost_parts"))}


def remember_reported_cost(meta: dict[str, Any], info: dict[str, Any] | None) -> None:
    """把上游回传的币种、积分与费用分项累加进会话 meta（持久化后供各展示处与用量回退读取）。"""
    if info is None:
        return
    meta["cost_currency"] = info["code"]
    meta["cost_symbol"] = info["symbol"]
    if info["credits"] is not None:
        meta["cost_credits"] = round(float(meta.get("cost_credits") or 0.0) + info["credits"], 6)
    if info["parts"] is not None:
        total = meta.get("cost_parts") if isinstance(meta.get("cost_parts"), dict) else {}
        meta["cost_parts"] = {key: round(float(total.get(key) or 0.0) + info["parts"][key], 9)
                              for key in COST_PART_KEYS}


def reported_cost_fields(info: dict[str, Any] | None) -> dict[str, Any]:
    """写入 journal 事件的附加字段（币种代码、本次积分与费用分项），供用量索引识币种与直接分项。"""
    if info is None:
        return {}
    fields: dict[str, Any] = {"cost_currency": info["code"]}
    if info["credits"] is not None:
        fields["cost_credits"] = info["credits"]
    if info["parts"] is not None:
        fields["cost_parts"] = info["parts"]
    return fields


def explicit_local_pricing(cfg: dict[str, Any]) -> dict[str, Any] | None:
    """会话显式配置的本地费率：会话 pricing_per_token 或计价器发布条目；未配置时返回 None。

    计价器显式配置的模型走本地换算；未配置的模型透传上游回报费用（如网关的 cost）。
    """
    return cfg.get("pricing_per_token") or external_pricing(cfg)


def ticket_allows_plugin(path: str, scope: str) -> bool:
    """插件界面资源的票据只对单个资源文件有效（防止一张票据读取整个插件目录）。"""
    return scope.startswith("/api/plugins/") and "/ui/" in scope and path == scope


def ticket_scope_allowed(scope: str) -> bool:
    """允许为插件界面资源申请一次性票据的 scope。"""
    return bool(PLUGIN_ASSET_SCOPE.fullmatch(scope))


def serve_plugin_asset(handler: Any, parts: list[str]) -> bool:
    """处理 GET /api/plugins/<id>/ui/<asset>：仅限已安装插件的 ui/ 目录内的单层文件。

    返回 True 表示已处理；路径不匹配或越权时抛 ApiError。由 server.py 的 get() 钩子调用。
    """
    if len(parts) != 5 or parts[:2] != ["api", "plugins"] or parts[3] != "ui":
        return False
    from freehand.runtime import auth
    from freehand.server import ApiError
    plugin_id, asset = parts[2], parts[4]
    if not re.fullmatch(r"[a-z0-9][a-z0-9-]*", plugin_id) or asset in (".", "..") or asset.startswith("."):
        raise ApiError(404, "No such plugin asset.")
    root = (auth.home() / "plugins" / plugin_id / "ui").resolve()
    target = (root / asset).resolve()
    if target.parent != root or not target.is_file():
        raise ApiError(404, "No such plugin asset.")
    kinds = {".js": "text/javascript; charset=utf-8", ".css": "text/css; charset=utf-8",
             ".json": "application/json; charset=utf-8", ".html": "text/html; charset=utf-8",
             ".svg": "image/svg+xml"}
    handler.reply(200, target.read_bytes(), kinds.get(target.suffix, "application/octet-stream"))
    return True


def history_page_limits(query: dict[str, Any]) -> dict[str, int]:
    """会话历史分页的页大小上限（本地性能优化）：默认 10 轮 / 160 行 / 200KB，可由查询参数覆盖并限幅。

    只影响每次打开会话/加载更早消息时渲染的 DOM 规模，完整历史仍可按页继续加载。
    """
    if not performance_enabled("historyPageLimits"):
        return {}
    def clamp(name: str, default: int, low: int, high: int) -> int:
        try:
            value = int(query.get(name, default))
        except (TypeError, ValueError):
            value = default
        return max(low, min(high, value))
    return {"max_turns": clamp("turns", 10, 1, 32), "max_lines": clamp("lines", 160, 20, 420),
            "max_bytes": clamp("bytes", 200 * 1024, 16 * 1024, 512 * 1024)}


def model_context_windows(names: list[Any]) -> dict[str, Any]:
    """模型偏好插件：返回每个模型的上下文上限（读会话目录缓存，不触发网络）。"""
    from freehand import session
    cache = session.models_cache().get("models") or {}
    return {name: session.context_window(name, cache=cache) for name in names if isinstance(name, str)}
