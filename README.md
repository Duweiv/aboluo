# 文本日程提取系统

把一段杂乱的文字（课程表、作业通知、会议安排）变成结构化日程，并在**网页**和**安卓 App** 两端管理、提醒、导出。

三端共用一套接口：**FastAPI 后端** 负责提取与存储，**Vue + FullCalendar** 负责桌面/移动浏览器，**Flutter** 负责安卓原生体验（文件选择、系统通知、离线缓存）。

```
             ┌──────────────────────────┐
  粘贴文本 ──▶│  /api/extract/text       │
  上传文件 ──▶│  /api/extract/file       │──▶ 大模型（OpenAI 兼容）
             └────────────┬─────────────┘       │ 失败/未配置
                          │                     ▼
                          │              规则引擎（正则+节次表）
                          ▼
             ┌──────────────────────────┐
             │  Pydantic 严格校验        │  ← extra="forbid"、时间范围、
             │  （与入库同一套规则）      │     类型枚举、提醒上限
             └────────────┬─────────────┘
                          ▼
        ┌────────────────────────────────────┐
        │  SQLite / SQLAlchemy  (Schedule)   │
        └───────┬────────────────────┬───────┘
                │                    │
      /api/schedules CRUD      /api/schedules/export.ics
                │                    │
        ┌───────▼────────┐    ┌──────▼───────┐
        │ Vue 网页端      │    │ Flutter App  │
        │ FullCalendar    │    │ 月历+通知+缓存│
        └────────────────┘    └──────────────┘
```

## 一、功能总览

| 能力 | 网页端 | 安卓 App | 后端 |
| --- | --- | --- | --- |
| 粘贴文本提取 | ✅ | ✅ | ✅ `/api/extract/text` |
| 上传文件提取 | ✅ txt/docx/pdf | ✅ 本地文件选择 | ✅ `/api/extract/file` |
| 提取结果预览与勾选 | ✅ | ✅ | 返回 `items` / `rejected` / `warnings` |
| 日历展示 | 月/周/列表（FullCalendar） | 自绘月视图 + 当日列表 | 时间窗过滤 |
| 新建/编辑/删除 | ✅ 弹窗 | ✅ 底部弹层 | ✅ CRUD + 批量 |
| 拖拽改时间 | ✅ 拖拽 + 拉伸 | 通过编辑弹层 | `PATCH` 局部更新 |
| 提醒开关与提前量 | ✅ 浏览器通知 | ✅ 系统本地通知 | 字段存储 + `remind_at` |
| ICS 导出 | ✅ 下载 | ✅ 落盘 + 系统分享 | RFC 5545 生成 |
| 离线可用 | 浏览器缓存（只读） | ✅ 本地缓存 + 已排期通知 | — |
| JSON 校验 | ✅ 保存前校验 | ✅ 保存前校验 | ✅ `/api/schedules/validate` |
| 无 API Key 也能用 | ✅ | ✅ | ✅ 规则引擎兜底 |

## 二、快速开始

### 1) 后端（必须先启动）

```bash
cd backend
python -m venv .venv
# Windows: .venv\Scripts\Activate.ps1
# macOS/Linux: source .venv/bin/activate
pip install -r requirements.txt
copy .env.example .env      # 可选：填入 LLM_API_KEY 启用大模型
uvicorn app.main:app --reload --host 0.0.0.0 --port 8000
```

打开 <http://127.0.0.1:8000/docs> 可看到全部接口。

### 2) 网页端

```bash
cd web
npm install
npm run dev        # http://localhost:5173（/api 已代理到 8000）
```

想只跑一个进程？构建后由后端托管：

```bash
cd web && npm run build     # 生成 web/dist
# 重启后端，然后访问 http://127.0.0.1:8000/
```

### 3) 安卓 App

```bash
cd app
flutter pub get
flutter run                 # 需 JDK 17 + Android SDK
```

App 内「设置 → 后端地址」：
- 模拟器：`http://10.0.2.2:8000`（默认）
- 真机：`http://<电脑局域网IP>:8000`，或 `adb reverse tcp:8000 tcp:8000` 后用 `http://127.0.0.1:8000`

打包：`flutter build apk --release` → `build/app/outputs/flutter-apk/app-release.apk`。

各端细节见 [backend/README.md](backend/README.md)、[web/README.md](web/README.md)、[app/README.md](app/README.md)。

## 三、配置大模型

后端支持任意 OpenAI 兼容的 `/chat/completions`（DeepSeek、OpenAI、Moonshot、vLLM、Ollama 兼容层）：

```ini
LLM_BASE_URL=https://api.deepseek.com
LLM_API_KEY=sk-xxxxxxxx
LLM_MODEL=deepseek-chat
```

- **配了 Key**：走大模型，`response_format={"type":"json_object"}`，超时/5xx 自动重试一次；输出做宽松解析（去 ```json 围栏、修尾逗号、截取 JSON 片段）。
- **没配 Key**：自动降级到规则引擎，并在 `warnings` 里说明，接口结构与返回格式完全一致。
- **模型挂了**：同样自动降级，不会 500。

## 四、核心设计

### 数据模型

`Schedule`：`id`、`title`、`type`、`start_time`、`end_time`、`location`、`notes`、
`remind_enabled`、`remind_minutes`、`source_snippet`、`source_filename`、`extracted_by`、`created_at`、`updated_at`。

响应里额外计算 `duration_minutes`、`type_label`、`remind_at`（只读，提交时会被 `extra="forbid"` 拒绝）。

类型：`course / homework / task / exam / activity / other`，接受中文别名（课程/作业/任务/考试/活动）。

### 时间约定（重要）

- 全部使用**本地朴素时间**（默认 `Asia/Shanghai`），数据库存不带时区的 `DATETIME`。
- 入参接受 `2025-11-18 10:00`、`2025-11-18T10:00:00`、`2025-11-18`、带时区 ISO 串；**带时区会先转成本地时间再去掉时区**。
- 日历查询（`?start=&end=`）同样先归一化——否则 SQLite 会按字符串比较，出现"范围内明明有日程却查不到"。
- ICS 导出用 floating local time（不带 `Z`），配合 `X-WR-TIMEZONE`，导入手机日历不会偏移。

### 校验规则

`title` 1–200 字；`end > start` 且跨度 ≤ 31 天；`remind_minutes` 0–10080；
请求模型全部 `extra="forbid"`；错误统一返回 `{detail, errors:[{loc,msg,type}]}`，
前端把它渲染成"字段：原因"。

### 课表 PDF 解析（为什么不走"提取文本"）

教务系统导出的课表是 **7 列 × 若干节次行的网格**，一门课属于星期几只体现在**绘制坐标**上。
`extract_text()` 与手工复制都只按内容流顺序取文字，列信息会彻底丢失——这是"复制进去读不对"的根本原因。

`POST /api/extract/timetable` 的做法：

1. `visitor_text` 取每个文本片段的 `(x, y)`；
2. 用表头「星期一…星期日」的 x 坐标算出 7 个列区间（兼容 `周一`/`礼拜一`/`周天` 等写法）；
3. 每列文字按 y 从上到下拼接，跨页续排的课程也能接上；
4. 按 `(x-y节)…学分:x.x` 的固定结构切出一门门课，抽取 周次 / 教室 / 教师 / 教学班 / 校区；
5. 输出「待核对表格」，`pending` 里列出所有缺失字段。

两条硬规则：

- **时间不猜**：课表只标了节次（第 3-4 节）时，`start_time/end_time` 返回 `null` 并标记待确认，除非调用方传入 `period_map`（节次→钟点对照）；
- **周次不猜**：只解析成 `week_start/week_end/week_parity`，换算公历日期必须有"第 1 周起始日期"，缺了就返回 `week_date` 提示而不是编日期。

网页端与 App 端的行为一致：

- 顶部「月历 / 课表」切换；`?view=timetable` 可直接打开课表视图；
- 课表行**由数据中的实际时段生成**，不做节次对齐；
- **上课地点直接显示在格子里**：<3 门课时第二行就是完整教室；≥3 门课时数量下方列出该格所有教室（同教室只出现一次），不用点进弹窗；
- 同格 ≥3 门课的数量徽标仍保留（点开可看完整详情），但地点不再折叠；没有教室时显示「地点待确认」；
- <3 门显示简写课程名 + 地点两行；
- 多选 → 全选/取消全选 → 批量删除（`POST /api/schedules/bulk-delete`）；
- 学期设置里填"第 1 周的周一"，未填时所有周次日期显示【待确认】。

### 时间怎么补齐

课表 PDF 里只有"第 3-4 节"，没有钟点，所以时间必须由**你学校的作息表**提供，程序不猜。三步：

1. **学期设置 → 第 1 周的周一**：把"1-16 周"换算成公历日期所需的锚点；
2. **学期设置 → 节次时间对照**：每行一条，如 `3-4 10:00-11:40`（键可写单个节次 `5 14:00-14:45`）。
   保存到 `app_settings.period_map`，解析课表时后端自动套用；格式写错会指出第几行；
3. **重新解析课表 PDF** → 表格里的时间列自动补齐 → 点「导入到日历（N 门）」，
   后端按 `第 1 周周一 + (周次-1)×7 + (星期-1)` 展开成一条条具体日程。

没配对照表时：`start_time/end_time` 保持 `null` 并标 `pending`，导入会**逐行跳过并说明原因**（"时间待确认"），
不会插入任何占位时间。重复导入是幂等的：同 `title + 开始时间` 已存在则计入 `duplicates`，不重复写入。

**上课地点是硬性字段**：课表行没有可用教室（含教务系统的"未排地点"占位）时直接跳过并说明原因，
不会生成一条"没有教室"的课程——那种日程导进日历也没法去上。

### 多人共用：空间码

把网址发给别人时，需要每个人只看到自己的日程。实现方式是**浏览器空间码**，不是注册登录：

- 网页第一次打开时本地生成一串 16 位随机码（`localStorage['schedule.ownerKey']`），
  之后每个请求都带 `X-Owner-Key` 头；后端按它过滤/写入，彼此看不到对方的日程；
- 学期设置（第 1 周起始日期、节次时间对照）也按空间码各存各的——锚点属于个人输入；
- 点顶栏「**空间码**」可以看到并复制自己的码；换手机/换浏览器/清缓存前先存下来，填回去即可找回；
- App 端在「设置 → 空间码」填同一串码，就能和网页看到同一份数据；
- 不带头 = `default` 空间，兼容早期没配过空间码的客户端与单元测试；
- 码的格式限 `[A-Za-z0-9_-]{4,64}`，非法直接 400，不会把奇怪字符串写进归属字段。

**这不是密码**：谁拿到这串码，谁就能看到那个空间的日程。所以别把码发群，把它当"钥匙"保管。
想真正防止别人看，需要给隧道加一层访问控制（Cloudflare Access 或反向代理 Basic Auth），本项目不自带。

### 活动名称与地点

活动类通知经常写成「【活动】10月22日 15:00 …」或「活动：社团招新 …」，名字很容易被标签吃掉。规则：

- `【活动】/（会议）/[讲座]` 这类方括号标签、以及 `活动：`、`活动 ` 前缀都会被剔除，剩下的才是名称；
- "运动会/晚会/演出/展览/沙龙/论坛/典礼/招新/团建"等词也判为活动（不只是含"活动"二字）；
- 地点支持「地点：」「场地：」显式标注，也支持 图书馆/报告厅/操场/**活动中心/广场/食堂** 等场地后缀；
- 原文没写地点时 `location` 保持 `None`，不编造。

### 粘贴区清理

识别完成后是否清空粘贴区由用户决定：**默认关闭**，第一次往输入框里录文本时询问一次，
选择存进 `localStorage`（`schedule.clearPasteOnSuccess`），之后可在输入框下方随时改。

### 提取管线

1. 文档解析：`txt`（utf-8/gb18030/gbk/big5 多编码尝试）、`docx`（段落 + 表格，单元格用 ` | ` 连接）、`pdf`（pypdf，无文本层时明确返回 422 提示"扫描件需 OCR"）。
2. 大模型抽取：系统提示词约束"只输出 JSON、不编造、缺失补默认值"；用户提示词给出基准日期与字段说明。
3. 归一化：字段别名映射、时间补全、`end<=start` 按类型默认时长纠正、提醒裁剪、超量截断。
4. 规则兜底：日期（`11月18日`/`周一`/`下周三`/`今天`/`明天`）、时间区间、`第3-4节` 节次表、`截止…` 转截止事件、类型关键词、地点抽取。
5. 严格校验后才入库，非法项进入 `rejected` 并给出原因，不会污染日历。

### 提醒

- 网页端：`Notification` API，页面每 30 秒扫描到点提醒（需页面保持打开）。
- App 端：`flutter_local_notifications` + `timezone`，把未来提醒排进系统闹钟；重启后由 `BOOT_COMPLETED` 广播恢复；使用非精确闹钟以避开 `SCHEDULE_EXACT_ALARM` 权限。

## 五、接口一览

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/api/health` | 健康检查 |
| GET | `/api/meta` | 应用名/版本/时区/类型/引擎状态 |
| GET | `/api/schema/schedule` | `ScheduleCreate` 的 JSON Schema |
| POST | `/api/extract/text` | 文本提取 |
| POST | `/api/extract/file` | 文件提取（multipart） |
| POST | `/api/extract/timetable` | **课表 PDF 解析**（按坐标还原星期列/节次，输出待核对表格） |
| POST | `/api/timetable/import` | **课表展开导入**（周次 × 星期 × 钟点 → 一条条日程） |
| GET/POST | `/api/schedules` | 列表（`start/end/type/keyword/limit/offset`）/ 新建 |
| GET/PATCH/PUT/DELETE | `/api/schedules/{id}` | 单条操作 |
| POST | `/api/schedules/bulk` | 批量新建 |
| POST | `/api/schedules/bulk-delete` | 批量删除 |
| POST | `/api/schedules/validate` | 只校验不入库 |
| GET/PUT | `/api/settings` | 应用配置（第 1 周起始日期；未配置时周次一律【待确认】） |
| GET | `/api/schedules/export.ics` | 导出 ICS（别名 `/api/export/ics`） |
| POST | `/api/auth/login` | 登录，返回 `token`（放 `Authorization: Bearer <token>`） |
| POST | `/api/auth/logout` | 注销当前令牌（立即失效） |
| GET | `/api/auth/me` | 当前身份（用户名、角色） |
| GET/POST | `/api/admin/users` | **仅管理员**：账号列表 / 新建账号 |
| PATCH/DELETE | `/api/admin/users/{id}` | **仅管理员**：改角色·禁用·重置密码 / 删除账号 |
| GET | `/api/admin/stats` | **仅管理员**：账号数、管理员数、日程总数、活跃会话 |

> 除 `/api/health`、`/api/meta`、`/api/schema/schedule`、`/api/schedules/validate`、`/api/auth/login` 外，
> 涉及数据的接口都读请求头 `X-Owner-Key`（空间码）决定归属；不带头落到 `default` 空间。
> **登录后**数据范围改由账号决定，`X-Owner-Key` 被忽略（伪造无效）。

## 五之二、账号与角色权限（RBAC）

系统有两层身份，按需选用：

| 层 | 标识 | 用途 |
| --- | --- | --- |
| 账号（可选） | `Authorization: Bearer <token>` | 有角色之分，能进管理接口 |
| 空间码（匿名） | `X-Owner-Key` | 点开即用、分享给同学；没有角色概念 |

### 角色

| 角色 | 能做什么 | 不能做什么 |
| --- | --- | --- |
| `admin` | 日程接口 + `/api/admin/*` 全部管理接口 | — |
| `user` | 只有日程接口（增删改查、提取、导出、设置） | 任何 `/api/admin/*`（即使登录成功也 403） |

判定集中在 `deps.require_admin`：管理路由用 `dependencies=[Depends(require_admin)]` 在**进入函数前**拦截，
业务代码里不再写角色判断，避免漏判。

### 错误码与文案（固定，不泄露额外信息）

| 场景 | 码 | 响应体 |
| --- | --- | --- |
| 没带令牌 / 令牌无效 / 已过期 | 401 | `{"detail":"未登录或登录已过期"}` + `WWW-Authenticate: Bearer` |
| 用户名不存在 / 密码错 / 账号被禁用 | 401 | `{"detail":"用户名或密码错误"}`（三种情况完全一致，防账号枚举） |
| 连续失败 5 次 | 429 | `{"detail":"尝试次数过多，请稍后再试"}` |
| 已登录但角色不够 | 403 | `{"detail":"权限不足"}`（不提需要什么角色、也不回显自己的角色） |
| 管理员访问不存在的账号 | 404 | `{"detail":"账号不存在"}`（此时已过鉴权，不构成泄露） |

普通用户请求 `/api/admin/users/999999` 与 `/api/admin/users/1` 得到的都是同一个 403，
无法用"404 还是 403"探测账号是否存在。

### 网页端怎么用：默认普通用户，管理员入口藏在界面里

打开网址**直接就是普通用户界面**（日历 / 课表 / 粘贴识别），不需要账号密码，右上角也只有
「学期设置」「空间码」「导出 ICS」这些日常按钮，再加一个低调的「管理员」入口。

| 状态 | 顶栏右侧多出什么 | 点它 |
| --- | --- | --- |
| 默认（普通用户） | 「管理员」 | 弹出**管理员登录**，输账号密码 |
| 管理员已登录 | `admin · 管理员`、「账号管理」、「退出」 | 「账号管理」回到管理面板；「退出」回到普通用户界面 |

流程细节：

* **登录成功即进入管理界面**——弹窗自动关闭并打开「账号管理」面板，不用再找入口；
* **普通账号走这个入口会被拒绝**：输入正确密码也不行，提示"该账号不是管理员，无法进入管理界面"，
  刚拿到的令牌立刻作废，界面留在普通用户态；
* 管理员登录后数据范围切到账号自己（实测日历显示该账号的 217 条，不再用空间码）；
* 退出后回到匿名空间码范围，令牌从 `localStorage['schedule.authToken']` 删除；
* 令牌失效或被注销时，只有**确实带了令牌**的那次请求收到 401 才会清令牌——输错密码不会把已登录状态踢掉。

> Flutter App 目前没有管理员入口，仍走空间码（匿名）这条路；需要的话按同样的接口接。

### 管理员「账号管理」面板

管理员在普通用户界面里点「管理员」登录后，自动进入这个面板（普通用户看不到入口，接口层也会 403）：

| 区域 | 能做什么 |
| --- | --- |
| 概览 | 账号数 / 可用管理员数 / 已禁用数 / 日程总数 / 活跃会话 |
| 账号表 | 用户名、角色、状态、最近登录时间；自己那一行标「我」 |
| 行操作 | 设为管理员 / 降为普通、禁用 / 恢复、改密码、删除 |
| 新建 | 用户名 + 密码 + 角色（弱密码会被后端 422 拒绝并显示原因） |

界面上的限制和后端一致（按钮对「我」这一行置灰，后端仍会独立返回 409 兜底）：

* 不能改自己的角色、不能禁用自己、不能删自己；
* 系统始终保留至少一个可用管理员；
* 改角色 / 禁用 / 改密码后，该账号的旧登录状态**立即失效**；
* 删除账号默认保留其日程数据（界面上会再确认一次）。

### 首次使用

```powershell
cd backend
# 方式一：指定账号密码（推荐）
.\.venv\Scripts\python.exe tools\create_admin.py --username admin --password "你的强密码"

# 方式二：什么都不配直接启动——系统用 ADMIN_USERNAME / ADMIN_PASSWORD 建管理员，
# 密码留空则随机生成并在日志里打印一次

# 忘记密码且没有其他管理员时，在服务器上直接重置（旧令牌立即失效）
.\.venv\Scripts\python.exe tools\create_admin.py --username admin --password "新密码" --reset

# 查看现有账号
.\.venv\Scripts\python.exe tools\create_admin.py --list
```

```powershell
# 登录拿令牌
curl.exe -sS -X POST http://127.0.0.1:8000/api/auth/login `
  -H "Content-Type: application/json" -d "{\"username\":\"admin\",\"password\":\"你的密码\"}"

# 带令牌访问管理接口
curl.exe -sS http://127.0.0.1:8000/api/admin/stats -H "Authorization: Bearer <token>"
```

### 相关配置（`backend/.env` 或环境变量）

| 变量 | 默认 | 说明 |
| --- | --- | --- |
| `ADMIN_USERNAME` | `admin` | 首次启动创建管理员用；已有管理员时无效 |
| `ADMIN_PASSWORD` | 空 | 留空 = 随机生成并打印一次，避免默认弱口令 |
| `AUTH_TOKEN_TTL_HOURS` | `12` | 令牌有效期 |
| `AUTH_MAX_FAILURES` | `5` | 连续失败几次进入锁定 |
| `AUTH_LOCK_SECONDS` | `300` | 锁定时长 |
| `REQUIRE_AUTH` | `false` | 设为 `true` 后**所有数据接口**都必须登录（关闭匿名空间码） |
| `GATE_PASSWORD` | 空 | 公网临时分享用的访问密码；设了就整站要密码才能进（见下方"访问门禁"） |
| `GATE_SECRET` | 空 | 门禁 cookie 的签名密钥；留空则用密码派生，改密码=旧 cookie 失效 |

### 访问门禁（公网临时分享）

`GATE_PASSWORD` 设上之后，除 `/api/health` 外所有请求都要先过密码页：

| 请求 | 结果 |
| --- | --- |
| 浏览器打开任意页面 | `303 → /__gate`，一个极简密码页（样式内联，不依赖被挡住的静态资源） |
| 密码错 | 页面提示"密码不正确"；连续 5 次锁 5 分钟 |
| 密码对 | 写 HttpOnly cookie（7 天，`SameSite=Lax`），回到原页面 |
| 未通过的 `/api/*` | `401 {"detail":"需要访问密码"}` |
| 伪造 cookie | 401（值是 `HMAC(secret)`，改不了） |

比 Cloudflare Access 的邮箱验证码更可靠：同源 cookie，微信/QQ 内置浏览器也能过，
发给同学一个密码就能用，不依赖邮件投递。

### 安全设计要点

* 密码用 PBKDF2-HMAC-SHA256（24 万次迭代 + 每用户随机盐），库里只有哈希；
* 令牌只存 SHA-256 摘要，明文只在登录响应里出现一次；改密码 / 禁用 / 改角色后旧令牌全部失效；
* 登录失败对"用户不存在"也走一遍哈希计算，避免用响应时间判断账号是否存在；
* 管理员不能改自己的角色、禁用自己、删除自己（防自锁）；系统始终至少保留一个可用管理员；
* 删除账号默认保留其日程数据，需显式 `?purge=true` 才清理，避免误删。

## 六、验证记录

| 项 | 结果 |
| --- | --- |
| 后端单元/接口测试 | `pytest tests -q` → **183 passed**（含 `test_spaces.py` 空间隔离 6 例、`test_auth_rbac.py` 角色权限 34 例） |
| 端到端冒烟（真实 HTTP） | `python tools/smoke_test.py` → 9 步全通过：提取 11 条 → 入库 → 过滤 → 更新 → 非法校验被拒 → ICS 5979 字节 11 个 VEVENT |
| 网页端构建 | `npm run build` → 33 modules，JS 370KB（gzip 118KB） |
| 网页端运行 | 无头浏览器渲染校验：桌面月视图 4 条日程、手机宽度自动切列表视图并正确显示 |
| 网页端登录态（Node 直跑客户端封装） | 16/16 通过：错误密码文案一致、令牌写入、登录后读到 217 条、伪造空间码无效、退出/失效令牌自动清理、匿名空间码仍可用 |
| 管理员入口端到端（无头 Edge + CDP 真实点击） | 17/17 通过：默认普通界面、无「账号管理/退出」、点「管理员」出登录框、错密码不关窗、正确密码直接进管理面板、关闭后仍是管理员态且日历有数据、退出后回普通界面且令牌清除 |
| 普通账号被拒（无头 Edge + CDP） | 7/7 通过：普通账号输对密码也提示"不是管理员"、不进面板、令牌作废、页面留在普通界面 |
| 访问门禁 | 9/9 通过：页面跳登录页、接口 401、健康检查放行、错密码拒绝、对密码发 cookie、伪造 cookie 拒绝、开放重定向拦截、暴力尝试锁定、未设密码时不启用 |
| 管理面板接口（Node 直跑客户端封装） | 26/26 通过：6 个管理接口对普通用户全部 403 且文案只有「权限不足」、非法请求体同样先 403、越权请求无副作用、自我保护 409、改角色/禁用/改密后旧令牌失效、删除后 404、真实数据仍 217 条 |
| 网页端渲染校验（无头 Edge） | 新 bundle 生效，「登录」按钮渲染，空间码入口保留 |
| Flutter 静态检查 | `flutter analyze` → **No issues found** |
| Flutter 单元测试 | `flutter test` → **9 passed** |
| 安卓 APK 构建 | `flutter build apk --debug` / `--release` 均成功；release 包 55.2 MB |
| APK 产物核验（aapt2） | 包名 `com.example.schedule_extract_app`，application-label `文本日程`，minSdk 24 / targetSdk 36 / compileSdk 36，含 `INTERNET`、`POST_NOTIFICATIONS`、`RECEIVE_BOOT_COMPLETED`、`VIBRATE` 与两个通知 receiver |

构建产物：`dist/schedule-extract-release.apk`（脚本/安装包，非源码，已在 `.gitignore` 中排除）。
注意该包使用 Flutter 模板的 debug 签名，仅供安装验证，正式发布需自签。

## 七、目录结构

```
schedule-extract/
├── backend/                 # FastAPI 服务
│   ├── app/{routers,services,utils}/
│   ├── tests/               # 172 个测试（含空间隔离、角色权限）
│   ├── tools/smoke_test.py
│   └── requirements.txt
├── web/                     # Vue 3 + Vite + FullCalendar
│   └── src/{components,api,utils}/
├── app/                     # Flutter 安卓客户端
│   ├── lib/{models,services,screens,widgets,theme,utils}/
│   ├── test/
│   └── android/
├── samples/                 # 示例文本与导出的 ICS
└── dist/                    # 构建产物（APK，不入库）
```

## 八、开源参考与适配说明

选型原则：优先 MIT，其余全部为 BSD / Apache-2.0 / ISC 这类同等宽松协议；**没有引入任何 GPL/AGPL 依赖**。
下表均通过 GitHub API 核对过许可证（核对时间：2026-12）。

| 参考仓库 | 许可证 | 在本项目中的用法 |
| --- | --- | --- |
| [fastapi/fastapi](https://github.com/fastapi/fastapi) | MIT | Web 框架；路由分层、依赖注入、异常处理结构参考其官方教程模式 |
| [pydantic/pydantic](https://github.com/pydantic/pydantic) | MIT | 全部请求/响应模型；`extra="forbid"`、`field_validator(mode="before")`、`computed_field` 的用法参考官方文档 |
| [sqlalchemy/sqlalchemy](https://github.com/sqlalchemy/sqlalchemy) | MIT | ORM；2.0 风格的 `select()` + `DeclarativeBase` |
| [py-pdf/pypdf](https://github.com/py-pdf/pypdf) | BSD-3-Clause | PDF 文本层提取，无文本层时给出明确错误 |
| [python-openxml/python-docx](https://github.com/python-openxml/python-docx) | MIT | docx 段落与表格解析 |
| [vuejs/core](https://github.com/vuejs/core) | MIT | 网页端框架（Composition API + `<script setup>`） |
| [vitejs/vite](https://github.com/vitejs/vite) | MIT | 构建与 `/api` 代理配置 |
| [fullcalendar/fullcalendar](https://github.com/fullcalendar/fullcalendar) | MIT | 日历视图与拖拽/拉伸交互；注意其 Vue 适配器**只接受 `options` 一个 prop**，`events` 必须放进 `options` |
| [adamgibbons/ics](https://github.com/adamgibbons/ics) | ISC | 参考其 ICS 属性组合与 `VALARM` 写法；本项目按 RFC 5545 用 Python 重写，未复制代码 |
| [ics-py/ics-py](https://github.com/ics-py/ics-py) | Apache-2.0 | 参考其 75 octet 折行与文本转义的实现思路 |
| [dart-lang/http](https://github.com/dart-lang/http) | BSD-3-Clause | Flutter 网络层 |
| [MaikuB/flutter_local_notifications](https://github.com/MaikuB/flutter_local_notifications) | BSD-3-Clause | 本地通知；`zonedSchedule` 的必需参数、manifest 里两个 receiver 的写法参考其文档 |
| [miguelpruivo/flutter_file_picker](https://github.com/miguelpruivo/flutter_file_picker) | MIT | 安卓本地文件选择（`withData: true` 直接拿字节） |
| [fluttercommunity/plus_plugins](https://github.com/fluttercommunity/plus_plugins) | BSD-3-Clause | `share_plus` 分享导出的 `.ics` |
| [srawlins/timezone](https://github.com/srawlins/timezone) | BSD-2-Clause | `TZDateTime`，为 `zonedSchedule` 提供时区时间 |
| [aleksanderwozniak/table_calendar](https://github.com/aleksanderwozniak/table_calendar) | Apache-2.0 | 仅参考月历的交互与视觉设计；本项目为避免额外原生依赖，用 `MonthGrid` 自绘（未使用其代码） |

适配说明：以上均按本项目的数据结构重新实现或封装，只借鉴接口形状与边界处理思路，没有直接粘贴大段未适配代码。
具体地，ICS 生成、时间解析、规则提取、载荷清洗等核心逻辑都是本仓库自写的。

## 九、常见问题

**Q：提取不到任何日程？**
文本里至少要有一个日期或时间词（`周一`、`11月20日`、`10:00`、`截止`）。规则引擎对格式要求比大模型严格，配 `LLM_API_KEY` 后成功率会明显提高。

**Q：真机连不上后端？**
① 后端启动加 `--host 0.0.0.0`；② 电脑防火墙放行 8000；③ 手机与电脑同一 Wi-Fi；④ App 里填电脑局域网 IP 而非 `127.0.0.1`。

**Q：网页端改完时间，App 里没变？**
两端都读同一个后端，App 需要下拉刷新（或重进页面）才会重新拉取并重排提醒。

**Q：导出的 ICS 导入日历时间偏移？**
后端输出的是 floating local time（无 `Z`），系统按本机时区解释。若你的日历客户端强制 UTC，请在客户端侧确认时区设置，或在后端把 `TZ_NAME` 调成你的时区后重新导出。

**Q：`pytest` 报数据库目录权限错误？**
测试用 `.pytest-tmp/` 临时目录；在受限环境（如某些沙箱）里请确保该目录可写，或改用 `--basetemp` 指向可写路径。

## 十、许可证

本项目代码以 MIT 协议发布，见 [LICENSE](LICENSE)。
第三方依赖的许可证见上表；`flutter_local_notifications` 在仓库根目录未放置 LICENSE 文件，
其 pub.dev 页面标注为 BSD-3-Clause，使用前请以包内声明为准。