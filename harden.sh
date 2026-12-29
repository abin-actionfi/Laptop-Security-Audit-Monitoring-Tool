#!/bin/bash

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"

source "$PROJECT_DIR/lib/common.sh"

require_root

CONFIG_FILE="$PROJECT_DIR/config/harden.conf"
if [ ! -f "$CONFIG_FILE" ]; then
    echo "ERROR: config file not found: $CONFIG_FILE" >&2
    exit 1
fi
# shellcheck source=/dev/null
source "$CONFIG_FILE"

APPLY=0
ADMIN_PASSWORD=""
KEEP_SUDO=()
while [ $# -gt 0 ]; do
	case "$1" in
		--apply) APPLY=1 ;;
		--keep-sudo) KEEP_SUDO+=("${2:-}"); shift ;;
		--admin-password)
			echo "ERROR: --admin-password has been removed so the password never lands in shell history." >&2
			echo "       harden.sh now asks for it when it needs one." >&2
			exit 1 ;;
		*) echo "ERROR: unknown option: $1" >&2; exit 1 ;;
	esac
	shift
done

if [ "$APPLY" -eq 1 ]; then
    log_info "mode: apply"
else
    log_info "mode: dry run"
fi

ask_admin_password() {
    [ "$APPLY" -eq 1 ] || return 0

    if id "$ADMIN_ACCOUNT" >/dev/null 2>&1 \
        && [ "$(passwd -S "$ADMIN_ACCOUNT" | cut -d' ' -f2)" = "P" ]; then
        log_info "accounts: $ADMIN_ACCOUNT already has a password, not asking for one"
        return 0
    fi

    if [ ! -t 0 ]; then
        log_info "accounts: $ADMIN_ACCOUNT needs a password and there is no terminal to ask for it"
        log_info "accounts: nothing was changed"
        exit 1
    fi

    local confirm
    read -rsp "Password for $ADMIN_ACCOUNT: " ADMIN_PASSWORD; echo >&2
    read -rsp "Same password again: " confirm; echo >&2

    if [ "$ADMIN_PASSWORD" != "$confirm" ]; then
        log_info "accounts: the two passwords do not match"
        log_info "accounts: nothing was changed"
        exit 1
    fi
}

validate_admin_password() {
    [ -z "$ADMIN_PASSWORD" ] && return 0

    local -a problems=()
    local problem

    if [ "${#ADMIN_PASSWORD}" -lt "$PASSWORD_MIN_LENGTH" ]; then
        problems+=("shorter than $PASSWORD_MIN_LENGTH characters")
    fi

    if [ "$PASSWORD_REQUIRE_UPPERCASE" -eq 1 ] && [[ "$ADMIN_PASSWORD" != *[[:upper:]]* ]]; then
        problems+=("no uppercase letter")
    fi

    if [ "$PASSWORD_REQUIRE_LOWERCASE" -eq 1 ] && [[ "$ADMIN_PASSWORD" != *[[:lower:]]* ]]; then
        problems+=("no lowercase letter")
    fi

    if [ "$PASSWORD_REQUIRE_NUMBER" -eq 1 ] && [[ "$ADMIN_PASSWORD" != *[[:digit:]]* ]]; then
        problems+=("no number")
    fi

    if [ "$PASSWORD_REQUIRE_SPECIAL" -eq 1 ] && [[ "$ADMIN_PASSWORD" != *[^[:alnum:]]* ]]; then
        problems+=("no special character")
    fi

    # pwquality rejects this too, so catch it here rather than let chpasswd
    # print BAD PASSWORD after we have said the password is fine.
    if [[ "${ADMIN_PASSWORD,,}" == *"${ADMIN_ACCOUNT,,}"* ]]; then
        problems+=("contains the account name \"$ADMIN_ACCOUNT\"")
    fi

    if [ "${#problems[@]}" -gt 0 ]; then
        log_info "accounts: the admin password does not meet the policy in $CONFIG_FILE"
        for problem in "${problems[@]}"; do
            log_info "accounts:   - $problem"
        done
        log_info "accounts: nothing was changed"
        exit 1
    fi

    log_info "accounts: the admin password meets the policy"
}

harden_firewall() {
    local tag="harden.sh"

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

    local old_rules num
    old_rules=$(ufw status numbered 2>/dev/null \
        | grep -F "# $tag" \
        | sed -E 's/^\[[[:space:]]*([0-9]+)\].*/\1/' \
        | sort -rn)

    if [ -n "$old_rules" ]; then
        if [ "$APPLY" -eq 1 ]; then
            for num in $old_rules; do
                if ufw --force delete "$num" >/dev/null 2>&1; then
                    log_info "firewall: removed previous rule $num"
                else
                    log_info "firewall: could not remove previous rule $num"
                    return 1
                fi
            done
        else
            log_info "firewall: WOULD remove $(echo "$old_rules" | wc -l) previous rule(s) tagged $tag"
        fi
    fi

    local rule
    local -a rule_args

    for rule in "${FIREWALL_ALLOW_RULES[@]}"; do
        [ -z "$rule" ] && continue

        if [ "$APPLY" -eq 1 ]; then
            read -ra rule_args <<< "$rule"
            if ufw allow "${rule_args[@]}" comment "$tag"; then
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

harden_updates() {
	local conf="/etc/apt/apt.conf.d/20auto-upgrades"

	if [ "$APPLY" -ne 1 ]; then
		log_info "updates: WOULD make sure security updates install automatically every day"
		return 0
	fi

	if ! dpkg -s unattended-upgrades >/dev/null 2>&1; then
		if ! apt-get install -y unattended-upgrades; then
			log_info "updates: failed to install unattended-upgrades"
			return 1
		fi
	fi

	printf 'APT::Periodic::Update-Package-Lists "1";\nAPT::Periodic::Unattended-Upgrade "1";\n' > "$conf"
	systemctl enable --now apt-daily.timer apt-daily-upgrade.timer >/dev/null 2>&1

	log_info "updates: security updates will install automatically every day"
}

harden_firmware() {
    if [ "$APPLY" -ne 1 ]; then
        log_info "firmware: WOULD check for firmware updates regularly (installing stays manual)"
        return 0
    fi

    if ! command -v fwupdmgr >/dev/null 2>&1; then
        if ! apt-get install -y fwupd; then
            log_info "firmware: failed to install fwupd"
            return 1
        fi
    fi

    systemctl enable --now fwupd-refresh.timer >/dev/null 2>&1
    log_info "firmware: firmware updates are checked regularly, installing stays manual"
}

harden_lockout() {
    local configs="/usr/share/pam-configs"

    if [ "$APPLY" -ne 1 ]; then
        log_info "lockout: WOULD lock an account for $LOCKOUT_SECONDS seconds after $LOCKOUT_ATTEMPTS wrong passwords"
        return 0
    fi

    if [ "$LOCKOUT_SECONDS" -le 0 ]; then
        log_info "lockout: LOCKOUT_SECONDS must be above 0, or a locked admin account can never be unlocked"
        return 1
    fi

    printf 'deny = %s\nunlock_time = %s\n' "$LOCKOUT_ATTEMPTS" "$LOCKOUT_SECONDS" > /etc/security/faillock.conf

    cat > "$configs/faillock" <<'PAM'
Name: Enable pam_faillock to deny access
Default: yes
Priority: 0
Auth-Type: Primary
Auth:
	[default=die] pam_faillock.so authfail
PAM

    cat > "$configs/faillock_notify" <<'PAM'
Name: Notify of failed login attempts and reset count upon success
Default: yes
Priority: 1024
Auth-Type: Primary
Auth:
	requisite pam_faillock.so preauth
Account-Type: Primary
Account:
	required pam_faillock.so
PAM

    if DEBIAN_FRONTEND=noninteractive pam-auth-update --enable faillock faillock_notify; then
        log_info "lockout: accounts lock for $LOCKOUT_SECONDS seconds after $LOCKOUT_ATTEMPTS wrong passwords"
    else
        log_info "lockout: pam-auth-update failed, check /etc/pam.d/common-auth before logging out"
        return 1
    fi
}

harden_cloud_tools() {
    local have deb tmp url="https://downloads.rclone.org/$RCLONE_VERSION"

    if ! dpkg -s fuse3 >/dev/null 2>&1; then
        if [ "$APPLY" -ne 1 ]; then
            log_info "cloud: WOULD install fuse3"
        elif ! apt-get install -y fuse3; then
            log_info "cloud: failed to install fuse3"
            return 1
        fi
    fi

    have="$(rclone version 2>/dev/null | head -1)"
    have="${have#rclone }"
    have="${have%%-*}"
    if [ -n "$have" ] && [ "$(printf '%s\n' "$RCLONE_VERSION" "$have" | sort -V | head -1)" = "$RCLONE_VERSION" ]; then
        log_info "cloud: rclone $have already installed"
        return 0
    fi

    if [ "$APPLY" -ne 1 ]; then
        log_info "cloud: WOULD install rclone $RCLONE_VERSION from rclone.org"
        return 0
    fi

    if ! command -v curl >/dev/null 2>&1 && ! apt-get install -y curl; then
        log_info "cloud: failed to install curl, rclone not installed"
        return 1
    fi

    deb="rclone-$RCLONE_VERSION-linux-$(dpkg --print-architecture).deb"
    tmp="$(mktemp -d)"

    if ! curl -fsSL -o "$tmp/$deb" "$url/$deb" || ! curl -fsSL -o "$tmp/SHA256SUMS" "$url/SHA256SUMS"; then
        log_info "cloud: failed to download rclone $RCLONE_VERSION"
        rm -rf "$tmp"
        return 1
    fi

    if ! (cd "$tmp" && awk -v f="$deb" '$2 == f' SHA256SUMS | sha256sum -c --status -); then
        log_info "cloud: the rclone download does not match its checksum, not installing it"
        rm -rf "$tmp"
        return 1
    fi

    if ! apt-get install -y "$tmp/$deb"; then
        log_info "cloud: failed to install rclone $RCLONE_VERSION"
        rm -rf "$tmp"
        return 1
    fi

    rm -rf "$tmp"
    log_info "cloud: installed rclone $RCLONE_VERSION"
}

harden_admin() {
    local -a members
    local member
    local approved_file="/etc/laptop-audit/approved-admins"
    local recorded=""

    [ -f "$approved_file" ] && recorded=$(tr '\n' ' ' < "$approved_file")

    if [ "$APPLY" -ne 1 ]; then
        local -a keep=("$ADMIN_ACCOUNT" "${KEEP_SUDO[@]}")
        log_info "accounts: WOULD keep sudo for ${keep[*]} and remove everyone else"
        log_info "accounts: WOULD hide $ADMIN_ACCOUNT from the login screen and the user list"
        return 0
    fi

    if ! id "$ADMIN_ACCOUNT" >/dev/null 2>&1; then
        adduser --disabled-password --gecos "" "$ADMIN_ACCOUNT"
    fi
    usermod -aG sudo "$ADMIN_ACCOUNT"

    # Hide the account from the GDM greeter and Settings > Users. It can still
    # be used from "Not listed?", from a terminal, and with sudo.
    mkdir -p /var/lib/AccountsService/users
    printf '[User]\nSystemAccount=true\n' > "/var/lib/AccountsService/users/$ADMIN_ACCOUNT"
    chmod 600 "/var/lib/AccountsService/users/$ADMIN_ACCOUNT"
    systemctl try-restart accounts-daemon >/dev/null 2>&1
    log_info "accounts: $ADMIN_ACCOUNT hidden from the login screen"

    if [ -n "$ADMIN_PASSWORD" ]; then
        echo "$ADMIN_ACCOUNT:$ADMIN_PASSWORD" | chpasswd
        unset ADMIN_PASSWORD
    fi

    if [ "$(passwd -S "$ADMIN_ACCOUNT" | cut -d' ' -f2)" != "P" ]; then
        log_info "accounts: $ADMIN_ACCOUNT has no usable password, nobody removed from sudo"
        log_info "accounts: run harden.sh --apply again to set one"
        return 1
    fi

    IFS=, read -ra members <<< "$(getent group sudo | cut -d: -f4)"
    for member in "${members[@]}"; do
        [ "$member" = "$ADMIN_ACCOUNT" ] && continue

        if [[ " ${KEEP_SUDO[*]} " == *" $member "* ]]; then
            log_info "accounts: $member keeps sudo"
            continue
        fi

        if [[ " $recorded " == *" $member "* ]]; then
            log_crit "accounts: $member was a recorded admin and was not passed with --keep-sudo"
        fi

        gpasswd -d "$member" sudo
        log_info "accounts: removed $member from sudo"
    done

    mkdir -p "$(dirname "$approved_file")"
    printf '%s\n' "$ADMIN_ACCOUNT" "${KEEP_SUDO[@]}" > "$approved_file"
    chmod 644 "$approved_file"
    log_info "accounts: recorded approved admins in $approved_file"
}

ask_admin_password
validate_admin_password

FAILED=()
for step in harden_firewall harden_usb harden_screenlock harden_passwords harden_updates \
    harden_firmware harden_lockout harden_cloud_tools harden_admin; do
    "$step" || FAILED+=("${step#harden_}")
done

if [ "${#FAILED[@]}" -gt 0 ]; then
    log_info "summary: ${#FAILED[@]} step(s) failed: ${FAILED[*]}. See the lines above"
    exit 1
fi
if [ "$APPLY" -eq 1 ]; then
    log_info "summary: all steps completed"
else
    log_info "summary: dry run finished, nothing was changed"
fi
