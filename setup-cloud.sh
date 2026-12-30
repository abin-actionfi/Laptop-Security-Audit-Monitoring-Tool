#!/bin/bash

PROJECT_DIR="$(cd "$(dirname "$0")" && pwd)"

source "$PROJECT_DIR/lib/common.sh"
source "$PROJECT_DIR/config/cloud.conf"

if [ "$EUID" -eq 0 ]; then
	echo "ERROR: run this as the employee, not with sudo" >&2
	exit 1
fi

if ! systemctl --user show-environment >/dev/null 2>&1; then
	echo "ERROR: cannot reach this user's systemd, run this from the employee's own desktop login, not through su or sudo" >&2
	exit 1
fi

REMOTE="employees"
SHARED_REMOTE="shared"
MOUNT_CMD="$HOME/.local/bin/cloud-mount"
APP_CMD="$HOME/.local/bin/shared-drives"
APP_ENTRY="$HOME/.local/share/applications/shared-drives.desktop"
APP_ICON="$HOME/.local/share/icons/shared-drives.png"
NAME="cloud-sync"
SYNC_SCRIPT="$HOME/.local/bin/$NAME"
STATE_DIR="$HOME/.local/state/$NAME"
UNIT_DIR="$HOME/.config/systemd/user"
MIN_RCLONE="1.66.0"

# --force: no limit on how many files one run may delete.
# Anything rclone deletes in Drive goes to Drive's trash for 30 days.
BISYNC_FLAGS=(
	--resilient --recover
	--force
	--conflict-resolve newer
	--max-lock 2m
	--create-empty-src-dirs
	--exclude "*.part" --exclude "*.crdownload"
	--exclude "~\$*" --exclude ".~lock.*#"
)

REMOVE=0

while [ $# -gt 0 ]; do
	case "$1" in
		--remove) REMOVE=1 ;;
		*) echo "ERROR: unknown option: $1" >&2; exit 1 ;;
	esac
	shift
done

# --- --remove: undo everything this script set up, keep all files ---

if [ "$REMOVE" -eq 1 ]; then
	while IFS=$'\t' read -r mount_name _; do
		"$PROJECT_DIR/cloud-mount" remove "$mount_name"
	done < <("$PROJECT_DIR/cloud-mount" list)
	rm -f "$MOUNT_CMD" "$APP_CMD" "$APP_ENTRY" "$APP_ICON"
	systemctl --user disable --now "$NAME.timer" >/dev/null 2>&1
	rm -f "$UNIT_DIR/$NAME.timer" "$UNIT_DIR/$NAME.service" "$SYNC_SCRIPT"
	systemctl --user daemon-reload
	rm -rf "$STATE_DIR"
	if command -v rclone >/dev/null 2>&1; then
		for remote in "$REMOTE" "$SHARED_REMOTE"; do
			rclone listremotes | grep -qx "$remote:" && rclone config delete "$remote"
		done
	fi
	log_info "cloud: sync stopped and removed, files on the laptop and in Drive were not touched"
	exit 0
fi

# --- checks ---

if ! command -v rclone >/dev/null 2>&1; then
	echo "ERROR: rclone is not installed, run harden.sh first" >&2
	exit 1
fi

version="$(rclone version | head -1)"
version="${version#rclone v}"
version="${version%%-*}"
if [ "$(printf '%s\n' "$MIN_RCLONE" "$version" | sort -V | head -1)" != "$MIN_RCLONE" ]; then
	echo "ERROR: rclone $version is too old for bisync, $MIN_RCLONE or newer is needed" >&2
	exit 1
fi

if [ "${#SYNC_FOLDERS[@]}" -eq 0 ]; then
	echo "ERROR: SYNC_FOLDERS in config/cloud.conf is empty" >&2
	exit 1
fi

for folder in "${SYNC_FOLDERS[@]}"; do
	case "$folder" in
		""|.*|*/*) echo "ERROR: not a folder name in your home folder: '$folder'" >&2; exit 1 ;;
	esac
done

if ! [[ "$SYNC_EVERY_MINUTES" =~ ^[0-9]+$ ]] || [ "$SYNC_EVERY_MINUTES" -lt 1 ] || [ "$SYNC_EVERY_MINUTES" -gt 59 ]; then
	echo "ERROR: SYNC_EVERY_MINUTES in config/cloud.conf must be 1 to 59" >&2
	exit 1
fi

# --- 1. the connection to the employee's folder in Employees ---

if rclone listremotes | grep -qx "$REMOTE:"; then
	if ! rclone config show "$REMOTE" | grep -q '^root_folder_id = .'; then
		echo "ERROR: $REMOTE exists but is not locked to one folder, remove it with --remove and run again" >&2
		exit 1
	fi
	log_info "cloud: $REMOTE already exists, leaving it alone"
else
	if [ ! -t 0 ]; then
		echo "ERROR: there is no terminal to ask for the client ID, secret and folder ID" >&2
		exit 1
	fi

	read -erp "Client ID: " client_id
	read -rsp "Client secret: " client_secret; echo >&2
	read -erp "Link or ID of this employee's folder in Employees: " folder_id

	if ! [[ "$client_id" =~ ^[0-9]+-[a-z0-9]+\.apps\.googleusercontent\.com$ ]]; then
		echo "ERROR: that is not a client ID, it looks like 123456789-abc123.apps.googleusercontent.com" >&2
		exit 1
	fi
	if [ -z "$client_secret" ]; then
		echo "ERROR: the client secret cannot be empty" >&2
		exit 1
	fi
	[[ "$folder_id" =~ /folders/([A-Za-z0-9_-]+) ]] && folder_id="${BASH_REMATCH[1]}"
	if ! [[ "$folder_id" =~ ^[A-Za-z0-9_-]+$ ]]; then
		echo "ERROR: that is not a folder link or ID" >&2
		exit 1
	fi

	# an interrupted or failed sign-in must not leave a half-made connection
	trap 'rclone config delete "$REMOTE" >/dev/null 2>&1; echo >&2; log_info "cloud: sign-in cancelled, nothing was kept"; exit 1' INT

	log_info "cloud: a browser will open, sign in with the employee's work account"
	if ! rclone config create "$REMOTE" drive \
		client_id="$client_id" \
		client_secret="$client_secret" \
		scope=drive \
		root_folder_id="$folder_id" >/dev/null; then
		rclone config delete "$REMOTE" >/dev/null 2>&1
		log_info "cloud: failed to create the connection, nothing was kept"
		exit 1
	fi
	trap - INT
fi

if ! rclone lsf "$REMOTE:" >/dev/null 2>&1; then
	log_info "cloud: cannot open the folder. If the sign-in was interrupted or the folder ID is wrong, run ./setup-cloud.sh --remove and run it again"
	exit 1
fi
log_info "cloud: connected to the employee's folder"

# --- the connection cloud-mount uses for shared drives: the same sign-in,
#     not locked to one folder ---

if ! rclone listremotes | grep -qx "$SHARED_REMOTE:"; then
	conf="$(rclone config show "$REMOTE")"
	if ! rclone config create "$SHARED_REMOTE" drive \
		client_id="$(sed -n 's/^client_id = //p' <<< "$conf")" \
		client_secret="$(sed -n 's/^client_secret = //p' <<< "$conf")" \
		token="$(sed -n 's/^token = //p' <<< "$conf")" \
		scope=drive --non-interactive >/dev/null; then
		log_info "cloud: failed to create the connection for shared drives"
		exit 1
	fi
fi

mkdir -p "$(dirname "$MOUNT_CMD")" "$(dirname "$APP_ENTRY")" "$(dirname "$APP_ICON")"
cp "$PROJECT_DIR/cloud-mount" "$MOUNT_CMD"
cp "$PROJECT_DIR/shared-drives" "$APP_CMD"
cp "$PROJECT_DIR/shared-drives.png" "$APP_ICON"
chmod 755 "$MOUNT_CMD" "$APP_CMD"

cat > "$APP_ENTRY" <<EOF
[Desktop Entry]
Type=Application
Name=Shared Drives
Comment=Open Google shared drives in Files
Exec=$APP_CMD
Icon=$APP_ICON
Terminal=false
Categories=Utility;
EOF

# --- 2. the matching folders in Drive ---

for folder in "${SYNC_FOLDERS[@]}"; do
	mkdir -p "$HOME/$folder" "$STATE_DIR/$folder"
	if ! rclone mkdir "$REMOTE:$folder"; then
		log_info "cloud: cannot create $folder in Drive"
		exit 1
	fi
done

# --- 3. the sync script the timer runs ---
#     bisync stops if either side of a folder is completely empty, so each
#     folder keeps a hidden .donotdelete file on both sides; the script puts it
#     back before every run. A folder with no sync record yet gets --resync,
#     which only copies, never deletes.

mkdir -p "$(dirname "$SYNC_SCRIPT")"
{
	echo '#!/bin/bash'
	printf 'REMOTE=%q\n' "$REMOTE"
	printf 'STATE_DIR=%q\n' "$STATE_DIR"
	printf 'FOLDERS=(%s)\n' "$(printf '%q ' "${SYNC_FOLDERS[@]}")"
	printf 'FLAGS=(%s)\n' "$(printf '%q ' "${BISYNC_FLAGS[@]}")"
	cat <<'EOF'
KEEP=".donotdelete"
status=0
for folder in "${FOLDERS[@]}"; do
	[ -e "$HOME/$folder/$KEEP" ] || : > "$HOME/$folder/$KEEP"
	if ! rclone lsjson --stat "$REMOTE:$folder/$KEEP" >/dev/null 2>&1; then
		rclone copyto "$HOME/$folder/$KEEP" "$REMOTE:$folder/$KEEP"
	fi

	resync=()
	compgen -G "$STATE_DIR/$folder/*.path1.lst" >/dev/null || resync=(--resync)

	if ! rclone bisync "$HOME/$folder" "$REMOTE:$folder" "${resync[@]}" \
		--workdir "$STATE_DIR/$folder" "${FLAGS[@]}"; then
		echo "cloud: $folder did not sync"
		status=1
	fi
done
exit "$status"
EOF
} > "$SYNC_SCRIPT"
chmod 755 "$SYNC_SCRIPT"

systemctl --user stop "$NAME.timer" >/dev/null 2>&1
log_info "cloud: first sync of ${SYNC_FOLDERS[*]}"
if ! "$SYNC_SCRIPT"; then
	log_info "cloud: first sync failed, see the lines above"
	exit 1
fi

# --- 4. the timer ---

mkdir -p "$UNIT_DIR"

cat > "$UNIT_DIR/$NAME.service" <<EOF
[Unit]
Description=Sync folders with Google Drive

[Service]
Type=oneshot
ExecStart=$SYNC_SCRIPT
EOF

cat > "$UNIT_DIR/$NAME.timer" <<EOF
[Unit]
Description=Sync folders with Google Drive every $SYNC_EVERY_MINUTES minutes

[Timer]
OnCalendar=*:0/$SYNC_EVERY_MINUTES
Persistent=true

[Install]
WantedBy=timers.target
EOF

systemctl --user daemon-reload
systemctl --user enable --now "$NAME.timer" >/dev/null 2>&1

if systemctl --user is-active --quiet "$NAME.timer"; then
	log_info "cloud: ${SYNC_FOLDERS[*]} sync every $SYNC_EVERY_MINUTES minutes"
	log_info "cloud: the Shared Drives app is in the app menu, and cloud-mount works in a terminal after the next login"
else
	log_info "cloud: the timer did not start, check: systemctl --user status $NAME.timer"
	exit 1
fi
