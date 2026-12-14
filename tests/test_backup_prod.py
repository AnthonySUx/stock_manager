import fcntl
import gzip
import hashlib
import json
import os
from pathlib import Path
import signal
import sqlite3
import subprocess
import sys
import tarfile
import time

import pytest


ROOT = Path(__file__).resolve().parents[1]
DIGEST = "a" * 64
PHOTO = Path("photos/aa") / f"{DIGEST}.jpg"


@pytest.fixture
def backup(tmp_path):
    media = tmp_path / "media"
    (media / PHOTO).parent.mkdir(parents=True)
    (media / PHOTO).write_bytes(b"photo")
    tool = tmp_path / "docker"
    tool.write_text("""#!/usr/bin/env python3
import os, sys, time, tarfile
from pathlib import Path

root = Path(os.environ["FAKE_ROOT"])
mode = os.environ["MODE"]
args = sys.argv[sys.argv.index("-T")+1:]
if args[0] == "mysql":
    (root / "dump").touch()
    if mode == "fail_dump":
        sys.exit(1)
    if mode == "slow":
        time.sleep(15)
    if mode == "delete":
        while not (root / "attempt").exists():
            time.sleep(0.01)
    print("sample")
elif args[:2] == ["api", "tar"]:
    if mode == "fail_tar":
        sys.exit(1)
    with tarfile.open(fileobj=sys.stdout.buffer, mode="w|gz") as stream:
        stream.add(root / "media", arcname="media")
elif args[:2] == ["api", "python"]:
    if mode == "lost_guard":
        print("locked", flush=True)
        sys.exit(0)
    os.execv(sys.executable, [sys.executable, *args[2:]])
else:
    sys.exit(2)
""")
    tool.chmod(0o700)

    def run(mode="ok"):
        env = dict(os.environ, PATH=f"{tmp_path}:{os.environ['PATH']}", MEDIA_DIR=str(media),
                   MODE=mode, FAKE_ROOT=str(tmp_path), BACKUP_LOCK_WAIT="1",
                   BACKUP_LOCK_HOLD="1" if mode == "slow" else "10")
        return subprocess.Popen([ROOT / "scripts/backup_prod.sh", "--dest", tmp_path / "out", "--keep", "1"],
                                env=env, stdout=subprocess.PIPE, stderr=subprocess.PIPE)

    return run


def wait_for_dump(root):
    for _ in range(500):
        if (root / "dump").exists():
            return
        time.sleep(0.01)
    pytest.fail("dump did not start")


def assert_released(root):
    fd = os.open(root / "media", os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX | fcntl.LOCK_NB)
    finally:
        os.close(fd)
    assert not list((root / "out").iterdir())


def test_backup_serializes_deletion_and_publishes(backup, tmp_path):
    old = tmp_path / "out/20200101-000000"
    old.mkdir(parents=True)
    proc = backup("delete")
    wait_for_dump(tmp_path)
    descriptor = os.open(tmp_path / "media", os.O_RDONLY)
    try:
        try:
            fcntl.flock(descriptor, fcntl.LOCK_EX | fcntl.LOCK_NB)
            blocked = False
        except BlockingIOError:
            blocked = True
        (tmp_path / "attempt").touch()
        fcntl.flock(descriptor, fcntl.LOCK_EX)
        (tmp_path / "media" / PHOTO).unlink()
    finally:
        os.close(descriptor)
    stdout, stderr = proc.communicate(timeout=10)
    assert blocked
    assert proc.returncode == 0, stderr
    published = tmp_path / "out" / stdout.decode().splitlines()[0]
    assert list((tmp_path / "out").iterdir()) == [published]
    assert published.stat().st_mode & 0o077 == 0
    manifest = json.loads((published / "manifest.json").read_text())
    for name in ("database.sql.gz", "media.tar.gz"):
        data = (published / name).read_bytes()
        assert (published / name).stat().st_mode & 0o077 == 0
        assert manifest[name] == {"size_bytes": len(data), "sha256": hashlib.sha256(data).hexdigest()}
    assert gzip.decompress((published / "database.sql.gz").read_bytes()) == b"sample\n"
    with tarfile.open(published / "media.tar.gz") as archive:
        assert archive.extractfile(f"media/{PHOTO}").read() == b"photo"


@pytest.mark.parametrize("mode", ["fail_dump", "fail_tar", "slow", "interrupt", "lost_guard"])
def test_backup_aborts_and_releases(backup, tmp_path, mode):
    proc = backup("slow" if mode == "interrupt" else mode)
    if mode == "interrupt":
        wait_for_dump(tmp_path)
        proc.send_signal(signal.SIGTERM)
    try:
        assert proc.wait(timeout=5) != 0
    finally:
        if proc.poll() is None:
            proc.kill()
            proc.wait()
    assert_released(tmp_path)


def test_backup_lock_wait_is_bounded(backup, tmp_path):
    fd = os.open(tmp_path / "media", os.O_RDONLY)
    try:
        fcntl.flock(fd, fcntl.LOCK_EX)
        assert backup().wait(timeout=5) != 0
        assert not (tmp_path / "dump").exists()
    finally:
        os.close(fd)
    assert_released(tmp_path)


def test_check_restored_media_read_only(tmp_path):
    db = tmp_path / "sample.db"
    with sqlite3.connect(db) as conn:
        for table in ("recipe_photos", "product_note_photos", "dining_note_photos"):
            conn.execute(f"CREATE TABLE {table} (sha256 TEXT)")
            conn.execute(f"INSERT INTO {table} VALUES (?)", (DIGEST,))
    media = tmp_path / "media"
    (media / PHOTO).parent.mkdir(parents=True)
    (media / PHOTO).write_bytes(b"full")
    extra = media / "photos/extra.jpg"
    extra.write_bytes(b"unused")
    original = db.read_bytes()

    def check():
        return subprocess.run([sys.executable, "-m", "scripts.check_media"], cwd=ROOT, capture_output=True,
                              text=True, env=dict(os.environ, MEDIA_DIR=str(media), DATABASE_URL=f"sqlite:///{db}"))

    result = check()
    assert result.returncode == 1 and f"{DIGEST}_thumb.jpg" in result.stdout
    assert "photos/extra.jpg" in result.stdout
    (media / PHOTO).with_name(f"{DIGEST}_thumb.jpg").write_bytes(b"thumb")
    assert check().returncode == 0
    assert db.read_bytes() == original and extra.read_bytes() == b"unused"


def test_restore_check_never_creates_a_missing_database(tmp_path):
    db = tmp_path / "absent.db"
    result = subprocess.run([sys.executable, "-m", "scripts.check_media"], cwd=ROOT, capture_output=True,
                            env=dict(os.environ, MEDIA_DIR=str(tmp_path), DATABASE_URL=f"sqlite:///{db}"))
    assert result.returncode != 0
    assert not db.exists()
