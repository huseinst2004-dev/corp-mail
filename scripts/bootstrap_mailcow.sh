#!/usr/bin/env bash
# بعد تشغيل mailcow وإنشاء API Key (read-write) من لوحة الإدارة:
#   MAILCOW_API_KEY=xxxx ARCH_MAIL_PASS='...' ./bootstrap_mailcow.sh
set -euo pipefail
: "${MAILCOW_API_KEY:?}"; : "${ARCH_MAIL_PASS:?}"
H=https://mail.corp.local/api/v1
api() {
  local out; out=$(curl -sS --cacert /etc/corp-ca/ca.pem -X POST "$H/$1" \
    -H "X-API-Key: $MAILCOW_API_KEY" -H 'Content-Type: application/json' -d "$2")
  echo "$out"
  echo "$out" | grep -q '"type":"success"' || echo "!! تحقق من الخطوة: $1" >&2
}

# حصة النطاق الكلية (MB) يجب أن تغطي مجموع الصناديق: 100×5GB + صندوقا الأرشفة 2×100GB ≈ 700GB
api add/domain '{"domain":"corp.local","active":"1","quota":"819200","mailboxes":"200","defquota":"5120","maxquota":"102400"}'
# إعادة التشغيل على نطاق موجود: ثبّت الحدود (حد الصندوق يجب أن يستوعب صندوقي الأرشفة 100GB)
api edit/domain '{"items":["corp.local"],"attr":{"quota":"819200","maxquota":"102400","defquota":"5120"}}'

PASS_JSON=$(python3 -c 'import json,sys;print(json.dumps(sys.argv[1]))' "$ARCH_MAIL_PASS")
for b in arch-in arch-out; do
  api add/mailbox "{\"local_part\":\"$b\",\"domain\":\"corp.local\",\"name\":\"$b\",\"quota\":\"102400\",
    \"password\":$PASS_JSON,\"password2\":$PASS_JSON,\"active\":\"1\",\"force_pw_update\":\"0\"}"
done

# BCC: كل رسالة واردة لنطاق corp.local -> arch-in ، وكل صادرة من النطاق -> arch-out.
# رسالة داخلية->داخلية تنتج نسختين (واحدة لكل اتجاه): مقصود، ويعالجه archiver لكل مستخدم.
api add/bcc '{"local_dest":"corp.local","type":"rcpt",  "bcc_dest":"arch-in@corp.local", "active":"1"}'
api add/bcc '{"local_dest":"corp.local","type":"sender","bcc_dest":"arch-out@corp.local","active":"1"}'
echo "تحقق في: Configuration > Routing > BCC Maps. ملاحظة: صندوقا الأرشفة يحتفظان بنسخ .eml كاملة (مفيد للتدقيق) وحصتهما 100GB؛ راقبهما."
