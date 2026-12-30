"""Configuration and protocol for the shared account service."""

import asyncio
import json
import logging
import re
import os
from dataclasses import dataclass, field
from http.cookiejar import CookieJar, DefaultCookiePolicy
from typing import Annotated, Literal
from urllib.parse import urlsplit
from uuid import UUID, uuid4

import httpx
from pydantic import BaseModel, BeforeValidator, Field, StrictBool, StringConstraints, ValidationError, field_validator

from stock_manager.api.auth import auth_secret, configured_token
from stock_manager.api.errors import APIError
from stock_manager.api.schemas import StrictPositiveSQLInteger


try:
    from asyncio import timeout as _timeout
except ImportError:
    from contextlib import asynccontextmanager

    from anyio import fail_after

    @asynccontextmanager
    async def _timeout(seconds):
        with fail_after(seconds):
            yield

logger = logging.getLogger(__name__)
_transport = None
Code = Annotated[str, StringConstraints(pattern=r"^[A-Za-z0-9_-]{43}$")]
Name = Annotated[str, StringConstraints(min_length=1, max_length=30)]
Locale = Literal["zh-CN", "en"]
_UUID_FORM = re.compile(r"[0-9a-fA-F]{8}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{4}-[0-9a-fA-F]{12}")


def _uuid(value):
    if not isinstance(value, str) or _UUID_FORM.fullmatch(value) is None:
        raise ValueError("Expected a hyphenated UUID")
    return UUID(value)


def _canonical_uuid(value):
    parsed = _uuid(value)
    if value != str(parsed):
        raise ValueError("Expected a canonical UUID")
    return parsed


PublicUUID = Annotated[UUID, BeforeValidator(_uuid)]
CanonicalUUID = Annotated[UUID, BeforeValidator(_canonical_uuid)]


def _object(pairs):
    result = {}
    for key, value in pairs:
        if key in result:
            raise ValueError("Duplicate response field")
        result[key] = value
    return result


def _reject_constant(_value):
    raise ValueError("Invalid numeric response value")


def _response_object(response):
    data = json.loads(response.content, object_pairs_hook=_object, parse_constant=_reject_constant)
    if not isinstance(data, dict):
        raise ValueError("Expected a response object")
    return data


@dataclass(frozen=True)
class Settings:
    url: str | None
    service_id: UUID | None
    key: bytes = field(repr=False)
    notify_keys: tuple[bytes, ...] = field(repr=False)
    pet_keys: tuple[bytes, ...] = field(repr=False)


def _url(raw: str) -> str:
    try:
        parts = urlsplit(raw)
        if (
            parts.scheme in {"http", "https"} and parts.hostname and parts.username is None
            and "?" not in raw and "#" not in raw
            and not any(character.isspace() or ord(character) < 32 for character in raw)
            and (parts.port is None or parts.port > 0)
        ):
            return str(httpx.URL(raw)).rstrip("/")
    except (ValueError, httpx.InvalidURL):
        pass
    raise RuntimeError("ACCOUNT_SERVICE_URL must be an HTTP(S) address without credentials, query or fragment")


def _keys(raw: str, name: str, count: int) -> tuple[bytes, ...]:
    if not raw:
        return ()
    try:
        keys = tuple(value.strip().encode() for value in raw.split(","))
    except UnicodeError:
        raise RuntimeError(f"{name} must contain valid bearer keys") from None
    if len(keys) > count or any(len(key) < 32 or any(byte <= 32 or byte == 127 for byte in key) for key in keys):
        raise RuntimeError(f"{name} requires up to {count} bearer keys of at least 32 bytes each")
    return keys


def configuration() -> Settings:
    names = ("ACCOUNT_SERVICE_URL", "ACCOUNT_SERVICE_ID", "ACCOUNT_SERVICE_KEY", "ACCOUNT_NOTIFY_KEYS")
    raw_url, raw_id, raw_key, raw_notify = values = tuple(os.getenv(name, "").strip() for name in names)
    pets = _keys(os.getenv("PET_MANAGER_SERVICE_KEYS", "").strip(), "PET_MANAGER_SERVICE_KEYS", 2)
    if any(values) and not all(values):
        raise RuntimeError("Set all four account service settings together")
    if all(values):
        url = _url(raw_url)
        try:
            service_id = _uuid(raw_id)
        except ValueError:
            raise RuntimeError("ACCOUNT_SERVICE_ID must be a UUID") from None
        (key,) = _keys(raw_key, "ACCOUNT_SERVICE_KEY", 1)
        notify = _keys(raw_notify, "ACCOUNT_NOTIFY_KEYS", 2)
    else:
        url, service_id, key, notify = None, None, b"", ()
    keys = tuple(value for value in (key, *notify, *pets) if value)
    if len(keys) != len(set(keys)) or set(keys) & {auth_secret(), configured_token().encode()}:
        raise RuntimeError("Account and service keys must be distinct")
    return Settings(url, service_id, key, notify, pets)


class _NoCookies(DefaultCookiePolicy):
    def set_ok(self, cookie, request):
        return False

    def return_ok(self, cookie, request):
        return False


class ServiceIdentity(BaseModel):
    service_id: CanonicalUUID


class _PublicConfig(ServiceIdentity):
    client_iterations: Annotated[int, Field(strict=True, ge=600_000, le=2**31 - 1)]
    email_verification: StrictBool


class Identity(ServiceIdentity):
    account_id: CanonicalUUID
    session_version: StrictPositiveSQLInteger


class LoginIdentity(Identity):
    kind: Literal["login"]
    display_name: Name
    locale: Locale


class _Resource(BaseModel):
    space_id: StrictPositiveSQLInteger
    member_id: StrictPositiveSQLInteger


class Confirmed(Identity):
    kind: Literal["confirmation"]
    action: str
    resource: _Resource


class AccountStatus(BaseModel):
    account_id: CanonicalUUID
    state: Literal["active", "deleted", "unknown"]
    session_version: StrictPositiveSQLInteger | None = None


class _Statuses(ServiceIdentity):
    accounts: Annotated[list[AccountStatus], Field(max_length=500)]

    @field_validator("accounts")
    @classmethod
    def active_requires_version(cls, accounts):
        if any(row.state == "active" and row.session_version is None for row in accounts):
            raise ValueError("An active account needs a session version")
        return accounts


class Unavailable(Exception):
    pass


class InvalidGrant(Exception):
    pass


def unavailable() -> APIError:
    return APIError(503, "account_service_unavailable", "Account service unavailable")


def confirmation_invalid() -> APIError:
    return APIError(403, "confirmation_invalid", "Invalid action confirmation")


class AccountService:
    def __init__(self, settings: Settings):
        self.settings = settings
        self._slots = asyncio.Semaphore(10)
        self._http = httpx.AsyncClient(
            base_url=settings.url or "",
            timeout=httpx.Timeout(5, connect=2),
            follow_redirects=False, trust_env=False,
            cookies=CookieJar(policy=_NoCookies()), transport=_transport,
        )

    async def close(self) -> None:
        await self._http.aclose()

    async def _call(self, method, path, payload, *, redeem=False):
        async def send():
            headers = {"Authorization": b"Bearer " + self.settings.key} if method != "GET" else {}
            # Run in the calling task so a completed response cannot swallow a cancellation.
            async with _timeout(5):
                return await self._http.request(method, path, json=payload, headers=headers)

        if self.settings.url is None:
            raise Unavailable()
        try:
            if redeem:
                async with _timeout(5):
                    await self._slots.acquire()
                try:
                    try:
                        response = await send()
                    except (TimeoutError, asyncio.TimeoutError, httpx.TimeoutException, httpx.NetworkError, httpx.RemoteProtocolError):
                        response = await send()
                finally:
                    self._slots.release()
            else:
                response = await send()
            if response.status_code == 401:
                logger.error("Account service rejected its configured key")
            if response.status_code == 200:
                return _response_object(response)
            if redeem and response.status_code == 403:
                error = _response_object(response)
                if (
                    error.get("code") == "grant_invalid" and isinstance(error.get("params"), dict)
                    and isinstance(error.get("detail"), str)
                ):
                    raise InvalidGrant()
        except (TimeoutError, asyncio.TimeoutError, httpx.HTTPError, ValueError, AttributeError, RecursionError):
            pass
        raise Unavailable()

    def _identity(self, schema, data):
        try:
            return schema.model_validate(data)
        except ValidationError:
            raise Unavailable() from None

    def _matches_service(self, response):
        if response.service_id == self.settings.service_id:
            return True
        logger.error("Account service identity did not match the configured ID")
        return False

    async def login(self, code: str, verifier: str) -> LoginIdentity:
        data = await self._call("POST", "internal/v1/grants/redeem", {
            "kind": "login", "code": code, "verifier": verifier, "redemption_id": str(uuid4()),
        }, redeem=True)
        received = self._identity(LoginIdentity, data)
        if not self._matches_service(received):
            raise Unavailable()
        return received

    async def confirmation(self, code: str, redemption_id: UUID, subject: str, space_id: int, member_id: int) -> int:
        try:
            data = await self._call("POST", "internal/v1/grants/redeem", {
                "kind": "confirmation", "code": code, "redemption_id": str(redemption_id),
            }, redeem=True)
            if isinstance(data.get("kind"), str) and data["kind"] != "confirmation":
                raise InvalidGrant()
            response = self._identity(Confirmed, data)
        except Unavailable:
            raise unavailable() from None
        except InvalidGrant:
            raise confirmation_invalid() from None
        if (
            not self._matches_service(response) or str(response.account_id) != subject
            or response.action != "space.remove_member"
            or response.resource.space_id != space_id or response.resource.member_id != member_id
        ):
            raise confirmation_invalid()
        return response.session_version

    async def statuses(self, subjects: list[str]) -> dict[str, AccountStatus]:
        if not subjects:
            received = self._identity(
                _PublicConfig, await self._call("GET", "v1/config", None),
            )
            if not self._matches_service(received):
                raise Unavailable()
            return {}
        received = self._identity(_Statuses, await self._call(
            "POST", "internal/v1/accounts/status", {"account_ids": subjects},
        ))
        if not self._matches_service(received):
            raise Unavailable()
        statuses = {str(row.account_id): row for row in received.accounts}
        if len(received.accounts) != len(subjects) or set(statuses) != set(subjects):
            raise Unavailable()
        return statuses
