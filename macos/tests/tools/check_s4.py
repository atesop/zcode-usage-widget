#!/usr/bin/env python3
"""核对脚本：小组件显示的文本 vs 它消费的 JSON，逐项核对（冒烟 B 的 S4，以及离屏渲染后的进程内核对）。

期望值按 Windows 版 windows/glmu_widget.ps1 的规则在这里独立复算，不调用小组件的代码：
  简写      ps1:298-302   ^([0-9]{1,2})[-_ ]*([A-Za-z]) -> "序号-首字母"，否则全名
  百分比    ps1:252、355  截断取整
  重置时间  ps1:130-134   去掉年份前缀
  卡片行    ps1:193-275
  币种      ps1:281-288   CNY -> ¥，USD -> $，不分大小写；未收录的用代码本身
  余额值    ps1:290-293   "{符号}{总额}（充值 {充值额} · 赠送 {赠送额}）"，金额按 JSON 原文
  余额卡片  ps1:295-342   标题"API 余额"；成功条目显示余额值，占位与失败条目显示原因
  余额 chip ps1:433-461   排在订阅 chip 之后；上行取名称前两个字符；占位条目不出 chip；
                          成功的下行是两位小数的金额（不是数字按 0），失败的下行是红叉

用法: python3 check_s4.py <last.json> <可访问文本转储文件> [放不下的 chip 清单]
      转储文件是 probe text 的输出，或离屏渲染工具写出的同格式文本（角色、位置、value=…，制表符分隔）
      标题行放不下的 chip 按规则不画，转储里就没有它。哪些 chip 放不下取决于真实排版，这个脚本算不了，
      由离屏渲染工具算：snapshot --hidden <last.json> <清单文件>。清单两行，fresh 是不带"缓存"小标时藏起的
      chip，stale 是带小标时藏起的；界面带不带小标，从转储里有没有"缓存"判断。
      不给清单时保持严格：期望里有的 chip 转储里没有，一律算不一致
退出码: 0 全部一致；1 有不一致；2 入参或文件有问题（清单与 JSON 对不上也算）
"""
import json
import math
import re
import sys
from typing import Any, Dict, List, Optional


def short_label(name: str) -> str:
    """简写：序号 + 首字母；不匹配则用全名"""
    match = re.match(r"^([0-9]{1,2})[-_ ]*([A-Za-z])", name)
    return "{}-{}".format(match.group(1), match.group(2)) if match else name


def text_of(row: Dict[str, Any], key: str) -> str:
    """文案字段：缺失、为空值或不是字符串时回空串"""
    value = row.get(key)
    return value if isinstance(value, str) else ""


def pct_of(row: Dict[str, Any]) -> float:
    """百分比：数字直接用，数字字符串转一下，其余按 0"""
    value = row.get("pct")
    if isinstance(value, bool):
        return 0.0
    if isinstance(value, (int, float)):
        return float(value)
    if isinstance(value, str):
        try:
            return float(value)
        except ValueError:
            return 0.0
    return 0.0


def ok_of(result: Dict[str, Any]) -> bool:
    """订阅是否成功：布尔直接用，非零数字也算真，其余为假"""
    value = result.get("ok")
    if isinstance(value, bool):
        return value
    if isinstance(value, (int, float)):
        return value != 0
    return False


def fmt_pct(pct: float) -> str:
    """百分比显示：截断取整；不是有限数或者大得离谱时显示问号"""
    if not math.isfinite(pct) or abs(pct) >= 1e15:
        return "?%"
    return "{}%".format(int(pct))


def fmt_reset(ts: str) -> str:
    """重置时间：空值与"未知"统一为"未知"；年份前缀去掉"""
    if not ts or ts == "未知":
        return "未知"
    return re.sub(r"^[0-9]{4}-", "", ts)


def currency_symbol(code: str) -> str:
    """币种代码 -> 展示符号；不分大小写，未收录的用代码本身（ps1:281-288）"""
    upper = code.upper()
    if upper == "CNY":
        return "¥"
    if upper == "USD":
        return "$"
    return code


def balance_value(entry: Dict[str, Any]) -> str:
    """余额值文案；金额按 JSON 原文，不补零、不做浮点转换（ps1:290-293）"""
    return "{}{}（充值 {} · 赠送 {}）".format(
        currency_symbol(text_of(entry, "currency")), text_of(entry, "total"),
        text_of(entry, "topped_up"), text_of(entry, "granted"))


def balance_amount(entry: Dict[str, Any]) -> str:
    """余额 chip 下行的金额：两位小数。总额缺失或不是数字按 0（ps1:446-449）；
    小组件对 nan、无穷大也按 0，这里保持一致，免得真实数据里出现时核对误报"""
    try:
        amount = float(text_of(entry, "total").strip())
    except ValueError:
        amount = 0.0
    if not math.isfinite(amount):
        amount = 0.0
    return "{}{:.2f}".format(currency_symbol(text_of(entry, "currency")), amount)


def is_placeholder(entry: Dict[str, Any]) -> bool:
    """占位条目：查询失败且种类是 placeholder。它不是真失败，不出 chip（ps1:437）；种类不分大小写，同 ps1 的 -eq"""
    return not ok_of(entry) and text_of(entry, "kind").lower() == "placeholder"


def balances_of(payload: Dict[str, Any]) -> List[Dict[str, Any]]:
    """余额条目。缺失、为空值、不是数组，或者里面有不是对象的元素时，小组件都当作没有余额（Mac 版解码规则）"""
    balances = payload.get("balances")
    if not isinstance(balances, list) or not all(isinstance(entry, dict) for entry in balances):
        return []
    return balances


def subscription_chip(result: Dict[str, Any]) -> str:
    """订阅 chip 的文字：简写加 5 小时窗口的百分比；没有这一行时只有简写；查询失败时是红叉"""
    short = short_label(text_of(result, "name"))
    if not ok_of(result):
        return short + " ✗"
    rows = result.get("rows") or []
    window = next((r for r in rows if "小时窗口" in text_of(r, "name")), None)
    return "{} {}".format(short, fmt_pct(pct_of(window))) if window is not None else short


def balance_chip(entry: Dict[str, Any]) -> Optional[str]:
    """余额 chip 的文字；占位条目不出 chip，返回 None"""
    name = text_of(entry, "name")
    if ok_of(entry):
        # 上行取名称前两个字符，完整名进悬停提示（不在转储里）
        return "{} {}".format(name[:2], balance_amount(entry))
    return None if is_placeholder(entry) else "{} ✗".format(name[:2])


def expected_chips(payload: Dict[str, Any]) -> List[str]:
    """标题行应有的全部 chip 的文字，顺序同界面：订阅在前，余额在后"""
    return ([subscription_chip(result) for result in payload.get("results", [])]
            + [chip for chip in (balance_chip(entry) for entry in balances_of(payload)) if chip is not None])


def expected_values(payload: Dict[str, Any]) -> List[str]:
    """小组件每个可访问元素应当显示的文字"""
    values = ["GLM 用量"]
    for result in payload.get("results", []):
        name = text_of(result, "name")
        level = text_of(result, "level")
        rows = result.get("rows") or []
        if not ok_of(result):
            values.append(subscription_chip(result))
            values.append("● {}  〔{}〕".format(name, level))
            values.append("✗ " + text_of(result, "error"))
            continue
        values.append(subscription_chip(result))
        values.append("● {}  〔{}〕".format(name, level))
        for row in rows:
            extra = text_of(row, "extra")
            reset = fmt_reset(text_of(row, "reset"))
            details = text_of(row, "details")
            line = "{} {} {} · 重置 {}".format(text_of(row, "name"), fmt_pct(pct_of(row)), extra, reset)
            if details:
                line += " · " + details
            values.append(line)
            values.append("{} · 重置 {}".format(extra, reset))
            if details:
                values.append("· " + details)
    balances = balances_of(payload)
    # 有条目才画余额卡片；卡片标题后面每个条目一行，顺序同 JSON
    if balances:
        values.append("● API 余额")
    for entry in balances:
        chip = balance_chip(entry)
        if chip is not None:
            values.append(chip)
        if ok_of(entry):
            values.append("{}  {}".format(text_of(entry, "name"), balance_value(entry)))
        else:
            values.append("{}  {}".format(text_of(entry, "name"), text_of(entry, "error")))
    return values


def read_dump(path: str) -> List[str]:
    """从转储文件里取出全部 value= 文字"""
    values = []
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            for field in line.rstrip("\n").split("\t"):
                if field.startswith("value="):
                    values.append(field[len("value="):])
    return values


def read_hidden(path: str) -> Dict[str, List[str]]:
    """读放不下的 chip 清单：fresh、stale 各一行，后面跟着藏起来的 chip 的文字"""
    lines: Dict[str, List[str]] = {}
    with open(path, encoding="utf-8") as handle:
        for line in handle:
            fields = line.rstrip("\n").split("\t")
            if fields[0] in ("fresh", "stale"):
                lines[fields[0]] = [text for text in fields[1:] if text]
    for key in ("fresh", "stale"):
        if key not in lines:
            raise ValueError("清单 {} 里缺少 {} 这一行".format(path, key))
    return lines


def main() -> int:
    if len(sys.argv) not in (3, 4):
        print(__doc__)
        return 2
    hidden: Optional[Dict[str, List[str]]] = None
    try:
        with open(sys.argv[1], encoding="utf-8") as handle:
            payload = json.load(handle)
        if not isinstance(payload, dict):
            raise ValueError("JSON 的顶层不是对象")
        shown = read_dump(sys.argv[2])
        if len(sys.argv) == 4:
            hidden = read_hidden(sys.argv[3])
    except (OSError, ValueError) as exc:
        print("读取出错: {}".format(exc))
        return 2
    expected = expected_values(payload)
    missing = [v for v in expected if v not in shown]
    hidden_now: List[str] = []
    if hidden is not None:
        # 清单只能列这个 JSON 里确实有的 chip。对不上说明算清单用的不是同一份数据，这时不能拿它当依据
        chips = expected_chips(payload)
        for texts in hidden.values():
            for text in texts:
                if text not in chips:
                    print("清单里有 JSON 里没有的 chip: " + text)
                    return 2
        # 界面带不带"缓存"小标，决定标题行还剩多少地方
        allowed = list(hidden["stale" if "缓存" in shown else "fresh"])
        # 同一枚 chip 的文字可能出现多次（两个订阅简写与百分比都相同），按个数抵扣
        still_missing: List[str] = []
        for value in missing:
            if value in allowed:
                allowed.remove(value)
                hidden_now.append(value)
            else:
                still_missing.append(value)
        missing = still_missing
    unexpected = [v for v in shown if v not in expected and v not in ("×", "关闭", "缓存")]
    print("订阅数 {}，余额条目 {}，期望文本 {} 条，小组件实际文本 {} 条".format(
        len(payload.get("results", []) or []), len(balances_of(payload)), len(expected), len(shown)))
    if hidden_now:
        print("标题行放不下、按规则未显示 {} 枚 chip: {}".format(len(hidden_now), " / ".join(hidden_now)))
    if missing:
        print("缺失 {} 条（JSON 里有、界面没显示）:".format(len(missing)))
        for value in missing:
            print("  - " + value)
    if unexpected:
        print("多出 {} 条（界面显示了、期望里没有）:".format(len(unexpected)))
        for value in unexpected:
            print("  + " + value)
    if not missing and not unexpected:
        note = "（另有 {} 枚 chip 按规则未显示）".format(len(hidden_now)) if hidden_now else ""
        print("S4 一致：{} 条文本逐项吻合{}".format(len(expected), note))
    return 0 if not missing and not unexpected else 1


if __name__ == "__main__":
    sys.exit(main())
