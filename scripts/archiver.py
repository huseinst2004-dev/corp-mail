#!/usr/bin/env python3
"""
أرشفة المرفقات المارة عبر خادم البريد.

الآلية: mailcow يرسل نسخة BCC من كل رسالة صادرة إلى arch-out@ ومن كل واردة إلى arch-in@
(Configuration > Routing > BCC Maps). هذا السكربت:
  1) يقرأ الصندوقين عبر IMAP (TLS بشهادة الـCA الداخلية)
  2) يستخرج كل مرفق ويحسب SHA256
  3) يرفعه عبر WebDAV إلى Nextcloud في  Mail-Archive/{in|out}/{user}/{YYYY}/{MM}/
  4) يفهرسه في SQLite (FTS5) للبحث
  5) يضع \\Seen على الرسالة فقط بعد نجاح الرفع الكامل  => عند انقطاع الشبكة تُعاد المحاولة تلقائياً (استئناف)
"""
import email, email.policy, email.utils, hashlib, imaplib, os, re, sqlite3, ssl, sys, time
from urllib.parse import quote
import requests

E = os.environ
LOCAL = E["LOCAL_DOMAIN"].lower()
BOXES = {E["IMAP_USER_IN"]: "in", E["IMAP_USER_OUT"]: "out"}
NC, NC_AUTH = E["NC_URL"].rstrip("/"), (E["NC_USER"], E["NC_PASS"])
ROOT = "Mail-Archive"
POLL = int(E.get("POLL_SECONDS", "30"))

db = sqlite3.connect(E["INDEX_DB"])
db.executescript("""
CREATE TABLE IF NOT EXISTS files(id INTEGER PRIMARY KEY, sha256 TEXT, direction TEXT, user TEXT,
  sender TEXT, recipients TEXT, subject TEXT, date TEXT, filename TEXT, size INTEGER, path TEXT,
  UNIQUE(user, direction, path));
CREATE VIRTUAL TABLE IF NOT EXISTS files_fts USING fts5(subject, filename, sender, recipients, user,
  content='files', content_rowid='id');
""")

def safe(s, n=80):
    s = re.sub(r'[\\/:*?"<>|\r\n\t]+', "_", s or "").strip(" .") or "unnamed"
    return s[:n]

def mkcols(path):
    cur = ""
    for part in path.split("/")[:-1]:
        cur += "/" + quote(part)
        r = requests.request("MKCOL", NC + cur, auth=NC_AUTH, timeout=60)
        if r.status_code not in (201, 405):  # 405 = موجود مسبقاً
            r.raise_for_status()

def upload(path, data):
    mkcols(path)
    # رفع كامل بملف واحد؛ الملفات الصغيرة (مرفقات بريد <= 25MB) لا تحتاج chunking
    r = requests.put(NC + "/" + quote(path), data=data, auth=NC_AUTH, timeout=(10, 600))
    r.raise_for_status()

def addrs(msg, *hdrs):
    vals = []
    for h in hdrs:
        vals += [str(x) for x in msg.get_all(h, [])]
    return [a.lower() for _, a in email.utils.getaddresses(vals) if a]

def users_for(msg, direction):
    pool = addrs(msg, "From") if direction == "out" else addrs(msg, "To", "Cc", "Delivered-To", "X-Original-To")
    return sorted({a for a in pool if a.endswith("@" + LOCAL)
                   and a not in {k.lower() for k in BOXES}})

def process(raw, direction):
    msg = email.message_from_bytes(raw, policy=email.policy.default)
    sender = ", ".join(addrs(msg, "From")); rcpts = ", ".join(addrs(msg, "To", "Cc"))
    subject = str(msg.get("Subject", ""))
    try: dt = email.utils.parsedate_to_datetime(str(msg["Date"]))
    except Exception: dt = None
    from datetime import datetime, timezone
    dt = dt or datetime.now(timezone.utc)
    users = users_for(msg, direction) or ["_unknown"]
    atts = [p for p in msg.walk() if p.get_content_disposition() == "attachment"
            or (p.get_filename() and p.get_content_maintype() != "multipart")]
    for part in atts:
        data = part.get_payload(decode=True) or b""
        if not data: continue
        name = safe(part.get_filename() or "attachment.bin")
        sha = hashlib.sha256(data).hexdigest()
        for u in users:
            rel = f"{ROOT}/{direction}/{safe(u)}/{dt:%Y}/{dt:%m}/{dt:%Y%m%d-%H%M%S}_{sha[:8]}_{name}"
            if db.execute("SELECT 1 FROM files WHERE user=? AND direction=? AND path=?",
                          (u, direction, rel)).fetchone():
                continue  # تمت أرشفته سابقاً (إعادة محاولة)
            upload(rel, data)
            cur = db.execute("INSERT INTO files(sha256,direction,user,sender,recipients,subject,date,filename,size,path)"
                             " VALUES(?,?,?,?,?,?,?,?,?,?)",
                             (sha, direction, u, sender, rcpts, subject, dt.isoformat(), name, len(data), rel))
            db.execute("INSERT INTO files_fts(rowid,subject,filename,sender,recipients,user) VALUES(?,?,?,?,?,?)",
                       (cur.lastrowid, subject, name, sender, rcpts, u))
            db.commit()
            print(f"[+] {direction} {u} {name} ({len(data)} B)", flush=True)

def run_box(user, direction):
    ctx = ssl.create_default_context(cafile=E.get("SSL_CAFILE"))
    m = imaplib.IMAP4_SSL(E["IMAP_HOST"], 993, ssl_context=ctx, timeout=60)
    try:
        m.login(user, E["IMAP_PASS"]); m.select("INBOX")
        _, ids = m.search(None, "UNSEEN")
        for i in ids[0].split():
            _, d = m.fetch(i, "(BODY.PEEK[])")
            process(d[0][1], direction)
            m.store(i, "+FLAGS", "\\Seen")   # بعد النجاح فقط
    finally:
        try: m.logout()
        except Exception: pass

if __name__ == "__main__":
    print("archiver started", flush=True)
    while True:
        for u, d in BOXES.items():
            try: run_box(u, d)
            except Exception as e:   # انقطاع شبكة/سيرفر: نعيد المحاولة في الدورة التالية
                print(f"[!] {u}: {e}", file=sys.stderr, flush=True)
        time.sleep(POLL)
