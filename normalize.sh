#!/bin/bash
# ======================================================
# One-shot normalizer - fixes history/ folder drift left
# by older versions. Idempotent: safe to re-run.
#
#   DB   : collapse every X link to x.com/i/status/<id>,
#          keep one row per URL (prefer a success row)
#   FS   : merge split/broken platform folders (twitter ->
#          x, strip stray control chars), then drop byte-
#          identical duplicate files (md5)
# ======================================================
set -uo pipefail

SCRIPT_DIR="$(cd "$(dirname "${BASH_SOURCE[0]}")" && pwd)"
source "$SCRIPT_DIR/db_history.sh"

VIDEO_DIR="${VIDEO_DIR:-/app/downloads/Videos}"
DRY_RUN="${DRY_RUN:-false}"

log() { echo "[normalize] $*"; }
act() { [[ "$DRY_RUN" == "true" ]] && log "DRY: $*" || eval "$1"; }

# ---------- 1. DB ----------
db_init || { log "DB init failed, skipping DB step"; }

# Canonical URL: X/Twitter -> x.com/i/status/<id>[/video/<idx>] (index kept), host/user drift dropped; other urls trimmed unchanged
# Old JSON pastes left trailing commas on ~3000 rows, so the base expression trims those first.
if [[ "$DB_MODE" == "cloud" ]]; then
    CLEAN="TRIM(TRAILING ',' FROM TRIM(url))"
    XHOST="($CLEAN LIKE 'https://x.com/%' OR $CLEAN LIKE 'https://twitter.com/%' OR $CLEAN LIKE 'https://www.twitter.com/%' OR $CLEAN LIKE 'https://mobile.twitter.com/%')"
    STAT="SUBSTRING_INDEX(SUBSTRING_INDEX(SUBSTRING($CLEAN,LOCATE('/status/',$CLEAN)+8),'/',1),'?',1)"
    VIDX="SUBSTRING_INDEX(SUBSTRING_INDEX(SUBSTRING($CLEAN,LOCATE('/video/',$CLEAN)+7),'/',1),'?',1)"
    CANON="(CASE WHEN ($XHOST AND LOCATE('/status/',$CLEAN)>0) THEN CONCAT('https://x.com/i/status/', $STAT, IF(LOCATE('/video/',$CLEAN)>0, CONCAT('/video/', $VIDX), '')) ELSE $CLEAN END)"
    # MySQL can't reference the target table in its own DELETE subquery: stage keep-ids, then delete
    SQL_KEEP="CREATE TABLE _norm_keep AS
        SELECT COALESCE(MAX(CASE WHEN status='success' THEN id END), MIN(id)) AS keep
        FROM downloads GROUP BY $CANON"
    SQL_DEDUP="DELETE FROM downloads WHERE id NOT IN (SELECT keep FROM _norm_keep); DROP TABLE _norm_keep"
else
    # SQLite lacks SUBSTRING_INDEX: nested instr/substr extracts the id (to '/' or '?') and optional video index
    CLEAN="rtrim(trim(url), ',')"
    XHOST="($CLEAN LIKE 'https://x.com/%' OR $CLEAN LIKE 'https://twitter.com/%' OR $CLEAN LIKE 'https://www.twitter.com/%' OR $CLEAN LIKE 'https://mobile.twitter.com/%')"
    RID="substr($CLEAN,instr($CLEAN,'/status/')+8)"
    RVID="substr($CLEAN,instr($CLEAN,'/video/')+7)"
    CANON="(CASE WHEN ($XHOST AND instr($CLEAN,'/status/')>0) THEN 'https://x.com/i/status/' ||
            (CASE
               WHEN instr($RID,'/')>0 AND (instr($RID,'?')=0 OR instr($RID,'/')<instr($RID,'?'))
                 THEN substr($RID,1,instr($RID,'/')-1)
               WHEN instr($RID,'?')>0 THEN substr($RID,1,instr($RID,'?')-1)
               ELSE $RID END)
            || (CASE WHEN instr($CLEAN,'/video/')>0 THEN '/video/' ||
                 (CASE WHEN instr($RVID,'/')>0 THEN substr($RVID,1,instr($RVID,'/')-1)
                       ELSE $RVID END)
               ELSE '' END)
          ELSE $CLEAN END)"
    SQL_KEEP=""
    SQL_DEDUP="DELETE FROM downloads WHERE id NOT IN (
        SELECT COALESCE(MAX(CASE WHEN status='success' THEN id END), MIN(id))
        FROM downloads GROUP BY $CANON)"
fi

# junk rows left by pasting JSON ("[", "]", bare tokens) are not URLs at all
SQL_JUNK="DELETE FROM downloads WHERE url NOT LIKE 'http%'"
# dedup by canonical url (keep success), then rewrite survivors' url and twitter/->x/ paths
SQL_CANON="UPDATE downloads SET url = $CANON WHERE url <> $CANON"
SQL_PATH="UPDATE downloads SET file_path=REPLACE(file_path,'/Videos/twitter/','/Videos/x/')
    WHERE file_path LIKE '%/Videos/twitter/%'"

before=$(db_exec <<< "SELECT COUNT(*) FROM downloads")
act "printf '%s\n' \"\$SQL_JUNK\" | db_exec"
[[ -n "$SQL_KEEP" ]] && act "printf '%s\n' \"\$SQL_KEEP\" | db_exec"
act "printf '%s\n' \"\$SQL_DEDUP\" | db_exec"
act "printf '%s\n' \"\$SQL_CANON\" | db_exec"
act "printf '%s\n' \"\$SQL_PATH\" | db_exec"
after=$(db_exec <<< "SELECT COUNT(*) FROM downloads")
log "DB rows: $before -> $after"

# ---------- 2. Filesystem ----------
if [[ ! -d "$VIDEO_DIR" ]]; then
    log "No $VIDEO_DIR, skipping FS step"
    exit 0
fi

# 2a. Broken / split top-level folders -> canonical name
python3 - "$VIDEO_DIR" "$DRY_RUN" <<'PY'
import os, re, sys, shutil
root, dry = sys.argv[1], sys.argv[2] == "true"

def canon(name):
    n = name.replace("\n", "").replace("\r", "").replace("\t", "")
    n = re.sub(r"[^a-z0-9/_-]", "", n.lower())
    if n.startswith("twitter") or n == "x":
        n = "x"
    return n or "generic"

for name in os.listdir(root):
    src = os.path.join(root, name)
    if not os.path.isdir(src) or name == canon(name):
        continue
    dst = os.path.join(root, canon(name))
    print(f"[normalize] dir {name!r} -> {canon(name)!r}")
    if dry:
        continue
    os.makedirs(dst, exist_ok=True)
    for f in os.listdir(src):
        s, d = os.path.join(src, f), os.path.join(dst, f)
        if os.path.exists(d):
            d = os.path.join(dst, f + ".dup-" + str(os.path.getsize(s)))
        shutil.move(s, d)
    try:
        os.rmdir(src)
    except OSError:
        pass
PY

# 2b. Byte-identical duplicate files -> keep one (prefer the shortest path)
python3 - "$VIDEO_DIR" "$DRY_RUN" <<'PY'
import os, sys, hashlib, collections
root, dry = sys.argv[1], sys.argv[2] == "true"

def md5(p):
    h = hashlib.md5()
    with open(p, "rb") as fh:
        for chunk in iter(lambda: fh.read(1 << 20), b""):
            h.update(chunk)
    return h.hexdigest()

byhash = collections.defaultdict(list)
for dp, _, fs in os.walk(root):
    for f in fs:
        p = os.path.join(dp, f)
        try:
            byhash[md5(p)].append(p)
        except OSError:
            continue

removed = 0
for h, ps in byhash.items():
    if len(ps) < 2:
        continue
    ps.sort(key=lambda p: (len(p), p))
    for dup in ps[1:]:
        print(f"[normalize] rm dup {dup}")
        if not dry:
            try:
                os.remove(dup)
                removed += 1
            except OSError:
                pass
print(f"[normalize] duplicate files removed: {removed}")
PY

log "done (DRY_RUN=$DRY_RUN)"
