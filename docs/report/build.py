"""把三份报告拼成 HTML →（外部打印）→ 盖页码、合并封面、自检。

为什么要分阶段：
这台机器上 Edge 只有在 PowerShell 的 Start-Process 下才会正常打印并退出；
从 Python 直接 subprocess 启动会挂住（不生成 PDF，也不退出）。
所以把「生成 HTML」和「打印」拆开，打印交给 print_plan.ps1。

三个阶段：
    plan1  ：生成正文 HTML（目录页码留空）+ build/plan1.json
    print1 ：外部打印 → build/<key>-pass1.pdf
    plan2  ：读 pass1 定位每个标题的页码，重写正文 HTML + 封面 HTML + build/plan2.json
    print2 ：外部打印 → build/<key>-body-raw.pdf、build/<key>-cover.pdf
    finish ：盖页码、合并封面、写 dist/<key>.pdf 并自检

用法：
    python build.py --stage plan1 [--only req|design|full]
    python build.py --stage plan2
    python build.py --stage finish
    （或直接跑 make_reports.ps1 一次做完）
"""

from __future__ import annotations

import json
import re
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

# 三份报告的元信息（key → 目录名, 标题, 副标题, 构建函数名, 封面角标）
TARGETS = {
    "req": (
        "需求分析部分",
        "需求分析部分",
        "项目背景 · 用户与场景 · 功能需求 · 非功能需求 · 痛点分析 · 同类作品对比 · 需求清单",
        "build_req",
        "实训报告 · 第一部分",
    ),
    "design": (
        "系统设计部分",
        "系统设计部分",
        "总体架构 · 功能模块 · 核心业务流程 · 数据库设计 · 界面原型 · 技术选型 · 大模型方案",
        "build_design",
        "实训报告 · 第二部分",
    ),
    "full": (
        "实训报告-完整版",
        "实训报告",
        "需求分析 · 系统设计 · 系统实现 · 系统测试 · 总结与展望",
        "build_full",
        "实训报告 · 完整版",
    ),
}


# 交付文件名（dist 目录下）
OUT_NAMES = {
    "req": "实训报告-1-需求分析",
    "design": "实训报告-2-系统设计",
    "full": "实训报告-3-完整版",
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


# ---------------------------------------------------------------------- #
# 内容构建
# ---------------------------------------------------------------------- #
def build_req(doc: Doc) -> None:
    content_requirements.build(doc)


def build_design(doc: Doc) -> None:
    content_design.build(doc)


def build_full(doc: Doc) -> None:
    doc.part("第一篇　需求分析", "项目背景 · 用户与场景 · 功能需求 · 非功能需求 · 痛点分析 · 同类作品对比 · 需求清单")
    content_requirements.build(doc)

    doc.part(
        "第二篇　系统设计",
        "总体架构 · 功能模块 · 核心业务流程 · 数据库设计 · 接口设计 · 界面原型 · 技术选型 · 大模型方案 · 安全设计",
    )
    content_design.build(doc)

    doc.part(
        "第三篇　系统实现",
        "代码组织 · 周次与时间处理 · 待确认机制 · 课表还原 · ICS · 隔离与鉴权 · 门禁 · 前端与安卓 · 缺陷记录",
    )
    content_impl.build_impl(doc)

    doc.part("第四篇　系统测试", "测试策略 · 用例分布 · 关键用例 · 端到端验证 · 性能实测 · 风险")
    content_impl.build_test(doc)

    doc.part("第五篇　总结与展望", "完成情况 · 取舍复盘 · 不足 · 展望 · 小结")
    content_impl.build_summary(doc)

    content_impl.build_appendix(doc)


def make_doc(key: str) -> Doc:
    _name, title, _sub, builder_name, _badge = TARGETS[key]
    doc = Doc(title)
    globals()[builder_name](doc)
    return doc


def selected_keys(only: str | None) -> list[str]:
    if only and only in TARGETS:
        return [only]
    return list(TARGETS)


# ---------------------------------------------------------------------- #
# 页码定位
# ---------------------------------------------------------------------- #
def norm(text: str) -> str:
    """比对用归一：兼容字符（NFKC）+ 去空白。

    Microsoft YaHei 的部分字形会映射到康熙部首区（⽬ 而不是 目），
    NFKC 归一后两者一致，目录页码才不会漏。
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


# ---------------------------------------------------------------------- #
# 三个阶段
# ---------------------------------------------------------------------- #
def stage_plan1(only: str | None) -> None:
    jobs = []
    for key in selected_keys(only):
        doc = make_doc(key)
        body = BUILD / f"{key}-body.html"
        body.write_text(doc.html(), encoding="utf-8")
        print(f"{key}: 标题 {len(doc.headings)} 个，插图 {sum(1 for p in doc.parts if '<svg' in p)} 张")
        jobs.append({"html": str(body), "pdf": str(BUILD / f"{key}-pass1.pdf")})
    (BUILD / "plan1.json").write_text(json.dumps(jobs, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"plan1 就绪：{len(jobs)} 份待打印")


def stage_plan2() -> None:
    jobs = []
    for key in TARGETS:
        pass1 = BUILD / f"{key}-pass1.pdf"
        if not pass1.exists():
            print(f"! {key} 缺少 pass1.pdf，跳过")
            continue
        doc = make_doc(key)
        numbers, missing = resolve_pages(pass1, doc)
        total = len(PdfReader(str(pass1)).pages)
        print(f"{key}: pass1 {total} 页，目录定位 {len(numbers)}/{len(doc.headings)}")
        if missing:
            print(f"  ! 未定位：{missing[:5]}")

        body = BUILD / f"{key}-body.html"
        body.write_text(doc.html(numbers), encoding="utf-8")

        cover = BUILD / f"{key}-cover.html"
        cover.write_text(
            cover_html(
                title=TARGETS[key][1],
                subtitle=TARGETS[key][2],
                meta=list(load_meta().items()),
                badge=TARGETS[key][4],
                foot=f"{PROJECT} · 实训报告",
            ),
            encoding="utf-8",
        )
        jobs.append({"html": str(body), "pdf": str(BUILD / f"{key}-body-raw.pdf")})
        jobs.append({"html": str(cover), "pdf": str(BUILD / f"{key}-cover.pdf")})
    (BUILD / "plan2.json").write_text(json.dumps(jobs, ensure_ascii=False, indent=2), encoding="utf-8")
    print(f"plan2 就绪：{len(jobs)} 份待打印")


def verify(final_pdf: Path, doc: Doc, numbers: dict[str, str]) -> list[str]:
    problems: list[str] = []
    reader = PdfReader(str(final_pdf))
    pages = [norm(p.extract_text() or "") for p in reader.pages]
    full = "".join(pages)

    wrong = []
    for _level, text, anchor in doc.headings:
        expected = numbers.get(anchor)
        if not expected:
            continue
        idx = int(expected)  # 正文第 n 页 = PDF 第 n+1 页（第 1 页是封面）
        if idx < len(pages) and norm(text) in pages[idx]:
            continue
        wrong.append((text, expected))
    if wrong:
        problems.append(f"目录页码与正文不符 {len(wrong)} 处：{wrong[:3]}")

    if "\ufffd" in full:
        problems.append("正文出现替换字符（字体缺字）")

    for token in ("【待确认】", "183"):
        if norm(token) not in full:
            problems.append(f"未找到关键内容：{token}")

    sizes = {(round(float(p.mediabox.width)), round(float(p.mediabox.height))) for p in reader.pages}
    if not sizes <= {(595, 842), (842, 595)}:
        problems.append(f"页面尺寸异常：{sizes}")

    return problems


def stage_finish() -> int:
    exit_code = 0
    for key in TARGETS:
        raw = BUILD / f"{key}-body-raw.pdf"
        cover = BUILD / f"{key}-cover.pdf"
        if not (raw.exists() and cover.exists()):
            print(f"! {key} 缺少打印结果，跳过")
            exit_code = 1
            continue

        doc = make_doc(key)
        numbers, _missing = resolve_pages(BUILD / f"{key}-pass1.pdf", doc)

        numbered = BUILD / f"{key}-body.pdf"
        body_pages = stamp_page_numbers(raw, numbered)

        final = DIST / f"{OUT_NAMES[key]}.pdf"
        writer = PdfWriter()
        for page in PdfReader(str(cover)).pages:
            writer.add_page(page)
        for page in PdfReader(str(numbered)).pages:
            writer.add_page(page)
        writer.add_metadata(
            {
                "/Title": TARGETS[key][1],
                "/Subject": f"{PROJECT} · 实训报告",
                "/Author": load_meta().get("姓名", ""),
                "/Creator": "schedule-extract report builder",
            }
        )
        with final.open("wb") as fh:
            writer.write(fh)

        total = len(PdfReader(str(final)).pages)
        print(f"{key}: 正文 {body_pages} 页 → 成品 {total} 页  {final.stat().st_size / 1024:.0f} KB")

        problems = verify(final, doc, numbers)
        for problem in problems:
            print(f"  ! 自检：{problem}")
            exit_code = 1
        if not problems:
            print("  自检通过（目录页码、字体、关键内容、页面尺寸）")
    return exit_code


def main() -> int:
    if "--stage" not in sys.argv:
        print(__doc__)
        return 2
    stage = sys.argv[sys.argv.index("--stage") + 1]
    only = sys.argv[sys.argv.index("--only") + 1] if "--only" in sys.argv else None

    if stage == "plan1":
        stage_plan1(only)
        return 0
    if stage == "plan2":
        stage_plan2()
        return 0
    if stage == "finish":
        return stage_finish()
    print(f"未知阶段：{stage}")
    return 2


if __name__ == "__main__":
    raise SystemExit(main())