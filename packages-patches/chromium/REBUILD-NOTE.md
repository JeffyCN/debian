Chromium rebuild (rockchip-custom-chromium asset)
==================================================

The chromium-ozone-wayland package (150.0.7871.186) is built from the
OSSystems/meta-browser Yocto recipe tree with the Rockchip Wayland/V4L2
patches in this directory (chromium_150.0.7871/).

It is a HEAVYWEIGHT build (>= 64 GB RAM and an x86_64 cross host are
required; a full build takes many hours). It is deliberately NOT covered
by the one-command rebuild flow of scripts/rockchip-build-pkg.sh.

Supported paths:
  1. Prebuilt asset: ./scripts/rockchip-fetch-external.sh (default) --
     downloads the SHA256-locked rockchip-custom-chromium-arm64 tarball
     from the JeffyCN/debian GitHub Release.
  2. Light build: ROCKCHIP_SDK_EXTRAS is unrelated; use
     ./scripts/rockchip-fetch-external.sh --without-chromium and build the
     rootfs with WITH_CHROMIUM=0 to skip the browser entirely.

Patches here are applied on top of meta-browser's chromium_150.0.7871
recipe revision; consult the recipe history in OSSSystems/meta-browser
for the exact source revision that matches the prebuilt binaries.
