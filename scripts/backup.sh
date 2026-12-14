#!/usr/bin/env bash
# نسخ احتياطي ليلي (cron 02:00):  0 2 * * * /opt/corpmail/scripts/backup.sh >> /var/log/corp-backup.log 2>&1
# الوجهة: قرص/NAS منفصل مركّب على /backup  (+ نسخة أسبوعية على قرص USB يُخرَج من الموقع)
set -euo pipefail
export RESTIC_REPOSITORY=/backup/restic RESTIC_PASSWORD_FILE=/root/.restic-pass
MC=/opt/mailcow-dockerized
NC=cloud-nextcloud-1

# 1) البريد + قواعد mailcow (سكربت mailcow الرسمي: vmail, mysql, redis, rspamd, crypt)
MAILCOW_BACKUP_LOCATION=/backup/mailcow THREADS=4 $MC/helper-scripts/backup_and_restore.sh backup all --delete-days 7

# 2) Nextcloud: وضع الصيانة لثبات اللقطة، ثم dump لقاعدة البيانات
docker exec -u www-data $NC php occ maintenance:mode --on
docker exec cloud-db-1 sh -c 'mariadb-dump -uroot -p"$MYSQL_ROOT_PASSWORD" --single-transaction nextcloud' | gzip > /backup/nextcloud-db-$(date +%F).sql.gz
restic backup /data/cloud/files /data/cloud/html /data/cloud/archiver-index /backup/mailcow --tag nightly
docker exec -u www-data $NC php occ maintenance:mode --off

# 3) سياسة الاحتفاظ + فحص سلامة
restic forget --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --prune
restic check --read-data-subset=5%
find /backup -name 'nextcloud-db-*.sql.gz' -mtime +14 -delete

# الاستعادة:  restic restore latest --target /  ثم  backup_and_restore.sh restore  ثم  gunzip < db.sql.gz | mariadb nextcloud
