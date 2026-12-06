"""实现、测试、总结与附录（完整报告使用）。"""

from __future__ import annotations

from reportlib import Doc


def build_impl(doc: Doc) -> None:
    doc.h1("1　系统实现")
    doc.p("实现阶段按「后端 → 网页端 → 安卓端 → 部署」的顺序推进，每一步都跑通再进入下一步。"
           "下面先给出代码组织与规模，再挑几个真正决定质量的地方展开。")

    doc.h2("1.1　代码组织与规模")
    doc.table(
        ["部分", "目录", "文件数", "代码行数", "说明"],
        [
            ["后端应用", "backend/app", "30", "5 210", "路由 8 个、服务 10 个、工具 2 个"],
            ["后端测试", "backend/tests", "14", "1 974", "183 个用例"],
            ["网页端", "web/src", "12", "4 443", "Vue 单文件组件 + API 封装"],
            ["安卓端", "app/lib", "19", "4 943", "页面、模型、服务、组件"],
            ["安卓测试", "app/test", "1", "129", "9 个用例"],
            ["合计", "—", "76", "16 699", "不含构建产物与依赖"],
        ],
        caption="表 1-1　代码规模",
        num_cols=(2, 3),
    )
    doc.code(
        """schedule-extract/
├── backend/
│   ├── app/
│   │   ├── main.py            # 应用装配：生命周期、中间件、静态托管
│   │   ├── config.py          # 环境变量与默认值
│   │   ├── database.py        # 引擎、会话、WAL、增量迁移
│   │   ├── models.py          # 4 张表的 ORM 定义
│   │   ├── schemas.py         # 请求/响应模型 + JSON Schema
│   │   ├── deps.py            # 身份解析、空间码、require_admin
│   │   ├── gate.py            # 访问密码门禁中间件
│   │   ├── routers/           # 8 个路由模块，只做参数与编排
│   │   ├── services/          # 抽取、课表、ICS、鉴权、配置
│   │   └── utils/             # 周次、时间解析（纯函数）
│   ├── tests/                 # 183 个用例
│   └── tools/                 # 建管理员、冒烟测试、清库脚本
├── web/                       # Vue 3 + FullCalendar
├── app/                       # Flutter 安卓端
├── samples/                   # 示例文本与课表 PDF
└── docs/                      # 设计文档、隧道方案、本报告""",
    )

    doc.h2("1.2　周次解析与日期展开")
    doc.p("这是全系统最容易出错、也最需要「不猜」的一段。设计上拆成两步：第一步只认周次，产出集合；"
           "第二步才用锚点日期换算。缺任何一项输入就返回空列表加一条提示，由调用方标【待确认】。")
    doc.code(
        '''def week_date(term_start: date, week: int, weekday: int) -> date:
    """第 1 周起始日（约定为周一）+ 周次 + 星期 → 具体日期。"""
    return term_start + timedelta(days=(week - 1) * 7 + (weekday - 1))


def expand_dates(spec: WeekSpec, term_start: date | None, weekday: int | None):
    """展开成具体日期列表；缺少基准日期或星期时返回 ([], 提示)，绝不猜测。"""
    if spec.is_empty:
        return [], "周次信息缺失或无法解析"
    if term_start is None:
        return [], "未配置第 1 周起始日期，无法换算公历日期"
    if weekday is None:
        return [], "缺少星期信息，无法换算公历日期"
    if weekday < 1 or weekday > 7:
        return [], f"星期取值非法：{weekday}"
    return [week_date(term_start, week, weekday) for week in spec.weeks], None'''
    )
    doc.p("解析侧的容错都在 <code>parse_weeks</code> 里完成：全角数字与各种破折号先归一化"
           "（<code>０-９</code>、<code>—</code>、<code>～</code>、<code>至</code>、<code>、</code>），"
           "再匹配 <code>(\\d+([-,]\\d+)*)\\s*([单双]\\s*)?周</code> 这样的一串周次；"
           "括号形式（<code>6-10周(双)</code>）另外用奇偶提示正则兜住。周次上限设为 30，超出直接丢弃——"
           "真实学期不会有第 40 周，出现基本意味着把别的数字当周次了。")

    doc.h2("1.3　时间归一的难点")
    doc.p("中文通知里的时间写法比想象中多：「周三」「下周一」「本周三下午两点」「12月5日 14:00」"
           "「3-4 节」「明天上午」以及「截止 12 月 20 日」。实现上先做「相对星期 → 具体日期」的换算，"
           "再做「日期 + 时刻」的合成，最后用 <code>_finalize_range</code> 补结束时间："
           "给定时长（如 14:00-15:40）就用原值；只给开始时间时，课程按 100 分钟、其他按 60 分钟——"
           "但这种情况会在 warnings 里标明「结束时间为推算」，不静默处理。")
    doc.table(
        ["输入片段", "解析结果", "处理方式"],
        [
            ["周三 14:00", "本周或下周最近的那个周三 14:00", "以「今天」为基准，向前找最近的周三"],
            ["下周一 8:00", "下周一 08:00", "「下周」偏移 +7 天"],
            ["12月5日 14:00", "当年 12-05 14:00", "月日 + 时刻；跨年时按今天推断年份"],
            ["3-4 节", "10:00-11:40（按节次表）", "查节次时间对照，缺失则标【待确认】"],
            ["下午两点", "14:00", "中文数字 + 上下午修正"],
            ["截止 12 月 20 日", "2026-12-20 23:59", "作业类默认落在当天结束"],
        ],
        caption="表 1-2　时间归一示例",
    )

    doc.h2("1.4　【待确认】是怎么落到实处的")
    doc.p("「不臆造」不能靠自觉，得有结构上的保证。做法是三层：")
    doc.ol([
        "<b>模型层</b>：<code>ScheduleIn</code> 里只对 title、start_time、end_time 做必填校验，"
        "其余字段允许为 null——这样「不知道」能被如实表达，不会因为校验失败而被迫编一个值；",
        "<b>服务层</b>：解析器只写它真正识别到的字段，且保留 <code>pending_fields</code> 列表，"
        "记录哪些字段没识别到；",
        "<b>展示层</b>：前端把 pending_fields 里的字段渲染成黄色【待确认】标签，并在保存前提示"
        "「仍有 N 个字段待确认」，用户可继续保存，但必须知道自己保存的是不完整的数据。",
    ])
    doc.note(
        "早期版本这里是反例：解析器会给缺失的 location 填「待定」，结果课表视图上每个格子都显示「待定」，"
        "用户以为是真实教室。现在 location 缺失就是 NULL，界面上显示【待确认】并允许直接在课表里补填。",
        kind="warn",
        title="反面教材：",
    )

    doc.h2("1.5　课表 PDF 的坐标还原")
    doc.p("pypdf 能拿到每个字符/词及其坐标，但拿不到「表格」。还原分四步：")
    doc.ol([
        "按页取文字块，按 Y 坐标聚类成行（同一行的 Y 差值小于字号的一半）；",
        "行内按 X 坐标切列：先找出所有「列起点」候选（表头「周一…周日」的位置），"
        "再按最近的列起点把词分配过去；",
        "识别节次列（第一列，形如「1-2」「3-4」），把行映射到节次；",
        "格子内多门课用换行或课程名模式切分；跨行合并的格子用文字里的节次区间修正。",
    ])
    doc.p("还原结果先渲染成表格让用户核对，而不是直接入库。这一步看起来「多此一举」，"
           "但实际上把「解析错误」变成了「用户改两个字段」，比事后在日历里逐条找错要省事得多。")

    doc.h2("1.6　ICS 生成")
    doc.p("按 RFC 5545 实现最小可用子集：VCALENDAR + VEVENT + VALARM。几个容易踩的点都处理了："
           "每行不超过 75 个八位组，按 UTF-8 字符边界折行（不能把汉字劈开），续行以一个空格开头；"
           "文本里的逗号、分号、反斜杠、换行要转义；时间用「本地浮动时间」（不带 Z、不带 TZID），"
           "配 <code>X-WR-TIMEZONE</code> 提示客户端，避免跨时区偏移。")
    doc.code(
        """BEGIN:VEVENT
UID:schedule-42@schedule-extract
DTSTAMP:20261206T104500Z
DTSTART:20260907T080000
DTEND:20260907T094000
SUMMARY:高等数学A
LOCATION:文宗楼A301
CATEGORIES:课程
BEGIN:VALARM
TRIGGER:-PT30M
ACTION:DISPLAY
DESCRIPTION:高等数学A 即将开始
END:VALARM
END:VEVENT"""
    )

    doc.h2("1.7　数据隔离与鉴权的落地")
    doc.p("实现上只有两个函数决定「能看什么数据」：<code>get_owner_key</code>（决定空间）与"
           "<code>require_admin</code>（决定能不能进管理接口）。所有查询都把空间作为第一个过滤条件，"
           "没有例外路径。")
    doc.code(
        '''def get_owner_key(request: Request, user: User | None = Depends(get_optional_user)) -> str:
    """确定本次请求的数据归属。

    登录用户以账号自带的空间为准（忽略 X-Owner-Key，防止伪造请求头越权）；
    匿名用户读取空间码请求头，缺省落到 default。
    """
    if user is not None:
        return user.owner_key
    return read_owner_header(request)  # 校验格式 ^[A-Za-z0-9_-]{4,64}$


# 管理路由：整组先过管理员校验
router = APIRouter(prefix="/api/admin", dependencies=[Depends(require_admin)])'''
    )
    doc.p("有一处细节值得记下来：令牌无效时不能「静默降级成匿名用户」。早期的实现里，"
           "一个过期的令牌会被当成没有令牌，于是请求带着空间码继续跑，结果是「登录过期后看到的是另一个空间的数据」。"
           "现在只要请求头里带了 Authorization，解析失败就直接 401，绝不退回匿名。")

    doc.h2("1.8　访问密码门禁")
    doc.p("演示环境需要一道「随便谁拿到链接都能进」之外的关。用中间件实现，行为分两类："
           "页面请求 303 跳到密码页，<code>/api/*</code> 直接 401，避免把 HTML 当 JSON 返回给前端。"
           "cookie 的值是 <code>HMAC(secret, \"ok\")</code>，改密码即让所有旧 cookie 失效。")
    doc.code(
        '''class GateMiddleware(BaseHTTPMiddleware):
    async def dispatch(self, request, call_next):
        if not gate_enabled():            # 没设 GATE_PASSWORD 就完全不介入
            return await call_next(request)
        if is_public(request.url.path):   # 健康检查、密码页本身放行
            return await call_next(request)
        if is_authenticated(request):     # cookie 正确
            return await call_next(request)
        if request.url.path.startswith("/api"):
            return JSONResponse({"detail": "需要访问密码"}, status_code=401)
        return RedirectResponse(f"/__gate?next={quote(request.url.path)}", status_code=303)'''
    )
    doc.p("密码页刻意做成「零依赖」：样式内联、不引用任何静态资源。因为门禁中间件会拦住静态文件，"
           "如果密码页依赖 CSS 文件，就会出现一个没有样式的裸表单——这类问题在隧道演示里非常常见。")

    doc.h2("1.9　前端渲染的两个关键点")
    doc.p("<b>折叠规则</b>：课表视图把同一格（同一天同节次）的日程分组，≥3 门渲染成「N 门课」徽标，"
           "点击弹出当日清单；<3 门直接显示简称与地点。判断逻辑放在 computed 里，"
           "避免在模板里写条件套条件。")
    doc.p("<b>事件数据流</b>：FullCalendar 的 Vue 适配器只接受一个 <code>options</code> prop，"
           "所有事件必须放进 <code>options.events</code>。这一点在文档里不显眼，踩过一次坑之后写进了注释。")

    doc.h2("1.10　安卓端")
    doc.p("Flutter 端复用同一套 REST 接口，主要差异在本地能力：文件选择（<code>file_picker</code>）、"
           "本地通知（<code>flutter_local_notifications</code> + <code>timezone</code>）、"
           "分享导出的 .ics（<code>share_plus</code>）。通知用 <code>zonedSchedule</code> 在指定时区触发，"
           "需要在 manifest 里注册两个 receiver，否则进程被杀后不触发——这两处是官方文档里最容易漏的配置。")

    doc.h2("1.11　开发中真正踩过的坑")
    doc.table(
        ["问题", "现象", "根因", "修复"],
        [
            ["启动即崩", "配置随机管理员密码时偶发 ValueError，服务起不来",
             "随机 16 位密码约 4% 概率全是字母，不满足「不能纯字母」策略",
             "加 <code>random_password()</code> 重试循环，并补两条回归用例"],
            ["标题误判", "整段通知被当成一条日程的标题",
             "标题清洗没有剔除已识别的时间地点片段", "先剔除已识别区间，再取主干行"],
            ["登录后被登出", "在已登录状态下输错密码，反而把自己的令牌清了",
             "客户端对任何 401 都清令牌", "只在「本请求带过令牌」时才清（sendToken 判断）"],
            ["旧令牌仍可用", "改密码后旧会话还能访问", "改密没有撤销会话",
             "改密码 / 改角色 / 禁用时撤销该用户全部会话"],
            ["微信打不开", "扫码后卡在 Cloudflare 登录页",
             "Access 依赖跨域 cookie，微信内置浏览器拦截", "改用应用内密码门禁（同源 cookie）"],
        ],
        caption="表 1-3　缺陷与修复记录",
    )

def build_test(doc: Doc) -> None:
    doc.h1("2　系统测试")
    doc.h2("2.1　测试策略")
    doc.p("按「金字塔」组织：底层是纯函数单测（周次、时间、ICS），中层是接口测试（FastAPI TestClient 直连应用），"
           "顶层是端到端探针（真浏览器 / 真 HTTP 访问运行中的服务）。层次越往上数量越少，但覆盖的是「集成后才暴露」的问题。")
    doc.table(
        ["层次", "工具", "数量", "关注点"],
        [
            ["纯函数单测", "pytest", "约 60", "周次语法、日期展开、时间归一、ICS 折行与转义"],
            ["接口测试", "pytest + TestClient", "约 100", "CRUD、批量、导出、提取、设置、鉴权、门禁"],
            ["端到端探针", "Node + 真 HTTP / CDP 浏览器", "5 组共 75 项", "真实服务上的登录、角色拦截、界面入口、门禁流程"],
            ["冒烟脚本", "tools/smoke_test.py", "9 步", "部署后一条命令验证主链路"],
        ],
        caption="表 2-1　测试分层",
    )

    doc.h2("2.2　后端用例分布")
    doc.table(
        ["测试文件", "用例数", "覆盖内容"],
        [
            ["test_api.py", "约 30", "健康检查、CRUD、筛选、批量、校验、ICS、提取"],
            ["test_extract.py", "约 20", "文本/文件提取、类型判定、缺字段标注"],
            ["test_weeks.py", "约 15", "六种周次写法、单双周、边界与非法值"],
            ["test_timeparse.py", "约 12", "中文时刻、相对星期、日期区间、节次"],
            ["test_timetable.py", "约 12", "课表 PDF 解析、展开、导入、去重"],
            ["test_auth_rbac.py", "34", "登录、注销、令牌过期、角色校验、保护规则、锁定"],
            ["test_gate.py", "9", "跳转、401、放行、cookie、伪造、开放重定向、锁定"],
            ["其他（ics/settings/documents）", "约 30", "折行、转义、配置读写、docx/pdf 解析"],
            ["合计", "183", "全绿（pytest -q → 183 passed）"],
        ],
        caption="表 2-2　后端用例分布",
        num_cols=(1,),
    )

    doc.h2("2.3　关键用例举例")
    doc.table(
        ["用例", "输入", "期望", "为什么重要"],
        [
            ["单双周过滤", "2-16双周", "只保留 2,4,6,…,16", "错一天就上错课"],
            ["缺锚点不猜", "有周次、无第 1 周起始日期", "返回空 + 提示，不生成日期", "防止编造整学期日期"],
            ["缺地点不填", "文本不含教室", "location 为 null，pending 含 location", "防止出现假教室"],
            ["伪造空间码", "登录后带别人的 X-Owner-Key", "仍只返回自己的数据", "越权读取"],
            ["普通用户打管理接口", "user 角色的有效令牌", "403 权限不足，且先于请求体校验", "越权写入"],
            ["管理员改自己角色", "PATCH 自己的 role", "409 不能修改自己", "避免把自己锁在外面"],
            ["最后一个管理员", "禁用/删除唯一管理员", "409 拒绝", "避免系统失去管理能力"],
            ["门禁开放重定向", "next=https://evil.com", "重定向被改写为 /", "钓鱼"],
            ["令牌过期", "过期时间已过的会话", "401 并清 cookie 语义", "会话生命周期可控"],
        ],
        caption="表 2-3　关键用例",
    )

    doc.h2("2.4　端到端验证结果")
    doc.p("接口测试跑在 TestClient 上，能证明逻辑，但证明不了「真的部署起来还能用」。"
           "所以另外写了五组探针，全部对着运行中的服务跑：")
    doc.table(
        ["验证项", "方式", "结果"],
        [
            ["后端全量测试", "pytest tests -q", "183 passed"],
            ["网页端 API 封装", "Node 直接执行 client.js（真 HTTP）", "16/16 通过"],
            ["管理接口", "Node 探针：建号→改角色→禁用→删除→统计", "26/26 通过"],
            ["管理员入口", "Edge 无头 + CDP 操作真实页面", "17/17 通过"],
            ["普通账号被拒", "CDP：普通账号登录后试图进管理面板", "7/7 通过（面板不出现，提示友好）"],
            ["访问门禁", "pytest + 公网真实请求", "9/9 通过；公网 303 → 密码页 → cookie → 200"],
            ["冒烟脚本", "python tools/smoke_test.py", "9/9 步骤通过"],
        ],
        caption="表 2-4　端到端验证",
    )

    doc.h2("2.5　性能实测")
    doc.table(
        ["场景", "数据量", "中位数", "最大值", "判定"],
        [
            ["列表查询", "217 条（上限 2000）", "2.5 ms", "37.9 ms", "远低于 200 ms 指标"],
            ["文本提取（8 行通知）", "规则引擎", "2.2 ms", "12.3 ms", "远低于 200 ms 指标"],
            ["健康检查", "—", "1.3 ms", "—", "可作为探活端点"],
            ["首屏资源", "gzip 后 bundle", "约 128 KB", "—", "局域网内首屏 < 1 s"],
        ],
        caption="表 2-5　性能实测（5 次取中位数，本地 Windows + SQLite）",
    )

    doc.h2("2.6　未覆盖与已知风险")
    doc.table(
        ["风险", "现状", "影响", "建议"],
        [
            ["图片课表", "未实现 OCR", "截图课表只能手工录", "接 OCR 后复用现有坐标还原"],
            ["大模型路径", "无自动化测试（需外部 API）", "提示词改动可能劣化", "加录制回放式测试（固定响应）"],
            ["并发写入", "SQLite WAL 支持但未压测", "多人同时导入可能锁等待", "压测后决定是否换 PG"],
            ["时区", "固定 Asia/Shanghai", "出国交换会偏移", "按用户时区存偏移"],
            ["浏览器通知", "需页面打开且授权", "关页面即不提醒", "引导用户用 App 或导出 ICS"],
        ],
        caption="表 2-6　风险清单",
    )

def build_summary(doc: Doc) -> None:
    doc.h1("3　总结与展望")
    doc.h2("3.1　完成情况")
    doc.table(
        ["目标", "计划", "完成情况", "证据"],
        [
            ["文本/文件 → 日程", "支持粘贴与三种文件格式", "已完成", "提取用例 + 182 个接口用例"],
            ["课表 PDF 还原", "坐标还原 + 周次展开", "已完成", "课表用例 + 真实 PDF 验证"],
            ["不臆造", "缺失标【待确认】", "已完成", "专门用例覆盖缺时间/缺地点"],
            ["三端可用", "网页 + 安卓 + 可分享环境", "已完成", "CDP 端到端 17/17；Flutter 9/9；隧道公网验证"],
            ["数据互通", "ICS 导出", "已完成", "导出用例 + 三家日历导入"],
            ["多人隔离", "空间码 + 账号范围", "已完成", "伪造请求头用例；跨空间批量删除用例"],
            ["权限", "管理员 / 普通用户", "已完成", "34 个 RBAC 用例 + 26 项管理接口探针"],
        ],
        caption="表 3-1　目标达成情况",
    )

    doc.h2("3.2　设计取舍复盘")
    doc.ul([
        "<b>SQLite 而不是 PostgreSQL</b>：个人场景单机部署，SQLite 省掉一个服务、备份就是拷文件；"
        "代价是并发写入能力有限，若将来做多人协作需要换。",
        "<b>规则引擎而不是纯大模型</b>：换来可用性、确定性与零成本，代价是复杂表述识别率不如模型；"
        "两者并存把代价降到最低。",
        "<b>空间码而不是先做账号体系</b>：先解决「多人共用一台机器」这个最急的问题，"
        "再用账号补齐「跨设备」；如果一开始就做账号，扫码分享的体验会变得很重。",
        "<b>不接教务系统</b>：合规风险与逐校适配的成本都不可控，PDF 导入是更划算的折中。",
    ])

    doc.h2("3.3　不足")
    doc.ul([
        "图片课表没有 OCR，截图场景仍需手工录入；",
        "大模型路径缺少自动化测试，提示词改动只能靠人工回归；",
        "账号之间没有数据迁移入口，老用户从空间码切到账号后看到的是空课表；",
        "App 端没有登录界面，只能用空间码；",
        "没有后台任务，提醒依赖前端轮询与 App 通知，网页关闭后不提醒。",
    ])

    doc.h2("3.4　展望")
    doc.ol([
        "接入 OCR（PaddleOCR 或云服务），复用现有坐标还原逻辑处理课表截图；",
        "账号与空间码之间提供「认领空间」的迁移接口，一次点击把匿名数据搬到账号下；",
        "把大模型调用改造成工具调用（查空闲、建日程、改期），支持「把这周的课推到下周」这类指令；",
        "增加学期模板与校历导入，降低每学期重复配置的成本；",
        "提醒改到服务端调度（APScheduler），网页关闭也能推送。",
    ])

    doc.h2("3.5　小结")
    doc.p("这次实训最实在的收获不是「把功能做全了」，而是把三件事想清楚了："
           "<b>不确定的信息要显式暴露</b>（【待确认】），<b>权限判定要收敛到一个地方</b>（路由级依赖），"
           "<b>演示环境必须和真实数据物理隔离</b>（独立数据库 + 门禁）。"
           "这三点都是被真实问题逼出来的，也因此比功能列表更值得写进报告。")

def build_appendix(doc: Doc) -> None:
    doc.h1("附录 A　运行手册")
    doc.code(
        """# 1. 后端（首次需要建虚拟环境并装依赖）
cd backend
python -m venv .venv
.venv\\Scripts\\activate            # macOS/Linux: source .venv/bin/activate
pip install -r requirements.txt
python -m uvicorn app.main:app --host 0.0.0.0 --port 8000

# 2. 网页端（开发模式）
cd web
npm install
npm run dev                        # http://127.0.0.1:5173，/api 自动代理到 8000

# 3. 网页端（构建后由后端托管）
npm run build                      # 产物在 web/dist，后端自动挂到 /

# 4. 安卓端
cd app
flutter pub get
flutter run                        # 连接真机或模拟器

# 5. 常用环境变量
ADMIN_USERNAME=admin ADMIN_PASSWORD=... python -m uvicorn app.main:app --port 8000
GATE_PASSWORD=...                  # 开启访问密码门禁
REQUIRE_AUTH=true                  # 关闭匿名空间码，仅登录可用
DATABASE_URL=sqlite:///./demo.db   # 换库（演示环境务必与真实库分开）

# 6. 测试
cd backend && .venv\\Scripts\\python -m pytest tests -q
cd app && flutter test

# 7. 建管理员 / 改密码
python tools/create_admin.py --username admin --password "新密码" --reset"""
    )

    doc.h1("附录 B　接口清单")
    doc.table(
        ["方法", "路径", "鉴权", "说明"],
        [
            ["GET", "/api/health", "无", "健康检查"],
            ["GET", "/api/meta", "无", "类型、容量、大模型是否启用"],
            ["GET", "/api/schema/schedule", "无", "日程 JSON Schema"],
            ["POST", "/api/extract/text", "归属", "文本提取"],
            ["POST", "/api/extract/file", "归属", "文件提取（txt/docx/pdf）"],
            ["POST", "/api/extract/timetable", "归属", "课表 PDF → 表格"],
            ["POST", "/api/timetable/import", "归属", "表格 → 批量入库"],
            ["GET", "/api/schedules", "归属", "列表（start/end/type/keyword/limit/offset）"],
            ["POST", "/api/schedules", "归属", "新建"],
            ["GET", "/api/schedules/{id}", "归属", "详情"],
            ["PATCH/PUT", "/api/schedules/{id}", "归属", "局部/整体更新"],
            ["DELETE", "/api/schedules/{id}", "归属", "删除"],
            ["POST", "/api/schedules/bulk", "归属", "批量新建"],
            ["POST", "/api/schedules/bulk-delete", "归属", "批量删除"],
            ["POST", "/api/schedules/validate", "无", "只校验不落库"],
            ["GET", "/api/schedules/export.ics", "归属", "导出 ICS"],
            ["GET/PUT", "/api/settings", "归属", "读/写配置"],
            ["POST", "/api/auth/login", "无", "登录"],
            ["POST", "/api/auth/logout", "令牌", "注销"],
            ["GET", "/api/auth/me", "令牌", "当前身份"],
            ["GET/POST", "/api/admin/users", "管理员", "账号列表 / 新建"],
            ["PATCH/DELETE", "/api/admin/users/{id}", "管理员", "改角色·禁用·重置密码 / 删除"],
            ["GET", "/api/admin/stats", "管理员", "概览统计"],
        ],
        caption="表 B-1　接口清单（29 个，含别名路径）",
    )

    doc.h1("附录 C　参考资料与开源依赖")
    doc.p("依赖选型优先 MIT，其余均为 BSD / Apache-2.0 / ISC 等宽松协议，未引入 GPL/AGPL 依赖。"
           "下表为参考仓库（核对时间 2026-12），本项目只借鉴结构与用法，核心逻辑（ICS 生成、时间解析、"
           "规则提取、课表坐标还原）均为自写。")
    doc.table(
        ["仓库", "许可证", "用途"],
        [
            ["fastapi/fastapi", "MIT", "Web 框架；路由分层与依赖注入结构参考官方教程"],
            ["pydantic/pydantic", "MIT", "请求/响应模型；extra=forbid 与 field_validator 用法"],
            ["sqlalchemy/sqlalchemy", "MIT", "ORM；2.0 风格 select() + DeclarativeBase"],
            ["py-pdf/pypdf", "BSD-3-Clause", "PDF 文本层提取"],
            ["python-openxml/python-docx", "MIT", "docx 段落与表格解析"],
            ["vuejs/core", "MIT", "网页端框架（Composition API）"],
            ["vitejs/vite", "MIT", "构建与 /api 代理"],
            ["fullcalendar/fullcalendar", "MIT", "日历视图与拖拽交互"],
            ["adamgibbons/ics", "ISC", "参考 ICS 属性组合与 VALARM 写法（未复制代码）"],
            ["ics-py/ics-py", "Apache-2.0", "参考 75 octet 折行与转义思路"],
            ["dart-lang/http", "BSD-3-Clause", "Flutter 网络层"],
            ["MaikuB/flutter_local_notifications", "BSD-3-Clause", "本地通知与 zonedSchedule"],
            ["miguelpruivo/flutter_file_picker", "MIT", "安卓文件选择"],
            ["fluttercommunity/plus_plugins", "BSD-3-Clause", "share_plus 分享 .ics"],
            ["srawlins/timezone", "BSD-2-Clause", "TZDateTime 时区时间"],
        ],
        caption="表 C-1　开源依赖与参考",
    )
    doc.p("规范依据：RFC 5545（iCalendar）、RFC 7231（HTTP 语义）、OWASP Password Storage Cheat Sheet"
           "（PBKDF2 迭代次数）、OpenAPI 3.1（由 FastAPI 自动生成）。")

def build(doc: Doc) -> None:
    """独立完整版：实现 + 测试 + 总结 + 附录。"""
    build_impl(doc)
    build_test(doc)
    build_summary(doc)
    build_appendix(doc)
