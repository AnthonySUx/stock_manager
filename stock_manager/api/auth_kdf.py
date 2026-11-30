"""Reference implementation of the key derivation performed on clients."""

import base64
import hashlib
import hmac
import re

DEFAULT_CLIENT_ITERATIONS = 600_000
SALT_BYTES = 16
KEY_BYTES = 32


def encode_base64url(value: bytes) -> str:
    return base64.urlsafe_b64encode(value).decode("ascii").rstrip("=")


def decode_base64url(value: str, size: int) -> bytes:
    if len(value) != (size * 8 + 5) // 6 or not re.fullmatch(r"[A-Za-z0-9_-]+", value):
        raise ValueError("Invalid base64url value")
    raw = base64.urlsafe_b64decode(value + "=" * (-len(value) % 4))
    if encode_base64url(raw) != value:
        raise ValueError("Invalid base64url value")
    return raw


def derive_client_keys(
    password: str, salt: bytes, iterations: int = DEFAULT_CLIENT_ITERATIONS,
) -> tuple[bytes, bytes]:
    """Return the authentication and device-only encryption keys, in that order."""
    if len(salt) != SALT_BYTES:
        raise ValueError("Client salt must be 16 bytes")
    master = hashlib.pbkdf2_hmac("sha256", password.encode("utf-8"), salt, iterations, dklen=KEY_BYTES)
    # HKDF-SHA256 with the RFC 5869 default salt and one output block.
    prk = hmac.digest(bytes(KEY_BYTES), master, "sha256")
    return (
        hmac.digest(prk, b"stock-manager auth\x01", "sha256"),
        hmac.digest(prk, b"stock-manager enc\x01", "sha256"),
    )
