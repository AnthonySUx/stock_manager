"""Bound ordinary HTTP request bodies before FastAPI parses them."""

import re

from starlette.datastructures import Headers
from starlette.responses import JSONResponse
from starlette.types import ASGIApp, Message, Receive, Scope, Send

MAX_BODY_BYTES = 1024 * 1024
_MULTIPART_PATHS = {"/api/intake/parse", "/api/intake/parse-jobs", "/api/speech/transcribe"}
_PHOTO_PATH = re.compile(r"/api/(?:recipes|dining-notes|restock)/[^/]+/photos")


class BodyLimitMiddleware:
    def __init__(self, app: ASGIApp):
        self.app = app

    async def __call__(self, scope: Scope, receive: Receive, send: Send) -> None:
        if scope["type"] != "http":
            await self.app(scope, receive, send)
            return

        headers = Headers(scope=scope)
        path = scope["path"].removeprefix(scope.get("root_path", ""))
        media_type = headers.get("content-type", "").partition(";")[0].strip().lower()
        if scope["method"] == "POST" and (
            path == "/api/recipes/import"
            or (
                media_type == "multipart/form-data"
                and (path in _MULTIPART_PATHS or _PHOTO_PATH.fullmatch(path))
            )
        ):
            await self.app(scope, receive, send)
            return

        declared = headers.get("content-length", "")
        if declared.isascii() and declared.isdecimal():
            digits = declared.lstrip("0")
            limit = str(MAX_BODY_BYTES)
            if (len(digits), digits) > (len(limit), limit):
                await self._reject(scope, receive, send)
                return

        # 在进入路由前读完合规的请求体，响应仍由下游直接发送。
        body = bytearray()
        while True:
            message = await receive()
            if message["type"] == "http.disconnect":
                return
            chunk = message.get("body", b"")
            if len(body) + len(chunk) > MAX_BODY_BYTES:
                await self._reject(scope, receive, send)
                return
            body.extend(chunk)
            if not message.get("more_body", False):
                break

        pending: Message | None = {"type": "http.request", "body": bytes(body), "more_body": False}
        del body

        async def replay() -> Message:
            nonlocal pending
            if pending is None:
                return await receive()
            message, pending = pending, None
            return message

        await self.app(scope, replay, send)

    @staticmethod
    async def _reject(scope: Scope, receive: Receive, send: Send) -> None:
        response = JSONResponse(
            {"code": "payload_too_large", "params": {"max_bytes": MAX_BODY_BYTES},
             "detail": "Request body exceeds the size limit"},
            status_code=413,
        )
        await response(scope, receive, send)
