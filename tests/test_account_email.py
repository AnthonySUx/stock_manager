"""One-time email codes and notices using a recording mail sender."""

import hmac
import logging
from datetime import timedelta
from email.headerregistry import Address
from threading import current_thread

import pytest
from sqlalchemy import select

from scripts import reset_password
from stock_manager.api import account_email
from stock_manager.api.auth_kdf import decode_base64url, derive_client_keys, encode_base64url
from stock_manager.api.email_delivery import EmailDelivery
from stock_manager.api.models import Account, AccountSession, ActivityLog, EmailCode, utcnow
from tests.conftest import TestingSessionLocal
from tests.test_accounts import bearer, credentials, login, register


class MailRecorder:
    def __init__(self):
        self.messages = []
        self.threads = []
        self.fail = False

    def send(self, message):
        self.messages.append(message)
        self.threads.append(current_thread().name)
        if self.fail:
            raise RuntimeError(f"Fake delivery failure for {message.recipient} with {message.code}")


@pytest.fixture
def mail_app(monkeypatch, request):
    monkeypatch.setenv("EMAIL_DELIVERY", "log")
    recorder = MailRecorder()
    monkeypatch.setattr(EmailDelivery, "send", lambda self, message: recorder.send(message))
    return request.getfixturevalue("client"), recorder


def request_code(client, email, purpose="register"):
    return client.post("/api/auth/email-code", json={"email": email, "purpose": purpose})


def verified_registration(client, recorder, email="owner@example.test", **keys):
    response = request_code(client, email)
    assert response.status_code == 202
    code = recorder.messages[-1].code
    response = register(client, email, email_code=code, **keys)
    assert response.status_code == 201
    return response.json()["token"]


def test_register_code_and_registered_notice(mail_app, db_session, monkeypatch):
    client, mail = mail_app
    email = "owner@example.test"
    now = 0.0
    monkeypatch.setattr(client.app.state.account_limits, "clock", lambda: now)
    absent_code = register(client, email)
    assert absent_code.status_code == 422
    assert absent_code.json()["code"] == "email_code_invalid"
    assert not list(db_session.scalars(select(ActivityLog).execution_options(space_bypass=True)))

    pending = request_code(client, "  OWNER@EXAMPLE.TEST  ")
    assert (pending.status_code, pending.content) == (202, b"")
    message, = mail.messages
    assert message.recipient == email
    assert message.locale == "zh-CN"
    assert message.kind == "register"
    assert len(message.code) == 6 and message.code.isascii() and message.code.isdecimal()
    row = db_session.scalar(select(EmailCode))
    assert row.code_hash == hmac.digest(b"test-auth-secret", (row.id + message.code).encode(), "sha256").hex()
    assert row.email == email and row.account_id is None and row.used_at is None

    accepted = register(client, email, email_code=message.code)
    assert accepted.status_code == 201 and set(accepted.json()) == {"token"}
    db_session.refresh(row)
    assert row.used_at is not None
    assert db_session.scalar(select(Account)).email_verified_at is not None
    assert register(client, email, email_code=message.code).json()["code"] == "email_code_invalid"
    now += 61
    existing = request_code(client, email)
    assert (existing.status_code, existing.content, existing.headers) == (202, pending.content, pending.headers)
    assert mail.messages[-1].kind == "register_existing"
    assert mail.messages[-1].code is None
    assert all(name.startswith("AnyIO worker") for name in mail.threads)
    assert [row.action for row in db_session.scalars(select(ActivityLog).execution_options(space_bypass=True))] == ["account.register"]


def test_email_codes_expire_lock_and_get_replaced(mail_app, db_session, monkeypatch):
    client, mail = mail_app
    values = iter((111111, 222222, 333333))
    monkeypatch.setattr(account_email.secrets, "randbelow", lambda maximum: next(values))
    # 与 MySQL 的秒级 DATETIME 对齐，才能精确断言到期瞬间和剩余秒数。
    sent_at = utcnow().replace(microsecond=0)
    now = sent_at
    monkeypatch.setattr(account_email, "utcnow", lambda: now)
    elapsed = 0.0
    monkeypatch.setattr(client.app.state.account_limits, "clock", lambda: elapsed)

    assert request_code(client, "owner@example.test").status_code == 202
    old_code = mail.messages[-1].code
    now += timedelta(minutes=10)
    elapsed += 600
    assert register(client, email_code=old_code).json()["code"] == "email_code_invalid"
    assert request_code(client, "owner@example.test").status_code == 202
    second = mail.messages[-1].code

    keys = credentials()
    for _ in range(5):
        wrong = register(client, email_code="999999", **keys)
        assert wrong.status_code == 422
        assert wrong.json()["code"] == "email_code_invalid"
    locked = register(client, email_code=second, **keys)
    assert locked.status_code == 429
    assert locked.json()["code"] == "email_code_locked"
    assert locked.json()["params"] == {"retry_after": 600}

    now += timedelta(minutes=1)
    elapsed += 60
    assert request_code(client, "owner@example.test").status_code == 202
    assert register(client, email_code=second, **keys).json()["code"] == "email_code_invalid"
    assert register(client, email_code=mail.messages[-1].code, **keys).status_code == 201
    assert all(row.used_at is not None for row in db_session.scalars(select(EmailCode)))


def test_reset_requests_are_opaque_and_reset_revokes_all_previous_sessions(mail_app, db_session):
    client, mail = mail_app
    # Start with disabled-mode registration so the reset requests have independent send windows.
    client.app.state.email_delivery = EmailDelivery("disabled")
    old_token = register(client).json()["token"]
    other_token = login(client).json()["token"]
    client.app.state.email_delivery = EmailDelivery("log")
    known = request_code(client, "owner@example.test", "reset")
    unknown = request_code(client, "unknown@example.test", "reset")
    assert (known.status_code, known.content, known.headers) == (202, unknown.content, unknown.headers)
    message, = mail.messages
    assert message.kind == "reset" and message.recipient == "owner@example.test"

    new_keys = credentials("reset password", b"\x81" * 16)
    payload = {**new_keys, "email_code": message.code, "device_name": "Reset device"}
    unknown_reset = client.post("/api/auth/reset-password", json={**payload, "email": "unknown@example.test"})
    wrong_reset = client.post("/api/auth/reset-password", json={
        **payload, "email": "owner@example.test", "email_code": "invalid",
    })
    assert wrong_reset.status_code == unknown_reset.status_code == 422
    assert wrong_reset.json() == unknown_reset.json()

    payload["email"] = "owner@example.test"
    reset = client.post("/api/auth/reset-password", json=payload)
    assert reset.status_code == 200
    assert set(reset.json()) == {"token"}
    assert mail.messages[-1].kind == "password_reset"
    for token in (old_token, other_token):
        assert client.get("/api/account", headers=bearer(token)).json()["code"] == "session_invalid"
    assert client.get("/api/account", headers=bearer(reset.json()["token"])).status_code == 200
    assert login(client).json()["code"] == "login_invalid"
    assert login(client, key=new_keys["auth_key"]).status_code == 200
    assert client.post("/api/auth/reset-password", json=payload).json()["code"] == "email_code_invalid"
    logged = [row for row in db_session.scalars(select(ActivityLog).execution_options(space_bypass=True)) if row.action == "account.password_reset"]
    assert len(logged) == 1 and logged[0].changes == {}
    for secret in (*new_keys.values(), message.code, payload["email"]):
        assert secret not in (known.text + unknown.text + unknown_reset.text + reset.text)


def test_email_change_requires_current_key_and_notifies_the_old_address(mail_app, db_session):
    client, mail = mail_app
    current = credentials()
    owner = bearer(verified_registration(client, mail, **current))
    other = bearer(verified_registration(client, mail, "other@example.test"))
    client.patch("/api/account", headers=owner, json={"ui_locale": "en"})
    wrong = client.post("/api/account/email", headers=owner, json={
        "email": "replacement@example.test", "auth_key": credentials("wrong password")["auth_key"],
    })
    assert wrong.status_code == 422
    assert wrong.json()["code"] == "auth_key_invalid"

    pending = client.post("/api/account/email", headers=owner, json={
        "email": "  REPLACEMENT@EXAMPLE.TEST  ", "auth_key": current["auth_key"],
    })
    assert (pending.status_code, pending.content) == (202, b"")
    message = mail.messages[-1]
    assert (message.kind, message.recipient, message.locale) == ("change_email", "replacement@example.test", "en")
    payload = {"email_code": message.code}
    assert client.post("/api/account/email/confirm", headers=other, json=payload).json()["code"] == "email_code_invalid"
    assert client.post("/api/account/email/confirm", headers=owner, json=payload).status_code == 204
    notice = mail.messages[-1]
    assert (notice.kind, notice.recipient, notice.locale) == ("email_changed", "owner@example.test", "en")
    assert notice.code is None
    assert client.post("/api/account/email/confirm", headers=owner, json=payload).json()["code"] == "email_code_invalid"
    assert login(client).json()["code"] == "login_invalid"
    assert login(client, "replacement@example.test", current["auth_key"]).status_code == 200
    assert db_session.scalar(select(Account).where(Account.email == "replacement@example.test")).email_verified_at


def test_mail_failure_leaves_accepted_requests_and_successful_notices_unchanged(mail_app, caplog):
    client, mail = mail_app
    client.app.state.email_delivery = EmailDelivery("disabled")
    first = register(client).json()["token"]
    client.patch("/api/account", headers=bearer(first), json={"ui_locale": "en"})
    client.app.state.email_delivery = EmailDelivery("log")
    mail.fail = True
    email = "owner@example.test"
    log_name = "stock_manager.api.email_delivery"
    with caplog.at_level(logging.WARNING, logger=log_name):
        response = request_code(client, email, "reset")
        assert (response.status_code, response.content) == (202, b"")
        code_email = mail.messages[-1]
        assert code_email.kind == "reset"
        assert len(caplog.records) == 1
        assert code_email.code not in caplog.text and email not in caplog.text
        assert caplog.records[0].getMessage() == "Account email delivery failed"

        caplog.clear()
        signed_in = login(client, device="Test device")
        assert signed_in.status_code == 200
        assert (mail.messages[-1].kind, mail.messages[-1].locale) == ("new_device", "en")

        old_key = credentials()["auth_key"]
        updated = client.post("/api/account/password", headers=bearer(first), json={
            **credentials("changed password"), "current_auth_key": old_key,
        })
        assert updated.status_code == 204
        assert (mail.messages[-1].kind, mail.messages[-1].locale) == ("password_changed", "en")
        assert len(caplog.records) == 2
        assert email not in caplog.text


def test_send_limits_share_email_and_ip_windows(mail_app, monkeypatch):
    client, mail = mail_app
    elapsed = 0.0
    monkeypatch.setattr(client.app.state.account_limits, "clock", lambda: elapsed)
    email = "owner@example.test"
    assert request_code(client, email).status_code == 202
    fast = request_code(client, email, "reset")
    assert fast.status_code == 429
    assert fast.json()["params"] == {"retry_after": 60}
    for _ in range(4):
        elapsed += 60
        assert request_code(client, email).status_code == 202
    elapsed += 60
    assert request_code(client, email).json()["params"] == {"retry_after": 3300}

    for i in range(15):
        assert request_code(client, f"other{i}@example.test").status_code == 202
    blocked = request_code(client, "another@example.test")
    assert blocked.status_code == 429
    assert blocked.json()["code"] == "email_code_locked"
    assert blocked.json()["params"] == {"retry_after": 3300}
    assert len(mail.messages) == 20


def test_disabled_registration_and_shell_reset(client, db_session, monkeypatch, capsys):
    email = "owner@example.test"
    assert request_code(client, email).status_code == 202
    assert not list(db_session.scalars(select(EmailCode)))
    original = register(client, email).json()["token"]
    second = login(client, email).json()["token"]
    account = db_session.scalar(select(Account))
    assert account.email_verified_at is not None
    db_session.rollback()

    new_password = "test CLI password"
    monkeypatch.setattr("builtins.input", lambda prompt: email.upper())
    monkeypatch.setattr(reset_password.getpass, "getpass", lambda prompt: new_password)
    monkeypatch.setattr("stock_manager.api.db.SessionLocal", TestingSessionLocal)
    assert reset_password.main() == 0
    output = capsys.readouterr().out
    assert "All previous sessions were revoked" in output
    assert email not in output and new_password not in output

    assert not list(db_session.scalars(select(AccountSession)))
    for token in (original, second):
        assert client.get("/api/account", headers=bearer(token)).json()["code"] == "session_invalid"
    params = client.post("/api/auth/prelogin", json={"email": email}).json()
    salt = decode_base64url(params["salt"], 16)
    key, _ = derive_client_keys(new_password, salt, params["iterations"])
    encoded = encode_base64url(key)
    assert salt != bytes(range(16)) and encoded not in output and params["salt"] not in output
    assert login(client).json()["code"] == "login_invalid"
    assert login(client, key=encoded).status_code == 200
    entry = db_session.scalar(select(ActivityLog).execution_options(space_bypass=True).where(ActivityLog.action == "account.password_reset"))
    assert entry.source == "system" and entry.changes == {}


def test_account_email_builds_plain_text_and_html(mail_app):
    client, mail = mail_app
    assert request_code(client, "owner@example.test").status_code == 202
    recorded = mail.messages[0]
    built = recorded.build_message(Address(addr_spec="sender@example.test"))
    assert str(built["To"]) == recorded.recipient
    assert recorded.code in built.get_body(preferencelist=("plain",)).get_content()
    html = built.get_body(preferencelist=("html",)).get_content()
    assert html.startswith("<p>") and recorded.code in html


def test_code_response_is_sent_after_commit_and_before_delivery(mail_app, db_session, monkeypatch):
    from fastapi.testclient import TestClient
    from sqlalchemy import event

    client, mail = mail_app
    order = []

    def committed(_session):
        order.append("committed")

    def send_email(_delivery, message):
        order.append("delivery")
        mail.send(message)

    async def observed_app(scope, receive, send):
        async def observed_send(message):
            await send(message)
            if message["type"] == "http.response.body":
                order.append("response")

        await client.app(scope, receive, observed_send)

    monkeypatch.setattr(EmailDelivery, "send", send_email)
    event.listen(db_session, "after_commit", committed)
    observed = TestClient(observed_app)
    try:
        response = request_code(observed, "owner@example.test")
    finally:
        observed.close()
        event.remove(db_session, "after_commit", committed)
    assert response.status_code == 202
    assert order == ["committed", "response", "delivery"]
    assert len(mail.messages) == 1


@pytest.mark.parametrize(("port", "starttls", "implicit_tls"), [(587, "true", False), (465, "false", True)])
def test_smtp_delivery_uses_recording_transport(monkeypatch, port, starttls, implicit_tls):
    from stock_manager.api import email_delivery

    sent = []
    actions = []

    class RecordingSMTP:
        def __init__(self, host, port, *, timeout, **kwargs):
            actions.append(("connect", host, port, timeout, bool(kwargs.get("context"))))

        def __enter__(self):
            return self

        def __exit__(self, *args):
            return False

        def starttls(self, *, context):
            actions.append(("starttls", context is not None))

        def login(self, user, password):
            actions.append(("login", user, password))

        def send_message(self, message):
            sent.append(message)

    config = {
        "EMAIL_DELIVERY": "smtp", "EMAIL_FROM": "sender@example.test", "SMTP_HOST": "smtp.example.test",
        "SMTP_USER": "test-user", "SMTP_PASSWORD": "test-password", "SMTP_PORT": str(port), "SMTP_STARTTLS": starttls,
    }
    for name, value in config.items():
        monkeypatch.setenv(name, value)
    monkeypatch.setattr(email_delivery.smtplib, "SMTP", RecordingSMTP)
    monkeypatch.setattr(email_delivery.smtplib, "SMTP_SSL", RecordingSMTP)
    message = email_delivery.AccountEmail("register", "user@example.test", "en", "012345")
    EmailDelivery.from_env().send(message)
    assert actions[0] == ("connect", "smtp.example.test", port, 10, implicit_tls)
    assert (("starttls", True) in actions) is not implicit_tls
    assert actions[-1] == ("login", "test-user", "test-password")
    assert len(sent) == 1
    assert str(sent[0]["From"]) == "sender@example.test"
    assert "012345" in sent[0].get_body(preferencelist=("plain",)).get_content()


def test_email_configuration_defaults_and_redacts_invalid_sender(monkeypatch):
    monkeypatch.delenv("EMAIL_DELIVERY")
    assert EmailDelivery.from_env().mode == "log"
    monkeypatch.setenv("EMAIL_DELIVERY", "smtp")
    monkeypatch.setenv("EMAIL_FROM", "")
    with pytest.raises(RuntimeError, match="EMAIL_FROM must be a valid sender address"):
        EmailDelivery.from_env()
    monkeypatch.setenv("EMAIL_FROM", "<private@example.test>")
    with pytest.raises(RuntimeError, match="EMAIL_FROM must be a valid sender address") as exc:
        EmailDelivery.from_env()
    assert "private@example.test" not in str(exc.value)


def test_repeated_sign_ins_with_the_same_device_name_send_two_notices(mail_app):
    client, mail = mail_app
    verified_registration(client, mail)
    mail.messages.clear()

    first = login(client, device="Test device")
    second = login(client, device="Test device")

    assert first.status_code == second.status_code == 200
    assert first.json()["token"] != second.json()["token"]
    assert [message.kind for message in mail.messages] == ["new_device", "new_device"]


def test_email_change_shares_the_password_confirmation_limit(mail_app):
    client, mail = mail_app
    keys = credentials()
    headers = bearer(verified_registration(client, mail, **keys))
    wrong_key = credentials("wrong password")["auth_key"]
    pending = {"email": "replacement@example.test", "auth_key": wrong_key}
    for _ in range(5):
        result = client.post("/api/account/email", headers=headers, json=pending)
        assert result.status_code == 422
        assert result.json()["code"] == "auth_key_invalid"

    pending["auth_key"] = keys["auth_key"]
    locked = client.post("/api/account/email", headers=headers, json=pending)
    assert locked.status_code == 429
    assert locked.json()["code"] == "login_locked"
    assert 0 < locked.json()["params"]["retry_after"] <= 900
    revoked = client.post("/api/account/sessions/revoke-others", headers=headers, json={"auth_key": keys["auth_key"]})
    assert revoked.status_code == 429
    assert [message.kind for message in mail.messages] == ["register"]


def test_email_send_limits_use_the_trusted_proxy_ip(mail_app, monkeypatch):
    client, mail = mail_app
    monkeypatch.setenv("TRUSTED_PROXY_IP_HEADER", "CF-Connecting-IP")
    for _ in range(20):
        client.app.state.account_limits.charge(
            ("email_send_ip", "198.51.100.1", 3600, 20), code="email_code_locked",
        )

    payload = {"email": "owner@example.test", "purpose": "register"}
    blocked = client.post("/api/auth/email-code", headers={"CF-Connecting-IP": "198.51.100.1"}, json=payload)
    accepted = client.post("/api/auth/email-code", headers={"CF-Connecting-IP": "198.51.100.2"}, json=payload)
    assert blocked.status_code == 429
    assert blocked.json()["code"] == "email_code_locked"
    assert accepted.status_code == 202
    assert [message.kind for message in mail.messages] == ["register"]
