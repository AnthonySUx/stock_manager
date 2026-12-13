"""Space-scoped retry receipts for selected writes."""

import hashlib
import json
import logging
from contextvars import ContextVar
from datetime import timedelta
from functools import wraps
from inspect import iscoroutinefunction
from uuid import UUID, uuid4

from fastapi import Request
from fastapi.routing import APIRoute
from sqlalchemy import delete, select, update
from sqlalchemy.dialects.mysql import insert as mysql_insert
from sqlalchemy.dialects.sqlite import insert as sqlite_insert
from sqlalchemy.orm import Session
from starlette.concurrency import run_in_threadpool
from starlette.responses import JSONResponse

from stock_manager.api.cross_space import target_space
from stock_manager.api.errors import APIError
from stock_manager.api.models import WriteReceipt, utcnow
from stock_manager.api.space_scope import current_space

logger = logging.getLogger(__name__)
_RETENTION = timedelta(days=7)
_request: ContextVar[Request | None] = ContextVar("retry_request", default=None)


def prune_receipts(db, now):
    db.execute(delete(WriteReceipt).where(WriteReceipt.created_at <= now - _RETENTION))


def _claim(request, body, db, params):
    raw = request.headers["Idempotency-Key"]
    try:
        key = str(UUID(raw))
        if raw.lower() != key:
            raise ValueError
    except ValueError:
        raise APIError(422, "idempotency_key_invalid", "Idempotency-Key must be a UUID") from None
    space = current_space(db)
    account = db.info.get("session_account_id")
    digest = hashlib.sha256(json.dumps([request.method, request.url.path, account]).encode())
    digest.update(body)
    fingerprint = digest.hexdigest()
    now = utcnow()
    receipt_id = str(uuid4())
    table = WriteReceipt.__table__
    values = dict(id=receipt_id, space_id=space, account_id=account, request_key=key,
                  fingerprint=fingerprint, created_at=now)
    # 直接争用唯一键，不能先读再插入。并发请求等待第一个业务事务提交或回滚。
    if db.get_bind().dialect.name == "mysql":
        statement = mysql_insert(table).values(**values).on_duplicate_key_update(request_key=key)
    else:
        statement = sqlite_insert(table).values(**values).on_conflict_do_nothing(
            index_elements=["space_id", "request_key"],
        )
    db.execute(statement)
    row = db.execute(select(table).where(
        table.c.space_id == space, table.c.request_key == key,
    ).with_for_update()).one()
    if row.created_at <= now - _RETENTION:
        # 换掉内部 ID，迟到的旧响应不能覆盖重新使用同一键的新请求。
        db.execute(delete(table).where(table.c.id == row.id))
        db.execute(table.insert().values(**values))
    elif row.id != receipt_id:
        if row.fingerprint != fingerprint:
            raise APIError(422, "idempotency_key_reused", "Key already used for another request")
        if "auth" in params:
            # 移动或复制的目标空间也必须重新鉴权，不能只依赖来源空间。
            with target_space(db, params["auth"], params["data"].target_space_id):
                pass
        if row.status_code is None:
            raise APIError(409, "request_already_applied", "Already applied, refresh to see the result")
        return JSONResponse(row.response_json, status_code=row.status_code, headers={"Idempotency-Replayed": "true"})
    request.state.pending_receipt = db, receipt_id
    return None


def _save_response(db: Session, receipt_id, response):
    db.execute(update(WriteReceipt).where(
        WriteReceipt.id == receipt_id, WriteReceipt.space_id == current_space(db),
    ).values(status_code=response.status_code, response_json=json.loads(response.body)))
    db.commit()


def retryable(endpoint):
    @wraps(endpoint)
    async def guarded(*args, **kwargs):
        # 进入端点时，认证的会话续期、参数校验与成员鉴权已经完成。
        request = _request.get()
        if request is not None:
            replay = await run_in_threadpool(_claim, request, await request.body(), kwargs["db"], kwargs)
            if replay is not None:
                return replay
        if iscoroutinefunction(endpoint):
            return await endpoint(*args, **kwargs)
        return await run_in_threadpool(endpoint, *args, **kwargs)

    return guarded


class WriteRoute(APIRoute):
    def get_route_handler(self):
        handle = super().get_route_handler()

        async def dispatch(request: Request):
            if "Idempotency-Key" not in request.headers:
                return await handle(request)
            token = _request.set(request)
            try:
                response = await handle(request)
                pending = getattr(request.state, "pending_receipt", None)
                if pending and 200 <= response.status_code < 300:
                    db, receipt_id = pending
                    try:
                        # 业务提交已使键生效，等响应模型完成字段过滤后才可保存实际返回值。
                        await run_in_threadpool(_save_response, db, receipt_id, response)
                    except Exception:
                        await run_in_threadpool(db.rollback)
                        logger.warning("Could not save the response for an applied write")
                return response
            finally:
                _request.reset(token)

        return dispatch
