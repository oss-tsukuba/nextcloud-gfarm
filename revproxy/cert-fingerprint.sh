#!/bin/sh

DIR=/etc/nginx/certs

find "${DIR}" -name '*.crt' | while IFS= read -r f; do
    echo "filename: $f"
    printf '    '
    openssl x509 -fingerprint -noout -sha1 -in "$f"
    printf '    '
    openssl x509 -fingerprint -noout -sha256 -in "$f"
done
