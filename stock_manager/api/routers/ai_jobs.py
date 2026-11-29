"""Read, wait for, and cancel background AI jobs."""

import asyncio
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, Query, Request, Response
from fastapi.responses import StreamingResponse
from sqlalchemy.orm import Session

from stock_manager.api.ai_job_runner import AIJobRunner
from stock_manager.api.ai_job_schemas import JobDetail, JobSummary
from stock_manager.api.ai_job_services import ACTIVE_STATUSES, clean_uploads, remove_job
from stock_manager.api.db import get_session
from stock_manager.api.errors import APIError
from stock_manager.api.members import ActivityActor

router = APIRouter()
POLL_WAIT = 25.0
DOWNLOAD_KEEPALIVE = 10.0
DOWNLOAD_WAIT = 600.0


def get_runner(request: Request) -> AIJobRunner:
    return request.app.state.ai_jobs


JobRunner = Annotated[AIJobRunner, Depends(get_runner)]


@router.get("", response_model=list[JobSummary])
async def list_jobs(runner: JobRunner):
    return runner.list_jobs()


@router.get("/{job_id}", response_model=JobDetail)
async def get_job(job_id: UUID, runner: JobRunner, wait: Annotated[int, Query(ge=0, le=25)] = 0):
    key = str(job_id)
    job = runner.get_job(key)
    if wait and job.status in ACTIVE_STATUSES:
        await runner.wait(key, min(wait, POLL_WAIT))
        job = runner.get_job(key)
    return job


async def _download(runner: AIJobRunner, job: JobDetail):
    key = str(job.job_id)
    loop = asyncio.get_running_loop()
    deadline = loop.time() + DOWNLOAD_WAIT
    while job.status in ACTIVE_STATUSES:
        remaining = deadline - loop.time()
        if remaining <= 0:
            break
        completed = await runner.wait(key, min(DOWNLOAD_KEEPALIVE, remaining))
        try:
            job = runner.get_job(key)
        except APIError:
            # The row can be removed after it reaches a terminal status.
            break
        if completed or job.status not in ACTIVE_STATUSES or loop.time() >= deadline:
            break
        yield b" "
    yield job.model_dump_json().encode()


@router.get("/{job_id}/result-download")
async def download_result(job_id: UUID, runner: JobRunner):
    job = runner.get_job(str(job_id))
    return StreamingResponse(_download(runner, job), media_type="application/json")


@router.delete("/{job_id}", status_code=204)
async def cancel_or_delete_job(
    job_id: UUID, runner: JobRunner, actor: ActivityActor, db: Annotated[Session, Depends(get_session)],
) -> Response:
    key = str(job_id)
    if remove_job(db, key, member=actor.member, operation_id=actor.operation_id):
        runner.cancel(key)
    else:
        clean_uploads(runner.upload_root, key)
    return Response(status_code=204)
