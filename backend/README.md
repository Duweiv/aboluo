# 后端服务（FastAPI）

文本 → 日程的核心服务：文本/文件解析、大模型抽取、规则兜底、日程 CRUD、JSON 校验、ICS 导出。

## 1. 运行

```bash
cd backend

# 1) 建虚拟环境（Python 3.10+，推荐 3.11/3.12）
python -m venv .venv
# Windows PowerShell:
.venv\Scripts\Activate.ps1
# macOS / Linux:
source .venv/bin/activate

# 2) 安装依赖
pip install -r requirements.txt

# 3) 配置（可选，不配也能跑：会退回本地规则提取）
copy .env.example .env      # Windows
cp .env.example .env        # macOS / Linux
# 编辑 .env，填入 LLM_API_KEY / LLM_BASE_URL / LLM_MODEL

# 4) 启动
uvicorn app.main:app --reload --host 0.0.0.0 --port 8000
```

启动后：

| 地址 | 说明 |
| --- | --- |
| <http://127.0.0.1:8000/api/health> | 健康检查 |
| <http://127.0.0.1:8000/api/meta> | 类型/模型/时区等元信息 |
| <http://127.0.0.1:8000/docs> | Swagger 交互文档 |
| <http://127.0.0.1:8000/redoc> | ReDoc 文档 |

> 若同级目录存在 `web/dist`（网页端构建产物），后端会自动把它挂到 `/`，
> 即 `http://127.0.0.1:8000/` 直接就是网页端，无需再开 Vite。

## 2. 环境变量

见 `.env.example`：

| 变量 | 默认值 | 说明 |
| --- | --- | --- |
| `LLM_BASE_URL` | `https://api.deepseek.com` | OpenAI 兼容的 `/chat/completions` 服务地址 |
| `LLM_API_KEY` | 空 | 为空则使用本地规则引擎 |
| `LLM_MODEL` | `deepseek-chat` | 模型名 |
| `LLM_TIMEOUT` | `90` | 单次请求超时（秒） |
| `LLM_MAX_INPUT_CHARS` | `12000` | 超长文本截断阈值 |
| `DATABASE_URL` | `sqlite:///./data/schedule.db` | 换成 PostgreSQL 只需改这里 |
| `CORS_ORIGINS` | `*` | 允许的前端来源，逗号分隔 |
| `TZ_NAME` | `Asia/Shanghai` | 业务时区 |
| `MAX_UPLOAD_BYTES` | `8388608` | 上传大小上限（8MB） |

任意 OpenAI 兼容服务都可用（DeepSeek / OpenAI / Moonshot / 本地 vLLM / Ollama 的 `/v1` 兼容层）。

## 3. 接口

| 方法 | 路径 | 说明 |
| --- | --- | --- |
| GET | `/api/health` | 健康检查 |
| GET | `/api/meta` | 应用名、版本、时区、类型选项、是否启用大模型 |
| GET | `/api/schema/schedule` | `ScheduleCreate` 的 JSON Schema（表单可据此生成） |
| POST | `/api/extract/text` | `{text, save, default_date}` → 候选日程 |
| POST | `/api/extract/file` | multipart：`file` + `save` + `default_date`（txt/docx/pdf） |
| GET | `/api/schedules` | 列表，支持 `start`/`end`/`type`/`keyword`/`limit`/`offset` |
| GET | `/api/schedules/{id}` | 详情 |
| POST | `/api/schedules` | 新建（严格校验） |
| POST | `/api/schedules/bulk` | 批量新建 `{items: [...]}` |
| PATCH | `/api/schedules/{id}` | 局部更新 |
| PUT | `/api/schedules/{id}` | 全量更新 |
| DELETE | `/api/schedules/{id}` | 删除（204） |
| POST | `/api/schedules/bulk-delete` | 批量删除 `{ids: [...]}` |
| POST | `/api/schedules/validate` | 只校验不入库，返回规范化结果 |
| GET | `/api/schedules/export.ics` | 导出 ICS（同 `/api/export/ics`） |

### 提取返回示例

```json
{
  "items": [
    {
      "title": "高等数学A",
      "type": "course",
      "start_time": "2025-11-17T10:00:00",
      "end_time": "2025-11-17T11:40:00",
      "location": "教学楼A301",
      "notes": "第3-4节",
      "remind_enabled": true,
      "remind_minutes": 15,
      "duration_minutes": 100,
      "type_label": "课程",
      "remind_at": "2025-11-17T09:45:00",
      "extracted_by": "heuristic"
    }
  ],
  "rejected": [{ "reason": "缺少标题", "snippet": "……" }],
  "warnings": ["未配置 LLM_API_KEY，已使用本地规则提取"],
  "stats": { "engine": "heuristic", "model": null, "elapsed_ms": 12, "input_chars": 320 }
}
```

## 4. 校验规则（`app/schemas.py`）

- `title`：1–200 字符，去首尾空白，空白串视为缺失
- `type`：`course/homework/task/exam/activity/other`，支持中文别名（课程/作业/任务/考试/活动）
- `start_time` / `end_time`：支持 `2025-11-18 10:00`、`2025-11-18T10:00:00`、`2025-11-18`、带时区的 ISO 串；带时区会转成本地时间后存朴素时间
- `end_time > start_time`，且跨度 ≤ 31 天
- `remind_minutes`：0–10080（7 天）
- 所有请求模型 `extra="forbid"`：多余字段直接 422，避免前端把 `duration_minutes` 之类的计算字段回传
- 计算字段（`duration_minutes`/`type_label`/`remind_at`）只出现在响应里，提交时会被 forbid 挡住

## 5. 提取引擎

### 大模型路径（`services/llm.py` + `services/extractor.py`）

- `SYSTEM_PROMPT` 明确要求：只输出 JSON、时间用 `YYYY-MM-DD HH:MM`、缺失补默认值、不得编造课表
- 走 OpenAI 兼容 `/chat/completions`，`response_format={"type":"json_object"}`
- 5xx / 超时自动重试一次；返回内容做"宽松解析"：去掉 ```json 围栏、修尾逗号、修中文引号、截取首个 `{...}` 或 `[...]`
- 模型输出的字段名容错：`summary/title/名称`、`start/start_time/开始时间`、`due/deadline` 等

### 规则路径（`services/heuristics.py`）

没有 API Key 或模型失败时自动兜底，能处理：

- 日期：`2025-11-18`、`11月18日`、`11/18`、`今天/明天/后天`、`周一/下周三`
- 时间：`10:00`、`10:00-11:40`、`10点到11点`
- 节次：`第3-4节` → 内置 12 节课时间表（08:00 起）
- 截止：`截止 11月20日 23:59` → 事件结束时间=截止时间，开始时间=前 30 分钟
- 类型关键词：考试 > 作业（`报告(?!厅)` 避免"报告厅"误判）> 活动（含"宣讲"）> 课程
- 地点：`教学楼A301`、`图书馆报告厅` 等（前缀介词会被剥离）

## 6. 测试

```bash
cd backend
pytest tests -q
```

覆盖：

- `test_schemas.py`：时间解析、枚举别名、必填校验、范围校验、计算字段
- `test_heuristics.py`：日期/节次/截止/类型/地点等规则提取
- `test_extractor_llm.py`：用 stub 替换 LLM 客户端，验证脏数据归一化与兜底
- `test_ics.py`：RFC 5545 结构、折行、转义、VALARM
- `test_api.py`：CRUD、批量、校验、导出、时区入参回归

另有一个对真实服务的端到端脚本：

```bash
# 需先启动 uvicorn
python tools/smoke_test.py
```

## 7. 目录

```
backend/
├── app/
│   ├── main.py              # FastAPI 应用、CORS、异常处理、静态资源挂载
│   ├── config.py            # pydantic-settings 配置
│   ├── database.py          # SQLAlchemy 引擎/会话
│   ├── models.py            # Schedule ORM
│   ├── schemas.py           # Pydantic 模型与校验
│   ├── routers/             # schedules / extract / export / meta
│   ├── services/            # llm / heuristics / extractor / documents / ics
│   └── utils/timeparse.py   # 时间解析工具
├── tests/                   # pytest
├── tools/smoke_test.py      # 端到端冒烟
├── data/                    # SQLite（运行时生成）
├── requirements.txt
└── .env.example
```