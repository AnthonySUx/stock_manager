"""Shared waiting for background AI jobs in tests."""

import time

from stock_manager.api.ai_job_services import ACTIVE_STATUSES


def finished_job(client, job_id: str, timeout: float = 10.0) -> dict:
    """Return a job's detail once its status and its worker have both finished.

    Test fixtures shorten the server's long-poll to a fraction of a second, so a
    single ``wait=25`` request can return before a slow CI runner finishes. The
    worker also removes uploads after it records the final status, so wait for
    the worker task too before a test inspects the upload directory.
    """
    deadline = time.monotonic() + timeout
    while True:
        detail = client.get(f"/api/ai-jobs/{job_id}?wait=25").json()
        if detail["status"] not in ACTIVE_STATUSES or time.monotonic() >= deadline:
            break
    remaining = max(0.0, deadline - time.monotonic())
    client.portal.call(client.app.state.ai_jobs.wait, job_id, remaining)
    return detail
