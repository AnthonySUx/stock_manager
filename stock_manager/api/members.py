"""Household member lookup and in-process PIN verification."""

from collections import defaultdict, deque
from collections.abc import Callable
from hashlib import pbkdf2_hmac
from hmac import compare_digest
from math import ceil
from secrets import token_bytes
from threading import Lock
from time import monotonic
from typing import Annotated
from unicodedata import normalize

from fastapi import Depends, Header
from sqlalchemy import select
from sqlalchemy.orm import Session

from stock_manager.api.activity import Actor, new_operation_id
from stock_manager.api.auth import AuthContext, require_auth
from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.models import HouseholdMember
from stock_manager.api.schemas import SQL_INTEGER_MAX


MEMBER_NAME_MAX_LENGTH = 30
_PIN_ITERATIONS = 200_000
_PIN_WINDOW_SECONDS = 300
_PIN_ATTEMPTS = 5


def next_member_position(members: list[HouseholdMember]) -> int:
    return min(max((member.position for member in members), default=-1) + 1, SQL_INTEGER_MAX)


def member_name_key(name: str) -> str:
    return normalize("NFKC", name).casefold()


def check_member_name(members, name: str, member_id: int | None = None) -> None:
    key = member_name_key(name)
    if any(
        member.id != member_id and not member.archived and member_name_key(member.name) == key
        for member in members
    ):
        raise APIError(422, "member_name_taken", "Member name is already in use")


def get_active_member(db: Session, member_id: int, *, for_update: bool = False) -> HouseholdMember:
    member = None
    if 0 < member_id <= 2**63 - 1:
        statement = select(HouseholdMember).where(
            HouseholdMember.id == member_id, HouseholdMember.archived_at.is_(None),
        )
        if db.info.get("session_account_id") is not None:
            statement = statement.where(HouseholdMember.account_id.is_not(None))
        if for_update:
            statement = statement.with_for_update()
        member = db.scalar(statement)
    if member is None:
        if db.info.get("session_account_id") is not None:
            raise APIError(404, "member_invalid", "Member is unknown or archived")
        raise APIError(422, "member_invalid", "Member is unknown or archived")
    return member


def optional_member(
    db: Annotated[Session, Depends(get_session)],
    auth: Annotated[AuthContext, Depends(require_auth)],
    actor_header: Annotated[str | None, Header(alias="X-Member-Id")] = None,
) -> HouseholdMember | None:
    if auth.kind == "session":
        return auth.member
    if actor_header is None:
        return None
    if not actor_header.isascii() or not actor_header.isdecimal() or len(actor_header.lstrip("0")) > 19:
        raise APIError(422, "member_invalid", "Member ID must be a positive integer")
    return get_active_member(db, int(actor_header.lstrip("0") or "0"))


def require_member(
    member: Annotated[HouseholdMember | None, Depends(optional_member)],
) -> HouseholdMember:
    if member is None:
        raise APIError(422, "member_required", "X-Member-Id is required")
    return member


def hash_pin(pin: str) -> str:
    salt = token_bytes(16)
    digest = pbkdf2_hmac("sha256", pin.encode(), salt, _PIN_ITERATIONS)
    return f"pbkdf2_sha256${_PIN_ITERATIONS}${salt.hex()}${digest.hex()}"


class MemberPinAttempts:
    """Share one sliding window per member across PIN operations."""

    def __init__(self, *, clock: Callable[[], float] = monotonic) -> None:
        self.clock = clock
        self._failures: dict[int, deque[float]] = defaultdict(deque)
        self._lock = Lock()

    def clear(self, member_id: int) -> None:
        with self._lock:
            self._failures.pop(member_id, None)

    def verify(self, member: HouseholdMember, pin: str | None) -> None:
        if member.pin_hash is None:
            raise APIError(409, "pin_not_set", "Member has no PIN")

        with self._lock:
            now = self.clock()
            failures = self._failures[member.id]
            cutoff = now - _PIN_WINDOW_SECONDS
            while failures and failures[0] <= cutoff:
                failures.popleft()
            if len(failures) >= _PIN_ATTEMPTS:
                retry_after = ceil(failures[0] + _PIN_WINDOW_SECONDS - now)
                raise APIError(429, "pin_locked", "Too many incorrect PINs", retry_after=retry_after)
            if pin is None:
                raise APIError(422, "pin_incorrect", "Current PIN is required")

            _, iterations, salt, expected = member.pin_hash.split("$")
            digest = pbkdf2_hmac("sha256", pin.encode(), bytes.fromhex(salt), int(iterations))
            if not compare_digest(digest, bytes.fromhex(expected)):
                failures.append(now)
                raise APIError(422, "pin_incorrect", "PIN is incorrect")
            self._failures.pop(member.id, None)



def request_activity_actor(member: Annotated[HouseholdMember | None, Depends(optional_member)]) -> Actor:
    return Actor(member, new_operation_id())


ActivityActor = Annotated[Actor, Depends(request_activity_actor)]
