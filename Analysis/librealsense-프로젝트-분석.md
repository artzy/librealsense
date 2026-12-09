# librealsense 프로젝트 분석

> 분석 일자: 2026-07-27 (갱신)  
> 로컬 경로: `D:\study\librealsense`  
> SDK 버전: **2.58.2** (`include/librealsense2/rs.h`, `package.xml`)

---

## 1. 프로젝트 개요

**librealsense**는 RealSense™ 깊이 카메라(D400, D500 시리즈 등)용 **크로스 플랫폼 오픈소스 SDK**입니다. Apache 2.0 라이선스. 공식 저장소: [realsenseai/librealsense](https://github.com/realsenseai/librealsense).

### 핵심 기능

- Depth / Color / IR / IMU 스트리밍
- Intrinsic·Extrinsic 캘리브레이션 정보
- 후처리(정렬, spatial/temporal, hole-filling, pointcloud 등)
- ROS bag / ROS2 bag 녹화·재생
- 펌웨어 업데이트, Advanced Mode
- 선택: DDS(FastDDS), CUDA, GLSL

### 지원 제품 예

D555 PoE, D457 GMSL/FAKRA, D455, D435if, D405 등 스테레오 깊이 카메라.

---

## 2. 로컬 저장소 상태 (2026-07-27)

| 항목 | 값 |
|------|-----|
| 브랜치 | `master` |
| 원격 | `origin` → `https://github.com/artzy/librealsense.git` (포크) |
| HEAD | `109fdd10d` — D415 USB 진단·복구 PowerShell 스크립트 및 정리 문서 추가 |
| 업스트림 기본 개발 브랜치 | `development` |
| 빌드 산출물 | `build/`, `build-glfw-only/` 존재 |
| 로컬 분석 문서 | `Analysis/` (예제·캘리브·USB·도구 문서 다수) |

미추적 파일 예: git-hooks 스크립트, `wrappers/opencv/kinfu` 수정본(`*_new`/`*_org`).

---

## 3. 코드 규모 (pygount)

`third-party`, `build*` 제외 전체 요약:

| 언어 | Files | Code lines |
|------|------:|----------:|
| C++ | 473 | 93,737 |
| C | 520 | 36,218 |
| IPython | 312 | 29,870 |
| C# | 175 | 6,846 |
| Java | 112 | 6,142 |
| 기타 | … | … |
| **합계** | **2,873** | **~201,238** |

핵심 영역만 (`src` + `include` + `common` + `examples` + `tools` + `wrappers/python`):

| 합계 | ~1,057 files | **~113,486** code lines |

주력은 C++14 코어 라이브러리 + C 공개 API 헤더.

---

## 4. 디렉터리 구조

```
librealsense/
├── include/librealsense2/   # 공개 C/C++ API (rs.h, rs.hpp, h/, hpp/)
├── src/                     # realsense2 코어
│   ├── core/                # device/sensor/frame 인터페이스
│   ├── pipeline/            # 고수준 pipeline API
│   ├── proc/                # 후처리 필터 (align, spatial, pointcloud…)
│   ├── ds/d400, ds/d500     # 장치 계열 구현
│   ├── media/               # bag 녹화·재생
│   ├── mf/, linux/, win…    # OS별 백엔드
│   └── dds/                 # DDS (선택)
├── common/                  # Viewer 공통 UI
├── examples/                # 샘플 앱
├── tools/                   # viewer, fw-updater, enumerate-devices…
├── wrappers/                # Python, C#, Unity, OpenCV, PCL…
├── unit-tests/              # Python 테스트 프레임워크
├── third-party/             # rsutils, glfw, realdds…
├── CMake/                   # 빌드 옵션·플랫폼 설정
├── doc/, scripts/
└── Analysis/                # 로컬 학습·분석 문서
```

---

## 5. 아키텍처

```
Application (Tools / Examples / Wrappers)
        ↓
Public C/C++ API  (include/librealsense2/)
        ↓
Core  (context → device → sensor → stream → frame)
        ↓
Processing  (proc/, pipeline/ sync·filter·align)
        ↓
Platform abstraction  (UVC / HID / USB)
        ↓
OS backends  (Windows WMF/WinUSB, Linux V4L2, macOS/Android RSUSB)
```

### 핵심 객체

- `librealsense::context` — 장치 검색·마스크·변경 콜백 (`src/context.h`)
- `device_interface` / `sensor_interface` / `frame_interface`
- `pipeline::pipeline` — `start` / `wait_for_frames` / `poll_for_frames` (`src/pipeline/pipeline.h`)

### 장치·후처리

| 영역 | 위치 |
|------|------|
| D400 | `src/ds/d400/` |
| D500 | `src/ds/d500/` |
| Advanced Mode | `src/ds/advanced_mode/` |
| Align / filters / pointcloud | `src/proc/` (+ `sse/`, `neon/`, `cuda/`) |

### 스레딩·메모리

- context/device/sensor: thread-safe
- 프레임 콜백은 내부 스레드 → 블로킹 금지
- RAII + frame pool + 참조 카운트

---

## 6. 공개 API

| | C | C++ |
|---|---|---|
| 진입점 | `rs.h` | `rs.hpp` |
| 오류 | `rs2_error*` | `rs2::error` 예외 |
| 버전 | `RS2_API_*` = **2.58.2** | PATCH만 다르면 인터페이스 호환 |

세부: `h/rs_context.h`, `rs_device.h`, `rs_sensor.h`, `rs_frame.h`, `rs_pipeline.h`, `rs_processing.h` 등.

---

## 7. 빌드 (CMake)

- 최소 CMake 3.10 (DDS 시 3.16.3)
- 타깃: `realsense2` (+ 선택 `realsense2-all`)
- 옵션 정의: `CMake/lrs_options.cmake`

| 플래그 | 기본 | 설명 |
|--------|------|------|
| `BUILD_SHARED_LIBS` | ON | 공유 라이브러리 |
| `BUILD_EXAMPLES` / `BUILD_GRAPHICAL_EXAMPLES` | ON | 예제·Viewer |
| `BUILD_TOOLS` | ON | 유틸리티 |
| `BUILD_PYTHON_BINDINGS` | OFF | pyrealsense2 |
| `BUILD_UNIT_TESTS` | OFF | 단위 테스트 |
| `FORCE_RSUSB_BACKEND` | OFF | Win7/macOS/Android |
| `BUILD_WITH_DDS` / `BUILD_WITH_CUDA` | OFF | 선택 기능 |
| `BUILD_ROSBAG2` | ON | ROS2 bag |

Windows 요약:

```powershell
mkdir build; cd build
cmake .. -DCMAKE_BUILD_TYPE=Release
cmake --build . --config Release
```

가이드: `doc/installation_windows.md`, `.github/skills/build.md`

| OS | 기본 백엔드 |
|----|------------|
| Windows 10/11 | WMF (`src/mf/`) |
| Linux | V4L2 + libusb |
| macOS / Android | RS USB |

---

## 8. 예제·도구·래퍼

### examples/ (난이도 순)

입문: `hello-realsense`, `capture`, `pointcloud`, `save-to-disk`  
중급: `align`, `post-processing`, `record-playback`, `motion`, `measure`  
고급: `software-device`, `gl`, `align-gl`, `sensor-control`, `enhanced-depth-range`

로컬 분류 문서: `Analysis/예제-실행파일-난이도-기능별-분류.md`, `3.1`~`3.3` 핵심함수 노트.

### tools/

`realsense-viewer`, `depth-quality`, `enumerate-devices`, `fw-updater`/`fw-logger`, `terminal`, `recorder`/`convert`, `dds-sniffer` 등.

### wrappers/

Python(pybind11), C#, Unity, OpenCV, PCL, OpenVINO, Android, Matlab, Rest API, Open3D, TensorFlow 등.

---

## 9. 테스트

- `unit-tests/run-unit-tests.py`
- 빌드: `-DBUILD_UNIT_TESTS=ON -DBUILD_PYTHON_BINDINGS=ON`
- live 하드웨어 테스트: `unit-tests/live/`

---

## 10. 코딩 규약 (요약)

프로젝트 가이드: `.github/copilot-instructions.md`

- 네임스페이스: `librealsense`
- 파일: kebab-case / 클래스·함수: snake_case
- C API: `rs2_*` / 인터페이스: `*_interface`
- 코어 C++14, 공개 API C++11
- 새 파일: Apache 2.0 + Copyright 헤더
- Git: PR 대상 `development`, 커밋 한 줄, Co-Authored-By 없음

---

## 11. 데이터 흐름

```
App → pipeline.start()
    → Device/Sensor configure
    → Platform Backend (UVC/HID)
    → raw frames
    → Processing blocks (optional)
    → wait_for_frames() / callback
```

---

## 12. 이 워크스페이스에서의 추가 작업 흔적

`Analysis/`에 D415 Windows 빌드·실행, USB 복구, 캘리브레이션 항목, rs-kinfu, fw-update, enumerate-devices 등 실무 노트가 이미 축적되어 있음. 포크에 USB Root Hub 소프트 리셋·D415 진단 스크립트 커밋이 포함됨.

---

## 13. 학습 추천 경로

1. `examples/hello-realsense`
2. `include/librealsense2/hpp/rs_pipeline.hpp`
3. `src/context.cpp` → `device.cpp` → `sensor.cpp`
4. `src/ds/d400/` (사용 카메라 계열)
5. `src/proc/align.cpp`
6. `.github/copilot-instructions.md` + `.github/skills/build.md`

---

## 14. 요약

| 관점 | 평가 |
|------|------|
| 역할 | RealSense HW ↔ OS ↔ 앱을 잇는 미들웨어 SDK |
| 규모 | 대형 (~20만 LOC, third-party 제외) |
| 구조 | API → Core → Proc → Platform 레이어 분리 명확 |
| 확장 | `ds/d400`·`d500` + feature 패턴 |
| 성능 | SSE/AVX, NEON, CUDA 경로 |
| 생태계 | Python/C#/Unity/OpenCV 등 래퍼 풍부 |
| 로컬 | v2.58.2, fork `artzy`, Analysis·USB/D415 문서화 진행 중 |

앱 개발: Pipeline/Processing API. 장치·드라이버: `src/ds/`, `src/platform/`, OS 백엔드.
