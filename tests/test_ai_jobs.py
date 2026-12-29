"""AI job lifecycle tests with SQLite, synthetic uploads, and stub providers."""

import asyncio
import json
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager, nullcontext
from datetime import timedelta
from threading import Event, get_ident, local
from types import SimpleNamespace
from uuid import uuid4

import pytest
from sqlalchemy import event, select

from stock_manager.api import ai_client, ai_job_runner, dining_guess, recipe_text_services, uploads
from stock_manager.api.intake_schemas import MAX_DRAFT_ITEMS, MAX_IMAGES, MAX_TEXT_LENGTH
from stock_manager.api.models import ActivityLog, AIJob, utcnow
from stock_manager.api.routers import ai_jobs, dining_notes, intake, recipes
from tests.ai_job_helpers import finished_job
from tests.test_intake_images import JPEG

SUBMIT = "/api/intake/parse-jobs"
JOBS = "/api/ai-jobs"
EMPTY_REPLY = {"operations": [], "unparsed_fragments": ["example"]}


def _payload(text="Milk"):
    return {"input": {"type": "text", "text": text}, "draft": {"items": []}}


def _images(count=1):
    return [("payload", (None, '{"draft":{"items":[]}}'))] + [
        ("images", ("test.jpg", JPEG, "image/jpeg")) for _ in range(count)
    ]


def _submit(client, **kwargs):
    response = client.post(SUBMIT, **kwargs)
    assert response.status_code == 202, response.text
    assert response.json()["status"] == "queued"
    return response.json()["job_id"]


@pytest.fixture
def job_client(monkeypatch, tmp_path, request, fake_ai):
    monkeypatch.setenv("AI_JOB_TMP_DIR", str(tmp_path / "uploads"))
    monkeypatch.setattr(ai_jobs, "POLL_WAIT", 0.2)
    fake_ai.reply = json.dumps(EMPTY_REPLY)
    return request.getfixturevalue("client")


@pytest.fixture
def pause_jobs(job_client, monkeypatch):
    runner = job_client.app.state.ai_jobs
    schedule = runner.schedule
    monkeypatch.setattr(runner, "schedule", lambda job_id: None)
    return schedule


def test_request_rollback_does_not_undo_worker_result(job_client, pause_jobs, db_session):
    runner = job_client.app.state.ai_jobs
    job_id = _submit(job_client, json=_payload())
    assert runner._claim_job(job_id)
    engine = db_session.get_bind()
    updated = Event()
    request_done = Event()

    # 在后台写入结果与提交之间结束一个读请求，强制触发请求会话的回滚。
    def pause_after_update(connection, cursor, statement, parameters, context, executemany):
        if statement.startswith("UPDATE ai_jobs"):
            updated.set()
            assert request_done.wait(10)

    event.listen(engine, "after_cursor_execute", pause_after_update)
    try:
        with ThreadPoolExecutor(max_workers=1) as pool:
            worker = pool.submit(runner._finish_job, job_id, "succeeded", EMPTY_REPLY, None)
            try:
                assert updated.wait(10)
                assert job_client.get("/api/items/999").status_code == 404
            finally:
                request_done.set()
            worker.result()
    finally:
        event.remove(engine, "after_cursor_execute", pause_after_update)

    job = db_session.get(AIJob, job_id)
    assert (job.status, job.result) == ("succeeded", EMPTY_REPLY)


def test_text_validation_quota_and_parse_result(job_client, fake_ai, monkeypatch):
    client = job_client
    client.app.state.ai_rate_limiter.per_window = 2
    for payload, code in [
        (_payload(" "), "intake_text_empty"),
        (_payload("x" * (MAX_TEXT_LENGTH + 1)), "intake_text_too_long"),
        ({**_payload(), "draft": {"items": [{
            "temporary_id": "cand_12345678", "confidence": 1, "source": {"input_kind": "text"},
        }] * (MAX_DRAFT_ITEMS + 1)}}, "intake_draft_too_large"),
    ]:
        response = client.post(SUBMIT, json=payload)
        assert response.status_code == 422 and response.json()["code"] == code
    with monkeypatch.context() as patch:
        patch.setattr(ai_client, "get_config", lambda: ai_client.AIConfig())
        assert client.post(SUBMIT, json=_payload()).json()["code"] == "ai_unavailable"
    assert fake_ai.requests == []
    sync = client.post("/api/intake/parse", json=_payload())
    assert sync.status_code == 200, sync.text
    job_id = _submit(client, json=_payload())
    assert client.post(SUBMIT, json=_payload()).json()["code"] == "rate_limited"
    assert finished_job(client, job_id)["result"] == sync.json()
    assert len(fake_ai.requests) == 2
    assert "result" not in client.get(JOBS).json()[0]


def test_image_validation_no_quota_until_acceptance(job_client, pause_jobs, monkeypatch):
    client = job_client
    client.app.state.ai_rate_limiter.per_window = 1
    monkeypatch.setenv("AI_VISION_ENABLED", "true")
    ai_client.reload_config()
    assert client.post(SUBMIT, files=_images(MAX_IMAGES + 1)).json()["code"] == "intake_images_too_many"
    files = _images()
    files[-1] = ("images", ("bad.jpg", b"not an image", "image/jpeg"))
    assert client.post(SUBMIT, files=files).json()["code"] == "intake_image_type_unsupported"
    with monkeypatch.context() as patch:
        patch.setattr(uploads, "MAX_IMAGE_BYTES", len(JPEG) - 1)
        assert client.post(SUBMIT, files=_images()).json()["code"] == "intake_image_too_large"
    job_id = _submit(client, files=_images())
    assert client.post(SUBMIT, files=_images()).json()["code"] == "rate_limited"
    client.portal.call(pause_jobs, job_id)
    assert finished_job(client, job_id)["status"] == "succeeded"


@pytest.mark.parametrize("outcome", ["succeeded", "failed", "cancelled"])
def test_image_cleanup_after_terminal_state(job_client, pause_jobs, fake_ai, db_session, monkeypatch, outcome):
    client = job_client
    runner = client.app.state.ai_jobs
    monkeypatch.setenv("AI_VISION_ENABLED", "true")
    ai_client.reload_config()
    if outcome == "failed":
        fake_ai.reply = '{"not_operations":[]}'
    job_id = _submit(client, files=_images())
    assert (runner.upload_root / job_id / "0.jpg").read_bytes() == JPEG
    assert db_session.get(AIJob, job_id).request["images"] == ["0.jpg"]
    db_session.rollback()
    if outcome == "cancelled":
        assert client.delete(f"{JOBS}/{job_id}").status_code == 204
    else:
        client.portal.call(pause_jobs, job_id)
        client.portal.call(runner.drain)
    detail = client.get(f"{JOBS}/{job_id}").json()
    assert detail["status"] == outcome
    if outcome == "failed":
        assert detail["error_code"] == "ai_upstream_error"
    assert not (runner.upload_root / job_id).exists()
    assert client.delete(f"{JOBS}/{job_id}").status_code == 204
    assert client.get(f"{JOBS}/{job_id}").json()["code"] == "ai_job_not_found"


@contextmanager
def _overlap_job_finishes(runner, second_job, third_job, monkeypatch):
    """Put the third job's UPDATE between the second job's commit and pool reset."""
    engine = runner.sessions.kw["bind"]
    finish = runner._finish_job
    current = local()
    second_reset = Event()
    third_updated = Event()
    second_returned = Event()

    def finish_job(job_id, *args):
        current.job_id = job_id
        try:
            if job_id == third_job:
                assert second_reset.wait(5)
            finish(job_id, *args)
        finally:
            if job_id == second_job:
                second_returned.set()
            del current.job_id

    def reset_connection(connection, record, state):
        # Pool reset runs before the connection's rollback-on-return.
        if getattr(current, "job_id", None) == second_job:
            second_reset.set()
            assert third_updated.wait(5)

    def after_execute(connection, cursor, statement, parameters, context, executemany):
        if getattr(current, "job_id", None) == third_job and statement.startswith("UPDATE ai_jobs"):
            third_updated.set()
            assert second_returned.wait(5)

    with monkeypatch.context() as patch:
        patch.setattr(runner, "_finish_job", finish_job)
        event.listen(engine, "reset", reset_connection)
        event.listen(engine, "after_cursor_execute", after_execute)
        try:
            yield
            assert all(gate.is_set() for gate in (second_reset, third_updated, second_returned))
        finally:
            event.remove(engine, "reset", reset_connection)
            event.remove(engine, "after_cursor_execute", after_execute)


@pytest.mark.parametrize("db_engine", ["file"], indirect=True)
def test_concurrency_limit_running_cancel_and_job_audits(job_client, db_session, monkeypatch):
    client = job_client
    runner = client.app.state.ai_jobs
    member_ids = []
    for name in ("Submitter", "Remover"):
        response = client.post("/api/members", json={"name": name, "color": "#123456"})
        assert response.status_code == 201, response.text
        member_ids.append(response.json()["id"])
    submitter, remover = member_ids
    submit_headers = {"X-Member-Id": str(submitter)}
    remove_headers = {"X-Member-Id": str(remover)}
    two_running = Event()
    calls = []
    cancelled = []
    release = asyncio.Event()

    async def hold(db, payload, uploads):
        assert db is not db_session
        entered = payload["payload"]["input"]["text"]
        calls.append(entered)
        if len(calls) == 2:
            two_running.set()
        try:
            await release.wait()
        except asyncio.CancelledError:
            cancelled.append(entered)
            raise
        return EMPTY_REPLY

    monkeypatch.setitem(ai_job_runner._HANDLERS, "intake_parse", hold)
    jobs = [_submit(client, json=_payload(text), headers=submit_headers) for text in ("one", "two", "three")]
    assert two_running.wait(1)
    listing = client.get(JOBS).json()
    # MySQL 中同一秒的任务按随机 ID 排序，位置不能代表提交顺序。
    assert len(listing) == len(jobs)
    assert {job["job_id"]: job["status"] for job in listing} == {
        jobs[0]: "running", jobs[1]: "running", jobs[2]: "queued",
    }
    assert client.delete(f"{JOBS}/{jobs[0]}", headers=remove_headers).status_code == 204
    overlap = _overlap_job_finishes(runner, jobs[1], jobs[2], monkeypatch) if (
        db_session.get_bind().dialect.name == "sqlite"
    ) else nullcontext()
    with overlap:
        client.portal.call(release.set)
        client.portal.call(runner.drain)
    assert cancelled == ["one"] and calls == ["one", "two", "three"]
    assert client.get(f"{JOBS}/{jobs[0]}").json()["status"] == "cancelled"
    assert client.get(f"{JOBS}/{jobs[2]}").json()["status"] == "succeeded"
    filters = {"entity_type": "ai_job", "entity_id": jobs[0]}
    response = client.get("/api/activity", params=filters)
    assert response.status_code == 200, response.text
    cancel_log, create_log = response.json()["items"]
    assert (cancel_log["action"], cancel_log["member_id"]) == ("ai_job.cancel", remover)
    assert (create_log["action"], create_log["member_id"]) == ("ai_job.create", submitter)
    assert cancel_log["operation_id"] != create_log["operation_id"]

    assert client.delete(f"{JOBS}/{jobs[0]}", headers=remove_headers).status_code == 204
    delete_log, _, _ = client.get("/api/activity", params=filters).json()["items"]
    assert (delete_log["action"], delete_log["member_id"]) == ("ai_job.delete", remover)
    assert delete_log["operation_id"] not in {create_log["operation_id"], cancel_log["operation_id"]}


def test_startup_recovers_jobs_and_cleans_expired_and_orphan_uploads(job_client, db_session, pause_jobs):
    client = job_client
    runner = client.app.state.ai_jobs
    queued = _submit(client, json=_payload())
    now = utcnow()
    ids = [str(uuid4()) for _ in range(3)]
    interrupted, expired, orphan = ids
    db_session.add_all([
        AIJob(id=interrupted, kind="intake_parse", status="running", request={}, started_at=now),
        AIJob(id=expired, kind="intake_parse", status="failed", request={}, finished_at=now - timedelta(days=2),
              expires_at=now - timedelta(days=1)),
    ])
    db_session.commit()
    for job_id in ids:
        (runner.upload_root / job_id).mkdir(parents=True)

    async def restart():
        await runner.stop()
        runner.schedule = pause_jobs
        runner.start()
        await runner.drain()

    client.portal.call(restart)
    assert client.get(f"{JOBS}/{queued}").json()["status"] == "succeeded"
    failed = client.get(f"{JOBS}/{interrupted}").json()
    assert (failed["status"], failed["error_code"]) == ("failed", "job_interrupted")
    assert client.get(f"{JOBS}/{expired}").status_code == 404
    assert all(not (runner.upload_root / job_id).exists() for job_id in ids)
    assert [row.action for row in db_session.scalars(select(ActivityLog))] == ["ai_job.create"]


def test_wait_timeout_and_download_keepalives(job_client, monkeypatch):
    client = job_client
    runner = client.app.state.ai_jobs
    release = asyncio.Event()
    monkeypatch.setattr(ai_jobs, "POLL_WAIT", 0.003)
    monkeypatch.setattr(ai_jobs, "DOWNLOAD_KEEPALIVE", 0.002)
    monkeypatch.setattr(ai_jobs, "DOWNLOAD_WAIT", 0.015)

    async def hold(db, payload, uploads):
        await release.wait()
        return EMPTY_REPLY

    monkeypatch.setitem(ai_job_runner._HANDLERS, "intake_parse", hold)
    job_id = _submit(client, json=_payload())
    path = f"{JOBS}/{job_id}"
    assert client.get(f"{path}?wait=25").json()["status"] == "running"
    # Advance the stream clock after its first keepalive without relying on database latency.
    ticks = iter((0.0, 0.0, 0.0, ai_jobs.DOWNLOAD_WAIT))
    download_loop = SimpleNamespace(time=lambda: next(ticks))
    with monkeypatch.context() as clock:
        clock.setattr(ai_jobs, "asyncio", SimpleNamespace(get_running_loop=lambda: download_loop))
        download = client.get(f"{path}/result-download")
    assert download.headers["content-type"] == "application/json"
    assert download.content.startswith(b" ")
    assert download.json()["status"] == "running"

    original_wait = runner.wait

    async def release_during_wait(key, seconds):
        release.set()
        return await original_wait(key, seconds)

    monkeypatch.setattr(runner, "wait", release_during_wait)
    # The wait returns as soon as the job finishes; the long cap only matters on a slow runner.
    monkeypatch.setattr(ai_jobs, "POLL_WAIT", 10.0)
    assert client.get(f"{path}?wait=25").json()["status"] == "succeeded"
    assert client.get(f"{path}/result-download").json() == client.get(path).json()


def test_ai_job_database_entries_run_off_the_event_loop(job_client, fake_ai, monkeypatch):
    client = job_client
    runner = client.app.state.ai_jobs
    loop_thread = client.portal.call(get_ident)
    calls = {}

    def observe(module, name):
        original = getattr(module, name)
        threads = calls[f"{getattr(module, '__name__', 'runner')}.{name}"] = []

        def traced(*args, **kwargs):
            threads.append(get_ident())
            return original(*args, **kwargs)

        monkeypatch.setattr(module, name, traced)

    for name in ("list_jobs", "get_job", "_claim_job", "_finish_job"):
        observe(runner, name)
    for module, name in (
        (ai_jobs, "remove_job"),
        (intake, "submit_job"),
        (recipes, "submit_job"),
        (dining_notes.dining_services, "submit_guess"),
        (ai_job_runner, "_prepare_intake_job"),
        (recipe_text_services, "_prepare_text_job"),
        (dining_guess, "_prepare_recipe_guess"),
    ):
        observe(module, name)

    intake_id = _submit(client, json=_payload())
    client.portal.call(runner.drain)
    assert client.get(JOBS).status_code == 200
    assert finished_job(client, intake_id)["status"] == "succeeded"
    assert client.get(f"{JOBS}/{intake_id}/result-download").status_code == 200
    assert client.delete(f"{JOBS}/{intake_id}").status_code == 204

    fake_ai.reply = json.dumps({"title": "Soup", "steps": ["Cook."], "guess_notes": "Seasoning is uncertain."})
    parsed = client.post("/api/recipes/parse-text-jobs", json={"pages": [{"text": "Soup"}], "locale": "en"})
    assert parsed.status_code == 202, parsed.text
    client.portal.call(runner.drain)
    note = client.post("/api/dining-notes", json={"title": "Soup", "taste_notes": "Smoky"}).json()
    guessed = client.post(f"/api/dining-notes/{note['id']}/guess-recipe", json={"locale": "en"})
    assert guessed.status_code == 202, guessed.text
    client.portal.call(runner.drain)
    assert all(calls.values()), calls
    assert all(loop_thread not in threads for threads in calls.values()), calls
