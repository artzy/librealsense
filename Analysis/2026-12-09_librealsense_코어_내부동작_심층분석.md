# librealsense 코어 내부 동작 심층 분석

> 분석 일자: 2026-12-09
> 대상: `D:\study\librealsense` (SDK **2.58.2**, HEAD `499ef0589`)
> 범위: `src/` 코어 라이브러리의 **실행 흐름**. 장치를 찾고, 장치 객체를 만들고, 스트리밍을 시작한 뒤 프레임이 앱에 닿기까지의 경로를 실제 코드로 따라간다.
> 디렉터리 구성, 빌드 옵션, 래퍼 목록 같은 개요는 [librealsense-프로젝트-분석.md](librealsense-프로젝트-분석.md)에 있다. 이 문서는 그 문서의 "5. 아키텍처"와 "11. 데이터 흐름"을 코드 수준으로 풀어 쓴 것이다.
> 코드 위치는 저장소 루트 기준 `파일:줄`로 적었다.

---

## 0. 한눈에 보기

```
rs2::pipeline p; p.start(cfg);                 ← 앱 (C++ 래퍼, include/librealsense2/hpp)
        │  rs2_pipeline_start(...)               ← C API 경계 (src/rs.cpp, 예외 → rs2_error)
        ▼
pipeline::unsafe_start                          ← src/pipeline/pipeline.cpp:75
   ├─ config::resolve  ──► device_hub ──► context::query_devices
   │                                         └─ backend_device_factory
   │                                              └─ d400_info::pick_d400_devices
   │                                                   └─ d400_info::create_device → rs415_device
   ├─ syncer_process_unit  (스트림 간 짝 맞추기)
   └─ aggregator           (frameset 큐 → wait_for_frames)
        ▲
        │ frame_holder
synthetic_sensor (d400_depth_sensor 등)         ← src/sensor.cpp:600 / 649
   └─ formats_converter (Y8I→Y8 L/R, Z16 그대로 …)
        ▲
raw sensor: uvc_sensor / hid_sensor             ← src/uvc-sensor.cpp:97
   ├─ timestamp reader (메타데이터 → 없으면 시스템 시간)
   └─ frame_source::alloc_frame → frame_archive (프레임 풀)
        ▲
platform::uvc_device  (Windows: wmf_uvc_device) ← src/mf/mf-uvc.cpp
        ▲
OS / USB / 카메라 펌웨어
```

---

## 1. 장치 검색: `context` → `device_factory` → `device_info`

### 1.1 context 만들기

`context`는 생성자가 private이고 `context::make()`로만 만든다 (`src/context.cpp:89`). 생성자는 JSON 설정을 읽어 `device-mask`를 정하고, 그다음 `create_factories()`가 장치 공장(factory)을 등록한다 (`src/context.cpp:68`).

| factory | 조건 | 찾는 장치 |
|---|---|---|
| `backend_device_factory` | `device-mask`에 `SW_ONLY` 비트가 없을 때 | USB/MIPI로 붙은 실제 카메라 |
| `rsdds_device_factory` | `BUILD_WITH_DDS` 빌드일 때 | 이더넷(DDS)으로 붙은 카메라 (D555 등) |

`context::query_devices()`는 등록된 factory마다 `query_devices()`를 불러 결과를 합친다 (`src/context.cpp:125`). 장치가 붙거나 빠지면 factory가 `invoke_devices_changed_callbacks()`를 호출해 앱의 `set_devices_changed_callback`까지 알린다.

### 1.2 backend와 device watcher는 프로세스당 하나

`backend_device_factory.cpp`에는 싱글턴이 둘 있다.

- `backend_singleton` (`src/backend-device-factory.cpp:64`): `platform::create_backend()`를 한 번만 부른다. 이 함수는 빌드 대상 OS에 따라 구현이 하나만 링크된다.
  - Windows 10/11 → `src/mf/mf-backend.cpp:118` (Media Foundation)
  - Linux → `src/linux/backend-v4l2.cpp:3290`
  - `FORCE_RSUSB_BACKEND` → `src/win7/`, `src/libuvc/` (libusb 기반 사용자 공간 UVC)
  - Android → `src/android/`
- `device_watcher_singleton` (`src/backend-device-factory.cpp:88`): OS의 핫플러그 이벤트를 감시한다. 이전 장치 그룹과 새 그룹을 각각 `create_devices_from_group()`으로 변환해 비교하고, 차이를 removed/added로 알린다.

그래서 한 프로세스에서 `rs2::context`를 여러 개 만들어도 USB 감시는 하나만 돈다.

### 1.3 OS 장치 목록 → RealSense 장치로 묶기

OS가 보는 것은 "UVC 장치 여러 개 + USB 장치 + HID 장치"라는 낱개 목록(`backend_device_group`)이다. D415 한 대도 OS에는 깊이 인터페이스(MI_00)와 컬러 인터페이스(MI_03) 같은 여러 UVC 장치로 보인다. 이를 카메라 한 대 단위로 묶는 것이 `create_devices_from_group()`이다 (`src/backend-device-factory.cpp:192`). 제품군 마스크 순서대로 고른다.

1. `D400` → `d400_info::pick_d400_devices`
2. `D500` → `d500_info::pick_d500_devices`
3. 복구(DFU) 모드 장치 → `fw_update_info::pick_recovery_devices` (USB, MIPI 각각)
4. `NON_INTEL` → `platform_camera_info::pick_uvc_devices` (일반 웹캠)

`pick_d400_devices` (`src/ds/d400/d400-factory.cpp:1181`)가 하는 일:

1. VID/PID 표 `ds::rs400_sku_pid`에 있는 UVC 장치만 남긴다.
2. USB 경로에서 뽑은 `unique_id`로 같은 물리 장치의 인터페이스를 묶고, HID(IMU) 장치도 같은 그룹에 붙인다.
3. **MI_00(깊이 인터페이스)이 없으면 그 그룹은 장치로 만들지 않는다.** 컬러 인터페이스만 잡히는 상황에서 `rs-enumerate-devices`에 장치가 안 보이는 원인이 여기다.
4. HW monitor용 USB 장치를 찾아 붙이고(`d400_try_fetch_usb_device`), `d400_info` 객체를 만든다.

`d400_info`는 아직 "장치 설명서"일 뿐이다. 장치를 열지 않았고 펌웨어와 통신하지도 않았다.

---

## 2. 장치 객체 생성: PID → 클래스, 믹스인 조합

### 2.1 PID로 클래스 고르기

`d400_info::create_device()` (`src/ds/d400/d400-factory.cpp:1094`)는 첫 UVC 장치의 PID로 `switch`한다. 예: `RS415_PID` → `rs415_device`, `RS455_PID` → `rs455_device`.

모르는 PID이거나 생성 중 예외가 나면 기본 동작은 **에러로 실패**다. 설정에 `partial-device-allowed=true`를 주었을 때만 기능이 축소된 `rs400_device`로 대신 만든다 (`:1166`).

### 2.2 기능별 믹스인을 가상 상속으로 조합

제품 클래스는 기능 단위 클래스를 다중 상속해서 만든다 (`src/ds/d400/d400-factory.cpp:225`).

```cpp
class rs415_device : public d400_nonmonochrome,   // RGB 센서가 깊이 모듈 안에 있음 (D415 특성)
                     public d400_active,          // IR 프로젝터 (emitter, laser power)
                     public d400_color,           // 별도 컬러 센서
                     public ds_advanced_mode_base,// Advanced Mode (JSON 프리셋)
                     public firmware_logger_device
```

```
                device / backend_device
                         │ (virtual)
                     d400_device          ← 깊이 센서, HW monitor, 캘리브 테이블, 펌웨어 업데이트
        ┌────────────┼──────────────┬──────────────┐ (모두 virtual 상속)
d400_nonmonochrome  d400_active  d400_color   d400_motion(IMU, D435i/D455)
```

`d400_active`, `d400_color`, `d400_nonmonochrome`은 모두 `public virtual d400_device`다 (`d400-active.h:12`, `d400-color.h:18`, `d400-nonmonochrome.h:10`). 가상 상속이므로 `d400_device`는 한 번만 존재하고, 생성자 초기화 목록에서 가장 아래 클래스(`rs415_device`)가 `device`, `backend_device`, `d400_device`를 직접 초기화한다. 새 제품을 추가하는 일은 대부분 "어떤 믹스인을 조합하느냐"와 PID 표 수정이다.

### 2.3 `d400_device` 초기화에서 일어나는 일

`src/ds/d400/d400-device.cpp`의 주요 지점:

| 단계 | 위치 | 내용 |
|---|---|---|
| fourcc → rs2 포맷 표 | `:58-62` | `Y8I`, `Z16` 등 UVC fourcc를 `RS2_FORMAT_*`로 대응 |
| 타임스탬프 리더 체인 | `:503-514` | `ds_timestamp_reader_from_metadata` → 실패 시 `ds_timestamp_reader`(시스템 시간), 바깥을 `global_timestamp_reader`가 감쌈 |
| XU 등록 | `:516` | 깊이 확장 유닛(depth XU)을 전원이 켜질 때마다 초기화 |
| 포맷 변환 블록 등록 | `:524-528`, `:658-678` | Z16·Y8은 그대로 통과(identity), Y8I(좌우 IR 인터리브)는 Y8 두 스트림으로 분리 |
| HW monitor 경로 | `:560-575` | 아래 참고 |
| 옵션 등록 | `:691` 이후 | `uvc_xu_option`으로 프리셋, 레이저 파워, 외부 트리거 등을 XU 제어에 연결 |

**HW monitor 경로**: 펌웨어 명령(GVD, 캘리브 테이블 읽기, 펌웨어 로그 등)을 보내는 통로는 두 가지다.

- XU 경유 (`command_transfer_over_xu`): USB 장치를 따로 못 찾았거나 `hw_mon_over_xu`일 때. Windows에서 흔한 경로다.
- 별도 USB 인터페이스 (`create_usb_device`, Windows에선 WinUSB).

어느 쪽이든 `locked_transfer`로 감싸서 명령이 동시에 섞이지 않게 한다 (`src/hw-monitor.h:51`).

---

## 3. 센서 계층: raw 센서와 synthetic 센서

앱이 받는 `rs2::sensor`는 대부분 `synthetic_sensor`다. 실제 하드웨어와 통신하는 raw 센서를 감싼 껍데기다.

```
synthetic_sensor  ("Stereo Module", "RGB Camera")   src/sensor.h:215
  ├─ _raw_sensor : uvc_sensor / hid_sensor         src/uvc-sensor.h:13, src/hid-sensor.h:35
  └─ _formats_converter                            src/proc/formats-converter.cpp
       └─ 등록된 processing_block_factory 목록 (from 포맷 → to 포맷)
```

- **프로파일 노출**: 앱에 보이는 스트림 프로파일은 raw 프로파일에 변환 규칙을 적용해 만든 것이다. 예를 들어 하드웨어가 내보내는 것은 `Y8I` 하나지만 앱에는 `Infrared 1 / Y8`, `Infrared 2 / Y8`이 보인다.
- **`open()`** (`src/sensor.cpp:600`): `_formats_converter.prepare_to_convert(requests)`가 요청을 만족하는 raw 프로파일과 필요한 변환 블록을 고른다. 그다음 raw 센서를 그 raw 프로파일로 연다. 실패하면 "Failed to resolve the request … Into: …" 형태의 메시지로 다시 던진다.
- **`start()`** (`src/sensor.cpp:649`): raw 센서 콜백에서 `_formats_converter.convert_frame(f)`를 부르고, 변환 결과를 사용자 콜백으로 넘긴다.

옵션도 이 계층에서 연결된다. `uvc_xu_option`은 `get/set`을 XU 컨트롤 읽기/쓰기로 바꾸고, `register_pu`는 표준 UVC Processing Unit 컨트롤(노출, 게인, 화이트 밸런스 등)을 연결한다.

---

## 4. 스트리밍과 프레임 수명

### 4.1 OS 버퍼 → `frame` 객체

`uvc_sensor::open()` (`src/uvc-sensor.cpp:97`)은 프로파일마다 `_device->probe_and_commit(profile, callback)`을 부른다. 백엔드가 프레임을 받을 때마다 이 람다가 백엔드 스레드에서 실행된다.

1. 스트리밍 중이 아니면 경고만 남기고 버린다 (`:130`).
2. `generate_frame_from_data`가 메타데이터를 붙이고 타임스탬프 리더로 timestamp와 domain을 정한다.
3. 프레임 번호가 이전 이하이면 "Frame counter reset"을 기록한다 (`:176`).
4. 예상 크기를 `width × height × bpp`로 계산한다. MJPEG는 받은 크기 그대로 쓰고, MIPI 64바이트 정렬과 Y12I 24/32bpp 차이는 보정한다.
5. `_source.alloc_frame(...)`으로 프레임 풀에서 버퍼를 얻는다 (`:199`).
6. 백엔드 버퍼를 `memcpy`로 복사하고 `video->assign(width, height, stride, bpp)`로 영상 정보를 채운다.
7. 콜백 체인(→ formats_converter → 사용자/파이프라인)으로 넘긴다.

**타임스탬프 주의점**: `ds_timestamp_reader_from_metadata::get_frame_timestamp` (`src/ds/ds-timestamp.cpp:44`)는 UVC 메타데이터가 있으면 펌웨어 하드웨어 타임스탬프(µs → ms)를 쓰고, 없으면 "UVC metadata payloads not available" 로그를 한 번 남기고 시스템 시간으로 대체한다. Windows에서 메타데이터를 받으려면 `scripts/realsense_metadata_win10.ps1`로 레지스트리를 등록해야 한다. 등록하지 않으면 timestamp domain이 `SYSTEM_TIME`이 되고, 프레임 메타데이터(실제 노출값 등)도 대부분 비어 있다.

### 4.2 프레임 풀: `frame_source`와 `frame_archive`

- `frame_source` (`src/source.h:23`)는 프레임 종류(video/depth/motion/points…)마다 `frame_archive<T>`를 하나씩 갖는다.
- `frame_archive::alloc_frame` (`src/frame-archive.h:34`)는 먼저 **freelist**에서 같은 크기 버퍼를 재사용하고, freelist에 1초 넘게 머문 버퍼는 버린다.
- `publish_frame` (`:113`)은 **동시에 앱 쪽에 나가 있는 프레임 수**를 센다. 한도(`max_publish_list_size`, 기본 16, `RS2_OPTION_FRAMES_QUEUE_SIZE`로 0~32 조절, `src/source.cpp:48`, `src/sensor.cpp:77`)에 닿으면 `"User didn't release frame resource."`를 남기고 **새 프레임을 버린다**.

### 4.3 참조 카운트와 반납

```
rs2::frame (C++ 래퍼, 복사 시 rs2_frame_add_ref / 소멸 시 rs2_release_frame)
   └─ librealsense::frame::ref_count (atomic)
         ref_count 1 → 0 이 되는 순간 (src/frame.cpp:85)
            ├─ on_release()            ← 백엔드 버퍼 반납 등 continuation
            └─ owner->unpublish_frame  ← freelist로 되돌림 (src/frame-archive.h:86)
```

`frame::keep()` (`src/frame.cpp:95`)은 그 프레임을 발행 카운트에서 빼서 오래 들고 있어도 한도를 잡아먹지 않게 한다. 녹화·버퍼링 예제에서 `frame.keep()`을 부르는 이유다.

**실무 시사점**: 콜백이나 `wait_for_frames` 결과를 벡터 등에 16개 넘게 쌓아 두고 `keep()`하지 않으면 그 센서의 새 프레임이 조용히 버려진다. 화면이 멈추거나 프레임 드롭처럼 보이는데 USB 문제가 아닌 경우, 먼저 이 부분을 의심한다.

---

## 5. pipeline: 설정 해석, 동기화, 큐

### 5.1 `start()`

`pipeline::unsafe_start` (`src/pipeline/pipeline.cpp:75`):

1. 이전에 해석한 프로파일이 캐시에 있으면 그대로 쓴다.
2. 없으면 `config::resolve(pipe, 5초)`를 **최대 3번** 시도한다. resolve는 `device_hub`에서 장치를 기다리고, 요청 스트림(해상도·포맷·FPS, 미지정 값은 기본값)을 실제 센서 프로파일로 확정한다 (`src/pipeline/config.cpp:188`).
3. 스트림이 하나도 없으면 "No streams are selected!".
4. `on_start()`가 `syncer_process_unit`과 `aggregator`를 새로 만든다 (`:219-220`).
5. 콜백을 연결한다 (`get_callback`, `:228`). 동기화 대상 스트림은 syncer로, 나머지(IMU 등)는 aggregator로 바로 보낸다. syncer 출력도 aggregator로 간다.
6. 재생(playback) 장치면 파일 끝(STOPPED)에서 반복 재생하도록 구독한다 (`:111`).

### 5.2 syncer: 서로 다른 센서의 프레임 짝 맞추기

`matcher_factory` (`src/core/matcher-factory.cpp`)가 스트림 조합에 맞는 matcher 트리를 만든다.

- **같은 센서 안의 스트림**(Depth + IR1 + IR2): 하드웨어가 같은 순간에 만들었으므로 **프레임 번호**로 묶는다 (`frame_number_composite_matcher`, `create_DLR_matcher`, `create_DI_matcher`).
- **다른 센서 간**(깊이 묶음 + Color): **타임스탬프**로 묶는다 (`timestamp_composite_matcher`). 같다고 보는 기준은 `|a − b| < (1000 / 낮은 쪽 fps) / 2`, 즉 프레임 간격의 절반이다 (`src/sync.cpp:735`).
- 한 스트림이 늦으면 `skip_missing_stream` (`src/sync.cpp:632`)이 다음 예상 시각을 보고 기다릴지, 빠진 채로 내보낼지 정한다.

Depth 30fps + Color 15fps처럼 FPS가 다르면 frameset에 Color가 빠진 채 나오기도 한다. 위 기준에 따른 정상 동작이다.

### 5.3 aggregator와 `wait_for_frames`

aggregator는 frameset을 큐에 넣고, `wait_for_frames`는 큐에서 꺼낸다 (`src/pipeline/pipeline.cpp:248`).

- `start(callback)`처럼 콜백을 준 경우 `wait_for_frames`/`poll_for_frames`를 부르면 예외가 난다. 둘 중 하나만 쓴다.
- 시간 안에 못 받으면 `device_hub::is_connected()`로 장치가 살아 있는지 본다. 끊겼으면 **stop → 같은 config로 start**를 한 번 시도한다. 그래도 실패하면 "Device disconnected. Failed to reconnect", 장치는 붙어 있는데 프레임만 안 오면 **"Frame didn't arrive within N"** 예외를 던진다.

"Frame didn't arrive within N"은 장치 목록에는 있는데 백엔드가 프레임을 못 받는 상태라는 뜻이다. USB 쪽 진단과 복구는 [USB-드라이버-문제-복구-기능-조사.md](USB-드라이버-문제-복구-기능-조사.md)를 참고한다.

---

## 6. 후처리 블록 구조

### 6.1 클래스 골격

`src/proc/synthetic-stream.h`:

```
processing_block                 (frame_source를 가짐, invoke() → 결과를 output callback으로)
 └─ generic_processing_block     invoke()가 frameset을 풀어서 프레임마다
       ├─ should_process(f)      처리 대상인지 판단
       ├─ process_frame(src, f)  실제 처리 (새 프레임은 src.allocate_*로 풀에서 할당)
       └─ prepare_output(...)    결과를 다시 frameset으로 묶음
     └─ stream_filter_processing_block  스트림/포맷 필터 옵션을 가진 변형 (대부분의 필터)
```

후처리 결과 프레임도 센서 프레임과 같은 `frame_source`/`frame_archive` 풀에서 나온다. 4.2의 "16개 한도"는 후처리 블록 출력에도 적용된다.

### 6.2 깊이 센서 권장 필터 순서

`get_recommended_processing_blocks()`가 돌려주는 목록이 곧 Viewer의 기본 후처리 체인이다 (`src/sensor.cpp:258`, `src/ds/ds-device-common.cpp:349`).

```
decimation → hdr_merge → sequence_id_filter → threshold
          → disparity(깊이→시차) → spatial → temporal → hole_filling → disparity(시차→깊이)
```

spatial과 temporal을 시차(disparity) 영역에서 적용하는 이유는, 스테레오 오차가 시차 공간에서 거리와 무관하게 비교적 고르기 때문이다. 직접 체인을 짤 때도 이 순서를 따르는 것이 안전하다.

### 6.3 가속 경로

`align`과 `pointcloud`는 구현이 여러 벌이다. 빌드 대상에 따라 하나가 선택된다.

| 경로 | 위치 | 조건 |
|---|---|---|
| SSE | `src/proc/sse/` | x86 기본 |
| NEON | `src/proc/neon/` | ARM (Jetson, RPi) |
| CUDA | `src/proc/cuda/` | `BUILD_WITH_CUDA=ON` |
| GLSL | `src/gl/` | `BUILD_GLSL_EXTENSIONS` (`rs2::gl::align` 등 별도 클래스) |

`align::process_frame` (`src/proc/align.cpp:281`)은 "depth → color"면 깊이를 컬러 시점으로 재투영하고, 반대면 컬러를 깊이 시점으로 옮긴다 (`align_frames`, `:264`).

---

## 7. C API 경계와 C++ 래퍼

### 7.1 `src/rs.cpp`: 예외를 오류 객체로

모든 `rs2_*` 함수는 같은 매크로 틀을 쓴다 (`src/api.h:397-416`).

```cpp
rs2_frame* rs2_pipeline_wait_for_frames(rs2_pipeline* pipe, unsigned int timeout_ms, rs2_error** error)
BEGIN_API_CALL
{
    VALIDATE_NOT_NULL(pipe);
    auto f = pipe->pipeline->wait_for_frames(timeout_ms);
    ...
}
HANDLE_EXCEPTIONS_AND_RETURN(nullptr, pipe)
```

`BEGIN_API_CALL`은 함수 본문을 람다로 감싸고 API 호출 로그(`api_logger`)를 남긴다. `HANDLE_EXCEPTIONS_AND_RETURN`은 C++ 예외를 잡아 `rs2_error`로 바꾸고 지정한 값을 반환한다. 그래서 C 사용자는 `error` 포인터를 확인하고, C++ 래퍼는 그 `rs2_error`를 다시 `rs2::error` 계열 예외로 던진다.

DLL 경계를 C 함수로만 넘으므로 앱과 SDK의 컴파일러·런타임이 달라도 동작한다. C++ 래퍼(`include/librealsense2/hpp/`)는 헤더 전용이다.

### 7.2 `rs2::frame`의 RAII

`rs2::frame` (`include/librealsense2/hpp/rs_frame.hpp:369`)은 `rs2_frame*` 하나를 들고, 복사 시 `rs2_frame_add_ref`, 소멸 시 `rs2_release_frame`을 부른다. 4.3의 참조 카운트가 C++ 객체 수명과 그대로 연결된다.

### 7.3 확장(extension) 판별

`frame.as<rs2::depth_frame>()`, `sensor.is<rs2::depth_sensor>()`는 C API의 `rs2_is_frame_extendable_to` / `rs2_is_sensor_extendable_to`를 부른다. 내부에서는 `rs2_extension` 값마다 `switch`로 해당 C++ 인터페이스를 정하고 `VALIDATE_INTERFACE_NO_THROW`(결국 `dynamic_cast`)로 판정한다 (`src/rs.cpp:2018`). enum과 C++ 타입의 대응은 `MAP_EXTENSION` 매크로로 선언한다 (`src/core/extension.h:10`). 위의 다중 상속 구조 덕분에 장치 객체 하나가 `depth_sensor`, `advanced_mode`, `updatable` 등 여러 인터페이스로 동시에 보인다.

---

## 8. Windows 백엔드 (Media Foundation)

이 워크스페이스는 Windows에서 D415를 쓰므로 이 경로가 실제로 동작한다.

| 역할 | 구현 | 비고 |
|---|---|---|
| UVC 영상 | `wmf_uvc_device` (`src/mf/mf-uvc.h:63`) | `IMFSourceReader` 비동기 모드. `source_reader_callback::OnReadSample` (`mf-uvc.cpp:172`)에서 프레임을 받고 바로 다음 `ReadSample`을 건다 |
| XU 제어 (옵션, HW monitor) | `set_xu` / `get_xu` (`mf-uvc.cpp:287`, `:309`) | `IKsControl::KsProperty`, `KSPROPERTY_TYPE_TOPOLOGY` |
| 표준 PU 컨트롤 | 같은 파일 | `IAMVideoProcAmp`, `IAMCameraControl` |
| IMU (HID) | `src/mf/mf-hid.cpp` | Windows Sensor API (`ISensorEvents` 콜백) |
| USB 직접 통신 | `src/winusb/` | HW monitor 전용 인터페이스, 펌웨어 업데이트(DFU) |
| 장치 감시 | `mf-backend.cpp` | 장치 도착/제거 알림 |

`FORCE_RSUSB_BACKEND=ON`으로 빌드하면 WMF 대신 libusb 기반 사용자 공간 UVC 드라이버(`src/libusb/`, `src/uvc/`)를 쓴다. Win7처럼 WMF 경로를 쓸 수 없는 환경을 위한 대안이다. 이 경우 장치에 WinUSB 계열 드라이버가 잡혀 있어야 하므로, 기본 Windows 카메라 드라이버 경로와는 설정이 다르다.

---

## 9. 녹화·재생과 소프트웨어 장치

- **녹화**: `record_device` (`src/media/record/record_device.h:18`)가 실제 장치를 감싸는 데코레이터다. 센서 콜백과 옵션 변경을 가로채 ROS bag(`src/media/ros/`) 또는 ROS2 db3(`src/media/ros2/`)로 쓴다.
- **재생**: `playback_device` (`src/media/playback/playback_device.h:20`)는 파일을 읽어 `device_interface`를 구현한다. pipeline 입장에서는 실제 장치와 똑같다. 5.1의 반복 재생 처리가 이 장치를 대상으로 한다.
- **소프트웨어 장치**: `software_device` (`src/software-device.cpp`)는 앱이 직접 프레임을 넣는 가상 장치다. 다른 카메라나 합성 데이터를 SDK의 sync/align/후처리에 태울 때 쓴다.

---

## 10. 스레드 모델 요약

| 스레드 | 실행되는 코드 | 주의 |
|---|---|---|
| 백엔드 스레드 (WMF 콜백 / V4L2 폴링) | `uvc_sensor` 람다 → formats_converter → 사용자 센서 콜백 또는 syncer | 콜백에서 오래 막으면 해당 센서 프레임이 밀린다 |
| syncer 내부 | matcher 트리 → aggregator 큐 | 콜백 모드면 여기서 사용자 콜백 호출 |
| 앱 스레드 | `wait_for_frames` (큐에서 꺼내기만 함) | 후처리를 여기서 하면 백엔드를 막지 않는다 |
| pipeline `_dispatcher` | 재생 반복, 재시작 같은 비동기 작업 | |
| device watcher | 핫플러그 감지 → devices_changed 콜백 | |
| HW monitor 호출자 | 옵션 get/set, 캘리브 읽기 | `locked_transfer`로 직렬화되므로 동시 호출 시 대기 |

---

## 11. 증상별 코드 위치

| 증상·로그 | 원인이 있는 코드 | 메모 |
|---|---|---|
| 장치가 목록에 안 보임 | `pick_d400_devices`의 MI_00 조건, PID 표 | 깊이 인터페이스가 OS에 잡히는지 장치 관리자에서 확인 |
| "Unsupported RS400 model! 0x…" | `d400_info::create_device` | `partial-device-allowed`로 축소 모드 가능 |
| "Failed to resolve the request" | `synthetic_sensor::open` → formats_converter | 요청한 해상도·FPS 조합이 그 USB 속도(2.x/3.x)에서 없음 |
| "Frame didn't arrive within N" | `pipeline::wait_for_frames` | 장치는 연결됨, 백엔드가 프레임을 못 받음. USB 복구 문서 참고 |
| "User didn't release frame resource." (DEBUG 로그) | `frame_archive::publish_frame` | 프레임 16개 이상 보유, `keep()` 또는 큐 크기 조정 |
| "UVC metadata payloads not available" | `ds_timestamp_reader_from_metadata` | Windows: `realsense_metadata_win10.ps1` 실행 |
| "Frame counter reset" | `uvc_sensor::open` 람다 | 스트림 재시작이나 펌웨어 리셋 직후 정상 |
| frameset에 Color가 가끔 빠짐 | `timestamp_composite_matcher` | FPS 불일치 또는 타임스탬프 차이가 반 프레임 이상 |

---

## 12. 코드 읽기 순서 (이 문서 기준)

1. `src/context.cpp:54-135`: context와 factory
2. `src/backend-device-factory.cpp:64-232`: backend 싱글턴, 장치 그룹 → device_info
3. `src/ds/d400/d400-factory.cpp:1094-1240`, `:225`: PID 분기, `rs415_device` 조합
4. `src/ds/d400/d400-device.cpp:490-580`: 깊이 센서 생성, 타임스탬프 리더, HW monitor
5. `src/sensor.cpp:600-690`: synthetic_sensor open/start
6. `src/uvc-sensor.cpp:97-260`: 프레임 수신 람다
7. `src/source.cpp`, `src/frame-archive.h`, `src/frame.cpp:85-105`: 프레임 풀과 수명
8. `src/pipeline/pipeline.cpp:39-340`, `src/pipeline/config.cpp:141-230`: pipeline
9. `src/core/matcher-factory.cpp`, `src/sync.cpp:560-750`: 동기화
10. `src/proc/synthetic-stream.h`, `src/proc/align.cpp`: 후처리
11. `src/api.h:397-430`, `src/rs.cpp`: C API 경계
12. `src/mf/mf-uvc.cpp`: Windows 백엔드
