# D415에서 WHITE_BALANCE와 depth의 관계

날짜: 2026-09-03

**한 줄:** D415 RGB 카메라의 `WHITE_BALANCE`(Kelvin)는 **깊이 Z를 바꾸지 않는다.** D415가 특이한 점은 좌·우 스테레오 이미저 자체가 **컬러(Bayer) 센서**라서, 스테레오 모듈의 `ENABLE_AUTO_WHITE_BALANCE`와 Advanced Mode `STColorCorrection`이 **깊이 파이프라인과 같은 센서**를 쓴다는 것이다.

이름이 같아서 한 컨트롤처럼 보이지만, D415에는 **서로 다른 두 경로**가 있다.

```
                    ┌─ RGB OV2740 + IR-cut + ISP (Realtek)
                    │    WHITE_BALANCE / AWB  (Kelvin 2800–6500)
                    │    → Color 스트림만. 깊이 Z와 무관
D415 ───────────────┤
                    │
                    └─ Left/Right OV2740 (IR-cut 없음, Bayer 컬러)
                         ENABLE_AUTO_WHITE_BALANCE (on/off만)
                         STColorCorrection (12계수)
                         R/G/B SAD·RAU 임계값
                         → D4 VPU 스테레오 매칭 → Depth (Z16)
                         → Left IR을 RGB로도 내보냄 (깊이 뷰포트와 픽셀 일치)
```

---

## 1. D415 하드웨어가 이 관계를 만든다

D415 클래스 계층은 `rs415_device` = `d400_nonmonochrome` + `d400_color` + `d400_active`이다. PID `0x0AD3`. [^code-factory]

Intel 튜닝 가이드와 데이터시트:

| | 좌·우 스테레오 (깊이) | 3번째 RGB |
|--|--|--|
| 센서 | OV2740 × 2, rolling shutter, 2MP | OV2740 × 1 |
| 필터 | **없음** (가시광 + IR 통과) | **IR-cut** |
| ISP | D4 VPU 안에서 처리 | 별도 ISP (RTS5845) |
| 역할 | 스테레오 매칭 + Left 컬러 | “깊이와 독립된 좋은 색” |

근거:

- “The D415 uses **color sensors for depth**, whereas the D435 use **monochrome** sensors.” [^tuning]
- D415 좌/우 이미저 Filter Type = **None**. RGB 센서만 IR Cut. [^datasheet]
- D435 스테레오는 OV9282 모노크롬. D415는 “2MP **color stereo**”. [^bkm-pdf]
- D4 VPU는 프로젝터 없이도 수동 장면에서 깊이를 뽑고, **“benefits from using Red, Green, Blue images.”** [^tuning]
- RGB는 “processed through an ISP to give **good color independent of the depth**.” [^tuning]

스테레오에 IR-cut이 없는 이유: 850nm 프로젝터 점을 봐야 하기 때문이다. 대신 실외에서 Left 컬러는 색이 바랜다. IR-cut을 스테레오 앞에 붙이면 Left 텍스처가 좋아지고, 대비가 올라가 **깊이 해상도가 조금 나아질 수 있다**는 보고가 있다(프로젝터 SNR는 떨어짐). [^optical-filters]

D435에는 이 문서의 “스테레오 AWB”가 없다. 모노크롬 스테레오라 `d400_nonmonochrome`이 아니다.

---

## 2. 두 개의 WHITE_BALANCE (이름이 같음)

### 2.1 RGB 카메라 — Kelvin WB (깊이 Z와 무관)

| API | 센서 | 의미 |
|-----|------|------|
| `RS2_OPTION_WHITE_BALANCE` | RGB | 색온도 Kelvin. 값을 넣으면 AWB off |
| `RS2_OPTION_ENABLE_AUTO_WHITE_BALANCE` | RGB | AWB on/off |

등록: `ds_color_common::register_color_options()` → UVC PU Temperature. [^code-color]

범위(일반): 2800–6500, step 10, default 4600. AWB default ON. SDK 엔지니어가 “**white-balance is RGB-only**”라고 한 것이 이 컨트롤이다. [^gh-1934]

Intel도 RGB ROI는 “does **not** impact the depth quality, it does impact the color image quality”라고 분리한다. [^tuning]

**깊이 기하(Z16, 포인트 좌표)에는 영향 없음.** 영향이 있다면:

- `align`해서 RGB로 칠한 포인트클라우드의 **색**만 바뀐다.
- 텍스처를 Left IR RGB로 쓰면 RGB WB는 아예 안 탄다.

### 2.2 스테레오 모듈 — AWB 토글만 (D415 전용 경로)

D415 Stereo Module에는 **Kelvin 슬라이더가 없고** `ENABLE_AUTO_WHITE_BALANCE`만 있다. Viewer/enumerate에서 Stereo Module 옵션으로 보인다. [^gh-3299]

등록: `d400_nonmonochrome.cpp` → depth XU `DS5_ENABLE_AUTO_WHITE_BALANCE = 0xA`. FW ≥ 5.5.8.0, USB2 아님, D405/D455/D401_GMSL 제외. [^code-nonmono]

JSON 키: `controls-depth-white-balance-auto`  
RGB 쪽은 `controls-color-white-balance-auto` / `controls-color-white-balance-manual`. [^code-json]

기본 프리셋은 `depth_auto_white_balance = 1`. [^code-preset]

D415는 Left 이미저에서 **깊이 뷰포트와 같은** 저품질 컬러를 낼 수 있다 (`BGR8`/`UYVY` → IR 스트림). 주석: “RS400 rolling-shutter SKUs allow to get low-quality color image from the **same viewport as the depth**.” [^code-nonmono]

---

## 3. 스테레오 컬러가 깊이에 들어가는 지점

D4 깊이 알고리즘은 Advanced Mode에 **채널별(R/G/B)** 파라미터가 있다. SDK도 “Depth sensor related even though they have color in the name. **Probably color from left IR imager.**”라고 적는다. [^code-adv]

| 구조체 | 필드 | 의미 |
|--------|------|------|
| `STColorControl` | `disableSADColor`, `disableRAUColor`, … | 컬러 도메인 SAD/RAU on/off |
| `STRauColorThresholdsControl` | `rauDiffThresholdRed/Green/Blue` | 채널별 RAU 임계 |
| `STSloColorThresholdsControl` | `diffThresholdRed/Green/Blue` | 채널별 SLO 임계 |
| `STColorCorrection` | `colorCorrection1`–`12` | 스테레오 RGB 변환 행렬 |

스테레오 매칭은 Left/Right 블록 상관이다. [^stereo-doc] D415 입력이 Bayer RGB이므로 채널 이득(AWB)과 3×4에 가까운 보정 행렬(CC)이 **매칭 점수에 간접적으로** 들어갈 수 있다.

프리셋 적용 순서 (의도적으로 고정):

```
set_depth_auto_white_balance()   // 먼저
set(STColorCorrection)           // 그다음
```

주석: **“Setting auto-white-balance control before colorCorrection parameters.”** [^code-adv]

AWB가 CC 뒤에서 돌면 Remove IR용 행렬을 다시 흔들 수 있어서, AWB를 먼저 고정한 뒤 CC를 얹는다.

Intel은 Advanced Mode 개별 파라미터의 정확한 수식을 공개하지 않는다(“machine learning으로 전역 최적화”, “what each parameter does”를 설명할 계획 없음). [^tuning] 따라서 “AWB on이 Z를 N mm 바꾼다”는 **공개 수치가 없다.** 코드·문서가 보장하는 것은 **같은 스테레오 ISP 파이프라인에 속한다**는 점이다.

---

## 4. Remove IR 프리셋 — 색을 바꿔도 깊이는 유지한다는 Intel 주장

D415만의 특허 기능: 프로젝터를 **끄지 않고** Left 컬러에서 IR 점 패턴을 대충 지운다. 1280×720에서 `STColorCorrection` 12값을 바꾼다. [^tuning] [^code-removeir]

```
{0.520508, 1.99023, 1.50684, -2, -2, -0.0820312,
 1.12305, 1.01367, 1.69824, -2, 0.575195, -0.411133}
```

API: `rs2_set_color_correction()`. [^rs-adv-h]

Intel 문장 그대로:

> “Note that the **laser has not been turned off so the depth is not impacted at all**. However, the **green colors are reduced**.” [^tuning]

즉 CC는 Left 컬러 시각화(트래킹/오도메트리용)를 바꾸고, **Z 자체는 프로젝터를 끈 것과 같지 않다.** 3D 스캔에서 카메라와 같이 움직이는 점 패턴이 시각 오도메트리를 망치지 않게 하려는 용도다. [^tuning]

Visual Preset 이름: `RS2_RS400_VISUAL_PRESET_REMOVE_IR_PATTERN` (D400/D410/D415/D460). [^code-adv]

Remove IR을 켠 뒤 스테레오 AWB를 함부로 토글하면 CC와 싸울 수 있다. 위 적용 순서가 그 이유다.

---

## 5. 정리: 무엇이 깊이를 바꾸고, 무엇이 색만 바꾸나

What changes **depth (Z)** vs what only changes **color**.

| 컨트롤 / Control (API · variables) | 어디에 붙나 / Applied to | Depth Z | 포인트 색 / Point color (RGB texture) | Left IR 컬러 / Left IR color |
|--------|-------------|---------|------------------------|--------------|
| RGB `WHITE_BALANCE` / RGB AWB<br>White Balance / Auto White Balance<br>`RS2_OPTION_WHITE_BALANCE`<br>`RS2_OPTION_ENABLE_AUTO_WHITE_BALANCE`<br>JSON: `controls-color-white-balance-manual`, `controls-color-white-balance-auto`<br>metadata: `RS2_FRAME_METADATA_WHITE_BALANCE`, `…_AUTO_WHITE_BALANCE_TEMPERATURE`, `…_MANUAL_WHITE_BALANCE` | 3번째 카메라 + ISP<br>3rd RGB camera + Image Signal Processor (Realtek RTS5845) | **아니오** / **No** | **예** / **Yes** | 아니오 / No |
| RGB 노출/게인/ROI<br>RGB Exposure / Gain / AE ROI<br>`RS2_OPTION_EXPOSURE`, `RS2_OPTION_GAIN`<br>`RS2_OPTION_ENABLE_AUTO_EXPOSURE`<br>`rs2_set_region_of_interest()` (color AE ROI) | 위와 동일 / same as above | **아니오** / **No** | 예 / Yes | 아니오 / No |
| 스테레오 노출/게인/레이저<br>Stereo Exposure / Gain / Laser (Emitter)<br>`RS2_OPTION_EXPOSURE`, `RS2_OPTION_GAIN`<br>`RS2_OPTION_ENABLE_AUTO_EXPOSURE` (depth/stereo sensor)<br>`RS2_OPTION_LASER_POWER`, `RS2_OPTION_EMITTER_ENABLED`<br>JSON: `controls-autoexposure-manual`, `controls-autoexposure-auto`, `controls-depth-gain`, `controls-laserpower`, `controls-laserstate` | 좌·우 OV2740 + 프로젝터<br>Left/Right imagers + IR projector | **예** / **Yes**<br>(매칭 SNR / matching SNR) | 간접(밝기) / Indirect (brightness) | 예 / Yes |
| 스테레오 `ENABLE_AUTO_WHITE_BALANCE`<br>Stereo Auto White Balance (AWB enable only; no Kelvin slider)<br>`RS2_OPTION_ENABLE_AUTO_WHITE_BALANCE` on **Stereo Module**<br>XU: `DS5_ENABLE_AUTO_WHITE_BALANCE` (`0xA`)<br>JSON: `controls-depth-white-balance-auto`<br>preset: `depth_auto_white_balance` | 좌·우 Bayer<br>Left/Right Bayer color imagers | **가능(간접)** / **Possible (indirect)** | 아니오 / No | **예** / **Yes** |
| `STColorCorrection` (Remove IR)<br>Color Correction matrix / Remove IR Pattern preset<br>`rs2_set_color_correction()` / `STColorCorrection` (`colorCorrection1`–`12`)<br>`RS2_RS400_VISUAL_PRESET_REMOVE_IR_PATTERN`<br>`d415_remove_ir()`; JSON `aux-param-colorcorrection1`–`12` | D4 VPU<br>Depth Vision Processor Unit | Intel: **영향 없음** / **no impact** | 아니오 / No | **예** / **Yes**<br>(녹 감소 / green reduced) |
| `STColorControl` / R·G·B 임계<br>Color-domain stereo controls / per-channel thresholds<br>`STColorControl`: `disableSADColor`, `disableRAUColor`, `disableSLOLeftColor`, `disableSLORightColor`, `disableSADNormalize`<br>`STRauColorThresholdsControl`: `rauDiffThresholdRed/Green/Blue`<br>`STSloColorThresholdsControl`: `diffThresholdRed/Green/Blue` | D4 매칭<br>D4 stereo matching | **예** / **Yes** | 아니오 / No | 간접 / Indirect |

“가능(간접) / Possible (indirect)” = 채널 이득(channel gain)이 SAD/RAU 컬러 경로에 들어가지만, Intel이 깊이 오차 곡선(depth error vs AWB)을 공개하지는 않음.

깊이 품질의 1순위는 여전히 **스테레오 노출 (stereo exposure)** 이다. “Poor exposure is the number one reason for bad performance.” Gain(게인)을 올리면 컬러는 나아 보여도 깊이 노이즈(depth noise)가 는다. [^tuning]

### 표에서 쓰는 약어

| 약어 / 용어 | 영어 | 관련 변수·의미 |
|-------------|------|----------------|
| AWB | Auto White Balance | `RS2_OPTION_ENABLE_AUTO_WHITE_BALANCE` |
| WB / Kelvin | White Balance (color temperature, K) | `RS2_OPTION_WHITE_BALANCE` (2800–6500 K) |
| ISP | Image Signal Processor | RGB 전용 (RTS5845). 깊이 ASIC과 별개 |
| VPU / D4 | Vision Processor Unit | 스테레오 깊이 계산 ASIC |
| SNR | Signal-to-Noise Ratio | 매칭에 쓰는 좌·우 영상의 신호 대 잡음 |
| AE | Auto Exposure | `RS2_OPTION_ENABLE_AUTO_EXPOSURE` |
| ROI | Region of Interest | AE가 평균 밝기를 재는 영역. `rs2_set_region_of_interest` |
| Bayer | Bayer color filter array | D415 좌·우 OV2740이 모노가 아니라 컬러 센서 |
| SAD | Sum of Absolute Differences | 스테레오 블록 매칭 비용. `disableSADColor`, `ignoreSAD` |
| RAU | RAU (D4 color/support stage; SDK 필드명) | `disableRAUColor`, `rauDiffThresholdRed/Green/Blue` |
| SLO | SLO (D4 scan-line optimizer stage) | `disableSLOLeftColor` / `Right`, `diffThresholdRed/Green/Blue` |
| CC | Color Correction | `STColorCorrection` 12계수 |
| Remove IR | Remove IR Pattern | 프로젝터 점을 Left 컬러에서 줄이는 프리셋. 깊이 Z는 유지(Intel) |
| Emitter / Laser | IR projector | `RS2_OPTION_EMITTER_ENABLED`, `RS2_OPTION_LASER_POWER` |
| Z / Depth | Depth along optical axis | `RS2_FORMAT_Z16`, `RS2_STREAM_DEPTH` |
| RGB texture | Color mapped onto the point cloud | `align` 후 `RS2_STREAM_COLOR`로 칠한 포인트 |
| Left IR | Left stereo imager stream | `RS2_STREAM_INFRARED` (D415에서는 RGB로도 가능) |

---

## 6. 앱에서 어떻게 나누면 되나

**컬러 실색 고정 (스캔 텍스처를 RGB로 쓸 때)**  
RGB 센서에서 AWB off → Kelvin 고정. 깊이 센서 옵션이 아니다.

```cpp
auto color = dev.query_sensors()[1]; // D415: 0=Stereo, 1=RGB
color.set_option(RS2_OPTION_ENABLE_AUTO_WHITE_BALANCE, 0.f);
color.set_option(RS2_OPTION_WHITE_BALANCE, 4600.f);
```

**깊이 안정**  
스테레오 노출·레이저·프리셋을 먼저 본다. 스테레오 AWB는 기본 ON(`controls-depth-white-balance-auto`)을 유지하는 것이 프리셋과 맞다. Remove IR을 쓰면 CC 적용 **전에** 스테레오 AWB를 맞춘다(SDK가 이미 그 순서).

**텍스처를 Left IR로 쓸 때**  
RGB WB는 무관. Left 색은 스테레오 AWB + CC + (IR-cut 없음)이 결정한다. 프로젝터 점을 지우려면 RGB WB가 아니라 Remove IR CC다.

D415 기본 프로파일은 Color·Depth 모두 1280×720@30. Remove IR도 이 해상도에서만 문서화되어 있다. [^code-factory] [^tuning]

---

## 7. 레퍼런스

### Intel / RealSense 문서

[^tuning]: Anders Grunnet-Jepsen et al., *Tuning depth cameras for best performance* — D415는 깊이용 **컬러 센서**, RGB는 깊이와 독립, Remove IR은 CC로 점을 지워도 **깊이는 유지**, VPU는 R/G/B를 이점으로 사용, RGB ROI는 깊이에 영향 없음.  
<https://dev.realsenseai.com/docs/tuning-depth-cameras-for-best-performance/>  
동일 내용 PDF: [BKM For Tuning D435 and D415](https://www.realsenseai.com/wp-content/uploads/2020/03/BKM-For-Tuning-D435-and-D415-Cameras-Webinar_Rev3.pdf), [BKMs Tuning D4xx](https://www.realsenseai.com/wp-content/uploads/2019/11/BKMs_Tuning_RealSense_D4xx_Cam.pdf)

[^datasheet]: *Intel RealSense Camera 400 Series Product Family Datasheet* — Table: D415 좌/우 OV2740 Filter **None**, RGB OV2740 Filter **IR Cut**; 깊이 = 좌/우 + 프로젝터, RGB는 별도 ISP.  
<https://www.intelrealsense.com/wp-content/uploads/2024/10/Intel-RealSense-D400-Series-Datasheet-October-2024.pdf>

[^optical-filters]: *Optical Filters for RealSense Depth Cameras D400* — 스테레오에 IR-cut이 없는 이유(프로젝터), 실외 Left 컬러 바램, IR-cut 추가 시 텍스처·깊이 대비.  
<https://realsenseai.com/wp-content/uploads/2025/06/Whitepaper_Optical_Filters_for_Intel_RealSense_D4xx-1.pdf>

[^bkm-pdf]: 위 BKM 슬라이드 — D415 “Rolling shutter, **2MP color stereo**” vs D435 “1MP **monochrome** stereo.”

[^stereo-doc]: librealsense `doc/depth-from-stereo.md` — 깊이는 Left/Right 블록 매칭. 텍스처(자연 + 프로젝터)가 매칭 품질을 좌우.

[^rs-adv-h]: `include/librealsense2/rs_advanced_mode.h` — `rs2_set_color_correction` / `STColorCorrection`.

### GitHub (동작 확인)

[^gh-1934]: [librealsense#1934](https://github.com/IntelRealSense/librealsense/issues/1934) — ev-mp: **WB는 RGB-only**; D435 enumerate 예시는 RGB에 White Balance 2800–6500, Stereo에는 Exposure/AE만.

[^gh-3299]: [librealsense#3299](https://github.com/IntelRealSense/librealsense/issues/3299) — **D415 Stereo Module**에 `Enable Auto White Balance` 0–1이 실제로 나열됨 (Kelvin `White Balance`는 RGB 쪽에만).

[^gh-10143]: [librealsense#10143](https://github.com/IntelRealSense/librealsense/issues/10143) — RGB AWB는 센서 index 1; Color Correction은 D415 IR 점 제거용으로만 주로 언급.

### 코드 (이 워크스페이스)

[^code-factory]: `src/ds/d400/d400-factory.cpp` — `class rs415_device : public d400_nonmonochrome, … public d400_color`.

[^code-nonmono]: `src/ds/d400/d400-nonmonochrome.cpp` — depth `RS2_OPTION_ENABLE_AUTO_WHITE_BALANCE` XU 등록; Left 컬러 = 깊이 뷰포트.

[^code-color]: `src/ds/ds-color-common.cpp` — RGB `WHITE_BALANCE` + AWB, `auto_disabling_control`.

[^code-adv]: `src/ds/advanced_mode/advanced_mode.cpp` — AWB를 CC보다 먼저; “color in the name” = left IR; Remove IR은 D415 PID에 `d415_remove_ir`.

[^code-json]: `src/ds/advanced_mode/json_loader.hpp` — `controls-depth-white-balance-auto` vs `controls-color-white-balance-*`.

[^code-preset]: `src/ds/advanced_mode/presets.cpp` — `depth_auto_white_balance = 1`; `d415_remove_ir()` 12계수.

[^code-removeir]: 동일 파일 `d415_remove_ir()`; `include/librealsense2/h/rs_advanced_mode_command.h` — `STColorCorrection`, `STRauColorThresholdsControl`.
