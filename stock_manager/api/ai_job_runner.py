"""In-process AI job execution and retention."""

import asyncio
import logging
from collections.abc import Awaitable, Callable
from datetime import timedelta
from pathlib import Path
from uuid import UUID

from sqlalchemy import select
from sqlalchemy.orm import Session, defer, sessionmaker
from starlette.concurrency import run_in_threadpool

from stock_manager.api import ai_client, media
from stock_manager.api.account_diagnostics import log_failure
from stock_manager.api.ai_job_schemas import JobDetail, JobSummary
from stock_manager.api.ai_job_services import ACTIVE_STATUSES, clean_uploads, finish_job, job_not_found
from stock_manager.api.auth import SESSION_LIFETIME
from stock_manager.api.dining_guess import run_recipe_guess
from stock_manager.api.errors import APIError
from stock_manager.api.idempotency import prune_receipts
from stock_manager.api.stock_hold_services import prune_holds
from stock_manager.api.intake_schemas import ParseDraftRequest, ParseRequest, ParseResponse
from stock_manager.api.intake_services import PreparedParse, parse_images, parse_intake, prepare_parse
from stock_manager.api.models import AccountSession, AIJob, utcnow
from stock_manager.api.rate_limit import prune_daily_usage
from stock_manager.api.recipe_text_services import run_recipe_text_job
from stock_manager.api.trash_services import purge_deleted
from stock_manager.api.uploads import image_mime

logger = logging.getLogger(__name__)
CLEANUP_INTERVAL = 3600


def _prepare_intake_job(
    sessions: sessionmaker[Session], payload: dict, uploads: Path,
) -> tuple[ParseDraftRequest, PreparedParse, list[dict]]:
    filenames = payload.get("images")
    model = ParseDraftRequest if filenames else ParseRequest
    request = model.model_validate(payload["payload"])
    with sessions() as db:
        prepared = prepare_parse(db, request, payload.get("language"))
    images = []
    if filenames:
        config = ai_client.get_config()
        if not config.vision_available:
            raise ai_client.AIVisionUnavailableError("AI vision is not configured")
        for index, filename in enumerate(filenames):
            data = (uploads / filename).read_bytes()
            images.append({"data": data, "mime": image_mime(data, index), "detail": config.image_detail})
    return request, prepared, images


async def run_intake_job(sessions: sessionmaker[Session], payload: dict, uploads: Path) -> dict:
    request, prepared, images = await run_in_threadpool(_prepare_intake_job, sessions, payload, uploads)
    if isinstance(request, ParseRequest):
        result = await parse_intake(sessions, request, prepared)
    else:
        result = await parse_images(sessions, request, prepared, images)
    return ParseResponse.model_validate(result).model_dump(mode="json")


_HANDLERS: dict[str, Callable[[sessionmaker[Session], dict, Path], Awaitable[dict]]] = {
    "intake_parse": run_intake_job,
    "recipe_parse": run_recipe_text_job,
    "recipe_guess": run_recipe_guess,
}


class AIJobRunner:
    def __init__(self, engine, upload_root: Path):
        self.sessions = sessionmaker(bind=engine, autoflush=False, expire_on_commit=False, info={"space_bypass": True})
        self.upload_root = upload_root
        self._slots = asyncio.Semaphore(2)
        self._tasks: dict[str, asyncio.Task] = {}
        self._cleanup_task: asyncio.Task | None = None

    def start(self) -> None:
        with self.sessions.begin() as db:
            for job in db.scalars(select(AIJob).where(AIJob.status == "running")):
                finish_job(job, "failed", error_code="job_interrupted")
            queued = list(db.scalars(select(AIJob.id).where(AIJob.status == "queued").order_by(
                AIJob.created_at, AIJob.id,
            )))
        self.prune()
        if self.upload_root.is_dir():
            for directory in self.upload_root.iterdir():
                try:
                    UUID(directory.name)
                except ValueError:
                    continue
                if directory.is_dir() and not directory.is_symlink() and directory.name not in queued:
                    clean_uploads(self.upload_root, directory.name)
        for job_id in queued:
            self.schedule(job_id)
        self._cleanup_task = asyncio.create_task(self._cleanup())

    async def stop(self) -> None:
        tasks = list(self._tasks.values())
        if self._cleanup_task is not None:
            tasks.append(self._cleanup_task)
        for task in tasks:
            task.cancel()
        await asyncio.gather(*tasks, return_exceptions=True)

    def schedule(self, job_id: str) -> None:
        if job_id not in self._tasks:
            task = self._tasks[job_id] = asyncio.create_task(self._run(job_id))
            task.add_done_callback(lambda finished: self._forget(job_id, finished))

    def _forget(self, job_id: str, task: asyncio.Task) -> None:
        self._tasks.pop(job_id, None)
        if not task.cancelled() and task.exception() is not None:
            logger.error("Could not complete AI job %s", job_id)

    def cancel(self, job_id: str) -> None:
        if task := self._tasks.get(job_id):
            task.cancel()

    async def drain(self) -> None:
        """Wait for currently scheduled work, including queued jobs."""
        await asyncio.gather(*tuple(self._tasks.values()), return_exceptions=True)

    def _claim_job(self, job_id: str) -> tuple[str, dict, int] | None:
        with self.sessions.begin() as db:
            job = db.get(AIJob, job_id, with_for_update=True)
            if job is None or job.status != "queued":
                return None
            if job.error_code is not None:
                finish_job(job, "failed", error_code=job.error_code)
                return None
            job.status = "running"
            job.started_at = utcnow()
            return job.kind, job.request, job.space_id

    def _finish_job(self, job_id: str, status: str, result: dict | None, error_code: str | None) -> None:
        with self.sessions.begin() as db:
            job = db.get(AIJob, job_id, with_for_update=True)
            if job is not None and job.status == "running":
                finish_job(job, status, result=result, error_code=error_code)
        clean_uploads(self.upload_root, job_id)

    async def _run(self, job_id: str) -> None:
        async with self._slots:
            claimed = await run_in_threadpool(self._claim_job, job_id)
            if claimed is None:
                await run_in_threadpool(clean_uploads, self.upload_root, job_id)
                return
            kind, request, space_id = claimed
            try:
                sessions = sessionmaker(
                    bind=self.sessions.kw["bind"], autoflush=False, info={"space_id": space_id},
                )
                result = await _HANDLERS[kind](sessions, request, self.upload_root / job_id)
                status, error_code = "succeeded", None
            except (ai_client.AIError, APIError) as error:
                status, result, error_code = "failed", None, error.code
            except Exception:
                logger.error("AI job %s failed unexpectedly", job_id)
                status, result, error_code = "failed", None, "internal_error"
            await run_in_threadpool(self._finish_job, job_id, status, result, error_code)

    def prune(self) -> None:
        now = utcnow()
        with self.sessions.begin() as db:
            prune_daily_usage(db, now)
        with self.sessions.begin() as db:
            cutoff = now - SESSION_LIFETIME
            session_ids = db.scalars(select(AccountSession.id).where(
                AccountSession.last_used_at <= cutoff,
            ).order_by(AccountSession.id)).all()
            for session_id in session_ids:
                session = db.get(AccountSession, session_id, with_for_update=True)
                if session is not None and session.last_used_at <= cutoff:
                    db.delete(session)
        with self.sessions.begin() as db:
            prune_receipts(db, now)
            prune_holds(db, now)
            expired = list(db.scalars(select(AIJob).where(AIJob.expires_at <= now)))
            for job in expired:
                db.delete(job)
        for job in expired:
            clean_uploads(self.upload_root, job.id)
        with media.file_transaction(), self.sessions() as db:
            with db.begin():
                hashes = purge_deleted(db, now - timedelta(days=30))
            for digest in hashes:
                media.delete_files_if_unused(db, digest)

    async def _cleanup(self) -> None:
        while True:
            await asyncio.sleep(CLEANUP_INTERVAL)
            try:
                await run_in_threadpool(self.prune)
            except Exception as exc:
                log_failure(logger, "Could not prune expired records", exc)

    def list_jobs(self, space_id: int) -> list[JobSummary]:
        with self.sessions() as db:
            jobs = db.scalars(select(AIJob).options(defer(AIJob.request), defer(AIJob.result)).where(
                AIJob.space_id == space_id,
                AIJob.status.in_(ACTIVE_STATUSES) | (AIJob.expires_at > utcnow()),
            ).order_by(AIJob.created_at.desc(), AIJob.id.desc()))
            return [JobSummary.model_validate(job) for job in jobs]

    def get_job(self, job_id: str, space_id: int) -> JobDetail:
        with self.sessions() as db:
            job = db.scalar(select(AIJob).options(defer(AIJob.request)).where(
                AIJob.id == job_id, AIJob.space_id == space_id,
            ))
            if job is None or (job.expires_at is not None and job.expires_at <= utcnow()):
                raise job_not_found()
            return JobDetail.model_validate(job)

    async def wait(self, job_id: str, duration: float) -> bool:
        """Wait without cancelling the worker if the HTTP request ends."""
        task = self._tasks.get(job_id)
        if task is None:
            return True
        done, _ = await asyncio.wait({task}, timeout=duration)
        return bool(done)
