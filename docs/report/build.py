"""把三份报告拼成 HTML，用无头 Edge 打成 PDF，回填目录页码并盖页码。

流程（每份文档两次打印）：
1. 先用空页码打印一遍 → 从 PDF 逐页取文字，定位每个标题落在第几页；
2. 页码写回目录再打印一遍 → 目录只在同一页内变化，正文页码不会漂移；
3. 盖页码（pypdf 叠加文字层，避免浏览器把文件路径印在页脚）+ 合并封面（不编号）；
4. 校验：页数、目录页码回查、关键字符串是否存在、有没有乱码。

运行：python build.py [--only req|design|full]
"""

from __future__ import annotations

import json
import re
import subprocess
import sys
import unicodedata
from pathlib import Path

from pypdf import PdfReader, PdfWriter

import content_design
import content_impl
import content_requirements
from pagetool import stamp_page_numbers
from reportlib import Doc, cover_html

ROOT = Path(__file__).resolve().parent
BUILD = ROOT / "build"
DIST = ROOT / "dist"
for d in (BUILD, DIST):
    d.mkdir(exist_ok=True)

EDGE_CANDIDATES = [
    Path(r"C:\Program Files (x86)\Microsoft\Edge\Application\msedge.exe"),
    Path(r"C:\Program Files\Microsoft\Edge\Application\msedge.exe"),
]
EDGE = next((p for p in EDGE_CANDIDATES if p.exists()), None)

PROJECT = "文本日程提取系统"
FOOT = "2026 年 12 月"

META_DEFAULT = {
    "学院": "＿＿＿＿＿＿＿＿",
    "专业班级": "＿＿＿＿＿＿＿＿",
    "学号": "＿＿＿＿＿＿＿＿",
    "姓名": "＿＿＿＿＿＿＿＿",
    "指导教师": "＿＿＿＿＿＿＿＿",
    "完成日期": FOOT,
}


def load_meta() -> dict:
    meta = dict(META_DEFAULT)
    path = ROOT / "meta.json"
    if path.exists():
        try:
            meta.update(json.loads(path.read_text(encoding="utf-8")))
        except json.JSONDecodeError as exc:
            print(f"meta.json 解析失败，改用占位：{exc}")
    return meta


def print_html(html: Path, pdf: Path) -> None:
    """用无头 Edge 打印；命令行方式比 CDP 稳，页脚另行叠加。"""
    if EDGE is None:
        raise SystemExit("找不到 msedge.exe")
    if pdf.exists():
        pdf.unlink()
    # 沙箱下默认的 Edge 配置目录（AppData）不可写，必须显式指定一个工作区内的目录，
    # 否则 Edge 会以 "Missing headless user data directory" 退出
    profile = BUILD / "edge-profile"
    profile.mkdir(exist_ok=True)
    cmd = [
        str(EDGE),
        "--headless=new",
        "--disable-gpu",
        "--no-pdf-header-footer",
        f"--user-data-dir={profile}",
        f"--print-to-pdf={pdf}",
        html.absolute().as_uri(),
    ]
    result = subprocess.run(cmd, capture_output=True, text=True, timeout=240)
    if not pdf.exists():
        sys.stderr.write(result.stdout[-800:] + result.stderr[-800:])
        raise SystemExit(f"打印失败：{html.name}")


def norm(text: str) -> str:
    """统一用于比对的文本：兼容字符（NFKC）归一 + 去掉所有空白。

    Microsoft YaHei 的部分字形会映射到康熙部首区（如 ⽬ 而不是 目），
    NFKC 归一后两者一致，目录页码定位才不会漏。
    """
    return re.sub(r"\s+", "", unicodedata.normalize("NFKC", text))


def resolve_pages(pdf_path: Path, doc: Doc, start_index: int = 1) -> tuple[dict[str, str], list[str]]:
    reader = PdfReader(str(pdf_path))
    pages = [norm(p.extract_text() or "") for p in reader.pages]
    numbers: dict[str, str] = {}
    missing: list[str] = []
    for _level, text, anchor in doc.headings:
        needle = norm(text)
        found = None
        for i in range(start_index, len(pages)):
            if needle and needle in pages[i]:
                found = i + 1
                break
        if found is None:
            missing.append(text)
        else:
            numbers[anchor] = str(found)
    return numbers, missing


def merge_cover(cover_pdf: Path, body_pdf: Path, final_pdf: Path, title: str) -> int:
    writer = PdfWriter()
    for page in PdfReader(str(cover_pdf)).pages:
        writer.add_page(page)
    for page in PdfReader(str(body_pdf)).pages:
        writer.add_page(page)
    writer.add_metadata(
        {
            "/Title": title,
            "/Subject": f"{PROJECT} · 实训报告",
            "/Author": load_meta().get("姓名", ""),
            "/Creator": "schedule-extract report builder",
        }
    )
    with final_pdf.open("wb") as fh:
        writer.write(fh)
    return len(PdfReader(str(final_pdf)).pages)


def verify(final_pdf: Path, doc: Doc, numbers: dict[str, str]) -> list[str]:
    """成品自检：页码回查、关键内容、乱码。"""
    problems: list[str] = []
    reader = PdfReader(str(final_pdf))
    pages = [norm(p.extract_text() or "") for p in reader.pages]
    full = "".join(pages)

    # 1) 目录页码回查（正文从第 2 页开始，因为第 1 页是封面）
    wrong = []
    for _level, text, anchor in doc.headings:
        expected = numbers.get(anchor)
        if not expected:
            continue
        idx = int(expected)  # 正文第 n 页 = PDF 第 n+1 页
        if idx < len(pages) and norm(text) in pages[idx]:
            continue
        wrong.append((text, expected))
    if wrong:
        problems.append(f"目录页码与正文不符 {len(wrong)} 处：{wrong[:3]}")

    # 2) 乱码 / 缺字
    for bad in ("\ufffd", "□", "?"):
        if bad == "?":
            continue
        if bad in full:
            problems.append(f"正文出现异常字符 {bad!r}")

    # 3) 关键内容抽查
    for token in ("【待确认】", "183"):
        if norm(token) not in full:
            problems.append(f"未找到关键内容：{token}")

    # 4) 页面尺寸
    sizes = {(round(float(p.mediabox.width)), round(float(p.mediabox.height))) for p in reader.pages}
    if not sizes <= {(595, 842), (842, 595)}:
        problems.append(f"页面尺寸异常：{sizes}")

    return problems


def build_document(key: str, title: str, subtitle: str, builder, badge: str) -> Path:
    print(f"\n=== {title} ===")
    doc = Doc(title)
    builder(doc)
    print(f"  标题数 {len(doc.headings)}；插图 {sum(1 for p in doc.parts if '<svg' in p)}")

    body_html = BUILD / f"{key}-body.html"
    pass1 = BUILD / f"{key}-pass1.pdf"
    body_raw = BUILD / f"{key}-body-raw.pdf"
    body_numbered = BUILD / f"{key}-body.pdf"
    cover_html_path = BUILD / f"{key}-cover.html"
    cover_pdf = BUILD / f"{key}-cover.pdf"
    final_pdf = DIST / f"{key}.pdf"

    # 第一遍：目录页码留空
    body_html.write_text(doc.html(), encoding="utf-8")
    print_html(body_html, pass1)
    numbers, missing = resolve_pages(pass1, doc)
    print(f"  第一遍 {len(PdfReader(str(pass1)).pages)} 页；目录定位 {len(numbers)}/{len(doc.headings)}")
    if missing:
        print(f"  ! 未定位的标题：{missing[:6]}")

    # 第二遍：写入真实页码
    body_html.write_text(doc.html(numbers), encoding="utf-8")
    cover_html_path.write_text(
        cover_html(
            title=title,
            subtitle=subtitle,
            meta=list(load_meta().items()),
            badge=badge,
            foot=f"{PROJECT} · 实训报告",
        ),
        encoding="utf-8",
    )
    print_html(body_html, body_raw)
    print_html(cover_html_path, cover_pdf)

    # 第二遍后页码复核（目录行数不变时不会漂移，但排版细节可能引起）
    numbers2, _ = resolve_pages(body_raw, doc)
    drift = {k: (numbers.get(k), numbers2.get(k)) for k in numbers2 if numbers.get(k) != numbers2.get(k)}
    if drift:
        print(f"  ! 目录页码漂移 {len(drift)} 处，按第二遍结果重排")
        body_html.write_text(doc.html(numbers2), encoding="utf-8")
        print_html(body_html, body_raw)
        numbers = numbers2

    body_pages = stamp_page_numbers(body_raw, body_numbered)
    total = merge_cover(cover_pdf, body_numbered, final_pdf, title)
    print(
        f"  完成：{final_pdf.name}  总 {total} 页（正文 {body_pages} 页，含横排插图页）"
        f"  {final_pdf.stat().st_size / 1024:.0f} KB"
    )

    for problem in verify(final_pdf, doc, numbers):
        print(f"  ! 自检：{problem}")
    return final_pdf


def build_req(doc: Doc) -> None:
    content_requirements.build(doc)


def build_design(doc: Doc) -> None:
    content_design.build(doc)


def build_full(doc: Doc) -> None:
    """完整版：分篇，章号在各篇内从 1 起。"""
    doc.part("第一篇　需求分析", "项目背景 · 用户与场景 · 功能需求 · 非功能需求 · 痛点分析 · 同类作品对比 · 需求清单")
    content_requirements.build(doc)

    doc.part("第二篇　系统设计", "总体架构 · 功能模块 · 核心业务流程 · 数据库设计 · 接口设计 · 界面原型 · 技术选型 · 大模型方案 · 安全设计")
    content_design.build(doc)

    doc.part("第三篇　系统实现", "代码组织 · 周次与时间处理 · 待确认机制 · 课表还原 · ICS · 隔离与鉴权 · 门禁 · 前端与安卓 · 缺陷记录")
    content_impl.build_impl(doc)

    doc.part("第四篇　系统测试", "测试策略 · 用例分布 · 关键用例 · 端到端验证 · 性能实测 · 风险")
    content_impl.build_test(doc)

    doc.part("第五篇　总结与展望", "完成情况 · 取舍复盘 · 不足 · 展望 · 小结")
    content_impl.build_summary(doc)

    content_impl.build_appendix(doc)


def main() -> int:
    only = None
    if "--only" in sys.argv:
        only = sys.argv[sys.argv.index("--only") + 1]

    targets = []
    if only in (None, "req"):
        targets.append(
            (
                "需求分析部分",
                "需求分析部分",
                "项目背景 · 用户与场景 · 功能需求 · 非功能需求 · 痛点分析 · 同类作品对比 · 需求清单",
                build_req,
                "实训报告 · 第一部分",
            )
        )
    if only in (None, "design"):
        targets.append(
            (
                "系统设计部分",
                "系统设计部分",
                "总体架构 · 功能模块 · 核心业务流程 · 数据库设计 · 界面原型 · 技术选型 · 大模型方案",
                build_design,
                "实训报告 · 第二部分",
            )
        )
    if only in (None, "full"):
        targets.append(
            (
                "实训报告-完整版",
                "实训报告",
                "需求分析 · 系统设计 · 系统实现 · 系统测试 · 总结与展望",
                build_full,
                "实训报告 · 完整版",
            )
        )

    built = [build_document(*t) for t in targets]
    print("\n输出：")
    for path in built:
        print(f"  {path}")
    return 0


if __name__ == "__main__":
    raise SystemExit(main())