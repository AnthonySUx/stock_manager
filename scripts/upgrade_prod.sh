#!/usr/bin/env bash
set +x
set -euo pipefail
export LC_ALL=C
SECONDS=0

usage() {
    cat <<'HELP'
Usage: ./scripts/upgrade_prod.sh [options]
  --dry-run       Print the plan without running commands
  --no-pull       Use already deployed files (including git archive uploads)
  --yes           Skip confirmations
  --dest DIR      Pass the backup destination to backup_prod.sh
  --keep COUNT    Pass the positive retention count to backup_prod.sh
  --domain HOST   Override CADDY_DOMAIN for the HTTPS check
  -h, --help      Show this help
HELP
}

fail() {
    printf '%s\n' "$1" >&2
    exit 1
}

dry=0
pull=1
yes=0
domain=
dest=${BACKUP_DIR:-"$HOME/backups"}
backup=(./scripts/backup_prod.sh)
compose=(docker compose -f docker-compose.prod.yml)
while (( $# )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --dry-run) dry=1 ;;
        --no-pull) pull=0 ;;
        --yes) yes=1 ;;
        --dest|--keep|--domain)
            (( $# >= 2 )) && [[ -n $2 && $2 != --* ]] || fail 'Missing option value. See --help.'
            case "$1" in
                --domain)
                    [[ $2 =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] || fail '--domain requires a hostname.'
                    domain=$2 ;;
                --dest) dest=$2; backup+=("$1" "$2") ;;
                --keep)
                    [[ $2 =~ ^[1-9][0-9]*$ ]] || fail '--keep requires a positive integer.'
                    backup+=("$1" "$2") ;;
            esac
            shift ;;
        *) usage >&2; exit 2 ;;
    esac
    shift
done

step() {
    stage=$1
    section=${2:-Routine upgrades}
    printf '\n[%s]\n' "$stage"
}

state='API 状态未知'
can_query=0
migrating=0
report() {
    local code=$? running
    (( code != 0 )) || return 0
    if (( can_query )) && running=$("${compose[@]}" ps --status running -q api 2>/dev/null); then
        if [[ -n $running ]]; then state='API 运行中'; else state='API 已停止'; fi
    fi
    printf '停在 %s，%s。请查看 docs/app/deploy.md → %s。\n' "$stage" "$state" "$section" >&2
    if (( migrating )); then
        printf '%s\n' 'API 已停止，迁移失败，请先排查，必要时按文档 Restore 一节恢复' >&2
    fi
}
trap report EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# Keep plans visible even when capturing a command's output. Never relay raw
# tool diagnostics, which can include credentials or interpolated settings.
exec 3>&1
run() {
    if (( dry )); then
        printf '%q ' "$@" >&3
        printf '\n' >&3
    else
        "$@" 2>/dev/null
    fi
}

confirm() {
    local answer
    if (( !yes && !dry )); then
        printf '%s [y/N] ' "$1"
        read -r answer && [[ $answer =~ ^[Yy]([Ee][Ss])?$ ]] || fail '已取消。'
    fi
}

current() {
    local versions
    versions=$(run "${compose[@]}" run --rm api alembic current) || return 1
    if (( dry )); then return; fi
    # Only display revision identifiers, never arbitrary container output.
    printf '%s\n' "$versions" | awk '{sub(/\r$/, "")} /^[0-9a-fA-F]+( \(head\))?$/ {print $1}'
}

preflight() {
    step '1/8 预检' 'Prepare the server'
    if (( dry )); then
        echo 'test -f docker-compose.prod.yml && test -x scripts/backup_prod.sh && test -f .env'
    else
        [[ -f docker-compose.prod.yml && -x scripts/backup_prod.sh && ./scripts/upgrade_prod.sh -ef $0 ]] ||
            fail '请在项目根目录运行。'
        [[ -f .env ]] || fail '缺少 .env。'
    fi
    run docker compose version >/dev/null
    can_query=$((1 - dry))
    section='Routine upgrades'
    if [[ -e .git ]] || (( dry && pull )); then
        run git rev-parse --is-inside-work-tree >/dev/null
        dirty=$(run git status --porcelain --untracked-files=no)
        [[ -z $dirty ]] || fail "已跟踪文件存在未提交改动："$'\n'"$dirty"
    elif (( pull )); then
        echo '当前目录不是 Git clone。请在工作站使用 git archive 上传后加 --no-pull 运行：' >&2
        fail "git archive <commit> | ssh deploy-user@stock.example.com 'tar -x -C ~/stock_manager'"
    fi
}

update_code() {
    step '2/8 更新代码'
    old=unknown
    new=unknown
    if (( pull )); then
        old=$(run git rev-parse HEAD)
        run git pull --ff-only >/dev/null
        new=$(run git rev-parse HEAD)
        if (( !dry )); then printf 'Git %s → %s\n' "$old" "$new"; fi
        if (( !dry )) && [[ $old == "$new" ]]; then
            echo '已是最新'
            confirm '是否继续补跑升级？'
        fi
    else
        echo '--no-pull 跳过拉取。'
    fi
}

build_api() {
    step '3/8 构建 API'
    run "${compose[@]}" build api >/dev/null
}

backup_data() {
    step '4/8 备份' Backups
    local started=$SECONDS elapsed result name
    result=$(run "${backup[@]}")
    elapsed=$((SECONDS - started))
    if (( !dry )); then
        # backup_prod.sh publishes the timestamp on its first line, then sizes.
        name=${result%%$'\n'*}
        [[ $name =~ ^[0-9]{8}-[0-9]{6}$ ]] || fail '无法确认备份目录。'
        summary="备份目录 ${dest%/}/$name，耗时 $elapsed 秒"
        echo "$summary"
    fi
}

migrate() {
    step '5/8 记录版本、停止 API 并迁移'
    before=$(current)
    confirm '确认停止 API 并迁移？'
    state='API 停止状态待确认'
    run "${compose[@]}" stop api >/dev/null
    state='API 已停止'
    migrating=1
    run "${compose[@]}" run --rm api alembic upgrade head >/dev/null
    migrating=0
    after=$(current)
}

start_api() {
    step '6/8 启动 API 并检查健康状态'
    state='API 启动状态待确认'
    run "${compose[@]}" up -d --wait --no-deps api >/dev/null
    state='API 运行中'
    if (( dry )) && [[ -z $domain ]]; then
        echo 'curl --fail --show-error "https://$CADDY_DOMAIN/api/health"'
    else
        if [[ -z $domain ]]; then
            # Match a literal hostname assignment without sourcing the file.
            domain=$(sed -nE "s/^[[:space:]]*(export[[:space:]]+)?CADDY_DOMAIN[[:space:]]*=[[:space:]]*['\"]?([a-zA-Z0-9.-]+)['\"]?[[:space:]]*(#.*)?$/\\2/p" .env 2>/dev/null)
        fi
        [[ $domain =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] ||
            fail 'API 已启动但检查未通过，请用 --domain 指定主机名。'
        run curl --fail --show-error "https://$domain/api/health" >/dev/null ||
            fail 'API 已启动但检查未通过，请检查域名和 Caddy。'
    fi
}

apply_config() {
    step '7/8 检查 Caddy 和 Compose 配置'
    local changes
    if (( pull )); then
        changes=$(run git diff --name-only "${old:-OLD}" "${new:-NEW}" -- Caddyfile docker-compose.prod.yml)
        if (( dry )) || grep -qxF Caddyfile <<< "$changes"; then
            echo 'Caddyfile 变化时重启 Caddy 并比较挂载文件。'
            run "${compose[@]}" restart caddy >/dev/null
            if (( dry )); then
                echo 'docker compose -f docker-compose.prod.yml exec -T caddy cat /etc/caddy/Caddyfile | cmp -s - Caddyfile'
            else
                run "${compose[@]}" exec -T caddy cat /etc/caddy/Caddyfile | cmp -s - Caddyfile ||
                    fail '无法确认容器中的 Caddyfile 与本地一致。'
            fi
        fi
        if (( dry )) || grep -qxF docker-compose.prod.yml <<< "$changes"; then
            echo 'Compose 配置变化时会短暂重启有变化的服务。'
            run "${compose[@]}" up -d --wait >/dev/null
        fi
    else
        echo '无法对比配置，请自行判断是否重启 Caddy 和应用 Compose 变化。'
    fi
}

summarize() {
    step '8/8 升级小结'
    if (( !dry )); then
        printf 'Git %s → %s\nAlembic %s → %s\n%s\n' "$old" "$new" "${before:-unknown}" "${after:-unknown}" "$summary"
    fi
    if (( pull )); then
        added=$(run git diff --name-only --diff-filter=A "${old:-OLD}" "${new:-NEW}" -- 'migrations/versions/*.py')
        if [[ -n $added ]]; then printf '新增迁移文件\n%s\n' "$added"; fi
    fi
    echo '请核对一次性步骤：docs/app/ingredients.md#migration-and-backfill 和 docs/app/deploy.md#routine-upgrades。'
    if (( !dry )); then printf '总耗时 %s 秒\n' "$SECONDS"; fi
}

# Parse the entire sequence before git pull can replace this script.
{
    preflight
    update_code
    build_api
    backup_data
    migrate
    start_api
    apply_config
    summarize
}
