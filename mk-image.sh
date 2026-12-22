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


TARGET_ROOTFS_DIR=./binary
ROOTFSIMAGE=rockchip-rootfs.img


echo Making rootfs!
if [ ! -d "$TARGET_ROOTFS_DIR" ] || [ ! -e "$TARGET_ROOTFS_DIR/etc/os-release" ] || [ ! -e "$TARGET_ROOTFS_DIR/bin/sh" -a ! -e "$TARGET_ROOTFS_DIR/usr/bin/sh" ]; then
	echo "ERROR: $TARGET_ROOTFS_DIR is missing or incomplete (refusing to build empty image)" >&2
	exit 1
fi

if [ -e ${ROOTFSIMAGE} ]; then
	"${SUDO[@]}" rm ${ROOTFSIMAGE}
fi

for script in ../device/rockchip/common/post-build.sh ./post-build.sh; do
	[ -x $script ] || continue
	echo "Running $script ..."
	"${SUDO[@]}" $script "$(realpath "$TARGET_ROOTFS_DIR")"
	break
done

# Apparent size + maxium alignment(file_count * block_size) + maxium journal size
IMAGE_SIZE_MB=$(( $("${SUDO[@]}" du --apparent-size -sm ${TARGET_ROOTFS_DIR} | cut -f1) + \
	$("${SUDO[@]}" find ${TARGET_ROOTFS_DIR} | wc -l) * 4 / 1024 + 64 ))

# Extra 10%
IMAGE_SIZE_MB=$(( $IMAGE_SIZE_MB * 110 / 100 ))

"${SUDO[@]}" mkfs.ext4 -d ${TARGET_ROOTFS_DIR} ${ROOTFSIMAGE} ${IMAGE_SIZE_MB}M

# Build receipt (not committed): image hash, base tar hash, mirror, switches
{
	echo "image: ${ROOTFSIMAGE}"
	echo "image_sha256: $(sha256sum ${ROOTFSIMAGE} | cut -d' ' -f1)"
	BASE_TAR=$(ls rockchip-debian-trixie-*.tar.gz 2>/dev/null | head -1 || true)
	if [ -n "${BASE_TAR}" ]; then
		echo "base_tar: ${BASE_TAR}"
		echo "base_tar_sha256: $(sha256sum "${BASE_TAR}" | cut -d' ' -f1)"
	fi
	echo "date_utc: $(date -u +%Y-%m-%dT%H:%M:%SZ)"
	echo "mirror: ${DEBIAN_MIRROR:-https://mirrors.tuna.tsinghua.edu.cn/debian}"
	echo "snapshot: ${DEBIAN_SNAPSHOT:-none}"
	echo "extras: ${ROCKCHIP_SDK_EXTRAS:-0} chromium: ${WITH_CHROMIUM:-1} version: ${VERSION:-release} arch: ${ARCH:-arm64}"
} > BUILD-RECEIPT.txt

echo Rootfs Image: ${ROOTFSIMAGE}
echo Build receipt: BUILD-RECEIPT.txt
