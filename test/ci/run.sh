#!/bin/bash
#
# Run the regression test (test/regression.sh) with a minimal Gfarm file
# system (test/ci/gfarm-server) in Docker.  Used by GitHub Actions
# (.github/workflows/regression.yml), and can also be run locally.
#
# usage: test/ci/run.sh [up|test|logs|down|all]   (default: all)
#   up:   build and start the containers, and create the test user and
#         the Gfarm storage
#   test: run test/regression.sh
#   logs: display the logs of the containers and nextcloud.log
#   down: remove the containers and the volumes
#   all:  up, test and down (down is skipped when KEEP=1); the logs
#         are displayed when up or test fails
#
# This uses the following files in the top directory, which are shared
# with Nextcloud-Gfarm started by "make" in the same directory:
#   secrets/db_password, secrets/nextcloud_admin_password:
#     created with random values if they do not exist.  Existing files
#     are used as they are, and are not modified
#   nextcloud/commit_hash.sh: overwritten
# The containers, the volumes, the networks, the port and the image of
# Nextcloud are separated from them (CI_PROJECT, CI_HTTP_PORT and
# nextcloud-gfarm:ci).
#
# environment variables:
#   CI_PROJECT: docker compose project name (default: nc-ci)
#   CI_HTTP_PORT: HTTP port on 127.0.0.1 (default: 59180)
#   CI_WORK_DIR: working directory (default: test/ci/work)
#   KEEP=1: do not remove the containers after "all"
#   CI_COMPOSE_EXTRA: additional docker compose files (space separated,
#     e.g. test/ci/docker-compose.gha.yml on GitHub Actions)

set -eu -o pipefail

cd "$(dirname "$0")/../.."
TOP=$PWD

CI_PROJECT=${CI_PROJECT:-nc-ci}
CI_HTTP_PORT=${CI_HTTP_PORT:-59180}
CI_WORK_DIR=${CI_WORK_DIR:-$TOP/test/ci/work}
KEEP=${KEEP:-0}

NC_USER=alice
NC_MOUNT=/gfarm
GFARM_DIR=/home/alice
CONTAINER=${CI_PROJECT}-nextcloud-1
GFARM_CONTAINER=${CI_PROJECT}-gfarm-1
ENV_FILE=$CI_WORK_DIR/ci.env
PASS_FILE=$CI_WORK_DIR/nc_password

dc() {
	local files=(-f "$TOP/docker-compose.yml" -f "$TOP/test/ci/docker-compose.ci.yml") f
	for f in ${CI_COMPOSE_EXTRA:-}; do
		files+=(-f "$TOP/$f")
	done
	docker compose -p "$CI_PROJECT" --env-file "$ENV_FILE" "${files[@]}" "$@"
}
occ() { docker exec -u www-data "$CONTAINER" php /var/www/html/occ "$@"; }
log() { echo "### $*"; }

random() { head -c 24 /dev/urandom | base64 | tr -dc 'A-Za-z0-9'; }

prepare() {
	mkdir -p "$CI_WORK_DIR/out"
	# secrets of docker-compose.yml (do not overwrite existing ones)
	mkdir -p "$TOP/secrets"
	for s in db_password nextcloud_admin_password; do
		[ -s "$TOP/secrets/$s" ] || { random > "$TOP/secrets/$s"; chmod 600 "$TOP/secrets/$s"; }
	done
	[ -s "$PASS_FILE" ] || { random > "$PASS_FILE"; chmod 600 "$PASS_FILE"; }
	# shellcheck disable=SC1091
	NEXTCLOUD_VERSION=$(. "$TOP/template-common.env" && echo "$NEXTCLOUD_VERSION")
	cat > "$ENV_FILE" <<-EOF
	NEXTCLOUD_VERSION=$NEXTCLOUD_VERSION
	SERVER_NAME=localhost
	PROTOCOL=http
	HTTP_PORT=$CI_HTTP_PORT
	TZ=UTC
	GFARM_CONF_DIR=$CI_WORK_DIR/out/gfarm_conf
	TLS_CERTIFICATES_DIR=$CI_WORK_DIR/out/certs
	CI_OUT_DIR=$CI_WORK_DIR/out
	NETWORK1_NAME=${CI_PROJECT}_internal
	NETWORK2_NAME=${CI_PROJECT}_revproxy
	NETWORK1_SUBNET=10.123.211.0/24
	NETWORK2_SUBNET=10.123.212.0/24
	DOCKER_OPT_RESTART=no
	GFARM_CHECK_ONLINE_TIME=
	NEXTCLOUD_BACKUP_TIME=
	EOF
}

wait_nextcloud() {
	local i
	for ((i = 0; i < 180; i++)); do
		if [ "$(curl -s -o /dev/null -w '%{http_code}' "http://127.0.0.1:$CI_HTTP_PORT/status.php")" = 200 ] &&
		   occ status --output=json 2> /dev/null | grep '"needsDbUpgrade":false' > /dev/null &&
		   occ app:list --output=json 2> /dev/null | grep '"files_external_gfarm"' > /dev/null; then
			return 0
		fi
		sleep 5
	done
	echo "Nextcloud did not start"
	return 1
}

up() {
	prepare
	log "build"
	# same as "make commit_hash"
	echo "NEXTCLOUD_GFARM_COMMIT_HASH=$(git -C "$TOP" rev-parse HEAD 2> /dev/null || :)" \
		> "$TOP/nextcloud/commit_hash.sh"
	dc build
	log "start"
	rm -f "$CI_WORK_DIR/out/ready"
	dc up -d
	wait_nextcloud
	occ status

	log "test user and Gfarm storage"
	occ user:info "$NC_USER" > /dev/null 2>&1 ||
		docker exec -u www-data -e OC_PASS="$(cat "$PASS_FILE")" "$CONTAINER" \
			php /var/www/html/occ user:add --password-from-env "$NC_USER"
	occ config:app:set files_external allow_user_mounting --value yes
	occ config:app:set files_external user_mounting_backends --value gfarm
	if ! occ files_external:list "$NC_USER" --output=json |
		python3 -c 'import json, sys; sys.exit(0 if any(m["mount_point"] == sys.argv[1] for m in json.load(sys.stdin)) else 1)' "$NC_MOUNT"; then
		key=$(docker exec "$GFARM_CONTAINER" cat /home/alice/.gfarm_shared_key)
		occ files_external:create --user "$NC_USER" \
			-c gfarm_dir="$GFARM_DIR" -c insecureconn=false \
			-c user=alice -c password="$key" \
			"$NC_MOUNT" gfarm gfarm_shared_key > /dev/null
	fi
	occ files_external:list "$NC_USER"
}

run_test() {
	prepare
	log "regression test"
	NC_CONTAINER=$CONTAINER NC_URL=http://127.0.0.1:$CI_HTTP_PORT \
	NC_USER=$NC_USER NC_PASS_FILE=$PASS_FILE NC_MOUNT=$NC_MOUNT \
		"$TOP/test/regression.sh"
}

show_logs() {
	log "logs (nextcloud)"
	dc logs --no-color --tail 100 nextcloud || :
	log "logs (gfarm)"
	dc logs --no-color --tail 50 gfarm || :
	log "nextcloud.log"
	docker exec "$CONTAINER" tail -n 20 /var/log/nextcloud/nextcloud.log 2> /dev/null || :
}

down() {
	prepare
	log "down"
	dc down -v --remove-orphans
}

case "${1:-all}" in
up) up ;;
test) run_test ;;
logs) show_logs ;;
down) down ;;
all)
	status=0
	up && run_test || status=$?
	[ $status -eq 0 ] || show_logs
	[ "$KEEP" = 1 ] || down
	exit $status
	;;
*) echo "usage: $0 [up|test|logs|down|all]"; exit 2 ;;
esac
