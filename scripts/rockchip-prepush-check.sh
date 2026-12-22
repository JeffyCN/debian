#!/bin/bash -e
set -euo pipefail
# Pre-push gate for the public JeffyCN/debian repository.
# Fails (exit 1) unless the repository is 100% pure text, under 5 MB,
# and free of internal/intranet residue.
REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"

MAX_TOTAL_BYTES=$((5 * 1024 * 1024))
MAX_FILE_BYTES=$((1024 * 1024))

fail() { echo "PREPUSH-GATE FAIL: $1" >&2; exit 1; }

# 1. tracked payload size
total=$(git ls-files -z | xargs -0 du -cb 2>/dev/null | tail -1 | cut -f1)
[ "$total" -le "$MAX_TOTAL_BYTES" ] || fail "tracked tree is $total bytes (> 5 MB)"
echo "[gate] tracked tree: $total bytes (< 5 MB)"

# 2. no single large file
big=$(git ls-files -z | xargs -0 du -b 2>/dev/null | awk -v m="$MAX_FILE_BYTES" '$1 > m {print $2}')
[ -z "$big" ] || fail "files larger than 1 MB tracked: $big"
echo "[gate] largest file under 1 MB"

# 3. no binary package artifacts tracked
bad=$(git ls-files | grep -E '\.(deb|tar|zst|img|bin|iso|gz|xz|so|a)$' || true)
[ -z "$bad" ] || fail "binary artifacts tracked: $bad"
echo "[gate] no .deb/.tar/.zst/.img binaries tracked"

# 4. whole-history object scan (blocks re-introducing blobs via history)
bigblob=$(git rev-list --objects --all | git cat-file --batch-check='%(objecttype) %(objectsize) %(objectname) %(rest)' 2>/dev/null \
	| awk -v m="$MAX_FILE_BYTES" '$1=="blob" && $2 > m {print $4 " " $2}')
[ -z "$bigblob" ] || fail "blobs > 1 MB in history: $bigblob"
echo "[gate] history blob scan clean"

# 5. internal/intranet residue scan over tracked files (byte-literal)
python3 - "$REPO" <<'PYEOF'
import subprocess, sys
repo = sys.argv[1]
files = subprocess.run(["git", "ls-files"], capture_output=True, text=True,
                       cwd=repo).stdout.split()
# tokens assembled from fragments so this file never self-matches
tokens = [b"10.10." + b"10.", b"10.10." + b"100.", b"easy" + b"tier",
          b"/nv" + b"me/", b"/s" + b"sd/",
          b"rk-" + b"linux", b"lab-" + b"linux", b"ssh://" + b"10."]
hits = []
for f in files:
    p = f"{repo}/{f}"
    try:
        data = open(p, "rb").read()
    except OSError:
        continue
    for t in tokens:
        if t in data:
            hits.append(f"{f}: {t.decode()}")
if hits:
    print("internal residue found:", file=sys.stderr)
    for h in hits[:20]:
        print("  " + h, file=sys.stderr)
    sys.exit(1)
print("[gate] internal residue scan clean (%d files)" % len(files))
PYEOF

echo "PREPUSH-GATE OK"
