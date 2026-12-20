#!/bin/bash -e

TARGET_ROOTFS_DIR=./binary
ROOTFSIMAGE=rockchip-rootfs.img


echo Making rootfs!

if [ -e ${ROOTFSIMAGE} ]; then
	sudo rm ${ROOTFSIMAGE}
fi

for script in ../device/rockchip/common/post-build.sh ./post-build.sh; do
	[ -x $script ] || continue
	echo "Running $script ..."
	sudo $script "$(realpath "$TARGET_ROOTFS_DIR")"
	break
done

# Apparent size + maxium alignment(file_count * block_size) + maxium journal size
IMAGE_SIZE_MB=$(( $(sudo du --apparent-size -sm ${TARGET_ROOTFS_DIR} | cut -f1) + \
	$(sudo find ${TARGET_ROOTFS_DIR} | wc -l) * 4 / 1024 + 64 ))

# Extra 10%
IMAGE_SIZE_MB=$(( $IMAGE_SIZE_MB * 110 / 100 ))

sudo mkfs.ext4 -d ${TARGET_ROOTFS_DIR} ${ROOTFSIMAGE} ${IMAGE_SIZE_MB}M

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
