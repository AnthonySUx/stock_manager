"""Process-local sliding windows for authentication attempts."""

from collections import defaultdict, deque
from contextlib import contextmanager
from math import ceil
from threading import Lock
from time import monotonic

from stock_manager.api.errors import APIError


class AccountLimits:
    def __init__(self, clock=monotonic):
        self.clock = clock
        self._windows = defaultdict(deque)
        self._lock = Lock()
        self._sweep_at = 0.0

    def charge(self, *rules: tuple[str, str, int, int], code: str):
        """Atomically reserve one attempt in each (group, key, seconds, limit)."""
        with self._lock:
            now = self.clock()
            if now >= self._sweep_at:
                for key in list(self._windows):
                    self._expire(key, now)
                    if not self._windows[key]:
                        del self._windows[key]
                self._sweep_at = now + 60
            keys = [(group, key, seconds) for group, key, seconds, _ in rules]
            retry_after = 0
            for key, (_, _, seconds, limit) in zip(keys, rules):
                self._expire(key, now)
                window = self._windows[key]
                if len(window) >= limit:
                    retry_after = max(retry_after, ceil(window[0][0] + seconds - now))
            if retry_after:
                raise APIError(429, code, "Too many attempts", retry_after=retry_after)
            ticket = now, object()
            for key in keys:
                self._windows[key].append(ticket)
            return keys, ticket

    def _expire(self, key, now):
        window = self._windows[key]
        while window and window[0][0] <= now - key[2]:
            window.popleft()

    def login_attempt(self, email: str, ip: str):
        return self._failure_window(
            "login_invalid", ("login_email", email, 900, 5), ("login_ip", ip, 900, 50),
        )

    def confirmation_attempt(self, account_id: int):
        return self._failure_window("auth_key_invalid", ("confirm_account", str(account_id), 900, 5))

    @contextmanager
    def _failure_window(self, failure_code: str, *rules: tuple[str, str, int, int]):
        # Reserve before verification so concurrent attempts cannot bypass the limit.
        reservation = self.charge(*rules, code="login_locked")
        failed = False
        try:
            yield
        except APIError as error:
            failed = error.code == failure_code
            raise
        finally:
            if not failed:
                self._release(reservation)

    def _release(self, reservation):
        keys, ticket = reservation
        with self._lock:
            for key in keys:
                window = self._windows.get(key)
                if window is not None and ticket in window:
                    window.remove(ticket)
