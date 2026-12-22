#!/bin/bash -e

# Privilege helper: supports rootless unshare mode (--mode unshare or
# ROCKCHIP_ROOTFS_MODE=unshare), native root, and default sudo.
REPO_ROOT="$(cd "$(dirname "$0")" && pwd)"
if [ "${1:-}" = "--mode" ] && [ -n "${2:-}" ]; then
	ROCKCHIP_ROOTFS_MODE="$2"
	shift 2
fi
ROCKCHIP_ROOTFS_MODE="${ROCKCHIP_ROOTFS_MODE:-auto}"
export ROCKCHIP_ROOTFS_MODE
if [ "$ROCKCHIP_ROOTFS_MODE" = "auto" ] && [ "$(id -u)" -ne 0 ] && [ ! -t 0 ]; then
	if ! sudo -n true >/dev/null 2>&1 && command -v newuidmap >/dev/null 2>&1 && \
	   grep -q "^$(id -un):" /etc/subuid 2>/dev/null; then
		ROCKCHIP_ROOTFS_MODE="unshare"
		export ROCKCHIP_ROOTFS_MODE
	fi
fi
if [ "$ROCKCHIP_ROOTFS_MODE" = "unshare" ]; then
	export PATH="$REPO_ROOT/tools:$PATH"
	if [ "$(id -u)" -ne 0 ]; then
		exec unshare -Ur -m -- "$0" "$@"
	fi
	SUDO=()
elif [ "$(id -u)" -eq 0 ]; then
	SUDO=()
else
	SUDO=(sudo)
fi


if [ ! "$RELEASE" ]; then
	RELEASE="trixie"
fi

if [ "$RELEASE" == "stretch" ]; then
	RELEASE='stretch'
elif [ "$RELEASE" == "buster" ]; then
	RELEASE='buster'
elif [ "$RELEASE" == "bullseye" ]; then
	RELEASE='bullseye'
elif [ "$RELEASE" == "bookworm" ]; then
	RELEASE='bookworm'
elif [ "$RELEASE" == "trixie" ]; then
	RELEASE='trixie'
else
    echo -e "\033[36m please input the os type: stretch, buster, bullseye, bookworm or trixie...... \033[0m"
fi

if [ "$ARCH" == "armhf" ]; then
	ARCH='armhf'
elif [ "$ARCH" == "arm64" ]; then
	ARCH='arm64'
else
    echo -e "\033[36m please input the os type,armhf or arm64...... \033[0m"
fi

if [ ! $TARGET ]; then
	TARGET='desktop'
fi

if [ -e rockchip-debian-$RELEASE-*.tar.gz ]; then
	rm rockchip-debian-$RELEASE-*.tar.gz
fi

DEBIAN_ARCHIVE_KEYRING="${DEBIAN_ARCHIVE_KEYRING:-$REPO_ROOT/keyrings/debian-archive-keyring.gpg}"
MMDEBSTRAP_BIN=""
if [ -x "$REPO_ROOT/tools/mmdebstrap" ]; then
	MMDEBSTRAP_BIN="$REPO_ROOT/tools/mmdebstrap"
elif command -v mmdebstrap >/dev/null 2>&1; then
	MMDEBSTRAP_BIN="$(command -v mmdebstrap)"
fi

if [ "$ROCKCHIP_ROOTFS_MODE" = "unshare" ] && [ -n "$MMDEBSTRAP_BIN" ]; then
	if [ ! -s "$DEBIAN_ARCHIVE_KEYRING" ]; then
		echo "ERROR: missing or empty Debian archive keyring: $DEBIAN_ARCHIVE_KEYRING" >&2
		exit 1
	fi
	OUT_TAR="rockchip-debian-${RELEASE}-${TARGET}-${ARCH}-$(date -u +%Y%m%d).tar.gz"
	MMDEBSTRAP_INCLUDE="${MMDEBSTRAP_INCLUDE:-ca-certificates,debian-archive-keyring,gpgv,locales,systemd,systemd-sysv,udev}"
	umask 0022
	echo -e "\033[36m Building rootless base tarball via $MMDEBSTRAP_BIN --mode=unshare ...... \033[0m"
	"$MMDEBSTRAP_BIN" --mode=unshare --arch="$ARCH" --variant=minbase \
		${MMDEBSTRAP_INCLUDE:+--include="$MMDEBSTRAP_INCLUDE"} \
		--setup-hook='chmod 00755 "$1" && find "$1" -xdev -type d ! -name partial ! -path "$1/tmp" -exec chmod 00755 {} + && chmod 01777 "$1/tmp"' \
		--keyring="$DEBIAN_ARCHIVE_KEYRING" \
		"$RELEASE" "$OUT_TAR" \
		"${DEBIAN_MIRROR:-https://mirrors.tuna.tsinghua.edu.cn/debian}"
	chmod 0666 "$OUT_TAR"
	exit 0
fi

cd ubuntu-build-service/$RELEASE-$TARGET-$ARCH

echo -e "\033[36m Staring Download...... \033[0m"

make clean

./configure

make

if [ -e rockchip-debian-$RELEASE-*.tar.gz ]; then
	"${SUDO[@]}" chmod 0666 rockchip-debian-$RELEASE-*.tar.gz
	mv rockchip-debian-$RELEASE-*.tar.gz ../../
else
	echo -e "\e[31m Failed to run livebuild, please check your network connection. \e[0m" >&2
	exit 1
fi
