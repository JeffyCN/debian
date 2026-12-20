/* rk-drm-mpp-hello: minimal build-environment probe for the Rockchip
 * Debian SDK. Compiles against libdrm (DRM device API) and proves the
 * rockchip_mpp development headers are wired, then packages into a .deb
 * by scripts/rockchip-build-pkg.sh --app. */
#include <stdio.h>

#include <xf86drm.h>
#include <rockchip/rk_mpi.h>

int main(void)
{
	printf("rk-drm-mpp-hello: drmAvailable()=%d\n", drmAvailable());
	printf("rk-drm-mpp-hello: libdrm + rockchip_mpp headers OK\n");
	return 0;
}
