import Foundation

/// App UI language. Korean is the source language; English and Japanese are looked up by the Korean text.
public enum AppLanguage: String, CaseIterable, Identifiable, Sendable {
    case ko, en, ja

    public var id: String { rawValue }
    public var displayName: String {
        switch self {
        case .ko: return "한국어"
        case .en: return "English"
        case .ja: return "日本語"
        }
    }

    public static let defaultsKey = "appLanguage"

    public static var current: AppLanguage {
        if let raw = UserDefaults.standard.string(forKey: defaultsKey), let lang = AppLanguage(rawValue: raw) {
            return lang
        }
        let preferred = Locale.preferredLanguages.first ?? "en"
        if preferred.hasPrefix("ko") { return .ko }
        if preferred.hasPrefix("ja") { return .ja }
        return .en
    }
}

/// Translates Korean source text into the current app language. `{0}`, `{1}`… are replaced by `args`.
/// Unknown text (user preset names, file names) is returned unchanged.
public func tr(_ key: String, _ args: String...) -> String {
    var text = key
    switch AppLanguage.current {
    case .ko: break
    case .en: text = L10nTable.entries[key]?.0 ?? key
    case .ja: text = L10nTable.entries[key]?.1 ?? key
    }
    for (i, arg) in args.enumerated() {
        text = text.replacingOccurrences(of: "{\(i)}", with: arg)
    }
    return text
}

enum L10nTable {
    // Korean → (English, Japanese)
    static let entries: [String: (String, String)] = [
        // Enum / model labels
        "유지": ("Keep", "保持"), "제거": ("Remove", "削除"), "합성": ("Synthetic", "合成"),
        "초광각 0.5×": ("Ultra Wide 0.5×", "超広角 0.5×"), "메인 1×": ("Main 1×", "メイン 1×"),
        "메인 크롭 2×": ("Main Crop 2×", "メインクロップ 2×"), "망원 3×": ("Telephoto 3×", "望遠 3×"),
        "망원 4×": ("Telephoto 4×", "望遠 4×"), "망원 5×": ("Telephoto 5×", "望遠 5×"),
        "망원 크롭 8×": ("Telephoto Crop 8×", "望遠クロップ 8×"), "전면": ("Front", "前面"),
        " (임시)": (" (Provisional)", "（暫定）"), "망원": ("Telephoto", "望遠"), "일반": ("Generic", "汎用"),
        "생성 모델": ("Generators", "生成モデル"), "목적별": ("By Purpose", "目的別"), "사용자 프리셋": ("My Presets", "ユーザープリセット"),
        "복제": ("Clone", "複製"), "그림자": ("Shadow", "影"), "밝게": ("Lighten", "明るく"), "흐림": ("Soften", "ぼかし"),
        "분할 비교": ("Split", "分割比較"), "나란히": ("Side by Side", "並べて表示"), "차이 히트맵": ("Diff Heatmap", "差分ヒートマップ"),
        "원본 FFT": ("Original", "元画像"), "보정 후 FFT": ("Corrected", "補正後"),

        // Presets
        "True Detail · 원본 결 유지": ("True Detail · Keep Original Texture", "True Detail · 元の質感を保持"),
        "Real-ESRGAN 원본 해상도 복원 · 합성 질감 없음": ("Real-ESRGAN native-resolution restore · no synthetic texture", "Real-ESRGAN 原寸復元 · 合成テクスチャなし"),
        "범용 균형 프리셋 (디테일 유지 + 4대 아티팩트 표준 제거)": ("All-round balance (keeps detail + standard removal of 4 artifact types)", "汎用バランス（ディテール保持＋4大アーティファクト標準除去）"),
        "Scene Repair · 정밀 보정": ("Scene Repair · Fine Correction", "Scene Repair · 精密補正"),
        "반복 무늬·눈·인물 경계·명암 보정": ("Repeating patterns, eyes, subject edges, tone", "反復模様・目・人物の境界・明暗を補正"),
        "Portrait Lens · 인물 사진": ("Portrait Lens · Portrait", "Portrait Lens · ポートレート"),
        "얼굴 피부 결과 머리카락 복원 · 표준 렌즈": ("Restores skin texture and hair · standard lens", "肌の質感と髪を復元 · 標準レンズ"),
        "Natural Photo · 자연스러운 사진": ("Natural Photo", "Natural Photo · 自然な写真"),
        "작은 네모·색 얼룩·그라데이션 띠 완화": ("Eases small blocks, color blotches, gradient banding", "小さなブロック・色ムラ・バンディングを軽減"),
        "FLUX 계열의 미세 모래 질감·고주파 샤프닝·약한 VAE 패턴 제거": ("Removes FLUX's fine sandy grain, HF sharpening and faint VAE patterns", "FLUX系の細かな砂状ノイズ・高周波シャープ・弱いVAEパターンを除去"),
        "과한 매끈함·윤곽 샤프닝 헤일로·평면의 미세 색얼룩 완화": ("Eases plastic smoothness, edge-sharpening halos and faint color blotches on flat areas", "過度な滑らかさ・輪郭のシャープハロー・平面の微細な色ムラを軽減"),
        "사진형 결과의 압축 블록·암부 색노이즈·미세 격자 정리, 질감은 유지": ("Cleans compression blocks, shadow chroma noise and fine grids in photo-like output while keeping texture", "写真風出力の圧縮ブロック・暗部の色ノイズ・微細格子を整え、質感は保持"),
        "고해상도 출력의 타일 경계 격자·과샤프닝·글자 주변 링잉 억제": ("Suppresses tile-seam grids, oversharpening and ringing around text in high-res output", "高解像度出力のタイル境界格子・過シャープ・文字周りのリンギングを抑制"),
        "고주파 그릿(Grit)·과샤프닝 링잉 억제 및 자연스러운 필름 질감 보존": ("Suppresses HF grit and oversharpening rings, keeps natural film texture", "高周波グリット・過シャープのリンギングを抑え、自然なフィルム質感を保持"),
        "강한 VAE 8×8 블록·보라/초록 색수차 프린징·체커보드·그림자 색노이즈 집중 제거": ("Targets strong VAE 8×8 blocks, purple/green fringing, checkerboard and shadow chroma noise", "強いVAE 8×8ブロック・紫/緑の色収差・チェッカーボード・暗部の色ノイズを集中除去"),
        "업스케일러·타일 VAE에서 생기는 강한 체커보드 격자 & 고주파 크런치 제거": ("Removes strong checkerboard grids and HF crunch from upscalers and tiled VAE", "アップスケーラー・タイルVAE由来の強い格子と高周波クランチを除去"),
        "인물 사진용 — 모공·머리카락 보호하면서 피부색 AI 노이즈·VAE 얼룩만 부드럽게 정돈": ("For portraits — smooths AI skin noise and VAE blotches while protecting pores and hair", "ポートレート用 — 毛穴と髪を守りつつ肌のAIノイズとVAEムラだけを整える"),
        "선화(Lineart) 링잉·색번짐·단색 면의 VAE 뭉개짐과 모기 노이즈 제거": ("Removes lineart ringing, color bleed, VAE smearing on flat fills and mosquito noise", "線画のリンギング・色にじみ・ベタ面のVAE崩れとモスキートノイズを除去"),

        // Errors & status
        "CoreML 모델을 찾을 수 없습니다: {0}": ("CoreML model not found: {0}", "CoreML モデルが見つかりません: {0}"),
        "이미지 입출력(Image Feature)을 지원하는 CoreML 모델(.mlpackage/.mlmodelc)만 사용할 수 있습니다.": ("Only CoreML models (.mlpackage/.mlmodelc) with image input/output are supported.", "画像入出力に対応した CoreML モデル（.mlpackage/.mlmodelc）のみ使用できます。"),
        "CoreML 입력 버퍼 생성에 실패했습니다.": ("Failed to create the CoreML input buffer.", "CoreML 入力バッファの作成に失敗しました。"),
        "CoreML 추론 실패: {0}": ("CoreML inference failed: {0}", "CoreML 推論に失敗: {0}"),
        "이미지를 열 수 없습니다: {0}": ("Can't open image: {0}", "画像を開けません: {0}"),
        "이미지를 저장할 수 없습니다: {0}": ("Can't save image: {0}", "画像を保存できません: {0}"),
        "ComfyUI Metadata 감지됨": ("ComfyUI metadata detected", "ComfyUI メタデータを検出"),
        "A1111 / Forge Prompt 감지됨": ("A1111 / Forge prompt detected", "A1111 / Forge プロンプトを検出"),
        "내장 합성 AI 아티팩트 데모 (Checkerboard + VAE + AI Grain + HF Fizz)": ("Built-in synthetic artifact demo (Checkerboard + VAE + AI Grain + HF Fizz)", "内蔵の合成アーティファクトデモ（Checkerboard + VAE + AI Grain + HF Fizz）"),
        "이 Mac에서 Metal GPU를 초기화할 수 없습니다.": ("Can't initialize the Metal GPU on this Mac.", "この Mac で Metal GPU を初期化できません。"),
        "Metal 커맨드 큐 생성에 실패했습니다.": ("Failed to create the Metal command queue.", "Metal コマンドキューの作成に失敗しました。"),
        "Metal 셰이더(ArtifactKernels.metal)를 번들에서 찾을 수 없습니다.": ("Metal shader (ArtifactKernels.metal) not found in the bundle.", "Metal シェーダー（ArtifactKernels.metal）がバンドル内に見つかりません。"),
        "Metal 셰이더 컴파일 오류: {0}": ("Metal shader compile error: {0}", "Metal シェーダーのコンパイルエラー: {0}"),
        "Metal 컴퓨트 파이프라인 생성 실패: {0}": ("Failed to create Metal compute pipeline: {0}", "Metal コンピュートパイプラインの作成に失敗: {0}"),
        "Metal 텍스처 할당에 실패했습니다.": ("Failed to allocate a Metal texture.", "Metal テクスチャの確保に失敗しました。"),
        "이미지 버퍼 변환에 실패했습니다.": ("Failed to convert the image buffer.", "画像バッファの変換に失敗しました。"),
        "깊이 모델이 없습니다. 프로젝트에서 bash scripts/install_depth.sh 실행 후 다시 시도하세요.": ("Depth model missing. Run bash scripts/install_depth.sh in the project and try again.", "深度モデルがありません。プロジェクトで bash scripts/install_depth.sh を実行してから再試行してください。"),
        "깊이 모델의 입력 또는 출력 형식이 맞지 않습니다.": ("The depth model's input or output format doesn't match.", "深度モデルの入出力形式が一致しません。"),
        "초기화 중...": ("Initializing…", "初期化中…"),
        "Metal 초기화 오류": ("Metal initialization error", "Metal 初期化エラー"),
        "AI 이미지 열기": ("Open AI Image", "AI 画像を開く"),
        "지원하는 이미지 파일(PNG, JPG, HEIC, TIFF, WebP)을 찾지 못했습니다.": ("No supported image files (PNG, JPG, HEIC, TIFF, WebP) found.", "対応する画像ファイル（PNG, JPG, HEIC, TIFF, WebP）が見つかりません。"),
        "{0} 로드됨 ({1}×{2})": ("Loaded {0} ({1}×{2})", "{0} を読み込みました（{1}×{2}）"),
        "내장 AI 아티팩트 테스트 이미지 로드됨 (768×768)": ("Loaded built-in artifact test image (768×768)", "内蔵テスト画像を読み込みました（768×768）"),
        "클린 이미지 내보내기 (원본 해상도)": ("Export Clean Image (Full Resolution)", "クリーン画像を書き出す（元の解像度）"),
        "원본 해상도({0}×{1}) 렌더링 및 저장 중...": ("Rendering and saving at full resolution ({0}×{1})…", "元の解像度（{0}×{1}）でレンダリングして保存中…"),
        "저장 완료: {0} ({1} ms)": ("Saved: {0} ({1} ms)", "保存完了: {0}（{1} ms）"),
        "프리셋 적용: {0}": ("Preset applied: {0}", "プリセット適用: {0}"),
        "사용자 저장 프리셋": ("Saved user preset", "保存したプリセット"),
        "커스텀 프리셋 저장됨: {0}": ("Custom preset saved: {0}", "カスタムプリセットを保存: {0}"),
        "CoreML 디노이즈/복원 모델 선택 (.mlpackage / .mlmodelc)": ("Choose a CoreML denoise/restore model (.mlpackage / .mlmodelc)", "CoreML ノイズ除去/復元モデルを選択（.mlpackage / .mlmodelc）"),
        "CoreML 모델 연결됨: {0}": ("CoreML model connected: {0}", "CoreML モデルを接続: {0}"),
        ".mlpackage 또는 .mlmodelc CoreML 모델을 선택해 주세요.": ("Please choose a .mlpackage or .mlmodelc CoreML model.", ".mlpackage または .mlmodelc の CoreML モデルを選択してください。"),
        "배치 처리할 이미지 또는 폴더 선택": ("Choose images or folders to batch process", "一括処理する画像またはフォルダを選択"),
        "배치 출력 폴더 선택": ("Choose batch output folder", "一括処理の出力フォルダを選択"),
        "출력 폴더를 먼저 선택해 주세요.": ("Please choose an output folder first.", "先に出力フォルダを選択してください。"),
        "출력 폴더 생성 실패: {0}": ("Couldn't create output folder: {0}", "出力フォルダの作成に失敗: {0}"),
        "중단": ("Stop", "中止"), "완료": ("finished", "完了"),
        "배치 처리 {0} ({1}/{2})": ("Batch {0} ({1}/{2})", "一括処理 {0}（{1}/{2}）"),
        "중단 중... 처리 중인 파일을 마치면 멈춥니다.": ("Stopping… will halt after the current file.", "中止中… 処理中のファイルが終わると停止します。"),

        // Menus & toolbar
        "이미지 / 폴더 열기...": ("Open Image / Folder…", "画像 / フォルダを開く…"),
        "이미지 / 폴더 열기": ("Open Image / Folder", "画像 / フォルダを開く"),
        "내장 AI 아티팩트 데모 열기": ("Open Built-in Artifact Demo", "内蔵アーティファクトデモを開く"),
        "클린 이미지 내보내기...": ("Export Clean Image…", "クリーン画像を書き出す…"),
        "배치 처리 큐 열기...": ("Open Batch Queue…", "一括処理キューを開く…"),
        "보기 & 비교": ("View & Compare", "表示と比較"),
        "2D FFT 스펙트럼 토글": ("Toggle 2D FFT Spectrum", "2D FFT スペクトルを切り替え"),
        "전체 바이패스 토글": ("Toggle Bypass All", "全体バイパスを切り替え"),
        "확대 (+)": ("Zoom In (+)", "拡大 (+)"), "축소 (-)": ("Zoom Out (-)", "縮小 (-)"),
        "창에 맞추기 (100%)": ("Fit to Window (100%)", "ウィンドウに合わせる (100%)"),
        "창에 맞추기 (Fit)": ("Fit to Window", "ウィンドウに合わせる"),
        "열기": ("Open", "開く"), "데모": ("Demo", "デモ"),
        "이미지 또는 폴더 열기 (⌘O)": ("Open image or folder (⌘O)", "画像またはフォルダを開く (⌘O)"),
        "내장 AI 아티팩트 테스트 이미지 불러오기": ("Load the built-in artifact test image", "内蔵テスト画像を読み込む"),
        "배치 큐": ("Batch", "一括処理"), "배치 ({0})": ("Batch ({0})", "一括処理（{0}）"),
        "다중 이미지 / 폴더 일괄 처리 큐 열기 (⌘B)": ("Open the multi-image / folder batch queue (⌘B)", "複数画像 / フォルダの一括処理キューを開く (⌘B)"),
        "보기 모드": ("View Mode", "表示モード"),
        "200% (픽셀 확대)": ("200% (Pixels)", "200%（ピクセル拡大）"),
        "400% (아티팩트 정밀 검사)": ("400% (Artifact Inspection)", "400%（アーティファクト精査）"),
        "캔버스 확대/축소": ("Canvas zoom", "キャンバスの拡大/縮小"),
        "1:1 원본 미리보기": ("1:1 Preview", "1:1 プレビュー"),
        "켜면 축소 없이 원본 해상도로 실시간 미리보기를 렌더링합니다": ("Renders the live preview at full resolution without downscaling", "オンにすると縮小せず元の解像度でリアルタイムプレビューします"),
        "FFT 스펙트럼": ("FFT Spectrum", "FFT スペクトル"),
        "2D FFT 주파수 스펙트럼 인스펙터 열기/닫기 (⌘F)": ("Show/hide the 2D FFT spectrum inspector (⌘F)", "2D FFT スペクトルインスペクタの表示/非表示 (⌘F)"),
        "알림": ("Notice", "お知らせ"), "확인": ("OK", "OK"),
        "언어": ("Language", "言語"),

        // Batch queue
        "배치(일괄) 처리 큐": ("Batch Queue", "一括処理キュー"),
        "현재 설정된 4대 아티팩트 제거 파이프라인을 모든 이미지에 원본 해상도로 일괄 적용합니다.": ("Applies the current artifact-removal pipeline to every image at full resolution.", "現在のアーティファクト除去パイプラインをすべての画像に元の解像度で一括適用します。"),
        "닫기": ("Close", "閉じる"), "파일 / 폴더 추가": ("Add Files / Folders", "ファイル / フォルダを追加"),
        "목록 비우기": ("Clear List", "リストを空にする"), "총 {0}개 파일": ("{0} files", "合計 {0} ファイル"),
        "여기에 이미지나 폴더를 드래그 앤 드롭하세요": ("Drag and drop images or folders here", "ここに画像やフォルダをドラッグ＆ドロップ"),
        "하위 폴더의 PNG · JPG · HEIC · TIFF 파일도 자동으로 수집됩니다.": ("PNG · JPG · HEIC · TIFF files in subfolders are collected too.", "サブフォルダ内の PNG · JPG · HEIC · TIFF も自動で収集します。"),
        "출력 설정": ("Output", "出力設定"), "출력 폴더": ("Output Folder", "出力フォルダ"),
        "선택되지 않음": ("Not selected", "未選択"), "변경": ("Change", "変更"),
        "파일 포맷": ("File Format", "ファイル形式"), "압축 품질": ("Quality", "圧縮品質"),
        "파일명 접미사": ("Filename Suffix", "ファイル名の接尾辞"), "동일 파일명 덮어쓰기": ("Overwrite existing files", "同名ファイルを上書き"),
        "Finder에서 출력 폴더 열기": ("Show Output Folder in Finder", "Finder で出力フォルダを開く"),
        "진행률: {0} / {1}": ("Progress: {0} / {1}", "進捗: {0} / {1}"),
        "일괄 처리 시작 ({0}개)": ("Start Batch ({0})", "一括処理を開始（{0}件）"),
        "FFT 피크 {0}개 제거": ("{0} FFT peaks removed", "FFT ピーク {0} 個を除去"),

        // Canvas
        "이미지 또는 폴더를 놓아 바로 분석/보정하기": ("Drop an image or folder to analyze and fix it", "画像やフォルダをドロップしてすぐに解析・補正"),
        "ORIGINAL (홀드 비교)": ("ORIGINAL (Hold)", "ORIGINAL（ホールド比較）"),
        "부분 수정": ("Local Fixes", "部分修正"),
        "BEFORE · 원본": ("BEFORE · Original", "BEFORE · 元画像"),
        "BYPASS · 바이패스": ("BYPASS", "BYPASS · バイパス"),
        "AFTER · 아티팩트 제거": ("AFTER · Cleaned", "AFTER · 除去後"),
        "AFTER · 보정 결과": ("AFTER · Result", "AFTER · 補正結果"),
        "DIFF HEATMAP · 제거된 아티팩트 시각화 ({0}× 증폭)": ("DIFF HEATMAP · removed artifacts ({0}× gain)", "DIFF HEATMAP · 除去したアーティファクト（{0}× 増幅）"),
        "증폭": ("Gain", "増幅"),
        "AI 이미지의 Checkerboard · VAE · AI Grain · 고주파 아티팩트를 Metal & 2D FFT로 즉시 제거": ("Remove checkerboard, VAE, AI grain and high-frequency artifacts instantly with Metal & 2D FFT", "AI 画像のチェッカーボード・VAE・AI グレイン・高周波アーティファクトを Metal と 2D FFT で即座に除去"),
        "샘플 AI 아티팩트 데모 체험": ("Try the Sample Demo", "サンプルデモを試す"),
        "2D FFT 체커보드 제거": ("2D FFT checkerboard removal", "2D FFT チェッカーボード除去"),
        "VAE 8×8 & 색수차 보정": ("VAE 8×8 & fringing fix", "VAE 8×8 と色収差補正"),
        "AI 그레인 NLM/크로마": ("AI grain NLM / chroma", "AI グレイン NLM / クロマ"),
        "고주파 & 링잉 억제": ("HF & ringing suppression", "高周波とリンギング抑制"),
        "PNG · JPEG · HEIC · TIFF · WebP 파일을 이 창으로 드래그 앤 드롭하세요 (ComfyUI / A1111 메타데이터 자동 유지)": ("Drag PNG · JPEG · HEIC · TIFF · WebP files into this window (ComfyUI / A1111 metadata kept)", "PNG · JPEG · HEIC · TIFF · WebP をこのウィンドウにドロップ（ComfyUI / A1111 メタデータは自動保持）"),
        "렌더링 중...": ("Rendering…", "レンダリング中…"), "원본 홀드": ("Hold Original", "元画像をホールド"),
        "더블 클릭하여 기본값으로 초기화": ("Double-click to reset", "ダブルクリックで初期値に戻す"),

        // Sidebar
        "피부와 머리카락": ("Skin & Hair", "肌と髪"), "감지된 얼굴과 주변만": ("Detected faces only", "検出した顔と周辺のみ"),
        "얼굴을 찾지 못하면 이 단계는 건너뜁니다.": ("Skipped when no face is found.", "顔が見つからない場合はスキップします。"),
        "화면 전체에 적용해 배경 무늬도 바뀔 수 있습니다.": ("Applies to the whole image; background patterns may change.", "画面全体に適用するため背景の模様も変わることがあります。"),
        "피부 결 복원 · 모공 합성": ("Skin texture · pore synthesis", "肌の質感復元 · 毛穴合成"),
        "모공 크기": ("Pore Size", "毛穴サイズ"), "머리카락 연결 · 가닥 강조": ("Hair continuity · strands", "髪の連結 · 毛束強調"),
        "기종": ("Device", "機種"),
        "선택한 기종 값에서 직접 조절한 상태입니다.": ("Adjusted from the selected device's values.", "選択した機種の値から手動で調整しています。"),
        "기종 값은 실측이 아닌 추정값입니다.": ("Device values are estimates, not measurements.", "機種の値は実測ではなく推定値です。"),
        "내 기종 이름": ("My device name", "マイ機種名"), "저장": ("Save", "保存"),
        "‘{0}’ 삭제": ("Delete “{0}”", "「{0}」を削除"),
        "렌즈 시뮬레이션": ("Lens Simulation", "レンズシミュレーション"),
        "왜곡  − 핀쿠션 / + 배럴": ("Distortion  − pincushion / + barrel", "歪曲  − 糸巻き / + 樽"),
        "주변부 광량 저하": ("Vignetting", "周辺減光"), "색수차": ("Chromatic Aberration", "色収差"), "주변부 흐림": ("Edge Softness", "周辺のぼけ"),
        "자연스러운 사진": ("Natural Photo", "自然な写真"), "작은 네모·점 제거": ("Remove tiny blocks & dots", "小さなブロック・点を除去"),
        "그라데이션 띠 완화": ("Reduce banding", "バンディングを軽減"), "색 얼룩 완화": ("Reduce color blotches", "色ムラを軽減"),
        "미세 입자 추가": ("Add fine grain", "微細な粒子を追加"),
        "피부나 하늘이 너무 매끈할 때만 입자를 조금 추가하세요.": ("Add a little grain only when skin or sky look too smooth.", "肌や空が滑らかすぎるときだけ少し加えてください。"),
        "내보내기 · ": ("Export · ", "書き出し · "), "포맷": ("Format", "形式"),
        "Real-ESRGAN · 원본 크기 복원": ("Real-ESRGAN · native-size restore", "Real-ESRGAN · 原寸復元"),
        "복원 강도": ("Restore Strength", "復元の強さ"), "초기화": ("Reset", "リセット"),
        "전체 바이패스": ("Bypass All", "全体バイパス"), "내보내기": ("Export", "書き出す"),
        "모델 / 목적별 프리셋": ("Model & Purpose Presets", "モデル / 目的別プリセット"),
        "현재 설정을 사용자 프리셋으로 저장": ("Save current settings as a preset", "現在の設定をプリセットとして保存"),
        "생성 모델별": ("By Generator", "生成モデル別"),
        "사용자 맞춤 설정": ("Custom Settings", "カスタム設定"),
        "슬라이더가 수동 조정되었습니다": ("Sliders adjusted manually", "スライダーが手動で調整されています"),
        "이 커스텀 프리셋 삭제": ("Delete this preset", "このプリセットを削除"),
        "Checkerboard 제거": ("Checkerboard Removal", "チェッカーボード除去"),
        "2D FFT 적응형 노치 · 업샘플링 격자 제거": ("Adaptive 2D FFT notch · upsampling grid", "2D FFT 適応ノッチ · アップサンプリング格子除去"),
        "제거 강도 (Notch Strength)": ("Notch Strength", "除去の強さ（Notch）"),
        "피크 감지 민감도": ("Peak Sensitivity", "ピーク検出感度"), "세부 설정": ("Advanced", "詳細設定"),
        "노치 반경 (Sigma)": ("Notch Radius (Sigma)", "ノッチ半径（Sigma）"),
        "저주파 원본 구조 보호": ("Protect low-frequency structure", "低周波構造を保護"),
        "크로마(Cb/Cr) 컬러 체커보드 포함": ("Include chroma (Cb/Cr) checkerboard", "クロマ（Cb/Cr）チェッカーボードも含める"),
        "VAE 아티팩트 제거": ("VAE Artifact Removal", "VAE アーティファクト除去"),
        "8×8 잠재블록 · 색번짐 프린징 · 미세 뭉개짐": ("8×8 latent blocks · fringing · micro smearing", "8×8 潜在ブロック · 色にじみ · 微細な崩れ"),
        "전체 VAE 보정 강도": ("Overall VAE Strength", "VAE 補正の強さ"),
        "8×8 잠재 격자 디블로킹": ("8×8 latent deblocking", "8×8 潜在格子のデブロッキング"),
        "윤곽 색수차 / 프린징 억제": ("Edge fringing suppression", "輪郭の色収差 / フリンジ抑制"),
        "VAE 미세 웜(Squiggle) 정돈": ("VAE micro squiggle cleanup", "VAE 微細ワーム（Squiggle）を整える"),
        "8×8 격자 위치 자동 감지": ("Auto-detect 8×8 grid phase", "8×8 格子位置を自動検出"),
        "감지가 불확실한 축은 아래 수동 값을 사용합니다.": ("Axes with uncertain detection use the manual values below.", "検出が不確かな軸は下の手動値を使います。"),
        "격자 위상 X: {0}": ("Grid phase X: {0}", "格子位相 X: {0}"),
        "크롭된 AI 이미지에서 8×8 VAE 격자 경계가 밀렸을 때 오프셋을 맞춥니다.": ("Aligns the offset when cropping shifted the 8×8 VAE grid.", "クロップで 8×8 VAE 格子がずれたときにオフセットを合わせます。"),
        "AI Grain 제거": ("AI Grain Removal", "AI グレイン除去"),
        "크로마 색얼룩 제거 · GPU 패치 NLM 디노이즈": ("Chroma blotch removal · GPU patch NLM denoise", "クロマの色ムラ除去 · GPU パッチ NLM ノイズ除去"),
        "AI 그레인 제거 강도": ("Grain Removal Strength", "AI グレイン除去の強さ"),
        "컬러 스페클(Chroma) 억제": ("Chroma speckle suppression", "カラースペックル（Chroma）抑制"),
        "휘도(Luma) 모래 질감 제거": ("Luma sandy texture removal", "輝度（Luma）の砂状ノイズ除去"),
        "암부(Shadow) 노이즈 집중 부스트": ("Shadow noise boost", "暗部ノイズを重点的に除去"),
        "자연 질감(피부/직물) 보존": ("Keep natural texture (skin/fabric)", "自然な質感（肌/布）を保持"),
        "High-Frequency 아티팩트 제거": ("High-Frequency Artifacts", "高周波アーティファクト除去"),
        "구조 텐서 기반 고주파 노이즈 & CFG 링잉 억제": ("Structure-tensor HF noise & CFG ringing suppression", "構造テンソルによる高周波ノイズと CFG リンギング抑制"),
        "고주파 피즈(Fizz) 억제": ("HF fizz suppression", "高周波フィズ抑制"),
        "안티 링잉 (CFG 과샤프닝 할로)": ("Anti-ringing (CFG halo)", "アンチリンギング（CFG ハロー）"),
        "윤곽/머리카락 방향성 보호": ("Protect edges & hair direction", "輪郭・髪の方向性を保護"),
        "초고주파(1-2px) 집중도": ("Ultra-HF (1–2px) focus", "超高周波（1–2px）の集中度"),
        "자연 선명도(Coherent Clarity) 복원": ("Coherent clarity restore", "自然な鮮明さ（Coherent Clarity）を復元"),
        "CoreML 모델 활성화": ("Enable CoreML model", "CoreML モデルを有効化"),
        "모델 선택...": ("Choose Model…", "モデルを選択…"),
        "선택 사항: Apple Neural Engine에서 실행되는 이미지 복원용 .mlpackage / .mlmodelc 모델을 연결할 수 있습니다.": ("Optional: connect a .mlpackage / .mlmodelc image restoration model that runs on the Apple Neural Engine.", "任意: Apple Neural Engine で動く画像復元用 .mlpackage / .mlmodelc モデルを接続できます。"),
        "CoreML 블렌드 강도": ("CoreML Blend", "CoreML ブレンド量"),
        "CoreML 뉴럴 리파이너 (선택)": ("CoreML Neural Refiner (Optional)", "CoreML ニューラルリファイナー（任意）"),
        "새 커스텀 프리셋 저장": ("Save New Preset", "新しいプリセットを保存"),
        "프리셋 이름 (예: My Flux Portrait)": ("Preset name (e.g. My Flux Portrait)", "プリセット名（例: My Flux Portrait）"),
        "설명 (선택)": ("Description (optional)", "説明（任意）"), "취소": ("Cancel", "キャンセル"),

        // FFT inspector
        "2D FFT 주파수 스펙트럼 인스펙터": ("2D FFT Spectrum Inspector", "2D FFT スペクトルインスペクタ"),
        "피크 표시": ("Show Peaks", "ピーク表示"),
        "검출 피크 · 전 → 후": ("Peaks · before → after", "検出ピーク · 前 → 後"),
        "{0} → {1}개": ("{0} → {1}", "{0} → {1} 個"),
        "고조파 {0} → {1}개": ("Harmonics {0} → {1}", "高調波 {0} → {1} 個"),
        "FFT 해상도": ("FFT Resolution", "FFT 解像度"), "연산: %.1f ms": ("Compute: %.1f ms", "演算: %.1f ms"),
        "체커보드 / 주기적 아티팩트 지수": ("Checkerboard / periodic artifact index", "チェッカーボード / 周期アーティファクト指数"),
        "평균 감쇠 %.1f dB": ("Avg. attenuation %.1f dB", "平均減衰 %.1f dB"),
        "원본 피크 위치의 평균 진폭 감쇠량입니다. 피크 수가 같아도 강도는 줄어들 수 있습니다.": ("Average amplitude drop at the original peak positions. Strength can fall even if the peak count stays the same.", "元のピーク位置での平均振幅減衰量です。ピーク数が同じでも強さは下がることがあります。"),
        "중앙(DC)은 자연스러운 저주파 형태이며, 외곽·모서리의 밝은 점(빨간 표적)이 업샘플러·VAE의 체커보드(2×2 / 4×4) 주기 스파이크입니다.": ("The center (DC) is natural low-frequency content; bright dots toward the edges and corners (red targets) are periodic checkerboard spikes (2×2 / 4×4) from upsamplers and the VAE.", "中央（DC）は自然な低周波成分で、外周・隅の明るい点（赤いマーカー）がアップサンプラーや VAE によるチェッカーボード（2×2 / 4×4）の周期スパイクです。"),
        "이미지를 열면 실시간 2D FFT 주파수 스펙트럼과 체커보드 피크가 표시됩니다.": ("Open an image to see its live 2D FFT spectrum and checkerboard peaks.", "画像を開くとリアルタイムの 2D FFT スペクトルとチェッカーボードピークが表示されます。"),

        // Metadata
        "내보내기 메타데이터": ("Export Metadata", "書き出しメタデータ"), "메타데이터": ("Metadata", "メタデータ"),
        "원본 위치 정보와 PNG 프롬프트가 포함될 수 있습니다.": ("May include original location data and PNG prompts.", "元の位置情報や PNG プロンプトが含まれる場合があります。"),
        "원본 EXIF·GPS·프롬프트를 복사하지 않습니다.": ("Original EXIF, GPS and prompts are not copied.", "元の EXIF・GPS・プロンプトはコピーしません。"),
        "iPhone 기본 · 1× 자동": ("iPhone default · 1× auto", "iPhone 標準 · 1× 自動"),
        "기종·렌즈 정보 · C2PA 촬영 인증 없음": ("Device & lens info · no C2PA capture credentials", "機種・レンズ情報 · C2PA 撮影証明なし"),
        "렌즈": ("Lens", "レンズ"), "조리개": ("Aperture", "絞り"),
        " · 35mm 환산 · 합성 정보만 기록": (" · 35mm equiv. · synthetic info only", " · 35mm 換算 · 合成情報のみ記録"),

        // Scene panel
        "정밀 보정": ("Fine Correction", "精密補正"), "눈 · 머리카락 · 질감": ("Eyes · Hair · Texture", "目 · 髪 · 質感"),
        "홍채 방사형 무늬 완화": ("Soften radial iris patterns", "虹彩の放射模様を軽減"),
        "양쪽 눈 반사광 정렬": ("Align catchlights in both eyes", "両目のキャッチライトを揃える"),
        "속눈썹 뭉침 완화": ("Separate clumped lashes", "まつ毛のダマを軽減"),
        "인물 경계의 떠 있는 잔머리": ("Floating stray hairs on edges", "人物の輪郭に浮いた後れ毛"),
        "인물 경계의 밝은 테두리": ("Bright halo around subject", "人物の輪郭の明るい縁"),
        "이마·볼 광택 완화": ("Reduce forehead & cheek shine", "額・頬のテカリを軽減"),
        "입술·치아 경계 강조": ("Define lip & teeth edges", "唇・歯の境界を強調"),
        "4·8·16픽셀 반복 무늬": ("4·8·16 px repeating patterns", "4·8·16 ピクセルの反復模様"),
        "이중 윤곽 완화": ("Reduce double edges", "二重輪郭を軽減"),
        "심도 · 보케 · 움직임": ("Depth · Bokeh · Motion", "被写界深度 · ボケ · 動き"),
        "심도 흐림": ("Depth Blur", "深度ぼかし"),
        "심도 모델 설치 방법은 README를 확인하세요.": ("See the README to install the depth model.", "深度モデルのインストール方法は README を参照してください。"),
        "초점 위치  멀리 ↔ 가까이": ("Focus  far ↔ near", "ピント位置  遠く ↔ 近く"),
        "선명하게 유지할 깊이 범위": ("In-focus depth range", "シャープに保つ深度範囲"),
        "보케 밝기": ("Bokeh Brightness", "ボケの明るさ"), "방향성 모션 블러": ("Directional Motion Blur", "方向性モーションブラー"),
        "이동 방향 (°)": ("Direction (°)", "移動方向 (°)"),
        "심도 흐림이 0이면 모션 블러가 전체에 적용됩니다.": ("With depth blur at 0, motion blur applies to the whole image.", "深度ぼかしが 0 のときモーションブラーは全体に適用されます。"),
        "명암 · 원근": ("Tone · Perspective", "明暗 · 遠近"),
        "과도한 국부 대비 완화": ("Ease excessive local contrast", "過度な局所コントラストを軽減"),
        "하이라이트 압축": ("Highlight Compression", "ハイライト圧縮"), "암부 밝기 복원": ("Shadow Recovery", "暗部の明るさを復元"),
        "깊이 경계의 접촉 그림자": ("Contact shadows at depth edges", "深度境界の接地影"),
        "그림자 방향 (°)": ("Shadow Direction (°)", "影の方向 (°)"),
        "수직 원근": ("Vertical Perspective", "垂直パース"), "수평 원근": ("Horizontal Perspective", "水平パース"),
        "도구": ("Tool", "ツール"),
        "복사할 곳에서 바꿀 곳까지 드래그하세요.": ("Drag from the source to the spot you want to replace.", "コピー元から置き換えたい場所までドラッグしてください。"),
        "수정할 곳을 클릭하세요.": ("Click the spot to fix.", "修正したい場所をクリックしてください。"),
        "반경 · 짧은 변 기준": ("Radius · of short side", "半径 · 短辺基準"), "강도": ("Strength", "強さ"),
        "세로 비율": ("Aspect", "縦横比"), "회전 (°)": ("Rotation (°)", "回転 (°)"),
        "좌우 반전 복제": ("Mirror clone", "左右反転して複製"), "복제 배율": ("Clone Scale", "複製倍率"),
        "현재 사진 · {0}/120": ("This photo · {0}/120", "この写真 · {0}/120"),
        "입술": ("Lips", "唇"), "입술 보정": ("Lip correction", "唇の補正"), "전체 강도": ("Overall Strength", "全体の強さ"),
        "형태 비대칭": ("Shape Asymmetry", "形の非対称"), "광택 완화": ("Reduce Gloss", "ツヤを抑える"),
        "입술 주름": ("Lip Lines", "唇のしわ"), "채도 감소": ("Desaturate", "彩度を下げる"),
        "경계 부드럽게": ("Soften Edges", "境界をなめらかに"), "사진 전체 입자": ("Whole-photo Grain", "写真全体の粒子"),
        "입술 감지 시 적용됩니다. 옆얼굴과 가려진 입은 결과를 확인하세요.": ("Applied when lips are detected. Check results on profiles and covered mouths.", "唇を検出したときに適用されます。横顔や隠れた口は結果を確認してください。"),
        "출력": ("Output", "出力"), "사진 보정": ("Photo", "写真補正"), "AI 아티팩트 제거": ("AI Artifact Removal", "AI アーティファクト除去"),
        "투명 피부 · 혈색": ("Clear skin · glow", "透明感 · 血色"),
        "이미지 없음": ("No Image", "画像なし"),
        "이미지를 이 창으로 끌어오거나 열어서 아티팩트를 정리하세요.": ("Drag an image into this window, or open one to clean up its artifacts.", "このウィンドウに画像をドラッグするか、開いてアーティファクトを除去します。"),
        "열기…": ("Open…", "開く…"), "테스트 패턴 열기": ("Open Test Pattern", "テストパターンを開く"),
        "아티팩트": ("Artifacts", "アーティファクト"), "사진": ("Photo", "写真"),
        "피크": ("Peaks", "ピーク"), "고조파": ("Harmonics", "高調波"), "연산 시간": ("Compute Time", "演算時間"),
        "평균 감쇠": ("Avg. Attenuation", "平均減衰"), "주기 아티팩트 지수": ("Periodic Artifact Index", "周期アーティファクト指数"),
        "보정 전": ("Before", "補正前"), "보정 후": ("After", "補正後"), "측정값": ("Measurements", "測定値"),
        "해상도": ("Resolution", "解像度"),
        "미세 잔차 제거": ("Residual Clean", "微細な残差の低減"),
        "여러 영역에서 공통으로 나타나는 미세 잔차 완화": ("Reduce fine residuals shared across regions", "複数の領域に共通する微細な残差を低減"),
        "반복 패턴 제거": ("Repeating Pattern Removal", "反復パターン除去"),
        "사진마다 반복 주기와 방향을 자동 감지해 완화": ("Detect and reduce repeating frequencies and directions per image", "画像ごとに周期と方向を自動検出して低減"),
        "제거 강도": ("Removal Strength", "除去の強さ"), "감지 민감도": ("Detection Sensitivity", "検出感度"),
        "색 패턴도 제거": ("Also remove colour patterns", "色のパターンも除去"),
        "반복 패턴을 찾지 못했습니다.": ("No repeating pattern found.", "反復パターンは見つかりませんでした。"),
        "패턴 {0}개 감지 · 주기 {1}": ("Detected {0} pattern lines · period {1}", "パターン {0} 本を検出 · 周期 {1}"),
        "여러 영역에서 반복되는 무늬를 줄입니다. 직물의 결까지 약해지면 감지 민감도를 낮추세요.": ("Reduces patterns across multiple regions. Lower sensitivity if fabric loses texture.", "複数の領域で繰り返す模様を低減します。布の質感が弱まる場合は感度を下げてください。"),
        "실행 취소": ("Undo", "取り消す"),
    ]
}
