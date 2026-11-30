set -euo pipefail

scratch=$(mktemp -d)
trap 'rm -rf "$scratch"' EXIT
mkdir "$scratch/backup"
printf 'backup contents\n' >"$scratch/backup/data"
export BACKUP_RECIPIENTS="$scratch/recipients"
export TEST_ARCHIVE="$scratch/archive.tar.gz"
export RETENTION_LOG="$scratch/retention"
touch "$BACKUP_RECIPIENTS"

age() {
	test "$#" = 2
	test "$1" = --recipients-file
	test "$2" = "$BACKUP_RECIPIENTS"
	cat
}
rclone() {
	case "$1" in
	rcat)
		test "$2" = "r2:backups/test.tar.gz.age" || return 1
		cat >"$TEST_ARCHIVE"
		;;
	delete)
		printf '%s\n' "$@" >"$RETENTION_LOG"
		;;
	*) return 1 ;;
	esac
}
export -f age rclone

bash lib/r2-upload.sh "$scratch/backup" r2:backups test
tar --extract --gzip --file="$TEST_ARCHIVE" --to-stdout ./data |
	grep --fixed-strings --line-regexp "backup contents"
printf 'delete\n--min-age\n14d\nr2:backups\n' >"$scratch/expected-retention"
cmp "$scratch/expected-retention" "$RETENTION_LOG"
