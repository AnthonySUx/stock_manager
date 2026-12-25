"""Optional credentials for the Pet Manager integration."""

import os
from hmac import compare_digest

from fastapi import FastAPI, HTTPException, Request
from fastapi.exceptions import RequestValidationError
from fastapi.routing import APIRoute
from fastapi.security.utils import get_authorization_scheme_param

from stock_manager.api.auth import auth_secret, configured_token
from stock_manager.api.errors import APIError


def read_key(name: str) -> bytes | None:
    key = os.getenv(name, "").strip().encode()
    if not key:
        return None
    if len(key) < 32:
        raise RuntimeError(f"{name} must be at least 32 bytes")
    if any(compare_digest(key, other) for other in (auth_secret(), configured_token().encode())):
        raise RuntimeError(f"{name} must differ from AUTH_SECRET and API_TOKEN")
    return key


def configure_keys(app: FastAPI) -> None:
    confirmation_key = read_key("PET_MANAGER_CONFIRMATION_KEY")
    service_key = read_key("PET_MANAGER_SERVICE_KEY")
    if confirmation_key is not None and service_key is not None and compare_digest(confirmation_key, service_key):
        raise RuntimeError("PET_MANAGER_SERVICE_KEY must differ from PET_MANAGER_CONFIRMATION_KEY")
    app.state.pet_manager_confirmation_key = confirmation_key
    app.state.pet_manager_service_key = service_key


class ConfiguredKeyRoute(APIRoute):
    key_state: str
    validation_detail: str

    def authorize(self, request: Request) -> bytes:
        key = getattr(request.app.state, self.key_state)
        if key is None:
            raise HTTPException(404, "Not Found")
        return key

    def get_route_handler(self):
        handle = super().get_route_handler()

        async def checked(request: Request):
            # Protect disabled and private endpoints before FastAPI parses their bodies.
            self.authorize(request)
            try:
                return await handle(request)
            except RequestValidationError:
                raise APIError(422, "validation_error", self.validation_detail) from None

        return checked


class ConfirmationRoute(ConfiguredKeyRoute):
    key_state = "pet_manager_confirmation_key"
    validation_detail = "Invalid account request"


class InternalAccountsRoute(ConfiguredKeyRoute):
    key_state = "pet_manager_service_key"
    validation_detail = "Invalid request"

    def authorize(self, request: Request) -> bytes:
        key = super().authorize(request)
        scheme, token = get_authorization_scheme_param(request.headers.get("Authorization"))
        if scheme.lower() != "bearer" or not compare_digest(token.encode("latin-1"), key):
            raise APIError(401, "service_key_invalid", "Invalid service key")
        return key
