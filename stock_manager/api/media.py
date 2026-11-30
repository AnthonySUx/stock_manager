"""Configure and store content-addressed household photos."""

import fcntl
import hashlib
import os
import warnings
from contextlib import contextmanager
from contextvars import ContextVar
from dataclasses import dataclass
from io import BytesIO
from pathlib import Path
from tempfile import NamedTemporaryFile, TemporaryFile

from fastapi.responses import Response
from PIL import Image, ImageOps
from sqlalchemy import select
from sqlalchemy.orm import Session

from stock_manager.api.errors import APIError
from stock_manager.api.models import DiningNotePhoto, ProductNotePhoto, RecipePhoto
from stock_manager.api.uploads import MAX_IMAGE_BYTES, image_mime, photo_too_large


Image.MAX_IMAGE_PIXELS = 40_000_000
_directory: Path | None = None
FORMATS = {"image/jpeg": "JPEG", "image/png": "PNG", "image/webp": "WEBP"}
PHOTO_REFERENCE_MODELS = (RecipePhoto, ProductNotePhoto, DiningNotePhoto)
_created_files: ContextVar[list[Path] | None] = ContextVar("created_photo_files", default=None)


@dataclass(frozen=True)
class StoredImage:
    sha256: str
    width: int
    height: int
    bytes: int


def reload_config() -> None:
    global _directory
    _directory = None
    value = os.getenv("MEDIA_DIR", "").strip()
    if not value:
        return
    path = Path(value).expanduser()
    try:
        path = path.resolve()
        path.mkdir(parents=True, exist_ok=True)
        with TemporaryFile(dir=path):
            pass
    except OSError as exc:
        raise RuntimeError(f"MEDIA_DIR must be a writable directory: {path}") from exc
    _directory = path


def available() -> bool:
    return _directory is not None


def require_media() -> Path:
    if _directory is None:
        raise APIError(503, "media_unavailable", "Photo storage is not configured")
    return _directory


@contextmanager
def file_transaction(enabled: bool = True, *, rollback_files: bool = False):
    """Serialize file reference changes across workers and the local importer."""
    directory = _directory if enabled else None
    if directory is None:
        yield
        return
    descriptor = os.open(directory, os.O_RDONLY)
    paths: list[Path] = []
    token = _created_files.set(paths) if rollback_files else None
    try:
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        yield
    except BaseException:
        for path in reversed(paths):
            path.unlink(missing_ok=True)
        raise
    finally:
        if token is not None:
            _created_files.reset(token)
        os.close(descriptor)


def image_path(sha256: str, size: str = "full") -> Path:
    suffix = "_thumb" if size == "thumb" else ""
    return require_media() / "photos" / sha256[:2] / f"{sha256}{suffix}.jpg"


def _write_atomic(path: Path, data: bytes) -> bool:
    if path.exists():
        return False
    path.parent.mkdir(parents=True, exist_ok=True)
    with NamedTemporaryFile(dir=path.parent, delete=False) as temp:
        temporary_path = Path(temp.name)
        try:
            temp.write(data)
            temp.close()
            os.replace(temporary_path, path)
            if (paths := _created_files.get()) is not None:
                paths.append(path)
        finally:
            temporary_path.unlink(missing_ok=True)
    return True


def _encode(image: Image.Image, size: int, quality: int) -> bytes:
    image.thumbnail((size, size))
    buffer = BytesIO()
    image.save(buffer, format="JPEG", quality=quality, optimize=True)
    return buffer.getvalue()


def _prepare_image(data: bytes, *, preserve_jpeg: bool = False) -> tuple[bytes, bytes, int, int]:
    if len(data) > MAX_IMAGE_BYTES:
        raise photo_too_large()
    try:
        image_format = FORMATS[image_mime(data, index=0)]
    except APIError as exc:
        raise APIError(422, "photo_type_unsupported", "Expected a JPEG, PNG or WebP photo") from exc

    try:
        with warnings.catch_warnings():
            warnings.simplefilter("error", Image.DecompressionBombWarning)
            with Image.open(BytesIO(data), formats=[image_format]) as source:
                # Archive photos are already full-size JPEGs. Keep their storage key
                # when the file is in the same size and metadata envelope as ours.
                keep = (preserve_jpeg and image_format == "JPEG" and source.mode == "RGB"
                        and max(source.size) <= 1600 and set(source.info) <= {
                            "jfif", "jfif_version", "jfif_unit", "jfif_density",
                        } and data.endswith(b"\xff\xd9"))
                image = ImageOps.exif_transpose(source).convert("RGB")
        full = data if keep else _encode(image, 1600, 85)
        width, height = image.size
        # Derive the thumbnail from the bytes used as the storage key.
        with Image.open(BytesIO(full)) as reduced:
            thumb = _encode(reduced, 400, 80)
    except (OSError, ValueError, Image.DecompressionBombError, Image.DecompressionBombWarning) as exc:
        raise APIError(422, "photo_invalid", "The photo could not be decoded") from exc
    return full, thumb, width, height


def validate_image(data: bytes) -> None:
    _prepare_image(data)


def store_image(data: bytes, *, preserve_jpeg: bool = False) -> StoredImage:
    require_media()
    full, thumb, width, height = _prepare_image(data, preserve_jpeg=preserve_jpeg)
    sha256 = hashlib.sha256(full).hexdigest()
    thumb_path = image_path(sha256, "thumb")
    created_thumb = _write_atomic(thumb_path, thumb)
    try:
        _write_atomic(image_path(sha256), full)
    except OSError:
        if created_thumb:
            thumb_path.unlink(missing_ok=True)
        raise
    return StoredImage(sha256, width, height, len(full))


def image_response(
    sha256: str, size: str, if_none_match: str | None, *, not_found_detail: str,
) -> Response:
    """Serve the same image representation and cache headers for all photo types."""
    path = image_path(sha256, size)
    if not path.is_file():
        raise APIError(404, "photo_not_found", not_found_detail)
    etag = f'"{sha256}-{size}"'
    headers = {"ETag": etag, "Cache-Control": "private, max-age=31536000, immutable"}
    if if_none_match and any(
        value.strip().removeprefix("W/") in {etag, "*"} for value in if_none_match.split(",")
    ):
        return Response(status_code=304, headers=headers)
    try:
        content = path.read_bytes()
    except FileNotFoundError:
        raise APIError(404, "photo_not_found", not_found_detail) from None
    return Response(content, media_type="image/jpeg", headers=headers)


def delete_files_if_unused(db: Session, sha256: str) -> None:
    if not available():
        return
    for model in PHOTO_REFERENCE_MODELS:
        table = model.__table__
        if db.scalar(select(table.c.id).where(table.c.sha256 == sha256).limit(1)) is not None:
            return
    for size in ("full", "thumb"):
        image_path(sha256, size).unlink(missing_ok=True)
