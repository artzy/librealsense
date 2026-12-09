cmake_minimum_required(VERSION 3.10)

project(RealSenseKinfuExample)

set(REPLAS3D_ROOT "D:/study/Replas3D" CACHE PATH "Replas3D root (kinfu headers + eigenlib)")
set(RS3DSDK_ROOT "D:/study/RS3DSDK" CACHE PATH "RS3DSDK root (RfsPlayback sources)")
set(RS3D_VCPKG_ZLIB "D:/GitHub/vcpkg/installed/x64-windows/lib/zlib.lib")
set(RS3D_VCPKG_ZLIB_DLL "D:/GitHub/vcpkg/installed/x64-windows/bin/zlib1.dll")
set(RS3D_VCPKG_INCLUDE "D:/GitHub/vcpkg/installed/x64-windows/include")

add_executable(rs-kinfu
    rs-kinfu.cpp
    "${RS3DSDK_ROOT}/src/rfs.cpp"
    "${RS3DSDK_ROOT}/src/types.cpp"
)
set_property(TARGET rs-kinfu PROPERTY CXX_STANDARD 17)
target_include_directories(rs-kinfu PRIVATE
    "${REPLAS3D_ROOT}/include"
    "${REPLAS3D_ROOT}/eigenlib"
    "${RS3DSDK_ROOT}/include"
    "${RS3DSDK_ROOT}/third_party"
    "${RS3D_VCPKG_INCLUDE}"
)
target_link_libraries(rs-kinfu PRIVATE "${RS3D_VCPKG_ZLIB}")

if(MSVC)
    target_compile_options(rs-kinfu PRIVATE /utf-8)
endif()

set_target_properties(rs-kinfu PROPERTIES FOLDER "Examples/OpenCV")

if(EXISTS "${RS3D_VCPKG_ZLIB_DLL}")
    add_custom_command(TARGET rs-kinfu POST_BUILD
        COMMAND ${CMAKE_COMMAND} -E copy_if_different
            "${RS3D_VCPKG_ZLIB_DLL}"
            "$<TARGET_FILE_DIR:rs-kinfu>"
    )
endif()

install(
    TARGETS rs-kinfu
    RUNTIME DESTINATION ${CMAKE_INSTALL_PREFIX}/bin
)
