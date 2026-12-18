#!/bin/bash

crit_each() {
    local message="$1" item
    while read -r item; do
        [ -n "$item" ] && log_crit "$message: $item"
    done
}

check_admin_accounts() {
    section "ADMIN ACCOUNTS"

    local before="$CRIT_COUNT"
    local group user
    local approved="${APPROVED_ADMINS[*]}"
    local approved_file="/etc/laptop-audit/approved-admins"
    [ -f "$approved_file" ] && approved+=" $(tr '\n' ' ' < "$approved_file")"

    for group in sudo admin; do
        while read -r user; do
            [ -z "$user" ] && continue
            if [[ " $approved " != *" $user "* ]]; then
                log_crit "Unapproved admin (group $group): $user"
            fi
        done <<< "$(getent group "$group" | cut -d: -f4 | tr ',' '\n')"
    done

    crit_each "Extra account with UID 0" <<< "$(awk -F: '$3==0 && $1!="root" {print $1}' /etc/passwd)"
    crit_each "NOPASSWD sudo rule in" <<< "$(grep -rlE '^[^#]*NOPASSWD' /etc/sudoers /etc/sudoers.d/ 2>/dev/null)"
    crit_each "Account with empty password" <<< "$(awk -F: '$2=="" {print $1}' /etc/shadow)"

    if id "$ADMIN_ACCOUNT" >/dev/null 2>&1; then
        if grep -qx "SystemAccount=true" "/var/lib/AccountsService/users/$ADMIN_ACCOUNT" 2>/dev/null; then
            log_ok "$ADMIN_ACCOUNT is hidden from the login screen"
        else
            log_warn "$ADMIN_ACCOUNT is visible on the login screen"
            recommend "Hide the admin account: re-run harden.sh --apply"
        fi
    fi

    if [ "$CRIT_COUNT" -eq "$before" ]; then
        log_ok "Admin accounts match the approved list"
    else
        recommend "Remove unneeded admin rights: gpasswd -d <user> sudo (keep one admin)"
    fi
}

check_firewall_policy() {
    section "FIREWALL POLICY"

    if ! command -v ufw >/dev/null 2>&1; then
        log_warn "ufw is not installed, cannot check the firewall policy"
        return
    fi

    local status policy logging
    status=$(ufw status verbose 2>/dev/null)

    if echo "$status" | grep -q "inactive"; then
        log_warn "Firewall is inactive, policy not checked"
        return
    fi

    policy=$(echo "$status" | awk '/^Default:/ {print $2}')
    logging=$(echo "$status" | awk '/^Logging:/ {print $3}' | tr -d '()')

    if [ "$policy" = "$FIREWALL_DEFAULT_INCOMING" ]; then
        log_ok "Firewall default incoming policy is $policy"
    else
        log_crit "Firewall default incoming policy is ${policy:-unknown}, expected $FIREWALL_DEFAULT_INCOMING"
        recommend "Set the policy: ufw default $FIREWALL_DEFAULT_INCOMING incoming"
    fi

    if [ "$logging" = "$FIREWALL_LOGGING" ]; then
        log_ok "Firewall logging is $logging"
    else
        log_warn "Firewall logging is ${logging:-unknown}, expected $FIREWALL_LOGGING"
        recommend "Set logging: ufw logging $FIREWALL_LOGGING"
    fi
}

check_usb_policy() {
    section "USB POLICY"

    local rules_file="/etc/usbguard/rules.conf"
    local daemon_conf="/etc/usbguard/usbguard-daemon.conf"

    if ! command -v usbguard >/dev/null 2>&1; then
        log_crit "usbguard is not installed, USB devices are unrestricted"
        recommend "Install USB blocking: run harden.sh --apply"
        return
    fi

    if ! systemctl is-active --quiet usbguard; then
        log_crit "usbguard is not running, USB devices are unrestricted"
        recommend "Start USB blocking: systemctl enable --now usbguard"
        return
    fi

    if [ ! -s "$rules_file" ]; then
        log_crit "usbguard is running with no rules in $rules_file"
        recommend "Write the USB rules: run harden.sh --apply"
        return
    fi

    local before="$CRIT_COUNT"
    local implicit class
    local missing=()

    implicit=$(awk -F= '/^ImplicitPolicyTarget=/ {print $2}' "$daemon_conf" 2>/dev/null)
    if [ "$implicit" != "block" ]; then
        log_crit "usbguard ImplicitPolicyTarget is ${implicit:-unset}, unknown devices are not blocked"
        recommend "Set ImplicitPolicyTarget=block in $daemon_conf"
    fi

    for class in "${USB_ALLOWED_CLASSES[@]}"; do
        grep -qF -- "$class" "$rules_file" || missing+=("$class")
    done

    if [ "${#missing[@]}" -gt 0 ]; then
        log_warn "USB rules do not mention: ${missing[*]}"
        recommend "Re-apply the USB rules: run harden.sh --apply"
    fi

    if [ "$CRIT_COUNT" -eq "$before" ] && [ "${#missing[@]}" -eq 0 ]; then
        log_ok "USB blocking is active with the configured device classes"
    fi
}

check_screen_lock() {
    section "SCREEN LOCK"

    local profile="/etc/dconf/profile/user"
    local settings="/etc/dconf/db/local.d/00-harden-screenlock"
    local locks="/etc/dconf/db/local.d/locks/harden-screenlock"
    local compiled="/etc/dconf/db/local"

    if [ ! -f "$profile" ] || ! grep -q "system-db:local" "$profile"; then
        log_crit "dconf profile does not load the system database, screen lock is not enforced"
        recommend "Apply the screen lock policy: run harden.sh --apply"
        return
    fi

    if [ ! -f "$settings" ]; then
        log_crit "Screen lock settings file is missing: $settings"
        recommend "Apply the screen lock policy: run harden.sh --apply"
        return
    fi

    local before="$CRIT_COUNT"
    local idle lock_enabled

    idle=$(awk -F'uint32 ' '/^idle-delay=/ {print $2}' "$settings")
    lock_enabled=$(awk -F= '/^lock-enabled=/ {print $2}' "$settings")

    if [ "$idle" != "$SCREEN_LOCK_IDLE_SECONDS" ]; then
        log_crit "Screen lock idle delay is ${idle:-unset}, expected $SCREEN_LOCK_IDLE_SECONDS"
        recommend "Re-apply the screen lock policy: run harden.sh --apply"
    fi

    if [ "$lock_enabled" != "true" ]; then
        log_crit "Screen lock is not enabled (lock-enabled=${lock_enabled:-unset})"
        recommend "Re-apply the screen lock policy: run harden.sh --apply"
    fi

    if [ ! -s "$locks" ]; then
        log_crit "Screen lock settings are not locked, users can change them"
        recommend "Re-apply the screen lock policy: run harden.sh --apply"
    fi

    if [ ! -f "$compiled" ] || [ "$settings" -nt "$compiled" ]; then
        log_crit "dconf database is missing or older than the settings, the policy is not active"
        recommend "Compile the dconf database: dconf update"
    fi

    if [ "$CRIT_COUNT" -eq "$before" ]; then
        log_ok "Screen locks after $idle seconds idle, settings locked and active"
    fi
}

check_password_policy() {
    section "PASSWORD POLICY"

    local conf="/etc/security/pwquality.conf.d/90-harden.conf"
    local pam="/etc/pam.d/common-password"

    if ! grep -q "pam_pwquality" "$pam" 2>/dev/null; then
        log_crit "PAM does not use pwquality, password rules are not enforced"
        recommend "Install the PAM module: apt install libpam-pwquality"
        return
    fi

    if [ ! -f "$conf" ]; then
        log_crit "Password policy file is missing: $conf"
        recommend "Apply the password policy: run harden.sh --apply"
        return
    fi

    local before="$CRIT_COUNT"
    local pair key expected value
    local checks=(
        "minlen:$PASSWORD_MIN_LENGTH"
        "ucredit:-$PASSWORD_REQUIRE_UPPERCASE"
        "lcredit:-$PASSWORD_REQUIRE_LOWERCASE"
        "dcredit:-$PASSWORD_REQUIRE_NUMBER"
        "ocredit:-$PASSWORD_REQUIRE_SPECIAL"
    )

    for pair in "${checks[@]}"; do
        key="${pair%%:*}"
        expected="${pair##*:}"
        value=$(grep -E "^[[:space:]]*${key}[[:space:]]*=" "$conf" | tail -1 | cut -d= -f2 | tr -d '[:space:]')

        if [ "$value" != "$expected" ]; then
            log_crit "Password policy $key is ${value:-unset}, expected $expected"
        fi
    done

    if [ "$CRIT_COUNT" -eq "$before" ]; then
        log_ok "Password policy enforced: minimum length $PASSWORD_MIN_LENGTH with required character classes"
    else
        recommend "Re-apply the password policy: run harden.sh --apply"
    fi
}

check_disk_encryption() {
    section "DISK ENCRYPTION"

    local root_src chain
    root_src=$(findmnt -no SOURCE / 2>/dev/null)

    if [ -z "$root_src" ]; then
        log_warn "Could not determine the root filesystem device"
        return
    fi

    chain=$(lsblk -no TYPE --inverse "$root_src" 2>/dev/null)

    if echo "$chain" | grep -qx "crypt"; then
        log_ok "Root filesystem is on an encrypted volume"
    else
        log_crit "Root filesystem is not encrypted ($root_src)"
        recommend "Disk encryption must be enabled during installation, it cannot be added later without reinstalling"
    fi
}

check_pending_reboot() {
    section "PENDING REBOOT"

    local flag="/run/reboot-required"
    local pkgs="/run/reboot-required.pkgs"

    if [ ! -f "$flag" ]; then
        log_ok "No reboot is pending"
        return
    fi

    local count=0
    [ -f "$pkgs" ] && count=$(sort -u "$pkgs" | wc -l)

    if grep -q '^linux-' "$pkgs" 2>/dev/null; then
        log_warn "A reboot is pending for $count updated packages, including the kernel"
    else
        log_warn "A reboot is pending for $count updated packages"
    fi

    recommend "Reboot to finish applying updates: reboot"
}

check_cloud_mount() {
    section "CLOUD STORAGE"

    if [ "$CLOUD_MOUNT_EXPECTED" -ne 1 ]; then
        log_ok "No cloud mount expected on this laptop"
        return
    fi

    local -a mounts=() owners=()
    local mp fstype opts uid owner found=0

    while read -r _ mp fstype opts _; do
        [ "$fstype" = "fuse.rclone" ] || continue
        mounts+=("$mp")
        uid="${opts##*user_id=}"
        uid="${uid%%,*}"
        owners+=("$uid")
        found=1
    done < /proc/mounts

    if [ "$found" -eq 0 ]; then
        log_crit "No cloud mount is present, files saved to the redirected folders are not syncing"
        recommend "Start the mount as the employee: systemctl --user status rclone-mount"
        return
    fi

    local i key target matched home dirs_file
    for i in "${!mounts[@]}"; do
        mp="${mounts[$i]}"
        uid="${owners[$i]}"
        owner=$(getent passwd "$uid" | cut -d: -f1)
        home=$(getent passwd "$uid" | cut -d: -f6)

        log_ok "Cloud mount present: $mp (${owner:-uid $uid})"

        dirs_file="$home/.config/user-dirs.dirs"
        [ -f "$dirs_file" ] || continue

        for key in DOCUMENTS DOWNLOAD PICTURES; do
            target=$(grep -E "^XDG_${key}_DIR=" "$dirs_file" 2>/dev/null | tail -1 | cut -d'"' -f2)
            [ -z "$target" ] && continue
            target="${target/\$HOME/$home}"

            matched=0
            case "$target" in "$mp"|"$mp"/*) matched=1 ;; esac

            if [ "$matched" -eq 0 ]; then
                log_warn "${owner:-uid $uid}: XDG_${key}_DIR is outside the cloud mount: $target"
            fi
        done
    done
}
