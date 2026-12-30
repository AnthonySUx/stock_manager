"""Daily AI admission with fake providers and isolated database connections."""

import json
from concurrent.futures import ThreadPoolExecutor
from contextlib import contextmanager
from datetime import datetime, timedelta
from threading import Barrier, Event

import httpx
import pytest
from fastapi.testclient import TestClient
from sqlalchemy import event, func, select
from sqlalchemy.orm import Session, sessionmaker

from stock_manager.api import ai_client, ai_job_runner, ai_job_services, asr_client, rate_limit
from stock_manager.api.db import get_session
from stock_manager.api.main import create_app
from stock_manager.api.models import Account, AIDailyUsage, AIJob
from tests.conftest import TEST_API_TOKEN
from tests.account_fixture import sign_in
from tests.test_ai_jobs import _images, _payload
from tests.test_space_isolation import _space
from tests.test_speech import _SUCCESS, _wav

pytestmark = pytest.mark.parametrize("db_engine", ["file"], indirect=True)

NOW = datetime(2026, 12, 27, 23, 59, 58, 300_000)
EXPLORE = "/api/recipes/explore"
STREAM = EXPLORE + "/stream"
INTAKE_JOB = "/api/intake/parse-jobs"
TEXT_JOB = "/api/recipes/parse-text-jobs"
IDEAS = {"ideas": [{"title": "Soup"}]}
DRAFT = {"title": "Soup", "steps": ["Cook."], "guess_notes": "Seasoning is uncertain."}
OPERATIONS = {"operations": []}
REQUEST = {"mode": "natural_language", "natural_language": "Soup", "locale": "en"}


@pytest.fixture
def app_factory(db_session, db_engine, monkeypatch, fake_ai, fake_account_service, tmp_path):
    monkeypatch.setattr("stock_manager.api.main.engine", db_engine)
    monkeypatch.setattr(rate_limit, "utcnow", lambda: NOW)
    monkeypatch.setenv("API_TOKEN", TEST_API_TOKEN)
    monkeypatch.delenv("API_AUTH_DISABLED", raising=False)
    monkeypatch.setenv("AI_JOB_TMP_DIR", str(tmp_path / "jobs"))
    monkeypatch.setenv("AI_DAILY_LIMIT_PER_ACCOUNT", "100")
    monkeypatch.setenv("AI_DAILY_LIMIT_TOTAL", "500")
    sessions = sessionmaker(bind=db_engine, autoflush=False)

    def independent_session():
        with sessions() as db:
            yield db

    @contextmanager
    def make(**client_options):
        app = create_app()
        app.state.fake_accounts = fake_account_service
        app.state.account_now = fake_account_service.now
        app.dependency_overrides[get_session] = independent_session
        with TestClient(app, headers={"Authorization": f"Bearer {TEST_API_TOKEN}"}, **client_options) as client:
            yield client

    return make


@pytest.fixture
def daily_client(app_factory):
    with app_factory() as client:
        yield client


def _usage(engine, *, day=NOW.date()):
    with Session(engine) as db:
        return dict(db.execute(select(AIDailyUsage.scope, AIDailyUsage.request_count).where(
            AIDailyUsage.usage_date == day,
        )).all())


def _limits(client, *, account=100, total=500, rolling=30):
    limiter = client.app.state.ai_rate_limiter
    limiter.per_account, limiter.total, limiter.per_window = account, total, rolling
    return limiter


def _account_id(engine, subject):
    with Session(engine) as db:
        return db.scalar(select(Account.id).where(Account.subject == subject))


def _post(client, path=EXPLORE, *, headers=None):
    return client.post(path, headers=headers, json=REQUEST)


@pytest.mark.parametrize(("path", "kwargs", "reply", "status"), [
    ("/api/intake/parse", {"json": _payload()}, OPERATIONS, 200),
    (EXPLORE, {"json": REQUEST}, IDEAS, 200),
    (STREAM, {"json": REQUEST}, IDEAS, 200),
    (EXPLORE + "/expand", {"json": {"idea": {"title": "Soup"}, "locale": "en"}}, DRAFT, 200),
    ("/api/speech/transcribe", {"files": {"audio": ("clip.wav", _wav())}}, None, 200),
    (INTAKE_JOB, {"json": _payload()}, OPERATIONS, 202),
    (TEXT_JOB, {"json": {"pages": [{"text": "Soup"}], "locale": "en"}}, DRAFT, 202),
    ("guess", {"json": {"locale": "en"}}, DRAFT, 202),
])
def test_each_ai_endpoint_charges_once(daily_client, db_engine, fake_ai, monkeypatch, path, kwargs, reply, status):
    client = daily_client
    if path == "guess":
        note = client.post("/api/dining-notes", json={"title": "Soup", "taste_notes": "Smoky"}).json()
        path = f"/api/dining-notes/{note['id']}/guess-recipe"
    assert _usage(db_engine) == {}
    asr_calls = []
    if reply is None:
        monkeypatch.setenv("AI_ASR_PROVIDER", "deepseek")
        ai_client.reload_config()

        def transcribe(request):
            asr_calls.append(request)
            return httpx.Response(200, json=_SUCCESS)

        monkeypatch.setattr(asr_client, "_transport", httpx.MockTransport(transcribe))
    else:
        fake_ai.reply = json.dumps(reply)
    response = client.post(path, **kwargs)
    assert response.status_code == status, response.text
    if status == 202:
        client.portal.call(client.app.state.ai_jobs.drain)
        assert client.get(f"/api/ai-jobs/{response.json()['job_id']}").json()["status"] == "succeeded"
    assert len(asr_calls or fake_ai.requests) == 1
    assert _usage(db_engine) == {"legacy": 1, "total": 1}
    for other in ("/api/capabilities", "/api/items", "/api/recipes/recommendations"):
        assert client.get(other).status_code == 200
    assert _usage(db_engine) == {"legacy": 1, "total": 1}


@pytest.mark.parametrize(("account", "total", "code"), [
    (2, 3, "ai_daily_limit"),
    (3, 2, "ai_service_daily_limit"),
])
def test_daily_boundary_is_atomic_and_stream_rejection_is_http(daily_client, db_engine, fake_ai, account, total, code):
    client = daily_client
    limiter = _limits(client, account=account, total=total, rolling=3)
    fake_ai.reply = json.dumps(IDEAS)
    for _ in range(2):
        assert _post(client).status_code == 200
    rejected = _post(client, STREAM)
    assert rejected.status_code == 429
    assert rejected.headers["content-type"].startswith("application/json")
    assert rejected.json()["code"] == code
    assert rejected.json()["params"] == {"retry_after": 2}
    assert "00:00 UTC" in rejected.json()["detail"]
    assert _post(client, STREAM).json()["code"] == code
    assert len(fake_ai.requests) == 2
    assert _usage(db_engine) == {"legacy": 2, "total": 2}
    assert len(limiter._requests[next(iter(limiter._requests))]) == 2


def test_account_usage_follows_devices_and_spaces(daily_client, db_engine, fake_ai, fake_account_service):
    client = daily_client
    _limits(client, account=1, total=2)
    fake_ai.reply = json.dumps(IDEAS)
    first_email, second_email, third_email = ("quota-a@example.test", "quota-b@example.test", "quota-c@example.test")
    _, first = _space(client, first_email, "Alpha")
    _, second = _space(client, second_email, "Beta")
    _, third = _space(client, third_email, "Gamma")
    shared = client.post("/api/spaces", headers=first, json={"name": "Other room"}).json()["id"]
    another_token = sign_in(client, first_email).json()["token"]
    other = {"Authorization": f"Bearer {another_token}", "X-Space-Id": str(shared)}
    assert _post(client, headers=first).status_code == 200
    assert _post(client, headers=other).json()["code"] == "ai_daily_limit"
    assert _post(client, headers=second).status_code == 200
    assert _post(client, headers=third).json()["code"] == "ai_service_daily_limit"
    assert len(fake_ai.requests) == 2
    assert _usage(db_engine) == {
        f"account:{_account_id(db_engine, fake_account_service.subject(first_email))}": 1,
        f"account:{_account_id(db_engine, fake_account_service.subject(second_email))}": 1,
        f"account:{_account_id(db_engine, fake_account_service.subject(third_email))}": 0,
        "total": 2,
    }


def test_restart_and_utc_rollover(app_factory, db_engine, fake_ai, monkeypatch):
    monkeypatch.setenv("AI_DAILY_LIMIT_PER_ACCOUNT", "1")
    fake_ai.reply = json.dumps(IDEAS)
    with app_factory() as client:
        monkeypatch.setenv("AI_DAILY_LIMIT_PER_ACCOUNT", "2")
        assert _post(client).status_code == 200
        assert _post(client).json()["code"] == "ai_daily_limit"
    monkeypatch.setenv("AI_DAILY_LIMIT_PER_ACCOUNT", "1")
    monkeypatch.setenv("API_AUTH_DISABLED", "true")
    with app_factory() as client:
        reject = _post(client, headers={"Authorization": ""})
        assert reject.json()["code"] == "ai_daily_limit"
        assert reject.json()["params"] == {"retry_after": 2}
        now = datetime(2026, 12, 28)
        monkeypatch.setattr(rate_limit, "utcnow", lambda: now)
        assert _post(client, headers={"Authorization": ""}).status_code == 200
        assert _post(client).json()["params"] == {"retry_after": 86400}
    assert _usage(db_engine) == _usage(db_engine, day=now.date()) == {"legacy": 1, "total": 1}
    assert len(fake_ai.requests) == 2


@pytest.mark.parametrize("setting", ["AI_DAILY_LIMIT_PER_ACCOUNT", "AI_DAILY_LIMIT_TOTAL"])
@pytest.mark.parametrize("value", ["0", "-1", "1.5", ""])
def test_daily_limits_validate_positive_startup_settings(app_factory, monkeypatch, setting, value):
    monkeypatch.setenv(setting, value)
    with pytest.raises(RuntimeError, match=setting):
        with app_factory():
            pytest.fail("invalid daily limit accepted at startup")


def test_invalid_sync_input_costs_one_but_invalid_job_does_not(daily_client, db_engine, fake_ai):
    assert daily_client.post(EXPLORE, json={"mode": "bad"}).status_code == 422
    assert daily_client.post(TEXT_JOB, json={"pages": []}).status_code == 422
    assert daily_client.post("/api/intake/parse", content=b"{", headers={"Content-Type": "application/json"}).status_code == 422
    assert _usage(db_engine) == {"legacy": 2, "total": 2}
    assert fake_ai.requests == []


@pytest.mark.parametrize("failure", ["commit", "account", "total"])
def test_job_failure_rolls_back_usage_and_removes_images(daily_client, db_engine, monkeypatch, fake_ai, failure):
    client = daily_client
    limiter = _limits(client, account=1 if failure == "account" else 2,
                      total=1 if failure == "total" else 500, rolling=2)
    monkeypatch.setenv("AI_VISION_ENABLED", "true")
    ai_client.reload_config()
    root = client.app.state.ai_jobs.upload_root
    if failure != "commit":
        fake_ai.reply = json.dumps(IDEAS)
        assert _post(client).status_code == 200
        initial = {"legacy": 1, "total": 1}
    else:
        initial = {"legacy": 0, "total": 0}

    written = []
    original_store = ai_job_services._store_uploads
    original_commit = Session.commit

    def record_upload(root, job_id, images):
        files = original_store(root, job_id, images)
        written.extend(files)
        return files

    monkeypatch.setattr(ai_job_services, "_store_uploads", record_upload)

    def fail_job_commit(db):
        if db.in_transaction() and list(root.glob("*/*.jpg")):
            assert len(limiter._requests[next(iter(limiter._requests))]) == 1
            assert dict(db.execute(select(AIDailyUsage.scope, AIDailyUsage.request_count)).all()) == {
                "legacy": 1, "total": 1,
            }
            raise RuntimeError("test commit failed")
        return original_commit(db)

    with monkeypatch.context() as patch:
        if failure == "commit":
            patch.setattr(Session, "commit", fail_job_commit)
            with pytest.raises(RuntimeError, match="test commit failed"):
                client.post(INTAKE_JOB, files=_images(2))
        else:
            rejected = client.post(INTAKE_JOB, files=_images(2))
            assert rejected.status_code == 429
            assert rejected.json()["code"] == ("ai_daily_limit" if failure == "account" else "ai_service_daily_limit")
    assert written == ["0.jpg", "1.jpg"]
    assert not list(root.glob("*"))
    with Session(db_engine) as db:
        assert db.scalar(select(func.count()).select_from(AIJob.__table__)) == 0
    assert _usage(db_engine) == initial
    assert len(limiter._requests[next(iter(limiter._requests))]) == len(fake_ai.requests)


def test_retries_failure_and_cancellation_keep_daily_usage(daily_client, db_engine, fake_ai, monkeypatch):
    client = daily_client
    fake_ai.responses = ['{"ideas":[]}', json.dumps(IDEAS), '{"not_cooking":true}', 'not JSON']
    assert _post(client).status_code == 200
    assert _post(client).status_code == 200
    assert _post(client).status_code == 502
    runner = client.app.state.ai_jobs
    monkeypatch.setattr(runner, "schedule", lambda job_id: None)
    job = client.post(INTAKE_JOB, json=_payload()).json()["job_id"]
    assert client.delete(f"/api/ai-jobs/{job}").status_code == 204
    assert len(fake_ai.requests) == 4
    assert _usage(db_engine) == {"legacy": 4, "total": 4}


def test_resuming_job_after_restart_does_not_charge_again(app_factory, db_engine, fake_ai, monkeypatch):
    fake_ai.reply = json.dumps(OPERATIONS)
    with app_factory() as client:
        with monkeypatch.context() as patch:
            patch.setattr(client.app.state.ai_jobs, "schedule", lambda job_id: None)
            job = client.post(INTAKE_JOB, json=_payload()).json()["job_id"]
    assert fake_ai.requests == []
    with app_factory() as client:
        client.portal.call(client.app.state.ai_jobs.drain)
        assert client.get(f"/api/ai-jobs/{job}").json()["status"] == "succeeded"
    assert len(fake_ai.requests) == 1
    assert _usage(db_engine) == {"legacy": 1, "total": 1}


def test_prune_drops_only_days_older_than_thirty(daily_client, db_engine, monkeypatch):
    monkeypatch.setattr(ai_job_runner, "utcnow", lambda: NOW)
    with Session(db_engine) as db, db.begin():
        for age in (0, 29, 30, 31):
            db.add(AIDailyUsage(usage_date=NOW.date() - timedelta(days=age), scope="total", request_count=1))
    daily_client.app.state.ai_jobs.prune()
    with Session(db_engine) as db:
        assert set(db.scalars(select(AIDailyUsage.usage_date))) == {
            NOW.date() - timedelta(days=age) for age in (0, 29, 30)
        }


def _together(client, headers, path, payload, engine, *, new_accounts=False):
    ready_done = Event()
    ready = Barrier(len(headers), action=ready_done.set)
    mysql = engine.dialect.name == "mysql"
    blocked_in_database = path == EXPLORE or mysql
    shared_done = Event()
    shared_row = Barrier(len(headers), action=shared_done.set) if new_accounts and mysql else None
    connections = set()

    def synchronize(conn, cursor, statement, params, context, executemany):
        if not statement.startswith("INSERT INTO ai_daily_usage"):
            return
        if not ready_done.is_set():
            connections.add(id(conn.connection.dbapi_connection))
            ready.wait(15)
        elif (shared_row is not None and not shared_done.is_set()
              and context.compiled_parameters[0]["scope"] == "total"):
            shared_row.wait(15)

    def send(auth):
        if not blocked_in_database:
            ready.wait(15)
        return client.post(path, headers=auth, json=payload)

    if blocked_in_database:
        event.listen(engine, "before_cursor_execute", synchronize)
    try:
        with ThreadPoolExecutor(max_workers=len(headers)) as pool:
            results = list(pool.map(send, headers))
        if blocked_in_database:
            assert len(connections) == len(headers)
        return results
    finally:
        if blocked_in_database:
            event.remove(engine, "before_cursor_execute", synchronize)


@pytest.mark.parametrize("cap", ["account", "total"])
def test_concurrent_requests_fight_for_only_one_remaining_call(daily_client, db_engine, fake_ai, cap):
    client = daily_client
    fake_ai.reply = json.dumps(IDEAS)
    _limits(client, account=2 if cap == "account" else 100, total=2 if cap == "total" else 500)
    _, first = _space(client, "race-a@example.test", "Alpha")
    _, second = _space(client, "race-b@example.test", "Beta")
    assert _post(client, headers=first).status_code == 200
    responses = _together(client, [first, first if cap == "account" else second], EXPLORE, REQUEST, db_engine)
    assert sorted(r.status_code for r in responses) == [200, 429], [r.text for r in responses]
    assert next(r for r in responses if r.status_code == 429).json()["code"] == (
        "ai_daily_limit" if cap == "account" else "ai_service_daily_limit"
    )
    assert len(fake_ai.requests) == 2
    usage = _usage(db_engine)
    assert usage.pop("total") == 2 and sum(usage.values()) == 2


@pytest.mark.parametrize("path", [EXPLORE, INTAKE_JOB])
def test_first_requests_from_distinct_accounts_create_daily_rows_concurrently(daily_client, db_engine, fake_ai, path, fake_account_service):
    client = daily_client
    fake_ai.reply = json.dumps(IDEAS if path == EXPLORE else OPERATIONS)
    accounts = [f"first-{i}@example.test" for i in range(6)]
    headers = [_space(client, email, f"Account {i}")[1] for i, email in enumerate(accounts)]
    responses = _together(client, headers, path, REQUEST if path == EXPLORE else _payload(),
                          db_engine, new_accounts=True)
    expected_status = 200 if path == EXPLORE else 202
    assert [r.status_code for r in responses] == [expected_status] * len(accounts), [r.text for r in responses]
    if path == INTAKE_JOB:
        client.portal.call(client.app.state.ai_jobs.drain)
    assert len(fake_ai.requests) == len(accounts)
    assert _usage(db_engine) == {
        "total": len(accounts), **{f"account:{_account_id(db_engine, fake_account_service.subject(email))}": 1 for email in accounts},
    }


@pytest.mark.parametrize("path", [EXPLORE, INTAKE_JOB])
def test_full_service_rejects_three_first_requests_for_each_new_account(app_factory, db_engine, fake_ai, path, fake_account_service):
    if db_engine.dialect.name != "mysql":
        pytest.skip("需要 MySQL 的 REPEATABLE READ 锁行为")

    with Session(db_engine) as db, db.begin():
        db.add(AIDailyUsage(usage_date=NOW.date(), scope="total", request_count=500))

    rounds = []
    errors = []

    def capture_error(context):
        errors.append(context.original_exception.args[0])

    event.listen(db_engine, "handle_error", capture_error)
    try:
        with app_factory(raise_server_exceptions=False) as client:
            for index in range(8):
                email = f"full-{index}@example.test"
                _, auth = _space(client, email, f"Full {index}")
                scope = f"account:{_account_id(db_engine, fake_account_service.subject(email))}"
                assert scope not in _usage(db_engine)
                responses = _together(
                    client, [auth] * 3, path, REQUEST if path == EXPLORE else _payload(), db_engine,
                )
                rounds.append((sorted(r.status_code for r in responses), _usage(db_engine).get(scope)))
                assert all(r.json()["code"] == "ai_service_daily_limit" for r in responses if r.status_code == 429)
    finally:
        event.remove(db_engine, "handle_error", capture_error)

    assert [statuses for statuses, _ in rounds] == [[429] * 3] * 8, f"{rounds=} {errors=}"
    assert [count for _, count in rounds] == [0] * 8
    assert _usage(db_engine)["total"] == 500
    assert errors == []
    assert fake_ai.requests == []


def test_concurrent_first_jobs_survive_one_failed_commit(app_factory, db_engine, fake_ai, monkeypatch, fake_account_service):
    with app_factory(raise_server_exceptions=False) as client:
        _, auth = _space(client, "failed-first@example.test", "First")
        scope = f"account:{_account_id(db_engine, fake_account_service.subject('failed-first@example.test'))}"
        assert _usage(db_engine) == {}
        limiter = client.app.state.ai_rate_limiter
        monkeypatch.setattr(client.app.state.ai_jobs, "schedule", lambda job_id: None)
        original_commit = Session.commit
        original_charge = limiter.charge_daily
        failed = []

        def mark_charged(db, token):
            original_charge(db, token)
            db.info["test_daily_charged"] = True

        def fail_first_job_commit(db):
            if db.info.pop("test_daily_charged", False) and not failed:
                failed.append(True)
                raise RuntimeError("test job commit failed")
            return original_commit(db)

        monkeypatch.setattr(limiter, "charge_daily", mark_charged)
        monkeypatch.setattr(Session, "commit", fail_first_job_commit)
        responses = _together(client, [auth] * 3, INTAKE_JOB, _payload(), db_engine)

    assert [response.status_code for response in responses].count(500) == 1
    assert [response.status_code for response in responses].count(202) == 2
    assert failed == [True]
    assert _usage(db_engine) == {scope: 2, "total": 2}
    with Session(db_engine) as db:
        assert db.scalar(select(func.count()).select_from(AIJob.__table__)) == 2
    assert len(next(iter(limiter._requests.values()))) == 2
    assert fake_ai.requests == []


@pytest.mark.parametrize("path", [EXPLORE, INTAKE_JOB])
def test_midnight_between_initialization_and_charge(daily_client, db_engine, fake_ai, monkeypatch, path):
    limiter = daily_client.app.state.ai_rate_limiter
    original = limiter.ensure_daily_rows
    tomorrow = NOW.date() + timedelta(days=1)

    def cross_midnight(db, token):
        original(db, token)
        assert _usage(db_engine) == {"legacy": 0, "total": 0}
        monkeypatch.setattr(rate_limit, "utcnow", lambda: datetime.combine(tomorrow, datetime.min.time()))

    monkeypatch.setattr(limiter, "ensure_daily_rows", cross_midnight)
    fake_ai.reply = json.dumps(IDEAS if path == EXPLORE else OPERATIONS)
    response = daily_client.post(path, json=REQUEST if path == EXPLORE else _payload())
    assert response.status_code == (200 if path == EXPLORE else 202), response.text
    if path == INTAKE_JOB:
        daily_client.portal.call(daily_client.app.state.ai_jobs.drain)
    assert _usage(db_engine) == {"legacy": 0, "total": 0}
    assert _usage(db_engine, day=tomorrow) == {"legacy": 1, "total": 1}
    assert len(fake_ai.requests) == 1
