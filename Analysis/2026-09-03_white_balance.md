# librealsense White Balance

날짜: 2026-09-03

librealsense에는 **소프트웨어 AWB 후처리가 없다.** White balance는 RGB(또는 일부 IR 컬러) 센서의 **UVC/XU 카메라 컨트롤**이다. 단위는 **Kelvin**. 프리셋·목 기본값은 **AWB ON, 4600K**, 일반 범위는 **2800–6500, step 10**.

## 1. 공개 API

### 옵션 (`include/librealsense2/h/rs_option.h`)

| enum | 의미 |
|------|------|
| `RS2_OPTION_WHITE_BALANCE` | 컬러 이미지 WB. **값을 넣으면 AWB가 꺼진다.** |
| `RS2_OPTION_ENABLE_AUTO_WHITE_BALANCE` | AWB on/off |

Python: `rs.option.white_balance`, `rs.option.enable_auto_white_balance`

### 프레임 메타데이터 (`include/librealsense2/h/rs_frame.h`)

| enum | 의미 |
|------|------|
| `RS2_FRAME_METADATA_WHITE_BALANCE` | 적용된 색온도 (Kelvin). `md_capture_stats.white_balance` |
| `RS2_FRAME_METADATA_AUTO_WHITE_BALANCE_TEMPERATURE` | AWB 모드. **0이면 AWB off** (`md_rgb_control.awb_temp`) |
| `RS2_FRAME_METADATA_MANUAL_WHITE_BALANCE` | D400: 수동 WB. **D585S: 현재 WB**(자동값 포함). Viewer는 이 이름을 `"White Balance"`로 바꾼다. |

옵션↔메타데이터 대응 (라이브 테스트):

- `enable_auto_white_balance` ↔ `auto_white_balance_temperature`
- `white_balance` ↔ `manual_white_balance`

설정 후 메타데이터가 따라오기까지 **약 80–120ms**(Windows ~120ms, Linux ~80–90ms). 테스트는 15프레임을 기다린다.

## 2. 컬러 센서 경로 (D400 RGB / D500 RGB)

등록은 `src/ds/ds-color-common.cpp` `register_color_options()`. D400·D500 모두 `ds_color_common`을 쓴다.

```
WHITE_BALANCE              → uvc_pu_option
ENABLE_AUTO_WHITE_BALANCE  → uvc_pu_option
WHITE_BALANCE (재등록)     → auto_disabling_control(WB, AWB)
```

`auto_disabling_control` (`src/option.cpp`): AWB가 1인 동안 `WHITE_BALANCE`를 set하면 **먼저 AWB를 0으로 내린 뒤** Kelvin을 쓴다. 노출/게인과 같은 패턴이다.

실제 하드웨어는 `uvc_pu_option`이 센서 전원 on 상태에서 `set_pu` / `get_pu`로 넘긴다. 범위는 **하드코딩이 아니라** 장치가 알려 주는 UVC PU range다.

### OS 매핑 (색온도 컨트롤, R/B 컴포넌트 아님)

UVC spec에는 Temperature와 Component 두 종류가 있다. librealsense는 **Temperature만** 쓴다.

| 계층 | WB | AWB |
|------|----|-----|
| UVC PU | `UVC_PU_WHITE_BALANCE_TEMPERATURE_CONTROL` (0x0a) | `UVC_PU_WHITE_BALANCE_TEMPERATURE_AUTO_CONTROL` (0x0b) |
| Windows MF | `KSPROPERTY_VIDEOPROCAMP_WHITEBALANCE` + Manual | 같은 property + `VideoProcAmp_Flags_Auto` |
| Linux V4L2 | `V4L2_CID_WHITE_BALANCE_TEMPERATURE` | `V4L2_CID_AUTO_WHITE_BALANCE` |

Windows에서 AWB off 시 현재 값을 유지하지 않고 **PU default를 Manual로 다시 쓴다.** AWB range는 SDK가 `0–1, step 1, default 1`로 고정한다.

MIPI D400은 USB PU 옵션을 등록하지 않고, MIPI RGB 메타데이터만 붙인다 (`d400-color.cpp` `register_metadata_mipi`).

## 3. Depth 센서 AWB (다른 기능)

컬러 PU와 **별개**다. 롤링셔터 비모노크롬 D400이 **왼쪽 IR에서 저품질 컬러**를 낼 때 쓰는 XU다.

- 컨트롤: `DS5_ENABLE_AUTO_WHITE_BALANCE = 0xA` (`src/ds/ds-private.h`)
- 등록: `d400-nonmonochrome.cpp`
- 조건: FW ≥ 5.5.8.0, USB2 아님, PID가 **D405 / D455 / D401_GMSL이 아님**
- `ds5u_device`는 이 옵션을 **unregister**한다.

Advanced Mode JSON 키:

- `controls-depth-white-balance-auto` — depth XU AWB
- `controls-color-white-balance-auto` / `controls-color-white-balance-manual` — RGB PU

프리셋 적용 시 depth AWB는 **color correction 행렬보다 먼저** 넣는다 (`advanced_mode.cpp`). RGB는 **AWB를 먼저** 넣고, AWB가 0일 때만 수동 Kelvin을 넣는다.

## 4. 기본값·범위

| 항목 | 값 | 출처 |
|------|----|------|
| 수동 WB 기본 | 4600 K | Advanced Mode 프리셋, Python mock |
| 수동 범위(일반) | 2800–6500, step 10 | mock `option_range`; 실기는 `get_option_range()` |
| AWB 기본 | 1 (ON) | 프리셋, Windows `get_pu_range` |

온도 예제 README도 RGB AWB temperature는 **기기 열이 아니라 색온도**라고 명시한다.

## 5. 사용 시 주의

1. **실색 고정**: AWB를 먼저 끄고, 그다음 Kelvin을 넣는다. AWB ON에서 `WHITE_BALANCE`만 넣으면 SDK가 AWB를 끈다.
2. **FW 버그 DSO-17221**: 라이브 테스트는 `auto_disabling_control`만 믿지 않고, 수동 WB 전에 AWB를 **명시적으로 OFF**한다. 앱도 같은 순서가 안전하다.
3. **적용 지연**: 옵션 직후 다음 프레임 메타데이터가 바로 안 맞을 수 있다 (~100ms).
4. **D405 등 RGB 없는 SKU**: 컬러 WB 옵션이 없다. 테스트에서 D405/D401/D421 제외.
5. **D585S**: `MANUAL_WHITE_BALANCE` 메타데이터가 수동값이 아니라 **현재 WB**(AWB 포함)다.

### 예시

```cpp
auto color = dev.query_sensors()[/* color index */];
if (color.supports(RS2_OPTION_ENABLE_AUTO_WHITE_BALANCE)
    && color.supports(RS2_OPTION_WHITE_BALANCE))
{
    color.set_option(RS2_OPTION_ENABLE_AUTO_WHITE_BALANCE, 0.f);
    color.set_option(RS2_OPTION_WHITE_BALANCE, 4600.f); // Kelvin
}
```

Python:

```python
color.set_option(rs.option.enable_auto_white_balance, 0)
color.set_option(rs.option.white_balance, 4600)
```

## 6. 관련 파일

| 파일 | 역할 |
|------|------|
| `include/librealsense2/h/rs_option.h` | 옵션 enum |
| `include/librealsense2/h/rs_frame.h` | 메타데이터 enum |
| `src/ds/ds-color-common.cpp` | RGB WB/AWB 등록, 메타데이터 파서 |
| `src/option.cpp` | `auto_disabling_control` |
| `src/platform/uvc-option.cpp` | PU get/set, 설명 문자열 |
| `src/uvc/uvc-device.cpp` | UVC selector 매핑 |
| `src/mf/mf-uvc.cpp` | Windows VideoProcAmp |
| `src/linux/backend-v4l2.cpp` | Linux V4L2 CID |
| `src/ds/d400/d400-nonmonochrome.cpp` | Depth XU AWB |
| `src/ds/advanced_mode/` | 프리셋 JSON·적용 순서 |
| `src/metadata.h` | `md_rgb_control`, `md_capture_stats` |
| `unit-tests/live/options/pytest-rgb-options-metadata-consistency.py` | 옵션↔메타데이터, DSO-17221 |
| `common/device-model.cpp` | Viewer Controls에서 AWB/WB를 컬러 옵션 맨 아래 |
