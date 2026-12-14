#!/usr/bin/env bash
# نسخ احتياطي ليلي (cron 02:00):  0 2 * * * /opt/corpmail/scripts/backup.sh >> /var/log/corp-backup.log 2>&1
# الوجهة: قرص/NAS منفصل مركّب على /backup (+ نسخة أسبوعية على قرص USB يُخرَج من الموقع)
set -euo pipefail
export RESTIC_REPOSITORY=/backup/restic RESTIC_PASSWORD_FILE=/root/.restic-pass
MC=/opt/mailcow-dockerized
NC=${NC_CONTAINER:-cloud-nextcloud-1}          # يتطلب COMPOSE_PROJECT_NAME=cloud في .env
DB=${DB_CONTAINER:-cloud-db-1}

mkdir -p /backup/mailcow /backup/restic
restic snapshots >/dev/null 2>&1 || restic init

# 1) البريد + قواعد mailcow (سكربت mailcow الرسمي)
MAILCOW_BACKUP_LOCATION=/backup/mailcow THREADS=4 \
  $MC/helper-scripts/backup_and_restore.sh backup all --delete-days 7

# 2) Nextcloud: وضع الصيانة لثبات اللقطة. trap يضمن إيقافه حتى عند فشل أي خطوة
#    (وإلا يبقى النظام معطلاً للمستخدمين). archiver يعيد المحاولة تلقائياً أثناء الصيانة.
trap 'docker exec -u www-data "$NC" php occ maintenance:mode --off || true' EXIT
docker exec -u www-data "$NC" php occ maintenance:mode --on
docker exec "$DB" sh -c 'mariadb-dump -uroot -p"$MYSQL_ROOT_PASSWORD" --single-transaction nextcloud' \
  | gzip > /backup/nextcloud-db-$(date +%F).sql.gz
restic backup /data/cloud/files /data/cloud/html /data/cloud/archiver-index /backup/mailcow \
  /backup/nextcloud-db-$(date +%F).sql.gz --tag nightly
docker exec -u www-data "$NC" php occ maintenance:mode --off
trap - EXIT

# 3) الاحتفاظ + فحص سلامة
restic forget --keep-daily 14 --keep-weekly 8 --keep-monthly 12 --prune
restic check --read-data-subset=5%
find /backup -maxdepth 1 -name 'nextcloud-db-*.sql.gz' -mtime +14 -delete

# نسخة خارج الموقع (أسبوعياً، اختياري): rsync -a --delete /backup/restic/ /mnt/usb/restic/
# الاستعادة: restic restore latest --target /  ثم  backup_and_restore.sh restore  ثم  gunzip < db.sql.gz | mariadb nextcloud
