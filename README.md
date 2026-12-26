# DeArtifact Studio (macOS Native)

**DeArtifact Studio**는 **macOS 14(Sonoma) 이상 전용** 네이티브 앱(SwiftUI + Metal GPU + Accelerate vDSP)으로, AI 생성 이미지(Flux, Midjourney, SDXL, SD 1.5, ComfyUI 업스케일러 등)에 자주 발생하는 **4대 핵심 아티팩트**를 실시간으로 정밀 제거합니다.

---

## Portrait Lens · 인물 사진

프리셋 메뉴에서 **목적별 → Portrait Lens · 인물 사진**을 선택하세요. 피부와 머리카락, 렌즈 시뮬레이션은 독립적으로 켤 수 있습니다. 기존 프리셋은 두 효과를 켜지 않습니다.

- **피부 결**은 원본에 남은 미세 명암을 되살리고 피부색에 가까운 평평한 부분에 불규칙한 모공 질감을 합성합니다. 실제 사라진 모공의 위치를 알 수는 없습니다. 원본 해상도에서 강도와 크기를 확인하세요.
- **머리카락**은 여덟 방향에서 양쪽 가닥의 밝기와 주변 대비를 비교해 수 픽셀의 끊김을 메우고 결을 강조합니다. 긴 빈 곳에 새 헤어스타일을 생성하지 않습니다.
- **감지된 얼굴과 주변만**은 Apple Vision의 얼굴 위치와 인물 마스크를 함께 사용합니다. 별도 모델 파일이나 업로드가 필요 없습니다. 얼굴을 찾지 못하면 인물 단계만 생략합니다. 피부색·조명·얼굴 각도에 따라 적용 범위가 달라지고 모자나 옷 무늬에도 효과가 적용될 수 있습니다. 얼굴이 잘린 사진은 이 옵션을 끄고 확인하세요.
- **렌즈**는 광각·표준·망원에 맞춰 방사 왜곡, 주변부 감광, 채널별 색수차와 주변부 흐림을 조절합니다. 특정 렌즈의 실측 프로필이 아니며 촬영 시점이나 원근감은 바뀌지 않습니다. 왜곡에 따라 가장자리가 잘릴 수 있습니다.

인물과 렌즈 처리는 Natural Photo 다음, 선택적 CoreML 처리 전에 실행됩니다. 미리보기와 원본의 해상도가 다르면 감지 결과와 보정 폭이 달라질 수 있습니다. 인물 사진 통합 테스트는 `HYN_FACE_FIXTURE=/path/to/portrait.png swift test`로 실행합니다.

## Natural Photo · 자연스러운 사진

프리셋에서 Natural Photo를 선택하거나 오른쪽 패널에서 ‘자연스러운 사진’을 켜세요. 기존 프리셋의 기본값은 그대로 유지됩니다. 확대 후 원본과 비교하면서 조절하세요.

- **작은 네모·점 제거**는 2·4·8픽셀 거리에서 주변 색이 비슷하고 중심만 튀는 부분을 완화합니다. 작은 무늬나 주근깨가 흐려지면 강도를 낮추세요.
- **그라데이션 띠 완화**는 하늘처럼 밝기가 조금씩 바뀌는 부분의 단차를 줄입니다.
- **색 얼룩 완화**는 주변의 색차를 이용해 약한 얼룩을 줄입니다.
- **미세 입자 추가**는 기본 0입니다. 매끈한 부분에 질감을 더할 때만 올리세요. 같은 위치에 같은 패턴을 사용합니다.

이 처리는 고주파 보정 이후, 선택적 CoreML 처리 전에 실행됩니다. 손이나 눈의 형태를 다시 생성하는 기능은 없습니다.

## 핵심 아티팩트 제거 파이프라인

외부 모델 다운로드 없이 Apple Silicon(M1/M2/M3/M4) GPU와 Accelerate vDSP에서 즉시 실시간 동작하며, 선택적으로 사용자 CoreML(`.mlpackage`/`.mlmodelc`) 모델도 5단계로 연결할 수 있습니다.

1. **Checkerboard Artifacts 제거 (`FFTCheckerboardProcessor`)**
   - `Accelerate vDSP` 2D Radix-2 FFT로 이미지를 주파수 영역으로 변환(2048px 초과는 50% 오버랩 Hann-window OLA 타일링으로 경계 이음매 없음).
   - 적분 이미지(Integral Image) 기반 O(1) 국소 링 Z-score + 2×/4×/8× 고조파 격자 피크 검출로 업샘플러·전치합성곱(ConvTranspose2d) 체커보드 스파이크만 정밀 포착.
   - 공액 대칭(Hermitian symmetric) 가우시안 노치 마스크로 자연스러운 저주파 디테일은 보존하면서 체커보드 패턴만 제거.
2. **VAE Artifacts 제거 (`MetalArtifactPipeline` — Stage 2)**
   - **8×8 잠재 격자 디블로킹**: `x mod 8`, `y mod 8` 경계의 미세 블록 이음매를 HEVC 스타일 4-tap 적응형 필터로 완화 (크롭된 사진은 X·Y 위치를 자동 추정하며 반복 신호가 약한 축은 수동 설정값 사용. 기존 저장 프리셋은 자동 감지를 직접 켜야 함).
   - **윤곽 색수차·프린징 억제**: 고대비 윤곽선 주변의 보라/초록 VAE 색번짐을 휘도-정렬 주변 색도 합의값으로 중화.
   - **VAE 미세 웜(Squiggle) 정돈**: He Guided Filter로 평탄 영역의 VAE 뭉개짐만 정돈하고 실제 에지는 고정.
3. **AI Grain 제거 (`MetalArtifactPipeline` — Stage 3)**
   - **휘도 가이드 크로마 조인트 바이래터럴(Joint Bilateral)**: 피부·하늘·암부에 생기는 AI 특유의 보라/초록 색 스페클을 에지 번짐 없이 제거.
   - **GPU 3×3 패치 Non-Local Means (7×7 탐색창)**: 암부(Shadow) 노이즈 집중 부스트 + 자연 질감(Texture Retention) 보존으로 밀랍/플라스틱화 방지.
4. **High-Frequency Artifacts & Ringing 제거 (`MetalArtifactPipeline` — Stage 4)**
   - **구조 텐서(Structure Tensor) 방향성 코히어런스**: 머리카락·속눈썹·텍스트처럼 방향성이 뚜렷한 실제 디테일은 보호하고, 방향성이 없는 고주파 피즈(Fizz)/크런치만 2-스케일 À-trous 대역 분리로 감쇠.
   - **안티 링잉(Anti-Ringing)**: 높은 CFG 스케일·과샤프닝에서 발생하는 윤곽 할로(Overshoot/Undershoot)를 국소 8-이웃 엔벨로프로 부드럽게 클램핑 + 코히어런트 선명도 복원.
5. **선택 사항: CoreML 뉴럴 리파이너 (`CoreMLRefiner`)**
   - Apple Neural Engine + GPU에서 실행되는 임의의 이미지-투-이미지 `.mlpackage` / `.mlmodelc` 모델을 연결해 블렌드 가능.

---

## 주요 스튜디오 기능

- **실시간 비교 캔버스**: 분할 커튼(Split Curtain), 나란히(Side-by-Side), **차이 히트맵(Diff Heatmap, 2×~24× 증폭)**, 줌/팬, 원본 홀드 비교(`\` 키 또는 버튼).
- **2D FFT 주파수 스펙트럼 인스펙터 (`⌘F`)**: 원본 vs 보정 후 2D FFT 로그 스펙트럼, 검출된 체커보드/고조파 피크 표적(빨간/노란 원), 실시간 체커보드 심각도 지수(`Before → After`).
- **생성 모델별 프리셋**: `Flux.1`, `Midjourney v6/v7`, `SDXL / SD 1.5`, `ComfyUI / Upscaler Fix`, `Portrait / Skin Natural`, `Anime / Illustration`, `Balanced Clean` + 사용자 커스텀 프리셋 저장/삭제.
- **폴더/다중 이미지 배치 처리 큐 (`⌘B`)**: 이미지나 폴더를 통째로 드래그 앤 드롭, PNG/JPEG/HEIC/TIFF 출력, **EXIF 및 ComfyUI / Automatic1111 PNG 프롬프트(`tEXt`/`iTXt`/`zTXt`) 메타데이터 자동 보존**.
- **내장 테스트 데모**: 이미지가 없어도 `데모` 버튼 한 번으로 4대 아티팩트가 모두 주입된 합성 테스트 이미지를 띄워 즉시 성능과 FFT 피크 제거를 확인할 수 있습니다.

---

## macOS에서 바로 실행 및 빌드하기

요구 사항: **macOS 14.0 이상**, Xcode 15+ 또는 Swift Command Line Tools (`xcode-select --install`)

### 1) 터미널에서 바로 실행 (`swift run`)
```bash
cd DeArtifactStudio
swift run -c release
```

### 2) Xcode에서 열기
```bash
open Package.swift
```
Xcode에서 상단 스킴을 `DeArtifactStudio` (My Mac)로 선택하고 `⌘R`로 실행합니다.

### 3) 독립 `.app` 번들 및 `.dmg` 인스톨러 빌드
```bash
chmod +x scripts/build_app.sh
./scripts/build_app.sh          # -> dist/DeArtifact Studio.app 생성
./scripts/build_app.sh --dmg    # -> dist/DeArtifactStudio-1.0.0.dmg 함께 생성
```

### 4) 단위 테스트 실행
```bash
swift test
```

---

## 단축키

| 단축키 | 동작 |
|---|---|
| `⌘O` | 이미지 또는 폴더 열기 |
| `⇧⌘D` | 내장 AI 아티팩트 데모 이미지 불러오기 |
| `⌘E` | 클린 이미지 내보내기 (원본 해상도) |
| `⌘B` | 배치(일괄) 처리 큐 열기 |
| `⌘F` | 2D FFT 주파수 스펙트럼 인스펙터 토글 |
| `\` | 전체 바이패스 토글 (원본/결과 즉각 비교) |
| `⌘+` / `⌘-` / `⌘0` | 확대 / 축소 / 창에 맞추기 |
