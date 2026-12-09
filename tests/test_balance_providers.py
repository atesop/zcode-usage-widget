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
import unittest
import urllib.error

# 把仓库根加入 sys.path，保证可直接 import 同仓模块
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.realpath(__file__))))

from balance_providers import (  # noqa: E402
    group_balance_targets,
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


class TestQueryAicodewith(unittest.TestCase):
    """aicodewith 占位：不发请求、固定文案、不泄漏 token"""

    def test_placeholder(self):
        entry = query_aicodewith("sk-acw-token")
        self.assertFalse(entry["ok"])
        self.assertEqual(entry["kind"], "placeholder")
        self.assertEqual(entry["name"], "aicodewith")
        self.assertEqual(entry["error"], "余额需网页查询（sk- token 无余额接口）")
        self.assertIsNone(entry["total"])
        self.assertNotIn("sk-acw-token", json.dumps(entry, ensure_ascii=False))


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
        entries = query_balances(
            self.paths,
            deepseek_fetch=lambda url, token: DEEPSEEK_OK_RESPONSE,
        )
        by_name = {e["name"]: e for e in entries}
        self.assertTrue(by_name["deepseek"]["ok"])
        self.assertEqual(by_name["deepseek"]["currency"], "CNY")
        self.assertEqual(by_name["aicodewith"]["kind"], "placeholder")

    def test_failure_isolated(self):
        def boom(url, token):
            raise urllib.error.URLError("connection refused")

        entries = query_balances(self.paths, deepseek_fetch=boom)
        by_name = {e["name"]: e for e in entries}
        self.assertFalse(by_name["deepseek"]["ok"])
        self.assertTrue(by_name["deepseek"]["error"].startswith("余额查询失败"))
        # deepseek 失败不影响 aicodewith 占位条目
        self.assertEqual(by_name["aicodewith"]["kind"], "placeholder")


if __name__ == "__main__":
    unittest.main()
