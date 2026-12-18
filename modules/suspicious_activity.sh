#!/bin/bash

check_world_writable_files() {
    section "WORLD-WRITABLE FILES"

    local results
    results=$(find "${WORLD_WRITABLE_DIRS[@]}" -xdev -type f -perm -0002 -print 2>/dev/null)

    if [ -z "$results" ]; then
        local dirs="${WORLD_WRITABLE_DIRS[*]}"
        log_ok "No world-writable files found in ${dirs// /, }"
        return
    fi

    while read -r file; do
        log_warn "World-writable file: $file"
    done <<< "$results"

    recommend "Remove public write access: chmod o-w <file>"
}

check_suspicious_processes() {
    section "SUSPICIOUS PROCESSES"

    local found=0
    local proc pid exe pattern matched

    for proc in /proc/[0-9]*; do
        pid=${proc##*/}
        exe=$(readlink "$proc/exe" 2>/dev/null)

        matched=0
        for pattern in "${SUSPICIOUS_PROCESS_PATHS[@]}"; do
            # shellcheck disable=SC2053  # unquoted on purpose: $pattern is a glob
            if [[ "$exe" == $pattern ]]; then
                matched=1
                break
            fi
        done

        if [ "$matched" -eq 1 ]; then
            log_warn "Process $pid runs from an unusual location: $exe"
            found=1
        elif [[ "$exe" == *"(deleted)"* ]]; then
            log_warn "Process $pid runs a deleted executable: $exe"
            found=1
        fi
        done

    if [ "$found" -eq 0 ]; then
        log_ok "No suspicious processes found"
    else
        recommend "Investigate processes: ls -l /proc/<PID>/exe and ps -p <PID> -f"
    fi
}

check_scheduled_tasks() {
    section "SCHEDULED TASKS"

    local pattern path line cron_file
    local cron_files=()
    local entries=""
    local cron_args=()

    for pattern in "${CRON_FILES[@]}"; do
        for cron_file in $pattern; do
            if [ -f "$cron_file" ]; then
                cron_files+=("$cron_file")
            fi
        done
    done

    if [ "${#cron_files[@]}" -gt 0 ]; then
        entries=$(grep -hv '^\s*#' "${cron_files[@]}" 2>/dev/null | grep -v '^\s*$')
    fi

    for path in "${SUSPICIOUS_CRON_PATHS[@]}"; do
        cron_args+=(-e "$path")
    done

    if [ -z "$entries" ]; then
        log_ok "No active cron entries found"
    else
        log_ok "$(echo "$entries" | wc -l) active cron entries found (review in report)"
        local bad
        bad=$(echo "$entries" | grep -F "${cron_args[@]}")
        if [ -n "$bad" ]; then
            while read -r line; do
                log_crit "Cron job runs from a temp folder: $line"
            done <<< "$bad"
            recommend "Inspect the cron job and remove it if unknown: crontab -e"
        fi
    fi

    check_system_timers
    check_user_timers
}

check_system_timers() {
    if ! command -v systemctl >/dev/null 2>&1; then
        log_ok "systemctl is unavailable, no systemd timer check possible"
        return
    fi

    local timers unit service exec_line path found=0
    timers=$(systemctl list-timers --no-legend 2>/dev/null | awk 'NF>=2 {print $(NF-1), $NF}')

    if [ -z "$timers" ]; then
        log_ok "No active systemd timers found"
        return
    fi

    log_ok "$(echo "$timers" | wc -l) active systemd timers found (review in report)"

    while read -r unit service; do
        [ -z "$service" ] && continue
        [ "$service" = "-" ] && continue
        exec_line=$(systemctl show -p ExecStart --value "$service" 2>/dev/null)
        [ -z "$exec_line" ] && continue
        for path in "${SUSPICIOUS_CRON_PATHS[@]}"; do
            if [[ "$exec_line" == *"$path"* ]]; then
                log_crit "Timer $unit runs a program from a temp folder: $service"
                found=1
                break
            fi
        done
    done <<< "$timers"

    if [ "$found" -eq 1 ]; then
        recommend "Inspect the timer and remove it if unknown: systemctl cat <timer>"
    fi
}

check_user_timers() {
    local tfile sfile owner name hits pattern path found=0
    local -a timer_files=()

    for pattern in "${USER_UNIT_DIRS[@]}"; do
        for tfile in "$pattern"/*.timer; do
            [ -f "$tfile" ] && timer_files+=("$tfile")
        done
    done

    if [ "${#timer_files[@]}" -eq 0 ]; then
        log_ok "No per-user systemd timers found"
        return
    fi

    log_ok "${#timer_files[@]} per-user systemd timer(s) found (review in report)"

    for tfile in "${timer_files[@]}"; do
        owner=$(stat -c '%U' "$tfile" 2>/dev/null)
        name="${tfile##*/}"
        sfile="${tfile%.timer}.service"

        log_info "User timer: $name (owner: ${owner:-unknown}) at $tfile"

        [ -f "$sfile" ] || continue

        hits=$(grep -hE '^[[:space:]]*Exec' "$sfile" 2>/dev/null)
        [ -z "$hits" ] && continue

        for path in "${SUSPICIOUS_CRON_PATHS[@]}"; do
            if [[ "$hits" == *"$path"* ]]; then
                log_crit "User timer $name (owner: ${owner:-unknown}) runs from a temp folder"
                found=1
                break
            fi
        done
    done

    if [ "$found" -eq 1 ]; then
        recommend "Inspect the user timer and remove it if unknown: cat <path> and the matching .service"
    fi
}
