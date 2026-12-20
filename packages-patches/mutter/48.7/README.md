# mutter patches — DMA-buf GPU Compositing and DRM Routing

Enable direct GPU compositing of linear and AFBC NV12/P010/NV15 DMA-buf
buffers, and preserve current DRM display routing when GNOME/mutter takes over.

Base: Debian 13 / GNOME 48, native KMS/Wayland backend.

## Problem

Some EGL implementations cannot import the NV12 chroma plane separately as
GR88. The standard multi-plane texture path then cannot import the buffer.
Packed NV15 and AFBC YUV buffers also require format advertising and import
support in Mutter.

Display allocation can select the first compatible plane even when another
plane is already bound to the target CRTC. Reassigning an occupied plane to a
different CRTC can fail during display takeover.

## Solution

Import complete YUV DMA-buf buffers as EGL images through
`GL_OES_EGL_image_external`, and sample them with `samplerExternalOES`.
Advertise the supported linear and AFBC formats through Wayland DMA-buf.

Read current plane bindings from DRM and prefer the compatible plane already
bound to the target CRTC. Apply the same policy to primary and cursor planes,
using an unbound compatible plane when no current binding can be inherited.
Retain Mutter's existing connector-to-CRTC selection.

Key implementation notes:

- Supply the buffer layout, color-space and sample-range hints required by
  the YUV EGL import path. Linear import describes both image planes; AFBC
  import describes a single compressed plane.
- Normalize `DRM_FORMAT_MOD_INVALID` to `DRM_FORMAT_MOD_LINEAR` for linear import.
- Declare `samplerExternalOES` in fragment shaders; avoid external sampler
  declarations in vertex shaders.
- Transfer ownership of the allocated texture array to `meta_multi_texture_new`.
- Preserve hardware `possible_crtcs`, type, lease and assignment uniqueness
  checks. Use current bindings without fixed connector names, VP numbers or
  DRM object IDs.
- Read current plane ownership in a synchronous KMS impl task before each
  configuration assignment. Use one temporary snapshot per device and release
  it on success, failure or VERIFY; unknown state is not treated as idle.
- Keep ownership tracking out of submission paths. No persistent plane-binding
  cache or submission prediction is added.
- Keep the existing primary allocation error and software cursor fallback
  paths when no safe candidate exists. Occupied cross-CRTC plane migration is
  outside the scope of this patch set.

## Patches

| Patch | Description |
|-------|-------------|
| `0001-cogl-GL_OES_EGL_image_external-support-for-Mali-G310.patch` | cogl: detect GL_OES_EGL_image_external; add samplerExternalOES shader path |
| `0002-mutter-NV12-P010-NV15-GPU-compositing-via-GL_OES_EGL.patch` | mutter: add external YUV multi-texture formats and rendering support |
| `0003-mutter-NV12-P010-NV15-DMA-buf-EGL-external-OES-reali.patch` | mutter: import complete NV12/P010/NV15 DMA-buf buffers and update format advertising |
| `0004-mutter-AFBC-YUV420_8BIT-10BIT-external-OES-GPU-compo.patch` | mutter: advertise and import single-plane AFBC YUV420_8BIT/10BIT buffers |
| `0005-native-inherit-current-primary-plane-routing.patch` | native: inherit current plane-to-CRTC bindings for primary and cursor allocation |

## Modified Files

| File | Change |
|------|--------|
| `cogl-driver-gles2.c` | Detect GL_OES_EGL_image_external; set feature flag |
| `cogl-pipeline-fragend-glsl.c` | Emit samplerExternalOES for external OES textures |
| `cogl-pipeline-vertend-glsl.c` | Skip external sampler declarations in vertex shaders |
| `meta-multi-texture-format.{c,h}` | Add external YUV multi-texture formats and sampling |
| `meta-wayland-dma-buf.c` | Advertise supported formats and realize linear/AFBC external textures |
| `meta-kms-plane.{c,h}` | Distinguish fake planes without relying on atomic property visibility |
| `meta-kms-device.{c,h}` | Expose a main-thread allocation snapshot through the existing impl synchronization |
| `meta-kms-impl-device.{c,h}` | Read current primary/cursor bindings from DRM for the allocation batch |
| `meta-monitor-manager-native.c` | Prepare one snapshot per device and release it after assignment |
| `meta-crtc-kms.c` | Prefer current ownership before selecting an idle compatible plane |

## AFBC compositing (0004)

Rockchip waylandsink sends AFBC-compressed NV12/NV15 as a **single-plane**
buffer re-typed to `DRM_FORMAT_YUV420_8BIT` or `DRM_FORMAT_YUV420_10BIT`.
The import path advertises these formats and creates a single external EGL
image for GPU compositing.

Key implementation notes:

- **AFBC block size is platform-specific.** The import code uses device-tree
  compatibility information to select the decoder's expected layout. Validate
  the FourCC, modifier, dimensions and strides on each target platform.
- **Single plane only** — AFBC stores Y and UV in one compressed buffer;
  describe PLANE0 with its modifier rather than a separate chroma plane.
- Pass the original YUV420 FourCC to EGL. The current colorimetry hints use a
  resolution/bit-depth heuristic: BT.709 for 720p and above or 10-bit buffers,
  and BT.601 otherwise.
- Reuse the external-OES texture allocation and shader path for both linear
  and compressed YUV buffers.
- Advertise AFBC format/modifier combinations through `init_formats()` and
  the EGL modifier query path.

For MPP decoder testing, enable AFBC for the individual playback process with
`GST_MPP_VIDEODEC_DEFAULT_ARM_AFBC=1`. For linear playback, unset both this
variable and `GST_MPP_VIDEODEC_DEFAULT_FBC`; their presence enables the default
even when the value is `0`.

## Base

- mutter 48.7-0+deb13u1, arm64

## Apply

Start from a freshly extracted matching Debian source tree without these SDK
patches applied. Apply the complete patch set in numerical order:

```bash
apt-get source mutter=48.7-0+deb13u1
cd mutter-48.7
mutter_patch_dir=/absolute/path/to/debian/packages-patches/mutter/48.7
for mutter_patch in "$mutter_patch_dir"/000[1-5]-*.patch; do
    patch --batch --fuzz=0 -p1 -i "$mutter_patch" || exit 1
done
```

Before compiling, back up the installed GPU userspace `.deb` files, stop the
display manager, and uninstall the matching runtime/debug packages. The quoted
`libmali-*` pattern covers Mali GPU variants; use the corresponding package
prefix for other GPU libraries. Keep the kernel GPU driver installed.

```bash
sudo systemctl stop display-manager.service
sudo apt-get remove --no-auto-remove 'libmali-*'
sudo apt-get build-dep mutter=48.7-0+deb13u1
DEB_BUILD_OPTIONS="parallel=4 nocheck" dpkg-buildpackage -b -uc -us
```

`nocheck` skips test execution. Adjust parallelism as needed; add `-nc` for an
incremental rebuild of the same source tree. Keep build dependency checks enabled.

## Post-build: check libmali dependency

Restore the saved GPU packages after either a successful or failed build,
then restart the display manager:

```bash
sudo dpkg -i /path/to/gpu-deb-backup/*.deb
sudo ldconfig
sudo systemctl start display-manager.service
```

Check package Depends and ELF NEEDED for unintended vendor GPU dependencies.
Build against generic EGL/GLES/GBM development libraries rather than removing
GPU dependencies from generated package metadata.

## Install

Install the matching runtime packages together:

```bash
dpkg -i libmutter-16-0_48.7-0+deb13u1_arm64.deb \
        gir1.2-mutter-16_48.7-0+deb13u1_arm64.deb \
        mutter-common_48.7-0+deb13u1_all.deb \
        mutter-common-bin_48.7-0+deb13u1_arm64.deb
```

Keep the package version unchanged and save the previous packages and SHA-256
hashes for rollback. Runtime packages are delivered under
`debian/packages/arm64/mutter/`.

After restarting the display session, verify the loaded Mutter/GPU libraries,
display routing and playback using the formats supported by the target.
Confirm negotiated caps, DMA-buf submission, frame progress and visible output;
record untested formats and image artifacts separately. Additional allocation
and state test harnesses remain outside the delivered patches and runtime
packages.
