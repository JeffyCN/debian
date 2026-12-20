cmake_minimum_required(VERSION 3.15)
project(rk-drm-mpp-hello C)

find_package(PkgConfig REQUIRED)
pkg_check_modules(LIBDRM REQUIRED libdrm)
pkg_check_modules(MPP REQUIRED rockchip_mpp)

add_executable(rk-drm-mpp-hello main.c)
target_include_directories(rk-drm-mpp-hello PRIVATE
	${LIBDRM_INCLUDE_DIRS}
	${MPP_INCLUDE_DIRS})
target_link_libraries(rk-drm-mpp-hello PRIVATE ${LIBDRM_LIBRARIES})

install(TARGETS rk-drm-mpp-hello RUNTIME DESTINATION bin)
