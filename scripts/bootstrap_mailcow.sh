#!/usr/bin/env bash
# بعد تشغيل mailcow وإنشاء API Key (read-write) من لوحة الإدارة:
#   MAILCOW_API_KEY=xxxx ARCH_MAIL_PASS='...' ./bootstrap_mailcow.sh
set -euo pipefail
: "${MAILCOW_API_KEY:?}"; : "${ARCH_MAIL_PASS:?}"
H=https://mail.corp.local/api/v1
api() { curl -sS --cacert /etc/corp-ca/ca.pem -X POST "$H/$1" -H "X-API-Key: $MAILCOW_API_KEY" \
        -H 'Content-Type: application/json' -d "$2"; echo; }

api add/domain '{"domain":"corp.local","active":"1","quota":"600000","mailboxes":"200","defquota":"5120","maxquota":"20480"}'

for b in arch-in arch-out; do
  api add/mailbox "{\"local_part\":\"$b\",\"domain\":\"corp.local\",\"name\":\"$b\",\"quota\":\"102400\",
    \"password\":\"$ARCH_MAIL_PASS\",\"password2\":\"$ARCH_MAIL_PASS\",\"active\":\"1\",\"force_pw_update\":\"0\"}"
done

# BCC: كل رسالة واردة لنطاق corp.local -> arch-in ، وكل صادرة من النطاق -> arch-out
api add/bcc '{"local_dest":"corp.local","type":"rcpt",  "bcc_dest":"arch-in@corp.local", "active":"1"}'
api add/bcc '{"local_dest":"corp.local","type":"sender","bcc_dest":"arch-out@corp.local","active":"1"}'
echo "تحقق من النتيجة في: Configuration > Routing > BCC Maps"
