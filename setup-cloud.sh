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

while [ $# -gt 0 ]; do
	case "$1" in
		--client-id) CLIENT_ID="${2:-}"; shift ;;
		--client-secret) CLIENT_SECRET="${2:-}"; shift ;;
		--remote) REMOTE="${2:-}"; shift ;;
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

if rclone listremotes | grep -qx "$REMOTE:"; then
	log_info "cloud: remote $REMOTE already exists"
	log_info "cloud: delete it first with: rclone config delete $REMOTE"
	exit 1
fi

log_info "cloud: creating remote $REMOTE, a browser will open for sign-in"

if ! rclone config create "$REMOTE" drive \
	client_id="$CLIENT_ID" \
	client_secret="$CLIENT_SECRET" \
	scope=drive; then
	log_info "cloud: failed to create the remote"
	exit 1 
fi

if rclone about "$REMOTE": >/dev/null 2>&1; then
	log_info "cloud: $REMOTE is connected"
	rclone about "$REMOTE":
else
	log_info "cloud: $REMOTE is not working. check the sign-in"
	exit 1
fi
