# AirDrum (エアードラム演奏アプリ)

カメラのみで全身動作を認識し、実際のドラムセットなしで演奏できるiOSネイティブアプリ。
詳細な要件・検討内容は開発計画書を参照: `../../outputs/air_drum_development_plan.md`

## 対応OS・技術スタック

- 対象: iPhone 14 (無印) 1台完結、iOS 16以上
- 言語: Swift / SwiftUI
- 姿勢推定: Vision (`VNDetectHumanBodyPoseRequest`)
- カメラ: AVFoundation (`AVCaptureSession`, 既定はインカメラ)
- オーディオ(予定): `AVAudioEngine` + `AVAudioPlayerNode`
- Xcodeプロジェクト生成: [XcodeGen](https://github.com/yonaskolb/XcodeGen)(`project.yml`)
- ビルド: [ios-builder](https://github.com/MobAI-App/ios-builder) (`builder` CLI, GitHub Actions経由)
- 実機/シミュレータ確認: MobAI

## ビルド方法

このリポジトリには `.xcodeproj` をコミットしていない(Windows上に開発環境があり、Xcodeがローカルにないため)。
CI (GitHub Actions, macosランナー) 側で `xcodegen generate` を実行して `project.yml` からプロジェクトを生成し、その後ビルドする。

```powershell
# 署名セットアップ(初回のみ、development.cer / ios-signing.key / xxx.mobileprovision を使用)
builder signing setup --profile development `
  --cert "<path>\development.cer" `
  --key "<path>\ios-signing.key" `
  --provisioning-profile "<path>\xxx.mobileprovision"

# 署名なしビルド(動作確認用)
builder ios build --unsigned

# developmentプロファイルで署名ビルド
builder ios build --profile development

# MobAI経由でシミュレータ/実機に配信して確認
builder ios share
```

## マイルストーン表

| フェーズ | 内容 | 状態 |
|---|---|---|
| M0. PoC検証 | カメラ(インカメラ既定、前後切替可)+Vision姿勢推定のPoC。FPS(取得/推定)・エンドツーエンド遅延のHUD表示で実機計測する。 | 実装済み・実機検証待ち |
| M1. 基盤構築 | カメラ取得〜Vision推論〜骨格オーバーレイのデバッグ表示パイプライン。 | 実装済み・実機検証待ち |
| M2. MVP実装 | キック・スネア・ハイハット(開のみ)のキャリブレーション〜ヒット検出〜音再生。 | 未着手 |
| M3. 精度チューニング | 速度閾値・クールダウン・平滑化パラメータの調整。 | 未着手 |
| M4. 要素拡張 | ハイハット閉/ペダル、タム、クラッシュ左右、ライドの追加。 | 未着手 |
| M5. ベロシティ対応(任意) | 強弱検出と音量/音色切替。 | 未着手 |
| M6. 実機QA | MobAI経由での実機テスト、長時間演奏時の安定性検証。 | 未着手 |

## 既知のリスク・簡略化している点(実機検証が必要)

- **Vision向き(orientation)のマッピング**: `PoseFrameProcessor` ではインカメラ=`.leftMirrored`、アウトカメラ=`.right` としているが、これは一般的なマッピングであり実機での骨格オーバーレイの向き・ミラーが正しいかはM0の実機検証で確認が必要。ズレていた場合は調整する。
- **ミラー表示**: 既定でインカメラをミラー表示(鏡のように左右反転)にしている。非ミラーが良い場合は `CameraController.configureAndStart` 内の `isVideoMirrored` 設定を切り替える。
- **フレーム処理の簡略化**: `PoseFrameProcessor.isDetecting` は単一の直列キュー(`detectionQueue`)上でのみ読み書きしているため競合はないが、`cameraPosition` の読み取りはメインスレッドとカメラキューをまたぐ簡易実装。現時点のPoC規模では実用上問題ないが、将来的に`actor`化などで厳密化する余地がある。
- **音再生・ヒット検出は未実装**: 本コミットはM0/M1(カメラ+姿勢推定+デバッグ表示)まで。M2以降でキャリブレーション・ヒット検出・`AVAudioEngine`再生を追加する。
