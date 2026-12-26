import hashlib
from pathlib import Path
import re
import shutil
import stat
import subprocess

import pytest


ROOT = Path(__file__).resolve().parents[1]
STATE = Path("stock-manager-upgrade-logs/applied-config.sha256")
CADDY = "Caddyfile"
COMPOSE = "docker-compose.prod.yml"
CURRENT = "run --rm api alembic current"
MIGRATE = "run --rm api alembic upgrade head"
START = "up -d --wait --no-deps api"
VALIDATE = "run --rm --no-deps -T caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile"
HEALTH = "curl --fail --show-error https://stock.example/api/health"


@pytest.fixture
def upgrade(tmp_path):
    scripts = tmp_path / "scripts"
    scripts.mkdir()
    shutil.copy(ROOT / "scripts/upgrade_prod.sh", scripts)
    (tmp_path / "docker-compose.prod.yml").touch()
    (tmp_path / "Caddyfile").write_text("new\n")
    (tmp_path / ".git").mkdir()
    (tmp_path / ".env").write_text(
        "MYSQL_PASSWORD=fake-password\n"
        'CADDY_DOMAIN="stock.example" # public\n'
        "API_TOKEN=$(touch sourced)\n"
    )
    log = tmp_path / "calls"
    log.touch()
    for tool in ("docker", "curl", "git", "scripts/backup_prod.sh"):
        path = tmp_path / tool
        path.write_text(r"""#!/bin/bash
set -eu
cmd="${0##*/}${*:+ $*}"
if [[ $cmd == 'docker compose -f docker-compose.prod.yml '* ]]; then
    cmd=${cmd#docker compose -f docker-compose.prod.yml }
fi
echo "$cmd" >> calls
echo "diagnostic: $cmd" >&2
if [[ $cmd == "$FAIL" ]]; then
    case "$cmd" in
        "build api")
            for i in {1..50}; do echo "build output $i"; done
            echo "no space left on device" >&2 ;;
        "run --rm api alembic current")
            echo "mysql+pymysql://user:fake-password@mysql/db"
            echo "revision lookup failed" ;;
        "run --rm api alembic upgrade head")
            echo "mysql+pymysql://user:fake-password@mysql/db" >&2
            echo "Table already exists" >&2 ;;
    esac
    exit 17
fi
case "$cmd" in
    "git rev-parse HEAD")
        if [[ -f pulled && $MODE != same ]]; then echo abc123; else echo def456; fi ;;
    "git pull --ff-only")
        echo 'From https://user:fake-password@example.com/repo' >&2
        if [[ ! -f pulled && -f incoming ]]; then
            mv incoming "$MODE"
        fi
        touch pulled ;;
    "git status --porcelain --untracked-files=no")
        if [[ $MODE == dirty ]]; then echo ' M tracked.py'; fi ;;
    "git diff --name-only --diff-filter=A "*) echo migrations/versions/0034_new.py ;;
    backup_prod.sh*) printf '20261215-041200\nmedia.tar.gz 123\n' ;;
    "run --rm api alembic current")
        if [[ -f migrated ]]; then echo '0034 (head)'; else echo 0033; fi ;;
    "stop api") touch stopped ;;
    "run --rm api alembic upgrade head")
        if [[ $MODE == interrupt ]]; then kill -INT "$PPID"; fi
        touch migrated ;;
    "up -d --wait --no-deps api") touch started ;;
    "restart caddy") touch caddy_restarted ;;
    "ps --status running -q api")
        if [[ ! -f stopped || -f started ]]; then echo container; fi ;;
    "exec -T caddy cat /etc/caddy/Caddyfile")
        if [[ $MODE == stale ]]; then echo old; else cat Caddyfile; fi ;;
    "build api")
        echo 'MYSQL_PASSWORD=fake-password' >&2
        echo "built image" ;;
    curl*)
        if [[ $MODE == stale_route && ! -f caddy_restarted ]]; then exit 22; fi
        echo '{"status":"ok"}' ;;
esac
""")
        path.chmod(0o700)

    def run(*args, mode="", fail="", answer=None):
        result = subprocess.run(
            [
                "./scripts/upgrade_prod.sh",
                *(["--yes"] if answer is None else []),
                *args,
            ],
            cwd=tmp_path,
            env={
                "PATH": f"{tmp_path}:/bin:/usr/bin",
                "HOME": str(tmp_path),
                "FAIL": fail,
                "MODE": mode,
            },
            input=answer or "",
            text=True,
            stdout=subprocess.PIPE,
            stderr=subprocess.STDOUT,
            timeout=10,
        )
        assert "fake-password" not in result.stdout
        for file in tmp_path.rglob("upgrade-*.log"):
            if file.is_file() and not file.is_symlink():
                assert "fake-password" not in file.read_text()
        assert not (tmp_path / "sourced").exists()
        assert ("[y/N]" in result.stdout) == (answer is not None)
        return result, log.read_text().splitlines()

    return run


def test_order_and_summary(upgrade):
    result, calls = upgrade("--dest", "my backups", "--keep", "3")
    assert result.returncode == 0, result.stdout
    assert calls == [
        "docker compose version",
        "git rev-parse --is-inside-work-tree",
        "git status --porcelain --untracked-files=no",
        "git rev-parse HEAD",
        "git pull --ff-only",
        "git rev-parse HEAD",
        "build api",
        "backup_prod.sh --dest my backups --keep 3",
        CURRENT,
        "stop api",
        MIGRATE,
        CURRENT,
        START,
        VALIDATE,
        "restart caddy",
        "exec -T caddy cat /etc/caddy/Caddyfile",
        "up -d --wait",
        HEALTH,
        "git diff --name-only --diff-filter=A def456 abc123 -- migrations/versions/*.py",
    ]
    for value in (
        "def456 → abc123",
        "0033 → 0034",
        "my backups/20261215-041200",
        "耗时",
        "总耗时",
        "0034_new.py",
        "ingredients.md",
        "deploy.md",
    ):
        assert value in result.stdout


def test_backup_failure(upgrade):
    result, calls = upgrade(fail="backup_prod.sh")
    assert result.returncode != 0 and "Backups" in result.stdout
    assert "stop api" not in calls and not any("alembic" in c for c in calls)


@pytest.mark.parametrize("mode", ["failure", "interrupt"])
def test_migration_failure(upgrade, mode, tmp_path):
    result, calls = upgrade(mode=mode, fail=MIGRATE if mode == "failure" else "")
    assert result.returncode == (17 if mode == "failure" else 130)
    assert "API 已停止" in result.stdout and "Restore" in result.stdout
    assert not any(c.startswith("up ") for c in calls)
    log = single_log(tmp_path)
    assert str(log.resolve()) in result.stdout
    if mode == "failure":
        assert "Table already exists" in result.stdout
        assert "Table already exists" in log.read_text()


@pytest.mark.parametrize(
    "number,command",
    [
        (1, "docker compose version"),
        (2, "git pull --ff-only"),
        (3, "build api"),
        (4, "backup_prod.sh"),
        (5, MIGRATE),
        (6, START),
    ],
)
def test_failure_before_config(upgrade, number, command):
    result, calls = upgrade(fail=command)
    assert result.returncode == 17
    assert f"停在 {number}/9 " in result.stdout
    assert "配置可能尚未应用" in result.stdout
    assert "restart caddy" not in calls
    assert HEALTH not in calls


def test_health_failure(upgrade, tmp_path, recorded):
    previous = recorded.read_text()
    (tmp_path / CADDY).write_text("changed\n")
    result, calls = upgrade(fail=HEALTH)
    assert result.returncode != 0
    assert "停在 8/9 " in result.stdout
    assert "API 容器健康，配置已应用" in result.stdout
    assert "域名、DNS、证书和 Caddy 日志" in result.stdout
    assert (
        "docker compose -f docker-compose.prod.yml logs --tail 50 caddy"
        in result.stdout
    )
    assert "配置可能尚未应用" not in result.stdout
    assert calls.index("restart caddy") < calls.index(HEALTH)
    assert not any(c.startswith("git diff") for c in calls)
    assert recorded.read_text() == config_records(tmp_path) != previous


def test_dry_run(upgrade, tmp_path):
    result, calls = upgrade("--dry-run")
    assert result.returncode == 0 and calls == []
    assert not (tmp_path / "stock-manager-upgrade-logs").exists()
    assert re.findall(r"^\[(\d+/\d+) ", result.stdout, re.MULTILINE) == [
        f"{number}/9" for number in range(1, 10)
    ]
    lines = [line.rstrip() for line in result.stdout.splitlines()]
    compose = "docker compose -f docker-compose.prod.yml"
    positions = [
        lines.index(command)
        for command in (
            "git pull --ff-only",
            "./scripts/backup_prod.sh",
            f"{compose} {MIGRATE}",
            f"{compose} {START}",
            f"{compose} {VALIDATE}",
            f"{compose} restart caddy",
            f"{compose} up -d --wait",
            'curl --fail --show-error "https://$CADDY_DOMAIN/api/health"',
            "[9/9 升级小结]",
        )
    ]
    assert positions == sorted(positions)


@pytest.mark.parametrize("clone", [True, False])
def test_no_pull(upgrade, tmp_path, clone):
    if not clone:
        (tmp_path / ".git").rmdir()
    (tmp_path / ".env").write_text("MYSQL_PASSWORD=fake-password\n")
    result, calls = upgrade("--no-pull", "--domain", "override.example")
    assert result.returncode == 0, result.stdout
    assert "自行判断" not in result.stdout
    assert "restart caddy" in calls and "up -d --wait" in calls
    assert not any(c.startswith(("git pull", "git diff")) for c in calls)
    assert HEALTH.replace("stock.example", "override.example") in calls


def test_archive_requires_no_pull(upgrade, tmp_path):
    (tmp_path / ".git").rmdir()
    result, calls = upgrade()
    assert result.returncode != 0 and "build api" not in calls
    assert "--no-pull" in result.stdout and "git archive <commit>" in result.stdout


def test_config_changes(upgrade, tmp_path):
    result, calls = upgrade(mode="changed")
    assert result.returncode == 0
    assert calls[calls.index(START) + 1 : calls.index(HEALTH)] == [
        VALIDATE,
        "restart caddy",
        "exec -T caddy cat /etc/caddy/Caddyfile",
        "up -d --wait",
    ]

    assert "未找到上次应用的配置记录" in result.stdout
    assert "已应用配置：Caddyfile、docker-compose.prod.yml" in result.stdout
    state = tmp_path / STATE
    assert state.read_text() == config_records(tmp_path)
    assert stat.S_IMODE(state.stat().st_mode) == 0o600


def test_stale_mount(upgrade, tmp_path):
    result, calls = upgrade(mode="stale")
    assert result.returncode != 0 and "Caddyfile" in result.stdout
    assert "up -d --wait" not in calls
    assert not (tmp_path / STATE).exists()


@pytest.mark.parametrize("args", [[], ["--no-pull"]])
def test_dirty_checkout(upgrade, args):
    result, calls = upgrade(*args, mode="dirty")
    assert result.returncode != 0 and "tracked.py" in result.stdout
    assert "git pull --ff-only" not in calls and "build api" not in calls


@pytest.mark.parametrize("mode", ["same", "changed"])
def test_decline(upgrade, mode):
    result, calls = upgrade(mode=mode, answer="n\n")
    assert result.returncode != 0 and "stop api" not in calls
    if mode == "same":
        assert "已是最新" in result.stdout and "build api" not in calls
    else:
        assert CURRENT in calls


def test_missing_env(upgrade, tmp_path):
    (tmp_path / ".env").unlink()
    result, calls = upgrade()
    assert result.returncode != 0 and "1/9" in result.stdout
    assert calls == []


def test_revision_failure_before_stop(upgrade):
    result, calls = upgrade(fail=CURRENT)
    assert result.returncode != 0 and "API 运行中" in result.stdout
    assert "stop api" not in calls
    assert "revision lookup failed" in result.stdout


def test_unchanged_unattended(upgrade):
    result, calls = upgrade(mode="same")
    assert result.returncode == 0 and "已是最新" in result.stdout
    assert MIGRATE in calls


def test_invalid_hostname(upgrade, tmp_path):
    (tmp_path / ".env").write_text("CADDY_DOMAIN=host@example.com\n")
    result, calls = upgrade()
    assert result.returncode != 0 and "--domain" in result.stdout
    assert not any(c.startswith("curl") for c in calls)


def single_log(root):
    (log,) = (root / "stock-manager-upgrade-logs").glob("upgrade-*.log")
    return log


def test_build_failure_tail(upgrade, tmp_path):
    result, calls = upgrade(fail="build api")
    assert result.returncode == 17 and "stop api" not in calls
    assert "no space left on device" in result.stdout
    log = single_log(tmp_path)
    assert str(log.resolve()) in result.stdout
    lines = log.read_text().splitlines()
    assert "build output 1" in lines
    assert "\n".join(lines[-40:]) in result.stdout
    assert lines[-41] not in result.stdout.splitlines()


def test_private_run_log(upgrade, tmp_path):
    result, calls = upgrade(mode="changed")
    assert result.returncode == 0, result.stdout
    log = single_log(tmp_path)
    assert str(log.resolve()) in result.stdout
    assert stat.S_IMODE(log.stat().st_mode) == 0o600
    assert stat.S_IMODE(log.parent.stat().st_mode) == 0o700
    assert re.fullmatch(r"upgrade-\d{8}-\d{6}\.log", log.name)
    text = log.read_text()
    for number in range(1, 10):
        assert re.search(rf"\d{{2}}:\d{{2}}:\d{{2}} .*{number}/9 ", text)
    assert "等待容器内健康检查通过" in result.stdout
    assert "等待容器内健康检查通过" in text
    for cmd in calls:
        assert f"diagnostic: {cmd}" in text
    for raw in (
        "def456",
        "abc123",
        "built image",
        "20261215-041200",
        "media.tar.gz 123",
        "0033",
        "0034 (head)",
        '{"status":"ok"}',
        "Caddyfile",
        "docker-compose.prod.yml",
        "new",
        "migrations/versions/0034_new.py",
    ):
        assert raw in text.splitlines()


def test_custom_log_retention(upgrade, tmp_path):
    folder = tmp_path / "custom logs"
    folder.mkdir()
    old = [folder / f"upgrade-20200101-0000{i:02d}.log" for i in range(23)]
    for file in old:
        file.touch()
    other = folder / "upgrade-not-a-date.log"
    other.write_text("keep")
    link = folder / "upgrade-20191231-000000.log"
    link.symlink_to(other)
    (folder / "upgrade-20190101-000000.log").mkdir()
    result, _ = upgrade("--log-dir", folder.name)
    assert result.returncode == 0, result.stdout
    assert not any(file.exists() for file in old[:4])
    assert all(file.exists() for file in old[4:])
    assert link.is_symlink() and other.read_text() == "keep"
    assert (folder / "upgrade-20190101-000000.log").is_dir()
    assert (
        len(
            [
                f
                for f in folder.glob("upgrade-*.log")
                if f.is_file() and not f.is_symlink() and f != other
            ]
        )
        == 20
    )
    assert stat.S_IMODE(folder.stat().st_mode) == 0o700
    assert str(folder.resolve()) in result.stdout
    assert (folder / STATE.name).read_text() == config_records(tmp_path)


def config_records(root):
    return "".join(
        f"{hashlib.sha256((root / name).read_bytes()).hexdigest()}  {name}\n"
        for name in (CADDY, COMPOSE)
    )


@pytest.fixture
def recorded(tmp_path):
    state = tmp_path / STATE
    state.parent.mkdir()
    state.write_text(config_records(tmp_path))
    state.chmod(0o600)
    return state


@pytest.mark.parametrize(
    "name,action,other",
    [
        (CADDY, "restart caddy", "up -d --wait"),
        (COMPOSE, "up -d --wait", "restart caddy"),
    ],
)
def test_retry_after_pull_and_build_failure(
    upgrade, tmp_path, recorded, name, action, other
):
    previous = recorded.read_text()
    (tmp_path / "incoming").write_text("changed\n")
    first, calls = upgrade(mode=name, fail="build api")
    assert first.returncode == 17 and "git pull --ff-only" in calls
    assert "配置可能尚未应用" in first.stdout
    assert recorded.read_text() == previous and action not in calls

    second, all_calls = upgrade()
    assert second.returncode == 0 and "已是最新" in second.stdout
    retry = all_calls[len(calls) :]
    assert "git pull --ff-only" in retry and action in retry and other not in retry
    assert f"已应用配置：{name}" in second.stdout
    assert recorded.read_text() == config_records(tmp_path) != previous


def test_matching_config(upgrade, recorded):
    result, calls = upgrade()
    assert result.returncode == 0
    assert "配置与上次应用一致，无需重启" in result.stdout
    assert "restart caddy" not in calls and "up -d --wait" not in calls


def test_no_pull_restores_public_health_with_changed_caddy(upgrade, tmp_path, recorded):
    (tmp_path / CADDY).write_text("changed\n")
    result, calls = upgrade("--no-pull", mode="stale_route")
    assert result.returncode == 0, result.stdout
    assert calls.index("restart caddy") < calls.index(HEALTH)
    assert "up -d --wait" not in calls
    assert recorded.read_text() == config_records(tmp_path)


def test_restart_failure_retries(upgrade, tmp_path, recorded):
    previous = recorded.read_text()
    (tmp_path / CADDY).write_text("changed\n")
    first, initial_calls = upgrade(mode="stale_route", fail="restart caddy")
    assert first.returncode == 17 and recorded.read_text() == previous
    assert not any(call.startswith("curl ") for call in initial_calls)
    assert "停在 7/9 " in first.stdout
    assert "API 已在新版本运行且容器健康，配置应用失败" in first.stdout
    assert "重跑会重试未成功的配置项" in first.stdout
    assert "配置可能尚未应用" not in first.stdout

    second, calls = upgrade(mode="stale_route")
    assert second.returncode == 0, second.stdout
    assert calls.count("restart caddy") == 2
    retry = calls[len(initial_calls) :]
    assert retry.index("restart caddy") < retry.index(HEALTH)
    assert "up -d --wait" not in retry
    assert recorded.read_text() == config_records(tmp_path)


def test_compose_failure_preserves_caddy_success(upgrade, tmp_path):
    first, _ = upgrade(fail="up -d --wait")
    assert first.returncode == 17
    state = tmp_path / STATE
    assert state.read_text().splitlines() == config_records(tmp_path).splitlines()[:1]
    second, calls = upgrade()
    assert second.returncode == 0 and calls.count("up -d --wait") == 2
    assert calls.count("restart caddy") == 1
    assert state.read_text() == config_records(tmp_path)


def test_dry_run_preserves_state(upgrade, recorded):
    recorded.write_text("untouched")
    before = recorded.stat()
    result, calls = upgrade("--dry-run", "--no-pull")
    assert result.returncode == 0 and calls == []
    assert "SHA-256" in result.stdout and STATE.name in result.stdout
    assert recorded.stat().st_mtime_ns == before.st_mtime_ns
    assert recorded.read_text() == "untouched"


def test_caddy_validation_failure_preserves_running_proxy_and_state(upgrade, tmp_path, recorded):
    previous = recorded.read_text()
    (tmp_path / CADDY).write_text("invalid Caddyfile\n")
    result, calls = upgrade(fail=VALIDATE)
    assert result.returncode != 0
    assert calls.count(VALIDATE) == 1
    assert "restart caddy" not in calls
    assert "up -d --wait" not in calls
    assert HEALTH not in calls
    assert "Caddyfile 校验失败" in result.stdout
    assert recorded.read_text() == previous
