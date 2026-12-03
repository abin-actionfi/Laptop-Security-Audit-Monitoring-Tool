#!/bin/bash

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"

source "$PROJECT_DIR/lib/common.sh"

require_root

CONFIG_FILE="$PROJECT_DIR/config/harden.conf"
if [ ! -f "$CONFIG_FILE" ]; then
    echo "ERROR: config file not found: $CONFIG_FILE" >&2
    exit 1
fi
source "$CONFIG_FILE"

APPLY=0
if [ "$1" = "--apply" ]; then
    APPLY=1
fi

if [ "$APPLY" -eq 1 ]; then
    log_info "mode: apply"
else
    log_info "mode: dry run"
fi

harden_firewall() {
    if ! command -v ufw >/dev/null 2>&1; then
        log_info "firewall: ufw is not installed"
        return 1
    fi

    if [ "$APPLY" -eq 1 ]; then
        ufw default "$FIREWALL_DEFAULT_INCOMING" incoming
        ufw logging "$FIREWALL_LOGGING"
        log_info "firewall: default incoming set to $FIREWALL_DEFAULT_INCOMING, logging set to $FIREWALL_LOGGING"
    else
        log_info "firewall: WOULD set default incoming to $FIREWALL_DEFAULT_INCOMING and logging to $FIREWALL_LOGGING"
    fi

    local rule
    local -a rule_args

    for rule in "${FIREWALL_ALLOW_RULES[@]}"; do
        [ -z "$rule" ] && continue

        if [ "$APPLY" -eq 1 ]; then
            read -ra rule_args <<< "$rule"
            if ufw allow "${rule_args[@]}"; then
                log_info "firewall: allowed $rule"
            else
                log_info "firewall: failed to add rule: $rule, not enabling"
                return 1
            fi
        else
            log_info "firewall: WOULD allow $rule"
        fi
    done

    if ufw status | grep -q "inactive"; then
        if command -v sshd >/dev/null 2>&1 || systemctl is-active --quiet ssh; then
            if ! printf '%s\n' "${FIREWALL_ALLOW_RULES[@]}" | grep -q "port 22"; then
                log_info "firewall: SSH server found but no rule allows port 22, not enabling"
                return 1
            fi
        fi

        if [ "$APPLY" -eq 1 ]; then
            ufw --force enable
            log_info "firewall: enabled ufw"
        else
            log_info "firewall: WOULD enable ufw"
        fi
    else
        log_info "firewall: ufw already active, no change"
    fi
}

harden_usb() {
    local rules_file="/etc/usbguard/rules.conf"
    local rule="allow with-interface match-all { ${USB_ALLOWED_CLASSES[*]} }"

    if [ "$APPLY" -ne 1 ]; then
        log_info "usb: WOULD allow only these classes: ${USB_ALLOWED_CLASSES[*]}"
        return 0
    fi

    if ! command -v usbguard >/dev/null 2>&1; then
        apt-get install -y usbguard
    fi

    if ! usbguard-rule-parser "$rule" >/dev/null 2>&1; then
        log_info "usb: rule failed the parser check, nothing changed"
        return 1
    fi

    cp -p "$rules_file" "$rules_file.bak" 2>/dev/null
    printf '# Written by harden.sh\n%s\n' "$rule" > "$rules_file"
    chmod 600 "$rules_file"

    systemctl enable usbguard >/dev/null 2>&1
    systemctl restart usbguard

    if systemctl is-active --quiet usbguard; then
        log_info "usb: rule written, usbguard restarted"
    else
        log_info "usb: usbguard is not running, restore $rules_file.bak"
        return 1
    fi
}

harden_screenlock() {
    local db_dir="/etc/dconf/db/local.d"
    local profile="/etc/dconf/profile/user"

    if [ "$APPLY" -ne 1 ]; then
        log_info "screenlock: WOULD lock the screen after $SCREEN_LOCK_IDLE_SECONDS seconds idle and lock these settings"
        return 0
    fi

    if [ ! -f "$profile" ]; then
        printf 'user-db:user\nsystem-db:local\n' > "$profile"
    elif ! grep -q "system-db:local" "$profile"; then
        log_info "screenlock: $profile exists without system-db:local, not changing it"
        return 1
    fi

    mkdir -p "$db_dir/locks"

    cat > "$db_dir/00-harden-screenlock" <<EOF
[org/gnome/desktop/session]
idle-delay=uint32 $SCREEN_LOCK_IDLE_SECONDS

[org/gnome/desktop/screensaver]
lock-enabled=true
lock-delay=uint32 0
EOF

    cat > "$db_dir/locks/harden-screenlock" <<EOF
/org/gnome/desktop/session/idle-delay
/org/gnome/desktop/screensaver/lock-enabled
/org/gnome/desktop/screensaver/lock-delay
EOF

    if dconf update; then
        log_info "screenlock: lock after $SCREEN_LOCK_IDLE_SECONDS seconds idle, settings locked"
    else
        log_info "screenlock: dconf update failed"
        return 1
    fi
}

harden_passwords() {
    local conf_dir="/etc/security/pwquality.conf.d"

    if [ "$APPLY" -ne 1 ]; then
        log_info "passwords: WOULD require minimum length $PASSWORD_MIN_LENGTH and configured character requirements"
        return 0
    fi

    mkdir -p "$conf_dir"

    cat > "$conf_dir/90-harden.conf" <<EOF

minlen = $PASSWORD_MIN_LENGTH
ucredit = -$PASSWORD_REQUIRE_UPPERCASE
lcredit = -$PASSWORD_REQUIRE_LOWERCASE
dcredit = -$PASSWORD_REQUIRE_NUMBER
ocredit = -$PASSWORD_REQUIRE_SPECIAL
EOF

    log_info "passwords: minimum length and character requirements configured"
}

harden_firewall
harden_usb
harden_screenlock
harden_passwords
