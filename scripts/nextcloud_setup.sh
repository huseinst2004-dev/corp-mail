#!/usr/bin/env bash
# إعداد Nextcloud لمرة واحدة بعد أول تشغيل.  ARCH_NC_PASS = نفس ARCH_NC_APP_PASS في .env
# user_external يُنزَّل من متجر التطبيقات: على شبكة بلا إنترنت نزّله على جهاز آخر
# إلى nextcloud/custom_apps/user_external قبل الخطوة (مرة واحدة).
set -euo pipefail
: "${ARCH_NC_PASS:?}"; C=${NC_CONTAINER:-cloud-nextcloud-1}
occ() { docker exec -u www-data -e OC_PASS="${OC_PASS:-}" "$C" php occ "$@"; }

occ app:install user_external || true
occ app:enable  user_external admin_audit

# مصادقة IMAP على Dovecot = حساب موحّد. لا تُنشئ مستخدمين محليين بنفس الأسماء:
# الحساب يُنشأ تلقائياً عند أول دخول، وكلمة مروره تبقى في Dovecot (تغييرها في mailcow يسري فوراً).
occ config:system:set user_backends 0 class        --value 'OCA\UserExternal\IMAP'
# user_external >= 3.x: معاملات منفصلة (المضيف، المنفذ، التشفير، النطاق، حذف النطاق=false لنبقي البريد الكامل اسماً للدخول)
occ config:system:set user_backends 0 arguments 0 --value mail.corp.local
occ config:system:set user_backends 0 arguments 1 --value 993 --type integer
occ config:system:set user_backends 0 arguments 2 --value ssl
occ config:system:set user_backends 0 arguments 3 --value ''
occ config:system:set user_backends 0 arguments 4 --value false --type boolean

occ config:system:set default_phone_region --value IQ
occ config:system:set filelocking.enabled --type boolean --value true
occ config:system:set auth.bruteforce.protection.enabled --type boolean --value true
occ config:system:set maintenance_window_start --type integer --value 1
occ config:app:set files max_chunk_size --value 10485760     # 10MB لكل قطعة: يتحمل اللاسلكي
occ config:app:set files default_quota --value "20 GB"       # حصة السحابة الافتراضية لكل مستخدم

# مكالمات صوتية/فيديو داخل الشبكة (Nextcloud Talk): نفس حساب البريد. شبكة بلا إنترنت: بلا STUN/TURN عام،
# فالحاسبات على نفس الشبكة تتصل مباشرة. (للاتصال عبر شبكات مختلفة أضف coturn لاحقاً.)
occ app:install spreed || true
occ app:enable spreed
occ config:app:set spreed stun_servers --value '[]'
occ config:app:set spreed turn_servers --value '[]'

# سجل التدقيق (رفع/تنزيل/مشاركة/حذف) في ملف مستقل
occ config:system:set log_type --value file
occ config:system:set logfile_audit --value /var/www/html/data/audit.log

# حساب الأرشفة (محلي) + مجموعة المدققين. الأرشيف في مجلده الخاص ويُشارَك للقراءة فقط:
# الجذر للمدققين، ومجلد كل مستخدم له وحده (يتولى archiver.py ذلك تلقائياً).
OC_PASS="$ARCH_NC_PASS" occ user:add --display-name="Archive Bot" --password-from-env archivebot || true
occ user:setting archivebot files quota none
occ group:add auditors || true
echo "أضف المدققين:  occ group:adduser auditors <user@corp.local>   (بعد أول دخول لكل منهم)"
