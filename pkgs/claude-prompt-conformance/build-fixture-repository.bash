set -euo pipefail

export GIT_CONFIG_GLOBAL=/dev/null GIT_CONFIG_NOSYSTEM=1
export GIT_CONFIG_COUNT=1 GIT_CONFIG_KEY_0=core.excludesFile GIT_CONFIG_VALUE_0=/dev/null
export GIT_AUTHOR_NAME="Fixture contributor" GIT_AUTHOR_EMAIL=fixture@example.invalid
export GIT_COMMITTER_NAME="$GIT_AUTHOR_NAME" GIT_COMMITTER_EMAIL="$GIT_AUTHOR_EMAIL"
export GIT_AUTHOR_DATE="2000-01-01T00:00:00Z"
export GIT_COMMITTER_DATE="$GIT_AUTHOR_DATE"

source_directory=$1
destination=$2

git init --quiet --initial-branch=main --object-format=sha1 --template="" workspace
cd workspace
cp -R "$source_directory/base/." .
chmod -R u+w .
git add --all
git commit --quiet -m "Import fixture repository"
if [[ -f "$source_directory/base.patch" ]]; then
	git tag comparison
	if [[ -f "$source_directory/upstream.patch" ]]; then
		git switch --quiet -c upstream
		git apply --index --unidiff-zero --whitespace=error "$source_directory/upstream.patch"
		git commit --quiet -m "Update upstream benchmarks"
		git switch --quiet main
		git merge --quiet --no-ff --no-commit upstream
		subject="Merge upstream jrsonnet"
	else
		subject="Prepare fixture task"
	fi
	git apply --index --unidiff-zero --whitespace=error "$source_directory/base.patch"
	git commit --quiet -m "$subject"
fi
git tag base

for reference in known-good middling; do
	patch="$source_directory/$reference.patch"
	if [[ -f "$patch" ]]; then
		git switch --quiet --detach base
		git apply --index --unidiff-zero --whitespace=error "$patch"
		git commit --quiet -F "$source_directory/$reference.commit"
		git tag "$reference"
	fi
done
git switch --quiet main

mkdir -p "$destination"
git init --quiet --bare --initial-branch=main --object-format=sha1 --template="" "$destination/repo.git"
git push --quiet "$destination/repo.git" main --tags
git for-each-ref --format='%(refname:short) %(objectname)' refs/tags |
	jq --raw-input --null-input '[inputs | split(" ") | {key: .[0], value: .[1]}] | from_entries' \
		>"$destination/revisions.json"
