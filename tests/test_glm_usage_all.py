#!/usr/bin/env python3
# -*- coding: utf-8 -*-
"""glm_usage_all 的 profile 选取逻辑单测

覆盖：关键字匹配、排除清单精确匹配、非目标文件不受影响。
"""

import os
import sys
import tempfile
import unittest

# 把仓库根加入 sys.path，保证可直接 import 同仓模块
sys.path.insert(0, os.path.dirname(os.path.dirname(os.path.realpath(__file__))))

from glm_usage_all import EXCLUDE_PROFILES, list_profiles, render_balances


class TestListProfiles(unittest.TestCase):
    """list_profiles 的选取与排除行为"""

    def setUp(self):
        """在临时目录里造一组与真实 profiles 同形的文件名"""
        self.tmpdir = tempfile.mkdtemp()
        names = [
            "01-wanghao-glm-flash-bigmodel.json",
            "02-zhengtong-glm-flash.json",
            "03-api-glm-flash.json",
            "03-api-glm-bigmodel.json",
            "04-deepseek-flash.json",
        ]
        for name in names:
            path = os.path.join(self.tmpdir, name)
            with open(path, "w", encoding="utf-8") as fh:
                fh.write("{}")

    @staticmethod
    def _stems(files):
        """取路径列表的文件名（去扩展名），便于断言"""
        return [os.path.splitext(os.path.basename(f))[0] for f in files]

    def test_glm_flash_matches_and_excludes(self):
        """默认关键字命中 2 个 glm-flash，且排除清单里的 03 不入选"""
        stems = self._stems(list_profiles(self.tmpdir, "glm-flash"))
        self.assertEqual(
            stems,
            ["01-wanghao-glm-flash-bigmodel", "02-zhengtong-glm-flash"],
        )

    def test_other_pattern_kept(self):
        """非排除清单内的关键字命中不受影响"""
        stems = self._stems(list_profiles(self.tmpdir, "deepseek"))
        self.assertEqual(stems, ["04-deepseek-flash"])

    def test_exclude_exact_match_only(self):
        """排除按完整名精确匹配，前缀相似的名字不受牵连"""
        self.assertIn("03-api-glm-flash", EXCLUDE_PROFILES)
        stems = self._stems(list_profiles(self.tmpdir, "glm"))
        self.assertNotIn("03-api-glm-flash", stems)
        self.assertIn("03-api-glm-bigmodel", stems)


class TestRenderBalances(unittest.TestCase):
    """余额分区渲染：标题、三类条目、空列表不出分区"""

    ENTRIES = [
        # 失败条目：render 不区分 kind，按 error 文案展示（此处用真实请求失败文案）
        {"name": "aicodewith", "ok": False, "kind": "balance",
         "currency": None, "total": None, "granted": None, "topped_up": None,
         "error": "余额查询失败：HTTP 401"},
        {"name": "deepseek", "ok": True, "kind": "balance",
         "currency": "CNY", "total": "168.92", "granted": "0.00", "topped_up": "168.92",
         "error": ""},
    ]

    def test_section_header_and_entries(self):
        lines = render_balances(self.ENTRIES)
        text = "\n".join(lines)
        self.assertIn("API 余额", text)
        self.assertIn("¥168.92（充值 168.92 · 赠送 0.00）", text)
        self.assertIn("余额查询失败：HTTP 401", text)

    def test_failed_entry_shows_error(self):
        failed = dict(self.ENTRIES[1], ok=False, error="余额查询失败：请求超时")
        text = "\n".join(render_balances([self.ENTRIES[0], failed]))
        self.assertIn("余额查询失败：请求超时", text)
        self.assertNotIn("¥168.92", text)

    def test_empty_entries_no_section(self):
        self.assertEqual(render_balances([]), [])

    def test_usd_symbol(self):
        usd = dict(self.ENTRIES[1], currency="USD")
        self.assertIn("$168.92", "\n".join(render_balances([usd])))


if __name__ == "__main__":
    unittest.main()
