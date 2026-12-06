"""系统设计部分的内容。"""

from __future__ import annotations

from reportlib import Doc


def build(doc: Doc) -> None:
    doc.h1("1　设计目标与约束")
    doc.p("设计阶段要回答三个问题：系统由哪些部分组成、每个部分的责任边界在哪、关键决策为什么这么定。"
           "下面先给出总的设计原则，再逐项展开。")
    doc.table(
        ["原则", "含义", "在代码中的体现"],
        [
            ["单一职责分层", "路由只做参数校验与编排，业务规则集中在 services，纯函数工具放 utils",
             "routers/*.py 平均 60 行；weeks.py / timeparse.py 无任何 IO"],
            ["契约先行", "大模型与规则引擎输出同一套 JSON，前端只认这一套",
             "schemas.ScheduleIn/Out 固定字段；llm 与 heuristics 都返回 items[]"],
            ["确定性优先", "能用规则算准的不用模型；模型只做「规则做不好」的语言理解",
             "未配置 Key 时全功能可用，测试不依赖网络"],
            ["不臆造", "缺失即缺失，标注【待确认】", "解析器只填解析到的字段，绝不补默认值"],
            ["默认安全", "数据按归属过滤；管理接口默认拒绝；令牌只存摘要",
             "所有查询带 owner_key；require_admin 路由级依赖"],
            ["可解释", "每个结果能回溯到原文片段与提取方式",
             "source_snippet / source_filename / extracted_by"],
        ],
        caption="表 1-1　设计原则",
    )

    # ------------------------------------------------------------------ #
    doc.h1("2　总体架构")
    doc.figure("architecture.svg", "图 2-1　总体架构（五层）")
    doc.p("系统采用「单进程后端 + 静态前端 + 可选隧道」的轻量形态：后端 FastAPI 同时提供 REST 接口与"
           "网页构建产物，安卓 App 通过同一套 REST 接口访问，演示时在两者之间加一条临时隧道。"
           "分层的目的不是追求架构复杂度，而是把「容易变的」和「必须稳的」隔开：")
    doc.table(
        ["层", "组成", "职责", "变化频率"],
        [
            ["客户端层", "Vue 3 + FullCalendar 网页端；Flutter 安卓 App；普通浏览器",
             "展示与交互；本地保存空间码/令牌；提醒", "高（界面常改）"],
            ["接入层（可选）", "Cloudflare 临时隧道；访问密码门禁；CORS 与静态托管",
             "公网可达与访问控制；不改业务逻辑", "低"],
            ["应用层", "FastAPI 路由：extract / schedules / timetable / settings / export / auth / admin",
             "参数校验、依赖鉴权、编排调用、错误码映射", "中"],
            ["领域服务层", "extractor（编排）、llm、heuristics、timetable、weeks、timeparse、ics、auth、settings_store",
             "核心业务规则；纯逻辑，可单测", "中"],
            ["数据层", "SQLite（WAL）、文件解析（内存中）、浏览器 localStorage",
             "持久化与隔离；文件不落盘", "低"],
        ],
        caption="表 2-1　分层职责",
    )

    doc.h2("2.1　部署形态")
    doc.table(
        ["形态", "组成", "适用场景", "安全措施"],
        [
            ["本机 / 局域网", "uvicorn 绑定 0.0.0.0:8000，手机同 Wi-Fi 访问电脑 IP",
             "自己用、宿舍内测试", "空间码隔离；不暴露公网"],
            ["公网演示（隧道 + 密码）", "演示实例 127.0.0.1:8010 + quick tunnel + GATE_PASSWORD",
             "发给同学试用", "访问密码门禁 + 独立演示库（不含真实数据）"],
            ["公网演示（隧道 + 邮箱）", "同上，但用 cloudflared --allowed-mail 走 Cloudflare Access",
             "需要按人控制时", "邮箱白名单；注意微信内置浏览器可能过不去"],
            ["单机自托管", "一个 uvicorn 进程 + web/dist 静态目录", "长期使用", "开启 REQUIRE_AUTH，仅管理员可登录"],
        ],
        caption="表 2-2　四种部署形态",
    )
    doc.note(
        "演示环境与个人环境必须物理隔离：演示实例用独立的 SQLite 文件（<code>DATABASE_URL</code> 指向 "
        "<code>.tools/demo/demo.db</code>），真实库只有作者本机进程能读。"
        "这是在发生过一次「演示脚本误删真实数据」后加上的硬约束。",
        kind="warn",
        title="教训：",
    )

    # ------------------------------------------------------------------ #
    doc.h1("3　功能模块")
    doc.figure("modules.svg", "图 3-1　功能模块图")
    doc.table(
        ["模块", "主要文件", "对外接口", "关键实现点"],
        [
            ["智能提取", "services/extractor.py、llm.py、heuristics.py、documents.py",
             "POST /api/extract/text、/file", "LLM 优先、规则兜底；JSON 修复；逐条校验"],
            ["日程管理", "routers/schedules.py、services/settings_store.py",
             "GET/POST /api/schedules、bulk、bulk-delete、validate", "按 owner_key 过滤；批量事务；字段级校验"],
            ["课表导入", "services/timetable.py、timetable_import.py、utils/weeks.py",
             "POST /api/extract/timetable、/api/timetable/import", "坐标聚类；周次解析；日期展开；去重"],
            ["设置", "routers/settings.py、services/settings_store.py", "GET/PUT /api/settings",
             "第 1 周起始日期、节次时间表；键值存储按空间隔离"],
            ["导出", "services/ics.py、routers/export.py", "GET /api/schedules/export.ics",
             "RFC 5545；75 octet 折行；VALARM"],
            ["账号与权限", "services/auth.py、routers/auth.py、routers/admin.py、deps.py",
             "POST /api/auth/login、GET /api/admin/*", "PBKDF2；令牌摘要；路由级 require_admin"],
            ["访问门禁", "app/gate.py", "GET/POST /__gate", "HMAC cookie；失败锁定；开放重定向防护"],
        ],
        caption="表 3-1　模块职责",
    )

    # ------------------------------------------------------------------ #
    doc.h1("4　核心业务流程")
    doc.h2("4.1　文本 → 日程主流程")
    doc.figure("flow_extract.svg", "图 4-1　文本提取与入库流程")
    doc.p("流程里有三个关键判断点，它们决定了系统的「诚实度」：")
    doc.ul([
        "<b>是否配置大模型</b>：不是功能开关，而是质量与成本的选择。两条路输出同一套 JSON，"
        "所以下游（校验、预览、入库）完全共用，不会出现「两套逻辑两套 bug」。",
        "<b>必填字段是否齐全</b>：缺了就标【待确认】并让用户核对，而不是补一个「看起来合理」的默认值。"
        "报告里这条要求来自真实事故——早期版本把缺失的教室默认成「待定」，导致课表上出现一堆假地点。",
        "<b>用户是否勾选</b>：提取结果默认全部勾选但不落库，用户确认才写入。这对批量导入尤其重要，"
        "一次误识别不应该变成一学期的错课表。",
    ])

    doc.h2("4.2　课表 PDF 导入流程")
    doc.figure("flow_timetable.svg", "图 4-2　课表 PDF 解析与展开流程")
    doc.p("课表 PDF 的难点在于「表格是视觉结构，不是数据结构」：PDF 里只有一堆带坐标的文字，"
           "行列关系需要靠坐标聚类还原。我们的做法是先按 X 坐标把词分到 7 个星期列（用列间空白做分割），"
           "再按 Y 坐标落到节次行；跨行合并的格子（如「3-4 节」）用文字内容里的节次区间修正。"
           "解析结果不直接入库，先渲染成可编辑表格，让用户改课程名、教师、教室，再统一展开。")
    doc.p("周次与日期的换算严格走两步：先由 <code>weeks.parse_weeks</code> 得到「周次集合 + 单双 + 起止周」，"
           "这一步不涉及任何日期；再由 <code>expand_dates</code> 用「第 1 周起始日期」这个锚点算具体日期。"
           "这样做的原因是：课表本身不含日期，锚点属于用户输入，缺锚点就必须标【待确认】，不能猜。")

    doc.h2("4.3　登录、鉴权与数据范围")
    doc.figure("auth_sequence.svg", "图 4-3　登录与请求鉴权时序")
    doc.p("鉴权刻意收敛在一个地方：<code>deps.py</code>。路由里不写任何 <code>if role == 'admin'</code>，"
           "管理路由整体挂 <code>dependencies=[Depends(require_admin)]</code>，在进入函数体之前完成判定。"
           "这样即使以后新增管理接口忘记加判断，只要挂在同一个 router 上就不会漏。")
    doc.code(
        """# 管理接口：整组路由先过管理员校验，再进入任何业务逻辑
router = APIRouter(
    prefix="/api/admin",
    tags=["admin"],
    dependencies=[Depends(require_admin)],
)


def require_admin(user: User = Depends(require_user)) -> User:
    if user.role != auth_service.ROLE_ADMIN:
        raise forbidden()  # 403，文案固定为「权限不足」
    return user"""
    )
    doc.p("数据范围同样只有一处决策：登录用户取账号自带的 <code>owner_key</code>，匿名用户取请求头里的空间码。"
           "两个分支都返回同一个字符串，后续所有 SQL 条件写法一致，不存在「登录后又走另一套查询」的分叉。")

    # ------------------------------------------------------------------ #
    doc.h1("5　数据库设计")
    doc.h2("5.1　ER 图")
    doc.figure("er.svg", "图 5-1　实体关系图（4 张表）")
    doc.p("数据模型只保留四张表：日程、账号、会话、配置。没有为「空间」单独建表——"
           "空间码只是一个字符串，它既是匿名用户的归属标识，也是账号的 <code>owner_key</code>，"
           "让「匿名」与「登录」共用同一套过滤逻辑，这是整个隔离设计能保持简单的关键。")

    doc.h2("5.2　表结构")
    doc.p("<b>schedules（日程）</b>：系统唯一的核心业务表。时间字段存「用户本地时间的朴素 datetime」，"
           "因为课表场景下用户关心的是「周三 3-4 节」，而不是 UTC 时间点；"
           "created_at/updated_at 才用 UTC，仅用于审计。")
    doc.table(
        ["字段", "类型", "约束", "说明"],
        [
            ["id", "INTEGER", "PK, 自增", "主键"],
            ["owner_key", "VARCHAR(64)", "NOT NULL, 索引, 默认 'default'", "数据归属（空间码 / 账号空间）"],
            ["title", "VARCHAR(200)", "NOT NULL", "日程标题（课程名 / 作业名 / 活动名）"],
            ["type", "VARCHAR(20)", "NOT NULL, 索引", "course / homework / task / exam / activity / other"],
            ["start_time", "DATETIME", "NOT NULL, 索引", "开始时间（本地时间）"],
            ["end_time", "DATETIME", "NOT NULL", "结束时间（本地时间）"],
            ["location", "VARCHAR(200)", "NULL", "地点；缺失即 NULL，前端显示【待确认】"],
            ["notes", "TEXT", "NULL", "备注"],
            ["remind_enabled", "BOOLEAN", "NOT NULL, 默认 true", "是否提醒"],
            ["remind_minutes", "INTEGER", "NOT NULL, 默认 30", "提前提醒分钟数（0～10080）"],
            ["source_snippet", "TEXT", "NULL", "提取来源片段（截断保存）"],
            ["source_filename", "VARCHAR(255)", "NULL", "来源文件名"],
            ["extracted_by", "VARCHAR(20)", "NOT NULL, 默认 'manual'", "llm / heuristic / manual"],
            ["created_at / updated_at", "DATETIME", "NOT NULL", "UTC 审计时间"],
        ],
        caption="表 5-1　schedules 表结构",
    )

    doc.p("<b>users（账号）</b>：只做主键、唯一用户名与角色三件事，密码只存哈希；"
           "每个账号自带 <code>owner_key</code>，等价于「这个人的私人空间」。")
    doc.table(
        ["字段", "类型", "约束", "说明"],
        [
            ["id", "INTEGER", "PK", "主键"],
            ["username", "VARCHAR(64)", "NOT NULL, UNIQUE, 索引", "用户名（3-32 位，字母数字下划线点连字符）"],
            ["password_hash", "VARCHAR(255)", "NOT NULL", "pbkdf2_sha256$迭代$盐$哈希"],
            ["role", "VARCHAR(16)", "NOT NULL, 索引", "admin / user"],
            ["disabled", "BOOLEAN", "NOT NULL, 默认 false", "禁用后令牌立即失效且无法登录"],
            ["owner_key", "VARCHAR(64)", "NOT NULL, UNIQUE, 索引", "账号数据空间（u- 前缀随机串）"],
            ["failed_attempts / locked_until", "INTEGER / DATETIME", "NULL", "登录失败计数与临时锁定"],
            ["last_login_at / created_at", "DATETIME", "NULL / NOT NULL", "审计"],
        ],
        caption="表 5-2　users 表结构",
    )

    doc.p("<b>auth_sessions（会话）</b>：只存令牌的 SHA-256 摘要，即使数据库泄露也拿不到可用令牌。")
    doc.table(
        ["字段", "类型", "约束", "说明"],
        [
            ["id", "INTEGER", "PK", "主键"],
            ["user_id", "INTEGER", "FK → users.id, ON DELETE CASCADE, 索引", "所属账号"],
            ["token_hash", "VARCHAR(64)", "NOT NULL, UNIQUE, 索引", "sha256(令牌明文)"],
            ["expires_at", "DATETIME", "NOT NULL, 索引", "过期时间（默认 12 小时）"],
            ["created_at", "DATETIME", "NOT NULL", "签发时间"],
        ],
        caption="表 5-3　auth_sessions 表结构",
    )

    doc.p("<b>app_settings（配置）</b>：键值对，主键是 <code>(owner_key, key)</code>，保证多空间各自的"
           "「第 1 周起始日期」「节次时间对照」互不影响。")
    doc.table(
        ["字段", "类型", "约束", "说明"],
        [
            ["owner_key", "VARCHAR(64)", "PK 之一", "所属空间"],
            ["key", "VARCHAR(64)", "PK 之一", "term_start_date / period_map / …"],
            ["value", "TEXT", "NULL", "字符串形式的值（日期为 ISO，节次表为 JSON）"],
            ["updated_at", "DATETIME", "NOT NULL", "更新时间"],
        ],
        caption="表 5-4　app_settings 表结构",
    )

    doc.h2("5.3　索引、约束与迁移")
    doc.table(
        ["类别", "设计", "原因"],
        [
            ["索引", "schedules(owner_key)、schedules(start_time)、schedules(type)",
             "列表默认按归属 + 时间范围查询，是最热的路径"],
            ["唯一约束", "users.username、users.owner_key、auth_sessions.token_hash",
             "防止重名、防止两个账号共用一个空间、防止令牌重复"],
            ["外键", "auth_sessions.user_id → users.id（CASCADE）",
             "删账号时会话自动清理，避免悬挂会话"],
            ["逻辑外键", "schedules.owner_key 不建外键",
             "匿名空间码不是账号，无法作为外键；由代码保证一致性"],
            ["迁移", "启动时检查列是否存在，缺列则 ALTER TABLE；app_settings 主键变更时重建表并搬迁数据",
             "避免引入 Alembic 的学习成本，同时保证老库能平滑升级到多空间版本"],
        ],
        caption="表 5-5　索引与迁移策略",
    )

    # ------------------------------------------------------------------ #
    doc.h1("6　接口设计")
    doc.p("接口按资源划分，统一前缀 <code>/api</code>，共 29 个。返回结构统一：成功直接返回数据对象，"
           "失败返回 <code>{detail, errors[]}</code>。所有数据接口通过 <code>X-Owner-Key</code> 或"
           "登录令牌确定数据范围；<code>/api/health</code>、<code>/api/meta</code>、"
           "<code>/api/schema/schedule</code>、<code>/api/schedules/validate</code>、<code>/api/auth/login</code> "
           "不需要归属。")
    doc.table(
        ["分组", "接口", "方法", "说明"],
        [
            ["元信息", "/api/health、/api/meta、/api/schema/schedule", "GET", "健康检查、类型与容量、JSON Schema"],
            ["提取", "/api/extract/text、/api/extract/file", "POST", "文本 / 文件 → 待确认条目"],
            ["课表", "/api/extract/timetable、/api/timetable/import", "POST", "PDF → 表格；表格 → 批量入库"],
            ["日程", "/api/schedules", "GET / POST", "按范围/类型/关键字查询；新建"],
            ["日程", "/api/schedules/{id}", "GET / PATCH / PUT / DELETE", "单条操作"],
            ["日程", "/api/schedules/bulk、bulk-delete、validate", "POST", "批量新建、批量删除、只校验"],
            ["设置", "/api/settings", "GET / PUT", "第 1 周起始日期、节次时间表"],
            ["导出", "/api/schedules/export.ics（别名 /api/export/ics）", "GET", "RFC 5545 导出"],
            ["认证", "/api/auth/login、logout、me", "POST / POST / GET", "登录、注销、当前身份"],
            ["管理", "/api/admin/users、/api/admin/users/{id}、/api/admin/stats", "GET/POST/PATCH/DELETE", "账管理与统计（仅管理员）"],
        ],
        caption="表 6-1　接口分组",
    )

    doc.h2("6.1　错误码约定")
    doc.table(
        ["状态码", "场景", "响应体", "设计考虑"],
        [
            ["400", "空间码格式非法", '{"detail":"空间码格式不正确…"}',
             "格式错误属于客户端问题，明确告知，不含任何业务数据"],
            ["401", "未登录 / 令牌无效或过期", '{"detail":"未登录或登录已过期"} + WWW-Authenticate: Bearer',
             "三种原因同一文案，避免通过文案判断账号状态"],
            ["401", "登录失败（用户不存在 / 密码错 / 被禁用）", '{"detail":"用户名或密码错误"}',
             "三种情况完全一致，防止账号枚举"],
            ["403", "已登录但角色不足", '{"detail":"权限不足"}',
             "不说明需要什么角色，也不回显自己的角色"],
            ["404", "资源不存在（仅管理员可见的范围内）", '{"detail":"账号不存在"}',
             "普通用户根本走不到这里（先被 403 拦下）"],
            ["409", "违反业务约束（如改自己的角色）", '{"detail":"不能修改自己的角色或禁用自己"}',
             "明确说明是哪条约束，属于可安全告知的信息"],
            ["422", "请求体校验失败", '{"detail":"请求数据校验失败","errors":[{loc,msg,type}]}',
             "字段级错误，前端可精确定位到输入框"],
            ["429", "登录失败次数超限", '{"detail":"尝试次数过多，请稍后再试"}',
             "防爆破；不区分账号是否存在"],
        ],
        caption="表 6-2　错误码与响应体",
    )

    doc.h2("6.2　请求与响应示例")
    doc.code(
        """POST /api/extract/text
Content-Type: application/json
X-Owner-Key: abcd2345efgh6789

{
  "text": "周三 14:00 在实验楼B205 上操作系统实验，请提前提交预习报告",
  "save": false
}

→ 200
{
  "items": [
    {
      "title": "操作系统实验",
      "type": "course",
      "start_time": "2026-12-09T14:00:00",
      "end_time": "2026-12-09T15:40:00",
      "location": "实验楼B205",
      "notes": "请提前提交预习报告",
      "pending_fields": []
    }
  ],
  "extracted_by": "heuristic",
  "warnings": []
}"""
    )

    # ------------------------------------------------------------------ #
    doc.h1("7　界面原型")
    doc.p("界面按「一屏之内完成主要任务」设计：左侧是提取入口，右侧是结果视图；"
           "手机宽度下侧栏折叠到顶部，日历自动切列表视图。三个核心界面如下。")

    doc.h2("7.1　主界面：提取 + 日历")
    doc.figure("wire_main.svg", "图 7-1　主界面原型（桌面端，普通用户视角）")
    doc.table(
        ["区域", "元素", "交互说明"],
        [
            ["顶栏", "品牌、视图切换（月历/课表）、学期设置、空间码、导出 ICS、管理员、新建日程",
             "「管理员」是唯一的登录入口，普通用户看不到「登录」字样"],
            ["左侧提取面板", "文本域、开始识别、上传文件、结果表格", "识别结果默认全部勾选，可逐条取消；勾选项才入库"],
            ["右侧日历", "FullCalendar 月/周/列表", "点空白处新建；点事件编辑；拖拽改期"],
            ["提示（toast）", "右上角浮层", "成功/失败反馈 3.6 秒自动消失，不打断操作"],
        ],
        caption="表 7-1　主界面元素",
    )

    doc.h2("7.2　课表视图：折叠与批量")
    doc.figure("wire_timetable.svg", "图 7-2　课表视图原型")
    doc.p("课表视图有三个硬性要求，都来自实际使用中的抱怨：<b>地点必须直接可见</b>（不想为看教室再点一次）、"
           "<b>同格多课不能挤成一团</b>（≥3 门折叠成「N 门课」，点击弹当日清单）、"
           "<b>必须能批量删</b>（重修退课时一次删十几条）。")
    doc.table(
        ["规则", "阈值", "表现"],
        [
            ["单元格折叠", "同格 ≥3 门课", "显示「N 门课」徽标，点击弹出该时段课程清单"],
            ["单元格直显", "同格 <3 门课", "显示课程简称 + 地点，超出用省略号"],
            ["多选", "点击「多选」进入选择态", "单元格出现勾选圈；底部出现「已选 N 条 / 删除」"],
            ["全选", "表头复选框", "全选 / 取消全选当前视图内所有条目"],
        ],
        caption="表 7-2　课表视图交互规则",
    )

    doc.h2("7.3　管理面板")
    doc.figure("wire_admin.svg", "图 7-3　账号管理面板原型（仅管理员）")
    doc.p("管理面板是一个模态面板：概览统计 → 账号表 → 新建表单。自己那一行的危险操作按钮置灰，"
           "后端另外返回 409 兜底；删除账号默认保留数据，需要显式清理才删日程。")

    doc.h2("7.4　视觉与可用性约定")
    doc.table(
        ["约定", "具体做法"],
        [
            ["配色", "蓝灰为主（#3b6cf6 强调），课程/作业/活动用不同底色区分，不用高饱和色"],
            ["字号", "正文 13px，表头 12px，辅助信息 12px 灰字；关键按钮加粗"],
            ["空状态", "无数据时给「粘贴一段文本试试」的引导，而不是空白表格"],
            ["错误提示", "定位到具体字段（如「结束时间必须晚于开始时间」），不出现「操作失败」这类废话"],
            ["移动端", "断点 720px；日历切列表视图；按钮增大到 40px 触控高度"],
        ],
        caption="表 7-3　界面约定",
    )

    # ------------------------------------------------------------------ #
    doc.h1("8　技术选型")
    doc.table(
        ["层次", "选型与版本", "选择理由", "被放弃的备选及原因"],
        [
            ["后端框架", "FastAPI 0.165.2", "自带 OpenAPI 文档与 Pydantic 校验，异步支持好，代码量小",
             "Django（过重，本项目不需要 admin/ORM 全家桶）；Flask（需自己拼校验与文档）"],
            ["数据模型", "Pydantic 2.14.4", "字段级校验 + JSON Schema 导出，前端与 LLM 共用一套契约",
             "marshmallow（与 FastAPI 集成需额外适配）"],
            ["ORM", "SQLAlchemy 2.1.10", "2.0 风格 select() 类型友好，SQLite/PG 可切换",
             "裸 sqlite3（迁移与拼 SQL 易错）；Tortoise（生态小）"],
            ["数据库", "SQLite（WAL）", "单文件、零运维、便于备份与随身携带", "PostgreSQL（个人场景过重，需额外服务）"],
            ["前端框架", "Vue 3.5.13 + Vite 6", "组合式 API 上手快，构建产物小（gzip 128 KB）",
             "React（团队无偏好时 Vue 模板更贴近 HTML）"],
            ["日历", "FullCalendar 6.1.15", "月/周/列表/交互成熟，事件模型简单",
             "自研日历（交互成本高）；Element Plus 日历（无周视图与拖拽）"],
            ["移动端", "Flutter 3.50 / Dart 3.14", "一套代码出安卓包，本地通知与文件选择生态完整",
             "React Native（本项目无 JS 移动端经验，学习成本更高）"],
            ["PDF 解析", "pypdf 7.2", "纯 Python、无系统依赖，可取文字坐标", "pdfplumber（依赖 pdfminer.six，体积大）；Poppler（需外部二进制）"],
            ["docx", "python-docx", "段落与表格都能读，纯 Python", "反解 OOXML（重复造轮子）"],
            ["大模型", "OpenAI 兼容 Chat Completions（DeepSeek 等）", "可换服务商，不绑定单一厂商；支持 response_format",
             "厂商专用 SDK（锁定）；本地模型（演示机无 GPU）"],
            ["测试", "pytest 9.2 + httpx TestClient", "与 FastAPI 天然配合，接口级测试写起来短",
             "unittest（样板代码多）"],
            ["部署", "uvicorn 单进程 + 静态托管", "一条命令，适合学生机器", "Docker（增加环境门槛）；Nginx（演示不需要）"],
            ["公网演示", "cloudflared quick tunnel", "免注册、免账号、断即失效", "ngrok（需登录与配额）；frp（需自备服务器）"],
        ],
        caption="表 8-1　技术选型与取舍",
    )
    doc.p("选型遵循两条硬约束：<b>优先宽松协议</b>（本项目依赖全部为 MIT / BSD / Apache-2.0 / ISC，无 GPL/AGPL），"
           "以及<b>不引入需要系统级依赖的东西</b>（不装 Poppler、不装数据库服务、不需要 GPU），"
           "保证换一台干净的 Windows/Mac 也能跑起来。")

    # ------------------------------------------------------------------ #
    doc.h1("9　大模型 / 智能体方案")
    doc.p("本项目的智能部分不是「必须联网才能用」的装饰，而是一个可插拔的两级方案："
           "规则引擎保证任何时候都能用，大模型在配置后提升复杂文本的理解质量。两者输出同一个 JSON 契约。")

    doc.h2("9.1　为什么不做成纯大模型")
    doc.table(
        ["维度", "纯大模型", "本项目：规则 + 可选大模型"],
        [
            ["可用性", "没网/没 Key 就完全不可用", "离线可用，Key 只是增强"],
            ["确定性与可测性", "同一输入可能不同输出，难写断言", "规则路径可写死断言，183 个用例可回归"],
            ["成本", "每次粘贴都计费", "简单文本（占多数）走规则，零成本"],
            ["延迟", "受网络影响，通常 1～3 s", "规则路径 2.2 ms"],
            ["隐私", "整段文本出机器", "默认不出机器；配置后也只发当前这段文本"],
        ],
        caption="表 9-1　方案权衡",
    )

    doc.h2("9.2　提示词与输出契约")
    doc.p("提示词的核心不是「让模型更聪明」，而是「让模型不许编」。系统提示里明确三条：只输出 JSON、"
           "缺失字段留 null、时间必须是可解析的 ISO 格式且不得推测未提及的信息。")
    doc.code(
        """你是日程抽取器。把用户文本中的课程、作业、任务、考试、活动抽成 JSON。
规则：
1) 只输出一个 JSON 对象，不要解释、不要 Markdown 代码块；
2) 字段：title、type、start_time、end_time、location、notes；
   type ∈ {course, homework, task, exam, activity, other}；
3) 文本没有提到的信息一律填 null，绝对不要推测或补默认值；
4) 时间格式 YYYY-MM-DDTHH:MM:SS；只给日期没有时间时，end_time 也填 null；
5) 相对时间（周三、下周一、明天）按给定的“今天”与“第 1 周起始日期”换算；
6) 一个文本可能包含多条，全部放进 items 数组。"""
    )
    doc.p("调用侧做了三重容错，因为真实模型经常不完全守规矩：")
    doc.ol([
        "先尝试 <code>response_format={\"type\":\"json_object\"}</code>；若服务端不支持该参数，自动关闭后重试一次；",
        "从返回文本中截取第一个 <code>{...}</code> 区间，剥掉 Markdown 代码围栏；",
        "修复常见 JSON 瑕疵（尾逗号、单引号、中文引号），仍失败则抛错并降级到规则引擎——"
        "保证用户拿到的要么是结构化结果，要么是明确失败，而不是半截数据。",
    ])

    doc.h2("9.3　降级与可观测")
    doc.p("降级是显式的：<code>/api/meta</code> 返回 <code>llm_enabled</code>，界面顶栏据此显示"
           "「大模型已启用」或「本地规则提取」，每条日程的 <code>extracted_by</code> 记录实际路径。"
           "这样排查「为什么这次识别得不好」时，能立刻判断是规则引擎能力不够，还是大模型没被调用。")

    doc.h2("9.4　规则引擎在做什么")
    doc.p("规则引擎不是简单正则，它做了四件事：<b>类型判定</b>（关键词 + 上下文，如「截止」→ homework）、"
           "<b>时间归一</b>（中文时刻、节次、「周三/下周三/本周三」、日期区间）、"
           "<b>地点抽取</b>（楼名/教室号模式）、<b>标题清洗</b>（把时间地点片段从原文里剔除，剩下的才是标题）。"
           "其中标题清洗最容易出错——早期版本会把整段通知当成标题，后来改成「先剔除已识别片段，再取主干行」，"
           "并补了一条「文档首行是标题时不要当日程」的用例。")

    doc.h2("9.5　后续：往智能体方向演进的空间")
    doc.ul([
        "<b>工具调用</b>：把「查空闲时段」「建日程」「改期」做成函数，让模型编排多步操作（如「把这周的课都推到下周」）；",
        "<b>检索增强</b>：把历史通知存成向量库，回答「上次实验报告什么时候交的」；",
        "<b>多模态</b>：课表截图走 OCR + 版面分析，复用现有坐标还原逻辑。",
        "本期的取舍是：先把「单轮抽取」做到确定性可控，再谈多步编排。",
    ])

    # ------------------------------------------------------------------ #
    doc.h1("10　安全设计")
    doc.table(
        ["威胁", "场景", "对策", "验证方式"],
        [
            ["越权访问管理接口", "普通用户拿到令牌后直接调 /api/admin/*", "路由级 require_admin，先鉴权再执行业务",
             "6 个管理接口对普通用户均 403；非法请求体也先 403"],
            ["伪造数据归属", "改 X-Owner-Key 读别人数据", "登录后数据范围取自账号，忽略该请求头", "带伪造头查询仍只返回自己的数据"],
            ["账号枚举", "用登录报错区分「用户不存在」与「密码错」",
             "三种失败同一 401 文案；账号不存在时也执行一次哈希计算", "对比两种请求的状态码与响应体完全一致"],
            ["口令泄露", "数据库被拷走", "PBKDF2-HMAC-SHA256，24 万次迭代 + 16 字节随机盐",
             "库中只有哈希；盐逐用户不同"],
            ["令牌泄露", "数据库被拷走", "只存 sha256 摘要；改密码/禁用/改角色即撤销全部会话", "改密后旧令牌 401"],
            ["暴力破解", "反复试密码", "5 次失败锁定 5 分钟，429 且文案不含账号信息", "连续 5 次错误后正确密码也返回 429"],
            ["公网裸奔", "隧道地址被转发", "访问密码门禁（同源 cookie）+ 独立演示库", "未通过者只见密码页；接口 401"],
            ["开放重定向", "门禁的 next 参数指向外站", "只接受站内相对路径，拒绝 // 与外站 URL", "next=https://evil.com 被重写为 /"],
            ["误删数据", "批量删除误操作 / 演示脚本写错库", "批量删除只删自己 id；演示实例独立库；删账号默认保留数据",
             "跨空间批量删除不影响他人；演示库与真实库分离"],
        ],
        caption="表 10-1　威胁与对策",
    )
    doc.note(
        "有一处刻意的「不安全」：门禁 cookie 没有加 Secure 标记。原因是本地调试走 http，"
        "加了 Secure 会导致 http 下拿不到 cookie。生产部署若只走 https，应当打开该标记——"
        "这条差异写在了 gate.py 的注释里，避免后来者误以为是遗漏。",
        kind="warn",
        title="已知取舍：",
    )