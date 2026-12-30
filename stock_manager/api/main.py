"""FastAPI application entry point for Stock Manager."""

import logging
import os
from contextlib import asynccontextmanager
from math import isfinite
from fastapi import Depends, FastAPI, Request
from fastapi.encoders import jsonable_encoder
from fastapi.exceptions import RequestValidationError
from fastapi.middleware.cors import CORSMiddleware
from fastapi.responses import JSONResponse, Response
from fastapi.utils import is_body_allowed_for_status_code
from starlette.exceptions import HTTPException as StarletteHTTPException
from starlette.routing import get_route_path

from stock_manager import __version__
from stock_manager.api import ai_client, media
from stock_manager.api.ai_job_runner import AIJobRunner
from stock_manager.api.ai_job_services import job_directory
from stock_manager.api.account_diagnostics import log_failure
from stock_manager.api.account_service import AccountService, configuration
from stock_manager.api.account_sync import AccountSync
from stock_manager.api.models import utcnow
from stock_manager.api.auth import account_route, check_auth_config, require_auth
from stock_manager.api.schema_version import check_schema_current
from stock_manager.api.body_limit import BodyLimitMiddleware
from stock_manager.api.db import engine
from stock_manager.api.errors import APIError
from stock_manager.api.members import MemberPinAttempts
from stock_manager.api.rate_limit import AIRateLimiter
from stock_manager.api.routers import (
    accounts, activity_log, ai_jobs, calendar, capabilities, categories, dining_notes, equipment, ingredients, intake, internal_accounts, items, meals, members,
    note_photos, photos, recipes, restock, settings, spaces, speech, stock_holds, trash, wishes,
)


def configure_logging() -> None:
    """Show the app's own log lines (AI calls, AI errors) next to uvicorn's.

    uvicorn only configures its own loggers; without a handler here, INFO
    lines from `stock_manager.*` would be dropped. Level: LOG_LEVEL (INFO).
    """
    app_logger = logging.getLogger("stock_manager")
    if not app_logger.handlers:
        handler = logging.StreamHandler()
        handler.setFormatter(logging.Formatter("%(levelname)s:     %(name)s: %(message)s"))
        app_logger.addHandler(handler)
    level = os.getenv("LOG_LEVEL", "INFO").strip().upper()
    value = logging.getLevelName(level)  # an int for a known level name
    app_logger.setLevel(value if isinstance(value, int) else logging.INFO)
    access = logging.getLogger("uvicorn.access")
    if not any(isinstance(item, _AccessLogFilter) for item in access.filters):
        access.addFilter(_AccessLogFilter())


def _private_path(path: str) -> bool:
    return account_route(path) or path.startswith("/api/internal/") or path == "/api/health/account-sync"


class _AccessLogFilter(logging.Filter):
    def filter(self, record):
        if isinstance(record.args, tuple) and len(record.args) == 5:
            address, method, url, version, status = record.args
            path = url.partition("?")[0]
            if _private_path(path):
                path = "/api/[account-route]"
            record.args = (address, method, path, version, status)
        return True


configure_logging()

description = """
Stock Manager API — manage family stock, expiration reminders, and restocking lists.

* [Stock Items](/docs#/items) — CRUD, search, consume, delete
* [Restock List](/docs#/restock) — manage pending and done restock items
* [Settings](/docs#/settings) — configure global options
"""

@asynccontextmanager
async def lifespan(app: FastAPI):
    """Check auth config and the schema version, then seed default categories.

    Tables are created and upgraded by Alembic (`alembic upgrade head`), not
    here (#49).
    """
    check_auth_config()
    settings = configuration()
    check_schema_current(engine)
    ai_client.reload_config()  # read and validate AI settings once (#66)
    media.reload_config()
    app.state.ai_rate_limiter = AIRateLimiter.from_env()
    app.state.member_pin_attempts = MemberPinAttempts()
    from sqlalchemy.orm import sessionmaker
    from stock_manager.api.category_services import seed_default_categories
    from stock_manager.api.models import Space
    from stock_manager.api.space_scope import legacy_id, use_space
    from stock_manager.api.space_services import seed_space_settings
    from sqlalchemy import select
    SeedSession = sessionmaker(bind=engine)
    with SeedSession() as session:
        app.state.legacy_space_id = legacy_id(session)
        space_ids = list(session.scalars(select(Space.id)))
        for space_id in space_ids:
            with use_space(session, space_id):
                seed_default_categories(session, commit=False)
                if space_id != app.state.legacy_space_id:
                    seed_space_settings(session)
                session.commit()
    app.state.account_sessions = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False)
    app.state.account_now = getattr(app.state, "account_now", utcnow)
    service = app.state.account_service = AccountService(settings)
    sync = app.state.account_sync = AccountSync(
        service, app.state.account_sessions, app.state.account_now,
        **({"wait": app.state.account_wait} if hasattr(app.state, "account_wait") else {}),
    )
    if settings.url is not None:
        sync.start()
    else:
        logging.getLogger(__name__).info("Shared account service is disabled")
    runner = app.state.ai_jobs = AIJobRunner(engine, job_directory())
    runner.start()
    try:
        yield
    finally:
        await sync.close()
        await service.close()
        await runner.stop()

# CORS — only browser clients (e.g. Expo web) are affected; native iOS/Android
# requests do not use CORS. Origins come from CORS_ALLOW_ORIGINS (comma-separated).
DEFAULT_CORS_ORIGINS = "http://localhost:8081,http://127.0.0.1:8081,http://localhost:19006"


def _cors_origins() -> list[str]:
    raw = os.getenv("CORS_ALLOW_ORIGINS", DEFAULT_CORS_ORIGINS)
    return [o.strip() for o in raw.split(",") if o.strip()]


HTTP_ERROR_CODES = {
    400: "bad_request",
    401: "unauthorized",
    403: "forbidden",
    404: "not_found",
    405: "method_not_allowed",
    409: "conflict",
    413: "payload_too_large",
    415: "unsupported_media_type",
    422: "unprocessable_entity",
    429: "too_many_requests",
    500: "internal_error",
    502: "bad_gateway",
    503: "service_unavailable",
}

AI_ERROR_DETAILS = {
    "ai_unavailable": "AI is not configured",
    "ai_vision_unavailable": "AI vision is not configured",
    "ai_upstream_error": "AI provider request failed",
}


def _error_response(status_code, code, params, detail, *, headers=None):
    return JSONResponse(
        status_code=status_code,
        content={"code": code, "params": params, "detail": detail},
        headers=headers,
    )


async def http_error_handler(request: Request, exc: StarletteHTTPException):
    if not is_body_allowed_for_status_code(exc.status_code):
        return Response(status_code=exc.status_code, headers=exc.headers)
    code = HTTP_ERROR_CODES.get(exc.status_code, "http_error")
    return _error_response(exc.status_code, code, {}, exc.detail, headers=exc.headers)


async def request_validation_error_handler(request: Request, exc: RequestValidationError):
    # Invalid numeric input may contain a non-finite float that JSON cannot echo.
    errors = exc.errors()
    path = request.url.path
    if _private_path(get_route_path(request.scope)):
        # Both validation inputs and location paths can contain user-supplied secrets.
        return _error_response(422, "validation_error", {}, "Invalid account request")
    if (
        path.rstrip("/") in {"/api/recipes/explore", "/api/recipes/explore/stream", "/api/recipes/explore/expand"}
        or ("/api/members/" in path and path.endswith(("/pin", "/verify-pin")))
    ):
        # Validation errors can echo the original request body.
        errors = [{key: value for key, value in error.items() if key != "input"} for error in errors]
    errors = jsonable_encoder(
        errors, custom_encoder={float: lambda value: value if isfinite(value) else str(value)}
    )
    return _error_response(422, "validation_error", {"errors": errors}, errors)


async def api_error_handler(request: Request, exc: APIError):
    return _error_response(exc.status_code, exc.code, exc.params, exc.detail)


async def ai_error_handler(request: Request, exc: ai_client.AIError):
    """Return a public message while keeping the provider diagnostic in the server log."""
    ai_client.log_ai_error(request.method, request.url.path, exc)
    detail = AI_ERROR_DETAILS.get(exc.code, "AI request failed")
    return _error_response(exc.status_code, exc.code, {}, detail)


def health():
    """Health check endpoint."""
    return {"status": "ok", "version": __version__}


def account_sync_health(request: Request):
    if request.app.state.account_service.settings.url is None:
        raise StarletteHTTPException(404, "Not Found")
    return request.app.state.account_sync.health()


def create_app() -> FastAPI:
    docs_enabled = os.getenv("API_DOCS_ENABLED", "false").strip().lower() == "true"
    app = FastAPI(
        title="Stock Manager API",
        description=description,
        version=__version__,
        docs_url="/docs" if docs_enabled else None,
        redoc_url="/redoc" if docs_enabled else None,
        openapi_url="/openapi.json" if docs_enabled else None,
        lifespan=lifespan,
    )
    app.add_middleware(BodyLimitMiddleware)
    app.add_middleware(
        CORSMiddleware,
        allow_origins=_cors_origins(),
        allow_credentials=False,
        allow_methods=["*"],
        allow_headers=["*"],
    )

    @app.middleware("http")
    async def protect_account_errors(request: Request, call_next):
        if not _private_path(get_route_path(request.scope)):
            return await call_next(request)
        try:
            return await call_next(request)
        except Exception as exc:
            log_failure(logging.getLogger(__name__), "Account request failed", exc)
            return _error_response(500, "internal_error", {}, "Internal Server Error")

    app.include_router(accounts.auth_router, prefix="/api/auth", tags=["Authentication"])
    app.include_router(accounts.account_router, prefix="/api/account", tags=["Account"])
    app.include_router(internal_accounts.notifications, prefix="/api/internal", tags=["Internal"])
    app.include_router(internal_accounts.households, prefix="/api/internal", tags=["Internal"])
    app.add_api_route("/api/health/account-sync", account_sync_health, methods=["GET"])
    app.include_router(spaces.router, prefix="/api/spaces", tags=["Spaces"])

    # Business routes retain the shared API token. Health is public.
    _auth = [Depends(require_auth)]
    app.include_router(activity_log.router, prefix="/api/activity", tags=["Activity"], dependencies=_auth)
    app.include_router(ai_jobs.router, prefix="/api/ai-jobs", tags=["AI jobs"], dependencies=_auth)
    app.include_router(dining_notes.router, prefix="/api/dining-notes", tags=["Dining notes"], dependencies=_auth)
    app.include_router(trash.router, prefix="/api/trash", tags=["Recently deleted"], dependencies=_auth)
    app.include_router(wishes.router, prefix="/api/wishes", tags=["Wishes"], dependencies=_auth)
    app.include_router(meals.router, prefix="/api/meals", tags=["Meals"], dependencies=_auth)
    app.include_router(calendar.router, prefix="/api/calendar", tags=["Calendar"], dependencies=_auth)
    app.include_router(members.router, prefix="/api/members", tags=["Members"], dependencies=_auth)
    app.include_router(items.router, prefix="/api/items", tags=["Stock Items"], dependencies=_auth)
    app.include_router(stock_holds.router, prefix="/api/stock-holds", tags=["Stock in use"], dependencies=_auth)
    app.include_router(restock.router, prefix="/api/restock", tags=["Restock Items"], dependencies=_auth)
    app.include_router(settings.router, prefix="/api/settings", tags=["Settings"], dependencies=_auth)
    app.include_router(equipment.router, prefix="/api/equipment", tags=["Equipment"], dependencies=_auth)
    app.include_router(photos.router, prefix="/api", dependencies=_auth)
    app.include_router(note_photos.router, prefix="/api", dependencies=_auth)
    app.include_router(recipes.router, prefix="/api/recipes", tags=["Recipes"], dependencies=_auth)
    app.include_router(ingredients.router, prefix="/api/ingredients", tags=["Ingredients"], dependencies=_auth)
    app.include_router(categories.router, prefix="/api/categories", tags=["Categories"], dependencies=_auth)
    app.include_router(capabilities.router, prefix="/api/capabilities", tags=["Capabilities"], dependencies=_auth)
    app.include_router(intake.router, prefix="/api/intake", tags=["Intake"], dependencies=_auth)
    app.include_router(speech.router, prefix="/api/speech", tags=["Speech"], dependencies=_auth)

    app.add_exception_handler(StarletteHTTPException, http_error_handler)
    app.add_exception_handler(RequestValidationError, request_validation_error_handler)
    app.add_exception_handler(APIError, api_error_handler)
    app.add_exception_handler(ai_client.AIError, ai_error_handler)
    app.add_api_route("/api/health", health, methods=["GET"], tags=["Health"])
    return app


app = create_app()
