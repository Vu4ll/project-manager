#!/usr/bin/env bash
set -Eeuo pipefail
shopt -s extglob

CONFIG_FILE="${PROJECT_MANAGER_CONFIG:-/etc/project-manager/projects.conf}"
RUN_DIR="${PROJECT_MANAGER_RUN_DIR:-/run/project-manager}"
LOG_DIR="${PROJECT_MANAGER_LOG_DIR:-/var/log/project-manager}"
MANAGER_LOG="${PROJECT_MANAGER_LOG_FILE:-/var/log/project-manager.log}"
PROJECTS_BASE_DIR="${PROJECT_MANAGER_PROJECTS_DIR:-/opt/project-manager/projects}"
# Auto-restart: first delay (doubles each time), longest delay, and consecutive restarts before giving up (0 = off).
# A project that stayed up for at least RESTART_MAX_DELAY seconds gets a fresh set of attempts.
RESTART_DELAY="${PROJECT_MANAGER_RESTART_DELAY:-5}"
RESTART_MAX_DELAY="${PROJECT_MANAGER_RESTART_MAX_DELAY:-300}"
RESTART_MAX="${PROJECT_MANAGER_RESTART_MAX:-10}"
LOCK_FILE="$RUN_DIR/lock"
NAME_PATTERN='^[a-z0-9_-]+$'

PROJECT_NAME=""
PROJECT_PATH=""
PROJECT_COMMAND=""
PROJECT_USER=""

usage() {
    echo "Usage: project-manager.sh {start|stop|restart|status} [project_name]"
    echo "       project-manager.sh delete project_name  # unregister and safely remove workspace"
    echo "       project-manager.sh clean-path /absolute/path  # recursive delete inside PROJECTS_BASE_DIR only"
}

trim() {
    local value="$1"
    value="${value//$'\r'/}"
    value="${value#$'\xef\xbb\xbf'}"
    value="${value##+([[:space:]])}"
    value="${value%%+([[:space:]])}"
    printf '%s' "$value"
}

log_manager() {
    local level="$1"
    local message="$2"
    local log_dir
    log_dir="$(dirname "$MANAGER_LOG")"
    mkdir -p "$log_dir"
    printf '[%s] [%s] %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$level" "$message" >> "$MANAGER_LOG"
}

ensure_runtime_dirs() {
    mkdir -p "$RUN_DIR" "$LOG_DIR"
}

acquire_lock() {
    ensure_runtime_dirs
    exec 9>"$LOCK_FILE"
    if ! command -v flock >/dev/null 2>&1; then
        echo "Error: flock is required for safe concurrent operations." >&2
        return 1
    fi

    flock -x 9
}

release_lock() {
    exec 9>&-
}

validate_name() {
    local name="$1"
    if [[ ! "$name" =~ $NAME_PATTERN ]]; then
        echo "Invalid project name: $name" >&2
        return 1
    fi
}

validate_user() {
    local user="$1"
    if [[ -z "$user" ]]; then
        return 0
    fi

    if [[ ! "$user" =~ ^[a-z_][a-z0-9_-]*[$]?$ && "$user" != "root" ]]; then
        echo "Invalid run user for project $PROJECT_NAME: $user" >&2
        return 1
    fi
}

pid_file_for() {
    printf '%s/%s.pid' "$RUN_DIR" "$1"
}

# Holds the PID of the watcher in charge of a project. Removing it is what tells the watcher to quit.
watcher_file_for() {
    printf '%s/%s.watcher' "$RUN_DIR" "$1"
}

project_log_file_for() {
    printf '%s/%s.log' "$LOG_DIR" "$1"
}

canonical_path() {
    local path="$1"

    if command -v realpath >/dev/null 2>&1; then
        realpath "$path" 2>/dev/null || true
    else
        readlink -f "$path" 2>/dev/null || true
    fi
}

load_project() {
    local wanted="$1"
    validate_name "$wanted"

    if [[ ! -f "$CONFIG_FILE" ]]; then
        echo "$wanted|Stopped|reason=config-not-found"
        return 1
    fi

    local line raw_name raw_path raw_command raw_user ignored
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="$(trim "$line")"
        [[ -z "$line" || "$line" == \#* || "$line" == \;* ]] && continue

        IFS='|' read -r raw_name raw_path raw_command raw_user ignored <<< "$line"
        raw_name="$(trim "${raw_name:-}")"
        raw_path="$(trim "${raw_path:-}")"
        raw_command="$(trim "${raw_command:-}")"
        raw_user="$(trim "${raw_user:-root}")"

        if [[ "$raw_name" == "$wanted" ]]; then
            PROJECT_NAME="$raw_name"
            PROJECT_PATH="$raw_path"
            PROJECT_COMMAND="$raw_command"
            PROJECT_USER="${raw_user:-root}"
            return 0
        fi
    done < "$CONFIG_FILE"

    echo "$wanted|Stopped|reason=not-configured"
    return 1
}

remove_project_from_config() {
    local wanted="$1"

    [[ -f "$CONFIG_FILE" ]] || return 0

    local tmp_file line raw_name raw_path raw_command raw_user ignored removed
    tmp_file="$(mktemp "${CONFIG_FILE}.XXXXXX")"
    removed=1

    while IFS= read -r line || [[ -n "$line" ]]; do
        raw_name=""

        if [[ -n "$line" ]]; then
            IFS='|' read -r raw_name raw_path raw_command raw_user ignored <<< "$line"
            raw_name="$(trim "${raw_name:-}")"
        fi

        if [[ -n "$line" && "$line" != \#* && "$line" != \;* && "$raw_name" == "$wanted" ]]; then
            removed=0
            continue
        fi

        printf '%s\n' "$line" >> "$tmp_file"
    done < "$CONFIG_FILE"

    mv "$tmp_file" "$CONFIG_FILE"
    return "$removed"
}

list_project_names() {
    [[ -f "$CONFIG_FILE" ]] || return 0

    local line raw_name ignored
    while IFS= read -r line || [[ -n "$line" ]]; do
        line="$(trim "$line")"
        [[ -z "$line" || "$line" == \#* || "$line" == \;* ]] && continue
        IFS='|' read -r raw_name ignored <<< "$line"
        raw_name="$(trim "${raw_name:-}")"
        [[ "$raw_name" =~ $NAME_PATTERN ]] || continue
        printf '%s\n' "$raw_name"
    done < "$CONFIG_FILE"
}

is_pid_alive() {
    local pid="$1"
    [[ "$pid" =~ ^[0-9]+$ ]] || return 1
    kill -0 "$pid" >/dev/null 2>&1
}

saved_pid_matches_project() {
    local pid="$1"
    local cwd cmdline

    [[ "$pid" =~ ^[0-9]+$ ]] || return 1
    [[ -n "$PROJECT_PATH" && -n "$PROJECT_COMMAND" ]] || return 1

    cwd="$(readlink -f "/proc/$pid/cwd" 2>/dev/null || true)"
    [[ "$cwd" == "$PROJECT_PATH" ]] || return 1

    cmdline="$(tr '\0' ' ' < "/proc/$pid/cmdline" 2>/dev/null || true)"
    [[ "$cmdline" == *"$PROJECT_COMMAND"* ]] || return 1

    return 0
}

read_saved_pid() {
    local pid_file
    pid_file="$(pid_file_for "$PROJECT_NAME")"
    [[ -f "$pid_file" ]] || return 1

    local pid
    pid="$(trim "$(cat "$pid_file")")"
    [[ "$pid" =~ ^[0-9]+$ ]] || return 1
    printf '%s' "$pid"
}

find_pid_by_cwd_and_command() {
    [[ -n "$PROJECT_PATH" && -n "$PROJECT_COMMAND" && -d "$PROJECT_PATH" ]] || return 1
    command -v ps >/dev/null 2>&1 || return 1
    command -v readlink >/dev/null 2>&1 || return 1

    local pid args cwd
    while read -r pid args; do
        [[ "$pid" =~ ^[0-9]+$ ]] || continue
        [[ "$pid" == "$$" ]] && continue
        [[ "$args" == *"$PROJECT_COMMAND"* ]] || continue
        cwd="$(readlink -f "/proc/$pid/cwd" 2>/dev/null || true)"
        if [[ "$cwd" == "$PROJECT_PATH" ]]; then
            printf '%s' "$pid"
            return 0
        fi
    done < <(ps -eo pid=,args=)

    return 1
}

get_running_pid() {
    local pid
    if pid="$(read_saved_pid 2>/dev/null)" && is_pid_alive "$pid" && saved_pid_matches_project "$pid"; then
        printf '%s' "$pid"
        return 0
    fi

    if pid="$(find_pid_by_cwd_and_command 2>/dev/null)" && is_pid_alive "$pid"; then
        printf '%s' "$pid"
        return 0
    fi

    return 1
}

status_project() {
    local name="$1"
    if ! load_project "$name"; then
        return 1
    fi

    # Runs without the lock, so it must not touch the state files.
    local pid
    if pid="$(get_running_pid)"; then
        printf '%s|Running|pid=%s\n' "$PROJECT_NAME" "$pid"
        return 0
    fi

    if pid="$(cat "$(watcher_file_for "$PROJECT_NAME")" 2>/dev/null)" && is_pid_alive "$pid"; then
        printf '%s|Stopped|reason=restart-pending\n' "$PROJECT_NAME"
        return 0
    fi

    printf '%s|Stopped\n' "$PROJECT_NAME"
    return 0
}

start_project() {
    local name="$1"
    if ! load_project "$name" >/dev/null; then
        return 1
    fi
    if ! validate_user "$PROJECT_USER"; then
        return 1
    fi

    if [[ -z "$PROJECT_PATH" || ! -d "$PROJECT_PATH" ]]; then
        echo "$PROJECT_NAME|Stopped|reason=path-not-found"
        log_manager "error" "$PROJECT_NAME start failed: path not found ($PROJECT_PATH)"
        return 1
    fi

    if [[ -z "$PROJECT_COMMAND" ]]; then
        echo "$PROJECT_NAME|Stopped|reason=start-command-empty"
        log_manager "error" "$PROJECT_NAME start failed: empty start command"
        return 1
    fi

    local existing_pid
    if existing_pid="$(get_running_pid)"; then
        printf '%s|Running|pid=%s\n' "$PROJECT_NAME" "$existing_pid"
        return 0
    fi

    local log_file pid_file pid
    log_file="$(project_log_file_for "$PROJECT_NAME")"
    pid_file="$(pid_file_for "$PROJECT_NAME")"

    rm -f "$pid_file"
    log_manager "info" "$PROJECT_NAME start requested: $PROJECT_COMMAND"

    # The watcher inherits fd 9, so its first launch happens under the lock held here.
    setsid "$BASH" "$(readlink -f "${BASH_SOURCE[0]}")" _watch "$PROJECT_NAME" >> "$log_file" 2>&1 &

    for _ in {1..50}; do
        [[ -s "$pid_file" ]] && break
        sleep 0.1
    done

    sleep 1
    if pid="$(read_saved_pid)" && is_pid_alive "$pid"; then
        printf '%s|Running|pid=%s\n' "$PROJECT_NAME" "$pid"
        return 0
    fi

    echo "$PROJECT_NAME|Stopped|reason=process-exited"
    log_manager "error" "$PROJECT_NAME start failed: process exited immediately"
    return 1
}

# Starts the loaded project as a child of the watcher and sets LAUNCHED_PID.
launch_project() {
    local log_file run_command
    log_file="$(project_log_file_for "$PROJECT_NAME")"
    run_command="cd $(printf '%q' "$PROJECT_PATH") && exec $PROJECT_COMMAND"

    printf '[%s] [project-manager] starting %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$PROJECT_NAME" >> "$log_file"

    if [[ "$PROJECT_USER" == "root" || -z "$PROJECT_USER" ]]; then
        setsid bash -lc "$run_command" >> "$log_file" 2>&1 9>&- &
    else
        setsid sudo -u "$PROJECT_USER" -- bash -lc "$run_command" >> "$log_file" 2>&1 9>&- &
    fi

    LAUNCHED_PID="$!"
    printf '%s\n' "$LAUNCHED_PID" > "$(pid_file_for "$PROJECT_NAME")"
}

is_current_watcher() {
    [[ "$(cat "$(watcher_file_for "$1")" 2>/dev/null)" == "$$" ]]
}

# Internal: started by start_project, which already holds the lock on the inherited fd 9.
# Launches the project and starts it again whenever it exits without a stop.
watch_project() {
    local name="$1"
    local watcher_file failures=0 delay="$RESTART_DELAY" started uptime waited code pid
    watcher_file="$(watcher_file_for "$name")"
    load_project "$name" >/dev/null || return 1
    printf '%s\n' "$$" > "$watcher_file"

    while true; do
        started="$SECONDS"
        launch_project
        # Keep the lock until the command has replaced its shell, so a stop can recognise it.
        sleep 1
        if ((failures > 0)) && pid="$(get_running_pid)"; then
            log_manager "info" "$name restarted (pid $pid), attempt $failures/$RESTART_MAX"
        fi
        release_lock

        code=0
        wait "$LAUNCHED_PID" || code="$?"
        uptime=$((SECONDS - started))

        acquire_lock
        is_current_watcher "$name" || return 0

        # Children left behind by the crashed process could still hold its port.
        kill -- "-$LAUNCHED_PID" >/dev/null 2>&1 || true
        rm -f "$(pid_file_for "$name")"

        if ((uptime >= RESTART_MAX_DELAY)); then
            failures=0
            delay="$RESTART_DELAY"
        fi

        if ((failures >= RESTART_MAX)); then
            log_manager "error" "$name exited (code $code) after ${uptime}s; giving up after $failures restarts"
            break
        fi

        failures=$((failures + 1))
        delay=$((delay > RESTART_MAX_DELAY ? RESTART_MAX_DELAY : delay))
        log_manager "warning" "$name exited (code $code) after ${uptime}s; restart $failures/$RESTART_MAX in ${delay}s"
        release_lock

        for ((waited = 0; waited < delay; waited++)); do
            sleep 1
            is_current_watcher "$name" || return 0
        done
        delay=$((delay * 2))

        acquire_lock
        is_current_watcher "$name" || return 0

        # The config may have changed while waiting.
        if ! load_project "$name" >/dev/null || ! validate_user "$PROJECT_USER" || [[ -z "$PROJECT_COMMAND" ]]; then
            log_manager "error" "$name not restarted: missing or invalid in $CONFIG_FILE"
            break
        fi
        if get_running_pid >/dev/null; then
            log_manager "warning" "$name not restarted: already running outside the watcher"
            break
        fi
    done

    rm -f "$watcher_file"
}

stop_project() {
    local name="$1"
    if ! load_project "$name" >/dev/null; then
        return 1
    fi

    local pid pid_file log_file
    pid_file="$(pid_file_for "$PROJECT_NAME")"
    log_file="$(project_log_file_for "$PROJECT_NAME")"

    # First, so the watcher does not undo this stop.
    rm -f "$(watcher_file_for "$PROJECT_NAME")"

    if ! pid="$(get_running_pid)"; then
        rm -f "$pid_file"
        printf '%s|Stopped\n' "$PROJECT_NAME"
        return 0
    fi

    if ! saved_pid_matches_project "$pid"; then
        if ! pid="$(find_pid_by_cwd_and_command 2>/dev/null)" || ! is_pid_alive "$pid"; then
            rm -f "$pid_file"
            printf '%s|Stopped\n' "$PROJECT_NAME"
            return 0
        fi
    fi

    log_manager "info" "$PROJECT_NAME stop requested"
    printf '[%s] [project-manager] stopping %s\n' "$(date '+%Y-%m-%d %H:%M:%S')" "$PROJECT_NAME" >> "$log_file"

    # Under sudo the project is not its group's leader, so look the group up: signalling only
    # the found process (e.g. npm) can leave its children running and holding the port.
    local target="$pid" pgid own_pgid
    pgid="$(trim "$(ps -o pgid= -p "$pid" 2>/dev/null || true)")"
    own_pgid="$(trim "$(ps -o pgid= -p "$$" 2>/dev/null || true)")"
    if [[ "$pgid" =~ ^[0-9]+$ && "$pgid" -gt 1 && "$pgid" != "$own_pgid" ]]; then
        target="-$pgid"
    fi

    kill -- "$target" >/dev/null 2>&1 || true

    for _ in {1..15}; do
        if ! kill -0 -- "$target" >/dev/null 2>&1; then
            rm -f "$pid_file"
            printf '%s|Stopped\n' "$PROJECT_NAME"
            return 0
        fi
        sleep 1
    done

    kill -KILL -- "$target" >/dev/null 2>&1 || true
    rm -f "$pid_file"
    printf '%s|Stopped\n' "$PROJECT_NAME"
    return 0
}

restart_project() {
    local name="$1"
    if ! load_project "$name" >/dev/null; then
        return 1
    fi

    if ! stop_project "$name" >/dev/null; then
        return 1
    fi

    if ! start_project "$name" >/dev/null; then
        status_project "$name" || true
        return 1
    fi

    status_project "$name"
}

delete_project() {
    local name="$1"
    if ! load_project "$name" >/dev/null; then
        return 1
    fi
    stop_project "$name" >/dev/null || true
    rm -f "$(pid_file_for "$PROJECT_NAME")"

    if remove_project_from_config "$PROJECT_NAME"; then
        log_manager "info" "$PROJECT_NAME unregistered from config: $CONFIG_FILE"
    else
        log_manager "warning" "$PROJECT_NAME could not be removed from config: $CONFIG_FILE"
        return 1
    fi

    if [[ -n "${PROJECT_PATH:-}" ]]; then
        local base_res target_res
        base_res="$(canonical_path "$PROJECTS_BASE_DIR")"
        target_res="$(canonical_path "$PROJECT_PATH")"

        if [[ -z "$base_res" || -z "$target_res" ]]; then
            log_manager "warning" "$PROJECT_NAME delete aborted: cannot resolve paths ($PROJECTS_BASE_DIR or $PROJECT_PATH)"
        elif [[ "$target_res" == "$base_res" ]]; then
            log_manager "warning" "$PROJECT_NAME delete aborted: target equals base ($target_res)"
        elif [[ "$target_res" == "$base_res"/* && -d "$target_res" ]]; then
            rm -rf -- "$target_res"
            log_manager "info" "$PROJECT_NAME physical directory deleted: $target_res"
        else
            log_manager "warning" "$PROJECT_NAME delete aborted: unsafe or non-contained path ($PROJECT_PATH -> $target_res) not under $base_res"
        fi
    fi

    printf '%s|Deleted\n' "$PROJECT_NAME"
    log_manager "info" "$PROJECT_NAME delete requested: unregistered and workspace cleanup completed"
}

run_for_all() {
    local action="$1"
    local failed=0
    local count=0
    local name

    while IFS= read -r name; do
        [[ -z "$name" ]] && continue
        count=$((count + 1))
        if ! "${action}_project" "$name"; then
            failed=$((failed + 1))
        fi
    done < <(list_project_names)

    if [[ "$count" -eq 0 ]]; then
        echo "No configured projects found."
    fi

    [[ "$failed" -eq 0 ]]
}

main() {
    local action="${1:-}"
    local target="${2:-}"

    case "$action" in
        start|stop|restart)
            acquire_lock
            if [[ -n "$target" ]]; then
                validate_name "$target"
                "${action}_project" "$target"
            else
                run_for_all "$action"
            fi
            ;;
        status)
            if [[ -n "$target" ]]; then
                validate_name "$target"
                status_project "$target"
            else
                run_for_all "status"
            fi
            ;;
        delete)
            [[ -n "$target" ]] || { usage >&2; return 2; }
            acquire_lock
            validate_name "$target"
            delete_project "$target"
            ;;
        _watch)
            watch_project "$target"
            ;;
        clean-path)
            [[ -n "$target" ]] || { usage >&2; return 2; }
            # Only allow cleaning inside the projects base directory to prevent arbitrary deletion
            local base_res target_res
            base_res="$(canonical_path "$PROJECTS_BASE_DIR")"
            target_res="$(canonical_path "$target")"
            if [[ -z "$base_res" || -z "$target_res" ]]; then
                log_manager "warning" "Clean path aborted: cannot resolve paths ($PROJECTS_BASE_DIR or $target)"
            elif [[ "$target_res" == "$base_res" ]]; then
                log_manager "warning" "Clean path aborted: target equals base ($target_res)"
            elif [[ "$target_res" == "$base_res"/* && -d "$target_res" ]]; then
                rm -rf -- "$target_res"
                log_manager "info" "Clean path requested and completed: $target_res"
            else
                log_manager "warning" "Clean path aborted: unsafe or non-contained path ($target -> $target_res) not under $base_res"
            fi
            ;;
        *)
            usage >&2
            return 2
            ;;
    esac
}

# Exit on the same line: a watcher outlives upgrades and must not read on into a replaced script.
main "$@"; exit
