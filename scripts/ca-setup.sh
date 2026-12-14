#!/usr/bin/env bash
# إنشاء سلطة شهادات داخلية + شهادة للسيرفر (صالحة 10 سنوات للـCA وسنتين للسيرفر)
set -euo pipefail
D=/etc/corp-ca; mkdir -p $D; cd $D; umask 077
if [ ! -f ca.key ]; then
  openssl genrsa -out ca.key 4096
  openssl req -x509 -new -key ca.key -sha256 -days 3650 -subj "/O=Corp/CN=Corp Internal CA" -out ca.pem
fi
openssl genrsa -out server.key 2048
cat > san.cnf <<EOF
[req]
distinguished_name=dn
req_extensions=v3
prompt=no
[dn]
CN=mail.corp.local
[v3]
subjectAltName=DNS:mail.corp.local,DNS:cloud.corp.local,DNS:autodiscover.corp.local,DNS:autoconfig.corp.local
EOF
openssl req -new -key server.key -out server.csr -config san.cnf
openssl x509 -req -in server.csr -CA ca.pem -CAkey ca.key -CAcreateserial -days 730 -sha256 \
  -extfile san.cnf -extensions v3 -out server.crt
cat server.crt ca.pem > fullchain.pem
echo "انسخ fullchain.pem و server.key إلى mailcow/data/assets/ssl/cert.pem و key.pem"
echo "وزّع ca.pem على الحاسبات (GPO > Trusted Root CAs)"
