# خادم بريد مؤسسي داخلي (100 مستخدم) — معمارية وخطة تنفيذ

> الملفات هنا **غير مُختبرة على سيرفر فعلي** (لا يوجد Docker/Linux في هذا الجهاز). جرّبها أولاً على VM قبل الإنتاج.

## 1) المخطط المعماري

```
                      شبكة LAN + وصلات لاسلكية بين السويتشات
  ┌────────────┐   ┌────────────┐  ~~Wireless link~~  ┌────────────┐
  │ حاسبات     │───│ Switch A   │────────────────────│ Switch B   │──── حاسبات
  │ Outlook/TB │   └─────┬──────┘                     └────────────┘
  └────────────┘         │ (Wired، يُفضَّل أن يكون السيرفر على السلك)
                  ┌──────▼─────────────────────────────────────────────────┐
                  │  السيرفر الواحد (Linux + Docker)   IP ثابت 192.168.10.10 │
                  │                                                         │
                  │  dnsmasq (DNS داخلي)  corp.local / mail / cloud / MX    │
                  │                                                         │
                  │  ┌─────────── mailcow-dockerized ───────────┐           │
                  │  │ nginx(443) ─┬─ SOGo: Webmail + Calendar  │           │
                  │  │             │   + Contacts + ActiveSync  │           │
                  │  │             └─ Admin UI + API            │           │
                  │  │ Postfix(25/465/587) ─ Rspamd ─ ClamAV    │  BCC      │
                  │  │ Dovecot(IMAP 993 / Sieve / Quota) ◄──────┼───┐       │
                  │  │ MariaDB / Redis   (DAV: CalDAV+CardDAV)  │   │       │
                  │  └──────────────────────────────────────────┘   │       │
                  │        │ nginx يوجّه cloud.corp.local           │       │
                  │  ┌─────▼──────────────── Nextcloud ──┐   ┌──────┴─────┐ │
                  │  │ ملفات المستخدمين + روابط مشاركة   │◄──│ archiver   │ │
                  │  │ Group Folder "Mail-Archive"       │WebDAV│ (Python) │ │
                  │  │ مصادقة IMAP على Dovecot (حساب موحّد)│   │ SQLite FTS │ │
                  │  │ MariaDB + Redis + Audit Log       │   └────────────┘ │
                  │  └───────────────────────────────────┘                  │
                  │  restic + سكربت mailcow  ──►  /backup (قرص/NAS منفصل)   │
                  └─────────────────────────────────────────────────────────┘
```

**تدفق الأرشفة:** رسالة صادرة/واردة ← Postfix يرسل نسخة BCC إلى `arch-out@` / `arch-in@` ← `archiver.py` يستخرج المرفقات ← يرفعها WebDAV إلى
`Mail-Archive/{in|out}/{user}/{YYYY}/{MM}/التاريخ_hash_الاسم` ← فهرسة SQLite FTS5 (بحث بالموضوع/الاسم/المرسل). لا يضع علامة "مقروء" إلا بعد نجاح الرفع، فأي انقطاع لاسلكي يُستأنف تلقائياً.

## 2) المكدس ولماذا

| المكوّن | الاختيار | السبب |
|---|---|---|
| البريد كاملاً | **mailcow-dockerized** | الأقرب لـ Exchange مفتوح المصدر: Postfix+Dovecot+Rspamd+ClamAV+SOGo، لوحة إدارة وAPI وحصص، ActiveSync/CalDAV/CardDAV جاهزة، تحديث وباك أب رسمي بأمر واحد |
| الويب/التقويم/جهات الاتصال | SOGo (ضمن mailcow) | Webmail حديث، تقويم مشترك، مجلدات مشتركة، ActiveSync للموبايل |
| الخزن السحابي | **Nextcloud** | رفع مقسّم (chunked) يستأنف عند الانقطاع، روابط مشاركة داخلية بكلمة مرور/انتهاء، Group Folders، Audit Log، حصص |
| الحساب الموحّد | `user_external` (IMAP→Dovecot) | نفس كلمة مرور البريد بلا خادم LDAP إضافي؛ تغيير كلمة المرور في mailcow يسري على الجميع |
| الأرشفة | `archiver.py` + BCC | لا تعديل على Postfix، يعمل لكل المستخدمين، قابل للاستئناف، بسيط الصيانة |
| DNS | dnsmasq | سطر واحد لكل اسم |
| TLS | CA داخلية (openssl) | شهادة واحدة بـ SAN لـ mail/cloud/autodiscover؛ توزيع الجذر بـ GPO |
| نسخ احتياطي | سكربت mailcow + restic | تشفير، حذف تكراري، احتفاظ، فحص سلامة |

## 3) العتاد المقترح (100 مستخدم + أرشفة)

- **CPU:** 8 أنوية (ClamAV/Rspamd/Nextcloud تستهلك)  — **RAM:** 32 GB (الحد الأدنى 16)
- **النظام + قواعد البيانات:** 2×SSD 480GB (RAID1)
- **البيانات:** 4×6TB HDD/NAS (RAID10 ≈ 12TB صافي): بريد 100×5GB=0.5TB، سحابة 100×20GB=2TB، أرشفة ≈1TB/سنة، مع هامش نمو
- **النسخ الاحتياطي:** قرص/NAS منفصل ≥ 12TB + قرص USB دوري خارج الموقع. RAID ليس نسخاً احتياطياً.
- **UPS** إلزامي. السيرفر على كابل (لا لاسلكي) وبمنفذ Gigabit.

## 4) خطوات التثبيت

1. Ubuntu/Debian Server، IP ثابت، `/data` على RAID10، `hostnamectl set-hostname mail.corp.local`.
2. تثبيت Docker + compose plugin.
3. DNS: عدّل IP في `dns/dnsmasq.conf` ثم اضبط DHCP على الراوتر ليوزّع 192.168.10.10 كـ DNS.
4. CA: `sudo bash scripts/ca-setup.sh`.
5. mailcow:
   ```
   git clone https://github.com/mailcow/mailcow-dockerized /opt/mailcow-dockerized && cd /opt/mailcow-dockerized
   ./generate_config.sh        # MAILCOW_HOSTNAME=mail.corp.local
   ```
   في `mailcow.conf`: `SKIP_LETS_ENCRYPT=y`, `ADDITIONAL_SAN=cloud.corp.local`, `SKIP_CLAMD=n`.
   انسخ `fullchain.pem`→`data/assets/ssl/cert.pem` و`server.key`→`key.pem`، وانسخ `mailcow/data/conf/nginx/cloud.corp.local.conf` إلى `data/conf/nginx/`، ثم `docker compose up -d`.
   من لوحة الإدارة: أضف النطاق `corp.local`، أنشئ `arch-in@` و`arch-out@` وفعّل API Key.
6. BCC: *Configuration → Routing → BCC Maps*: نوع **Recipient** (واردة) → `arch-in@corp.local`، نوع **Sender** (صادرة) → `arch-out@corp.local` على نطاق `corp.local`.
   (ملاحظة: داخلي→داخلي ينتج نسختين، واحدة في كل اتجاه؛ هذا مقصود.)
7. السحابة: أنشئ `.env` (DB_ROOT_PASS, DB_PASS, REDIS_PASS, NC_ADMIN_PASS, ARCH_MAIL_PASS, ARCH_NC_APP_PASS) ثم  
   `docker compose -f docker-compose.cloud.yml up -d db redis nextcloud nc-cron dns`
8. إعداد Nextcloud (مرة واحدة):
   ```
   occ app:install user_external ; occ app:enable files_accesscontrol groupfolders admin_audit
   ```
   في `config.php`: `'user_backends'=>[['class'=>'OC_User_IMAP','arguments'=>['{mail.corp.local:993/imap/ssl}INBOX']]]`,
   `'default_phone_region'`, `'filelocking.enabled'=>true`. أنشئ مستخدم `archivebot` (ومعه App Password) وGroup Folder باسم `Mail-Archive` مع ACL لكل مستخدم على مجلده فقط + مجموعة "المدققون" ترى الكل. ثم شغّل `archiver` .
9. المستخدمون: `scripts/provision_user.sh` (أو CSV لـ100 مستخدم دفعة واحدة).
10. النسخ: `crontab` لـ `scripts/backup.sh`، واختبر **استعادة فعلية** على VM كل ربع سنة.

## 5) الملاءمة للوصلات اللاسلكية

- حدّ المرفق المباشر **15–20MB** (`MESSAGE_SIZE_LIMIT`)، وما فوقه يُرفع إلى Nextcloud ويُرسَل رابطاً (Thunderbird FileLink / إضافة Outlook لـ Nextcloud). هذا يخفف الحمل عن البريد والوصلة.
- Nextcloud: رفع مقسّم بحجم 10MB مع استئناف؛ مهلات nginx بساعة.
- عملاء Outlook: وضع **Cached Exchange / IMAP محلي**، فالانقطاع اللحظي لا يعطّل القراءة والكتابة وتُرسل الرسائل عند عودة الاتصال.
- QoS على السويتش/الراديو للمنافذ 993/587/443 وتحديد عرض النطاق للمزامنة الكبيرة ليلاً.
- حماية: وصلات لاسلكية = شفّر الوصلة نفسها (WPA3/AES) فوق TLS للتطبيقات، وافصل VLAN الإدارة.

## 6) الأمان والتدقيق

- عزل المستخدمين: صناديق Dovecot منفصلة؛ Nextcloud بمساحة لكل مستخدم؛ الأرشيف بـ ACL على مستوى المجلد.
- **Audit:** سجلات Postfix/Dovecot (من وإلى/وقت/IP) + `admin_audit` في Nextcloud (رفع/تنزيل/مشاركة/حذف) → تُجمَّع بـ rsyslog إلى `/var/log/corp-audit/` مع تدوير وحماية بصلاحيات للقراءة فقط.
- 2FA للمديرين، `fail2ban` مدمج في mailcow، جدار ناري: فتح 25/465/587/993/443/53 للـLAN فقط.

## 7) إعداد حاسبات المستخدمين بأقل جهد

1. **نشر الـCA** عبر GPO: `ca.pem` → Trusted Root Certification Authorities (مرة واحدة لكل الحاسبات).
2. **DNS** تلقائي عبر DHCP.
3. **Thunderbird:** يعمل Autoconfig من `https://autoconfig.corp.local/mail/config-v1.1.xml?emailaddress=...` (mailcow يوفّره) — المستخدم يكتب بريده وكلمة المرور فقط. التقويم عبر `https://mail.corp.local/SOGo/dav/` أو إضافة CardBook/Lightning.
4. **Outlook (IMAP/SMTP):** Autodiscover من mailcow يضبطه تلقائياً؛ للتقويم استخدم **Outlook CalDav Synchronizer** أو ActiveSync على الموبايل.
5. **السحابة:** عميل Nextcloud Desktop → `https://cloud.corp.local` بنفس بيانات البريد؛ أو Map WebDAV drive. الويب: `https://cloud.corp.local`.
6. **الموبايل:** حساب Exchange/ActiveSync على `mail.corp.local` (يتطلب تثبيت الـCA على الجهاز).

> حقيقة مهمة: لا يوجد Outlook محلي مع تقويم كامل بلا ActiveSync/MAPI؛ **الميزات التعاونية الكاملة** أفضل عبر SOGo/Thunderbird، وOutlook يعمل بشكل جيد للبريد، وللتقويم عبر المزامنة المذكورة.
