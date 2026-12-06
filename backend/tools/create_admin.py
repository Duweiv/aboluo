"""创建 / 重置管理员账号的命令行工具。

用于两种情况：
1. 首次部署时想指定账号密码，而不是等系统随机生成；
2. 管理员密码丢了，又没有其他管理员可以重置——直接在服务器上跑这个脚本。

用法（在 backend 目录下）：

    # 新建管理员（已存在会报错）
    .\\.venv\\Scripts\\python.exe tools\\create_admin.py --username admin --password "换成你的强密码"

    # 账号已存在则重置密码并确保是启用的管理员
    .\\.venv\\Scripts\\python.exe tools\\create_admin.py --username admin --password "新密码" --reset

    # 只列出现有账号角色
    .\\.venv\\Scripts\\python.exe tools\\create_admin.py --list
"""

from __future__ import annotations

import argparse
import sys
from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
if str(ROOT) not in sys.path:
    sys.path.insert(0, str(ROOT))

from app.database import SessionLocal, init_db  # noqa: E402
from app.services import auth as auth_service  # noqa: E402


def main() -> int:
    parser = argparse.ArgumentParser(description="创建或重置管理员账号")
    parser.add_argument("--username", help="用户名（3-32 位字母/数字/下划线/点/连字符）")
    parser.add_argument("--password", help="密码（至少 8 位，且不能是纯数字或纯字母）")
    parser.add_argument("--reset", action="store_true", help="账号已存在时重置密码并提升为启用的管理员")
    parser.add_argument("--list", action="store_true", help="列出所有账号")
    args = parser.parse_args()

    init_db()
    with SessionLocal() as db:
        if args.list:
            from sqlalchemy import select

            from app.models import User

            rows = db.scalars(select(User).order_by(User.id)).all()
            if not rows:
                print("（还没有任何账号）")
            for user in rows:
                flag = "禁用" if user.disabled else "启用"
                print(f"{user.id:>3}  {user.username:<20} {user.role:<6} {flag}")
            return 0

        if not args.username or not args.password:
            parser.error("需要 --username 和 --password（或用 --list 查看现有账号）")

        existing = auth_service.get_user_by_name(db, args.username)
        if existing is None:
            try:
                user = auth_service.create_user(db, args.username, args.password, auth_service.ROLE_ADMIN)
            except ValueError as exc:
                print(f"创建失败：{exc}")
                return 1
            print(f"已创建管理员：{user.username}（owner_key={user.owner_key}）")
            return 0

        if not args.reset:
            print(f"账号 {existing.username} 已存在；如需重置密码请加 --reset")
            return 1

        try:
            auth_service.check_password_strength(args.password)
        except ValueError as exc:
            print(f"密码不合格：{exc}")
            return 1

        existing.password_hash = auth_service.hash_password(args.password)
        existing.role = auth_service.ROLE_ADMIN
        existing.disabled = False
        existing.failed_attempts = 0
        existing.locked_until = None
        auth_service.revoke_user_sessions(db, existing.id)  # 旧令牌立即失效
        db.commit()
        print(f"已重置密码并设为管理员：{existing.username}（旧登录令牌已失效）")
        return 0


if __name__ == "__main__":
    raise SystemExit(main())