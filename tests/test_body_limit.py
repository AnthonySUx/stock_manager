import asyncio
import json

import pytest

from stock_manager.api.body_limit import MAX_BODY_BYTES
from stock_manager.api.main import create_app
from tests.conftest import TEST_API_TOKEN

EXPLORE = "/api/recipes/explore"
ORIGIN = "http://localhost:8081"


def _scope(path, headers):
    return {
        "type": "http", "asgi": {"version": "3.0", "spec_version": "2.4"},
        "http_version": "1.1", "method": "POST", "scheme": "http", "path": path,
        "root_path": "", "query_string": b"", "server": ("testserver", 80),
        "client": ("127.0.0.1", 12345), "headers": headers,
    }


async def _request(app, path, headers, chunks):
    messages = []
    reads = 0

    async def receive():
        nonlocal reads
        reads += 1
        return {"type": "http.request", "body": chunks[reads - 1], "more_body": reads < len(chunks)}

    async def send(message):
        messages.append(message)

    await app(_scope(path, headers), receive, send)
    return messages, reads


@pytest.mark.parametrize(("length", "expected_reads"), [
    (2 * MAX_BODY_BYTES, 0),
    (None, 3),
    (MAX_BODY_BYTES, 3),
])
def test_unauthenticated_json_stops_before_reading_entire_body(length, expected_reads):
    headers = [(b"content-type", b"application/json"), (b"origin", ORIGIN.encode())]
    if length is not None:
        headers.append((b"content-length", str(length).encode()))
    chunk = b"x" * (MAX_BODY_BYTES // 2)
    messages, reads = asyncio.run(_request(create_app(), EXPLORE, headers, [chunk] * 4))
    assert reads == expected_reads
    assert messages[0]["status"] == 413
    assert dict(messages[0]["headers"])[b"access-control-allow-origin"] == ORIGIN.encode()
    assert json.loads(messages[1]["body"]) == {
        "code": "payload_too_large", "params": {"max_bytes": MAX_BODY_BYTES},
        "detail": "Request body exceeds the size limit",
    }


def test_exact_limit_is_accepted_without_content_length(client, fake_ai):
    body = b'{"mode":"natural_language","natural_language":"Dinner","locale":"en"}'
    body = body.ljust(MAX_BODY_BYTES)
    fake_ai.reply = '{"ideas":[{"title":"Soup"}]}'
    response = client.post(EXPLORE, headers={"Content-Type": "application/json"}, content=iter([body[:100], body[100:]]))
    assert response.status_code == 200
    assert len(fake_ai.requests) == 1


@pytest.mark.parametrize(("path", "media_type"), [
    ("/api/recipes/import", "application/json"),
    ("/api/recipes/import", "multipart/form-data"),
    ("/api/intake/parse", "multipart/form-data"),
    ("/api/intake/parse-jobs", "multipart/form-data"),
    ("/api/speech/transcribe", "multipart/form-data"),
    ("/api/recipes/1/photos", "multipart/form-data"),
    ("/api/dining-notes/1/photos", "multipart/form-data"),
    ("/api/restock/1/photos", "multipart/form-data"),
])
def test_oversized_upload_can_reach_route_authentication(client, path, media_type):
    response = client.post(path, headers={
        "Content-Type": media_type, "Authorization": "",
    }, content=b"x" * (MAX_BODY_BYTES + 1))
    assert response.status_code == 401


@pytest.mark.parametrize(("path", "media_type"), [
    (EXPLORE, "multipart/form-data"),
    ("/api/intake/parse", "application/json"),
    ("/api/intake/parse-jobs", "application/json"),
    ("/api/recipes/1/photos", "application/json"),
    ("/api/recipes/1/nested/photos", "multipart/form-data"),
])
def test_spoofed_or_non_multipart_path_is_limited(client, path, media_type):
    response = client.post(path, headers={"Content-Type": media_type}, content=b"x" * (MAX_BODY_BYTES + 1))
    assert response.status_code == 413
    assert response.json()["code"] == "payload_too_large"


def test_explore_stream_sends_first_idea_before_provider_finishes(client, fake_ai, monkeypatch):
    from stock_manager.api import explore_services

    async def run():
        got_first_idea = asyncio.Event()
        events = []

        async def provider(system, user, *, on_text, **_):
            on_text('{"ideas":[{"title":"Soup"},')
            await asyncio.wait_for(got_first_idea.wait(), timeout=1)
            on_text('{"title":"Salad"}]}')
            return {"ideas": [{"title": "Soup"}, {"title": "Salad"}]}

        monkeypatch.setattr(explore_services, "chat_json", provider)
        sent = False

        async def receive():
            nonlocal sent
            if sent:
                await asyncio.Future()
            sent = True
            return {
                "type": "http.request",
                "body": b'{"mode":"natural_language","natural_language":"Dinner","locale":"en"}',
            }

        async def send(message):
            if message["type"] == "http.response.body" and message.get("body"):
                event = message["body"].splitlines()[0].decode()
                events.append(event)
                if event == "event: idea":
                    got_first_idea.set()

        scope = _scope(EXPLORE + "/stream", [
            (b"content-type", b"application/json"), (b"authorization", f"Bearer {TEST_API_TOKEN}".encode()),
        ])
        await client.app(scope, receive, send)
        assert events == ["event: idea", "event: idea", "event: done"]

    client.portal.call(run)
