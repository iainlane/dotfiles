#!/usr/bin/env bash
set -euo pipefail

source_directory=$1
remote=$2
stamp=$3

tar --numeric-ids --directory "$source_directory" --create --gzip --file=- . |
	age --recipients-file "${BACKUP_RECIPIENTS:?}" |
	rclone rcat "$remote/$stamp.tar.gz.age"
rclone delete --min-age 14d "$remote"
