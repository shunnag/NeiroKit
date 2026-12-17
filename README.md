# NeiroKit 音色

[![macOS and iOS](https://github.com/shunnag/NeiroKit/actions/workflows/ci.yml/badge.svg)](https://github.com/shunnag/NeiroKit/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

**macOS 13・iOS 16 以降のアプリで使える MIDI 再生フレームワークです。** MIDI ファイルを再生するほか、MIDI バイト列を外部 SoundFont 2 で合成して、自分のアプリのミキサーに渡せます。

[English guide](Docs/English.md) · [アプリへの組み込み](Docs/Host.md) · [iOS の SwiftUI 例](Examples/iOS/) · [GS・XG・MT-32 の音色設定](Docs/MIDI.md) · [C API](Sources/NeiroCore/include/NeiroCore.h) · [NP2A 接続例](Examples/NP2A/)

MIDI の解釈、テンポ計算、SF2 の読み込み、波形合成、エフェクトを Swift と C++17 で実装しています。`MIDIPlayer` は AVAudioEngine で再生します。`MIDIRenderer` と `Synthesizer` は音声デバイスを開かずに使えます。サードパーティーのライブラリへの依存はありません。

**音源は同梱しません。** 手元の展開済み `.sf2` を選んでください。自動ダウンロードや音源のアップロードは行いません。音源の利用条件は各ファイルに従ってください。

## iPhone・iPad で試す

Xcode の iOS アプリに下記の `NeiroKit` プロダクトを追加し、[SoundFontPlayerView.swift](Examples/iOS/SoundFontPlayerView.swift) をターゲットに入れます。`WindowGroup { SoundFontPlayerView() }` で「ファイル」から音源と曲を選んで再生できます。音声セッションの設定はアプリが管理します。[ブックマーク、割り込み、実機での確認手順](Examples/iOS/) も参照してください。

## Mac で試す

macOS 13 以降と Swift 6.2 以降を使用します。アプリと XCFramework のビルドには Xcode が必要です。

```sh
git clone https://github.com/shunnag/NeiroKit.git
cd NeiroKit
Scripts/build-player.sh
open .build/NeiroPlayer.app
```

1. **SoundFont を追加**（⇧⌘O）で 1 個以上の `.sf2` を選択します。`.7z` や `.zip` は先に展開してください。
2. サイドバーで音源を選びます。名前、バンク番号、プログラム番号で音色を検索し、ダブルクリックで試聴できます。
3. **MIDI 音色設定**（スライダーのボタン）で初期モードを選べます。初代 SC-55 向けの曲は「SC-55（初代）」、初期化メッセージのない XG 曲は「XG」、MT-32 向けの曲は「MT-32・CM-32L」を試してください。「追加」で特定の音色を試聴して差し替えられます。
4. **MIDI を開く**（⌘O）で `.mid` または `.midi` を選び、スペースキーで再生・一時停止します。曲中の音色は MIDI のプログラムチェンジに従います。

アプリはブックマーク、選択中の音源 ID、音源別の MIDI 設定を Mac に保存します。音源の切り替え時は再生を停止します。一覧から外すとその音源の設定が消え、元ファイルは残ります。音源を差し替えるときは、必要な設定を JSON に書き出し、再生を止めて一覧から外してください。

### コマンドライン

```sh
swift run -c release neiro inspect "/path/to/bank.sf2"
swift run -c release neiro probe   "/path/to/bank.sf2"
swift run -c release neiro resolve "/path/to/bank.sf2" 0 64 33 --profile xg
swift run -c release neiro resolve "/path/to/bank.sf2" 0 0 68 --profile mt32
swift run -c release neiro play    "/path/to/bank.sf2" "/path/to/song.mid"
swift run -c release neiro render  "/path/to/bank.sf2" "/path/to/song.mid" "/path/to/new.wav"
swift run -c release neiro make-test-bank "/path/to/new.sf2"
swift run -c release neiro make-test-bank "/path/to/other.sf2" --name "Bank B"
```

`inspect` は音色一覧を表示します。`probe` は既定の楽器で短い和音を合成し、スピーカーを使わずピークと実効値を表示します。`render` は 48 kHz、16 ビットのステレオ WAV を作成し、既存のファイルは上書きしません。

`resolve` は CC0、CC32、PC の順に 0〜127 を受け取り、実際の SF2 の番号と選択理由を表示します。`probe`、`resolve`、`play`、`render` には `--profile` と `--map` を指定できます。[音色マップと欠番処理](Docs/MIDI.md) と [JSON 設定例](Examples/Mappings/Custom.json) を参照してください。

## プロジェクトに追加する

### Swift Package Manager

Swift 6.2 以降を使い、`Package.swift` の `dependencies` にパッケージを追加します。ライブラリ製品は macOS・iOS 共通です。`NeiroPlayer` と CLI の `neiro` は Mac 用です。

```swift
.package(url: "https://github.com/shunnag/NeiroKit.git", from: "0.5.1")
```

ホストのターゲットに必要なプロダクトを指定します。

| プロダクト | 用途 |
| --- | --- |
| `.product(name: "NeiroKit", package: "NeiroKit")` | Swift からのファイル再生、音源管理、PCM 合成 |
| `.product(name: "NeiroCore", package: "NeiroKit")` | C／C++ からの逐次 MIDI 入力とミキサーへの加算 |
| `.product(name: "NeiroTestSupport", package: "NeiroKit")` | テスト専用の正弦波 SF2 生成 |

外部ファイルを使う場合の読み込み方式、エラーの分類、無音での時間送り、ミキサーの基準レベル、テスト音源の生成方法は [アプリへの組み込み](Docs/Host.md) にまとめています。

### Xcode 用 XCFramework

```sh
Scripts/build-xcframework.sh
```

生成された `.build/NeiroKit.xcframework` を Xcode のターゲットに追加し、アプリ側で **Embed & Sign** を選びます。macOS（arm64・x86_64）、iOS 実機（arm64）、iOS Simulator（arm64・x86_64）の 3 種類を含みます。Swift は `import NeiroKit`、C は `#include <NeiroKit/NeiroCore.h>` で使えます。SwiftPM 版と XCFramework 版は同じターゲットに重複してリンクしないでください。

## Swift から再生する

```swift
import Foundation
import NeiroKit

@MainActor
func play(songURL: URL, bankURL: URL) async throws {
    let bank = try SoundFont(url: bankURL)
    let song = try MIDIFile(contentsOf: songURL)
    let player = MIDIPlayer()
    let settings = MIDIConfiguration(profile: .automatic)
    try await player.play(song, soundFont: bank, configuration: settings)
}
```

`play` は曲の終了または停止まで待ちます。音量調整、一時停止、再開、停止には同じ `MIDIPlayer` を保持して `volume`、`pause()`、`resume()`、`stop()` を使います。`state`、`currentTime`、`duration` を SwiftUI から監視できます。大きなファイルの解析は UI スレッドの外で行うと、読み込み中も操作できます。

### 追加した音源を次回も開く

`SoundFontReference` は `Codable` に対応し、複数の参照をアプリのローカル設定に保存できます。iOS はファイル選択画面から受け取った URL をそのまま渡します。サンドボックス付きの Mac アプリでは読み取り専用の参照を作成します。

```swift
#if os(macOS)
var entry = try SoundFontReference(url: selectedURL, securityScoped: true)
#else
var entry = try SoundFontReference(url: selectedURL)
#endif
let bank = try entry.open()
let saved = try JSONEncoder().encode(entry)
```

`open()` は古くなったブックマークを更新するので、更新後の値を保存してください。Mac では [Apple のファイルアクセス設定](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox) を確認してください。サンドボックスを使わない場合は `securityScoped` を省略できます。実装例は [NeiroPlayer の音源管理](Sources/NeiroPlayer/Library.swift) にあります。

### MIDI バイト列を合成する

```swift
let synth = try Synthesizer(soundFont: bank, sampleRate: 48_000)
synth.send([0xC0, 0])           // 1 チャンネル目の音色
synth.send([0x90, 60, 100])     // C4 を発音
let pcm = synth.render(frames: 24_000)
synth.send([0x80, 60, 0])       // 離鍵
let tail = synth.render(frames: 48_000)
```

配列で受け取る PCM は左右交互の Float32 です。入力元が既存のメモリを持っている場合は `send(_:port:)` に `UnsafeBufferPointer<UInt8>` を渡せます。呼び出し中にバイト列を処理します。`MIDIRenderer` は MIDI ファイル中のイベントをサンプル位置に合わせて合成します。`writeWave(to:)` で曲全体を書き出せます。

### 演奏設定を保存する

```swift
let state = try synth.snapshot()
// 後から同じシンセや別のシンセに読み込めます。
try synth.restore(state)
```

音色、コントローラー、エフェクトの設定や受信途中のメッセージを保存できます。発音中のノートと残響は復元時に消えます。シーケンサーの再生位置はアプリ側で保存します。[C の使用例と保存形式](Docs/Host.md#演奏設定の保存と復元) も参照してください。

### 自分のアプリのミキサーに渡す

`AVAudioPCMBuffer` を使う場合、サンプルレートが一致するステレオ Float32 のバッファを用意します。左右別・左右交互のどちらの配置でも使えます。

```swift
import AVFAudio
import NeiroKit

func nextBlock(_ renderer: MIDIRenderer, into buffer: AVAudioPCMBuffer) throws -> Bool {
    try renderer.render(into: buffer) > 0
}
```

1 回で最大 `frameCapacity` フレームを合成し、実際の長さを `frameLength` に設定します。曲の最後のブロックは短くなることがあります。上の関数が `false` を返したら終了です。再生中のバッファは使い終わってから再利用してください。

| 操作 | Swift | C |
| --- | --- | --- |
| 左右交互に出力 | `render(into:)` | `neiro_synth_render` |
| 左右を別々に出力 | `render(left:right:)` | `neiro_synth_render_planar` |
| 左右交互の信号に加算 | `mix(into:)` | `neiro_synth_mix_f32` |
| 左右別の信号に加算 | `mix(left:right:)` | `neiro_synth_mix_planar` |

加算は `Synthesizer` で行います。`AVAudioPCMBuffer` への加算では、既存の `frameLength` だけが対象です。生の Float32 出力は ±1 を超える場合があるので、最終出力の音量はアプリ側で調整してください。

## C から使う

SwiftPM の `NeiroCore` に依存する C ターゲットでは `#include <NeiroCore.h>` を使います。1 バイトずつの入力に対応し、ランニングステータスやシステムリアルタイムの挿入も処理します。

```c
#include <NeiroCore.h>

NeiroSynth *open_midi(const char *path, unsigned rate, NeiroErrorInfo *info) {
    NeiroBank *bank = neiro_bank_open_ex(path, NEIRO_BANK_MAPPED, info);
    if (!bank) return NULL;
    NeiroSynth *synth = neiro_synth_create_ex(bank, rate, 256, info);
    neiro_bank_free(bank);
    return synth;
}

void write_midi(NeiroSynth *synth, uint8_t byte) {
    neiro_synth_write(synth, byte);
}

void mix_audio(NeiroSynth *synth, int32_t *stereo, size_t frames) {
    neiro_synth_mix_i32(synth, stereo, frames);
}
```

音源を開けなかった場合は `info->code` から表示文を選べます。マップ中のファイルは変更しないでください。すでに開いたファイル記述子を渡す場合は [組み込みガイド](Docs/Host.md) の `neiro_bank_open_fd` を使えます。

MIDI 入力の時刻までの音声を合成してから、その入力をシンセに渡します。終了時に `neiro_synth_free` で解放します。上の例は 16 ビット PCM を基準にした 32 ビット整数のミキサー向けです。[NP2A 接続例と検証手順](Examples/NP2A/) では MPU-98II と既存のミキサーを使った実装を確認できます。

## 対応範囲

| 項目 | 実装内容 |
| --- | --- |
| MIDI ファイル | SMF 形式 0・1、複数トラック、MIDI Port（FF 21）、テンポ変更、PPQ・SMPTE、SysEx の継続 |
| MIDI ストリーム | A／B 各 16 チャンネル、32 パート、ピッチベンド、RPN・NRPN、ペダル、ポルタメント、アフタータッチ |
| MT-32・CM-32L・CM-64 の LA 部 | 専用バンクと GM 代替音色、リズムと効果音、受信チャンネル、12 半音のベンド幅、音量とリバーブ。転送音色は無視します。[対応範囲](Docs/MIDI.md#mt-32cm-32lcm-64) |
| GM・GS・XG | モード変更、SC-55・SC-88・SC-88Pro・XG の音色選択、効果音、ドラムの共有とキー別編集、主要なマスター／パート設定、SF2 ごとの上書き |
| SoundFont | 非圧縮 SF2 の 16／24 ビット PCM、プリセットと楽器のゾーン、ループ、エンベロープ、LFO、フィルター、主要なモジュレーター、排他クラス |
| 合成 | 32 タップの帯域制限付き補間、コーラス、リバーブ、GS ディレイ、XG Variation のディレイ 4 種。既定 256 ボイス、最大 1,024 ボイス。重なったサンプルは別々に数えます |
| 出力 | AVAudioEngine、AVAudioPCMBuffer、Float32 ステレオ（左右別・左右交互）、Int32 ミキサー、PCM WAV |

SF3、DLS、圧縮アーカイブの直接再生、SMF 形式 2、外部 MIDI デバイスの列挙・入力には未対応です。音色は選択した SF2 に依存します。GS／XG の全パラメーター、機種ごとのエフェクトや音源ハードウェアの完全な再現は対象外です。

`SoundFont` は複数のシンセで共有できます。`Synthesizer` と `MIDIRenderer` はそれぞれ 1 本の直列実行経路で操作してください。既定のメモリマップでは、使用中の SF2 を直接書き換えたり切り詰めたりしないでください。`SoundFont(url: url, storage: .copy)` は全体をメモリに読み込み、開いた後は元ファイルを解放します。合成はハードウェアのリアルタイムコールバックの外で行います。プレーヤーと WAV 出力にはステレオリミッターがあります。生の PCM はホスト側で音量調整できるようにヘッドルームを保持します。

## テスト

```sh
swift test
swift test -c release
Scripts/test-ios.sh --build-only
Scripts/test-ios.sh --simulator
```

通常のテストと GitHub Actions は波形と MIDI をメモリ上で生成します。追加のローカル検証は環境変数で個別に有効にできます。

```sh
NEIRO_SF2="/path/to/bank.sf2" \
NEIRO_NP2_ROOT="$HOME/Github/NP2_mac" \
NEIRO_AUDIO_TEST=1 \
swift test -c release
```

`NEIRO_SF2` は各プリセットに代表的なキーとベロシティを送り、有限の音声が得られるか検査します。特殊な鍵域や意図的な無音のプリセットでは検査に失敗することがあります。`NEIRO_AUDIO_TEST` はアプリ側を消音して実際の出力デバイスで再生と停止を検証します。音色の主観的な評価は含みません。

## ライセンスと資料

NeiroKit のコードは [MIT](LICENSE) です。実装時には [SoundFont 2.04 技術仕様](https://www.synthfont.com/sfspec24.pdf) と [MIDI Association の Standard MIDI Files 資料](https://midi.org/standard-midi-files) を参照しました。外部の音源、楽曲、ホスト側のソフトウェアにはそれぞれの利用条件が適用されます。
