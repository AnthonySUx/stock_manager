"""在同一把图片目录锁下导出数据库并打包图片。"""

import gzip
import os
from pathlib import Path
import shutil
import signal
import subprocess
import sys


COMPOSE = ["docker", "compose", "-f", "docker-compose.prod.yml", "exec", "-T"]
# 宿主机中断或失联时，容器仍能靠管道关闭或独立的闹钟释放目录锁。
GUARD = """
import fcntl, os, signal, sys

signal.alarm(int(sys.argv[1]))
fd = os.open(os.environ["MEDIA_DIR"], os.O_RDONLY)
fcntl.flock(fd, fcntl.LOCK_EX)
signal.alarm(int(sys.argv[2]))
print("locked", flush=True)
if sys.stdin.readline() != "finish\\n":
    sys.exit(1)
os.close(fd)
print("released", flush=True)
"""
DUMP = """
export MYSQL_PWD="${MYSQL_PASSWORD:?}"
exec mysqldump --user="${MYSQL_USER:?}" --single-transaction --no-tablespaces stock_manager
"""


def seconds(name, default):
    value = os.getenv(name, str(default))
    if not value.isdecimal() or not 1 <= int(value) <= 86400:
        raise SystemExit(f"{name} must be between 1 and 86400 seconds.")
    return int(value)


def interrupt(signum, frame):
    raise SystemExit("Snapshot interrupted or timed out.")


def stop(process):
    if process.poll() is None:
        process.kill()
        process.wait()


def snapshot(directory):
    wait = seconds("BACKUP_LOCK_WAIT", 30)
    hold = seconds("BACKUP_LOCK_HOLD", 300)
    for sig in (signal.SIGHUP, signal.SIGINT, signal.SIGTERM, signal.SIGALRM):
        signal.signal(sig, interrupt)

    signal.alarm(wait + 5)
    guard = subprocess.Popen(
        [*COMPOSE, "api", "python", "-c", GUARD, str(wait), str(hold)],
        stdin=subprocess.PIPE, stdout=subprocess.PIPE,
    )
    try:
        if guard.stdout.readline() != b"locked\n":
            raise SystemExit("Could not acquire the media lock.")
        signal.alarm(hold)
        dump = subprocess.Popen([*COMPOSE, "mysql", "sh", "-c", DUMP], stdout=subprocess.PIPE)
        try:
            with gzip.open(directory / "database.sql.gz", "wb") as output:
                shutil.copyfileobj(dump.stdout, output)
            if dump.wait():
                raise SystemExit("Database backup failed.")
        finally:
            stop(dump)
        with (directory / "media.tar.gz").open("wb") as output:
            archive = subprocess.Popen(
                [*COMPOSE, "api", "tar", "-czf", "-", "-C", "/var/lib/stock-manager", "media"],
                stdout=output,
            )
            try:
                if archive.wait():
                    raise SystemExit("Media backup failed.")
            finally:
                stop(archive)
        # 只有原锁进程确认全程存活，才允许发布这对文件。
        try:
            guard.stdin.write(b"finish\n")
            guard.stdin.flush()
        except BrokenPipeError:
            raise SystemExit("Media lock lost during backup.") from None
        if guard.stdout.readline() != b"released\n" or guard.wait():
            raise SystemExit("Media lock lost during backup.")
    finally:
        signal.alarm(0)
        try:
            guard.stdin.close()
        except BrokenPipeError:
            pass
        try:
            guard.wait(timeout=2)
        except subprocess.TimeoutExpired:
            stop(guard)


if __name__ == "__main__":
    snapshot(Path(sys.argv[1]))
