"""Transactional writes and temporary uploads for AI jobs."""

import logging
import os
import shutil
from datetime import timedelta
from pathlib import Path
from tempfile import gettempdir
from uuid import UUID, uuid4

from sqlalchemy import select
from sqlalchemy.orm import Session

from stock_manager.api import activity
from stock_manager.api.errors import APIError
from stock_manager.api.models import AIJob, utcnow
from stock_manager.api.rate_limit import AIRateLimiter

logger = logging.getLogger(__name__)
ACTIVE_STATUSES = ("queued", "running")
_RETENTION = timedelta(hours=24)
_IMAGE_EXTENSIONS = {"image/jpeg": "jpg", "image/png": "png", "image/webp": "webp"}


def job_directory() -> Path:
    return Path(os.environ.get("AI_JOB_TMP_DIR") or Path(gettempdir()) / "stock_manager_ai_jobs")


def clean_uploads(root: Path, job_id: str) -> None:
    try:
        UUID(job_id)
        shutil.rmtree(root / job_id)
    except (FileNotFoundError, ValueError):
        pass
    except OSError:
        logger.warning("Could not remove temporary uploads for job %s", job_id)


def _store_uploads(root: Path, job_id: str, images: list[dict]) -> list[str]:
    root.mkdir(mode=0o700, parents=True, exist_ok=True)
    directory = root / job_id
    directory.mkdir(mode=0o700)
    filenames = []
    for index, image in enumerate(images):
        filename = f"{index}.{_IMAGE_EXTENSIONS[image['mime']]}"
        (directory / filename).write_bytes(image["data"])
        filenames.append(filename)
    return filenames


@activity.audited()
def submit_job(db: Session, kind: str, payload: dict, *, limiter: AIRateLimiter, token: str | int | None,
               member=None, operation_id=None, upload_root: Path | None = None,
               images: list[dict] | None = None) -> str:
    job_id = str(uuid4())
    with limiter.accept(token):
        try:
            if images and upload_root is not None:
                payload = {**payload, "images": _store_uploads(upload_root, job_id, images)}
            job = AIJob(
                id=job_id, kind=kind, status="queued", member_id=activity.actor_member_id(member),
                account_id=db.info.get("session_account_id"), request=payload,
            )
            db.add(job)
            db.flush()
            # 文件和任务写入完成后再锁全站计数行。
            limiter.charge_daily(db, token)
            db.commit()
        except Exception:
            if images and upload_root is not None:
                clean_uploads(upload_root, job_id)
            raise
    return job_id


def finish_job(job: AIJob, status: str, *, result: dict | None = None, error_code: str | None = None) -> None:
    now = utcnow()
    job.status = status
    job.result = result
    job.error_code = error_code
    job.finished_at = now
    job.expires_at = now + _RETENTION


def job_not_found() -> APIError:
    return APIError(404, "ai_job_not_found", "AI job not found")


@activity.audited(ai_job="ai_job.cancel")
def _cancel_job(db: Session, job: AIJob, *, member=None, operation_id=None) -> None:
    finish_job(job, "cancelled")
    db.commit()


@activity.audited()
def _delete_job(db: Session, job: AIJob, *, member=None, operation_id=None) -> None:
    db.delete(job)
    db.commit()


def remove_job(db: Session, job_id: str, *, member, operation_id: str) -> bool:
    """Cancel active work or remove a finished job under the current request's operation ID."""
    job = db.scalar(select(AIJob).where(AIJob.id == job_id).with_for_update())
    if job is None or (job.expires_at is not None and job.expires_at <= utcnow()):
        raise job_not_found()
    cancelled = job.status in ACTIVE_STATUSES
    write = _cancel_job if cancelled else _delete_job
    write(db, job, member=member, operation_id=operation_id)
    return cancelled
