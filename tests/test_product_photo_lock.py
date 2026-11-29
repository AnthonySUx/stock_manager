"""MySQL advisory lock contract with a mocked connection."""

from hashlib import sha256
from unittest.mock import MagicMock

import pytest

from stock_manager.api.errors import APIError
from stock_manager.api.routers.note_photos import lock_product_photos


@pytest.mark.parametrize("raises", [False, True])
def test_mysql_product_lock_releases_on_exit(raises):
    db = MagicMock()
    engine = db.get_bind.return_value
    engine.dialect.name = "mysql"
    connection = engine.connect.return_value.__enter__.return_value
    connection.scalar.return_value = 1
    product_key = "茶" * 300

    def use_lock():
        with lock_product_photos(db, product_key):
            assert connection.scalar.call_count == 1
            if raises:
                raise RuntimeError("test write failed")

    if raises:
        with pytest.raises(RuntimeError, match="test write failed"):
            use_lock()
    else:
        use_lock()

    lock_name = "sm_note_" + sha256(product_key.encode()).hexdigest()[:40]
    assert len(lock_name) <= 64
    assert [(str(call.args[0]), call.args[1]) for call in connection.scalar.call_args_list] == [
        ("SELECT GET_LOCK(:name, 10)", {"name": lock_name}),
        ("SELECT RELEASE_LOCK(:name)", {"name": lock_name}),
    ]


@pytest.mark.parametrize("result", [0, None])
def test_mysql_product_lock_timeout_returns_conflict(result):
    db = MagicMock()
    engine = db.get_bind.return_value
    engine.dialect.name = "mysql"
    connection = engine.connect.return_value.__enter__.return_value
    connection.scalar.return_value = result
    with pytest.raises(APIError) as caught, lock_product_photos(db, "milk"):
        pytest.fail("a busy lock must not enter the protected section")
    assert (caught.value.status_code, caught.value.code) == (409, "photo_upload_busy")
    assert connection.scalar.call_count == 1
