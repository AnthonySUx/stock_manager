"""Reconcile local account state and remove confirmed, aged deletions."""

import asyncio
import logging
from datetime import timedelta

from sqlalchemy import delete, func, select, update
from sqlalchemy.exc import OperationalError
from starlette.concurrency import run_in_threadpool

from stock_manager.api import media, space_services
from stock_manager.api.account_diagnostics import log_failure
from stock_manager.api.account_service import Unavailable
from stock_manager.api.account_services import lock_account, record_account, revoke_sessions
from stock_manager.api.db import begin_account_write
from stock_manager.api.errors import APIError
from stock_manager.api.models import (
    AIJob, Account, AccountSession, ActivityLog, DeletedSubject, HouseholdMember, Space, WriteReceipt,
)

logger = logging.getLogger(__name__)
BATCH_SIZE = 500
CLEANUP_AGE = timedelta(hours=20)
CLEANUP_HOUR = 19


def _batches(rows):
    for start in range(0, len(rows), BATCH_SIZE):
        yield rows[start:start + BATCH_SIZE]


class AccountSync:
    def __init__(self, service, sessions, now, *, wait=asyncio.sleep):
        self.service = service
        self.sessions = sessions
        self.now = now
        self.wait = wait
        self.started = now()
        self.last_success = None
        self._queue = asyncio.Queue(maxsize=256)
        self._queued = set()
        self._serial = asyncio.Lock()
        self._tasks = []
        self._stopping = False
        self._lower = set()

    def start(self):
        self._tasks = [
            asyncio.create_task(self._hints()), asyncio.create_task(self._periodic()),
            asyncio.create_task(self._nightly()),
        ]

    async def close(self):
        self._stopping = True
        for task in self._tasks:
            task.cancel()
        await asyncio.gather(*self._tasks, return_exceptions=True)

    def enqueue(self, subject):
        if self._stopping or subject in self._queued:
            return
        try:
            self._queue.put_nowait(subject)
        except asyncio.QueueFull:
            logger.warning("Account change queue is full")
        else:
            self._queued.add(subject)

    def health(self):
        if self.now() - (self.last_success or self.started) > timedelta(minutes=10):
            raise APIError(503, "account_sync_stale", "Account sync is stale")
        return {"status": "ok"}

    def _local_rows(self, subject=None):
        with self.sessions() as db:
            query = select(Account.id, Account.subject).order_by(Account.id)
            if subject is not None:
                query = query.where(Account.subject == subject)
            return db.execute(query).all()

    def _apply(self, account_id, status):
        with self.sessions() as db:
            begin_account_write(db)
            account = lock_account(db, account_id)
            if account is None or account.subject != str(status.account_id):
                self._lower.discard(account_id)
                return
            if status.state == "deleted":
                account.state = "deleted"
                if account.deleted_seen_at is None:
                    account.deleted_seen_at = self.now()
                self._lower.discard(account_id)
            elif status.state == "unknown":
                self._lower.discard(account_id)
                logger.warning("Account status unknown for local account %d", account_id)
            elif account.state == "deleted":
                account.deleted_seen_at = None
                self._lower.discard(account_id)
                logger.error("Deleted local account %d was reported active", account_id)
            elif status.session_version < account.session_version:
                if account_id in self._lower:
                    logger.error("Account version went backwards twice for local account %d", account_id)
                self._lower.add(account_id)
            else:
                self._lower.discard(account_id)
                account.session_version = status.session_version
            db.commit()

    async def _fetch_and_apply(self, rows):
        try:
            states = await self.service.statuses([subject for _, subject in rows])
            for account_id, subject in rows:
                if self._stopping:
                    return False
                await run_in_threadpool(self._apply, account_id, states[subject])
        except Unavailable as exc:
            log_failure(logger, "Account state query failed", exc, level=logging.WARNING)
            return False
        except Exception as exc:
            log_failure(logger, "Local account sync failed", exc)
            return False
        return True

    async def poll(self):
        async with self._serial:
            if self._stopping:
                return False
            try:
                rows = await run_in_threadpool(self._local_rows)
            except Exception as exc:
                log_failure(logger, "Could not list local accounts for sync", exc)
                return False
            if self._stopping:
                return False
            success = True if rows else await self._fetch_and_apply([])
            for batch in _batches(rows):
                if not await self._fetch_and_apply(batch):
                    success = False
            if success:
                self.last_success = self.now()
            return success

    async def _periodic(self):
        while not self._stopping:
            await self.poll()
            if not self._stopping:
                await self.wait(60)

    async def _hints(self):
        while not self._stopping:
            subject = await self._queue.get()
            self._queued.discard(subject)
            try:
                async with self._serial:
                    if self._stopping:
                        return
                    rows = await run_in_threadpool(self._local_rows, subject)
                    if rows and not self._stopping:
                        await self._fetch_and_apply(rows)
            except Exception as exc:
                log_failure(logger, "Could not process an account change hint", exc)
            finally:
                self._queue.task_done()

    def _eligible(self):
        with self.sessions() as db:
            total = db.scalar(select(func.count()).select_from(Account))
            candidates = db.execute(select(Account.id, Account.subject).where(
                Account.state == "deleted", Account.deleted_seen_at < self.now() - CLEANUP_AGE,
            ).order_by(Account.id)).all()
            return total, candidates

    def _cleanup_one(self, account_id, subject):
        with media.file_transaction():
            for attempt in range(3):
                try:
                    with self.sessions() as db:
                        begin_account_write(db)
                        row = lock_account(db, account_id)
                        if (
                            row is None or row.subject != subject or row.state != "deleted"
                            or row.deleted_seen_at is None or row.deleted_seen_at >= self.now() - CLEANUP_AGE
                        ):
                            return
                        hashes = _erase_account(db, row, self.now())
                        db.commit()
                        for digest in hashes:
                            media.delete_files_if_unused(db, digest)
                    self._lower.discard(account_id)
                    return
                except OperationalError as exc:
                    if exc.orig.args[:1] != (1213,) or attempt == 2:
                        raise

    async def clean(self):
        async with self._serial:
            if self._stopping:
                return
            try:
                total, candidates = await run_in_threadpool(self._eligible)
                confirmed = []
                for rows in _batches(candidates):
                    if self._stopping:
                        return
                    states = await self.service.statuses([subject for _, subject in rows])
                    for account_id, subject in rows:
                        if self._stopping:
                            return
                        status = states[subject]
                        if status.state == "deleted":
                            confirmed.append((account_id, subject))
                        elif status.state == "active":
                            await run_in_threadpool(self._apply, account_id, status)
                if len(confirmed) > 3 and len(confirmed) * 5 > total:
                    logger.error("Account cleanup stopped because too many accounts were selected")
                    return
            except Exception as exc:
                log_failure(logger, "Account cleanup could not verify its candidates", exc, level=logging.WARNING)
                return

            for account_id, subject in confirmed:
                if self._stopping:
                    return
                try:
                    await run_in_threadpool(self._cleanup_one, account_id, subject)
                except Exception as exc:
                    log_failure(logger, "Account cleanup failed", exc)

    async def _nightly(self):
        while not self._stopping:
            now = self.now()
            scheduled = now.replace(hour=CLEANUP_HOUR, minute=0, second=0, microsecond=0)
            if scheduled < now:
                scheduled += timedelta(days=1)
            await self.wait((scheduled - now).total_seconds())
            if self._stopping:
                return
            await self.clean()
            # Ensure an exactly-on-the-hour clock cannot schedule the same cleanup twice.
            if not self._stopping and self.now() <= scheduled:
                await self.wait(1)


def _erase_account(db, account, now):
    account_id = account.id
    hashes = space_services.remove_account_spaces(db, account)
    revoke_sessions(db, account_id)
    db.execute(delete(WriteReceipt).where(WriteReceipt.account_id == account_id))
    db.execute(delete(ActivityLog).where(
        ActivityLog.space_id.is_(None), ActivityLog.entity_type == "account", ActivityLog.entity_id == str(account_id),
    ))
    db.execute(update(AIJob).where(AIJob.account_id == account_id).values(account_id=None))
    db.flush()
    for column in (
        HouseholdMember.account_id, Space.created_by_account_id, Space.remover_account_id,
        AccountSession.account_id, AIJob.account_id, WriteReceipt.account_id,
    ):
        if db.scalar(select(column).where(column == account_id).limit(1)) is not None:
            raise RuntimeError("Account cleanup found remaining references")
    if db.get(DeletedSubject, account.subject) is None:
        db.add(DeletedSubject(subject=account.subject, deleted_at=now))
    record_account(db, account, "delete")
    db.delete(account)
    return hashes
