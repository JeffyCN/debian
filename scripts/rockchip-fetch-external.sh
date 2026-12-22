#!/bin/bash -e
# Fetch the prebuilt Rockchip custom .deb assets from the JeffyCN/debian
# GitHub Release and stage them under packages/.
#
# Security model (Slim Path A+):
#   - every asset tarball is locked to a full SHA256 recorded below;
#   - every .deb inside is locked by the MANIFEST.sha256 shipped in the
#     asset and re-checked against the repo-level packages/PACKAGES-MANIFEST.sha256;
#   - any mismatch aborts with exit 1 BEFORE the rootfs build starts.
#
# Usage:
#   ./scripts/rockchip-fetch-external.sh [options]
# Options:
#   --components <list>   space-separated subset of: core chromium
#                         (default: "core chromium")
#   --without-chromium    same as --components core (fast light build)
#   --local <dir>         take the asset files from <dir> instead of
#                         downloading (offline mirror; hash checks unchanged)
#   --dest <dir>          destination tree (default: ./packages)
# Environment overrides:
#   ROCKCHIP_DEBIAN_RELEASE_BASE  release download base URL
#                                 (default: the JeffyCN/debian GitHub release)
#   ROCKCHIP_DEBIAN_TAG           release tag (default: $DEFAULT_TAG)

DEFAULT_TAG="v2026.12.20"
DEFAULT_BASE="https://github.com/JeffyCN/debian/releases/download"

TAG="${ROCKCHIP_DEBIAN_TAG:-$DEFAULT_TAG}"
BASE="${ROCKCHIP_DEBIAN_RELEASE_BASE:-$DEFAULT_BASE/$TAG}"

# ---- SHA256 locks (full 64-hex digests, never truncate) ----
CORE_ASSET="rockchip-custom-core-arm64-$TAG.tar.zst"
CORE_SHA256="62246e7f96247ff0bf71b252079e09534112bd9fb1f5d6070b36f37e97ae92ff"
CHROMIUM_ASSET="rockchip-custom-chromium-arm64-$TAG.tar.zst"
CHROMIUM_SHA256="25e20a6b89609c08688fabb82e93de8c8741c870f84e267f46622459fb44c3ce"

COMPONENTS="core chromium"
LOCAL_DIR=""
DEST="packages"
while [ $# -gt 0 ]; do
	case "$1" in
		--components) COMPONENTS="$2"; shift 2 ;;
		--without-chromium) COMPONENTS="core"; shift ;;
		--local) LOCAL_DIR="$2"; shift 2 ;;
		--dest) DEST="$2"; shift 2 ;;
		*) echo "unknown option: $1" >&2; exit 2 ;;
	esac
done

repo_root="$(cd "$(dirname "$0")/.." && pwd)"
cd "$repo_root"

fetch_one() { # <name> <asset> <sha256>
	local name="$1" asset="$2" want="$3"
	local got
	if [ -n "$LOCAL_DIR" ]; then
		echo "[fetch-$name] local mirror: $LOCAL_DIR/$asset"
		cp "$LOCAL_DIR/$asset" "$asset"
	else
		echo "[fetch-$name] downloading $BASE/$asset"
		curl -fSL --retry 3 --retry-delay 5 -o "$asset" "$BASE/$asset"
	fi
	got=$(sha256sum "$asset" | cut -d' ' -f1)
	if [ "$got" != "$want" ]; then
		echo "[fetch-$name] FATAL: asset SHA256 mismatch" >&2
		echo "  want: $want" >&2
		echo "  got:  $got" >&2
		exit 1
	fi
	echo "[fetch-$name] asset SHA256 OK: $got"

	# unpack and verify the per-file manifest shipped inside the asset
	local tmp=".fetch-$name.tmp"
	rm -rf "$tmp" && mkdir -p "$tmp"
	tar --zstd -xf "$asset" -C "$tmp"
	( cd "$tmp" && sha256sum -c MANIFEST.sha256 --quiet )
	echo "[fetch-$name] per-file manifest OK ($(grep -c . "$tmp/MANIFEST.sha256") files)"

	mkdir -p "$DEST"
	cp -rpf "$tmp"/arm64 "$DEST/"
	rm -rf "$tmp" "$asset"
}

for comp in $COMPONENTS; do
	case "$comp" in
		core) fetch_one core "$CORE_ASSET" "$CORE_SHA256" ;;
		chromium) fetch_one chromium "$CHROMIUM_ASSET" "$CHROMIUM_SHA256" ;;
		*) echo "unknown component: $comp" >&2; exit 2 ;;
	esac
done

# ---- repo-level manifest verification (union of all assets) ----
REPO_MANIFEST="$(pwd)/packages/PACKAGES-MANIFEST.sha256"
if [ ! -s "$REPO_MANIFEST" ]; then
	echo "[fetch] FATAL: missing or empty $REPO_MANIFEST" >&2
	exit 1
fi
EXTRAS="${ROCKCHIP_SDK_EXTRAS:-0}"
filtered_manifest="$(mktemp)"
trap 'rm -f "$filtered_manifest"' EXIT
awk -v comps=" $COMPONENTS " -v extras="$EXTRAS" '
	/^[[:space:]]*$/ { next }
	$2 ~ /(^|\/)chromium\// && comps !~ / chromium / { next }
	extras == "0" && $2 ~ /(^|\/)(rkaiq|rkisp|rknpu2|rknpu3)\// { next }
	{ print }
' "$REPO_MANIFEST" > "$filtered_manifest"
count="$(wc -l < "$filtered_manifest")"
if [ "$count" -eq 0 ]; then
	echo "[fetch] FATAL: filtered repo manifest is empty for COMPONENTS='$COMPONENTS'" >&2
	exit 1
fi
( cd "$DEST" && sha256sum -c "$filtered_manifest" --quiet )
echo "[fetch] repo manifest OK ($count files verified for COMPONENTS='$COMPONENTS')"
rm -f "$filtered_manifest"
trap - EXIT

# ---- coverage self-check: every group mk-rootfs-trixie.sh installs
#      must be present after fetch (fail BEFORE the build, not mid-build).
#      Closed-source groups are only required with ROCKCHIP_SDK_EXTRAS=1. ----
EXTRAS="${ROCKCHIP_SDK_EXTRAS:-0}"
EXTRAS_GROUPS="rkaiq rkisp rknpu2 rknpu3"
missing=0
for g in $(grep -o '/packages/[a-z0-9._-]*/' mk-rootfs-trixie.sh | sort -u | sed 's#^/packages/##; s#/$##'); do
	[ "$g" = "custom" ] && continue
	if ! ls "$DEST"/arm64/"$g"/*.deb >/dev/null 2>&1; then
		case " $EXTRAS_GROUPS " in
			*" $g "*)
				if [ "$EXTRAS" = "0" ]; then
					echo "[fetch] extras group '$g' skipped (ROCKCHIP_SDK_EXTRAS=0)"
					continue
				fi ;;
		esac
		case "$g" in
			chromium)
				case " $COMPONENTS " in
					*" chromium "*) : ;; # requested but absent -> fatal below
					*) echo "[fetch] chromium skipped by request (--without-chromium)"; continue ;;
				esac ;;
		esac
		echo "[fetch] FATAL: group '$g' referenced by mk-rootfs-trixie.sh is missing" >&2
		missing=$((missing+1))
	fi
done
[ "$missing" -eq 0 ] || exit 1

echo "[fetch] all components fetched, verified and staged under $DEST/"
