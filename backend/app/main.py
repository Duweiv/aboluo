"""FastAPI 应用入口。

启动：
    uvicorn app.main:app --reload --port 8000
交互文档：
    http://127.0.0.1:8000/docs
"""

from __future__ import annotations

import logging
from contextlib import asynccontextmanager
from pathlib import Path

from fastapi import FastAPI, Request, status
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse
from fastapi.staticfiles import StaticFiles

from .config import get_settings
from .database import SessionLocal, init_db
from .gate import GateMiddleware, gate_enabled
from .routers import admin as admin_router
from .routers import auth as auth_router
from .routers import export as export_router
from .routers import extract as extract_router
from .routers import meta as meta_router
from .routers import schedules as schedules_router
from .routers import settings as settings_router
from .routers import timetable as timetable_router
from .services.auth import bootstrap_admin

# 统一日志格式，便于在 uvicorn 输出中定位问题
logging.basicConfig(
    level=logging.INFO,
    format="%(asctime)s | %(levelname)-7s | %(name)s | %(message)s",
)
logger = logging.getLogger("schedule-extract")

settings = get_settings()


@asynccontextmanager
async def lifespan(_app: FastAPI):
    """应用启动时建表，并打印关键配置，方便排查"为什么没走大模型"。"""
    init_db()
    logger.info("数据库就绪：%s", settings.database_url)
    # 保证至少有一个管理员；没有则用环境变量创建，密码留空时随机生成并打印一次
    with SessionLocal() as db:
        bootstrap_admin(db)
    logger.info("大模型：%s（%s）", "已启用" if settings.llm_enabled else "未配置，使用规则提取", settings.llm_model)
    yield
    logger.info("服务已停止")


app = FastAPI(
    title=settings.app_name,
    version=settings.app_version,
    description=(
        "文本日程提取系统后端：支持粘贴文本 / txt / docx / 可复制 PDF，"
        "调用大模型抽取课程、作业、任务等日程，提供增删改查与 ICS 导出。"
    ),
    lifespan=lifespan,
)

# 公网临时分享时启用访问密码（设置 GATE_PASSWORD 即生效，留空则完全不影响现有行为）
if gate_enabled():
    app.add_middleware(GateMiddleware)
    logger.info("已启用访问密码门禁（/__gate），除健康检查外的请求都需要密码")

# 允许网页端与 Flutter App（含模拟器、局域网真机）跨域访问
app.add_middleware(
    CORSMiddleware,
    allow_origins=settings.cors_origin_list,
    allow_credentials=False,  # 与 allow_origins=["*"] 搭配时必须为 False
    allow_methods=["*"],
    allow_headers=["*"],
    expose_headers=["Content-Disposition"],  # 前端需要读取导出文件名
)


@app.exception_handler(RequestValidationError)
async def validation_exception_handler(_request: Request, exc: RequestValidationError) -> JSONResponse:
    """把 FastAPI 默认的 422 结构统一成 {detail, errors:[{loc,msg,type}]}，前端好处理。"""
    errors = []
    for error in exc.errors():
        errors.append(
            {
                "loc": list(error.get("loc", ())),
                "msg": str(error.get("msg", "校验失败")),
                "type": str(error.get("type", "value_error")),
            }
        )
    return JSONResponse(
        status_code=status.HTTP_422_UNPROCESSABLE_ENTITY,
        content={"detail": "请求数据校验失败", "errors": errors},
    )


# 路由注册顺序很重要：/api/schedules/export.ics 必须在 /api/schedules/{id} 之前
app.include_router(meta_router.router)
app.include_router(auth_router.router)
app.include_router(admin_router.router)
app.include_router(export_router.router)
app.include_router(extract_router.router)
app.include_router(settings_router.router)
app.include_router(timetable_router.router)
app.include_router(schedules_router.router)


@app.get("/api", tags=["meta"], summary="接口索引")
def api_index() -> dict[str, object]:
    """列出主要接口，方便手工联调。"""
    return {
        "app": settings.app_name,
        "version": settings.app_version,
        "docs": "/docs",
        "endpoints": {
            "meta": "GET /api/meta",
            "health": "GET /api/health",
            "extract_text": "POST /api/extract/text",
            "extract_file": "POST /api/extract/file",
            "list": "GET /api/schedules",
            "create": "POST /api/schedules",
            "detail": "GET /api/schedules/{id}",
            "update": "PATCH /api/schedules/{id}",
            "delete": "DELETE /api/schedules/{id}",
            "bulk_create": "POST /api/schedules/bulk",
            "validate": "POST /api/schedules/validate",
            "export_ics": "GET /api/schedules/export.ics",
            "login": "POST /api/auth/login",
            "me": "GET /api/auth/me",
            "admin_users": "GET /api/admin/users（仅管理员）",
            "admin_stats": "GET /api/admin/stats（仅管理员）",
        },
    }


# ---------------------------------------------------------------------- #
# 可选：直接托管网页端构建产物（web/dist），这样单进程即可提供完整应用
# ---------------------------------------------------------------------- #
_WEB_DIST = Path(__file__).resolve().parent.parent.parent / "web" / "dist"
if _WEB_DIST.is_dir():
    app.mount("/", StaticFiles(directory=str(_WEB_DIST), html=True), name="web")
    logger.info("已挂载网页端静态资源：%s", _WEB_DIST)