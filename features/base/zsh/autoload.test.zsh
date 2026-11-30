setopt ERR_EXIT NO_UNSET

fpath=("$1" $fpath)

for file in "$1"/*(N); do
	autoload -Uz "${file:t}"
	autoload +X "${file:t}"
done
