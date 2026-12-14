# صورة Nextcloud الرسمية لا تتضمن امتداد PHP imap (مطلوب لـ user_external) ولا الـCA الداخلية.
# قبل البناء:  cp /etc/corp-ca/ca.pem nextcloud/corp-ca.crt
# ملاحظة: امتداد imap أُزيل من PHP 8.4؛ الصورة 29 تستخدم PHP 8.2/8.3 فيعمل.
FROM nextcloud:29-apache
RUN apt-get update \
 && apt-get install -y --no-install-recommends libc-client-dev libkrb5-dev ca-certificates \
 && rm -rf /var/lib/apt/lists/* \
 && docker-php-ext-configure imap --with-kerberos --with-imap-ssl \
 && docker-php-ext-install -j"$(nproc)" imap
COPY corp-ca.crt /usr/local/share/ca-certificates/corp-ca.crt
RUN update-ca-certificates
