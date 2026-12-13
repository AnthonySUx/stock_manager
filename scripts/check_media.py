"""只读核对恢复后的图片引用和文件。"""

import os
from pathlib import Path

from sqlalchemy import create_engine, select
from sqlalchemy.engine import make_url

from stock_manager.api.media import PHOTO_REFERENCE_MODELS


def main() -> int:
    directory = Path(os.environ["MEDIA_DIR"])
    if not directory.is_dir():
        raise SystemExit("Media directory unavailable.")
    url = make_url(os.environ["DATABASE_URL"])
    if url.get_backend_name() == "sqlite":
        # SQLite 默认会在路径写错时创建一个空库。
        path = Path(url.database or "").resolve()
        url = url.set(database=path.as_uri(), query={"mode": "ro", "uri": "true"})
    engine = create_engine(url, hide_parameters=True)
    expected = set()
    # 使用原表覆盖所有空间和回收站，避免只检查当前可见的记录。
    with engine.connect() as connection:
        for model in PHOTO_REFERENCE_MODELS:
            for digest in connection.scalars(select(model.__table__.c.sha256).distinct()):
                for suffix in ("", "_thumb"):
                    expected.add(Path("photos") / digest[:2] / f"{digest}{suffix}.jpg")
    actual = {path.relative_to(directory) for path in directory.rglob("*") if path.is_file()}
    missing = expected - actual
    for path in sorted(missing):
        print(f"Missing: {path}")
    for path in sorted(actual - expected):
        print(f"Unreferenced: {path}")
    print(f"{len(missing)} missing, {len(actual - expected)} unreferenced")
    return int(bool(missing))


if __name__ == "__main__":
    raise SystemExit(main())
