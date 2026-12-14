#!/usr/bin/env bash
# تثبيت تجريبي كامل على VM (Ubuntu/Debian) بأمر واحد. للاختبار فقط.
#   git clone https://github.com/huseinst2004-dev/corp-mail /opt/corpmail
#   sudo bash /opt/corpmail/scripts/vm_install.sh
# متغيرات اختيارية:  UPSTREAM_DNS=10.0.2.3 (إن فشل unbound)  SERVER_IP=192.168.10.10  CLAMD=y (تفعيل ClamAV، يحتاج 8GB+)  MAILCOW_API_KEY=...  TZ_NAME=Asia/Baghdad
# كلمات المرور المولّدة تُحفظ في /root/corpmail-credentials.txt
set -euo pipefail
[ "$(id -u)" = 0 ] || { echo "شغّله بـ sudo"; exit 1; }

REPO="$(cd "$(dirname "$0")/.." && pwd)"
MC=/opt/mailcow-dockerized
CREDS=/root/corpmail-credentials.txt
SERVER_IP="${SERVER_IP:-$(hostname -I | awk '{print $1}')}"
TZ_NAME="${TZ_NAME:-Asia/Baghdad}"
rnd() { openssl rand -base64 24 | tr -d '/+=' | cut -c1-20; }
step() { echo; echo "=== $* ==="; }
wait_for() { # wait_for "وصف" أمر...
  local what="$1"; shift; local i
  for i in $(seq 1 90); do "$@" >/dev/null 2>&1 && return 0; sleep 10; done
  echo "انتهت المهلة بانتظار: $what" >&2; exit 1
}

step "1/8 الحزم والـ Docker (IP السيرفر: $SERVER_IP)"
export DEBIAN_FRONTEND=noninteractive
apt-get update -qq
apt-get install -y -qq dnsmasq git python3 restic curl openssl ca-certificates >/dev/null
command -v docker >/dev/null || curl -fsSL https://get.docker.com | sh
hostnamectl set-hostname mail.corp.local
grep -q "mail.corp.local" /etc/hosts || echo "$SERVER_IP mail.corp.local cloud.corp.local autodiscover.corp.local autoconfig.corp.local" >> /etc/hosts
mkdir -p /data/cloud/{db,html,files,archiver-index}

step "2/8 DNS داخلي (dnsmasq)"
sed "s/192\.168\.10\.10/$SERVER_IP/g" "$REPO/dns/dnsmasq.conf" > /etc/dnsmasq.conf
systemctl enable --now dnsmasq && systemctl restart dnsmasq

step "3/8 سلطة الشهادات"
bash "$REPO/scripts/ca-setup.sh"

step "4/8 mailcow"
[ -d "$MC" ] || git clone --depth 1 https://github.com/mailcow/mailcow-dockerized "$MC"
cd "$MC"
[ -f mailcow.conf ] || MAILCOW_HOSTNAME=mail.corp.local MAILCOW_TZ="$TZ_NAME" MAILCOW_BRANCH=master ./generate_config.sh
sed -i 's/^SKIP_LETS_ENCRYPT=.*/SKIP_LETS_ENCRYPT=y/' mailcow.conf
sed -i "s/^SKIP_CLAMD=.*/SKIP_CLAMD=$([ "${CLAMD:-n}" = y ] && echo n || echo y)/" mailcow.conf
sed -i 's/^ADDITIONAL_SAN=.*/ADDITIONAL_SAN=cloud.corp.local/' mailcow.conf
# شبكات تمنع الاستعلام المباشر للجذور (VM بـNAT مثلاً) تُفشل فحص unbound: مرّر إلى DNS الشبكة
if [ -n "${UPSTREAM_DNS:-}" ] && ! grep -q '^forward-zone' data/conf/unbound/unbound.conf; then
  printf '\nforward-zone:\n  name: "."\n  forward-addr: %s\n' "$UPSTREAM_DNS" >> data/conf/unbound/unbound.conf
fi
cp /etc/corp-ca/fullchain.pem data/assets/ssl/cert.pem
cp /etc/corp-ca/server.key    data/assets/ssl/key.pem
cp "$REPO/mailcow/data/conf/nginx/cloud.corp.local.conf" data/conf/nginx/
mkdir -p data/conf/postfix
grep -q '^message_size_limit' data/conf/postfix/extra.cf 2>/dev/null || echo 'message_size_limit = 20971520' >> data/conf/postfix/extra.cf
docker compose pull -q
docker compose up -d
MC_PROJECT=$(grep '^COMPOSE_PROJECT_NAME=' mailcow.conf | cut -d= -f2)
echo "بانتظار تشغيل لوحة mailcow (قد يستغرق عدة دقائق)..."
wait_for "mailcow web" curl -ksf --resolve mail.corp.local:443:127.0.0.1 -o /dev/null https://mail.corp.local/

step "5/8 مفتاح API"
api_ok() { curl -ksf --resolve mail.corp.local:443:127.0.0.1 -H "X-API-Key: $1" \
  https://mail.corp.local/api/v1/get/status/version -o /dev/null; }
if [ -z "${MAILCOW_API_KEY:-}" ] && [ "${AUTO_API_KEY:-y}" = y ]; then
  # للاختبار: توليد مفتاح rw مباشرة في قاعدة mailcow (يتجاوز فحص IP). فشله ليس خطأً: ننتقل للإدخال اليدوي.
  K="$(rnd | cut -c1-6)-$(rnd | cut -c1-6)-$(rnd | cut -c1-6)-$(rnd | cut -c1-6)-$(rnd | cut -c1-6)"
  if ( cd "$MC" && set -a && . ./mailcow.conf && set +a &&
       docker compose exec -T mysql-mailcow mysql -u"$DBUSER" -p"$DBPASS" "$DBNAME" \
       -e "INSERT INTO api (api_key, allow_from, skip_ip_check, created, access, active) VALUES ('$K','',1,NOW(),'rw',1);" ) 2>/dev/null \
     && api_ok "$K"; then
    MAILCOW_API_KEY="$K"; echo "تم توليد مفتاح API تلقائياً."
  else
    echo "تعذّر التوليد التلقائي للمفتاح؛ سيُطلب منك يدوياً."
  fi
fi
if [ -z "${MAILCOW_API_KEY:-}" ]; then
  echo "من المتصفح: https://$SERVER_IP  (مستخدم admin وكلمة moohoo، غيّرها فوراً)"
  echo "System → Access → Edit administrator details → API → فعّل Read/Write، وأضف شبكتك أو فعّل 'Skip IP check'، ثم انسخ المفتاح."
  read -rp "الصق مفتاح API هنا: " MAILCOW_API_KEY
fi
export MAILCOW_API_KEY

step "6/8 كلمات المرور وملف .env"
cd "$REPO"
if [ ! -f .env ]; then
  cat > .env <<EOF
COMPOSE_PROJECT_NAME=cloud
MAILCOW_NET=${MC_PROJECT}_mailcow-network
DB_ROOT_PASS=$(rnd)
DB_PASS=$(rnd)
REDIS_PASS=$(rnd)
NC_ADMIN_PASS=$(rnd)
ARCH_MAIL_PASS=$(rnd)
ARCH_NC_APP_PASS=$(rnd)
EOF
  chmod 600 .env
fi
set -a; . ./.env; set +a
export ARCH_MAIL_PASS
bash scripts/bootstrap_mailcow.sh
# زر الاتصال الصوتي داخل واجهة البريد (يفتح Nextcloud Talk)
# يوضع في بداية الملف: الملف الأصلي يرمي خطأ CKEDITOR في وسطه فلا تصل الشيفرة المضافة في آخره
CJ="$MC/data/conf/sogo/custom-sogo.js"
grep -q mc-call-btn "$CJ" 2>/dev/null || { cat "$REPO/mailcow/call-button.js" "$CJ" > "$CJ.new" && mv "$CJ.new" "$CJ"; }
# SOGo يقرأ النطاقات عند إقلاعه فقط: أعد تشغيله بعد إضافة النطاق وإلا يظهر Unauthorized عند فتح Webmail
( cd "$MC" && docker compose restart sogo-mailcow memcached-mailcow >/dev/null )

step "7/8 Nextcloud + الأرشيف"
cp /etc/corp-ca/ca.pem nextcloud/corp-ca.crt
docker compose -f docker-compose.cloud.yml up -d --build db redis nextcloud nc-cron
echo "بانتظار تثبيت Nextcloud..."
wait_for "nextcloud install" sh -c "docker exec -u www-data cloud-nextcloud-1 php occ status | grep -q 'installed: true'"
ARCH_NC_PASS="$ARCH_NC_APP_PASS" bash scripts/nextcloud_setup.sh
docker compose -f docker-compose.cloud.yml up -d --build archiver

step "8/8 مستخدمان تجريبيان"
: > "$CREDS"; chmod 600 "$CREDS"
{
  echo "mailcow admin: https://mail.corp.local  (admin / moohoo -> غيّرها)"
  echo "nextcloud admin: admin / $NC_ADMIN_PASS"
  echo "archivebot: $ARCH_NC_APP_PASS   arch-in/out: $ARCH_MAIL_PASS"
} >> "$CREDS"
for u in test1 test2; do
  p="$(rnd)"
  bash scripts/provision_user.sh "$u" "Test $u" "$p" >/dev/null && echo "$u@corp.local / $p" >> "$CREDS"
done

cat <<EOF

انتهى. البيانات في $CREDS
اختبر:
  1) من جهازك: اجعل DNS = $SERVER_IP (أو أضف mail.corp.local/cloud.corp.local لملف hosts) وثبّت /etc/corp-ca/ca.pem
  2) https://mail.corp.local  سجّل دخول test1 (سيطلب تغيير كلمة المرور أول مرة) وأرسل لـ test2 رسالة بمرفق
  3) docker logs -f cloud-archiver-1 → يجب أن ترى سطر [+] in/out
  4) https://cloud.corp.local  بنفس بيانات البريد (يظهر مجلد الأرشيف خلال ~10 دقائق)
EOF
