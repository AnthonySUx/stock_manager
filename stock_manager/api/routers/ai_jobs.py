"""Read, wait for, and cancel background AI jobs."""

import asyncio
from typing import Annotated
from uuid import UUID

from fastapi import APIRouter, Depends, Query, Request, Response
from fastapi.responses import StreamingResponse
from sqlalchemy.orm import Session
from starlette.concurrency import run_in_threadpool

from stock_manager.api.ai_job_runner import AIJobRunner
from stock_manager.api.ai_job_schemas import JobDetail, JobSummary
from stock_manager.api.ai_job_services import ACTIVE_STATUSES, clean_uploads, remove_job
from stock_manager.api.auth import AuthContext, require_auth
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
BusinessAuth = Annotated[AuthContext, Depends(require_auth)]


@router.get("", response_model=list[JobSummary])
async def list_jobs(runner: JobRunner, auth: BusinessAuth):
    return await run_in_threadpool(runner.list_jobs, auth.space_id)


@router.get("/{job_id}", response_model=JobDetail)
async def get_job(job_id: UUID, runner: JobRunner, auth: BusinessAuth, wait: Annotated[int, Query(ge=0, le=25)] = 0):
    key = str(job_id)
    job = await run_in_threadpool(runner.get_job, key, auth.space_id)
    if wait and job.status in ACTIVE_STATUSES:
        await runner.wait(key, min(wait, POLL_WAIT))
        job = await run_in_threadpool(runner.get_job, key, auth.space_id)
    return job


async def _download(runner: AIJobRunner, job: JobDetail, space_id: int):
    key = str(job.job_id)
    loop = asyncio.get_running_loop()
    deadline = loop.time() + DOWNLOAD_WAIT
    while job.status in ACTIVE_STATUSES:
        remaining = deadline - loop.time()
        if remaining <= 0:
            break
        completed = await runner.wait(key, min(DOWNLOAD_KEEPALIVE, remaining))
        try:
            job = await run_in_threadpool(runner.get_job, key, space_id)
        except APIError:
            # The row can be removed after it reaches a terminal status.
            break
        if completed or job.status not in ACTIVE_STATUSES or loop.time() >= deadline:
            break
        yield b" "
    yield job.model_dump_json().encode()


@router.get("/{job_id}/result-download")
async def download_result(job_id: UUID, runner: JobRunner, auth: BusinessAuth):
    job = await run_in_threadpool(runner.get_job, str(job_id), auth.space_id)
    return StreamingResponse(_download(runner, job, auth.space_id), media_type="application/json")


@router.delete("/{job_id}", status_code=204)
async def cancel_or_delete_job(
    job_id: UUID, runner: JobRunner, actor: ActivityActor, db: Annotated[Session, Depends(get_session)],
) -> Response:
    key = str(job_id)
    if await run_in_threadpool(remove_job, db, key, member=actor.member, operation_id=actor.operation_id):
        runner.cancel(key)
    await run_in_threadpool(clean_uploads, runner.upload_root, key)
    return Response(status_code=204)
