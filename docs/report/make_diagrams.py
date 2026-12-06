"""生成实训报告用的插图（纯手写 SVG，不依赖 graphviz / matplotlib）。

为什么要手写 SVG：
* 报告要交给打印或转 PDF，SVG 是矢量，放大不糊；
* 中文字体由浏览器渲染，不会出现 matplotlib 的中文字体缺失问题；
* 每个框的坐标都能算，改布局不用重画。

运行：python make_diagrams.py  →  assets/*.svg
"""

from __future__ import annotations

import os
from pathlib import Path

ROOT = Path(__file__).resolve().parent
ASSETS = ROOT / "assets"
ASSETS.mkdir(exist_ok=True)

# 统一配色（与报告正文一致：蓝灰为主，强调色少量）
C_INK = "#1f2937"
C_MUTED = "#64748b"
C_LINE = "#cbd5e1"
C_BLUE = "#3b6cf6"
C_BLUE_BG = "#eef3ff"
C_BLUE_BORDER = "#c9d8ff"
C_GREEN = "#0f766e"
C_GREEN_BG = "#ecfdf5"
C_AMBER = "#b45309"
C_AMBER_BG = "#fffbeb"
C_PURPLE = "#6d28d9"
C_PURPLE_BG = "#f5f3ff"
C_GRAY_BG = "#f8fafc"
FONT = "Microsoft YaHei, PingFang SC, Source Han Sans SC, sans-serif"


class SVG:
    def __init__(self, width: int, height: int):
        self.width = width
        self.height = height
        self.parts: list[str] = []

    # ---------------- 基础图元 ----------------
    def rect(self, x, y, w, h, fill="#ffffff", stroke=C_LINE, rx=8, width=1.2, dash=None):
        d = f' stroke-dasharray="{dash}"' if dash else ""
        self.parts.append(
            f'<rect x="{x}" y="{y}" width="{w}" height="{h}" rx="{rx}" fill="{fill}" '
            f'stroke="{stroke}" stroke-width="{width}"{d}/>'
        )

    def text(self, x, y, s, size=13, fill=C_INK, anchor="middle", weight="normal", family=FONT):
        s = (
            s.replace("&", "&amp;")
            .replace("<", "&lt;")
            .replace(">", "&gt;")
        )
        self.parts.append(
            f'<text x="{x}" y="{y}" font-family="{family}" font-size="{size}" fill="{fill}" '
            f'text-anchor="{anchor}" font-weight="{weight}">{s}</text>'
        )

    def lines(self, x, y, texts, size=13, fill=C_INK, anchor="middle", weight="normal", lh=None):
        lh = lh or size + 7
        for i, t in enumerate(texts):
            self.text(x, y + i * lh, t, size, fill, anchor, weight)

    def line(self, x1, y1, x2, y2, stroke=C_LINE, width=1.2, dash=None):
        d = f' stroke-dasharray="{dash}"' if dash else ""
        self.parts.append(
            f'<line x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}" stroke="{stroke}" stroke-width="{width}"{d}/>'
        )

    def arrow(self, x1, y1, x2, y2, stroke=C_MUTED, width=1.4, dash=None, both=False):
        d = f' stroke-dasharray="{dash}"' if dash else ""
        start = ' marker-start="url(#arrowStart)"' if both else ""
        self.parts.append(
            f'<line x1="{x1}" y1="{y1}" x2="{x2}" y2="{y2}" stroke="{stroke}" stroke-width="{width}"'
            f'{d} marker-end="url(#arrow)"{start}/>'
        )

    def path_arrow(self, d, stroke=C_MUTED, width=1.4, dash=None):
        dash_attr = f' stroke-dasharray="{dash}"' if dash else ""
        self.parts.append(
            f'<path d="{d}" fill="none" stroke="{stroke}" stroke-width="{width}"'
            f'{dash_attr} marker-end="url(#arrow)"/>'
        )

    def diamond(self, cx, cy, w, h, texts, fill=C_AMBER_BG, stroke="#fcd34d", size=12):
        pts = f"{cx},{cy - h / 2} {cx + w / 2},{cy} {cx},{cy + h / 2} {cx - w / 2},{cy}"
        self.parts.append(f'<polygon points="{pts}" fill="{fill}" stroke="{stroke}" stroke-width="1.2"/>')
        self.lines(cx, cy - (len(texts) - 1) * 6 + 4, texts, size, C_INK)

    def pill(self, x, y, w, h, s, fill=C_BLUE_BG, stroke=C_BLUE_BORDER, size=12, color=C_INK):
        self.rect(x, y, w, h, fill, stroke, rx=h / 2)
        self.text(x + w / 2, y + h / 2 + 4, s, size, color)

    def box(self, x, y, w, h, title, subs=(), fill="#ffffff", stroke=C_LINE, tsize=13, ssize=11.5):
        self.rect(x, y, w, h, fill, stroke)
        if subs:
            total = tsize + 7 + len(subs) * (ssize + 5)
            top = y + h / 2 - total / 2 + tsize
            self.text(x + w / 2, top, title, tsize, C_INK, weight="600")
            for i, s in enumerate(subs):
                self.text(x + w / 2, top + 17 + i * (ssize + 5), s, ssize, C_MUTED)
        else:
            self.text(x + w / 2, y + h / 2 + tsize * 0.35, title, tsize, C_INK, weight="600")

    def band(self, x, y, w, h, title, fill=C_GRAY_BG, stroke="#e2e8f0"):
        self.rect(x, y, w, h, fill, stroke, rx=10)
        self.text(x + 14, y + 22, title, 12.5, C_MUTED, anchor="start", weight="600")

    def legend(self, x, y, items):
        """items: [(颜色, 文案)]"""
        cx = x
        for color, label in items:
            self.rect(cx, y - 9, 13, 13, color, C_LINE, rx=3)
            self.text(cx + 19, y + 2, label, 11, C_MUTED, anchor="start")
            cx += 30 + len(label) * 11

    def render(self) -> str:
        return f"""<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 {self.width} {self.height}" width="{self.width}" height="{self.height}">
  <defs>
    <marker id="arrow" viewBox="0 0 10 10" refX="9" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
      <path d="M 0 0 L 10 5 L 0 10 z" fill="{C_MUTED}"/>
    </marker>
    <marker id="arrowStart" viewBox="0 0 10 10" refX="1" refY="5" markerWidth="7" markerHeight="7" orient="auto-start-reverse">
      <path d="M 10 0 L 0 5 L 10 10 z" fill="{C_MUTED}"/>
    </marker>
  </defs>
  <rect width="{self.width}" height="{self.height}" fill="#ffffff"/>
{chr(10).join(self.parts)}
</svg>"""

    def save(self, name: str) -> None:
        path = ASSETS / name
        path.write_text(self.render(), encoding="utf-8")
        print(f"  {name}")


# ====================================================================== #
# 1. 总体架构图
# ====================================================================== #
def build_architecture() -> None:
    s = SVG(980, 700)

    # 客户端层
    s.band(30, 20, 920, 104, "客户端层")
    s.box(60, 46, 240, 62, "网页端", ["Vue 3 + FullCalendar 6", "月历 / 课表 / 粘贴提取"], fill=C_BLUE_BG, stroke=C_BLUE_BORDER)
    s.box(370, 46, 240, 62, "安卓 App", ["Flutter 3.5 + 本地通知", "离线查看 / 系统提醒"], fill=C_BLUE_BG, stroke=C_BLUE_BORDER)
    s.box(680, 46, 240, 62, "浏览器 / 手机浏览器", ["免安装，扫码即用", "访问密码门禁"], fill=C_BLUE_BG, stroke=C_BLUE_BORDER)

    # 接入层
    s.band(30, 140, 920, 86, "接入层（可选，公网演示用）")
    s.box(60, 166, 250, 48, "Cloudflare 临时隧道", ["trycloudflare.com 反代"], fill=C_AMBER_BG, stroke="#fcd34d")
    s.box(380, 166, 230, 48, "访问密码门禁", ["GATE_PASSWORD", "cookie + 失败锁定"], fill=C_AMBER_BG, stroke="#fcd34d")
    s.box(680, 166, 240, 48, "CORS / 静态资源", ["托管 web/dist"], fill=C_AMBER_BG, stroke="#fcd34d")

    # 应用层
    s.band(30, 242, 920, 96, "应用层（FastAPI 路由）")
    for i, (t, sub) in enumerate(
        [
            ("提取", "extract"),
            ("日程", "schedules"),
            ("课表", "timetable"),
            ("设置", "settings"),
            ("导出", "export"),
            ("账号 / 权限", "auth · admin"),
        ]
    ):
        s.box(48 + i * 152, 268, 138, 56, t, [f"/api/{sub}"], tsize=12.5, ssize=10.5)

    # 领域服务层
    s.band(30, 354, 920, 130, "领域服务层")
    services = [
        ("抽取编排", ["extractor.py", "LLM ⇄ 规则"]),
        ("规则引擎", ["heuristics.py", "时间/地点/类型"]),
        ("大模型客户端", ["llm.py", "JSON 模式 + 修复"]),
        ("课表还原", ["timetable.py", "坐标 → 网格"]),
        ("周次/时间", ["weeks · timeparse", "第N周 → 日期"]),
        ("ICS / 鉴权", ["ics · auth", "RFC5545 · RBAC"]),
    ]
    for i, (t, subs) in enumerate(services):
        s.box(44 + i * 152, 382, 142, 74, t, subs, tsize=12.5, ssize=10.5, fill=C_GREEN_BG, stroke="#a7f3d0")

    # 数据层
    s.band(30, 500, 920, 92, "数据层")
    s.box(60, 526, 250, 52, "SQLite（WAL）", ["schedules · users", "auth_sessions · app_settings"], fill=C_PURPLE_BG, stroke="#ddd6fe")
    s.box(380, 526, 230, 52, "文件解析", ["txt / docx / PDF", "内存中处理，不落盘"], fill=C_PURPLE_BG, stroke="#ddd6fe")
    s.box(680, 526, 240, 52, "浏览器本地存储", ["空间码 · 登录令牌"], fill=C_PURPLE_BG, stroke="#ddd6fe")

    # 层间箭头
    for y1, y2 in [(124, 140), (226, 242), (338, 354), (484, 500)]:
        s.arrow(490, y1, 490, y2 - 2, C_MUTED)

    # 右侧交互说明
    s.text(490, 630, "请求方向：客户端 → 接入层（可选）→ 应用层 → 领域服务 → 数据层；响应原路返回，错误统一为 {detail, errors}", 11.5, C_MUTED)
    s.text(490, 654, "身份两层：登录账号（Bearer 令牌，带角色）/ 匿名空间码（X-Owner-Key）；登录后数据范围以账号为准", 11.5, C_MUTED)
    s.text(490, 678, "智能层可选：配置 LLM_API_KEY 走大模型抽取，未配置时自动降级为规则引擎，两者输出同一套 JSON 契约", 11.5, C_MUTED)
    s.save("architecture.svg")


# ====================================================================== #
# 2. 功能模块图
# ====================================================================== #
def build_modules() -> None:
    s = SVG(980, 660)
    s.rect(300, 16, 380, 54, C_BLUE_BG, C_BLUE_BORDER, rx=12)
    s.text(490, 38, "文本日程提取系统", 16, C_INK, weight="700")
    s.text(490, 58, "6 个一级模块 · 29 个 REST 接口", 11.5, C_MUTED)

    groups = [
        ("智能提取", C_GREEN_BG, "#a7f3d0", [
            "粘贴文本提取",
            "txt / docx 上传",
            "可复制 PDF 提取",
            "课表 PDF 识别",
            "规则引擎降级",
        ]),
        ("日程管理", C_BLUE_BG, C_BLUE_BORDER, [
            "增 / 删 / 改 / 查",
            "日历月·周·列表视图",
            "课表视图（周次网格）",
            "批量新建 / 批量删除",
            "提醒时间计算",
        ]),
        ("导出与同步", C_AMBER_BG, "#fcd34d", [
            "ICS 导出（RFC5545）",
            "订阅导入谷歌/苹果",
            "JSON Schema 校验",
        ]),
        ("账号与权限", C_PURPLE_BG, "#ddd6fe", [
            "登录 / 注销 / 身份",
            "管理员账号管理",
            "角色校验（401/403）",
            "空间码数据隔离",
        ]),
        ("设置与配置", C_GRAY_BG, "#e2e8f0", [
            "第 1 周起始日期",
            "节次时间对照表",
            "大模型开关与参数",
        ]),
        ("分享与门禁", C_GRAY_BG, "#e2e8f0", [
            "访问密码门禁",
            "Cloudflare 隧道",
            "浏览器通知 / App 通知",
        ]),
    ]

    for i, (name, fill, stroke, items) in enumerate(groups):
        col = i % 3
        row = i // 3
        x = 40 + col * 306
        y = 110 + row * 250
        s.rect(x, y, 280, 210, fill, stroke, rx=10)
        s.text(x + 140, y + 26, name, 14, C_INK, weight="700")
        s.line(x + 16, y + 36, x + 264, y + 36, stroke, 1)
        for j, item in enumerate(items):
            s.rect(x + 16, y + 50 + j * 30, 248, 24, "#ffffff", stroke, rx=6)
            s.text(x + 30, y + 66 + j * 30, "· " + item, 11.5, C_INK, anchor="start")
        s.arrow(x + 140, 70, x + 140, y - 3, C_MUTED, 1.2)

    s.save("modules.svg")


# ====================================================================== #
# 3. 主流程：文本 → 日程
# ====================================================================== #
def build_flow_extract() -> None:
    s = SVG(940, 780)
    cx = 300

    def step(y, text, subs=(), fill="#ffffff", stroke=C_LINE, h=52, w=300):
        s.box(cx - w / 2, y, w, h, text, subs, fill=fill, stroke=stroke, tsize=13, ssize=11)
        return y + h

    def terminal(y, text, w=200):
        s.rect(cx - w / 2, y, w, 34, C_BLUE_BG, C_BLUE, rx=17)
        s.text(cx, y + 22, text, 12.5, C_INK, weight="600")
        return y + 34

    y = terminal(14, "开始：用户粘贴文本 / 上传文件")
    s.arrow(cx, y, cx, y + 26, C_MUTED)
    y = step(y + 26, "读取并规范化文本", ["编码探测 · 去 BOM · 合并软换行 · 截断"])

    s.arrow(cx, y, cx, y + 30, C_MUTED)
    s.diamond(cx, y + 72, 300, 84, ["是否配置了大模型？", "（LLM_API_KEY 非空）"])
    # 否 → 规则引擎（右侧）
    s.path_arrow(f"M {cx + 150} {y + 72} L 700 {y + 72} L 700 {y + 150}", C_MUTED)
    s.text(634, y + 62, "否", 11.5, C_MUTED)
    s.box(560, y + 150, 280, 56, "规则引擎抽取", ["正则 + 词典 + 时间归一"], fill=C_GREEN_BG, stroke="#a7f3d0")
    # 是 → LLM（下方）
    s.arrow(cx, y + 114, cx, y + 150, C_MUTED)
    s.text(cx + 12, y + 136, "是", 11.5, C_MUTED, anchor="start")
    s.box(cx - 160, y + 150, 320, 56, "大模型结构化抽取", ["system+user 提示 · JSON 模式 · 失败重试"], fill=C_PURPLE_BG, stroke="#ddd6fe")

    y2 = y + 150 + 56
    s.path_arrow(f"M 700 {y2} L 700 {y2 + 34} L {cx + 30} {y2 + 34}", C_MUTED)
    s.arrow(cx, y2, cx, y2 + 34, C_MUTED)
    y = step(y2 + 34, "解析 JSON 并逐条校验", ["修复常见问题：代码围栏 / 尾逗号 / 单引号"], h=52)

    s.arrow(cx, y, cx, y + 30, C_MUTED)
    s.diamond(cx, y + 72, 320, 84, ["必填字段是否齐全？", "课程名 / 周次 / 星期 / 时间 / 教室 / 老师"])
    # 缺失 → 待确认
    s.path_arrow(f"M {cx - 160} {y + 72} L 120 {y + 72} L 120 {y + 150}", C_MUTED)
    s.text(150, y + 62, "否", 11.5, C_MUTED, anchor="start")
    s.box(20, y + 150, 200, 56, "标记【待确认】", ["不猜、不补默认值，字段留空"], fill=C_AMBER_BG, stroke="#fcd34d")
    s.path_arrow(f"M 120 {y + 206} L 120 {y + 260} L {cx - 40} {y + 260}", C_MUTED)

    s.arrow(cx, y + 114, cx, y + 150, C_MUTED)
    s.text(cx + 12, y + 136, "是", 11.5, C_MUTED, anchor="start")
    s.box(cx - 150, y + 150, 300, 56, "生成预览结果", ["标题 / 类型 / 起止时间 / 地点 / 提醒"], fill=C_BLUE_BG, stroke=C_BLUE_BORDER)

    y3 = y + 206
    s.arrow(cx, y3, cx, y3 + 30, C_MUTED)
    y = step(y3 + 30, "用户在表格中核对、勾选", ["可改字段；未勾选的不入库"])

    s.arrow(cx, y, cx, y + 30, C_MUTED)
    s.diamond(cx, y + 72, 300, 76, ["是否勾选了日程？"])
    s.path_arrow(f"M {cx - 150} {y + 72} L 140 {y + 72} L 140 {y + 130}", C_MUTED)
    s.text(160, y + 62, "否", 11.5, C_MUTED, anchor="start")
    s.text(140, y + 150, "直接结束（不入库）", 11.5, C_MUTED)

    s.arrow(cx, y + 110, cx, y + 150, C_MUTED)
    s.text(cx + 12, y + 132, "是", 11.5, C_MUTED, anchor="start")
    y = step(y + 150, "批量写入数据库", ["事务提交 · 记录来源片段 / 提取方式"])

    s.arrow(cx, y, cx, y + 30, C_MUTED)
    y = step(y + 30, "刷新日历 / 课表，注册提醒", ["前端按 remind_at 轮询，App 走系统通知"])

    s.arrow(cx, y, cx, y + 26, C_MUTED)
    terminal(y + 26, "结束")
    s.save("flow_extract.svg")


# ====================================================================== #
# 4. 课表 PDF 导入流程
# ====================================================================== #
def build_flow_timetable() -> None:
    s = SVG(940, 640)
    cx = 300

    def step(y, text, subs=(), fill="#ffffff", stroke=C_LINE, h=54, w=320):
        s.box(cx - w / 2, y, w, h, text, subs, fill=fill, stroke=stroke, tsize=13, ssize=11)
        return y + h

    s.rect(cx - 110, 16, 220, 34, C_BLUE_BG, C_BLUE, rx=17)
    s.text(cx, 38, "上传教务课表 PDF", 12.5, C_INK, weight="600")
    y = 50
    s.arrow(cx, y, cx, y + 28, C_MUTED)
    y = step(y + 28, "提取页面文字与坐标", ["pypdf 逐页取 words/characters"])
    s.arrow(cx, y, cx, y + 28, C_MUTED)
    y = step(y + 28, "按 X/Y 聚类还原表格", ["列 → 星期，行 → 节次", "容差处理错行 / 跨行"])

    s.arrow(cx, y, cx, y + 28, C_MUTED)
    y = step(y + 28, "输出待核对的表格", ["每格可能多门课，逐格展开"], fill=C_BLUE_BG, stroke=C_BLUE_BORDER)

    # 分支：用户核对
    s.arrow(cx, y, cx, y + 28, C_MUTED)
    y = step(y + 28, "用户在课表视图中核对、勾选", ["可改课程名 / 教师 / 教室"])

    # 左右两条：周次与节次
    s.arrow(cx - 80, y, cx - 80, y + 30, C_MUTED)
    s.box(40, y + 30, 260, 62, "周次文本 → 周次集合", ["1-16周 / 1,3,5周 / 2-16双周", "不含日期"], fill=C_GREEN_BG, stroke="#a7f3d0", tsize=12.5, ssize=10.5)
    s.arrow(cx + 80, y, cx + 80, y + 30, C_MUTED)
    s.box(380, y + 30, 260, 62, "节次序号 → 起止时刻", ["依赖「节次时间对照」配置", "未配置则标【待确认】"], fill=C_GREEN_BG, stroke="#a7f3d0", tsize=12.5, ssize=10.5)

    s.path_arrow(f"M 170 {y + 92} L 170 {y + 116} L {cx} {y + 116}", C_MUTED)
    s.path_arrow(f"M 510 {y + 92} L 510 {y + 116} L {cx} {y + 116}", C_MUTED)
    s.arrow(cx, y + 116, cx, y + 146, C_MUTED)
    y = step(y + 146, "逐周展开为多条日程", ["第 N 周日期 = 第 1 周起始日 + (N-1)×7 + (星期-1)"], h=62, fill=C_PURPLE_BG, stroke="#ddd6fe")

    s.arrow(cx, y, cx, y + 28, C_MUTED)
    y = step(y + 28, "与已有日程去重", ["同标题 + 同开始时间视为重复"], h=50)
    s.arrow(cx, y, cx, y + 26, C_MUTED)
    s.rect(cx - 110, y + 26, 220, 34, C_BLUE_BG, C_BLUE, rx=17)
    s.text(cx, y + 48, "批量入库 → 课表视图", 12.5, C_INK, weight="600")
    s.save("flow_timetable.svg")


# ====================================================================== #
# 5. 数据库 ER 图
# ====================================================================== #
def build_er() -> None:
    s = SVG(980, 620)

    def entity(x, y, w, name, rows, key_rows=(), color=C_BLUE_BG, border=C_BLUE_BORDER):
        head = 30
        h = head + len(rows) * 20 + 10
        s.rect(x, y, w, h, "#ffffff", border, rx=8)
        s.rect(x, y, w, head, color, border, rx=8)
        s.rect(x, y + head - 8, w, 8, color, color, rx=0)
        s.text(x + w / 2, y + 20, name, 13, C_INK, weight="700")
        for i, r in enumerate(rows):
            ty = y + head + 16 + i * 20
            bold = "600" if r in key_rows else "normal"
            s.text(x + 12, ty, r, 10.5, C_INK if r in key_rows else C_MUTED, anchor="start", weight=bold)
        return h

    # schedules 主体
    h1 = entity(
        60, 60, 300, "schedules（日程）",
        [
            "PK  id            INTEGER",
            "FK* owner_key     VARCHAR(64)",
            "    title         VARCHAR(200)",
            "    type          VARCHAR(20)",
            "    start_time    DATETIME",
            "    end_time      DATETIME",
            "    location      VARCHAR(200)",
            "    notes         TEXT",
            "    remind_enabled BOOLEAN",
            "    remind_minutes INTEGER",
            "    source_snippet TEXT",
            "    source_filename VARCHAR(255)",
            "    extracted_by  VARCHAR(20)",
            "    created_at / updated_at",
        ],
        key_rows=("PK  id            INTEGER", "FK* owner_key     VARCHAR(64)"),
    )

    h2 = entity(
        640, 60, 280, "users（账号）",
        [
            "PK  id            INTEGER",
            "UQ  username      VARCHAR(64)",
            "    password_hash VARCHAR(255)",
            "    role          VARCHAR(16)",
            "    disabled      BOOLEAN",
            "UQ  owner_key     VARCHAR(64)",
            "    failed_attempts INTEGER",
            "    locked_until  DATETIME",
            "    last_login_at DATETIME",
            "    created_at    DATETIME",
        ],
        key_rows=("PK  id            INTEGER", "UQ  username      VARCHAR(64)"),
        color=C_PURPLE_BG, border="#ddd6fe",
    )

    h3 = entity(
        640, 330, 280, "auth_sessions（会话）",
        [
            "PK  id          INTEGER",
            "FK  user_id     INTEGER → users.id",
            "UQ  token_hash  VARCHAR(64)",
            "IX  expires_at  DATETIME",
            "    created_at  DATETIME",
        ],
        key_rows=("PK  id          INTEGER", "FK  user_id     INTEGER → users.id"),
        color=C_GREEN_BG, border="#a7f3d0",
    )

    h4 = entity(
        60, 470, 300, "app_settings（配置）",
        [
            "PK  owner_key  VARCHAR(64)",
            "PK  key        VARCHAR(64)",
            "    value      TEXT",
            "    updated_at DATETIME",
        ],
        key_rows=("PK  owner_key  VARCHAR(64)", "PK  key        VARCHAR(64)"),
        color=C_AMBER_BG, border="#fcd34d",
    )

    # 关系连线
    s.path_arrow("M 360 100 L 500 100 L 500 240 L 640 240", C_MUTED, 1.5)
    s.text(500, 92, "owner_key 1 : N", 11, C_MUTED)
    s.text(500, 258, "账号自带空间码；匿名用户直接用浏览器生成的码", 10.5, C_MUTED, anchor="start")

    s.line(640 + 140, 300, 640 + 140, 330 - 6, C_LINE, 1.4)
    s.arrow(780, 300, 780, 330 - 8, C_MUTED, 1.4)
    s.text(796, 322, "1 : N（登录会话）", 11, C_MUTED, anchor="start")

    s.path_arrow("M 360 520 L 500 520 L 500 460 L 640 460", C_MUTED, 1.3, dash="4 3")
    s.text(500, 512, "同一 owner_key 也用于配置", 10.5, C_MUTED)

    s.legend(60, 600, [(C_BLUE_BG, "业务数据"), (C_PURPLE_BG, "鉴权"), (C_GREEN_BG, "会话"), (C_AMBER_BG, "配置")])
    s.text(560, 600, "PK 主键 · UQ 唯一 · IX 索引 · FK 外键 · FK* 逻辑外键（无约束，按值关联）", 10.5, C_MUTED, anchor="start")
    s.save("er.svg")


# ====================================================================== #
# 6. 登录 / 鉴权 / 数据范围 时序图
# ====================================================================== #
def build_auth_sequence() -> None:
    s = SVG(980, 560)
    actors = [("浏览器 / App", 90), ("FastAPI 路由", 330), ("依赖层 deps", 570), ("SQLite", 830)]
    for name, x in actors:
        s.rect(x - 70, 20, 140, 34, C_BLUE_BG, C_BLUE_BORDER, rx=8)
        s.text(x, 42, name, 12, C_INK, weight="600")
        s.line(x, 54, x, 520, C_LINE, 1.2, dash="5 4")

    def msg(y, x1, x2, label, dashed=False, color=C_MUTED):
        s.arrow(x1, y, x2, y, color, 1.3, dash="5 4" if dashed else None)
        mid = (x1 + x2) / 2
        s.text(mid, y - 7, label, 11, C_INK)

    msg(92, 90, 330, "POST /api/auth/login {username, password}")
    msg(122, 330, 570, "authenticate(db, ...)")
    msg(152, 570, 830, "查 users · 校验 PBKDF2 · 计数失败")
    msg(182, 830, 330, "user / PermissionError")
    msg(212, 330, 830, "写 auth_sessions（token_hash）")
    msg(242, 330, 90, "200 {token, expires_at, user}")
    s.text(210, 268, "此后每个请求：Authorization: Bearer <token>", 11, C_BLUE, anchor="start", weight="600")

    msg(300, 90, 570, "GET /api/schedules + Bearer 令牌")
    msg(330, 570, 830, "token_hash = sha256(token)，查会话与过期")
    msg(360, 830, 570, "user 或 None")
    s.rect(400, 390, 320, 66, C_AMBER_BG, "#fcd34d", rx=8)
    s.text(560, 412, "判定（deps 内完成，路由不再判断）", 11.5, C_INK, weight="600")
    s.text(560, 432, "无令牌/无效 → 401；角色不足 → 403", 11)
    s.text(560, 448, "通过 → owner_key = user.owner_key（忽略 X-Owner-Key）", 10.5)
    s.arrow(560, 456, 560, 490, C_MUTED)
    msg(490, 570, 830, "WHERE owner_key = ? 查询")
    msg(520, 330, 90, "200 {items, total}")

    s.text(560, 546, "普通用户登录成功后访问 /api/admin/* 仍是 403：管理路由挂了 require_admin 路由级依赖", 11, C_MUTED)
    s.save("auth_sequence.svg")


# ====================================================================== #
# 7-9. 界面原型
# ====================================================================== #
def _window(s: SVG, x, y, w, h, title):
    s.rect(x, y, w, h, "#ffffff", "#94a3b8", rx=10)
    s.rect(x, y, w, 26, "#f1f5f9", "#94a3b8", rx=10)
    s.rect(x, y + 16, w, 10, "#f1f5f9", "#f1f5f9", rx=0)
    for i, c in enumerate(["#fca5a5", "#fcd34d", "#86efac"]):
        s.parts.append(f'<circle cx="{x + 14 + i * 13}" cy="{y + 13}" r="4" fill="{c}"/>')
    s.text(x + w / 2, y + 17, title, 10.5, C_MUTED)


def build_wire_main() -> None:
    s = SVG(980, 560)
    _window(s, 20, 12, 940, 520, "http://127.0.0.1:8000/ —— 主界面（普通用户）")

    # 顶栏
    s.rect(32, 50, 916, 40, "#f8fafc", C_LINE, rx=6)
    s.text(46, 75, "📅 文本日程提取系统", 11.5, C_INK, anchor="start", weight="600")
    for i, b in enumerate(["月历", "课表"]):
        s.rect(300 + i * 62, 58, 56, 24, C_BLUE_BG if i == 0 else "#ffffff", C_BLUE_BORDER, rx=6)
        s.text(328 + i * 62, 74, b, 10.5, C_INK)
    for i, b in enumerate(["学期设置", "空间码", "导出 ICS", "管理员", "＋ 新建日程"]):
        w = 86 if i == 4 else 62
        x = 600 + sum([62] * i) + (24 if i == 4 else 0)
        s.rect(x, 58, w, 24, C_BLUE if i == 4 else "#ffffff", C_BLUE if i == 4 else C_LINE, rx=6)
        s.text(x + w / 2, 74, b, 10, "#ffffff" if i == 4 else C_INK)

    # 左侧面板
    s.rect(32, 100, 250, 300, "#ffffff", C_LINE, rx=8)
    s.text(44, 122, "粘贴文本 / 上传文件提取", 11, C_INK, anchor="start", weight="600")
    s.rect(44, 132, 226, 110, "#f8fafc", C_LINE, rx=6)
    s.text(157, 190, "（把班群通知、选课表粘贴到这里）", 10, C_MUTED)
    s.rect(44, 250, 108, 26, C_BLUE, C_BLUE, rx=6)
    s.text(98, 267, "开始识别", 10.5, "#ffffff")
    s.rect(160, 250, 108, 26, "#ffffff", C_LINE, rx=6)
    s.text(214, 267, "上传文件", 10.5, C_INK)
    s.text(44, 296, "识别结果（勾选后入库）", 10.5, C_MUTED, anchor="start")
    s.rect(44, 304, 226, 84, "#ffffff", C_LINE, rx=6, dash="4 3")
    s.text(157, 332, "□ 高等数学A  周一 08:00", 9.5, C_MUTED)
    s.text(157, 350, "□ 操作系统作业 周三 截止", 9.5, C_MUTED)
    s.text(157, 368, "□ 12·5 志愿活动 周五 14:00", 9.5, C_MUTED)

    # 右侧日历
    s.rect(292, 100, 656, 420, "#ffffff", C_LINE, rx=8)
    s.text(310, 122, "2026 年 9 月", 12, C_INK, anchor="start", weight="700")
    for i, d in enumerate(["一", "二", "三", "四", "五", "六", "日"]):
        s.text(360 + i * 82, 146, d, 10, C_MUTED)
    for row in range(5):
        for col in range(7):
            x = 322 + col * 82
            y = 156 + row * 68
            s.rect(x, y, 78, 64, "#ffffff", "#eef2f9", rx=4)
            s.text(x + 6, y + 14, str(row * 7 + col + 1), 8.5, C_MUTED, anchor="start")
    # 几个日程条
    for (col, row, label, color) in [
        (0, 0, "高数A 08:00", C_BLUE_BG),
        (2, 0, "操作系统 10:00", C_BLUE_BG),
        (0, 1, "英语视听说", C_GREEN_BG),
        (3, 2, "数据结构实验", C_GREEN_BG),
        (4, 3, "12·5 活动", C_AMBER_BG),
    ]:
        x = 326 + col * 82
        y = 176 + row * 68
        s.rect(x, y, 70, 20, color, C_LINE, rx=4)
        s.text(x + 35, y + 14, label, 8.5, C_INK)

    s.text(620, 508, "左下：提取面板；右侧：FullCalendar 视图（月 / 周 / 列表自动切换）", 10, C_MUTED)
    s.save("wire_main.svg")


def build_wire_timetable() -> None:
    s = SVG(980, 560)
    _window(s, 20, 12, 940, 520, "课表视图 —— 单元格 ≥3 门课折叠为「N 门课」")

    s.rect(32, 50, 916, 40, "#f8fafc", C_LINE, rx=6)
    s.text(46, 75, "📅 文本日程提取系统", 11.5, C_INK, anchor="start", weight="600")
    s.rect(300, 58, 56, 24, "#ffffff", C_LINE, rx=6)
    s.text(328, 74, "月历", 10.5, C_INK)
    s.rect(362, 58, 56, 24, C_BLUE_BG, C_BLUE_BORDER, rx=6)
    s.text(390, 74, "课表", 10.5, C_INK)
    s.rect(430, 58, 62, 24, "#ffffff", C_LINE, rx=6)
    s.text(461, 74, "多选", 10, C_INK)
    s.rect(502, 58, 62, 24, "#ffffff", C_LINE, rx=6)
    s.text(533, 74, "全选", 10, C_INK)
    s.rect(574, 58, 78, 24, "#ffffff", C_LINE, rx=6)
    s.text(613, 74, "删除选中", 10, C_INK)

    # 表格
    x0, y0 = 32, 108
    col_w = [86] + [112] * 7
    header = ["节次", "周一", "周二", "周三", "周四", "周五", "周六", "周日"]
    cx = x0
    for i, (w, label) in enumerate(zip(col_w, header)):
        s.rect(cx, y0, w, 30, "#f1f5f9", C_LINE, rx=0)
        s.text(cx + w / 2, y0 + 20, label, 10.5, C_INK, weight="600")
        cx += w

    rows = ["1-2 节\n08:00-09:40", "3-4 节\n10:00-11:40", "5-6 节\n14:00-15:40", "7-8 节\n16:00-17:40"]
    cells = {
        (0, 0): ("高等数学A", "文宗楼A301", C_BLUE_BG),
        (0, 2): ("操作系统", "实验楼B205", C_BLUE_BG),
        (1, 0): ("大学英语视听说", "外语楼C102", C_GREEN_BG),
        (1, 3): ("数据结构实验", "机房D401", C_GREEN_BG),
        (2, 2): ("3 门课", "点击查看", C_AMBER_BG),
        (3, 4): ("12·5 国际志愿者日", "图书馆报告厅", C_PURPLE_BG),
    }
    for r, spec in enumerate(rows):
        y = y0 + 30 + r * 82
        s.rect(x0, y, col_w[0], 82, "#fafbfe", C_LINE, rx=0)
        parts = spec.split("\n")
        s.text(x0 + col_w[0] / 2, y + 32, parts[0], 10, C_INK)
        s.text(x0 + col_w[0] / 2, y + 50, parts[1], 8.5, C_MUTED)
        for c in range(7):
            x = x0 + col_w[0] + c * 112
            s.rect(x, y, 112, 82, "#ffffff", "#eef2f9", rx=0)
            if (r, c) in cells:
                title, sub, color = cells[(r, c)]
                s.rect(x + 4, y + 6, 104, 70, color, C_LINE, rx=6)
                s.text(x + 56, y + 34, title, 10.5, C_INK, weight="600")
                s.text(x + 56, y + 52, sub, 9, C_MUTED)

    s.text(490, 470, "折叠规则：同一格 ≥3 门 → 显示「N 门课」，点击弹出当日清单；<3 门 → 显示课程简称", 10.5, C_MUTED)
    s.text(490, 494, "上课地点直接印在格子里，不需要点开；多选后可批量删除", 10.5, C_MUTED)
    s.save("wire_timetable.svg")


def build_wire_admin() -> None:
    s = SVG(980, 480)
    s.rect(0, 0, 980, 480, "#e8ecf4", C_LINE, rx=0)
    s.rect(150, 26, 680, 428, "#ffffff", "#94a3b8", rx=10)
    s.text(490, 52, "账号管理（仅管理员）", 13, C_INK, weight="700")
    s.text(490, 74, "普通用户即使登录成功，调用这些接口也会被拒绝（403）", 10, C_MUTED)

    # 统计行
    stats = ["账号 3", "可用管理员 1", "已禁用 1", "日程总数 217", "活跃会话 2"]
    x = 172
    for st in stats:
        s.text(x, 98, st, 10, C_MUTED, anchor="start")
        x += 118

    # 表头
    cols = [("ID", 40), ("用户名", 120), ("角色", 150), ("状态", 130), ("最近登录", 170), ("操作", 260)]
    cx = 172
    s.rect(cx, 116, 636, 26, "#f1f5f9", C_LINE, rx=0)
    for label, w in cols:
        s.text(cx + 8, 133, label, 10, C_MUTED, anchor="start", weight="600")
        cx += w
    rows = [
        ("1", "admin", "管理员", "正常", "12-06 19:20", "改密码"),
        ("2", "stu001", "普通用户", "正常", "12-06 18:02", "设为管理员 禁用 改密码 删除"),
        ("3", "stu002", "普通用户", "已禁用", "—", "恢复 改密码 删除"),
    ]
    for i, r in enumerate(rows):
        y = 142 + i * 30
        s.rect(172, y, 636, 30, "#f5f8ff" if i == 0 else "#ffffff", "#eef2f9", rx=0)
        cx = 172
        for (label, w), val in zip(cols, r):
            s.text(cx + 8, y + 19, val, 9.5, C_INK if label != "操作" else C_BLUE, anchor="start")
            cx += w

    # 新建账号
    s.rect(172, 240, 636, 74, "#fbfcff", C_LINE, rx=8)
    s.text(184, 262, "新建账号", 10.5, C_INK, anchor="start", weight="600")
    for i, (ph, w) in enumerate([("用户名（3-32 位）", 180), ("密码（≥8 位）", 200), ("普通用户 ▾", 120)]):
        s.rect(184 + i * 0 + sum([180, 200, 120][:i]) + i * 8, 272, w, 28, "#ffffff", C_LINE, rx=6)
        s.text(184 + sum([180, 200, 120][:i]) + i * 8 + w / 2, 291, ph, 9.5, C_MUTED)
    s.rect(700, 272, 92, 28, C_BLUE, C_BLUE, rx=6)
    s.text(746, 291, "创建", 10, "#ffffff")

    s.text(490, 344, "自我保护：自己那行「设为管理员 / 禁用 / 删除」按钮置灰；后端仍会返回 409 兜底", 10, C_MUTED)
    s.text(490, 366, "改角色 / 禁用 / 改密码后，该账号的旧登录令牌立即失效", 10, C_MUTED)
    s.text(490, 388, "删除默认保留日程数据，调用接口时需显式 ?purge=true 才清理", 10, C_MUTED)

    s.rect(150, 412, 680, 34, C_AMBER_BG, "#fcd34d", rx=8)
    s.text(490, 434, "入口路径：普通用户界面右上角「管理员」→ 管理员登录 → 自动打开本面板", 10.5, C_INK)
    s.save("wire_admin.svg")


def build_comparison_matrix() -> None:
    """同类作品对比的热力图（报告里配合文字表格）。"""
    s = SVG(980, 420)
    products = ["本系统", "超级课程表", "WakeUp 课表", "滴答清单", "飞书日历", "Notion 日历"]
    dims = ["文本/通知解析", "课表截图·PDF 识别", "自托管 / 数据自持", "本地提醒", "ICS 导出", "多人数据隔离"]
    # 2 = 支持, 1 = 部分, 0 = 不支持
    data = [
        [2, 2, 2, 2, 2, 2],
        [0, 1, 0, 2, 1, 1],
        [0, 2, 0, 1, 1, 0],
        [1, 0, 0, 2, 1, 0],
        [1, 0, 0, 2, 1, 2],
        [2, 0, 1, 1, 2, 2],
    ]
    colors = {2: C_GREEN_BG, 1: C_AMBER_BG, 0: "#f8fafc"}
    marks = {2: "✓", 1: "△", 0: "—"}

    x0, y0 = 190, 60
    cw, ch = 120, 44
    for j, d in enumerate(dims):
        s.lines(x0 + j * cw + cw / 2, y0 + 8, d.split("/") if "/" in d else [d], 9.5, C_MUTED)
    s.line(x0, y0 + 34, x0 + cw * len(dims), y0 + 34, C_LINE, 1)
    for i, p in enumerate(products):
        y = y0 + 52 + i * ch
        s.text(x0 - 14, y + ch / 2 + 4, p, 11, C_INK, anchor="end", weight="600" if i == 0 else "normal")
        for j in range(len(dims)):
            s.rect(x0 + j * cw + 6, y + 6, cw - 12, ch - 12, colors[data[i][j]], C_LINE, rx=6)
            s.text(x0 + j * cw + cw / 2, y + ch / 2 + 5, marks[data[i][j]], 13, C_MUTED)
    s.text(x0 + cw * len(dims) / 2, y0 + 52 + len(products) * ch + 18, "✓ 原生支持　△ 部分/间接　— 不支持", 10.5, C_MUTED, anchor="middle")
    s.text(
        x0 + cw * len(dims) / 2,
        y0 + 52 + len(products) * ch + 42,
        "对比依据为各产品公开文档与应用商店描述（截至 2026-12），仅用于说明定位差异",
        10,
        C_MUTED,
        anchor="middle",
    )
    s.save("comparison.svg")


if __name__ == "__main__":
    print("生成插图：")
    build_architecture()
    build_modules()
    build_flow_extract()
    build_flow_timetable()
    build_er()
    build_auth_sequence()
    build_wire_main()
    build_wire_timetable()
    build_wire_admin()
    build_comparison_matrix()
    print(f"共 {len(list(ASSETS.glob('*.svg')))} 张，目录：{ASSETS}")