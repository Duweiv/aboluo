"""检查 SVG 里文字有没有溢出所在的框。

没有图像识别能力时的替代方案：按字符宽度估算（中文 1.0em、英文数字 0.55em），
找到文字锚点所在的最小矩形，比较估算宽度与矩形宽度，超了就报出来。
"""

from __future__ import annotations

import sys
import unicodedata
import xml.etree.ElementTree as ET
from pathlib import Path

ROOT = Path(__file__).resolve().parent
ASSETS = ROOT / "assets"
NS = "{http://www.w3.org/2000/svg}"


def char_width(ch: str) -> float:
    if unicodedata.east_asian_width(ch) in ("W", "F"):
        return 1.0
    if ch in " .,:;|'!iIl":
        return 0.32
    return 0.56


def est_width(text: str, size: float) -> float:
    return sum(char_width(c) for c in text) * size


def parse_rects(root):
    rects = []
    for el in root.iter(f"{NS}rect"):
        try:
            x = float(el.get("x", 0))
            y = float(el.get("y", 0))
            w = float(el.get("width", 0))
            h = float(el.get("height", 0))
        except (TypeError, ValueError):
            continue
        rects.append((x, y, w, h))
    return rects


def check(path: Path) -> list[str]:
    tree = ET.parse(path)
    root = tree.getroot()
    vb_w = float(root.get("width", 0))
    vb_h = float(root.get("height", 0))
    rects = parse_rects(root)
    problems: list[str] = []

    for el in root.iter(f"{NS}text"):
        content = (el.text or "").strip()
        if not content:
            continue
        x = float(el.get("x", 0))
        y = float(el.get("y", 0))
        size = float(el.get("font-size", 12))
        anchor = el.get("text-anchor", "start")
        w = est_width(content, size)

        if anchor == "middle":
            left, right = x - w / 2, x + w / 2
        elif anchor == "end":
            left, right = x - w, x
        else:
            left, right = x, x + w

        if left < -1 or right > vb_w + 1:
            problems.append(f"越出画布: 「{content}」 x={x} 估算宽={w:.0f} 画布宽={vb_w:.0f}")

        # 找包含锚点的最小矩形
        best = None
        for (rx, ry, rw, rh) in rects:
            if rx <= x <= rx + rw and ry <= y <= ry + rh:
                area = rw * rh
                if best is None or area < best[0]:
                    best = (area, rx, ry, rw, rh)
        if best is None:
            continue
        _, rx, ry, rw, rh = best
        if rw < 20:  # 忽略小色块（图例）
            continue
        overflow = w - (rw - 8)
        if overflow > 0:
            problems.append(
                f"超出所在框 {overflow:.0f}px: 「{content}」 估算宽={w:.0f} 框宽={rw:.0f} (框{x:.0f},{y:.0f})"
            )
    return problems


def main() -> int:
    files = sorted(ASSETS.glob("*.svg"))
    if not files:
        print("没有找到 SVG，请先运行 make_diagrams.py")
        return 1
    total = 0
    for f in files:
        problems = check(f)
        if problems:
            print(f"\n{f.name}: {len(problems)} 处可能溢出")
            for p in problems:
                print("  -", p)
            total += len(problems)
        else:
            print(f"{f.name}: 文字排版检查通过")
    print(f"\n合计问题：{total}")
    return 0 if total == 0 else 2


if __name__ == "__main__":
    sys.exit(main())