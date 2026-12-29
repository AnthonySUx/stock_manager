"""Exercise cancellation while a shared-account response becomes available."""

import asyncio
from datetime import datetime
from uuid import UUID

import httpx
import pytest

from stock_manager.api import account_service, account_sync

SERVICE_ID = "5c40d521-41cb-4f2b-a3b1-7866efa1ff04"
SUBJECT = "9d36be01-f1c1-467b-ad78-eccb6c0dbaa0"


@pytest.mark.parametrize("worker", ["_periodic", "_hints", "_nightly"])
def test_shutdown_reaches_all_response_and_cancellation_offsets(worker, monkeypatch):
    async def inline(function, *args):
        return function(*args)

    monkeypatch.setattr(account_sync, "run_in_threadpool", inline)

    async def run():
        failures = []
        for response_offset in range(10):
            for cancellation_offset in range(10):
                if not await close_during_response(response_offset, cancellation_offset):
                    failures.append((response_offset, cancellation_offset))
        assert not failures, f"{worker} did not finish when response/cancellation offsets were {failures}"

    async def close_during_response(response_offset, cancellation_offset):
        entered = asyncio.Event()
        never = asyncio.Event()

        async def respond(_request):
            entered.set()
            for _ in range(response_offset):
                await asyncio.sleep(0)
            return httpx.Response(200, json={
                "service_id": SERVICE_ID,
                "accounts": [{"account_id": SUBJECT, "state": "deleted"}],
            })

        monkeypatch.setattr(account_service, "_transport", httpx.MockTransport(respond))
        settings = account_service.Settings("https://account-service.test", UUID(SERVICE_ID), b"a" * 32, (), ())
        service = account_service.AccountService(settings)
        first_wait = True

        async def wait(_seconds):
            nonlocal first_wait
            if worker == "_nightly" and first_wait:
                first_wait = False
                return
            await never.wait()

        sync = account_sync.AccountSync(service, None, lambda: datetime(2026, 1, 1), wait=wait)
        sync._local_rows = lambda subject=None: [(1, SUBJECT)]
        sync._eligible = lambda: (1, [(1, SUBJECT)])
        sync._apply = lambda *_args: None
        sync._cleanup_one = lambda *_args: None
        if worker == "_hints":
            sync.enqueue(SUBJECT)
        task = asyncio.create_task(getattr(sync, worker)())
        sync._tasks = [task]
        close = None
        try:
            await entered.wait()
            for _ in range(cancellation_offset):
                await asyncio.sleep(0)
            close = asyncio.create_task(sync.close())
            # All configured work awaits this loop only. A second cancellation is
            # solely for disposal of a baseline task that swallowed the first.
            for _ in range(30):
                if close.done():
                    return task.done() and close.exception() is None
                await asyncio.sleep(0)
            return False
        finally:
            if not task.done():
                task.cancel()
            await asyncio.gather(task, return_exceptions=True)
            if close is not None:
                await asyncio.gather(close, return_exceptions=True)
            await service.close()

    asyncio.run(asyncio.wait_for(run(), timeout=2))
