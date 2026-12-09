#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""API 余额服务商适配层

按 profile 的 ANTHROPIC_BASE_URL 域名识别服务商，同账户（同 provider + 同 token
指纹）去重后查询余额。每个服务商一个查询函数，失败不抛出、统一进 error 字段。

服务商现状（2026-12-09 核实）：
- deepseek:   官方 GET /user/balance 可用，实查
- aicodewith: 平台查询接口挂在主站 aicodewith.ai（GET /api/v1/balance，Bearer），
  官方文档 docs.aicodewith.ai/zh/docs/developer-platform-auth，探测已验证，实查
"""

import hashlib
import json
import os
import time
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from decimal import Decimal, InvalidOperation
from typing import Optional
from typing import TypedDict
from urllib.parse import urlparse

# 余额查询超时时间（秒）
BALANCE_TIMEOUT = 15
# 成功结果缓存窗口（秒）。限流依据两层：
# - 官方口径：每 key 10 秒 1 次（用户转述官方文档，2026-12-09）
# - 实测：触发 429 后有约 15 分钟的惩罚窗口（x-ratelimit-limit: 1，
#   x-ratelimit-reset 指向窗口重置点，429 持续十几分钟后才恢复）
# widget 60 秒轮询由本地缓存挡住；TTL 取 960s 保守覆盖惩罚窗口
BALANCE_CACHE_TTL = 960
# 失败冷却（秒）：查询失败（如 429）后冷却期内不重试，复用失败条目
BALANCE_FAIL_COOLDOWN = 300
# 默认缓存文件路径（余额金额数据，权限 600，不含 token）
DEFAULT_CACHE_PATH = os.path.join(
    os.path.expanduser("~"), ".cache", "glmu", "balance-cache.json")
# DeepSeek 官方余额查询端点
DEEPSEEK_BALANCE_URL = "https://api.deepseek.com/user/balance"
# aicodewith 平台查询接口（主站域名，非推理网关）
ACW_BALANCE_URL = "https://aicodewith.ai/api/v1/balance"

# base_url 域名后缀 → 服务商标识（后缀匹配，覆盖各子域名）
PROVIDER_REGISTRY = {
    "deepseek.com": "deepseek",
    "aicodewith.ai": "aicodewith",
    "aicodewith.com": "aicodewith",
}

# 币种 → 展示前缀（未收录币种用币种代码本身作前缀）
CURRENCY_SYMBOLS = {"CNY": "¥", "USD": "$"}


class BalanceEntry(TypedDict, total=False):
    """余额条目：真查询(kind=balance)或占位(kind=placeholder)

    ok=False 时 currency/total/granted/topped_up 均为 None，error 存展示文案。
    """
    name: str        # 展示名（服务商标识，账户级）
    ok: bool         # 是否成功取得余额；占位条目恒为 False
    kind: str        # balance=真查询 | placeholder=占位
    currency: Optional[str]
    total: Optional[str]
    granted: Optional[str]
    topped_up: Optional[str]
    error: str       # 非成功时的展示文案；成功时为空串


def provider_for_base_url(base_url: str) -> Optional[str]:
    """按 base_url 域名后缀匹配服务商标识，未注册返回 None"""
    host = (urlparse(base_url or "").hostname or "").lower()
    for suffix, provider in PROVIDER_REGISTRY.items():
        if host == suffix or host.endswith("." + suffix):
            return provider
    return None


def token_fingerprint(token: str) -> str:
    """token 的 sha256 指纹前 16 位（去重用，不可逆、不含明文）"""
    return hashlib.sha256(token.encode("utf-8")).hexdigest()[:16]


def _read_credentials(path: str):
    """读取 profile 的 (base_url, token)，缺失的字段为 None

    token 递归查找 ANTHROPIC_AUTH_TOKEN / ANTHROPIC_API_KEY（与 glm_usage_all
    的 extract_token 同口径，但不互相 import 以避免循环依赖）。
    """
    with open(path, "r", encoding="utf-8") as fh:
        data = json.load(fh)

    def walk(node):
        if isinstance(node, dict):
            for key in ("ANTHROPIC_AUTH_TOKEN", "ANTHROPIC_API_KEY"):
                val = node.get(key)
                if isinstance(val, str) and val.strip():
                    return val.strip()
            for val in node.values():
                found = walk(val)
                if found:
                    return found
        elif isinstance(node, list):
            for item in node:
                found = walk(item)
                if found:
                    return found
        return None

    env = data.get("env") if isinstance(data, dict) else None
    base_url = ""
    if isinstance(env, dict):
        val = env.get("ANTHROPIC_BASE_URL")
        base_url = val.strip() if isinstance(val, str) else ""
    return base_url, walk(data)


def group_balance_targets(profile_paths: list) -> list:
    """把 profile 列表归组为去重后的余额查询目标

    规则：
    - 按域名识别服务商，未注册域名或无 token 的 profile 跳过
    - 同 provider + 同 token 指纹只保留一个目标（账户级）
    - 同 provider 不同 token 视为不同账户，各自保留

    返回:
        [{provider, token, name}]，按 provider 名排序保证输出稳定
    """
    seen = set()
    targets = []
    for path in profile_paths:
        try:
            base_url, token = _read_credentials(path)
        except (OSError, ValueError):
            # 文件不可读或 JSON 非法的 profile 不参与余额归组
            continue
        if not base_url or not token:
            continue
        provider = provider_for_base_url(base_url)
        if not provider:
            continue
        key = (provider, token_fingerprint(token))
        if key in seen:
            continue
        seen.add(key)
        targets.append({"provider": provider, "token": token, "name": provider})
    targets.sort(key=lambda t: t["provider"])
    return targets


def fmt_amount(currency: str, value: Optional[str]) -> str:
    """金额展示：币种前缀 + 数值原样（接口返回字符串，不做浮点转换）"""
    return "{}{}".format(CURRENCY_SYMBOLS.get(currency, currency), value)


def _default_fetch(url: str, token: str) -> dict:
    """默认 HTTP 实现：Bearer 认证的只读 GET，返回解析后的 JSON"""
    req = urllib.request.Request(url, headers={
        "Authorization": "Bearer " + token,
        "Accept": "application/json",
        "User-Agent": "glmu/1.0",
    })
    with urllib.request.urlopen(req, timeout=BALANCE_TIMEOUT) as resp:
        return json.loads(resp.read().decode("utf-8"))


def parse_deepseek_balance(data: dict) -> dict:
    """解析 DeepSeek /user/balance 响应

    返回:
        {ok, currency, total, granted, topped_up, reason}
        ok=False 时数值字段为 None，reason 说明畸形原因
    """
    infos = data.get("balance_infos") or [] if isinstance(data, dict) else []
    if not infos:
        return {"ok": False, "currency": None, "total": None,
                "granted": None, "topped_up": None, "reason": "响应缺少 balance_infos"}
    info = infos[0]
    total = info.get("total_balance")
    currency = info.get("currency")
    if not currency or total is None:
        return {"ok": False, "currency": None, "total": None,
                "granted": None, "topped_up": None, "reason": "响应缺少币种或总额"}
    return {
        "ok": True,
        "currency": str(currency),
        "total": str(total),
        "granted": str(info.get("granted_balance") or "0.00"),
        "topped_up": str(info.get("topped_up_balance") or "0.00"),
        "reason": "",
    }


def parse_aicodewith_balance(data: dict) -> dict:
    """解析 aicodewith /api/v1/balance 响应

    响应形如 {"data": {"balance": "...", "bonus_balance": "...", "currency": "CNY"}}，
    金额均为字符串。充值额无独立字段，按 balance - bonus_balance 十进制推导，
    负值兜 0（接口语义异常的防御）。

    返回:
        {ok, currency, total, granted, topped_up, reason}
        ok=False 时数值字段为 None，reason 说明畸形原因
    """
    node = data.get("data") if isinstance(data, dict) else None
    if not isinstance(node, dict):
        return {"ok": False, "currency": None, "total": None,
                "granted": None, "topped_up": None, "reason": "响应缺少 data 对象"}
    currency = node.get("currency")
    total = node.get("balance")
    if not currency or total is None:
        return {"ok": False, "currency": None, "total": None,
                "granted": None, "topped_up": None, "reason": "响应缺少币种或总额"}
    try:
        total_dec = Decimal(str(total))
        bonus_dec = Decimal(str(node.get("bonus_balance") or "0"))
    except (InvalidOperation, ValueError):
        return {"ok": False, "currency": None, "total": None,
                "granted": None, "topped_up": None, "reason": "余额字段不是合法数字"}
    topped = total_dec - bonus_dec
    if topped < 0:
        topped = Decimal("0")
    return {
        "ok": True,
        "currency": str(currency),
        "total": str(total_dec),
        "granted": str(bonus_dec),
        "topped_up": str(topped),
        "reason": "",
    }


def _query_via_fetch(name: str, url: str, token: str, parse, fetch) -> BalanceEntry:
    """各服务商共用的查询骨架：注入式 GET → 解析 → 统一异常归因

    失败不抛出，统一返回 ok=False 的条目；任何输出不含 token 明文。
    """
    entry = BalanceEntry(name=name, ok=False, kind="balance",
                         currency=None, total=None, granted=None,
                         topped_up=None, error="")
    fetch = fetch or _default_fetch
    try:
        parsed = parse(fetch(url, token))
        if not parsed["ok"]:
            entry["error"] = "余额查询失败：" + parsed["reason"]
            return entry
        entry.update(ok=True, currency=parsed["currency"], total=parsed["total"],
                     granted=parsed["granted"], topped_up=parsed["topped_up"])
        return entry
    except urllib.error.HTTPError as exc:
        entry["error"] = "余额查询失败：HTTP {}".format(exc.code)
        return entry
    except urllib.error.URLError as exc:
        entry["error"] = "余额查询失败：网络错误（{}）".format(exc.reason)
        return entry
    except TimeoutError:
        entry["error"] = "余额查询失败：请求超时"
        return entry
    except ValueError as exc:
        entry["error"] = "余额查询失败：响应不是合法 JSON（{}）".format(exc)
        return entry


def query_deepseek(token: str, fetch=None) -> BalanceEntry:
    """查询 DeepSeek 账户余额

    参数:
        token: DeepSeek API Key（来自 profile）
        fetch: 可注入的 HTTP 实现（测试用），签名 (url, token) -> dict
    """
    return _query_via_fetch("deepseek", DEEPSEEK_BALANCE_URL, token,
                            parse_deepseek_balance, fetch)


def query_aicodewith(token: str, fetch=None) -> BalanceEntry:
    """查询 aicodewith 平台余额（主站查询接口，Bearer 认证）

    参数:
        token: aicodewith 控制台 API Key（sk-acw-*，来自 profile）
        fetch: 可注入的 HTTP 实现（测试用），签名 (url, token) -> dict
    """
    return _query_via_fetch("aicodewith", ACW_BALANCE_URL, token,
                            parse_aicodewith_balance, fetch)


# 服务商 → 查询函数（新服务商在此注册即可接入总览）
QUERY_DISPATCH = {
    "deepseek": query_deepseek,
    "aicodewith": query_aicodewith,
}


def _load_cache(path: Optional[str]) -> dict:
    """读缓存文件；缺失/损坏/非 dict 一律视为无缓存"""
    if not path:
        return {}
    try:
        with open(path, "r", encoding="utf-8") as fh:
            data = json.load(fh)
        return data if isinstance(data, dict) else {}
    except (OSError, ValueError):
        return {}


def _save_cache(path: Optional[str], cache: dict) -> None:
    """写缓存文件（makedirs + 0600，余额数据不世界可读）；写失败静默"""
    if not path:
        return
    try:
        os.makedirs(os.path.dirname(path), exist_ok=True)
        fd = os.open(path, os.O_WRONLY | os.O_CREAT | os.O_TRUNC, 0o600)
        with os.fdopen(fd, "w", encoding="utf-8") as fh:
            json.dump(cache, fh, ensure_ascii=False)
    except OSError:
        pass


def query_balances(profile_paths: list, fetch=None,
                   cache_path: Optional[str] = DEFAULT_CACHE_PATH) -> list:
    """并发查询所有可识别服务商的余额（带本地缓存降频）

    参数:
        profile_paths: profile 文件路径列表（全量，含被总览排除的 profile）
        fetch: 可注入的 HTTP 实现（测试用），deepseek 与 aicodewith 共用
        cache_path: 缓存文件路径；None 禁用缓存。缓存条目按
            provider + token 指纹为键：成功条目 TTL 内复用、失败条目冷却内
            复用（均不发真实请求），适配 aicodewith 平台接口 1 次/窗口的限流

    返回:
        BalanceEntry 列表，按 provider 名排序；单条失败不影响其余
    """
    targets = group_balance_targets(profile_paths)
    if not targets:
        return []

    cache = _load_cache(cache_path)
    now = time.time()
    refreshed = []  # 真实请求过的 (缓存键, 条目)，请求完成后统一写回

    def run(target):
        key = target["provider"] + ":" + token_fingerprint(target["token"])
        hit = cache.get(key)
        if isinstance(hit, dict):
            entry = hit.get("entry")
            age = now - hit.get("fetched_at", 0)
            if isinstance(entry, dict):
                if entry.get("ok") and age < BALANCE_CACHE_TTL:
                    return dict(entry)
                if not entry.get("ok") and age < BALANCE_FAIL_COOLDOWN:
                    return dict(entry)
        query = QUERY_DISPATCH.get(target["provider"])
        if not query:
            return None
        entry = query(target["token"], fetch=fetch)
        refreshed.append((key, entry))
        return entry

    with ThreadPoolExecutor(max_workers=min(8, len(targets))) as pool:
        results = list(pool.map(run, targets))
    if refreshed:
        for key, entry in refreshed:
            cache[key] = {"fetched_at": now, "entry": dict(entry)}
        _save_cache(cache_path, cache)
    return [r for r in results if r is not None]
