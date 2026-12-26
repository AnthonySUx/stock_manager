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
  --log-dir DIR   Set a dedicated private directory for the latest 20 logs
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
log_dir=$HOME/stock-manager-upgrade-logs
dest=${BACKUP_DIR:-"$HOME/backups"}
backup=(./scripts/backup_prod.sh)
compose=(docker compose -f docker-compose.prod.yml)
while (( $# )); do
    case "$1" in
        -h|--help) usage; exit 0 ;;
        --dry-run) dry=1 ;;
        --no-pull) pull=0 ;;
        --yes) yes=1 ;;
        --dest|--keep|--domain|--log-dir)
            (( $# >= 2 )) && [[ -n $2 && $2 != --* ]] || fail 'Missing option value. See --help.'
            case "$1" in
                --log-dir) log_dir=$2 ;;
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

log=
heartbeat=
open_log() {
    local candidate index retained=0
    local -a logs
    local old_mask
    old_mask=$(umask)
    umask 077
    mkdir -p -- "$log_dir"
    [[ ! -L $log_dir && -O $log_dir && ! $log_dir -ef / && ! $log_dir -ef . && ! $log_dir -ef $HOME ]] ||
        fail '请使用专用日志目录。'
    log_dir=$(CDPATH='' cd -- "$log_dir" && pwd -P)
    [[ $log_dir != /tmp && $log_dir != /var/tmp && ! -k $log_dir ]] || fail '请使用专用日志目录。'
    chmod 700 "$log_dir"

    # 同一秒内重复执行时等到下一秒，绝不覆盖已有日志。
    while :; do
        candidate="$log_dir/upgrade-$(date +%Y%m%d-%H%M%S).log"
        if [[ ! -e $candidate && ! -L $candidate ]]; then
            (set -C; : > "$candidate")
            log=$candidate
            break
        fi
        sleep 1
    done

    umask "$old_mask"

    # LC_ALL=C 下时间戳按字典序排列，只清理严格匹配的普通文件。
    logs=("$log_dir"/upgrade-*.log)
    for (( index=${#logs[@]}-1; index>=0; index-- )); do
        candidate=${logs[index]}
        [[ -f $candidate && ! -L $candidate ]] || continue
        [[ ${candidate##*/} =~ ^upgrade-[0-9]{8}-[0-9]{6}\.log$ ]] || continue
        [[ $candidate != "$log" ]] || continue
        if (( retained >= 19 )); then
            rm -- "$candidate"
        else
            retained=$((retained + 1))
        fi
    done
}

stop_progress() {
    if [[ -n $heartbeat ]]; then
        kill "$heartbeat" 2>>"$log" || true
        wait "$heartbeat" || true
        heartbeat=
    fi
}

progress() {
    if (( dry )); then return; fi
    # 独立计时，不依赖子命令是否持续输出，结束时只需停止一个进程。
    python3 - "$stage" >&3 2>>"$log" <<'PY' &
import os
import sys
import time

parent = os.getppid()
start = time.monotonic()
while True:
    time.sleep(15)
    if os.getppid() != parent:
        break
    print(f"{sys.argv[1]} 仍在进行，已用 {int(time.monotonic() - start)} 秒", flush=True)
PY
    heartbeat=$!
}

step() {
    stop_progress
    stage=$1
    section=${2:-Routine upgrades}
    printf '\n[%s]\n' "$stage"
    if (( !dry )); then
        printf '\n%s [%s]\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$stage" >>"$log"
    fi
}

state='API 状态未知'
can_query=0
migrating=0
report() {
    local code=$? running
    stop_progress
    (( code != 0 )) || return 0
    if (( can_query )) && running=$(capture "${compose[@]}" ps --status running -q api); then
        if [[ -n $running ]]; then state='API 运行中'; else state='API 已停止'; fi
    fi
    printf '停在 %s，%s。请查看 docs/app/deploy.md → %s。\n' "$stage" "$state" "$section" >&2
    case $stage in
        [1-6]/9*) echo '配置可能尚未应用，修好后重跑脚本会自动补上。' >&2 ;;
        7/9*) echo 'API 已在新版本运行且容器健康，配置应用失败，重跑会重试未成功的配置项。' >&2 ;;
        8/9*)
            echo 'API 容器健康，配置已应用，公网 HTTPS 检查未通过。请检查域名、DNS、证书和 Caddy 日志。' >&2
            echo 'docker compose -f docker-compose.prod.yml logs --tail 50 caddy' >&2 ;;
    esac
    if (( migrating )); then
        printf '%s\n' 'API 已停止，迁移失败，请先排查，必要时按文档 Restore 一节恢复' >&2
    fi
    if [[ -n $log ]]; then
        printf '日志末尾（最多 40 行）\n' >&2
        tail -n 40 "$log" >&2 || true
        printf '\n日志路径 %s\n' "$log" >&2
    fi
}
stage='1/9 初始化日志'
section='Routine upgrades'
trap report EXIT
trap 'exit 130' INT
trap 'exit 143' TERM
trap 'exit 129' HUP

# 文件描述符 3 保留终端，命令替换不会捕获预演计划和进度。
exec 3>&1
redact() {
    # 只过滤可能包含远端地址、数据库凭据或配置解析错误的命令。
    case "$1 ${2:-}" in
        'docker compose'|'git pull'|'./scripts/backup_prod.sh '*) ;;
        *) cat; return ;;
    esac
    # Git 远端和数据库异常可能回显含凭据的 URL，Compose 可能回显配置行。
    sed -E 's#(://)[^/[:space:]@]+@#\1[redacted]@#g
        s/((PASSWORD|TOKEN|SECRET|API_KEY|DATABASE_URL)[[:space:]]*[:=]).*/\1[redacted]/
        s/(\.env(: line |:)[0-9]+:).*/\1 [redacted]/'
}

run() {
    if (( dry )); then
        printf '%q ' "$@" >&3
        printf '\n' >&3
    else
        "$@" 2>&1 | redact "$@" >>"$log"
    fi
}

capture() {
    if (( dry )); then
        run "$@"
    else
        # 标准输出送给解析器并写日志，诊断走单独的管道，避免污染解析结果。
        # 两条管道都在返回前结束，失败报告可立即读取完整日志。
        { "$@" 2>&1 >&4 | redact "$@" >>"$log"; } 4>&1 |
            # 容器伪终端可能将 Alembic 的异常合入标准输出。文件比对等仍须保留原始字节。
            if [[ $1 == docker && ${!#} == current ]]; then redact "$@"; else cat; fi |
            tee -a "$log"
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
    versions=$(capture "${compose[@]}" run --rm api alembic current) || return 1
    if (( dry )); then return; fi
    # 小结只显示版本号，原始输出保留在日志中。
    printf '%s\n' "$versions" | awk '{sub(/\r$/, "")} /^[0-9a-fA-F]+( \(head\))?$/ {print $1}'
}

preflight() {
    step '1/9 预检' 'Prepare the server'
    if (( dry )); then
        echo 'test -f docker-compose.prod.yml && test -x scripts/backup_prod.sh && test -f .env'
    else
        [[ -f docker-compose.prod.yml && -x scripts/backup_prod.sh && ./scripts/upgrade_prod.sh -ef $0 ]] ||
            fail '请在项目根目录运行。'
        [[ -f .env ]] || fail '缺少 .env。'
    fi
    run docker compose version
    can_query=$((1 - dry))
    section='Routine upgrades'
    if [[ -e .git ]] || (( dry && pull )); then
        run git rev-parse --is-inside-work-tree
        dirty=$(capture git status --porcelain --untracked-files=no)
        [[ -z $dirty ]] || fail "已跟踪文件存在未提交改动："$'\n'"$dirty"
    elif (( pull )); then
        echo '当前目录不是 Git clone。请在工作站使用 git archive 上传后加 --no-pull 运行：' >&2
        fail "git archive <commit> | ssh deploy-user@stock.example.com 'tar -x -C ~/stock_manager'"
    fi
}

update_code() {
    step '2/9 更新代码'
    old=unknown
    new=unknown
    if (( pull )); then
        old=$(capture git rev-parse HEAD)
        run git pull --ff-only
        new=$(capture git rev-parse HEAD)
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
    step '3/9 构建 API'
    progress
    run "${compose[@]}" build api
}

backup_data() {
    step '4/9 备份' Backups
    progress
    local started=$SECONDS elapsed result name
    result=$(capture "${backup[@]}")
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
    step '5/9 记录版本、停止 API 并迁移'
    before=$(current)
    confirm '确认停止 API 并迁移？'
    progress
    state='API 停止状态待确认'
    run "${compose[@]}" stop api
    state='API 已停止'
    migrating=1
    run "${compose[@]}" run --rm api alembic upgrade head
    migrating=0
    after=$(current)
}

start_api() {
    step '6/9 启动 API 并等待容器内健康检查通过'
    progress
    state='API 启动状态待确认'
    run "${compose[@]}" up -d --wait --no-deps api
    state='API 运行中'
}

config_hash() {
    local digest
    if command -v sha256sum >/dev/null; then
        digest=$(sha256sum "$1" 2>>"$log") || return 1
    else
        digest=$(shasum -a 256 "$1" 2>>"$log") || return 1
    fi
    printf '%s\n' "${digest%% *}"
}

save_config() {
    # 同目录原子替换，只写已成功应用的项，保留另一项原有的记录。
    local tmp
    local -a records=()
    if [[ -n $applied_caddy ]]; then records+=("$applied_caddy  Caddyfile"); fi
    if [[ -n $applied_compose ]]; then records+=("$applied_compose  docker-compose.prod.yml"); fi
    tmp=$(mktemp "$log_dir/.applied-config.XXXXXXXX")
    if ! chmod 600 "$tmp" || ! printf '%s\n' "${records[@]}" > "$tmp" || ! mv -f "$tmp" "$config_file"; then
        rm -f -- "$tmp"
        fail '无法保存已应用的配置。'
    fi
}

apply_config() {
    step '7/9 检查 Caddy 和 Compose 配置'
    local config_file="$log_dir/applied-config.sha256"
    local applied_caddy= applied_compose= digest name caddy_hash compose_hash
    config_summary=
    if (( dry )); then
        printf '分别比较 Caddyfile 和 docker-compose.prod.yml 的 SHA-256 与 %s 中的记录，变化或缺少记录时执行对应命令，成功后逐项保存。\n' "$config_file"
    else
        [[ ! -L $config_file ]] || fail '配置状态文件不能是符号链接。'
        if [[ -e $config_file ]]; then
            [[ -f $config_file && -O $config_file ]] || fail '配置状态文件无效。'
            while read -r digest name; do
                [[ $digest =~ ^[0-9a-f]{64}$ ]] || continue
                case "$name" in
                    Caddyfile) applied_caddy=$digest ;;
                    docker-compose.prod.yml) applied_compose=$digest ;;
                esac
            done < "$config_file"
        else
            echo '未找到上次应用的配置记录，将应用 Caddy 和 Compose 两项配置。'
        fi
        caddy_hash=$(config_hash Caddyfile)
        compose_hash=$(config_hash docker-compose.prod.yml)
    fi
    if (( dry )) || [[ $caddy_hash != "$applied_caddy" ]]; then
        echo 'Caddyfile 变化或无记录时，先校验配置，再重启 Caddy 并比较挂载文件。'
        run "${compose[@]}" run --rm --no-deps -T caddy caddy validate --config /etc/caddy/Caddyfile --adapter caddyfile ||
            fail 'Caddyfile 校验失败，已停止配置应用，Caddy 未重启。'
        run "${compose[@]}" restart caddy
        if (( dry )); then
            echo 'docker compose -f docker-compose.prod.yml exec -T caddy cat /etc/caddy/Caddyfile | cmp -s - Caddyfile'
        else
            capture "${compose[@]}" exec -T caddy cat /etc/caddy/Caddyfile | cmp -s - Caddyfile ||
                fail '无法确认容器中的 Caddyfile 与本地一致。'
            applied_caddy=$caddy_hash
            save_config
            config_summary=Caddyfile
            echo Caddyfile >>"$log"
        fi
    fi
    if (( dry )) || [[ $compose_hash != "$applied_compose" ]]; then
        echo 'Compose 配置变化或无记录时会短暂重启有变化的服务。'
        run "${compose[@]}" up -d --wait
        if (( !dry )); then
            applied_compose=$compose_hash
            save_config
            config_summary="${config_summary:+$config_summary、}docker-compose.prod.yml"
            echo docker-compose.prod.yml >>"$log"
        fi
    fi
}

check_public_health() {
    step '8/9 检查公网 HTTPS 健康状态'
    if (( dry )) && [[ -z $domain ]]; then
        echo 'curl --fail --show-error "https://$CADDY_DOMAIN/api/health"'
    else
        if [[ -z $domain ]]; then
            # 只提取字面量域名赋值，不执行 .env。
            domain=$(sed -nE "s/^[[:space:]]*(export[[:space:]]+)?CADDY_DOMAIN[[:space:]]*=[[:space:]]*['\"]?([a-zA-Z0-9.-]+)['\"]?[[:space:]]*(#.*)?$/\\2/p" .env 2>>"$log")
        fi
        [[ $domain =~ ^[A-Za-z0-9][A-Za-z0-9.-]*$ ]] ||
            fail '无法读取有效的 CADDY_DOMAIN，请用 --domain 指定主机名。'
        run curl --fail --show-error "https://$domain/api/health" ||
            fail '公网 HTTPS 健康检查失败。'
    fi
}

summarize() {
    step '9/9 升级小结'
    if (( !dry )); then
        printf 'Git %s → %s\nAlembic %s → %s\n%s\n' "$old" "$new" "${before:-unknown}" "${after:-unknown}" "$summary"
        if [[ -n $config_summary ]]; then
            printf '已应用配置：%s\n' "$config_summary"
        else
            echo '配置与上次应用一致，无需重启'
        fi
    fi
    if (( pull )); then
        added=$(capture git diff --name-only --diff-filter=A "${old:-OLD}" "${new:-NEW}" -- 'migrations/versions/*.py')
        if [[ -n $added ]]; then printf '新增迁移文件\n%s\n' "$added"; fi
    fi
    echo '请核对一次性步骤：docs/app/ingredients.md#migration-and-backfill 和 docs/app/deploy.md#routine-upgrades。'
    if (( !dry )); then printf '总耗时 %s 秒\n日志路径 %s\n' "$SECONDS" "$log"; fi
}

# Parse the entire sequence before git pull can replace this script.
{
    if (( !dry )); then open_log; fi
    preflight
    update_code
    build_api
    backup_data
    migrate
    start_api
    apply_config
    check_public_health
    summarize
}
