#!/usr/bin/env bash
# إعداد Nextcloud لمرة واحدة بعد أول تشغيل. يحتاج: ARCH_NC_PASS (كلمة مرور archivebot = ARCH_NC_APP_PASS في .env)
set -euo pipefail
: "${ARCH_NC_PASS:?}"; C=${NC_CONTAINER:-cloud-nextcloud-1}
occ() { docker exec -u www-data -e OC_PASS="${OC_PASS:-}" "$C" php occ "$@"; }

# الثقة بالـCA الداخلية داخل الحاوية (أعد تشغيل السطر بعد أي إعادة إنشاء للحاوية)
docker exec "$C" update-ca-certificates

occ app:install user_external   || true
occ app:install groupfolders    || true
occ app:enable  admin_audit files_versions groupfolders user_external

# مصادقة IMAP على Dovecot = حساب موحّد
occ config:system:set user_backends 0 class     --value OC_User_IMAP
occ config:system:set user_backends 0 arguments 0 --value '{mail.corp.local:993/imap/ssl}INBOX'
occ config:system:set default_phone_region --value IQ
occ config:system:set filelocking.enabled --type boolean --value true
occ config:system:set auth.bruteforce.protection.enabled --type boolean --value true
occ config:system:set maintenance_window_start --type integer --value 1
occ config:app:set files max_chunk_size --value 10485760    # 10MB لكل قطعة: يتحمل اللاسلكي

# حساب الأرشفة (محلي، ليس من IMAP) + مجموعة المدققين
OC_PASS="$ARCH_NC_PASS" occ user:add --display-name="Archive Bot" --password-from-env archivebot || true
occ group:add auditors || true
occ group:add archive-writers || true; occ group:adduser archive-writers archivebot

# مجلد الأرشيف المشترك: archivebot يكتب، المدققون يقرؤون
occ groupfolders:create Mail-Archive
FID=$(occ groupfolders:list --output=json | python3 -c "import sys,json;print([f['id'] for f in json.load(sys.stdin) if f['mount_point']=='Mail-Archive'][0])")
occ groupfolders:group "$FID" archive-writers write create delete share
occ groupfolders:group "$FID" auditors read
echo "Mail-Archive folder id = $FID"
# صلاحية كل مستخدم على مجلده فقط (ACL) تُضاف عند إنشائه — انظر provision_user.sh (متغير ARCHIVE_FID)
