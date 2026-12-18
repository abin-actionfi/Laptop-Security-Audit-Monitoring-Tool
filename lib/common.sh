#!/bin/bash

OK_COUNT=0
WARN_COUNT=0
CRIT_COUNT=0
RECOMMENDATIONS=()
CRITICALS=()
WARNINGS=()

ALERT_LOG="$PROJECT_DIR/logs/alerts.log"

log_ok() {
    echo "[OK]    $1"
    OK_COUNT=$((OK_COUNT+1))
}

log_warn() {
    echo "[WARN]  $1"
    WARN_COUNT=$((WARN_COUNT+1))
    WARNINGS+=("$1")
    send_alert "WARN" "$1"
}

log_crit() {
    echo "[CRIT]  $1"
    CRIT_COUNT=$((CRIT_COUNT+1))
    CRITICALS+=("$1")
    send_alert "CRIT" "$1"
}

log_info() {
    echo "[INFO]  $1"
}

section() {
    echo ""
    echo "===== $1 ====="
}

recommend() {
    RECOMMENDATIONS+=("$1")
}

print_summary() {
    section "AUDIT SUMMARY"
    echo "OK:        $OK_COUNT"
    echo "WARNINGS:  $WARN_COUNT"
    echo "CRITICAL:  $CRIT_COUNT"

    local item rec
    if [ "${#CRITICALS[@]}" -gt 0 ]; then
        section "CRITICAL FINDINGS"
        for item in "${CRITICALS[@]}"; do
            echo "- $item"
        done
    fi

    if [ "${#RECOMMENDATIONS[@]}" -gt 0 ]; then
        section "RECOMMENDATIONS"
        local i=1
        for rec in "${RECOMMENDATIONS[@]}"; do
            echo "$i. $rec"
            i=$((i + 1))
        done
    fi
}

send_alert() {
    local level="$1"
    local message="$2"

    mkdir -p "$(dirname "$ALERT_LOG")"
    echo "$(date '+%d-%m-%Y %H:%M:%S') [$level] $message" >> "$ALERT_LOG"
}

require_root() {
    if [ "$EUID" -ne 0 ]; then
        echo "ERROR: Run this tool as root" >&2
        exit 1
    fi
}

write_metrics() {
    local file="$1"
    local host msg
    host="$(hostname)"

    [ -d "$(dirname "$file")" ] || return 0

    {
        echo "laptop_audit_ok_count $OK_COUNT"
        echo "laptop_audit_warn_count $WARN_COUNT"
        echo "laptop_audit_crit_count $CRIT_COUNT"
        echo "laptop_audit_last_run_timestamp_seconds $(date +%s)"

        for msg in "${CRITICALS[@]}"; do
            msg="${msg//\\/\\\\}"
            msg="${msg//\"/\\\"}"
            echo "laptop_audit_finding{level=\"CRIT\",host=\"$host\",message=\"$msg\"} 1"
        done

        for msg in "${WARNINGS[@]}"; do
            msg="${msg//\\/\\\\}"
            msg="${msg//\"/\\\"}"
            echo "laptop_audit_finding{level=\"WARN\",host=\"$host\",message=\"$msg\"} 1"
        done
    } > "$file.tmp"

    chmod 644 "$file.tmp"
    mv "$file.tmp" "$file"
}
