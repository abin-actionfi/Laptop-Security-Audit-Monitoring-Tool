#!/bin/bash

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"
INSTALL_DIR="/opt/laptop-audit"

source "$PROJECT_DIR/lib/common.sh"

require_root

CONFIG_FILE="$PROJECT_DIR/config/audit.conf"
if [ ! -f "$CONFIG_FILE" ]; then
    echo "ERROR: config file not found: $CONFIG_FILE" >&2
    exit 1
fi
# shellcheck source=/dev/null
source "$CONFIG_FILE"

if [ $# -gt 0 ]; then
    echo "ERROR: install.sh takes no arguments. Set AUDIT_SCHEDULE in $CONFIG_FILE" >&2
    exit 1
fi

if [ -z "$AUDIT_SCHEDULE" ]; then
    echo "ERROR: AUDIT_SCHEDULE is not set in $CONFIG_FILE" >&2
    exit 1
fi

if ! systemd-analyze calendar "$AUDIT_SCHEDULE" >/dev/null 2>&1; then
    echo "ERROR: AUDIT_SCHEDULE is not a valid systemd calendar expression: $AUDIT_SCHEDULE" >&2
    echo "Check it with: systemd-analyze calendar '$AUDIT_SCHEDULE'" >&2
    exit 1
fi

if ! [[ "$LOG_KEEP_WEEKS" =~ ^[0-9]+$ ]] || [ "$LOG_KEEP_WEEKS" -lt 1 ]; then
    echo "ERROR: LOG_KEEP_WEEKS in $CONFIG_FILE must be a whole number of 1 or more" >&2
    exit 1
fi

if ! dpkg -s prometheus-node-exporter >/dev/null 2>&1; then
    if ! apt-get install -y prometheus-node-exporter; then
        echo "ERROR: could not install prometheus-node-exporter" >&2
        exit 1
    fi
fi

mkdir -p "$INSTALL_DIR"
rm -rf "${INSTALL_DIR:?}/lib" "${INSTALL_DIR:?}/modules" "${INSTALL_DIR:?}/config"
cp -r "$PROJECT_DIR/lib" "$PROJECT_DIR/modules" "$PROJECT_DIR/config" "$INSTALL_DIR/"
cp "$PROJECT_DIR/audit.sh" "$INSTALL_DIR/"
mkdir -p "$INSTALL_DIR/baseline" "$INSTALL_DIR/logs" "$INSTALL_DIR/reports"

chown -R root:root "$INSTALL_DIR"
chmod 755 "$INSTALL_DIR" "$INSTALL_DIR/audit.sh" "$INSTALL_DIR/lib" "$INSTALL_DIR/modules" "$INSTALL_DIR/config"
chmod 644 "$INSTALL_DIR"/lib/*.sh "$INSTALL_DIR"/modules/*.sh "$INSTALL_DIR"/config/*.conf
chmod 700 "$INSTALL_DIR/baseline" "$INSTALL_DIR/logs" "$INSTALL_DIR/reports"

cat > /etc/systemd/system/laptop-audit.service <<EOF
[Unit]
Description=Laptop security audit

[Service]
Type=oneshot
Environment=PATH=/usr/local/sbin:/usr/local/bin:/usr/sbin:/usr/bin:/sbin:/bin
ExecStart=$INSTALL_DIR/audit.sh
StandardOutput=null
StandardError=append:$INSTALL_DIR/logs/errors.log
EOF

cat > /etc/systemd/system/laptop-audit.timer <<EOF
[Unit]
Description=Run laptop security audit on schedule

[Timer]
OnCalendar=$AUDIT_SCHEDULE
Persistent=true

[Install]
WantedBy=timers.target
EOF

cat > /etc/logrotate.d/laptop-audit <<EOF
$INSTALL_DIR/logs/*.log {
    weekly
    rotate $LOG_KEEP_WEEKS
    compress
    missingok
    notifempty
    create 600 root root
}
EOF

systemctl daemon-reload
systemctl enable --now laptop-audit.timer

echo "Installed to $INSTALL_DIR"
echo "Schedule: $AUDIT_SCHEDULE (runs after next boot if missed)"
systemctl list-timers laptop-audit.timer --no-pager
