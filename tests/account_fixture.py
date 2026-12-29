"""Contract-checked account service double used by stock manager API tests."""

import json
from datetime import datetime, timedelta
from pathlib import Path
from threading import Event
from uuid import uuid4

import httpx
import pytest
import yaml
from jsonschema import Draft202012Validator

from stock_manager.api import account_service

SERVICE_ID = "5c40d521-41cb-4f2b-a3b1-7866efa1ff04"
SERVICE_KEY = "disposable-account-upstream-key-12345"
NOTIFY_KEY = "disposable-account-notification-key-12345"
NOTIFY_ROLLED_KEY = "disposable-account-notification-key-56789"
PET_KEY = "disposable-pet-manager-internal-key-12345"
PET_ROLLED_KEY = "disposable-pet-manager-internal-key-56789"
VERIFIER = "V" * 43

_CONTRACTS = {
    name: yaml.safe_load((Path(__file__).parent / "contracts" / f"{name}.yaml").read_text())
    for name in ("account-service", "app-integration")
}


def assert_schema(name, schema, value):
    contract = _CONTRACTS[name]
    validator = Draft202012Validator(contract, format_checker=Draft202012Validator.FORMAT_CHECKER)
    validator.evolve(schema=schema).validate(value)


def assert_response(path, method, response, expected):
    assert response.status_code == expected, response.text
    spec = _CONTRACTS["app-integration"]["paths"][path][method]["responses"][str(expected)]
    if "content" in spec:
        assert_schema("app-integration", spec["content"]["application/json"]["schema"], response.json())
    else:
        assert not response.content


class FakeAccountService:
    def __init__(self):
        self.account_ids = {}
        self.logins = {}
        self.confirmations = {}
        self.versions = {}
        self.requests = []
        self.errors = {}
        self.before_login_return = None
        self.before_confirmation_return = None
        self.start = datetime(2026, 1, 2)
        self.ready = Event()

    def now(self):
        return self.start

    def advance(self, **delta):
        self.start += timedelta(**delta)

    def subject(self, name):
        return self.account_ids.setdefault(name, str(uuid4()))

    def issue_login(self, name="owner", *, version=1, **overrides):
        subject = self.subject(name)
        self.versions.setdefault(subject, {"state": "active", "session_version": version})
        response = {
            "kind": "login", "account_id": subject, "service_id": SERVICE_ID,
            "session_version": version, "display_name": name, "locale": "zh-CN",
            **overrides,
        }
        code = uuid4().hex + "a" * 11
        self.logins[code] = response
        return {"code": code, "verifier": VERIFIER, "device_name": "Phone"}

    def confirm(self, subject, space_id, member_id, *, version=1, **overrides):
        code = uuid4().hex + "b" * 11
        self.confirmations[code] = {
            "kind": "confirmation", "account_id": subject, "service_id": SERVICE_ID,
            "session_version": version, "action": "space.remove_member",
            "resource": {"space_id": space_id, "member_id": member_id},
            **overrides,
        }
        return {"X-Action-Confirmation": code, "Idempotency-Key": str(uuid4())}

    async def handle(self, request):
        path = request.url.path
        body = json.loads(request.content) if request.content else None
        contract = _CONTRACTS["account-service"]["paths"][path][request.method.lower()]
        if "requestBody" in contract:
            assert_schema("account-service", contract["requestBody"]["content"]["application/json"]["schema"], body)
        assert "cookie" not in request.headers
        if path != "/v1/config":
            assert request.headers["authorization"] == "Bearer " + SERVICE_KEY
        else:
            assert "authorization" not in request.headers
        self.requests.append((path, body))
        if options := self.errors.get(path):
            outcome = options.pop(0)
            if isinstance(outcome, Exception):
                raise outcome
            return outcome
        if path == "/v1/config":
            self.ready.set()
            return httpx.Response(200, json={
                "service_id": SERVICE_ID, "email_verification": False, "client_iterations": 600_000,
            })
        if path == "/internal/v1/accounts/status":
            self.ready.set()
            return httpx.Response(200, json={
                "service_id": SERVICE_ID,
                "accounts": [
                    {"account_id": subject, **self.versions.get(subject, {"state": "unknown"})}
                    for subject in body["account_ids"]
                ],
            })
        if body["kind"] == "login":
            response = self.logins.get(body["code"]) if body["verifier"] == VERIFIER else None
            if self.before_login_return:
                await self.before_login_return()
        else:
            response = self.confirmations.get(body["code"])
            if self.before_confirmation_return:
                await self.before_confirmation_return()
        if response is None:
            return httpx.Response(403, json={"code": "grant_invalid", "params": {}, "detail": "Invalid grant"})
        return httpx.Response(200, json=response)


@pytest.fixture
def fake_account_service(monkeypatch):
    fake = FakeAccountService()
    for name, value in {
        "ACCOUNT_SERVICE_URL": "http://account-service.test",
        "ACCOUNT_SERVICE_ID": SERVICE_ID,
        "ACCOUNT_SERVICE_KEY": SERVICE_KEY,
        "ACCOUNT_NOTIFY_KEYS": NOTIFY_KEY + "," + NOTIFY_ROLLED_KEY,
        "PET_MANAGER_SERVICE_KEYS": PET_KEY + "," + PET_ROLLED_KEY,
    }.items():
        monkeypatch.setenv(name, value)
    monkeypatch.setattr(account_service, "_transport", httpx.MockTransport(fake.handle))
    return fake


def bearer(token):
    return {"Authorization": f"Bearer {token}"}


def notice(client, subject, *, key=NOTIFY_KEY):
    return client.post("/api/internal/account-changed", json={"account_id": subject}, headers=bearer(key))



def sign_in(client, name="owner@example.test", **fields):
    fake = client.app.state.fake_accounts
    body = fake.issue_login(name, display_name=fields.get("display_name", "Owner"))
    result = client.post("/api/auth/session", json=body)
    assert_response("/api/auth/session", "post", result, 201)
    client.portal.call(client.app.state.account_sync._queue.join)
    return result


def removal_headers(client, auth, space_id, member_id, **fields):
    account = client.get("/api/account", headers=auth).json()
    return auth | client.app.state.fake_accounts.confirm(account["account_id"], space_id, member_id, **fields)


def clean_deleted_account(client, headers):
    subject = client.get("/api/account", headers=headers).json()["account_id"]
    fake = client.app.state.fake_accounts
    fake.versions[subject] = {"state": "deleted"}
    assert notice(client, subject).status_code == 202
    sync = client.app.state.account_sync
    client.portal.call(sync._queue.join)
    fake.advance(hours=21)
    client.portal.call(sync.clean)
