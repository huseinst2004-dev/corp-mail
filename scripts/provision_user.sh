#!/usr/bin/env bash
# إنشاء مستخدم بريد في mailcow عبر API. حساب Nextcloud يُنشأ تلقائياً عند أول دخول (user_external)
# وحصة السحابة الافتراضية من nextcloud_setup.sh، ومجلد أرشيفه يُشارَك معه تلقائياً بعد ظهوره.
# الاستخدام:  MAILCOW_API_KEY=... ./provision_user.sh ahmed "أحمد علي" 'كلمة-مرور' [حصة_بريد_MB=5120]
# دفعة:       while IFS=, read -r u n p; do ./provision_user.sh "$u" "$n" "$p"; done < users.csv
# تنبيه: كلمة المرور تظهر في قائمة العمليات أثناء التشغيل؛ شغّله على السيرفر وحده واطلب من المستخدم تغييرها.
set -euo pipefail
: "${MAILCOW_API_KEY:?}"; : "${MAILCOW_HOST:=mail.corp.local}"
U="$1"; NAME="$2"; PASS="$3"; MQ="${4:-5120}"

PAYLOAD=$(python3 - "$U" "$NAME" "$PASS" "$MQ" <<'PY'
import json, sys
u, n, p, q = sys.argv[1:5]
print(json.dumps({"local_part": u, "domain": "corp.local", "name": n, "quota": q,
                  "password": p, "password2": p, "active": "1", "force_pw_update": "1"}))
PY
)
OUT=$(curl -sS --cacert /etc/corp-ca/ca.pem -X POST "https://$MAILCOW_HOST/api/v1/add/mailbox" \
  -H "X-API-Key: $MAILCOW_API_KEY" -H 'Content-Type: application/json' -d "$PAYLOAD")
echo "$OUT"
echo "$OUT" | grep -q '"type":"success"' || { echo "فشل إنشاء $U@corp.local" >&2; exit 1; }
