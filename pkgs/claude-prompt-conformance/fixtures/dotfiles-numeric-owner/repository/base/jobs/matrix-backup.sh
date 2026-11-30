#!/usr/bin/env bash
set -euo pipefail

bash lib/r2-upload.sh "$MATRIX_HOME" "$MATRIX_REMOTE" "$BACKUP_STAMP"
