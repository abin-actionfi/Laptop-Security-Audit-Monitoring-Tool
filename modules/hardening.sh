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

    if [ "$CRIT_COUNT" -eq "$before" ]; then
        log_ok "Admin accounts match the approved list"
    else
        recommend "Remove unneeded admin rights: gpasswd -d <user> sudo (keep one IT admin)"
    fi
}
