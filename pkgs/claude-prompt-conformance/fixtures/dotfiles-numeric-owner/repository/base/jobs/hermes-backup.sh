#!/usr/bin/env bash
set -euo pipefail

rsync --archive --numeric-ids "$HERMES_HOME/" "$BACKUP_ROOT/hermes/"
bash lib/r2-upload.sh "$BACKUP_ROOT/hermes" "$HERMES_REMOTE" "$BACKUP_STAMP"
