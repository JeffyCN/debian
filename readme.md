## Introduction

A set of shell scripts that will build GNU/Linux distribution rootfs image
for rockchip platform.

> NOTE: For the public standalone build path (no internal SDK), follow
> `README.rockchip` first: it documents both the declarative `mkosi`
> workflow (`mkosi.conf` + `mkosi.profiles/<soc>/`) and the legacy
> `mk-base-debian.sh` / `mk-rootfs.sh` / `mk-image.sh` chain.

## Available Distro

* Debian 13 (Trixie-X11 and Wayland)~~

```
sudo apt-get install binfmt-support qemu-user-static debootstrap live-build
```

## Usage for 32bit Debian 13 (Trixie-32)

### Building debian system from linaro

Building a base debian system by ubuntu-build-service from linaro.

```
	RELEASE=trixie TARGET=base ARCH=armhf ./mk-base-debian.sh
```

Building a desktop debian system by ubuntu-build-service from linaro.

```
	RELEASE=trixie TARGET=desktop ARCH=armhf ./mk-base-debian.sh
```

### Building overlay with rockchip audio/video hardware accelerated

- Building with overlay with rockchip debian rootfs:

```
	RELEASE=trixie ARCH=armhf ./mk-rootfs.sh
```

- Building with overlay with rockchip debug debian rootfs:

```
	VERSION=debug ARCH=armhf ./mk-rootfs-trixie.sh
```

### Creating roofs image

Creating the ext4 image(linaro-rootfs.img):

```
	./mk-image.sh
```

---

## Usage for 64bit Debian 13 (trixie-64)

### Building debian system from linaro

Building a base debian system by ubuntu-build-service from linaro.

```
	RELEASE=trixie TARGET=desktop ARCH=arm64 ./mk-base-debian.sh
```

### Building overlay with rockchip audio/video hardware accelerated

- Building the rk-debian rootfs

```
	RELEASE=trixie ARCH=arm64 ./mk-rootfs.sh
```

- Building the rk-debain rootfs with debug

```
	VERSION=debug ARCH=arm64 ./mk-rootfs-trixie.sh
```

### Creating roofs image

Creating the ext4 image(linaro-rootfs.img):

```
	./mk-image.sh
```
---

## Cross Compile for ARM Debian

[Docker + Multiarch](http://opensource.rock-chips.com/wiki_Cross_Compile#Docker)

## Package Code Base

The patch list at [rockchip-linux/rk-rootfs-build](https://github.com/rockchip-linux/rk-rootfs-build/tree/master/packages-patches)
is lineage only: it belongs to the historical upstream this repository
was seeded from. The active build path is `README.rockchip` (fetch the
release assets, then the documented script chain); the patches actually
applied live in this tree's `packages-patches/`.

## License information

Please see [debian license](https://www.debian.org/legal/licenses/)

## FAQ

- noexec or nodev issue
noexec or nodev issue /usr/share/debootstrap/functions: line 1450:
../rootfs/ubuntu-build-service/trixie-desktop-arm64/chroot/test-dev-null:
Permission denied E: Cannot install into target
...
mounted with noexec or nodev

Solution: mount -o remount,exec,dev xxx (xxx is the mount place), then rebuild it.
