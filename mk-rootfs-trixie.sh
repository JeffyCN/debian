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


# Directory contains the target rootfs
TARGET_ROOTFS_DIR="binary"
"${SUDO[@]}" rm -rf "$TARGET_ROOTFS_DIR"

case "${ARCH:-$1}" in
	arm|arm32|armhf)
		ARCH=armhf
		;;
	*)
		ARCH=arm64
		;;
esac

echo -e "\033[36m Building for $ARCH \033[0m"

if [ ! $VERSION ]; then
	VERSION="release"
fi

echo -e "\033[36m Building for $VERSION \033[0m"

# Public build switches (defaults follow the public Slim Path A+ ruling):
#   ROCKCHIP_SDK_EXTRAS=0  - exclude closed-source vendor stacks
#                            (rkaiq/rkisp/rknpu2/rknpu3/overlay-firmware)
#   WITH_CHROMIUM=0        - skip the custom Chromium package (fast light build)
EXTRAS="${ROCKCHIP_SDK_EXTRAS:-0}"
WITH_CHROMIUM="${WITH_CHROMIUM:-1}"
echo -e "\033[36m Building with ROCKCHIP_SDK_EXTRAS=$EXTRAS WITH_CHROMIUM=$WITH_CHROMIUM \033[0m"

if [ ! -e rockchip-debian-trixie-*.tar.gz ]; then
	echo "\033[36m Run mk-base-debian.sh first \033[0m"
	exit -1
fi

BASE_TAR="$(ls rockchip-debian-trixie-*.tar.gz 2>/dev/null | head -n 1 || true)"
FIRST_ENTRY="$( [ -n "$BASE_TAR" ] && [ -s "$BASE_TAR" ] && (tar -tzf "$BASE_TAR" 2>/dev/null || true) | head -n 1 || true )"
if [ -z "$BASE_TAR" ] || [ -z "$FIRST_ENTRY" ]; then
	echo "ERROR: invalid or empty base tarball: ${BASE_TAR:-none}" >&2
	exit 1
fi
echo -e "\033[36m Extract image \033[0m"
TAR_EXTRA_ARGS=()
if [ "$ROCKCHIP_ROOTFS_MODE" = "unshare" ]; then
	TAR_EXTRA_ARGS+=(--exclude='./dev/*' --exclude='dev/*' --exclude='./binary/dev/*' --exclude='binary/dev/*')
fi
case "$FIRST_ENTRY" in
	binary/*|./binary/*)
		"${SUDO[@]}" tar "${TAR_EXTRA_ARGS[@]}" -xpf "$BASE_TAR"
		;;
	*)
		"${SUDO[@]}" mkdir -p "$TARGET_ROOTFS_DIR"
		"${SUDO[@]}" tar "${TAR_EXTRA_ARGS[@]}" -xpf "$BASE_TAR" -C "$TARGET_ROOTFS_DIR"
		;;
esac
"${SUDO[@]}" mkdir -p "$TARGET_ROOTFS_DIR/dev" "$TARGET_ROOTFS_DIR/dev/pts" "$TARGET_ROOTFS_DIR/proc" "$TARGET_ROOTFS_DIR/sys" "$TARGET_ROOTFS_DIR/tmp"

# packages folder: packages-local/$ARCH/<group> overrides packages/$ARCH/<group>
if [ ! -d packages/$ARCH ]; then
	echo "ERROR: packages/$ARCH not found. Run ./scripts/rockchip-fetch-external.sh first" >&2
	exit 1
fi
"${SUDO[@]}" mkdir -p $TARGET_ROOTFS_DIR/packages
for group_dir in packages/$ARCH/*/; do
	group=$(basename "$group_dir")
	if ls packages-local/$ARCH/$group/*.deb >/dev/null 2>&1; then
		echo -e "\033[35m[LOCAL-OVERRIDE] packages-local/$ARCH/$group overrides packages/$ARCH/$group\033[0m"
		"${SUDO[@]}" mkdir -p $TARGET_ROOTFS_DIR/packages/$group
		"${SUDO[@]}" cp -rpf packages-local/$ARCH/$group/*.deb $TARGET_ROOTFS_DIR/packages/$group/
	else
		"${SUDO[@]}" cp -rpf "$group_dir" $TARGET_ROOTFS_DIR/packages/
	fi
done

# User-built packages produced by scripts/rockchip-build-pkg.sh --app
if ls packages-local/$ARCH/custom/*.deb >/dev/null 2>&1; then
	"${SUDO[@]}" mkdir -p $TARGET_ROOTFS_DIR/packages/custom
	"${SUDO[@]}" cp -rpf packages-local/$ARCH/custom/*.deb $TARGET_ROOTFS_DIR/packages/custom/
fi

# overlay folder (normalize git-untracked 0700 dir modes except .ssh/private)
"${SUDO[@]}" cp -rpf overlay/* $TARGET_ROOTFS_DIR/
"${SUDO[@]}" find overlay -type d ! -name '.ssh' ! -name 'private' -printf '%P\n' | \
	while IFS= read -r rel; do
		[ -n "$rel" ] && "${SUDO[@]}" chmod 00755 "$TARGET_ROOTFS_DIR/$rel" 2>/dev/null || true
	done

# overlay-firmware folder (closed-source NPU/firmware stack, EXTRAS-gated)
if [ "$EXTRAS" == "1" ] && [ -d overlay-firmware ]; then
	"${SUDO[@]}" cp -rpf overlay-firmware/* $TARGET_ROOTFS_DIR/
fi

# overlay-debug folder
# adb, video, camera  test file
if [ "$VERSION" == "debug" ] && [ -d overlay-debug ]; then
	"${SUDO[@]}" cp -rpf overlay-debug/* $TARGET_ROOTFS_DIR/
fi

echo -e "\033[36m Change root.....................\033[0m"

ID=$(stat --format %u $TARGET_ROOTFS_DIR)

# Mount pseudo-filesystems required by dpkg postinst scripts (e.g. py3compile needs /dev/pts)
cleanup_mounts() {
    if [ "$ROCKCHIP_ROOTFS_MODE" = "unshare" ]; then
        "${SUDO[@]}" umount -l $TARGET_ROOTFS_DIR/dev  2>/dev/null || true
        "${SUDO[@]}" umount -l $TARGET_ROOTFS_DIR/sys  2>/dev/null || true
        "${SUDO[@]}" umount -l $TARGET_ROOTFS_DIR/proc 2>/dev/null || true
    else
        "${SUDO[@]}" umount $TARGET_ROOTFS_DIR/dev/pts 2>/dev/null || true
        "${SUDO[@]}" umount $TARGET_ROOTFS_DIR/dev     2>/dev/null || true
        "${SUDO[@]}" umount $TARGET_ROOTFS_DIR/sys     2>/dev/null || true
        "${SUDO[@]}" umount $TARGET_ROOTFS_DIR/proc    2>/dev/null || true
    fi
}
trap cleanup_mounts EXIT

if [ "$ROCKCHIP_ROOTFS_MODE" = "unshare" ]; then
    "${SUDO[@]}" mount --rbind /proc $TARGET_ROOTFS_DIR/proc
    "${SUDO[@]}" mount --rbind /sys  $TARGET_ROOTFS_DIR/sys
    "${SUDO[@]}" mount --rbind /dev  $TARGET_ROOTFS_DIR/dev
else
    "${SUDO[@]}" mount --bind /proc   $TARGET_ROOTFS_DIR/proc
    "${SUDO[@]}" mount --bind /sys    $TARGET_ROOTFS_DIR/sys
    "${SUDO[@]}" mount --bind /dev    $TARGET_ROOTFS_DIR/dev
    "${SUDO[@]}" mount -t devpts devpts $TARGET_ROOTFS_DIR/dev/pts -o gid=5,mode=620
fi

# Pass host ID into chroot via temp file (quoted heredoc prevents host expansion)
# Write host terminal size into chroot so prompt/output line up correctly
"${SUDO[@]}" sh -c "echo $ID $(tput cols 2>/dev/null || echo 80) $(tput lines 2>/dev/null || echo 24) > $TARGET_ROOTFS_DIR/tmp/.build_id"

# Pass build parameters into the chroot (DNS servers, mirror, snapshot, switches)
"${SUDO[@]}" sh -c "cat > $TARGET_ROOTFS_DIR/tmp/.build_env <<BUILDENVEOF
ROOTFS_DNS_SERVERS=\"${ROOTFS_DNS_SERVERS:-8.8.8.8 127.0.0.53 114.114.114.114}\"
DEBIAN_MIRROR=\"${DEBIAN_MIRROR:-https://mirrors.tuna.tsinghua.edu.cn/debian}\"
DEBIAN_SECURITY_MIRROR=\"${DEBIAN_SECURITY_MIRROR:-https://mirrors.tuna.tsinghua.edu.cn/debian-security}\"
DEBIAN_SNAPSHOT=\"${DEBIAN_SNAPSHOT:-}\"
ROCKCHIP_SDK_EXTRAS=$EXTRAS
WITH_CHROMIUM=$WITH_CHROMIUM
ROCKCHIP_MALI=\"${ROCKCHIP_MALI:-valhall-g610-g29p1}\"
ROCKCHIP_ROOTFS_MODE=\"${ROCKCHIP_ROOTFS_MODE}\"
RK_DEV_ROOT_SSH=\"${RK_DEV_ROOT_SSH:-0}\"
VERSION=\"${VERSION}\"
BUILDENVEOF"

cat << 'CHEOF' | "${SUDO[@]}" chroot "$TARGET_ROOTFS_DIR" /bin/bash --norc --noprofile

set -e

# ============================================================
#  Read host-side ID passed via temp file
# ============================================================
read -r ID TERM_COLS TERM_ROWS < /tmp/.build_id
rm -f /tmp/.build_id
# Load build parameters passed from the host
. /tmp/.build_env
rm -f /tmp/.build_env
# Ensure dbus config directories are world-readable/traversable
if [ -d /usr/share/dbus-1 ]; then
	chmod 0755 /usr/share/dbus-1
	[ -d /usr/share/dbus-1/system.d ] && chmod -R a+rX /usr/share/dbus-1/system.d
fi

# In rootless unshare + qemu-user builds, apt's _apt sandbox fails under
# nested user namespaces; disable it only for the duration of this build.
if [ "${ROCKCHIP_ROOTFS_MODE:-}" = "unshare" ]; then
	printf 'APT::Sandbox::User "root";\n' > /etc/apt/apt.conf.d/99-unshare-sandbox-root
fi
echo "rockchip" > /etc/hostname
if ! grep -q 'rockchip' /etc/hosts 2>/dev/null; then
	printf '127.0.0.1\tlocalhost rockchip\n::1\t\tlocalhost ip6-localhost ip6-loopback\n' > /etc/hosts
fi
# Apply host terminal size so output lines up correctly
stty cols "${TERM_COLS:-80}" rows "${TERM_ROWS:-24}" 2>/dev/null || true

# ============================================================
#  Helper functions: structured output + error handling
# ============================================================

STEP=0
TOTAL_STEPS=20

# Print a numbered step banner
step() {
    STEP=$((STEP + 1))
    echo ""
    echo -e "\033[1;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
    echo -e "\033[1;34m  [${STEP}/${TOTAL_STEPS}] $1\033[0m"
    echo -e "\033[1;34m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
}

# Install packages: log full dpkg output to file, print summary to terminal.
# On failure, print the error lines and abort.
#   Usage: pkg_install "description" pkg1 pkg2 ...
#          pkg_install "description" /path/to/*.deb
pkg_install() {
    local desc="$1"; shift
    local logfile="/tmp/apt-install-${STEP}.log"

    echo -e "\033[36m  -> ${desc} ...\033[0m"

    if apt-get install -fy --allow-downgrades "$@" > "$logfile" 2>&1; then
        local count
        count=$(grep -c "^Setting up " "$logfile" 2>/dev/null || echo 0)
        echo -e "\033[32m    [OK] Done (${count} packages installed/upgraded)\033[0m"
    else
        echo -e "\033[1;31m    [FAIL] Error details:\033[0m"
        grep -E "^E:|error|failed|unable|not found" "$logfile" 2>/dev/null | tail -10 | \
            sed 's/^/    /'
        echo -e "\033[1;31m    Full log: ${logfile}\033[0m"
        return 1
    fi
}

# Purge packages: silently skip names that are not installed (the lists
# are shared across rootfs variants), but fail the build when apt refuses
# to remove installed packages - a silent skip would shrink nothing.
# One call must pass a dependency-complete set: apt will not remove a
# package whose hard Depends would break a package that stays.
#   Usage: pkg_purge "description" pkg1 pkg2 ...
pkg_purge() {
    local desc="$1"; shift
    local logfile="/tmp/apt-purge-${STEP}.log"
    local installed=() pkg

    for pkg in "$@"; do
        case "$(dpkg-query -W -f='${Status}' "$pkg" 2>/dev/null)" in
            *"ok installed") installed+=("$pkg") ;;
        esac
    done

    if [ ${#installed[@]} -eq 0 ]; then
        echo -e "\033[33m  [SKIP] ${desc}: none of these packages are installed\033[0m"
        return 0
    fi

    echo -e "\033[36m  -> ${desc} (${#installed[@]} packages) ...\033[0m"

    if apt-get purge -y --allow-change-held-packages "${installed[@]}" > "$logfile" 2>&1; then
        echo -e "\033[32m    [OK] Purged: ${installed[*]}\033[0m"
    else
        echo -e "\033[1;31m    [FAIL] ${desc}: apt refused to purge:\033[0m"
        grep -E "^E:|unmet dependencies|breaks|not going to be|Depends:" "$logfile" | tail -8 | sed 's/^/    /'
        echo -e "\033[1;31m    Full log: ${logfile}\033[0m"
        return 1
    fi
}

# ============================================================
#  Error trap: print location on any unhandled failure
# ============================================================
on_error() {
    local lineno=$1
    echo ""
    echo -e "\033[1;31m========================================\033[0m"
    echo -e "\033[1;31m  [FAIL] Build failed in chroot (line: ${lineno})\033[0m"
    echo -e "\033[1;31m========================================\033[0m"
    exit 1
}
trap 'on_error $LINENO' ERR

# ============================================================
#  Step 1: Fix ownership + DNS
# ============================================================
step "Fix ownership & configure DNS"

if [ "$ID" -ne 0 ]; then
       echo -e "[36m  -> Fixing file ownership (uid $ID -> 0) ...[0m"
       find / -user $ID -exec chown -h 0:0 {} \; 2>/dev/null || true
       echo -e "[32m    [OK] Ownership fixed[0m"
else
       echo -e "[32m  -> Ownership already root, skipping[0m"
fi

if ls /home/ >/dev/null 2>&1; then
       echo -e "[36m  -> Fixing /home/* ownership ...[0m"
       for u in $(ls /home/); do
               chown -h -R $u:$u /home/$u 2>/dev/null || true
       done
fi

echo -e "[36m  -> Adding DNS nameservers ...[0m"
for ns in ${ROOTFS_DNS_SERVERS:-8.8.8.8 127.0.0.53 114.114.114.114}; do
	echo "nameserver $ns" >> /etc/resolv.conf
done
echo -e "[32m    [OK] DNS configured[0m"

# ============================================================
#  Step 2: Configure APT sources & update
# ============================================================
step "Configure APT sources & update index"

if [ -n "$DEBIAN_SNAPSHOT" ]; then
	# Pinned snapshot mode: lock the archive to an exact timestamp.
	# snapshot.debian.org is old by design, so validity checks must be off.
	echo 'Acquire::Check-Valid-Until "false";' > /etc/apt/apt.conf.d/99-snapshot
	echo 'Acquire::Check-Date "false";' >> /etc/apt/apt.conf.d/99-snapshot
	cat > /etc/apt/sources.list <<SNAPSRC
deb http://snapshot.debian.org/archive/debian/${DEBIAN_SNAPSHOT} trixie main contrib
deb http://snapshot.debian.org/archive/debian/${DEBIAN_SNAPSHOT} trixie-backports main contrib
deb-src http://snapshot.debian.org/archive/debian/${DEBIAN_SNAPSHOT} trixie-backports main contrib
SNAPSRC
else
	echo "deb ${DEBIAN_MIRROR}/ trixie-backports main contrib" >> /etc/apt/sources.list
	echo "deb-src ${DEBIAN_MIRROR}/ trixie-backports main contrib" >> /etc/apt/sources.list
fi

apt-get update 2>&1
apt-get upgrade -y 2>&1

# ============================================================
#  Step 3: Passwordless serial console login
# ============================================================
step "Configure passwordless serial login"
echo -e "\033[36m  -> Patching serial-getty@.service ...\033[0m"

sed -i "s~\(^ExecStart=.*\)~# \1\nExecStart=-/bin/sh -c '/bin/bash -l </dev/%I >/dev/%I 2>\&1'~" /usr/lib/systemd/system/serial-getty@.service
echo -e "\033[32m    [OK] Serial console will auto-login as root\033[0m"

# ============================================================
#  Step 4: Power management
# ============================================================
step "Install power management tools"

pkg_install "Power management" pm-utils triggerhappy bsdmainutils
if [ -f /etc/systemd/logind.conf ]; then
	sed -i "s/#HandlePowerKey=.*/HandlePowerKey=ignore/" /etc/systemd/logind.conf
else
	mkdir -p /etc/systemd/logind.conf.d
	printf '[Login]\nHandlePowerKey=ignore\n' > /etc/systemd/logind.conf.d/rockchip.conf
fi

# ============================================================
#  Step 5: System services
# ============================================================
step "Configure system services"

echo -e "[36m  -> Masking slow boot services ...[0m"
systemctl mask systemd-networkd-wait-online.service
systemctl mask NetworkManager-wait-online.service
rm -f /lib/systemd/system/wpa_supplicant@.service
# console-setup/keyboard-setup sit on the graphical.target critical chain
# (3.7s + 1.5s measured on RK3576 Debian 13); console font/keymap are
# pre-cached by setupcon, so mask both for faster boot.
systemctl mask console-setup.service
systemctl mask keyboard-setup.service
echo -e "[32m    [OK] Boot-wait services masked[0m"

# ============================================================
#  Step 6: Check for desktop environment
# ============================================================
step "Check desktop environment"

HAS_XORG=1
if ! [ -e /usr/bin/X ]; then
	HAS_XORG=0
	echo -e "\033[33m  [INFO] No Xorg (/usr/bin/X not found), continuing with Weston/GStreamer/vendor packages\033[0m"
else
	echo -e "\033[32m  [OK] Xorg detected, continuing with full desktop & multimedia stack\033[0m"
fi

# Ensure SSH server and wired DHCP networking are enabled on boot.
# Root SSH password login is opt-in only (RK_DEV_ROOT_SSH=1 or VERSION=debug);
# release images keep sshd default (prohibit-password) to avoid public-image risk.
pkg_install "OpenSSH server" openssh-server || true
echo "root:rockchip" | chpasswd
if [ "${RK_DEV_ROOT_SSH:-0}" = "1" ] || [ "${VERSION:-}" = "debug" ]; then
	mkdir -p /etc/ssh/sshd_config.d
	install -m 0644 /dev/null /etc/ssh/sshd_config.d/50-root.conf
	printf 'PermitRootLogin yes\n' > /etc/ssh/sshd_config.d/50-root.conf
fi
systemctl enable ssh 2>/dev/null || true
mkdir -p /etc/systemd/network
cat > /etc/systemd/network/20-wired.network <<'NETEOF'
[Match]
Name=en* eth*

[Network]
DHCP=yes
NETEOF
systemctl enable systemd-networkd 2>/dev/null || true

# ============================================================
#  Step 7: RGA / Video codec / GStreamer
# ============================================================
step "Install video codec (RGA / MPP / GStreamer)"

pkg_install "RGA" /packages/rga2/*.deb
pkg_install "GStreamer core" gstreamer1.0-plugins-bad gstreamer1.0-plugins-base gstreamer1.0-plugins-ugly gstreamer1.0-tools gstreamer1.0-alsa gstreamer1.0-plugins-base-apps
pkg_install "MPP hardware codec" /packages/mpp/*
pkg_install "GStreamer RKMPP plugin" /packages/gst-rkmpp/*.deb
pkg_install "GStreamer extra" /packages/gstreamer/*.deb
pkg_install "GStreamer Base plugin" /packages/gst-plugins-base1.0/*.deb
pkg_install "GStreamer Bad plugin" /packages/gst-plugins-bad1.0/*.deb
pkg_install "GStreamer Good plugin" /packages/gst-plugins-good1.0/*.deb

# ============================================================
#  Step 8: Camera
# ============================================================
step "Install camera support"

apt-get purge -y libcamera0.4 2>/dev/null || true
pkg_install "Camera tools" v4l-utils libcamera-dev libspa-0.2-libcamera libspa-0.2-modules pipewire
pkg_install "libv4l" /packages/libv4l/*.deb
if [ "$HAS_XORG" = "1" ]; then
	pkg_install "Cheese" cheese
	pkg_install "Cheese camera" /packages/cheese/*.deb
fi
pkg_install "libcamera" /packages/libcamera/*.deb

# ============================================================
#  Step 9: Chromium / libdrm
# ============================================================
step "Install Chromium / libdrm"

if [ "$WITH_CHROMIUM" == "1" ] && ls /packages/chromium/*.deb >/dev/null 2>&1; then
	pkg_install "Chromium browser" /packages/chromium/*.deb
else
	echo -e "\033[33m  [WARN] Chromium skipped (WITH_CHROMIUM=0 or asset not fetched)\033[0m"
fi
pkg_install "libdrm" /packages/libdrm/*.deb
pkg_install "libdrm-cursor" /packages/libdrm-cursor/*.deb
# ============================================================
#  Step 10: glmark2 (from the Debian archive: the package ships
#  unmodified upstream Debian binaries, no local patch needed)
# ============================================================
step "Install glmark2 benchmark"
pkg_install "glmark2 (Wayland flavors)" glmark2-wayland glmark2-es2-wayland || \
	pkg_install "glmark2" glmark2 || \
	echo -e "\033[33m  [WARN] glmark2 not available from apt, skipping\033[0m"

# ============================================================
#  Step 11: rknpu2 tar (closed-source NPU runtime, EXTRAS only)
# ============================================================
if [ "$ROCKCHIP_SDK_EXTRAS" == "1" ]; then
	if [ -e "/usr/lib/aarch64-linux-gnu" ]; then
		step "Install rknpu2"
		if ls /packages/rknpu2/rknpu2.tar >/dev/null 2>&1; then
			mv /packages/rknpu2/rknpu2.tar /
			echo -e "\033[32m    [OK] rknpu2.tar moved to /\033[0m"
		else
			echo -e "\033[33m  [WARN] /packages/rknpu2/rknpu2.tar not found, skipping\033[0m"
		fi
	fi
else
	echo -e "\033[33m  [INFO] ROCKCHIP_SDK_EXTRAS=$ROCKCHIP_SDK_EXTRAS: rknpu2 skipped (closed-source)\033[0m"
fi

# ============================================================
#  Step 12: Chinese fonts & ibus input method
# ============================================================
step "Install Chinese fonts & input method"

echo -e "\033[36m  -> Configuring zh_CN locale ...\033[0m"
[ -f /etc/locale.gen ] || printf 'zh_CN.UTF-8 UTF-8\nen_US.UTF-8 UTF-8\n' > /etc/locale.gen
sed -i 's/^# *\(zh_CN.UTF-8\)/\1/' /etc/locale.gen
locale-gen
update-locale LANG=zh_CN.UTF-8 LANGUAGE=zh_CN:zh

pkg_install "Chinese fonts" ttf-wqy-zenhei fonts-aenigma xfonts-intl-chinese
pkg_install "ibus input method" ibus ibus-libpinyin

# ============================================================
#  Step 13: Pipewire audio
# ============================================================
step "Install pipewire audio"
pkg_install "Pipewire & ALSA tools" alsa-utils pipewire pipewire-pulse pipewire-alsa libspa-0.2-bluetooth

# ============================================================
#  Step 14: Weston / Wayland
# ============================================================
step "Install weston & wayland"
pkg_install "Weston compositor" libseat-dev weston

if ls /packages/weston/*.deb >/dev/null 2>&1; then
	pkg_install "Weston (custom)" /packages/weston/*.deb
else
	echo -e "\033[33m  [WARN] /packages/weston/ not found, skipping\033[0m"
fi

if ls /packages/wayland/*.deb >/dev/null 2>&1; then
	pkg_install "Wayland" /packages/wayland/*.deb
else
	echo -e "\033[33m  [WARN] /packages/wayland/ not found, skipping\033[0m"
fi

# ============================================================
#  Step 15: Mutter (GL_OES_EGL_image_external NV12 compositing)
# ============================================================
step "Install mutter compositor"
if [ "$HAS_XORG" = "1" ] && ls /packages/mutter/*.deb >/dev/null 2>&1; then
	pkg_install "Mutter" /packages/mutter/*.deb gnome-session
else
	echo -e "\033[33m  [INFO] Mutter skipped (HAS_XORG=$HAS_XORG or /packages/mutter/ absent)\033[0m"
fi

# ============================================================
#  Step 16: Totem media player
# ============================================================
step "Install totem media player"
if [ "$HAS_XORG" = "1" ] && ls /packages/totem/*.deb >/dev/null 2>&1; then
	pkg_install "python3-xdg" python3-xdg
	pkg_install "Totem" /packages/totem/*.deb
else
	echo -e "\033[33m  [INFO] Totem skipped (HAS_XORG=$HAS_XORG or /packages/totem/ absent)\033[0m"
fi

# ============================================================
#  Step 17: Copy vendor debs & cleanup
# ============================================================
step "Copy vendor debs & final cleanup"

# Custom user-built packages (from scripts/rockchip-build-pkg.sh --app)
if ls /packages/custom/*.deb >/dev/null 2>&1; then
	pkg_install "Custom local packages" /packages/custom/*.deb
fi

# Install selected Mali GPU userspace driver directly at build time
# (replaces legacy first-boot rockchip.service apt install /*.deb flow).
# Override with ROCKCHIP_MALI=bifrost-g52-g29p1 / none as needed.
if [ "$ROCKCHIP_MALI" != "none" ] && ls /packages/libmali/libmali-${ROCKCHIP_MALI}*.deb >/dev/null 2>&1; then
	pkg_install "Mali GPU driver (${ROCKCHIP_MALI})" /packages/libmali/libmali-${ROCKCHIP_MALI}*.deb
else
	echo -e "\033[33m  [INFO] libmali skipped (ROCKCHIP_MALI=$ROCKCHIP_MALI)\033[0m"
fi
if [ "$ROCKCHIP_SDK_EXTRAS" == "1" ]; then
	cp -f /packages/rkisp/*.deb / 2>/dev/null || true
	cp -f /packages/rkaiq/*.deb / 2>/dev/null || true
	if ls /packages/rknpu3/*/*.deb >/dev/null 2>&1; then
		cp -f /packages/rknpu3/*/*.deb /
	else
		echo -e "\033[33m  [WARN] /packages/rknpu3/ not found, skipping\033[0m"
	fi
else
	echo -e "\033[33m  [INFO] ROCKCHIP_SDK_EXTRAS=0: rkisp/rkaiq/rknpu3 closed-source debs skipped\033[0m"
fi
cp -rf /usr/lib/firmware/rockchip/ / 2>/dev/null || true

echo -e "\033[32m    [OK] Vendor debs copied\033[0m"

# ============================================================
#  Step 18: Organize firmware directory
# ============================================================
step "Organize firmware & clean package dirs"
rm -rf /usr/lib/firmware
mkdir -p /usr/lib/firmware/
if [ -d /rockchip ]; then
	mv /rockchip /usr/lib/firmware/
fi

# ============================================================
#  Step 19: Shrink - remove unnecessary packages
# ============================================================
step "Shrink: remove unnecessary packages"

# DRI libraries - keep only the ones needed for Rockchip
if [ -e "/usr/lib/arm-linux-gnueabihf/dri/rockchip_dri.so" ]; then
	[ -e /usr/bin/X ] && sed -i "1aexport LD_PRELOAD=/usr/lib/arm-linux-gnueabihf/libdrm-cursor.so.1" /usr/bin/X
	cd /usr/lib/arm-linux-gnueabihf/dri/
	cp kms_swrast_dri.so swrast_dri.so rockchip_dri.so / 2>/dev/null || true
	rm -f /usr/lib/arm-linux-gnueabihf/dri/*.so
	mv /*.so /usr/lib/arm-linux-gnueabihf/dri/ 2>/dev/null || true
elif [ -e "/usr/lib/aarch64-linux-gnu/dri/rockchip_dri.so" ]; then
	[ -e /usr/bin/X ] && sed -i "1aexport LD_PRELOAD=/usr/lib/aarch64-linux-gnu/libdrm-cursor.so.1" /usr/bin/X
	cd /usr/lib/aarch64-linux-gnu/dri/
	cp kms_swrast_dri.so swrast_dri.so rockchip_dri.so / 2>/dev/null || true
	rm -f /usr/lib/aarch64-linux-gnu/dri/*.so
	mv /*.so /usr/lib/aarch64-linux-gnu/dri/ 2>/dev/null || true
	rm -f /etc/profile.d/qt.sh
fi
cd /

# Remove large unused components. Every set is dependency-complete: apt
# refuses removals whose hard Depends would break a kept package, so
# reverse dependencies must be listed in the same set (verified against
# the trixie GNOME rootfs dpkg status).
# Do NOT purge on this rootfs (would drag out the whole graphics stack):
#   libllvm19 / libz3-4     - mesa-libgallium -> libgl* -> gnome-shell/gdm3
#   libdrm-amdgpu1          - mesa-libgallium
#   libcodec2-1.2           - libavcodec61 -> gstreamer-bad/cheese/totem
#   libdnnl3.6              - libonnxruntime (NPU stack)
pkg_purge "X video drivers & desktop metas" \
	task-desktop xorg xserver-xorg xserver-xorg-video-all \
	xserver-xorg-video-amdgpu xserver-xorg-video-ati xserver-xorg-video-radeon xserver-xorg-video-nouveau
pkg_purge "Speech stack" orca speech-dispatcher speech-dispatcher-audio-plugins
pkg_purge "WebKit/WPE (chromium is the browser)" \
	libwebkit2gtk-4.1-0 libwebkitgtk-6.0-4 gir1.2-webkit2-4.1 \
	libwpewebkit-2.0-1 libwpe-1.0-1 libwpebackend-fdo-1.0-1 gstreamer1.0-wpe \
	yelp libyelp0 gnome-user-docs gnome-sushi gnome-calendar gnome-contacts \
	evolution-data-server libedataserverui-1.2-4t64 libedataserverui4-1.0-0t64 libfolks-eds26
# 32/64-bit are cleaned separately: the gcc/g++/binutils binaries live
# in arch-triplet-suffixed packages (and libgprofng0 is 64-bit only), so
# pick the names for the architecture being built instead of putting
# both arches in one list. Keep cpp/cpp-14/cpp-<triplet>/gcc-14-base:
# x11-xserver-utils, which gdm3 Depends on, Depends on cpp.
if [ "$(dpkg --print-architecture)" = "armhf" ]; then
	# Debian 32-bit: arm-linux-gnueabihf toolchain
	TOOLCHAIN_ARCH_PKGS="gcc-14-arm-linux-gnueabihf g++-14-arm-linux-gnueabihf
		gcc-arm-linux-gnueabihf g++-arm-linux-gnueabihf
		binutils-arm-linux-gnueabihf"
else
	# Debian 64-bit: aarch64-linux-gnu toolchain
	TOOLCHAIN_ARCH_PKGS="gcc-14-aarch64-linux-gnu g++-14-aarch64-linux-gnu
		gcc-aarch64-linux-gnu g++-aarch64-linux-gnu
		binutils-aarch64-linux-gnu libgprofng0"
fi
pkg_purge "GCC toolchain" \
	build-essential dpkg-dev gcc g++ gcc-14 g++-14 \
	$TOOLCHAIN_ARCH_PKGS \
	binutils binutils-common libbinutils libctf0 \
	libgcc-14-dev libstdc++-14-dev libasan8 cmake cmake-data
pkg_purge "Debug symbol pkgs" $(dpkg-query -W -f='${Package}\n' 2>/dev/null | grep -- '-dbgsym$' || true)
pkg_purge "Scientific libs" libvtk9.3 libgdal36 gdal-data gdal-plugins
pkg_purge "Other unused pkgs" debian-keyring proj-data

echo -e "\033[36m  -> Autoremoving orphaned dependencies ...\033[0m"
apt-get autoremove -y --allow-change-held-packages 2>/dev/null || true

# Hold the final package set. Done after the shrink purges so apt is
# free to resolve removals while they run (the resolver refuses to drop
# held packages).
apt list --installed 2>/dev/null | grep -v oldstable | cut -d/ -f1 | xargs apt-mark hold >/dev/null 2>&1 || true

# ============================================================
#  Step 20: Shrink - clean docs / headers / cache
# ============================================================
step "Shrink: clean docs / headers / cache"

# Build receipt: full package list consumed by the cleanroom verification
dpkg-query -W -f='${Package} ${Version}\n' > /rootfs-packages.txt

echo -e "\033[36m  -> Purging unused locales ...\033[0m"
locale-gen --purge en_US.UTF-8 zh_CN.UTF-8 2>/dev/null || true
find /usr/share/locale -mindepth 1 -maxdepth 1 \
	! -name 'en' ! -name 'zh*' ! -name 'locale.alias' \
	-exec rm -rf {} + 2>/dev/null || true

echo -e "\033[36m  -> Removing unused fonts ...\033[0m"
rm -rf /usr/share/fonts/X11 /usr/share/fonts/type1

echo -e "\033[36m  -> Cleaning APT cache ...\033[0m"
rm -f /etc/apt/apt.conf.d/99-unshare-sandbox-root
# Explicit spine directory & config file modes (do NOT blanket-sweep 0700 dirs,
# so systemd DynamicUser/private, /etc/ssl/private, /home/*/.ssh stay intact).
chmod 00755 / /usr /etc /var /usr/share /usr/lib /etc/systemd 2>/dev/null || true
chmod 01777 /tmp /var/tmp 2>/dev/null || true
chmod 0644 /etc/resolv.conf /etc/hostname /etc/hosts /etc/locale.gen \
	/etc/default/locale /etc/apt/sources.list /etc/ld.so.cache \
	/etc/ssl/certs/ca-certificates.crt 2>/dev/null || true
if [ -d /usr/share/dbus-1/system.d ]; then
	chmod 00755 /usr/share/dbus-1
	chmod -R a+rX /usr/share/dbus-1/system.d
fi
# Avoid shipping baked-in SSH host keys or a cloned machine-id across boards.
rm -f /etc/ssh/ssh_host_*
: > /etc/machine-id
chmod 0444 /etc/machine-id
rm -f /var/lib/dbus/machine-id
ln -s /etc/machine-id /var/lib/dbus/machine-id
apt-get clean 2>/dev/null || true
rm -rf /var/cache/apt/* /var/lib/apt/lists/* /packages

# ============================================================
#  Done
# ============================================================
echo ""
echo -e "\033[1;32m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"
echo -e "\033[1;32m  [OK] All chroot steps completed\033[0m"
echo -e "\033[1;32m━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━━\033[0m"

CHEOF

echo -e "\033[36m Cleanup.....................\033[0m"
