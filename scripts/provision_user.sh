#!/usr/bin/env bash
# إنشاء مستخدم جديد: صندوق بريد في mailcow (API) + تهيئة حصة سحابية في Nextcloud
# الاستخدام: ./provision_user.sh ahmed "أحمد علي" 'كلمة-مرور' [حصة_بريد_MB=5120] [حصة_سحابة=20GB]
# وللدفعة (100 مستخدم): while IFS=, read u n p; do ./provision_user.sh "$u" "$n" "$p"; done < users.csv
set -euo pipefail
: "${MAILCOW_API_KEY:?}"; : "${MAILCOW_HOST:=mail.corp.local}"; : "${NC_CONTAINER:=cloud-nextcloud-1}"
U="$1"; NAME="$2"; PASS="$3"; MQ="${4:-5120}"; CQ="${5:-20GB}"

curl -sS --cacert /etc/corp-ca/ca.pem -X POST "https://$MAILCOW_HOST/api/v1/add/mailbox" \
  -H "X-API-Key: $MAILCOW_API_KEY" -H 'Content-Type: application/json' \
  -d "{\"local_part\":\"$U\",\"domain\":\"corp.local\",\"name\":\"$NAME\",\"quota\":\"$MQ\",
       \"password\":\"$PASS\",\"password2\":\"$PASS\",\"active\":\"1\",\"force_pw_update\":\"0\"}"
echo

# Nextcloud يصادق على IMAP (Dovecot) عبر تطبيق user_external => نفس كلمة المرور. نُنشئ الحساب مسبقاً لضبط الحصة.
docker exec -u www-data -e OC_PASS="$PASS" "$NC_CONTAINER" php occ user:add --display-name="$NAME" \
  --password-from-env "$U@corp.local" 2>/dev/null || true   # إن وُجد مسبقاً يُتجاهل
docker exec -u www-data "$NC_CONTAINER" php occ user:setting "$U@corp.local" files quota "$CQ"

# ليرى المستخدم أرشيفه فقط: يُضاف لمجموعة archive-readers ثم ACL على مجلديه in/out
# (يتطلب ARCHIVE_FID من nextcloud_setup.sh وتفعيل ACL: occ groupfolders:permissions $ARCHIVE_FID --enable)
# تحقق من صيغة الأمر في إصدارك: occ groupfolders:permissions --help
if [ -n "${ARCHIVE_FID:-}" ]; then
  for d in in out; do
    docker exec -u www-data "$NC_CONTAINER" php occ groupfolders:permissions "$ARCHIVE_FID" "/$d/$U@corp.local" \
      -u "$U@corp.local" -- +read || true
  done
fi
