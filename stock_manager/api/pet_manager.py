"""Optional credentials for the Pet Manager integration."""

import os
from hmac import compare_digest

from fastapi import HTTPException, Request
from fastapi.routing import APIRoute

from stock_manager.api.auth import auth_secret, configured_token


def read_key(name: str) -> bytes | None:
    key = os.getenv(name, "").strip().encode()
    if not key:
        return None
    if len(key) < 32:
        raise RuntimeError(f"{name} must be at least 32 bytes")
    if any(compare_digest(key, other) for other in (auth_secret(), configured_token().encode())):
        raise RuntimeError(f"{name} must differ from AUTH_SECRET and API_TOKEN")
    return key


class ConfiguredKeyRoute(APIRoute):
    key_state: str

    def get_route_handler(self):
        handle = super().get_route_handler()

        async def checked(request: Request):
            # A disabled endpoint must reject malformed bodies before FastAPI parses them.
            if getattr(request.app.state, self.key_state) is None:
                raise HTTPException(404, "Not Found")
            return await handle(request)

        return checked


class ConfirmationRoute(ConfiguredKeyRoute):
    key_state = "pet_manager_confirmation_key"
