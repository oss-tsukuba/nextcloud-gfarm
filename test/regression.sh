#!/bin/bash
#
# Regression test of Nextcloud-Gfarm (files_external_gfarm and gfarm-mount)
#
# Requirements:
# - a running Nextcloud-Gfarm container (a test environment)
# - a Nextcloud test user who has a Gfarm external storage that can be
#   mounted (configured in advance, e.g. in the web UI)
# - curl and python3 on the host
#
# Usage:
#   NC_URL=http://localhost:59080 NC_USER=alice NC_PASS_FILE=./pass \
#   NC_MOUNT=/HPCI [NC_CONTAINER=nextcloud-gfarm-nextcloud-1] \
#   [INTRUSIVE=1] test/regression.sh
#
# INTRUSIVE=1 (default) runs the tests that temporarily replace commands in
# the container (gfstatus, gfsched).  They are restored on exit.
# The test storage is unmounted and mounted again several times.
# Do not run this on a production environment.
# Avoid accessing the test environment (e.g. with a web browser) while the
# test runs: other requests may mount the storage again or hold the lock
# of gfarm-mount, and may interfere with some tests.

set -u -o pipefail

: "${NC_CONTAINER:=nextcloud-gfarm-nextcloud-1}"
: "${NC_URL:?NC_URL is required (e.g. http://localhost:59080)}"
: "${NC_USER:?NC_USER is required}"
: "${NC_PASS_FILE:?NC_PASS_FILE is required (file containing the password of NC_USER)}"
: "${NC_MOUNT:?NC_MOUNT is required (mount point of the Gfarm storage, e.g. /HPCI)}"
: "${INTRUSIVE:=1}"

NC_PASS=$(head -1 "$NC_PASS_FILE")
HELPER_DIR=/tmp/nc-gfarm-regression
HELPER="$HELPER_DIR/storage-helper.php"
TEST_DIR=$(cd "$(dirname "$0")" && pwd)
WORK=$(mktemp -d)
MASK='s/_\([A-Za-z0-9+-]\{6\}\)[A-Za-z0-9+-]\{21\}/_\1.../g'

PASS=0
FAIL=0
SKIP=0
FAILED_TESTS=()
CREATED_STORAGES=()
DUMMY_PATHS=()
RESTORE_CMDS=()

c_root() { docker exec "$NC_CONTAINER" sh -c "$1"; }
c_www() { docker exec -u www-data "$NC_CONTAINER" sh -c "$1"; }
occ() { docker exec -u www-data "$NC_CONTAINER" php /var/www/html/occ "$@"; }
helper() { docker exec -u www-data "$@"; }

pass() { PASS=$((PASS + 1)); echo "  PASS: $1"; }
fail() { FAIL=$((FAIL + 1)); FAILED_TESTS+=("$1"); echo "  FAIL: $1"; }
skip() { SKIP=$((SKIP + 1)); echo "  SKIP: $1"; }
check() {  # check <description> <command...>
	local desc="$1"; shift
	if "$@"; then pass "$desc"; else fail "$desc"; fi
}
section() { echo; echo "### $1"; }

api() {  # api <method> <path> [json] -> body in $WORK/api.out, prints HTTP code
	local method="$1" path="$2" data="${3:-}"
	local args=(-s -u "$NC_USER:$NC_PASS" -H 'OCS-APIRequest: true' -o "$WORK/api.out" -w '%{http_code}' -X "$method")
	[ -n "$data" ] && args+=(-H 'Content-Type: application/json' -d "$data")
	curl "${args[@]}" "$NC_URL/index.php/apps/files_external$path"
}

propfind() {  # propfind [out] -> prints "<code> <entries> <seconds>"
	local out="${1:-$WORK/propfind.xml}"
	local res
	res=$(curl -s -m 300 -u "$NC_USER:$NC_PASS" -X PROPFIND -H 'Depth: 1' \
		"$NC_URL/remote.php/dav/files/$NC_USER${NC_MOUNT}/" -o "$out" \
		-w '%{http_code} %{time_total}')
	echo "${res% *} $(grep -o '<d:response>' "$out" 2>/dev/null | wc -l) ${res#* }"
}

json() {  # json <file> <python expression using j>
	python3 -c "import json,sys; j=json.load(open('$1')); print($2)"
}

unmount_storage() {
	c_www "fusermount -u '$MP' 2>/dev/null; true"
}

is_mounted() {
	[ "$(c_root "awk -v mp='$MP' '\$2 == mp && \$3 == \"fuse.gfarm2fs\"' /proc/mounts | wc -l")" -eq 1 ]
}
not_mounted() { ! is_mounted; }

cleanup() {
	echo
	echo "### cleanup"
	local i
	for ((i = ${#RESTORE_CMDS[@]} - 1; i >= 0; i--)); do
		c_root "${RESTORE_CMDS[$i]}" || echo "  WARNING: restore failed: ${RESTORE_CMDS[$i]}"
	done
	for p in "${DUMMY_PATHS[@]}"; do
		c_root "rm -rf '$p'"
	done
	[ -n "${MP:-}" ] && c_root "rmdir '$MP.lock' 2>/dev/null; true"
	for id in "${CREATED_STORAGES[@]}"; do
		occ files_external:delete -y "$id" > /dev/null 2>&1
	done
	c_root "rm -rf $HELPER_DIR"
	rm -rf "$WORK"
	echo "  done"
}
trap cleanup EXIT
trap 'exit 130' INT TERM

START_TS=$(date +%s)

########################################################################
section "prerequisites"

if ! docker exec "$NC_CONTAINER" true 2> /dev/null; then
	echo "  container $NC_CONTAINER is not running"; exit 1
fi
c_root "mkdir -p $HELPER_DIR"
docker cp "$TEST_DIR/storage-helper.php" "$NC_CONTAINER:$HELPER" > /dev/null
c_root "chmod 755 $HELPER_DIR; chmod 644 $HELPER"

occ app:list --output=json > "$WORK/apps.json" 2> /dev/null
check "files_external_gfarm is enabled" \
	test "$(json "$WORK/apps.json" "'files_external_gfarm' in j['enabled']")" = True

occ files_external:list "$NC_USER" --output=json > "$WORK/storages.json" 2> /dev/null
MOUNT_ID=$(json "$WORK/storages.json" "next((m['mount_id'] for m in j if m['mount_point'] == '$NC_MOUNT'), '')")
AUTH=$(json "$WORK/storages.json" "next((m['authentication_type'] for m in j if m['mount_point'] == '$NC_MOUNT'), '')")
if [ -z "$MOUNT_ID" ]; then
	echo "  storage $NC_MOUNT of $NC_USER not found"; exit 1
fi
echo "  storage: id=$MOUNT_ID auth=$AUTH"
NUM_STORAGES=$(json "$WORK/storages.json" "len(j)")

SYSLOG_START=$(c_root "wc -l < /var/log/syslog")
NCLOG_START=$(c_root "wc -l < /var/log/nextcloud/nextcloud.log")
JWT_MAX=$(c_root 'echo ${JWT_AGENT_MAX_PER_USER:-5}')
JWT_URLS=$(c_root 'echo "${JWT_SERVER_URLS:-}"')

########################################################################
section "static checks"

check "bash -n gfarm-mount" c_root "bash -n /nc-gfarm/gfarm-mount"
check "php -l (app)" c_root "cd /var/www/html/custom_apps/files_external_gfarm/lib && for f in \$(find . -name '*.php'); do php -l \$f > /dev/null || exit 1; done"

########################################################################
section "mount"

read -r code entries secs <<< "$(propfind)"
ENTRIES=$entries
check "PROPFIND $NC_MOUNT returns 207 (code=$code entries=$entries ${secs}s)" test "$code" = 207 -a "$entries" -gt 0
MP=$(helper "$NC_CONTAINER" php "$HELPER" mountpoint "$MOUNT_ID" 2> /dev/null | tail -1)
echo "  mountpoint: $(echo "$MP" | sed "$MASK")"
check "gfarm2fs is mounted" is_mounted
check "gfarm2fs runs multithreaded (no -s)" \
	test "$(c_root "ps -eo args | grep '^gfarm2fs ' | grep -- ' $MP\$' | grep -c ' -s '")" -eq 0

if [ "$AUTH" = gfarm_xoauth2_jwtagent ]; then
	check "owner file is 600 and contains $NC_USER" \
		test "$(c_root "stat -c %a '$MP.jwt/owner'") $(c_root "cat '$MP.jwt/owner'")" = "600 $NC_USER"
	check ".jwt directory is 700" test "$(c_root "stat -c %a '$MP.jwt'")" = 700
fi

########################################################################
section "save-time validation (SEC-1, SEC-2, SEC-5, username)"

BASE='"user":"dummy","password":"dummy"'
declare -A CASES=(
	["SEC-1 jwt-server URL not allowed"]='"gfarm_dir":"/x","insecureconn":false,'"$BASE"',"url":"http://127.0.0.1:9"'
	["SEC-2 relative Gfarm directory"]='"gfarm_dir":"x","insecureconn":false,'"$BASE"
	["SEC-2 comma in Gfarm directory"]='"gfarm_dir":"/x,allow_other","insecureconn":false,'"$BASE"
	["SEC-5 insecure connection"]='"gfarm_dir":"/x","insecureconn":true,'"$BASE"
	["username with whitespace"]='"gfarm_dir":"/x","insecureconn":false,"user":"a b","password":"dummy"'
	["username with a newline"]='"gfarm_dir":"/x","insecureconn":false,"user":"alice\nbob www-data","password":"dummy"'
)
for name in "${!CASES[@]}"; do
	code=$(api POST /userstorages "{\"mountPoint\":\"/regression-test\",\"backend\":\"gfarm\",\"authMechanism\":\"gfarm_xoauth2_jwtagent\",\"backendOptions\":{${CASES[$name]}}}")
	if [ "$code" != 422 ]; then
		id=$(json "$WORK/api.out" "j.get('id', '')" 2> /dev/null)
		[ -n "$id" ] && CREATED_STORAGES+=("$id")
	fi
	check "$name is rejected on save (HTTP $code)" test "$code" = 422
done
occ files_external:list "$NC_USER" --output=json > "$WORK/storages2.json" 2> /dev/null
check "no storage was created by rejected requests" test "$(json "$WORK/storages2.json" "len(j)")" = "$NUM_STORAGES"

########################################################################
section "SEC-1 visibility and per-user limit"

if [ -n "$JWT_URLS" ]; then
	check "XOAUTH2+jwt-agent is visible when JWT_SERVER_URLS is set" \
		test "$(helper "$NC_CONTAINER" php "$HELPER" visibility 2> /dev/null)" = 3
else
	skip "visibility with JWT_SERVER_URLS (not set)"
fi
check "XOAUTH2+jwt-agent is hidden when JWT_SERVER_URLS is empty" \
	test "$(helper -e JWT_SERVER_URLS= "$NC_CONTAINER" php "$HELPER" visibility 2> /dev/null)" = 0

if [ -n "$JWT_URLS" ] && [ "$JWT_MAX" -gt 0 ]; then
	have=$(c_root "grep -lx '$NC_USER' /gf/*.jwt/owner 2>/dev/null | wc -l")
	for ((i = have; i < JWT_MAX; i++)); do
		d="/gf/A_regression_dummy${i}_$(printf 'X%.0s' {1..27}).jwt"
		DUMMY_PATHS+=("$d")
		c_www "mkdir -m 700 '$d' && echo '$NC_USER' > '$d/owner'"
	done
	code=$(api POST /userstorages '{"mountPoint":"/regression-limit","backend":"gfarm","authMechanism":"gfarm_xoauth2_jwtagent","backendOptions":{"gfarm_dir":"/regression-limit","insecureconn":false,"user":"dummy","password":"dummy"}}')
	id=$(json "$WORK/api.out" "j.get('id', '')" 2> /dev/null)
	[ -n "$id" ] && CREATED_STORAGES+=("$id")
	msg=$(json "$WORK/api.out" "j.get('statusMessage', '')" 2> /dev/null)
	check "jwt-agent storage over JWT_AGENT_MAX_PER_USER=$JWT_MAX is refused" \
		grep -q "too many XOAUTH2+jwt-agent storages" <<< "$msg"
	check "owner of the new storage is $NC_USER (controller fix)" \
		test "$(json "$WORK/api.out" "j['backendOptions'].get('storage_owner')")" = "$NC_USER"
	# Delete the test storage before removing the dummy owner files.
	# Otherwise other requests mount it and jwt-agent logs on to the
	# jwt-server with the dummy credentials.
	if [ -n "$id" ]; then
		occ files_external:delete -y "$id" > /dev/null 2>&1
		rest=()
		for x in "${CREATED_STORAGES[@]}"; do [ "$x" = "$id" ] || rest+=("$x"); done
		CREATED_STORAGES=("${rest[@]}")
	fi
	for p in "${DUMMY_PATHS[@]}"; do c_root "rm -rf '$p'"; done
	DUMMY_PATHS=()
else
	skip "per-user limit (JWT_SERVER_URLS not set or limit 0)"
fi

########################################################################
section "editing a storage (mount_type / storage_owner fix)"

api GET "/userstorages/$MOUNT_ID" > /dev/null
python3 -c "import json; j=json.load(open('$WORK/api.out')); print(json.dumps({k: j[k] for k in ['mountPoint', 'backend', 'authMechanism', 'backendOptions', 'mountOptions']}))" > "$WORK/put.json"
code=$(api PUT "/userstorages/$MOUNT_ID" "$(cat "$WORK/put.json")")
check "saving unchanged settings returns 200 (HTTP $code)" test "$code" = 200
check "mount_type=2 and storage_owner=$NC_USER in the response" \
	test "$(json "$WORK/api.out" "'%s %s' % (j['backendOptions'].get('mount_type'), j['backendOptions'].get('storage_owner'))")" = "2 $NC_USER"

########################################################################
section "BUG-1 mount guard"

out=$(helper "$NC_CONTAINER" php "$HELPER" guard "$MOUNT_ID" 2> /dev/null)
if [ "$(grep -c ':GUARDED$' <<< "$out")" -eq 4 ]; then
	pass "file_exists/is_dir/opendir/stat throw StorageNotAvailableException when unmounted"
else
	fail "file_exists/is_dir/opendir/stat throw StorageNotAvailableException when unmounted"
	sed 's/^/    /' <<< "$out"
	is_mounted && echo "    (the storage was mounted again by another request; do not access the test environment during the test)"
fi
read -r code entries secs <<< "$(propfind)"
check "next access mounts again (code=$code entries=$entries)" test "$code" = 207 -a "$entries" = "$ENTRIES"

########################################################################
section "gfarm-mount locks"

c_www "mkdir '$MP.lock' && touch -d '-5 min' '$MP.lock'"
unmount_storage
read -r code entries secs <<< "$(propfind)"
check "stale lock does not block mounting (code=$code ${secs}s)" \
	python3 -c "import sys; sys.exit(0 if '$code' == '207' and float('$secs') < 60 else 1)"
check "stale lock is removed" test "$(c_root "ls -d '$MP.lock' 2>/dev/null | wc -l")" -eq 0

# Several requests find the same stale lock: only one may take it over
# (otherwise they mount concurrently, and a failed one unmounts the other).
c_www "mkdir '$MP.lock' && touch -d '-5 min' '$MP.lock'"
unmount_storage
for i in 1 2; do (propfind "$WORK/stale$i.xml" > "$WORK/stale$i.res") & done
wait
ok=1
for i in 1 2; do
	read -r code entries secs < "$WORK/stale$i.res"
	echo "  request $i: $code ${secs}s"
	[ "$code" = 207 ] || ok=0
done
check "2 concurrent requests with a stale lock succeed" test $ok -eq 1
check "storage is mounted once after the stale lock is taken over" \
	test "$(c_root "ps -eo args | grep '^gfarm2fs ' | grep -c -- ' $MP\$'")" -eq 1 -a "$(c_root "awk -v mp='$MP' '\$2 == mp' /proc/mounts | wc -l")" -eq 1
check "no lock is left" test "$(c_root "ls -d '$MP.lock'* 2>/dev/null | wc -l")" -eq 0

docker exec -d -u www-data "$NC_CONTAINER" sh -c "mkdir '$MP.lock' && sleep 15 && rmdir '$MP.lock'"
sleep 1
unmount_storage
for i in 1 2 3; do (propfind "$WORK/concurrent$i.xml" > "$WORK/concurrent$i.res") & done
wait
ok=1
for i in 1 2 3; do
	read -r code entries secs < "$WORK/concurrent$i.res"
	echo "  request $i: $code ${secs}s"
	[ "$code" = 207 ] || ok=0
done
check "3 concurrent requests waiting for the lock succeed" test $ok -eq 1
check "only one gfarm2fs process for the mountpoint" \
	test "$(c_root "ps -eo args | grep '^gfarm2fs ' | grep -c -- ' $MP\$'")" -eq 1
check "lock is removed" test "$(c_root "ls -d '$MP.lock' 2>/dev/null | wc -l")" -eq 0

########################################################################
section "SEC-4 cleanup of leftover files"

OLD=/gf/A_regression_old_$(printf 'O%.0s' {1..27})
NEW=/gf/A_regression_new_$(printf 'N%.0s' {1..27})
DUMMY_PATHS+=("$OLD" "$OLD.jwt" "$OLD.gfarm2.conf" "$NEW" "$NEW.jwt" "$NEW.gfarm2.conf")
for n in "$OLD" "$NEW"; do
	c_www "mkdir -m 700 '$n' '$n.jwt' && echo t > '$n.jwt/token.jwt' && echo x > '$n.gfarm2.conf'"
done
c_www "touch -d '-20 min' '$OLD.jwt/token.jwt' '$OLD.gfarm2.conf' && touch -h -d '-20 min' '$OLD' '$OLD.jwt'"
helper "$NC_CONTAINER" php "$HELPER" cleanup > /dev/null 2>&1
check "leftover files older than 10 minutes are removed" \
	test "$(c_root "ls -d '$OLD' '$OLD.jwt' '$OLD.gfarm2.conf' 2>/dev/null | wc -l")" -eq 0
check "leftover files newer than 10 minutes are kept" \
	test "$(c_root "ls -d '$NEW' '$NEW.jwt' '$NEW.gfarm2.conf' 2>/dev/null | wc -l")" -eq 3
check "files of the configured storage are kept" \
	test "$(c_root "ls -d '$MP.gfarm2.conf' 2>/dev/null | wc -l")" -eq 1
check "the configured storage is still mounted" is_mounted

# The tests above call run() of the job directly.  Check that the job is
# registered and runs through the job runner of Nextcloud (info.xml,
# dependency injection and TimedJob).
JOB_CLASS='OCA\Files_external_gfarm\Cron\MountpointsCleanup'
occ background-job:list --class="$JOB_CLASS" --output=json > "$WORK/jobs.json" 2> /dev/null
JOB_ID=$(json "$WORK/jobs.json" "j[0]['id'] if len(j) == 1 else ''" 2> /dev/null)
check "background job MountpointsCleanup is registered (id=$JOB_ID)" test -n "$JOB_ID"
if [ -n "$JOB_ID" ]; then
	OLD2=/gf/A_regression_job_$(printf 'J%.0s' {1..27})
	DUMMY_PATHS+=("$OLD2" "$OLD2.gfarm2.conf")
	c_www "mkdir -m 700 '$OLD2' && echo x > '$OLD2.gfarm2.conf' && touch -d '-20 min' '$OLD2.gfarm2.conf' && touch -h -d '-20 min' '$OLD2'"
	occ background-job:execute --force-execute "$JOB_ID" > "$WORK/job.out" 2>&1
	check "background job runs through the job runner (occ background-job:execute)" \
		test "$(c_root "ls -d '$OLD2' '$OLD2.gfarm2.conf' 2>/dev/null | wc -l")" -eq 0
	check "the configured storage is still mounted after the background job" is_mounted
fi

########################################################################
section "BUG-5 umount_static stops jwt-agent"

if [ "$AUTH" = gfarm_xoauth2_jwtagent ]; then
	before=$(c_root "pgrep -c jwt-agent-core || true")
	helper "$NC_CONTAINER" php "$HELPER" umount_static 0 "$MP" > /dev/null 2>&1
	after=$(c_root "pgrep -c jwt-agent-core || true")
	check "jwt-agent is stopped ($before -> $after)" test "$after" -lt "$before"
	check "storage is unmounted" not_mounted
	read -r code entries secs <<< "$(propfind)"
	check "next access logs on and mounts again (code=$code)" test "$code" = 207 -a "$entries" = "$ENTRIES"
else
	skip "BUG-5 (not XOAUTH2+jwt-agent)"
fi

########################################################################
section "BUG-4 failed gfstatus is not saved (INTRUSIVE)"

if [ "$INTRUSIVE" = 1 ]; then
	G=$(c_root "command -v gfstatus")
	c_root "mkdir -p /tmp/regression-sa && mv /gf/SUPPORT_AUTH_TYPE_* /tmp/regression-sa/ 2>/dev/null; mv '$G' '$G.regression' && printf '#!/bin/sh\nexit 1\n' > '$G' && chmod 755 '$G'"
	RESTORE_CMDS+=("[ -f '$G.regression' ] && mv -f '$G.regression' '$G'; [ -z \"\$(ls /gf/SUPPORT_AUTH_TYPE_* 2>/dev/null)\" ] && mv /tmp/regression-sa/* /gf/ 2>/dev/null; rm -rf /tmp/regression-sa; true")
	helper "$NC_CONTAINER" php "$HELPER" construct "$MOUNT_ID" > /dev/null 2>&1
	check "detection result is not saved when gfstatus -S fails" \
		test "$(c_root "ls /gf | grep -c SUPPORT_AUTH_TYPE_")" -eq 0
	c_root "mv -f '$G.regression' '$G'"
	out=$(helper "$NC_CONTAINER" php "$HELPER" construct "$MOUNT_ID" 2> /dev/null)
	check "storage initializes and the result is saved after gfstatus recovers" \
		test "$out" = OK -a "$(c_root "ls /gf | grep -c SUPPORT_AUTH_TYPE_")" -eq 4
else
	skip "BUG-4 (INTRUSIVE=0)"
fi

########################################################################
section "gfarm-mount timeout (INTRUSIVE)"

if [ "$INTRUSIVE" = 1 ]; then
	S=$(c_root "command -v gfsched")
	c_root "mv '$S' '$S.regression' && printf '#!/bin/sh\nexec sleep 300\n' > '$S' && chmod 755 '$S'"
	RESTORE_CMDS+=("[ -f '$S.regression' ] && mv -f '$S.regression' '$S'; pkill -f '^sleep 300\$'; true")
	unmount_storage
	out=$(helper -e GFARM_MOUNT_TIMEOUT=10 "$NC_CONTAINER" php "$HELPER" mount "$MOUNT_ID" 2> /dev/null | tail -1)
	echo "  $out"
	check "mount fails with StorageNotAvailableException after GFARM_MOUNT_TIMEOUT=10" \
		grep -q 'StorageNotAvailableException: gfarm-mount .* timed out after 10 seconds' <<< "$out"
	# Other requests (if any) that started gfarm-mount while gfsched hung
	# time out after GFARM_MOUNT_TIMEOUT of the container (default 60).
	others_timeout=$(( $(c_root 'echo ${GFARM_MOUNT_TIMEOUT:-60}') + 15 ))
	for ((i = 0; i < others_timeout; i++)); do
		[ "$(c_root "ps -eo args | grep -c '^/bin/bash /nc-gfarm/gfarm-mount'")" -eq 0 ] && break
		[ $i -eq 1 ] && echo "  waiting for gfarm-mount of other requests (up to ${others_timeout}s)"
		sleep 1
	done
	check "no lock is left after the timeout" test "$(c_root "ls -d '$MP.lock' 2>/dev/null | wc -l")" -eq 0
	check "no gfarm-mount process is left" test "$(c_root "ps -eo args | grep -c '^/bin/bash /nc-gfarm/gfarm-mount'")" -eq 0
	c_root "mv -f '$S.regression' '$S'"
	read -r code entries secs <<< "$(propfind)"
	check "storage is available again when gfsched responds (code=$code)" test "$code" = 207 -a "$entries" = "$ENTRIES"
else
	skip "timeout (INTRUSIVE=0)"
fi

########################################################################
section "gfstatus -S timeout (INTRUSIVE)"

if [ "$INTRUSIVE" = 1 ]; then
	G=$(c_root "command -v gfstatus")
	c_root "mkdir -p /tmp/regression-sa && mv /gf/SUPPORT_AUTH_TYPE_* /tmp/regression-sa/ 2>/dev/null; mv '$G' '$G.regression' && printf '#!/bin/sh\nexec sleep 300\n' > '$G' && chmod 755 '$G'"
	RESTORE_CMDS+=("[ -f '$G.regression' ] && mv -f '$G.regression' '$G'; pkill -f '^sleep 300\$'; [ -z \"\$(ls /gf/SUPPORT_AUTH_TYPE_* 2>/dev/null)\" ] && mv /tmp/regression-sa/* /gf/ 2>/dev/null; rm -rf /tmp/regression-sa; true")
	out=$(helper -e GFARM_MOUNT_TIMEOUT=5 "$NC_CONTAINER" php "$HELPER" construct "$MOUNT_ID" 2> /dev/null | tail -1)
	echo "  $out"
	check "storage fails with StorageNotAvailableException after GFARM_MOUNT_TIMEOUT=5" \
		grep -q 'StorageNotAvailableException: gfstatus -S timed out after 5 seconds' <<< "$out"
	check "detection result is not saved when gfstatus -S times out" \
		test "$(c_root "ls /gf | grep -c SUPPORT_AUTH_TYPE_")" -eq 0
	c_root "mv -f '$G.regression' '$G'; pkill -f '^sleep 300\$'; true"
	out=$(helper "$NC_CONTAINER" php "$HELPER" construct "$MOUNT_ID" 2> /dev/null)
	check "storage initializes after gfstatus responds" \
		test "$out" = OK -a "$(c_root "ls /gf | grep -c SUPPORT_AUTH_TYPE_")" -eq 4
else
	skip "gfstatus -S timeout (INTRUSIVE=0)"
fi

########################################################################
section "jwt-agent timeout (INTRUSIVE)"

if [ "$INTRUSIVE" = 1 ] && [ "$AUTH" = gfarm_xoauth2_jwtagent ]; then
	C=$(c_root "command -v jwt-agent-core")
	# stop jwt-agent and unmount, so that the next mount logs on
	helper "$NC_CONTAINER" php "$HELPER" umount_static 0 "$MP" > /dev/null 2>&1
	c_root "mv '$C' '$C.regression' && printf '#!/bin/sh\nexec sleep 300\n' > '$C' && chmod 755 '$C'"
	RESTORE_CMDS+=("[ -f '$C.regression' ] && mv -f '$C.regression' '$C'; pkill -f '^sleep 300\$'; true")
	out=$(helper -e GFARM_MOUNT_TIMEOUT=10 "$NC_CONTAINER" php "$HELPER" mount "$MOUNT_ID" 2> /dev/null | tail -1)
	echo "  $out"
	check "logon fails with StorageNotAvailableException after GFARM_MOUNT_TIMEOUT=10" \
		grep -q 'StorageNotAvailableException: jwt-agent timed out after 10 seconds' <<< "$out"
	# timeout(1) kills the process group (jwt-agent-core started in the
	# background by jwt-agent)
	sleep 1
	check "no jwt-agent-core is left after the timeout" \
		test "$(c_root "pgrep -fc '^sleep 300\$' || true")" -eq 0
	c_root "mv -f '$C.regression' '$C'; pkill -f '^sleep 300\$'; true"
	read -r code entries secs <<< "$(propfind)"
	check "next access logs on and mounts again (code=$code)" test "$code" = 207 -a "$entries" = "$ENTRIES"
else
	skip "jwt-agent timeout (INTRUSIVE=0 or not XOAUTH2+jwt-agent)"
fi

########################################################################
section "logs"

HASH=${MP##*_}
n=$(c_root "tail -n +$((SYSLOG_START + 1)) /var/log/syslog | grep -c 'dummy: jwt-agent' || true")
check "no logon to the jwt-server with the dummy credentials of the tests ($n)" test "$n" -eq 0
n=$(c_root "tail -n +$((SYSLOG_START + 1)) /var/log/syslog | grep ' php: ' | grep -c -- '$HASH' || true")
check "syslog of the app has no unmasked mountpoint hash ($n)" test "$n" -eq 0
n=$(docker logs --since "$START_TS" "$NC_CONTAINER" 2>&1 | grep -E '^(WARN|ERR|INFO): ' | grep -c -- "$HASH" || true)
check "messages of gfarm-mount have no unmasked mountpoint hash ($n)" test "$n" -eq 0
c_root "tail -n +$((NCLOG_START + 1)) /var/log/nextcloud/nextcloud.log" > "$WORK/nextcloud.log"
python3 - "$WORK/nextcloud.log" > "$WORK/nclog.txt" <<'EOF'
import json, sys
expected = ('too many XOAUTH2+jwt-agent storages', 'regression-test: ')
for line in open(sys.argv[1]):
    try:
        j = json.loads(line)
    except ValueError:
        continue
    if j.get('level', 0) >= 3 and not any(e in j.get('message', '') for e in expected):
        print(j.get('time', ''), j.get('message', '')[:200])
EOF
n=$(helper "$NC_CONTAINER" php "$HELPER" password_in_log "$MOUNT_ID" "$NCLOG_START" 2> /dev/null | tail -1)
check "nextcloud.log does not contain the password of the storage ($n)" test "$n" = 0
n=$(wc -l < "$WORK/nclog.txt")
[ "$n" -gt 0 ] && sed "$MASK; s/^/    /" "$WORK/nclog.txt" | head -5
check "no unexpected errors in nextcloud.log ($n)" test "$n" -eq 0

########################################################################
echo
echo "### result: PASS=$PASS FAIL=$FAIL SKIP=$SKIP ($(( $(date +%s) - START_TS ))s)"
for t in "${FAILED_TESTS[@]}"; do echo "  failed: $t"; done
[ "$FAIL" -eq 0 ]
