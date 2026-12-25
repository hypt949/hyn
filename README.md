# DeArtifact Studio (macOS Native)

**DeArtifact Studio**는 **macOS 14(Sonoma) 이상 전용** 네이티브 앱(SwiftUI + Metal GPU + Accelerate vDSP)으로, AI 생성 이미지(Flux, Midjourney, SDXL, SD 1.5, ComfyUI 업스케일러 등)에 자주 발생하는 **4대 핵심 아티팩트**를 실시간으로 정밀 제거합니다.

---

## 핵심 아티팩트 제거 파이프라인

외부 모델 다운로드 없이 Apple Silicon(M1/M2/M3/M4) GPU와 Accelerate vDSP에서 즉시 실시간 동작하며, 선택적으로 사용자 CoreML(`.mlpackage`/`.mlmodelc`) 모델도 5단계로 연결할 수 있습니다.

1. **Checkerboard Artifacts 제거 (`FFTCheckerboardProcessor`)**
   - `Accelerate vDSP` 2D Radix-2 FFT로 이미지를 주파수 영역으로 변환(2048px 초과는 50% 오버랩 Hann-window OLA 타일링으로 경계 이음매 없음).
   - 적분 이미지(Integral Image) 기반 O(1) 국소 링 Z-score + 2×/4×/8× 고조파 격자 피크 검출로 업샘플러·전치합성곱(ConvTranspose2d) 체커보드 스파이크만 정밀 포착.
   - 공액 대칭(Hermitian symmetric) 가우시안 노치 마스크로 자연스러운 저주파 디테일은 보존하면서 체커보드 패턴만 제거.
2. **VAE Artifacts 제거 (`MetalArtifactPipeline` — Stage 2)**
   - **8×8 잠재 격자 디블로킹**: `x mod 8`, `y mod 8` 경계의 미세 블록 이음매를 HEVC 스타일 4-tap 적응형 필터로 완화 (크롭된 이미지용 Phase X/Y 오프셋 지원).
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
