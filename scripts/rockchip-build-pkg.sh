#!/bin/bash -e
# Build Rockchip custom packages or user applications inside an arm64
# chroot built from the trixie base rootfs tar (mk-base-debian.sh output),
# driven with qemu-user. No cross toolchain configuration needed.
#
# Modes:
#   --pkg <name> [--dry-run]
#       Rebuild a custom package from source, locked by
#       packages-patches/<name>/SOURCE.lock (ORIGIN_TYPE=github with a full
#       40-hex SRCREV, or ORIGIN_TYPE=debian-dsc with a pinned .dsc SHA256),
#       then apply packages-patches/<name>/{debian/, *.patch}. Output lands
#       in packages-local/arm64/<name>/ and overrides packages/ on the next
#       rootfs build.
#   --app <dir>
#       Build a user application inside the chroot. Projects with
#       debian/control are built with dpkg-buildpackage; plain
#       CMake/Meson/Makefile projects are built and wrapped into a
#       local-<name>_<version>_arm64.deb placed in
#       packages-local/arm64/custom/ (auto-installed into the rootfs by
#       mk-rootfs-trixie.sh).
#   --shell
#       Open an interactive shell in the build chroot.
#   --prune
#       Delete the cached build chroot.
#
# Environment:
#   ARCH (default arm64), DEBIAN_MIRROR, ROOTFS_DNS_SERVERS
set -euo pipefail

ARCH="${ARCH:-arm64}"
case "$ARCH" in
	arm|arm32|armhf) QARCH=arm ;;
	*) QARCH=aarch64 ;;
esac
QEMU="/usr/bin/qemu-$QARCH-static"
[ -x "$QEMU" ] || { echo "ERROR: $QEMU not found (apt-get install qemu-user-static)" >&2; exit 1; }
if [ ! -e "/proc/sys/fs/binfmt_misc/qemu-$QARCH" ]; then
	echo "ERROR: binfmt entry for $QARCH missing (restart binfmt-support or reboot)" >&2
	exit 1
fi

REPO="$(cd "$(dirname "$0")/.." && pwd)"
cd "$REPO"
CHROOT=".build-chroot-$ARCH"
SRCBUILD=".src-build"
LOCAL_OUT="packages-local/$ARCH"

MODE=""
PKG_NAME=""
APP_DIR=""
DRY_RUN=0
while [ $# -gt 0 ]; do
	case "$1" in
		--pkg) MODE=pkg; PKG_NAME="${2:?}"; shift 2 ;;
		--app) MODE=app; APP_DIR="${2:?}"; shift 2 ;;
		--dry-run) DRY_RUN=1; shift ;;
		--shell) MODE=shell; shift ;;
		--prune) MODE=prune; shift ;;
		*) echo "unknown option: $1" >&2; exit 2 ;;
	esac
done
[ -n "$MODE" ] || { echo "usage: $0 --pkg <name> [--dry-run] | --app <dir> | --shell | --prune" >&2; exit 2; }

if [ "$MODE" = "prune" ]; then
	rm -rf "$CHROOT" "$SRCBUILD"
	echo "build chroot pruned"
	exit 0
fi

cleanup_mounts() {
	sudo umount "$CHROOT/dev/pts" 2>/dev/null || true
	sudo umount "$CHROOT/dev"     2>/dev/null || true
	sudo umount "$CHROOT/sys"     2>/dev/null || true
	sudo umount "$CHROOT/proc"    2>/dev/null || true
	sudo umount "$CHROOT/proc/cpuinfo" 2>/dev/null || true
}
trap cleanup_mounts EXIT

mount_chroot() {
	mkdir -p "$CHROOT/proc" "$CHROOT/sys" "$CHROOT/dev/pts"
	sudo mount --bind /proc "$CHROOT/proc"
	sudo mount --bind /sys "$CHROOT/sys"
	sudo mount --bind /dev "$CHROOT/dev"
	sudo mount -t devpts devpts "$CHROOT/dev/pts" -o gid=5,mode=620
	sudo cp -f "$QEMU" "$CHROOT$(dirname $QEMU)/"
}

# DNS: parameterizable, same defaults as mk-rootfs-trixie.sh
write_dns() {
	: > "$CHROOT/etc/resolv.conf"
	for ns in ${ROOTFS_DNS_SERVERS:-8.8.8.8 127.0.0.53 114.114.114.114}; do
		echo "nameserver $ns" >> "$CHROOT/etc/resolv.conf"
	done
}

ensure_chroot() {
	if [ ! -d "$CHROOT/usr/bin" ]; then
		local tar
		tar=$(ls rockchip-debian-trixie-*.tar.gz 2>/dev/null | head -1 || true)
		[ -n "$tar" ] || {
			echo "ERROR: no rockchip-debian-trixie-*.tar.gz found." >&2
			echo "  Run ./mk-base-debian.sh first (it produces the base rootfs tar)." >&2
			exit 1
		}
		echo "[build-pkg] creating build chroot from $tar"
		rm -rf "$CHROOT" && mkdir -p "$CHROOT"
		sudo tar -xpf "$tar" -C "$CHROOT"
		# the live-build tar unpacks into ./binary/
		if [ -d "$CHROOT/binary" ]; then
			sudo rsync -a "$CHROOT/binary/" "$CHROOT/" && sudo rm -rf "$CHROOT/binary"
		fi
	fi
	# stage the fetched custom packages (incl. -dev headers) into the chroot
	if [ -d packages/$ARCH ] && [ ! -d "$CHROOT/packages/$ARCH" ]; then
		echo "[build-pkg] staging packages/$ARCH into the build chroot"
		sudo mkdir -p "$CHROOT/packages"
		sudo cp -rpf packages/$ARCH "$CHROOT/packages/"
	fi
	# Build tooling: installed once, cached for later runs
	if ! sudo chroot "$CHROOT" dpkg-query -W -f='${Status}' build-essential 2>/dev/null | grep -q 'ok installed'; then
		echo "[build-pkg] installing build tooling (once)"
		write_dns
		mount_chroot
		sudo chroot "$CHROOT" apt-get update -qq
		sudo chroot "$CHROOT" env DEBIAN_FRONTEND=noninteractive \
			apt-get install -y --no-install-recommends \
			build-essential debhelper devscripts dh-make quilt \
			cmake meson ninja-build pkg-config git ca-certificates zstd
		cleanup_mounts
	fi
	# Rockchip development headers from the fetched assets (installed once).
	# Curated to the app-build stacks (mpp/rga/libmali/libdrm/wayland/
	# gstreamer) per the Slim Path A+ ruling; whole groups are passed so
	# the exact-version runtime siblings satisfy the -dev dependencies.
	# The per-chip libmali debs conflict with each other: pick one.
	if [ ! -e "$CHROOT/.rockchip-dev-installed" ]; then
		local dev_groups="mpp rga2 libdrm libdrm-cursor wayland gstreamer gst-plugins-base1.0 libv4l gst-rkmpp"
		local devlist=""
		local g pat
		for g in $dev_groups; do
			pat="packages/$ARCH/$g/*.deb"
			devlist="$devlist $(cd "$CHROOT" && ls $pat 2>/dev/null | sed 's#^#/#' || true)"
		done
		local mali
		mali=$(cd "$CHROOT" && ls packages/$ARCH/libmali/*g610*.deb 2>/dev/null | head -1 || true)
		[ -n "$mali" ] || mali=$(cd "$CHROOT" && ls packages/$ARCH/libmali/*.deb 2>/dev/null | head -1 || true)
		[ -n "$mali" ] && devlist="$devlist /$mali"
		devlist=$(echo "$devlist" | tr ' ' '\n' | sed '/^$/d')
		if [ -n "$devlist" ]; then
			echo "[build-pkg] installing Rockchip -dev packages ($(echo "$devlist" | wc -l) debs)"
			write_dns
			mount_chroot
			sudo chroot "$CHROOT" apt-get update -qq
			sudo chroot "$CHROOT" env DEBIAN_FRONTEND=noninteractive \
				apt-get install -y --allow-downgrades $devlist
			cleanup_mounts
		else
			echo "[build-pkg][WARN] no -dev packages staged (run scripts/rockchip-fetch-external.sh first)" >&2
		fi
		sudo touch "$CHROOT/.rockchip-dev-installed"
	fi
}

in_chroot() {
	# TMPDIR and friends from the host point at paths that do not exist
	# inside the chroot and break dpkg-deb/ar temp files.
	sudo env -u TMPDIR -u TMP -u TEMP -u TEMPDIR chroot "$CHROOT" /bin/bash -c "$*"
}

# ---- --pkg mode ----------------------------------------------------
lock_field() { # <file> <KEY> -> value on stdout
	sed -n "s/^$2=//p" "$1" | head -1
}

build_pkg() {
	local name="$1"
	local patchbase="packages-patches/$name"
	local patchdir
	patchdir=$(lock_field "packages-patches/$name/SOURCE.lock" PATCH_DIR 2>/dev/null || true)
	[ -f "packages-patches/$name/SOURCE.lock" ] || { echo "ERROR: packages-patches/$name/SOURCE.lock not found" >&2; exit 1; }
	if [ -n "$patchdir" ]; then
		patchbase="packages-patches/$patchdir"
	fi
	local lock="packages-patches/$name/SOURCE.lock"
	[ -f "$lock" ] || { echo "ERROR: $lock not found" >&2; exit 1; }
	local origin url rev dscsha patchdir
	origin=$(lock_field "$lock" ORIGIN_TYPE)
	url=$(lock_field "$lock" SOURCE_URL)
	rev=$(lock_field "$lock" SRCREV)
	dscsha=$(lock_field "$lock" DSC_SHA256)
	patchdir=$(lock_field "$lock" PATCH_DIR)
	[ -n "$origin" ] && [ -n "$url" ] || { echo "ERROR: $lock missing ORIGIN_TYPE/SOURCE_URL" >&2; exit 1; }

	local srcdir="$SRCBUILD/$name"
	mkdir -p "$SRCBUILD"
	if [ "$origin" = "github" ]; then
		[ -n "$rev" ] || { echo "ERROR: $lock missing SRCREV (full 40-hex required)" >&2; exit 1; }
		if [ -d "$srcdir/.git" ]; then
			git -C "$srcdir" fetch origin --quiet
		else
			git clone --quiet "$url" "$srcdir"
		fi
		git -C "$srcdir" checkout --quiet --force "$rev"
		local head
		head=$(git -C "$srcdir" rev-parse HEAD)
		[ "$head" = "$rev" ] || { echo "FATAL: $name HEAD $head != locked SRCREV $rev" >&2; exit 1; }
		echo "[build-pkg] $name source @ locked $rev"
	elif [ "$origin" = "debian-dsc" ]; then
		[ -n "$dscsha" ] || { echo "ERROR: $lock missing DSC_SHA256" >&2; exit 1; }
		rm -rf "$srcdir" && mkdir -p "$srcdir"
		local dsc="$srcdir/$(basename "$url")"
		curl -fsSL --retry 3 -o "$dsc" "$url"
		local got
		got=$(sha256sum "$dsc" | cut -d' ' -f1)
		[ "$got" = "$dscsha" ] || { echo "FATAL: $name .dsc SHA256 mismatch (want $dscsha got $got)" >&2; exit 1; }
		# fetch every sibling listed in the dsc's Checksums-Sha256 section,
		# sha256-verified. Sibling lookup: SIBLING_SHA1=<sha1>=<basename>
		# entries in the lock (snapshot.debian.org serves files by sha1),
		# otherwise the same pool directory as the .dsc.
		local dirn
		dirn=$(dirname "$url")
		python3 - "$dsc" "$srcdir" "$dirn" "$lock" <<'PYDSC'
import re, os, subprocess, sys
dsc, outdir, dirn, lock = sys.argv[1:5]
lines = open(dsc, encoding="utf-8", errors="replace").read().splitlines()
sec = None
for i, l in enumerate(lines):
	if l.startswith("Checksums-Sha256:"):
		sec = lines[i + 1:]
		break
if sec is None:
	print("FATAL: no Checksums-Sha256 section in dsc", file=sys.stderr)
	sys.exit(1)
sib = {}
for l in open(lock, encoding="utf-8"):
	m = re.match(r"SIBLING_SHA1=([0-9a-f]{40})=(.+)$", l.strip())
	if m:
		sib[m.group(2)] = m.group(1)
for l in sec:
	l = l.strip()
	if l.startswith("Files:"):
		break
	if not l:
		continue
	parts = l.split()
	if len(parts) != 3:
		continue
	sha, _size, path = parts
	name = path.rsplit("/", 1)[-1]
	dst = os.path.join(outdir, name)
	if os.path.exists(dst):
		continue
	if name in sib:
		url = f"https://snapshot.debian.org/file/{sib[name]}"
	elif "/" in path:
		url = f"{dirn}/{path.rsplit('/', 1)[-1]}"
	else:
		url = f"{dirn}/{name}"
	subprocess.run(["curl", "-fsSL", "--retry", "3", "-o", dst, url], check=True)
	got = subprocess.run(["sha256sum", dst], capture_output=True, text=True).stdout.split()[0]
	if got != sha:
		print(f"FATAL: sibling {name} sha256 mismatch (want {sha} got {got})", file=sys.stderr)
		sys.exit(1)
	print(f"[build-pkg] sibling {name} sha256 OK")
PYDSC
		( cd "$srcdir" && dpkg-source -x "$(basename "$url")" src )
		srcdir="$srcdir/src"
	else
		echo "ERROR: unsupported ORIGIN_TYPE=$origin" >&2; exit 1
	fi

	# overlay packaging rules and apply patches
	if [ -d "$patchbase/debian" ]; then
		echo "[build-pkg] overlaying packaging rules from $patchbase/debian/"
		rsync -a "$patchbase/debian/" "$srcdir/debian/"
	fi
	if ls "$patchbase"/*.patch >/dev/null 2>&1; then
		for p in $(ls "$patchbase"/*.patch | sort); do
			echo "[build-pkg] applying $(basename "$p")"
			patch -d "$srcdir" -p1 --forward < "$p"
		done
	fi

	if [ "$DRY_RUN" = "1" ]; then
		echo "[build-pkg] DRY-RUN OK: source locked + patches applied (no build): $srcdir"
		return 0
	fi

	write_dns
	mount_chroot
	mkdir -p "$CHROOT/build"
	sudo rsync -a --delete "$srcdir/" "$CHROOT/build/$name/"
	in_chroot "cd /build/$name && dpkg-buildpackage -us -uc -b -j\$(nproc)"
	cleanup_mounts
	mkdir -p "$LOCAL_OUT/$name"
	sudo cp "$CHROOT/build"/*.deb "$LOCAL_OUT/$name/"
	echo "[build-pkg] $name rebuilt -> $LOCAL_OUT/$name/ ($(ls "$LOCAL_OUT/$name" | wc -l) debs)"
	echo "[build-pkg] re-run ./mk-rootfs-trixie.sh to consume the override ([LOCAL-OVERRIDE])"
}

# ---- --app mode ----------------------------------------------------
build_app() {
	local appsrc="$1"
	[ -d "$appsrc" ] || { echo "ERROR: app dir not found: $appsrc" >&2; exit 1; }
	local name
	name=$(basename "$(realpath "$appsrc")")
	write_dns
	mount_chroot
	mkdir -p "$CHROOT/build"
	sudo rsync -a --delete "$(realpath "$appsrc")/" "$CHROOT/build/app/"

	if [ -f "$appsrc/debian/control" ]; then
		in_chroot "cd /build/app && dpkg-buildpackage -us -uc -b -j\$(nproc)"
		mkdir -p "$LOCAL_OUT/custom"
		sudo cp "$CHROOT/build"/*.deb "$LOCAL_OUT/custom/"
		echo "[build-app] $name -> $LOCAL_OUT/custom/"
	else
		local stage="$CHROOT/build/app-debstage"
		sudo rm -rf "$stage" && sudo mkdir -p "$stage/DEBIAN"
		if [ -f "$appsrc/CMakeLists.txt" ]; then
			in_chroot "cd /build/app && cmake -B build -DCMAKE_BUILD_TYPE=Release && cmake --build build -j\$(nproc) && DESTDIR=/build/app-debstage cmake --install build"
		elif [ -f "$appsrc/meson.build" ]; then
			in_chroot "cd /build/app && meson setup build && meson compile -C build && DESTDIR=/build/app-debstage meson install -C build"
		elif [ -f "$appsrc/Makefile" ]; then
			in_chroot "cd /build/app && make -j\$(nproc) && make install DESTDIR=/build/app-debstage"
		else
			echo "ERROR: no debian/control, CMakeLists.txt, meson.build or Makefile in $appsrc" >&2
			exit 1
		fi
		local ver="${APP_VERSION:-0.1.0}"
		sudo tee "$stage/DEBIAN/control" > /dev/null <<CTRL
Package: local-$name
Version: $ver
Architecture: $ARCH
Maintainer: Jeffy Chen <jeffy.chen@rock-chips.com>
Description: Locally built application ($name)
 Packaged automatically by scripts/rockchip-build-pkg.sh --app.
CTRL
		in_chroot "dpkg-deb --build /build/app-debstage /build/local-${name}_${ver}_${ARCH}.deb"
		mkdir -p "$LOCAL_OUT/custom"
		sudo cp "$CHROOT/build/local-${name}_${ver}_${ARCH}.deb" "$LOCAL_OUT/custom/"
		echo "[build-app] $name -> $LOCAL_OUT/custom/local-${name}_${ver}_${ARCH}.deb"
	fi
	echo "[build-app] re-run ./mk-rootfs-trixie.sh to install it into the rootfs"
}

case "$MODE" in
	pkg) ensure_chroot; build_pkg "$PKG_NAME" ;;
	app) ensure_chroot; build_app "$APP_DIR" ;;
	shell) ensure_chroot; write_dns; mount_chroot; sudo chroot "$CHROOT" /bin/bash -l ;;
esac
