#!/usr/bin/env python3
"""
أرشفة المرفقات المارة عبر خادم البريد.

mailcow يرسل نسخة BCC من كل رسالة صادرة إلى arch-out@ ومن كل واردة إلى arch-in@.
هذا السكربت: يقرأ الصندوقين (IMAP+TLS) ← يستخرج المرفقات ← يرفعها WebDAV إلى
Mail-Archive/{in|out}/{user}/{YYYY}/{MM}/ ← يفهرسها في SQLite FTS5 ← يشارك مجلد كل مستخدم
معه (قراءة فقط) ومجلد الجذر مع مجموعة المدققين.

المتانة:
 - \\Seen لا يوضع إلا بعد نجاح رفع كل المرفقات؛ خطأ شبكة/سيرفر => تُترك الرسالة وتُعاد المحاولة.
 - مسار الملف حتمي (التاريخ من INTERNALDATE إن غاب Date) فإعادة المحاولة تكتب فوق نفس الملف ولا تكرّره.
 - رسالة تالفة (خطأ غير شبكي) لا تعطل الباقي: تُعلَّم \\Flagged ويُتخطى مرورها.
"""
import email, email.policy, email.utils, hashlib, imaplib, os, re, sqlite3, ssl, sys, time
from datetime import datetime, timezone
from urllib.parse import quote
import requests

E = os.environ
LOCAL = E["LOCAL_DOMAIN"].lower()
BOXES = {E["IMAP_USER_IN"]: "in", E["IMAP_USER_OUT"]: "out"}
NC_DAV = E["NC_URL"].rstrip("/")                     # .../remote.php/dav/files/archivebot
NC_BASE = NC_DAV.split("/remote.php")[0]
NC_AUTH = (E["NC_USER"], E["NC_PASS"])
ROOT = "Mail-Archive"
POLL = int(E.get("POLL_SECONDS", "30"))
AUDITORS = E.get("AUDITORS_GROUP", "auditors")
SKIP_INLINE_BELOW = int(E.get("SKIP_INLINE_BELOW", "204800"))   # صور التوقيع/الشعار المضمّنة
SHARE_RETRY = 600                                    # ثوانٍ بين محاولات المشاركة المعلّقة

db = sqlite3.connect(E["INDEX_DB"])
db.executescript("""
CREATE TABLE IF NOT EXISTS files(id INTEGER PRIMARY KEY, sha256 TEXT, direction TEXT, user TEXT,
  sender TEXT, recipients TEXT, subject TEXT, date TEXT, filename TEXT, size INTEGER, path TEXT,
  UNIQUE(user, direction, path));
CREATE VIRTUAL TABLE IF NOT EXISTS files_fts USING fts5(subject, filename, sender, recipients, user,
  content='files', content_rowid='id');
CREATE TABLE IF NOT EXISTS shares(user TEXT, direction TEXT, PRIMARY KEY(user, direction));
""")

_dirs = set()
RCV_FOR = re.compile(r"\bfor\s+<?([^\s<>;,]+@[^\s<>;,]+)>?", re.I)


def safe(s, n=80):
    s = re.sub(r'[\\/:*?"<>|\r\n\t]+', "_", s or "").strip(" .") or "unnamed"
    return s[:n]


def mkcols(path):
    cur = ""
    for part in path.split("/")[:-1]:
        cur += "/" + quote(part)
        if cur in _dirs:
            continue
        r = requests.request("MKCOL", NC_DAV + cur, auth=NC_AUTH, timeout=60)
        if r.status_code not in (201, 405):          # 405 = موجود مسبقاً
            r.raise_for_status()
        _dirs.add(cur)


def upload(path, data):
    for attempt in (1, 2):
        mkcols(path)
        r = requests.put(NC_DAV + "/" + quote(path), data=data, auth=NC_AUTH, timeout=(10, 600))
        if r.status_code == 409 and attempt == 1:    # مجلد حُذف خارجياً: أعد البناء
            _dirs.clear()
            continue
        r.raise_for_status()
        return


# ---------- المشاركة (OCS) ----------
def share(path, share_type, who):
    r = requests.post(f"{NC_BASE}/ocs/v2.php/apps/files_sharing/api/v1/shares",
                      data={"path": "/" + path, "shareType": share_type, "shareWith": who, "permissions": 1},
                      headers={"OCS-APIRequest": "true", "Accept": "application/json"},
                      auth=NC_AUTH, timeout=30)
    return r.status_code == 200 or (r.status_code == 403 and "already" in r.text.lower())


_auditors_done = False
_last_share = 0.0


def share_pending():
    """مجلد كل مستخدم يُشارَك معه قراءةً فقط حين يوجد حسابه في Nextcloud (أي بعد أول دخول له)."""
    global _auditors_done, _last_share
    if time.time() - _last_share < SHARE_RETRY:
        return
    _last_share = time.time()
    if not _auditors_done:
        try:
            _auditors_done = share(ROOT, 1, AUDITORS)
        except requests.RequestException:
            pass
    rows = db.execute("SELECT DISTINCT user, direction FROM files WHERE user!='_unknown' AND "
                      "(user, direction) NOT IN (SELECT user, direction FROM shares)").fetchall()
    for user, direction in rows:
        try:
            if share(f"{ROOT}/{direction}/{safe(user)}", 0, user):
                db.execute("INSERT OR IGNORE INTO shares VALUES(?,?)", (user, direction))
                db.commit()
        except requests.RequestException:
            return


# ---------- تحليل الرسالة ----------
def addrs(msg, *hdrs):
    vals = []
    for h in hdrs:
        vals += [str(x) for x in msg.get_all(h, [])]
    return [a.lower() for _, a in email.utils.getaddresses(vals) if a]


def users_for(msg, direction):
    if direction == "out":
        pool = addrs(msg, "From")
    else:
        pool = addrs(msg, "To", "Cc", "Delivered-To", "X-Original-To")
        for h in msg.get_all("Received", []):          # يلتقط مستلمين BCC حين يظهرون في Received
            pool += [a.lower() for a in RCV_FOR.findall(str(h))]
    boxes = {k.lower() for k in BOXES}
    return sorted({a for a in pool if a.endswith("@" + LOCAL) and a not in boxes})


def process(raw, direction, idate):
    msg = email.message_from_bytes(raw, policy=email.policy.default)
    sender = ", ".join(addrs(msg, "From"))
    rcpts = ", ".join(addrs(msg, "To", "Cc"))
    subject = str(msg.get("Subject", ""))
    try:
        dt = email.utils.parsedate_to_datetime(str(msg["Date"]))
        if dt.tzinfo is None:
            dt = dt.replace(tzinfo=timezone.utc)
    except Exception:
        dt = idate                                     # حتمي عبر إعادة المحاولة
    users = users_for(msg, direction) or ["_unknown"]

    for part in msg.walk():
        if part.is_multipart():
            continue
        disp, fname = part.get_content_disposition(), part.get_filename()
        is_eml = part.get_content_type() == "message/rfc822"
        if not (disp == "attachment" or fname or is_eml):
            continue
        data = part.get_payload(decode=True)
        if data is None and is_eml:
            data = b"".join(s.as_bytes() for s in part.iter_parts())
        if not data:
            continue
        if disp == "inline" and part.get_content_maintype() == "image" and len(data) < SKIP_INLINE_BELOW:
            continue                                   # صور التوقيع وليست مرفقات حقيقية
        name = safe(fname or ("message.eml" if is_eml else "attachment.bin"))
        sha = hashlib.sha256(data).hexdigest()
        for u in users:
            rel = f"{ROOT}/{direction}/{safe(u)}/{dt:%Y}/{dt:%m}/{dt:%Y%m%d-%H%M%S}_{sha[:8]}_{name}"
            if db.execute("SELECT 1 FROM files WHERE user=? AND direction=? AND path=?",
                          (u, direction, rel)).fetchone():
                continue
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
        m.login(user, E["IMAP_PASS"])
        m.select("INBOX")
        _, ids = m.search(None, "UNSEEN")
        for i in ids[0].split():
            _, d = m.fetch(i, "(INTERNALDATE BODY.PEEK[])")
            tup = imaplib.Internaldate2tuple(d[0][0])
            idate = datetime.fromtimestamp(time.mktime(tup), timezone.utc) if tup else datetime.now(timezone.utc)
            try:
                process(d[0][1], direction, idate)
                m.store(i, "+FLAGS", "\\Seen")             # بعد النجاح فقط
            except OSError:                                # شبكة/Nextcloud: أوقف الدورة وأعد لاحقاً
                raise
            except Exception as e:                         # رسالة تالفة: لا تعطّل الباقي
                print(f"[!] poison message {i!r} in {user}: {e}", file=sys.stderr, flush=True)
                m.store(i, "+FLAGS", "\\Flagged \\Seen")
    finally:
        try:
            m.logout()
        except Exception:
            pass


if __name__ == "__main__":
    print("archiver started", flush=True)
    while True:
        for u, d in BOXES.items():
            try:
                run_box(u, d)
            except Exception as e:
                print(f"[!] {u}: {e}", file=sys.stderr, flush=True)
        try:
            share_pending()
        except Exception as e:
            print(f"[!] share: {e}", file=sys.stderr, flush=True)
        time.sleep(POLL)
