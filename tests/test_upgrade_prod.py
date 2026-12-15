from pathlib import Path
import shutil
import subprocess

import pytest


ROOT = Path(__file__).resolve().parents[1]
CURRENT = "run --rm api alembic current"
MIGRATE = "run --rm api alembic upgrade head"
START = "up -d --wait --no-deps api"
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
echo fake-password >&2
if [[ $cmd == "$FAIL" ]]; then exit 17; fi
case "$cmd" in
    "git rev-parse HEAD")
        if [[ -f pulled && $MODE != same ]]; then echo abc123; else echo def456; fi ;;
    "git pull --ff-only") touch pulled ;;
    "git status --porcelain --untracked-files=no")
        if [[ $MODE == dirty ]]; then echo ' M tracked.py'; fi ;;
    "git diff --name-only --diff-filter=A "*) echo migrations/versions/0034_new.py ;;
    "git diff --name-only "*)
        if [[ $MODE == changed || $MODE == stale ]]; then
            printf 'Caddyfile\ndocker-compose.prod.yml\n'
        fi ;;
    backup_prod.sh*) printf '20261215-041200\nmedia.tar.gz 123\n' ;;
    "run --rm api alembic current")
        if [[ -f migrated ]]; then echo '0034 (head)'; else echo 0033; fi ;;
    "stop api") touch stopped ;;
    "run --rm api alembic upgrade head")
        if [[ $MODE == interrupt ]]; then kill -INT "$PPID"; fi
        touch migrated ;;
    "up -d --wait --no-deps api") touch started ;;
    "ps --status running -q api")
        if [[ ! -f stopped || -f started ]]; then echo container; fi ;;
    "exec -T caddy cat /etc/caddy/Caddyfile")
        if [[ $MODE == stale ]]; then echo old; else echo new; fi ;;
    curl*) echo fake-password ;;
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
        HEALTH,
        "git diff --name-only def456 abc123 -- Caddyfile docker-compose.prod.yml",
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
def test_migration_failure(upgrade, mode):
    result, calls = upgrade(mode=mode, fail=MIGRATE if mode == "failure" else "")
    assert result.returncode == (17 if mode == "failure" else 130)
    assert "API 已停止" in result.stdout and "Restore" in result.stdout
    assert not any(c.startswith("up ") for c in calls)


def test_health_failure(upgrade):
    result, calls = upgrade(fail=HEALTH)
    assert result.returncode != 0 and "API 已启动但检查未通过" in result.stdout
    assert START in calls and not any(c.startswith("git diff") for c in calls)


def test_dry_run(upgrade):
    result, calls = upgrade("--dry-run")
    assert result.returncode == 0 and calls == []
    for command in (
        "git pull --ff-only",
        "backup_prod.sh",
        MIGRATE,
        START,
        "curl --fail",
    ):
        assert command in result.stdout


@pytest.mark.parametrize("clone", [True, False])
def test_no_pull(upgrade, tmp_path, clone):
    if not clone:
        (tmp_path / ".git").rmdir()
    (tmp_path / ".env").write_text("MYSQL_PASSWORD=fake-password\n")
    result, calls = upgrade("--no-pull", "--domain", "override.example")
    assert result.returncode == 0, result.stdout
    assert "自行判断" in result.stdout
    assert not any(c.startswith(("git pull", "git diff")) for c in calls)
    assert HEALTH.replace("stock.example", "override.example") in calls


def test_archive_requires_no_pull(upgrade, tmp_path):
    (tmp_path / ".git").rmdir()
    result, calls = upgrade()
    assert result.returncode != 0 and "build api" not in calls
    assert "--no-pull" in result.stdout and "git archive <commit>" in result.stdout


def test_config_changes(upgrade):
    result, calls = upgrade(mode="changed")
    assert result.returncode == 0
    assert calls[calls.index(HEALTH) + 2 : -1] == [
        "restart caddy",
        "exec -T caddy cat /etc/caddy/Caddyfile",
        "up -d --wait",
    ]


def test_stale_mount(upgrade):
    result, calls = upgrade(mode="stale")
    assert result.returncode != 0 and "Caddyfile" in result.stdout
    assert "up -d --wait" not in calls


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
    assert result.returncode != 0 and "1/8" in result.stdout
    assert calls == []


def test_revision_failure_before_stop(upgrade):
    result, calls = upgrade(fail=CURRENT)
    assert result.returncode != 0 and "API 运行中" in result.stdout
    assert "stop api" not in calls


def test_unchanged_unattended(upgrade):
    result, calls = upgrade(mode="same")
    assert result.returncode == 0 and "已是最新" in result.stdout
    assert MIGRATE in calls


def test_invalid_hostname(upgrade, tmp_path):
    (tmp_path / ".env").write_text("CADDY_DOMAIN=host@example.com\n")
    result, calls = upgrade()
    assert result.returncode != 0 and "--domain" in result.stdout
    assert not any(c.startswith("curl") for c in calls)
