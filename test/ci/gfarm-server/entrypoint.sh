#!/bin/bash
#
# Set up and run a minimal Gfarm file system (gfmd + gfsd + PostgreSQL)
# for the regression test.  Not for production.
#
# - hostname: gfarm (gfmd: 601, gfsd: 600)
# - authentication: tls_sharedsecret (and sharedsecret)
# - Gfarm user: alice (shared key: /home/alice/.gfarm_shared_key),
#   Gfarm directory /home/alice with some files
# - outputs for the client (Nextcloud-Gfarm) in $OUT:
#     gfarm_conf/gfarm2.conf  (GFARM_CONF_DIR)
#     certs/                  (TLS_CERTIFICATES_DIR: CA certificate)
#     ready                   (created when the servers are ready)

set -eu -o pipefail

OUT=${OUT:-/ci}
HOST=$(hostname)
ADMIN=gfadmin
USER1=alice
CONF=/usr/local/etc
CERT_DIR=/etc/pki/tls/certs
KEY_DIR=/etc/pki/tls/private

as() { local u=$1; shift; su "$u" -c "$*"; }

setup() {
	rm -f "$OUT/ready"
	for u in $ADMIN _gfarmfs $USER1; do
		id "$u" > /dev/null 2>&1 || useradd -m "$u"
	done

	# TLS: CA and the server certificate (CN and SAN: hostname)
	mkdir -p "$CERT_DIR/gfarm" "$KEY_DIR"
	openssl req -x509 -newkey rsa:2048 -nodes -days 3650 \
		-subj "/CN=Gfarm CI CA" -keyout /root/ca.key -out "$CERT_DIR/gfarm/ca.crt" 2> /dev/null
	openssl req -newkey rsa:2048 -nodes -subj "/CN=$HOST" \
		-addext "subjectAltName=DNS:$HOST" \
		-keyout "$KEY_DIR/gfmd.key" -out /root/server.csr 2> /dev/null
	openssl x509 -req -in /root/server.csr -CA "$CERT_DIR/gfarm/ca.crt" \
		-CAkey /root/ca.key -CAcreateserial -days 3650 -copy_extensions copy \
		-out "$CERT_DIR/server.crt" 2> /dev/null
	openssl rehash "$CERT_DIR/gfarm"
	# gfsd runs as _gfarmfs
	install -m 600 -o _gfarmfs "$KEY_DIR/gfmd.key" "$KEY_DIR/gfsd.key"

	# gfmd and the metadata (PostgreSQL)
	config-gfarm -N -A $ADMIN -b postgresql -h "$HOST"
	cat >> "$CONF/gfmd.conf" <<-EOF
	tls_certificate_file $CERT_DIR/server.crt
	tls_key_file $KEY_DIR/gfmd.key
	EOF
	# config-gfarm adds spool_server_cred_* for GSI; with them, the
	# client does not accept the TLS certificate of gfsd
	sed -i '/^spool_server_cred_/d' "$CONF/gfarm2.conf"

	# gfsd
	config-gfsd -N -h "$HOST" /var/gfarm-spool
	cp "$CONF/gfarm2.conf" "$CONF/gfsd.conf"
	cat >> "$CONF/gfsd.conf" <<-EOF
	tls_certificate_file $CERT_DIR/server.crt
	tls_key_file $KEY_DIR/gfsd.key
	EOF

	for u in $ADMIN _gfarmfs $USER1; do
		as "$u" "gfkey -f -p 31536000" > /dev/null
	done
}

start_gfmd() {
	/etc/init.d/gfarm-pgsql start
	/usr/local/sbin/gfmd -P /var/run/gfmd.pid -f "$CONF/gfmd.conf"
	for _ in $(seq 30); do
		as $ADMIN "gfls /" > /dev/null 2>&1 && return 0
		sleep 1
	done
	echo "gfmd does not respond"
	return 1
}

# gfsd exits if the host is not registered (gfhost)
start_gfsd() {
	/usr/local/sbin/gfsd -P /var/run/gfsd.pid -f "$CONF/gfsd.conf" \
		-h "$HOST" -r /var/gfarm-spool
	for _ in $(seq 30); do
		[ -n "$(as $USER1 "gfsched -w" 2> /dev/null)" ] && return 0
		sleep 1
	done
	echo "gfsd is not available"
	return 1
}

register() {
	as $ADMIN "gfhost -c -a $(uname -m) -p 600 -n 2 $HOST"
	as $ADMIN "gfgroup -m -a gfarmroot $ADMIN"
	as $ADMIN "gfuser -c $USER1 $USER1 /home/$USER1 ''"
	as $ADMIN "gfmkdir -p /home/$USER1 && gfchown $USER1 /home/$USER1"
}

create_files() {
	as $USER1 "set -e; cd /tmp; for i in 1 2 3; do echo file\$i > f\$i.txt; gfreg f\$i.txt /home/$USER1/file\$i.txt; rm f\$i.txt; done; gfmkdir /home/$USER1/dir"
}

client_conf() {
	mkdir -p "$OUT/gfarm_conf" "$OUT/certs"
	cat > "$OUT/gfarm_conf/gfarm2.conf" <<-EOF
	metadb_server_host $HOST
	metadb_server_port 601
	EOF
	cp -P "$CERT_DIR"/gfarm/*.crt "$CERT_DIR"/gfarm/*.0 "$OUT/certs/"
	chmod -R a+rX "$OUT/gfarm_conf" "$OUT/certs"
}

if [ ! -f "$CONF/gfmd.conf" ]; then
	setup
	start_gfmd
	register
	start_gfsd
	create_files
	client_conf
else
	start_gfmd
	start_gfsd
fi
as $USER1 "gfls -l /home/$USER1"
touch "$OUT/ready"
echo "Gfarm servers are ready"

# keep running while gfmd is running
while kill -0 "$(cat /var/run/gfmd.pid)" 2> /dev/null; do
	sleep 5
done
echo "gfmd exited"
exit 1
