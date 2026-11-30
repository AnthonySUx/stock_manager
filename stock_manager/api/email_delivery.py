"""Delivery for localized account emails. SMTP is called only in worker threads."""

import logging
import os
import smtplib
import ssl
from dataclasses import dataclass, field
from email.errors import MessageError
from email.headerregistry import Address
from email.message import EmailMessage
from html import escape

logger = logging.getLogger(__name__)

_COPY = {
    "register": (
        ("Verify your email", "Your Stock Manager sign-up code is {code}. It expires in 10 minutes."),
        ("验证邮箱", "你的 Stock Manager 注册验证码是 {code}，10 分钟内有效。"),
    ),
    "register_existing": (
        ("Sign-up attempt", "Someone tried to sign up for Stock Manager with your email address."),
        ("注册尝试", "有人尝试使用你的邮箱地址注册 Stock Manager。"),
    ),
    "reset": (
        ("Password reset request", "If you have a Stock Manager account, use code {code} to reset your password. "
         "It expires in 10 minutes."),
        ("密码重置请求", "如果你有 Stock Manager 账号，请使用验证码 {code} 重置密码。验证码 10 分钟内有效。"),
    ),
    "change_email": (
        ("Verify your new email", "Your Stock Manager email change code is {code}. It expires in 10 minutes."),
        ("验证新邮箱", "你的 Stock Manager 邮箱更换验证码是 {code}，10 分钟内有效。"),
    ),
    "email_changed": (
        ("Email address changed", "The email address on your Stock Manager account was changed."),
        ("邮箱地址已更换", "你的 Stock Manager 账号邮箱地址已更换。"),
    ),
    "new_device": (
        ("New device session", "A sign-in opened a new device session for your Stock Manager account."),
        ("新的设备会话", "你的 Stock Manager 账号刚刚登录并建立了一个新的设备会话。"),
    ),
    "password_changed": (
        ("Password changed", "Your Stock Manager password was changed."),
        ("密码已更改", "你的 Stock Manager 账号密码已更改。"),
    ),
    "password_reset": (
        ("Password reset", "Your Stock Manager password was reset and earlier sessions were revoked."),
        ("密码已重置", "你的 Stock Manager 账号密码已重置，之前的会话已注销。"),
    ),
}


@dataclass(frozen=True)
class AccountEmail:
    kind: str
    recipient: str = field(repr=False)
    locale: str
    code: str | None = field(default=None, repr=False)

    def build_message(self, sender: Address) -> EmailMessage:
        subject, template = _COPY[self.kind][0 if self.locale == "en" else 1]
        body = template.format(code=self.code)
        message = EmailMessage()
        message["From"] = sender
        message["To"] = Address(addr_spec=self.recipient)
        message["Subject"] = subject
        message.set_content(body)
        message.add_alternative(f"<p>{escape(body)}</p>", subtype="html")
        return message


@dataclass(frozen=True)
class EmailDelivery:
    mode: str
    sender: Address | None = field(default=None, repr=False)
    host: str = field(default="", repr=False)
    port: int = 587
    user: str = field(default="", repr=False)
    password: str = field(default="", repr=False)
    starttls: bool = True

    @classmethod
    def from_env(cls) -> "EmailDelivery":
        mode = os.getenv("EMAIL_DELIVERY", "log").strip().lower()
        if mode in ("log", "disabled"):
            return cls(mode)
        if mode != "smtp":
            raise RuntimeError("EMAIL_DELIVERY must be smtp, log, or disabled")
        try:
            sender = Address(addr_spec=os.getenv("EMAIL_FROM", "").strip())
        except (ValueError, MessageError, IndexError):
            raise RuntimeError("EMAIL_FROM must be a valid sender address in smtp mode") from None
        host = os.getenv("SMTP_HOST", "").strip()
        if not host:
            raise RuntimeError("SMTP_HOST is required in smtp mode")
        try:
            port = int(os.getenv("SMTP_PORT", "587"))
            if not 1 <= port <= 65535:
                raise ValueError
        except ValueError:
            raise RuntimeError("SMTP_PORT must be an integer between 1 and 65535") from None
        user = os.getenv("SMTP_USER", "").strip()
        password = os.getenv("SMTP_PASSWORD", "")
        if bool(user) != bool(password):
            raise RuntimeError("SMTP_USER and SMTP_PASSWORD must be set together")
        raw_tls = os.getenv("SMTP_STARTTLS", "true").strip().lower()
        if raw_tls not in ("true", "false"):
            raise RuntimeError("SMTP_STARTTLS must be true or false")
        return cls(mode, sender, host, port, user, password, raw_tls == "true")

    def send(self, email: AccountEmail) -> None:
        if self.mode == "disabled":
            return
        if self.mode == "log":
            if email.code is None:
                logger.info("Development account email: %s", email.kind)
            else:
                logger.info("Development email verification code: %s", email.code)
            return
        message = email.build_message(self.sender)
        tls = ssl.create_default_context()
        if self.port == 465 and not self.starttls:
            connection = smtplib.SMTP_SSL(self.host, self.port, timeout=10, context=tls)
        else:
            connection = smtplib.SMTP(self.host, self.port, timeout=10)
        with connection as smtp:
            if self.starttls:
                smtp.starttls(context=tls)
            if self.user:
                smtp.login(self.user, self.password)
            smtp.send_message(message)


def deliver(delivery: EmailDelivery, email: AccountEmail) -> None:
    """Run after commit in a worker thread, without exposing provider diagnostics."""
    try:
        delivery.send(email)
    except Exception:
        logger.warning("Account email delivery failed")
