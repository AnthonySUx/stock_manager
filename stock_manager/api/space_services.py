"""Space membership, ownership transfer, and invitation lifecycle."""

import hmac
import secrets
from datetime import timedelta
from itertools import count

from sqlalchemy import delete, or_, select, update
from sqlalchemy.orm import Session

from stock_manager.api import activity, media
from stock_manager.api.auth import auth_secret
from stock_manager.api.category_services import seed_default_categories
from stock_manager.api.errors import APIError
from stock_manager.api.members import MEMBER_NAME_MAX_LENGTH, member_name_key, next_member_position
from stock_manager.api.models import (
    Account, Base, Category, DiningNote, DiningNotePhoto, HouseholdMember, Meal, MealEntry, ProductNotePhoto,
    Recipe, RecipePhoto, Setting, Space, SpaceInvite, utcnow,
)
from stock_manager.api.space_scope import GLOBAL_MODELS, LOCAL_MODELS, legacy_id, use_space

DEFAULT_MEMBER_COLOR = "#007AFF"
INVITE_ALPHABET = "23456789ABCDEFGHJKLMNPQRSTUVWXYZ"


def space_not_found() -> APIError:
    return APIError(404, "space_not_found", "Space not found")


def personal_space_locked() -> APIError:
    return APIError(409, "personal_space_locked", "This action requires a shared space")


def invite_invalid() -> APIError:
    return APIError(422, "invite_invalid", "Invalid, expired or used invitation")


def active_members(space_id: int):
    return select(HouseholdMember).where(
        HouseholdMember.space_id == space_id,
        HouseholdMember.account_id.is_not(None),
        HouseholdMember.archived_at.is_(None),
    )


def lock_space(db: Session, space_id: int) -> Space:
    if not 0 < space_id <= 2**31 - 1:
        raise space_not_found()
    if db.get_bind().dialect.name == "sqlite":
        db.execute(update(Space).where(Space.id == space_id).values(id=Space.id))
    space = db.scalar(select(Space).where(Space.id == space_id).with_for_update().execution_options(populate_existing=True))
    if space is None:
        raise space_not_found()
    return space


def member_space(db: Session, space_id: int, account_id: int) -> tuple[Space, HouseholdMember]:
    space = lock_space(db, space_id)
    member = db.scalar(active_members(space.id).where(HouseholdMember.account_id == account_id).with_for_update())
    if member is None:
        raise space_not_found()
    return space, member


def _available_member_name(members: list[HouseholdMember], preferred: str) -> str:
    used = {member_name_key(member.name) for member in members if not member.archived}
    if member_name_key(preferred) not in used:
        return preferred

    for number in count(2):
        suffix = f"（{number}）"
        name = preferred[:MEMBER_NAME_MAX_LENGTH - len(suffix)] + suffix
        if member_name_key(name) not in used:
            return name


def _add_member(db: Session, space: Space, account: Account) -> HouseholdMember:
    members = list(db.scalars(select(HouseholdMember).where(HouseholdMember.space_id == space.id).with_for_update()))
    member = HouseholdMember(
        space_id=space.id, account_id=account.id, joined_at=utcnow(),
        name=_available_member_name(members, account.display_name), color=DEFAULT_MEMBER_COLOR,
        position=next_member_position(members),
    )
    db.add(member)
    db.flush()
    return member


def create_space(db: Session, account: Account, name: str, *, kind: str) -> tuple[Space, HouseholdMember]:
    space = Space(
        kind=kind, name=name, created_by_account_id=account.id,
        remover_account_id=account.id if kind == "shared" else None,
    )
    db.add(space)
    db.flush()
    member = _add_member(db, space, account)
    with use_space(db, space.id):
        seed_default_categories(db, commit=False)
        seed_space_settings(db)
        db.flush()
    return space, member


def seed_space_settings(db: Session) -> None:
    from stock_manager.api.services import DEFAULT_SETTINGS

    existing = set(db.scalars(select(Setting.key)))
    db.add_all(Setting(key=key, value=value) for key, value in DEFAULT_SETTINGS.items() if key not in existing)


def _record(db: Session, space: Space, member: HouseholdMember, action: str, **changes) -> None:
    activity.record(
        db, member=member, entity_type="space", entity_id=space.id, action=f"space.{action}",
        changes=changes, operation_id=activity.new_operation_id(), space_id=space.id,
    )


def record_creation(db: Session, space: Space, member: HouseholdMember) -> None:
    _record(db, space, member, "create")


def rename_space(db: Session, space: Space, member: HouseholdMember, name: str) -> None:
    space.name = name
    _record(db, space, member, "rename")


def _invite_hash(code: str) -> str:
    return hmac.digest(auth_secret(), code.encode("ascii"), "sha256").hex()


def create_invite(db: Session, space: Space, member: HouseholdMember) -> str:
    if space.kind != "shared":
        raise personal_space_locked()
    code = "".join(secrets.choice(INVITE_ALPHABET) for _ in range(8))
    db.add(SpaceInvite(space_id=space.id, code_hash=_invite_hash(code), expires_at=utcnow() + timedelta(days=7)))
    _record(db, space, member, "invite_create")
    return code


def join(db: Session, account: Account, raw_code: str) -> tuple[Space, HouseholdMember]:
    code = raw_code.strip().upper()
    if len(code) != 8 or not all(char in INVITE_ALPHABET for char in code):
        raise invite_invalid()
    digest = _invite_hash(code)
    space_id = db.scalar(select(SpaceInvite.space_id).where(SpaceInvite.code_hash == digest))
    if space_id is None:
        raise invite_invalid()
    try:
        space = lock_space(db, space_id)
    except APIError as exc:
        if exc.code != "space_not_found":
            raise
        raise invite_invalid() from None
    invite = db.scalar(select(SpaceInvite).where(
        SpaceInvite.code_hash == digest, SpaceInvite.used_at.is_(None), SpaceInvite.expires_at > utcnow(),
    ).with_for_update())
    if invite is None:
        raise invite_invalid()
    if space.kind != "shared":
        raise personal_space_locked()
    if db.scalar(active_members(space.id).where(HouseholdMember.account_id == account.id).with_for_update()):
        raise APIError(409, "already_member", "Account already belongs to this space")
    member = _add_member(db, space, account)
    invite.used_at = utcnow()
    _record(db, space, member, "join")
    return space, member


def delete_space(db: Session, space: Space) -> set[str]:
    """Delete a space and its dependent memberships and invitations."""
    if space.legacy:
        raise APIError(409, "legacy_space_locked", "The legacy household cannot be deleted")
    # Explicit deletion also covers SQLite connections without FK enforcement.
    db.flush()
    hashes = set()
    if media.available():
        # Space teardown includes even trashed parents and their media.
        for model in (RecipePhoto, ProductNotePhoto):
            photos = model.__table__
            hashes.update(db.scalars(select(photos.c.sha256).where(photos.c.space_id == space.id)))
        photos, notes = DiningNotePhoto.__table__, DiningNote.__table__
        hashes.update(db.scalars(select(photos.c.sha256).join(
            notes, notes.c.id == photos.c.note_id,
        ).where(notes.c.space_id == space.id)))
    db.execute(delete(SpaceInvite).where(SpaceInvite.space_id == space.id))
    entries, meals = MealEntry.__table__, Meal.__table__
    scoped_tables = {model.__table__ for model in (*LOCAL_MODELS, *GLOBAL_MODELS)}
    for table in reversed(Base.metadata.sorted_tables):
        if table is entries:
            # 餐单条目限制删除关联菜谱，而餐单本身在菜谱之后删除。
            db.execute(delete(entries).where(entries.c.meal_id.in_(
                select(meals.c.id).where(meals.c.space_id == space.id),
            )))
        elif table in scoped_tables:
            in_space = table.c.space_id == space.id
            if table is Recipe.__table__:
                # InnoDB 逐行检查外键，先解除任意深度的复刻引用。
                db.execute(update(table).where(in_space, table.c.base_recipe_id.is_not(None)).values(base_recipe_id=None))
            elif table is Category.__table__:
                db.execute(delete(table).where(in_space, table.c.parent_id.is_not(None)))
            db.execute(delete(table).where(in_space))
    db.delete(space)
    db.flush()
    return hashes


def _archive(member: HouseholdMember) -> None:
    member.archived_at = utcnow()
    member.account_id = None


def leave(db: Session, space: Space, member: HouseholdMember) -> set[str]:
    if space.kind != "shared":
        raise personal_space_locked()
    account_id = member.account_id
    _archive(member)
    _record(db, space, member, "leave")
    db.flush()
    successor = db.scalar(active_members(space.id).order_by(
        HouseholdMember.joined_at, HouseholdMember.id,
    ).limit(1).with_for_update())
    if successor is None:
        if not space.legacy:
            return delete_space(db, space)
        space.remover_account_id = None
    elif space.remover_account_id == account_id:
        space.remover_account_id = successor.account_id
    return set()


def removal_target(db: Session, space: Space, actor: HouseholdMember, member_id: int) -> HouseholdMember:
    if space.kind != "shared":
        raise personal_space_locked()
    if space.remover_account_id != actor.account_id or member_id == actor.id:
        raise APIError(403, "removal_not_allowed", "This member cannot remove the requested member")
    target = None
    if 0 < member_id <= 2**31 - 1:
        target = db.scalar(active_members(space.id).where(HouseholdMember.id == member_id).with_for_update())
    if target is None:
        raise space_not_found()
    return target


def remove(db: Session, space: Space, actor: HouseholdMember, target: HouseholdMember) -> None:
    _archive(target)
    _record(db, space, actor, "remove", member_id=target.id)


def bind_legacy_member(db: Session, account: Account, member_id: int) -> tuple[Space, HouseholdMember]:
    invalid = APIError(422, "legacy_claim_invalid", "Cannot claim this legacy member")
    space_id = legacy_id(db)
    if space_id is None or not 0 < member_id <= 2**31 - 1:
        raise invalid
    space = lock_space(db, space_id)
    member = db.scalar(select(HouseholdMember).where(
        HouseholdMember.id == member_id, HouseholdMember.space_id == space.id,
        HouseholdMember.archived_at.is_(None), HouseholdMember.account_id.is_(None),
    ).with_for_update())
    if member is None or db.scalar(active_members(space.id).where(
        HouseholdMember.account_id == account.id,
    ).with_for_update()) is not None:
        raise invalid

    member.account_id = account.id
    member.joined_at = utcnow()
    if space.remover_account_id is None:
        space.remover_account_id = account.id
    _record(db, space, member, "claim_legacy")
    db.flush()
    return space, member


def remove_account_spaces(db: Session, account: Account) -> set[str]:
    member_spaces = select(HouseholdMember.space_id).where(HouseholdMember.account_id == account.id)
    ids = db.scalars(select(Space.id).where(or_(
        Space.id.in_(member_spaces),
        Space.created_by_account_id == account.id,
        Space.remover_account_id == account.id,
    )).order_by(Space.id)).all()

    # Other membership writes lock the space before touching member rows.
    spaces = [db.get(Space, space_id, with_for_update=True, populate_existing=True) for space_id in ids]
    hashes = set()
    for space in spaces:
        if space is None:
            continue
        member = db.scalar(select(HouseholdMember).where(
            HouseholdMember.space_id == space.id, HouseholdMember.account_id == account.id,
        ).with_for_update().execution_options(populate_existing=True))
        if member is not None:
            if member.archived:
                member.account_id = None
            elif space.kind == "shared" or space.legacy:
                hashes.update(leave(db, space, member))
            else:
                hashes.update(delete_space(db, space))
        # A last-member leave may already have deleted the space.
        if space not in db:
            continue
        if space.created_by_account_id == account.id:
            space.created_by_account_id = None
        if space.remover_account_id == account.id:
            space.remover_account_id = None
    return hashes
