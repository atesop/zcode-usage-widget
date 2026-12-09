#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""API 余额服务商适配层

按 profile 的 ANTHROPIC_BASE_URL 域名识别服务商，同账户（同 provider + 同 token
指纹）去重后查询余额。每个服务商一个查询函数，失败不抛出、统一进 error 字段。

服务商现状（2026-12-09 实测，详见 docs/plans/2026-12-09-glmu-api-balance-design.md）：
- deepseek:   官方 GET /user/balance 可用，实查
- aicodewith: 推理网关无余额端点（billing 路径均空壳），固定占位、不发请求
"""

import hashlib
import json
import os
import urllib.error
import urllib.request
from concurrent.futures import ThreadPoolExecutor
from typing import Optional
from typing import TypedDict
from urllib.parse import urlparse

# 余额查询超时时间（秒）
BALANCE_TIMEOUT = 15
# DeepSeek 官方余额查询端点
DEEPSEEK_BALANCE_URL = "https://api.deepseek.com/user/balance"
# aicodewith 占位文案（网关无余额接口，余额需登录网页 dashboard 查看）
ACW_PLACEHOLDER_TEXT = "余额需网页查询（sk- token 无余额接口）"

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


def query_deepseek(token: str, fetch=None) -> BalanceEntry:
    """查询 DeepSeek 账户余额

    参数:
        token: DeepSeek API Key（来自 profile）
        fetch: 可注入的 HTTP 实现（测试用），签名 (url, token) -> dict

    失败不抛出，统一返回 ok=False 的条目；任何输出不含 token 明文。
    """
    entry = BalanceEntry(name="deepseek", ok=False, kind="balance",
                         currency=None, total=None, granted=None,
                         topped_up=None, error="")
    fetch = fetch or _default_fetch
    try:
        data = fetch(DEEPSEEK_BALANCE_URL, token)
        parsed = parse_deepseek_balance(data)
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


def query_aicodewith(token: str) -> BalanceEntry:
    """aicodewith 占位条目：网关无余额接口，不发任何网络请求

    token 仅用于保持与其他 provider 一致的签名，不外泄。
    """
    return BalanceEntry(name="aicodewith", ok=False, kind="placeholder",
                        currency=None, total=None, granted=None,
                        topped_up=None, error=ACW_PLACEHOLDER_TEXT)


# 服务商 → 查询函数（新服务商在此注册即可接入总览）
QUERY_DISPATCH = {
    "deepseek": query_deepseek,
    "aicodewith": query_aicodewith,
}


def query_balances(profile_paths: list, deepseek_fetch=None) -> list:
    """并发查询所有可识别服务商的余额

    参数:
        profile_paths: profile 文件路径列表（全量，含被总览排除的 profile）
        deepseek_fetch: 可注入的 deepseek HTTP 实现（测试用）

    返回:
        BalanceEntry 列表，按 provider 名排序；单条失败不影响其余
    """
    targets = group_balance_targets(profile_paths)
    if not targets:
        return []

    def run(target):
        query = QUERY_DISPATCH.get(target["provider"])
        if not query:
            return None
        if target["provider"] == "deepseek":
            return query(target["token"], fetch=deepseek_fetch)
        return query(target["token"])

    with ThreadPoolExecutor(max_workers=min(8, len(targets))) as pool:
        results = list(pool.map(run, targets))
    return [r for r in results if r is not None]
