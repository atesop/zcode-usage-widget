#!/usr/bin/env python3
"""核对脚本：小组件显示的文本 vs 它消费的 JSON，逐项核对（冒烟 B 的 S4，以及离屏渲染后的进程内核对）。

期望值按 Windows 版 windows/glmu_widget.ps1 的规则在这里独立复算，不调用小组件的代码：
  简写      ps1:298-302   ^([0-9]{1,2})[-_ ]*([A-Za-z]) -> "序号-首字母"，否则全名
  百分比    ps1:252、355  截断取整
  重置时间  ps1:130-134   去掉年份前缀
  卡片行    ps1:193-275

用法: python3 check_s4.py <last.json> <可访问文本转储文件>
      转储文件是 probe text 的输出，或离屏渲染工具写出的同格式文本（角色、位置、value=…，制表符分隔）
退出码: 0 全部一致；1 有不一致；2 入参或文件有问题
"""
import json
import math
import re
import sys
from typing import Any, Dict, List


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


def expected_values(payload: Dict[str, Any]) -> List[str]:
    """小组件每个可访问元素应当显示的文字"""
    values = ["GLM 用量"]
    for result in payload.get("results", []):
        name = text_of(result, "name")
        short = short_label(name)
        level = text_of(result, "level")
        rows = result.get("rows") or []
        if not ok_of(result):
            values.append(short + " ✗")
            values.append("● {}  〔{}〕".format(name, level))
            values.append("✗ " + text_of(result, "error"))
            continue
        window = next((r for r in rows if "小时窗口" in text_of(r, "name")), None)
        if window is not None:
            values.append("{} {}".format(short, fmt_pct(pct_of(window))))
        else:
            values.append(short)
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


def main() -> int:
    if len(sys.argv) != 3:
        print(__doc__)
        return 2
    try:
        with open(sys.argv[1], encoding="utf-8") as handle:
            payload = json.load(handle)
        if not isinstance(payload, dict):
            raise ValueError("JSON 的顶层不是对象")
        shown = read_dump(sys.argv[2])
    except (OSError, ValueError) as exc:
        print("读取出错: {}".format(exc))
        return 2
    expected = expected_values(payload)
    missing = [v for v in expected if v not in shown]
    unexpected = [v for v in shown if v not in expected and v not in ("×", "关闭")]
    print("订阅数 {}，期望文本 {} 条，小组件实际文本 {} 条".format(
        len(payload.get("results", []) or []), len(expected), len(shown)))
    if missing:
        print("缺失 {} 条（JSON 里有、界面没显示）:".format(len(missing)))
        for value in missing:
            print("  - " + value)
    if unexpected:
        print("多出 {} 条（界面显示了、期望里没有）:".format(len(unexpected)))
        for value in unexpected:
            print("  + " + value)
    if not missing and not unexpected:
        print("S4 一致：{} 条文本逐项吻合".format(len(expected)))
    return 0 if not missing and not unexpected else 1


if __name__ == "__main__":
    sys.exit(main())
