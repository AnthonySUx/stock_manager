"""Rolling and daily limits for AI requests."""

import os
from collections import deque
from collections.abc import Callable
from contextlib import contextmanager
from datetime import date, datetime, time, timedelta
from hashlib import sha256
from math import ceil
from threading import Lock
from time import monotonic

from fastapi import Depends, Request
from sqlalchemy import delete, update
from sqlalchemy.dialects.mysql import insert as mysql_insert
from sqlalchemy.dialects.sqlite import insert as sqlite_insert
from sqlalchemy.orm import Session

from stock_manager.api.auth import AuthContext, auth_disabled, require_auth
from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.models import AIDailyUsage, utcnow


def _positive_setting(name: str, default: int) -> int:
    try:
        value = int(os.getenv(name, str(default)))
        if value > 0:
            return value
    except ValueError:
        pass
    raise RuntimeError(f"{name} must be a positive integer")


def _daily_scope(token: str | int | None) -> str:
    return f"account:{token}" if isinstance(token, int) and not auth_disabled() else "legacy"


def _ensure_usage_row(db: Session, today: date, scope: str) -> None:
    table = AIDailyUsage.__table__
    values = dict(usage_date=today, scope=scope, request_count=0)
    if db.get_bind().dialect.name == "mysql":
        insert = mysql_insert(table).values(**values).on_duplicate_key_update(scope=scope)
    else:
        insert = sqlite_insert(table).values(**values).on_conflict_do_nothing(
            index_elements=["usage_date", "scope"],
        )
    db.execute(insert)


def _commit_preserving_auth(db: Session) -> None:
    # 提交后继续沿用已鉴权的账号和成员对象。
    expires = db.expire_on_commit
    db.expire_on_commit = False
    try:
        db.commit()
    finally:
        db.expire_on_commit = expires


class AIRateLimiter:
    """Enforce rolling limits in memory and daily limits in the database."""

    def __init__(
        self, per_window: int, window_seconds: int, *, per_account: int = 100, total: int = 500,
        clock: Callable[[], float] = monotonic,
    ) -> None:
        self.per_window = per_window
        self.window_seconds = window_seconds
        self.per_account = per_account
        self.total = total
        self.clock = clock
        self._requests: dict[int | bytes | None, deque[float]] = {}
        self._lock = Lock()

    @classmethod
    def from_env(cls) -> "AIRateLimiter":
        return cls(
            _positive_setting("AI_RATE_LIMIT_PER_WINDOW", 30),
            _positive_setting("AI_RATE_LIMIT_WINDOW_SECONDS", 600),
            per_account=_positive_setting("AI_DAILY_LIMIT_PER_ACCOUNT", 100),
            total=_positive_setting("AI_DAILY_LIMIT_TOTAL", 500),
        )

    def check(self, token: str | int | None) -> None:
        self._charge(token)

    def _charge(self, token: str | int | None) -> tuple[int | bytes | None, float]:
        # 关闭认证时共享一个匿名的滚动限额。
        key = sha256(token.encode()).digest() if isinstance(token, str) else token
        with self._lock:
            now = self.clock()
            timestamps = self._requests.setdefault(key, deque())
            cutoff = now - self.window_seconds
            while timestamps and timestamps[0] <= cutoff:
                timestamps.popleft()
            if len(timestamps) >= self.per_window:
                raise APIError(
                    429, "rate_limited", "Too many AI requests",
                    retry_after=max(1, ceil(timestamps[0] + self.window_seconds - now)),
                )
            timestamps.append(now)
            return key, now

    @contextmanager
    def accept(self, token: str | int | None):
        """Reserve a rolling slot and release it if admission fails."""
        key, timestamp = self._charge(token)
        try:
            yield
        except Exception:
            with self._lock:
                timestamps = self._requests[key]
                if timestamp in timestamps:
                    timestamps.remove(timestamp)
            raise

    def ensure_daily_rows(self, db: Session, token: str | int | None) -> None:
        """在任何业务加锁或写入前，用请求会话提交每日计数行。"""
        today = utcnow().date()
        for scope in (_daily_scope(token), "total"):
            # 每行独立提交，避免后续业务回滚删除等待中的新行。
            _ensure_usage_row(db, today, scope)
            _commit_preserving_auth(db)

    def charge_daily(self, db: Session, token: str | int | None) -> None:
        """Reserve daily usage inside the caller's transaction."""
        now = utcnow()
        today = now.date()
        scope = _daily_scope(token)
        for bucket, limit, code, detail in (
            (scope, self.per_account, "ai_daily_limit",
             "You have used all your AI requests for today. Try again after 00:00 UTC."),
            ("total", self.total, "ai_service_daily_limit",
             "The service has used all its AI requests for today. Try again after 00:00 UTC."),
        ):
            # 先锁账号行，最后锁所有账号共享的全站行。
            table = AIDailyUsage.__table__
            # 请求可能在建行后跨过 UTC 零点。
            _ensure_usage_row(db, today, bucket)
            changed = db.execute(update(table).where(
                table.c.usage_date == today, table.c.scope == bucket, table.c.request_count < limit,
            ).values(request_count=table.c.request_count + 1))
            if changed.rowcount != 1:
                midnight = datetime.combine(today + timedelta(days=1), time.min)
                raise APIError(429, code, detail, retry_after=max(1, ceil((midnight - now).total_seconds())))


def prune_daily_usage(db: Session, now: datetime) -> None:
    db.execute(delete(AIDailyUsage).where(AIDailyUsage.usage_date < now.date() - timedelta(days=30)))


def require_ai_quota(
    request: Request, auth: AuthContext = Depends(require_auth), db: Session = Depends(get_session),
) -> None:
    limiter = request.app.state.ai_rate_limiter
    token = auth.quota_key
    with limiter.accept(token):
        try:
            limiter.ensure_daily_rows(db, token)
            limiter.charge_daily(db, token)
            _commit_preserving_auth(db)
        except Exception:
            db.rollback()
            raise
