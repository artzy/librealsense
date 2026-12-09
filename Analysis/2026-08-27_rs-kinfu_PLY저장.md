# rs-kinfu PLY 저장 (Replas3D KinFu)

날짜: 2026-08-27  
대상: `wrappers/opencv/kinfu/rs-kinfu.cpp`

## 변경

- OpenCV `opencv_rgbd` / imgproc 제거. 재구성은 `replas3d::kinfu::KinFu`.
- RecFusion SDK·헤더 없음.
- RS3 `Reconstruction` 링크 없음. PLY는 Replas3D `io::exportPly` (RS3 `Mesh::save`와 같은 binary little-endian).
- 창을 닫으면 워커 join 후 `kinfu_YYYYMMDD_HHMMSS.ply` (mm, JET 색, 면 0).

## 빌드

`BUILD_CV_KINFU_EXAMPLE=ON` 유지. 이 타겟은 OpenCV 라이브러리를 링크하지 않는다. `REPLAS3D_ROOT` 기본 `D:/study/Replas3D`.

```powershell
cmake --build d:\study\librealsense\build --config Release --target rs-kinfu
d:\study\librealsense\build\Release\rs-kinfu.exe
```

## 동작

라이브 카메라 없음. RF3/RFS만.

```powershell
d:\study\librealsense\build\Release\rs-kinfu.exe --sequence PATH.rf3 --depth-min 0.75 --depth-max 1.10 --out mesh.ply
```

D415 depth는 파일에서 읽는다. 1280×720이면 stride 2. 창을 쓰지 않고 끝나면 PLY를 저장한다.

`1.rf3` 전체 런: [2026-08-27_rf3_kinfu.md](./2026-08-27_rf3_kinfu.md)

