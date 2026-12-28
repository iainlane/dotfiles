# shellcheck shell=bash

archive=$1
image=$2
run=(podman run --rm --pull=never --network=none --entrypoint=/bin/bash)

state=$("${run[@]}" \
	-v unifi-persistent:/persistent:ro \
	-v unifi-var-lib-unifi:/var/lib/unifi:ro \
	"$image" -ec '
		if [[ -f /persistent/.migrated60 ]]; then
			echo current
		elif [[ -f /persistent/.config/version ]]; then
			cat /persistent/.config/version
		elif [[ ! -e /var/lib/unifi/db ]]; then
			echo fresh
		fi
	')

case $state in
current | fresh) exit 0 ;;
UOSSERVER.0000000.5.1.42.0000000.000000.0000) previous=localhost/uosserver:c9603dec9010 ;;
*)
	echo "Cannot migrate UniFi from $state. Check the persistent and Network volumes." >&2
	exit 1
	;;
esac

"${run[@]}" \
	-v unifi-persistent:/persistent \
	-v unifi-data:/data \
	-v unifi-var-lib-unifi:/var/lib/unifi:ro \
	-v "$archive/migrate60:/migration:ro" \
	-i "$previous" -eus <<-'MIGRATE'
		[[ -d /var/lib/unifi/db && ! -L /var/lib/unifi/db ]]
		if [[ -L /data/unifi || -e /data/unifi/data || -L /data/unifi/data ]]; then
			echo "Refusing to overwrite the Network data directory" >&2
			exit 1
		fi
		cp /persistent/.config/version /usr/lib/version
		mkdir /persistent/migrate60
		cp /migration/* /persistent/migrate60/
		/persistent/migrate60/uof-updater -t top

		mkdir -p /data/unifi
		staging=$(mktemp -d /data/unifi/.migrate60.XXXXXXXX)
		cp -a /var/lib/unifi/. "$staging/"
		mv -T "$staging" /data/unifi/data
	MIGRATE
