#!/bin/bash

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"

source "$PROJECT_DIR/lib/common.sh"

if [ "$EUID" -eq 0 ]; then
	echo "ERROR: run this as the employee, not with sudo" >&2
	exit 1
fi

CLIENT_ID=""
CLIENT_SECRET=""
REMOTE="gdrive"
UPSTREAMS=()
COMBINE="work"
MOUNT_POINT="$HOME/Drive"
SERVICE_NAME="rclone-mount"
REDIRECT=0
XDG_BASE=""

while [ $# -gt 0 ]; do
	case "$1" in
		--client-id) CLIENT_ID="${2:-}"; shift ;;
		--client-secret) CLIENT_SECRET="${2:-}"; shift ;;
		--remote) REMOTE="${2:-}"; shift ;;
		--upstream) UPSTREAMS+=("${2:-}"); shift ;;
		--combine) COMBINE="${2:-}"; shift ;;
		--mount-point) MOUNT_POINT="${2:-}"; shift ;;
		--redirect-folders) REDIRECT=1 ;;
		--xdg-base) XDG_BASE="${2:-}"; shift ;;
		*) echo "ERROR: unknown option: $1" >&2; exit 1 ;;
	esac
	shift
done

if [ -z "$CLIENT_ID" ] || [ -z "$CLIENT_SECRET" ]; then
	echo "ERROR: --client-id and --client-secret are required" >&2
	exit 1
fi

if ! command -v rclone >/dev/null 2>&1; then
	echo "ERROR: rclone is not installed, run harden.sh first" >&2
	exit 1
fi

# --- 1. the Google Drive remote ---

if rclone listremotes | grep -qx "$REMOTE:"; then
	log_info "cloud: remote $REMOTE already exists, leaving it alone"
else
	log_info "cloud: creating remote $REMOTE, a browser will open for sign-in"

	if ! rclone config create "$REMOTE" drive \
		client_id="$CLIENT_ID" \
		client_secret="$CLIENT_SECRET" \
		scope=drive; then
		log_info "cloud: failed to create the remote"
		exit 1
	fi
fi

if rclone about "$REMOTE": >/dev/null 2>&1; then
	log_info "cloud: $REMOTE is connected"
	rclone about "$REMOTE":
else
	log_info "cloud: $REMOTE is not working, check the sign-in"
	exit 1
fi

# --- 2. the combined view ---

if [ "${#UPSTREAMS[@]}" -eq 0 ]; then
	log_info "cloud: no --upstream given, mounting $REMOTE directly"
else
	for up in "${UPSTREAMS[@]}"; do
		case "$up" in
			*=*) ;;
			*) echo "ERROR: --upstream must be NAME=remote:path, got: $up" >&2; exit 1 ;;
		esac
		case "${up%%=*}" in
			*" "*) echo "ERROR: an upstream name cannot contain a space: $up" >&2; exit 1 ;;
		esac
	done

	if rclone listremotes | grep -qx "$COMBINE:"; then
		log_info "cloud: remote $COMBINE already exists, leaving it alone"
	else
		if ! rclone config create "$COMBINE" combine upstreams="${UPSTREAMS[*]}"; then
			log_info "cloud: failed to create the combined remote"
			exit 1
		fi
	fi

	if rclone lsd "$COMBINE": >/dev/null 2>&1; then
		log_info "cloud: $COMBINE is ready"
		rclone lsd "$COMBINE":
	else
		log_info "cloud: $COMBINE is not working"
		exit 1
	fi
fi

# --- 3. the mount service ---

MOUNT_REMOTE="$REMOTE"
[ "${#UPSTREAMS[@]}" -gt 0 ] && MOUNT_REMOTE="$COMBINE"

mkdir -p "$MOUNT_POINT"
mkdir -p "$HOME/.config/systemd/user"

cat > "$HOME/.config/systemd/user/$SERVICE_NAME.service" <<EOF
[Unit]
Description=rclone mount of $MOUNT_REMOTE
AssertPathIsDirectory=$MOUNT_POINT

[Service]
Type=notify
ExecStart=/usr/bin/rclone mount $MOUNT_REMOTE: $MOUNT_POINT --vfs-cache-mode full
ExecStop=/bin/fusermount -u $MOUNT_POINT
Restart=on-failure
RestartSec=10

[Install]
WantedBy=default.target
EOF

systemctl --user daemon-reload
systemctl --user enable "$SERVICE_NAME.service" >/dev/null 2>&1
systemctl --user restart "$SERVICE_NAME.service"

sleep 3

if mountpoint -q "$MOUNT_POINT"; then
	log_info "cloud: $MOUNT_REMOTE is mounted at $MOUNT_POINT and will start at login"
	ls "$MOUNT_POINT"
else
	log_info "cloud: the mount did not come up, check: systemctl --user status $SERVICE_NAME"
	exit 1
fi

# --- 4. point the user folders at the mount ---

if [ "$REDIRECT" -ne 1 ]; then
	log_info "cloud: --redirect-folders not given, user folders unchanged"
	exit 0
fi

[ -z "$XDG_BASE" ] && XDG_BASE="$MOUNT_POINT"

XDG_DIRS=(
	"DOCUMENTS:Documents"
	"DOWNLOAD:Downloads"
	"PICTURES:Pictures"
)

DIRS_FILE="$HOME/.config/user-dirs.dirs"
touch "$DIRS_FILE"
cp -p "$DIRS_FILE" "$DIRS_FILE.bak"

for pair in "${XDG_DIRS[@]}"; do
	name="${pair%%:*}"
	folder="${pair##*:}"

	if ! mkdir -p "$XDG_BASE/$folder"; then
		log_info "cloud: cannot create $XDG_BASE/$folder, folders unchanged"
		cp -p "$DIRS_FILE.bak" "$DIRS_FILE"
		exit 1
	fi

	if grep -q "^XDG_${name}_DIR=" "$DIRS_FILE"; then
		sed -i "s|^XDG_${name}_DIR=.*|XDG_${name}_DIR=\"$XDG_BASE/$folder\"|" "$DIRS_FILE"
	else
		echo "XDG_${name}_DIR=\"$XDG_BASE/$folder\"" >> "$DIRS_FILE"
	fi

	log_info "cloud: $name now points at $XDG_BASE/$folder"
done

printf 'enabled=False\n' > "$HOME/.config/user-dirs.conf"

log_info "cloud: user folders redirected, log out and back in for the Files sidebar to update"
