#!/bin/bash

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"

source "$PROJECT_DIR/lib/common.sh"
source "$PROJECT_DIR/modules/system_info.sh"
source "$PROJECT_DIR/modules/suspicious_activity.sh"
source "$PROJECT_DIR/modules/integrity.sh"
source "$PROJECT_DIR/modules/hardening.sh"

require_root

CONFIG_FILE="$PROJECT_DIR/config/audit.conf"
if [ ! -f "$CONFIG_FILE" ]; then
    echo "ERROR: config file not found: $CONFIG_FILE" >&2
    exit 1
fi

HARDEN_CONFIG="$PROJECT_DIR/config/harden.conf"
if [ ! -f "$HARDEN_CONFIG" ]; then
    echo "ERROR: config file not found: $HARDEN_CONFIG" >&2
    exit 1
fi

# shellcheck source=/dev/null
source "$HARDEN_CONFIG"

# shellcheck source=/dev/null
source "$CONFIG_FILE"

if [ "$1" = "--rebaseline" ]; then
    rebaseline_integrity
    exit 0
fi

REPORT_FILE="$PROJECT_DIR/reports/audit_$(date +%d-%m-%Y_%H-%M-%S).txt"

echo "LAPTOP SECURITY AUDIT TOOL"

mkdir -p "$PROJECT_DIR/reports"

find "$PROJECT_DIR/reports" -name 'audit_*.txt' -mtime +"$REPORT_KEEP_DAYS" -delete

{
check_system
check_resources
check_firewall
check_ssh
check_updates
check_ports
check_services
check_world_writable_files
check_hidden_executables
check_suspicious_processes
check_system_cron
check_integrity
check_admin_accounts
check_firewall_policy
check_usb_policy
check_screen_lock
check_password_policy
check_disk_encryption
check_pending_reboot

print_summary

write_metrics "$METRICS_FILE" "$(basename "$REPORT_FILE")"

echo ""
echo "Audit Completed!"
} | tee "$REPORT_FILE"

