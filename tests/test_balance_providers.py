#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""balance_providers 的服务商识别、账户去重与解析逻辑单测

不发真实网络请求：deepseek 查询通过注入假 fetch 覆盖。
"""

import io
import json
import os
import sys
import tempfile
import time
import unittest
import urllib.error

# 把仓库根加入 sys.path，保证可直接 import 同仓模块
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.realpath(__file__))))

from balance_providers import (  # noqa: E402
    group_balance_targets,
    parse_aicodewith_balance,
    parse_deepseek_balance,
    provider_for_base_url,
    query_aicodewith,
    query_balances,
    query_deepseek,
    token_fingerprint,
)

# 与官方文档同形的 DeepSeek 余额响应（真实接口返回字符串型数值）
DEEPSEEK_OK_RESPONSE = {
    "is_available": True,
    "balance_infos": [{
        "currency": "CNY",
        "total_balance": "168.92",
        "granted_balance": "0.00",
        "topped_up_balance": "168.92",
    }],
}

# aicodewith 平台查询接口的真实响应形态（2026-12-09 只读探测实测，
# 文档 https://docs.aicodewith.ai/zh/docs/developer-platform-auth）
ACW_OK_RESPONSE = {
    "data": {
        "balance": "171.9014",
        "bonus_balance": "0.0000",
        "available_balance": "171.9014",
        "currency": "CNY",
    },
}


def write_profile(directory, name, base_url=None, token=None):
    """造一个与真实 profiles 同形的 profile 文件，返回其路径"""
    env = {}
    if token:
        env["ANTHROPIC_AUTH_TOKEN"] = token
    if base_url:
        env["ANTHROPIC_BASE_URL"] = base_url
    path = os.path.join(directory, name)
    with open(path, "w", encoding="utf-8") as fh:
        json.dump({"env": env}, fh)
    return path


class TestProviderForBaseUrl(unittest.TestCase):
    """域名 → 服务商标识的映射规则"""

    def test_known_domains(self):
        self.assertEqual(provider_for_base_url("https://api.deepseek.com/anthropic"), "deepseek")
        self.assertEqual(provider_for_base_url("https://api.aicodewith.ai"), "aicodewith")
        self.assertEqual(provider_for_base_url("https://api.aicodewith.com"), "aicodewith")

    def test_unknown_or_empty(self):
        self.assertIsNone(provider_for_base_url("https://api.example.com"))
        self.assertIsNone(provider_for_base_url(""))
        self.assertIsNone(provider_for_base_url("not-a-url"))


class TestTokenFingerprint(unittest.TestCase):
    """token 指纹：稳定、可区分，不含明文"""

    def test_stable_and_distinct(self):
        self.assertEqual(token_fingerprint("sk-abc"), token_fingerprint("sk-abc"))
        self.assertNotEqual(token_fingerprint("sk-abc"), token_fingerprint("sk-abd"))
        self.assertNotIn("sk-abc", token_fingerprint("sk-abc"))


class TestGroupBalanceTargets(unittest.TestCase):
    """profile 列表 → 去重后的余额查询目标"""

    def setUp(self):
        self.tmpdir = tempfile.mkdtemp()
        self.paths = [
            # deepseek 同账户两 profile（同 token）→ 应去重为 1 个目标
            write_profile(self.tmpdir, "04-deepseek-flash.json",
                          "https://api.deepseek.com/anthropic", "sk-ds-token"),
            write_profile(self.tmpdir, "04-deepseek-v4.json",
                          "https://api.deepseek.com/anthropic", "sk-ds-token"),
            # aicodewith 一个
            write_profile(self.tmpdir, "05-aicodewith-gpt.json",
                          "https://api.aicodewith.ai", "sk-acw-token"),
            # 干扰项：无 base_url / 未注册域名 / 无 token → 均跳过
            write_profile(self.tmpdir, "09-nobase.json", None, "sk-x"),
            write_profile(self.tmpdir, "10-unknown.json", "https://api.example.com", "sk-y"),
            write_profile(self.tmpdir, "11-notoken.json", "https://api.deepseek.com/anthropic", None),
        ]

    def test_dedupe_and_skip(self):
        targets = group_balance_targets(self.paths)
        got = sorted((t["provider"], t["token"]) for t in targets)
        self.assertEqual(got, [("aicodewith", "sk-acw-token"), ("deepseek", "sk-ds-token")])

    def test_same_provider_different_tokens_kept_separate(self):
        """同服务商不同 token = 两个账户，不去重"""
        extra = write_profile(self.tmpdir, "12-deepseek-other.json",
                              "https://api.deepseek.com/anthropic", "sk-ds-other")
        targets = group_balance_targets(self.paths + [extra])
        deepseek_tokens = sorted(t["token"] for t in targets if t["provider"] == "deepseek")
        self.assertEqual(deepseek_tokens, ["sk-ds-other", "sk-ds-token"])


class TestParseDeepseekBalance(unittest.TestCase):
    """DeepSeek 响应解析：正常结构与畸形结构"""

    def test_parse_ok(self):
        parsed = parse_deepseek_balance(DEEPSEEK_OK_RESPONSE)
        self.assertTrue(parsed["ok"])
        self.assertEqual(parsed["currency"], "CNY")
        self.assertEqual(parsed["total"], "168.92")
        self.assertEqual(parsed["granted"], "0.00")
        self.assertEqual(parsed["topped_up"], "168.92")

    def test_parse_granted_topped_optional(self):
        """赠送/充值字段缺失时默认 0.00，币种与总额缺失才算畸形"""
        data = {"balance_infos": [{"currency": "USD", "total_balance": "12.30"}]}
        parsed = parse_deepseek_balance(data)
        self.assertTrue(parsed["ok"])
        self.assertEqual(parsed["granted"], "0.00")
        self.assertEqual(parsed["topped_up"], "0.00")

    def test_parse_malformed(self):
        for bad in ({}, {"balance_infos": []}, {"balance_infos": [{"currency": "CNY"}]}):
            parsed = parse_deepseek_balance(bad)
            self.assertFalse(parsed["ok"], "畸形响应 {} 不应解析成功".format(bad))
            self.assertTrue(parsed["reason"])


class TestQueryDeepseek(unittest.TestCase):
    """query_deepseek：注入假 fetch，不发真实网络请求"""

    def test_query_ok(self):
        entry = query_deepseek("sk-t", fetch=lambda url, token: DEEPSEEK_OK_RESPONSE)
        self.assertTrue(entry["ok"])
        self.assertEqual(entry["kind"], "balance")
        self.assertEqual(entry["name"], "deepseek")
        self.assertEqual(entry["error"], "")
        self.assertEqual(entry["total"], "168.92")
        self.assertNotIn("sk-t", json.dumps(entry, ensure_ascii=False))

    def test_query_http_error(self):
        def fake(url, token):
            raise urllib.error.HTTPError(url, 401, "Unauthorized", None, io.BytesIO(b'{"msg":"invalid key"}'))

        entry = query_deepseek("sk-t", fetch=fake)
        self.assertFalse(entry["ok"])
        self.assertEqual(entry["kind"], "balance")
        self.assertTrue(entry["error"].startswith("余额查询失败"))
        self.assertNotIn("sk-t", entry["error"])

    def test_query_network_error(self):
        def fake(url, token):
            raise urllib.error.URLError("connection refused")

        entry = query_deepseek("sk-t", fetch=fake)
        self.assertFalse(entry["ok"])
        self.assertIn("余额查询失败", entry["error"])


class TestParseAicodewithBalance(unittest.TestCase):
    """aicodewith 响应解析：真实结构、充值推导与畸形防御"""

    def test_parse_ok(self):
        parsed = parse_aicodewith_balance(ACW_OK_RESPONSE)
        self.assertTrue(parsed["ok"])
        self.assertEqual(parsed["currency"], "CNY")
        self.assertEqual(parsed["total"], "171.9014")
        self.assertEqual(parsed["granted"], "0.0000")
        self.assertEqual(parsed["topped_up"], "171.9014")

    def test_parse_topped_up_derived(self):
        """充值额 = balance - bonus_balance（十进制推导）"""
        data = {"data": {"balance": "100.50", "bonus_balance": "20.00", "currency": "USD"}}
        parsed = parse_aicodewith_balance(data)
        self.assertTrue(parsed["ok"])
        self.assertEqual(parsed["granted"], "20.00")
        self.assertEqual(parsed["topped_up"], "80.50")

    def test_parse_bonus_optional(self):
        """bonus_balance 缺失时按 0 处理"""
        data = {"data": {"balance": "55.10", "currency": "CNY"}}
        parsed = parse_aicodewith_balance(data)
        self.assertTrue(parsed["ok"])
        self.assertEqual(parsed["granted"], "0")
        self.assertEqual(parsed["topped_up"], "55.10")

    def test_parse_negative_topped_up_clamped(self):
        """赠送大于总额时充值额兜 0（接口语义异常的防御）"""
        data = {"data": {"balance": "10.00", "bonus_balance": "30.00", "currency": "CNY"}}
        parsed = parse_aicodewith_balance(data)
        self.assertTrue(parsed["ok"])
        self.assertEqual(parsed["topped_up"], "0")

    def test_parse_malformed(self):
        cases = [
            {},
            {"data": "str"},
            {"data": {}},
            {"data": {"balance": "1.00"}},
            {"data": {"currency": "CNY"}},
            {"data": {"balance": "abc", "currency": "CNY"}},
            {"data": {"balance": "1.00", "currency": "CNY", "bonus_balance": "xyz"}},
        ]
        for bad in cases:
            parsed = parse_aicodewith_balance(bad)
            self.assertFalse(parsed["ok"], "畸形响应 {} 不应解析成功".format(bad))
            self.assertTrue(parsed["reason"])


class TestQueryAicodewith(unittest.TestCase):
    """query_aicodewith：注入假 fetch 走主站查询接口，不发真实网络请求"""

    def test_query_ok(self):
        entry = query_aicodewith("sk-acw-t", fetch=lambda url, token: ACW_OK_RESPONSE)
        self.assertTrue(entry["ok"])
        self.assertEqual(entry["kind"], "balance")
        self.assertEqual(entry["name"], "aicodewith")
        self.assertEqual(entry["error"], "")
        self.assertEqual(entry["total"], "171.9014")
        self.assertNotIn("sk-acw-t", json.dumps(entry, ensure_ascii=False))

    def test_query_http_error(self):
        def fake(url, token):
            raise urllib.error.HTTPError(url, 401, "Unauthorized", None, io.BytesIO(b'{}'))

        entry = query_aicodewith("sk-acw-t", fetch=fake)
        self.assertFalse(entry["ok"])
        self.assertEqual(entry["kind"], "balance")
        self.assertTrue(entry["error"].startswith("余额查询失败"))
        self.assertNotIn("sk-acw-t", entry["error"])

    def test_query_network_error(self):
        def fake(url, token):
            raise urllib.error.URLError("connection refused")

        entry = query_aicodewith("sk-acw-t", fetch=fake)
        self.assertFalse(entry["ok"])
        self.assertIn("余额查询失败", entry["error"])


class TestQueryBalances(unittest.TestCase):
    """query_balances 编排：分组去重 + 单条失败隔离"""

    def setUp(self):
        self.tmpdir = tempfile.mkdtemp()
        self.paths = [
            write_profile(self.tmpdir, "04-deepseek-flash.json",
                          "https://api.deepseek.com/anthropic", "sk-ds-token"),
            write_profile(self.tmpdir, "05-aicodewith-gpt.json",
                          "https://api.aicodewith.ai", "sk-acw-token"),
        ]

    def test_orchestration_ok(self):
        """两条 provider 均真实查询且命中各自端点"""
        responses = {
            "https://api.deepseek.com/user/balance": DEEPSEEK_OK_RESPONSE,
            "https://aicodewith.ai/api/v1/balance": ACW_OK_RESPONSE,
        }
        entries = query_balances(self.paths, fetch=lambda url, token: responses[url],
                                 cache_path=None)
        by_name = {e["name"]: e for e in entries}
        self.assertTrue(by_name["deepseek"]["ok"])
        self.assertEqual(by_name["deepseek"]["currency"], "CNY")
        self.assertTrue(by_name["aicodewith"]["ok"])
        self.assertEqual(by_name["aicodewith"]["currency"], "CNY")

    def test_failure_isolated(self):
        def boom(url, token):
            raise urllib.error.URLError("connection refused")

        entries = query_balances(self.paths, fetch=boom, cache_path=None)
        by_name = {e["name"]: e for e in entries}
        self.assertFalse(by_name["deepseek"]["ok"])
        self.assertTrue(by_name["deepseek"]["error"].startswith("余额查询失败"))
        # deepseek 失败不影响 aicodewith 条目
        self.assertFalse(by_name["aicodewith"]["ok"])
        self.assertTrue(by_name["aicodewith"]["error"].startswith("余额查询失败"))


class TestQueryBalancesCache(unittest.TestCase):
    """余额查询降频缓存：TTL 复用 / 失败冷却 / 过期重查 / 损坏缓存容忍

    背景：aicodewith 平台接口限流 x-ratelimit-limit=1（约 15 分钟窗口），
    widget 60 秒轮询必须由本地缓存挡住，否则持续 429。
    """

    def setUp(self):
        self.tmpdir = tempfile.mkdtemp()
        self.cache_path = os.path.join(self.tmpdir, "balance-cache.json")
        self.paths = [
            write_profile(self.tmpdir, "05-aicodewith-gpt.json",
                          "https://api.aicodewith.ai", "sk-acw-token"),
        ]
        self.calls = []

        def counting_fetch(url, token):
            self.calls.append(url)
            return ACW_OK_RESPONSE

        self.counting_fetch = counting_fetch

    def test_cache_hit_within_ttl(self):
        """TTL 内第二轮查询复用缓存，不发真实请求"""
        query_balances(self.paths, fetch=self.counting_fetch, cache_path=self.cache_path)
        self.assertEqual(len(self.calls), 1)
        entries = query_balances(self.paths, fetch=self.counting_fetch, cache_path=self.cache_path)
        self.assertEqual(len(self.calls), 1, "TTL 内不应再次发请求")
        self.assertTrue(entries[0]["ok"])
        self.assertEqual(entries[0]["total"], "171.9014")

    def test_cache_disabled(self):
        """cache_path=None 禁用缓存：每轮都真实请求"""
        query_balances(self.paths, fetch=self.counting_fetch, cache_path=None)
        query_balances(self.paths, fetch=self.counting_fetch, cache_path=None)
        self.assertEqual(len(self.calls), 2)

    def test_cache_expired_refetch(self):
        """缓存过期（fetched_at 超过 TTL）后重新真实请求"""
        query_balances(self.paths, fetch=self.counting_fetch, cache_path=self.cache_path)
        stale = json.load(open(self.cache_path, encoding="utf-8"))
        for item in stale.values():
            item["fetched_at"] = time.time() - 3600  # 远超 TTL
        with open(self.cache_path, "w", encoding="utf-8") as fh:
            json.dump(stale, fh)
        query_balances(self.paths, fetch=self.counting_fetch, cache_path=self.cache_path)
        self.assertEqual(len(self.calls), 2, "过期缓存应触发重新请求")

    def test_fail_cooldown_suppresses_retry(self):
        """失败条目进冷却期：冷却内复用失败条目，不重试（防轮询持续撞击限流）"""
        def boom(url, token):
            self.calls.append(url)
            raise urllib.error.HTTPError(url, 429, "Too Many Requests", None, io.BytesIO(b'{}'))

        first = query_balances(self.paths, fetch=boom, cache_path=self.cache_path)
        self.assertFalse(first[0]["ok"])
        second = query_balances(self.paths, fetch=boom, cache_path=self.cache_path)
        self.assertEqual(len(self.calls), 1, "冷却期内不应重试真实请求")
        self.assertFalse(second[0]["ok"])
        self.assertIn("429", second[0]["error"])

    def test_corrupt_cache_ignored(self):
        """缓存文件损坏（非法 JSON）时忽略并正常查询"""
        with open(self.cache_path, "w", encoding="utf-8") as fh:
            fh.write("{not-json")
        entries = query_balances(self.paths, fetch=self.counting_fetch, cache_path=self.cache_path)
        self.assertTrue(entries[0]["ok"])
        self.assertEqual(len(self.calls), 1)

    def test_cache_file_permissions(self):
        """缓存文件权限 600（余额数据不世界可读）"""
        query_balances(self.paths, fetch=self.counting_fetch, cache_path=self.cache_path)
        mode = os.stat(self.cache_path).st_mode & 0o777
        self.assertEqual(mode, 0o600, "缓存文件应为 600 权限，实际 {}".format(oct(mode)))


if __name__ == "__main__":
    unittest.main()
