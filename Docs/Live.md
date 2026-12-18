# MIDI キーボードで演奏する

[導入](../README.md) · [SwiftUI の演奏画面](../Examples/Live/) · [iOS アプリの作り方](../Examples/iOS/) · [C API](../Sources/NeiroCore/include/NeiroCore.h) · [English](English.md#live-performance)

`LiveInstrument` は macOS 15・iOS 18 以降で使える低遅延の演奏用シンセです。選んだ音色の波形を演奏前に展開し、出力側が要求したフレームだけを合成します。音声セッション・接続する機器・バッファの設定はアプリで決めます。

| やりたいこと | 使う API |
| --- | --- |
| USB 鍵盤や仮想 MIDI 入力で弾く | `LiveInstrument.makeMIDIInputPort` と `makeSourceNode` |
| アプリが持っている入力を渡す | `send` でメッセージを 1 件ずつ、または `receive` で MIDI 1.0 の `MIDIEventList` を渡す |
| 既存のミキサーに合わせて発音する | `LiveInstrument.render` または `neiro_live_render_planar` |
| MIDI ファイルを先読みして再生する | `MIDIPlayer`、`MIDIRenderer` |
| ランニングステータスやエミュレーターの仮想時刻を使う | 直列に操作する `Synthesizer` または `NeiroSynth`。詳しくは[ホストガイド](Host.md) |

## まず弾いてみる

Mac では [NeiroPlayer](../README.md#mac-で試す) に手元の SF2 を追加し、音色を選んで **演奏** を押します。画面の鍵盤をクリックすると、A W S E D F T G Y H U J K でドから 1 オクターブ上のドまで弾けます。iPhone と iPad では複数の指で和音を弾けます。横向きで設定が隠れる場合は縦向きで音源やバッファを選んでください。

**MIDI 入力** で機器を選ぶまで外部入力には接続しません。機器と画面の鍵盤には別のポートを使います。音が止まらないときは **全消音** を押します。音色名のボタンから別の音色を検索できます。音色の切り替え時には演奏を停止し、選んだ音色だけを準備し直します。

## アプリで音声グラフを作る

アプリで音声出力を有効にし、実際の出力レートを確認してから楽器を作ります。次の例は SF2 のバンク 0・プログラム 0 を選びます。別の音色は `font.presets` で選んだ番号に置き換えてください。

```swift
import AVFAudio
import CoreMIDI
import Foundation
import NeiroKit

@MainActor
func startInstrument(url: URL) async throws -> (AVAudioEngine, LiveInstrument) {
    let graph = AVAudioEngine()
    let output = graph.outputNode.outputFormat(forBus: 0)
    let rate = output.sampleRate
    guard rate > 0, output.channelCount > 0 else {
        throw NeiroError.output("No audio output")
    }
    let live = try await Task.detached(priority: .userInitiated) {
        let font = try SoundFont(url: url)
        return try LiveInstrument(soundFont: font, preset: .init(bank: 0, program: 0),
                                  sampleRate: rate, polyphony: 64, trimDefaultDelay: true)
    }.value
    try Task.checkCancellation()
    let node = live.makeSourceNode(limiting: true)
    graph.attach(node)
    graph.connect(node, to: graph.mainMixerNode, format: live.audioFormat)
    graph.prepare()
    try graph.start()
    return (graph, live)
}
```

返された `graph` と `live` を演奏中は保持します。上の例に MIDI クライアントは不要です。アプリのボタンでも、押したときに `live.send(0x90, 60, 106)`、離したときに `live.send(0x80, 60)` を呼べば演奏できます。接続時には `live.audioFormat` を指定します。接続前にノードから得た形式が実際のレートと一致するとは限りません。

`limiting: true` はステレオ左右に同じゲインをかけ、ピークを抑えます。先読みはなく、ゲインは約 80 ms の時定数で戻ります。既定は `false` です。生の Float32 は ±1 を超えることがあるので、ほかの音と混ぜるアプリでは最終出力で音量を管理してください。

### Core MIDI を接続する

ホストが所有する `MIDIClientRef` とユーザーが選んだ入力元を渡します。入力ポート内のコールバックから直接イベントを渡すため、アプリのメインスレッドや描画周期を経由しません。

```swift
func connect(_ live: LiveInstrument, client: MIDIClientRef,
             source: MIDIEndpointRef) throws -> MIDIPortRef {
    let port = try live.makeMIDIInputPort(client: client, name: "Keyboard", port: .a)
    let status = MIDIPortConnectSource(port, source, nil)
    guard status == noErr else {
        MIDIPortDispose(port)
        throw NeiroError.invalidMIDI("Core MIDI \(status)")
    }
    return port
}
```

- ポートと音声ノードはそれぞれ楽器を保持します。接続解除時は `MIDIPortDisconnectSource`、`MIDIPortDispose`、`live.panic()` の順で処理します。演奏を終えたら `graph.stop()` を呼び、アプリが作ったクライアントは利用者がいなくなった時点で `MIDIClientDispose` します。
- MIDI 1.0 のチャンネルボイスと SysEx7 を受け取れます。`.a` と `.b` は各 16 チャンネルです。`group:` は UMP の 0〜15 を指定し、省略時は全グループをそのポートに送ります。MIDI 2.0 のチャンネルボイスと SysEx8 は未対応です。
- すでに MIDI 1.0 の入力を受けている場合は、コールバック中に `live.receive(events)` を呼べます。引数のリストは呼び出し中だけ参照し、受理したチャンネルボイスと SysEx7 パケットの合計件数を返します。接続を二重にすると音も重複します。

[Performance.swift](../Examples/Live/Performance.swift) に入力機器の列挙、抜き差し、割り込み、音声グラフの破棄を含む実装があります。

## ライブ演奏で SysEx を送る

`LiveInstrument(prepared:sampleRate:)` で音色を切り替えられる楽器を作ると、ホストから GM・GS・XG の初期化、マスター音量やパート編集などの [SysEx](MIDI.md#演奏制御の対応範囲) を送れます。固定音色の楽器はプログラムチェンジと SysEx を無視します。

```swift
// 準備した音色を使い、XG System On の直後に同じ時刻で打鍵します。
func startXG(_ live: LiveInstrument, at time: UInt64) -> Bool {
    let reset: [UInt8] = [0xf0, 0x43, 0x10, 0x4c, 0, 0, 0x7e, 0, 0xf7]
    guard live.sendSystemExclusive(reset, at: time) else { return false }
    return live.send(0x90, 60, 110, at: time)
}
```

- `sendSystemExclusive` と C の `neiro_live_send_sysex` には、`F0`、1〜2,048 バイトの7ビットデータ、`F7` の順に1通ずつ渡します。呼び出し中にコピーします。コールバック内では用意した `UnsafeBufferPointer<UInt8>` または C のポインターを使います。フレーミングが不正な場合、固定音色の場合、入力キューが不足する場合は失敗します。戻り値は受理の成否です。機器 ID やパラメーターは処理時に判定します。たとえば [VL70-m の音色一括転送](https://data.yamaha.com/files/download/other_assets/7/314687/VL70mG2.pdf#page=32) は受信できますが、物理モデルの設定は SF2 には反映しません。
- 先頭と末尾を除く6バイトごとにキューを1件使用します。上の初期化では2件、最大長では342件です。1通分をまとめて確保し、同じ時刻の途中に別の送信元の入力は入りません。`panic()` は組み立て中のメッセージも破棄します。
- Core MIDI からは [UMP の SysEx7](https://amei.or.jp/midistandardcommittee/MIDI2.0/MIDI2.0-DOCS/M2-104-UM_v1-0_UMP_and_MIDI_2-0_Protocol_Specification.pdf#page=36) をポートとグループ別に組み立て、最後のパケットの時刻で反映します。システムリアルタイムやタイミング情報は途中に挟めます。同じグループのチャンネルボイスなどで中断した場合や、長さが上限を超えた場合は途中のデータを捨てます。同一グループに複数機器の SysEx が重なる場合は、別のポートに分けてください。

## 時刻とスレッド

`live.send(0x90, 60, 106, port: .a, at: t)` の `t` は Core MIDI の `MIDITimeStamp` と同じホストクロックの tick 値です。秒やナノ秒の数値をそのまま渡さないでください。`0` は次の処理機会に発音します。受信済みの時刻付きパケットは、本来のタイムスタンプを保って渡せます。

音声ノードは各ブロックの先頭の `mHostTime` を使います。すでに過ぎたイベントは先頭に寄せ、未来のイベントは該当ブロック内で最も近いサンプル位置に反映します。レンダー開始後に到着した入力は次のブロックで処理します。同じタイムスタンプのイベントは入力順に適用します。時刻順に届いたイベントは先頭から取り出し、それ以前の時刻の入力が届いたときなどに残りを最小ヒープとして扱います。離鍵と再打鍵の順序、ペダルの状態を保ちます。

独自のミキサーでは、事前に確保した左右の Float32 バッファに直接書き込めます。

```swift
func fill(_ live: LiveInstrument, left: UnsafeMutableBufferPointer<Float>,
          right: UnsafeMutableBufferPointer<Float>, firstFrameHostTime: UInt64) {
    live.render(left: left, right: right, at: firstFrameHostTime)
}
```

- `at:` は先頭フレームの出力時刻を渡します。`0` でレンダーすると時刻指定を使わずに待機中のイベントも処理します。左右のフレーム数をそろえてください。左右交互の出力には `render(into:at:)` を使います。
- 入力は複数スレッドから送れます。出力は 1 楽器につき 1 系統とし、`makeSourceNode` と手動レンダーを並行して使わないでください。準備した音色のデータは別々の楽器から共有できます。
- 受信キューと時刻待ちキューは各 1,024 件です。長い曲の全イベントをまとめて投入する用途には `MIDIRenderer` を使ってください。入力あふれは `overruns` に記録され、自動で全消音し、離鍵の欠落による鳴り続けを防ぎます。`send` は不正なメッセージや受信キュー超過で `false` を返します。
- `panic()` は次の空でないレンダーで待機イベント、発音、残響を破棄し、チャンネルとコントローラーを初期状態に戻します。楽器の固定音色は維持します。切断時や演奏をやり直すときに使います。
- ライブ演奏では Release ビルドを使用します。選択した波形の展開、補間係数の計算、発音用メモリの確保は初期化時に済ませます。入力キューは Swift の `Synchronization.Atomic` を使います。演奏中のコールバックから SF2 のファイルを読む処理やヒープ確保、ロック待ちを省いています。
- [`Scripts/check-realtime.sh`](../Scripts/check-realtime.sh) は macOS、iOS、シミュレータの各アーキテクチャで最適化後の LLVM IR を調べます。Objective-C のコールバックから Swift の呼び出し先までたどり、間接呼び出し、参照カウント操作、許可していない外部関数の呼び出しを検出します。対応する Clang では関数の `nonblocking` 属性も検査します。ホスト側のコードや OS のスケジュールを含めた時間の保証はありません。

## 音色とメモリ

`LiveInstrument(soundFont:preset:sampleRate:)` は全チャンネルを指定の音色に固定します。プログラムチェンジでは切り替わりません。演奏中のプログラムチェンジが必要な場合は次のように、使う音色をすべて先に選びます。

```swift
func prepareBand(_ font: SoundFont, rate: Double) throws -> LiveInstrument {
    let ready = try font.preparing([
        .init(bank: 0, program: 0),
        .init(bank: 0, program: 32),
        .init(bank: 128, program: 0)
    ], maximumSampleBytes: 96 * 1024 * 1024)
    return try LiveInstrument(prepared: ready, sampleRate: rate, configuration: .init(profile: .gm))
}
```

再生する曲が決まっている場合は、曲と同じ設定を使って必要な音色を調べられます。走査と PCM の展開は音声コールバックの外で実行してください。

```swift
func prepareSong(_ file: MIDIFile, font: SoundFont, rate: Double) throws -> LiveInstrument {
    let config = MIDIConfiguration(profile: .automatic)
    let ready = try font.preparing(for: file, configuration: config,
                                   maximumSampleBytes: 256 * 1024 * 1024)
    return try LiveInstrument(prepared: ready, sampleRate: rate, configuration: config)
}
```

`font.requiredPresets(for:configuration:)` は同じ走査でアドレスの一覧を返します。初期音色、規則の参照先、PC と SysEx で選んだ音色、ノートごとに使う別のキットを含みます。鍵盤で追加演奏する音色があればこの一覧に加えてから `preparing(_:maximumSampleBytes:)` を呼びます。音色の準備だけでは曲は始まりません。実際のメッセージと時刻はホストが送ります。

C では走査専用のシンセを作り、`neiro_bank_preset_count` 個のバイトをゼロで初期化します。`neiro_synth_scan_presets` にまず `NULL, 0` の入力を渡し、次に演奏と同じ順番で各ポートの MIDI バイトを渡します。1 が立ったインデックスを `neiro_bank_preset` で調べて `neiro_bank_prepare` に渡してください。走査はシンセの MIDI 状態を進めます。

GS と XG の音色を収めた SF2 では、元のバンクの判定情報を引き継ぎます。たとえば、SC-88 の音色を別の番号のピアノで再生する場合は、`Synthesizer.selection(channel:)` の `target` が示すプリセットだけを準備できます。判定に使ったほかの音色の波形は不要です。

指定したプリセットが元の SF2 に存在しない場合は準備に失敗します。準備したバンクに含まれる音色だけが音色検索や代替の対象です。演奏中に足りない音色をディスクから追加読み込みすることはありません。[音色マップ](MIDI.md) で使う代替先も準備に含めてください。

デコード後の PCM は共有範囲を一度だけ保持します。`maximumSampleBytes` は既定で 64 MiB です。`preparedSampleBytes` で実際の PCM 容量を確認できます。メタデータ、エフェクト、ボイス用領域、展開前の SF2 はこの上限に含みません。上限を超えると初期化エラーになります。リリース中の音や重なったレイヤーも 1 ボイスずつ使うため、既定の 64 ボイスで足りないときは `polyphony` を増やしてください。

### C / C++ のホスト

```c
#include <NeiroCore.h>

NeiroLive *instrument(NeiroBank *bank, double rate, NeiroErrorInfo *error) {
    NeiroPresetAddress piano = {0, 0};
    NeiroBank *ready = neiro_bank_prepare(bank, &piano, 1, 64u * 1024u * 1024u, error);
    if (!ready) return NULL;
    NeiroSynth *synth = neiro_synth_create_ex(ready, rate, 64, error);
    neiro_bank_free(ready);
    if (!synth) return NULL;
    NeiroLive *live = neiro_live_create_ex(synth, &piano, NEIRO_LIVE_TRIM_DEFAULT_DELAY, error);
    if (!live) neiro_synth_free(synth);
    return live;
}
```

成功時に `synth` の所有権が `live` に移ります。以降は `neiro_live_send(live, 0, 0x90, 60, 106, hostTime)` と `neiro_live_render_planar(live, left, right, frames, hostTime)` を使います。`hostTime` はそれぞれイベントと出力先頭の時刻です。入力元と出力先を停止し、コールバックが終了してから `neiro_live_free` で解放します。別の所有者が必要なら、接続時に `neiro_live_retain` し、所有者ごとに 1 回解放します。作成に失敗した場合は呼び出し元が `synth` を解放します。

## レイテンシを調整する

1. まず有線の出力と標準バッファで動作を確認します。鍵盤画面には実際のコールバック長と時間を表示します。`live.lastRenderFrameCount` は最初の処理が終わるまでは 0 です。
2. まず 128 フレームを試し、安定していれば 64 フレームを試します。48 kHz の 64 フレームは約 1.33 ms、96 kHz では約 0.67 ms です。これは 1 ブロックの長さです。入力機器、転送、次のコールバックまでの待ち時間、出力機器、音色の立ち上がりも遅延に含まれます。
3. SF2 の既定の遅延を省いてよいときは `trimDefaultDelay: true` を使います。API の既定値は `false`、演奏画面では有効です。鍵ごとに最も早い音量エンベロープの遅延が標準の −12,000 timecents（1/1,024 秒）相当なら、そのフレーム数を全レイヤーから一緒に除きます。明示的なゼロ遅延、全層がさらに遅い音色、波形自体の無音、アタックの長さはそのままです。オリジナルのタイミングを優先する場合は無効にします。
4. 音が途切れた場合はバッファを戻し、同時発音数と出力経路を見直します。`overruns` は MIDI キュー超過の件数で、オーディオの処理時間超過は別に測定します。

**macOS** のバッファ変更は他のアプリに影響し得ます。演奏画面の **標準** は変更を行いません。短い設定を選んだときだけ元の値を記憶し、停止時に同じ機器がその値を使っていれば復元を試みます。別のアプリがその後変更した値は上書きしません。異常終了時は復元できないことがあります。

**iOS** ではホスト側で `AVAudioSession` のカテゴリを選び、アクティブ化の前に [希望する入出力バッファ時間](https://developer.apple.com/documentation/avfaudio/avaudiosession/setpreferrediobufferduration%28_%3A%29) を設定します。アクティブ化後に実際の `sampleRate` と `ioBufferDuration` を読み直してください。機器やほかのアプリの状況によって異なる値になることがあります。[Apple の設定手順](https://developer.apple.com/library/archive/qa/qa1631/_index.html) と [サンプルの設定コード](../Examples/Live/OutputBuffer.swift) を参照してください。経路変更や割り込みの後は、出力を再確認してから音声グラフを組み直します。

## 実曲でライブ入力を検査する

```sh
swift run -c release neiro verify-live /path/to/bank.sf2 /path/to/song.mid --profile xg --polyphony 64
```

`MIDIRenderer` で元の SF2 を使った出力と、曲に必要な音色を事前展開した `LiveInstrument` に各イベントを時刻付きで渡した出力を比較します。音源と曲はローカルのものを使います。音声機器は開かず、録音も保存しません。48 kHz、遅延の省略なしで比較します。`--polyphony` は SF2 レイヤー数の上限で、1〜1,024、既定は 256 です。上の例では `LiveInstrument` の既定と同じ 64 にそろえています。実際に使う上限で [パートの予約](MIDI.md#同時発音数と予約)や、音の重なり方を確認してください。31〜1,024 フレームでブロック長を変えながら、両チャンネルの Float32 ビット列を照合します。

- `frames` は曲末までのフレーム数です。曲末ちょうどのメッセージ、プレイヤーが追加する全離鍵とその残響は含みません。`messages` は比較中に投入した件数、`sysex` はそのうちの SysEx 件数です。
- `diff=0`、`first=-1`、`overruns=0` なら出力差とキュー超過はありません。`peak=0` は両者が一致していても無音です。音色や音響の実機との近さ、機器までの伝送遅延は別の指標です。
- 1イベントに収まったチャンネルボイスまたは SysEx の曲を対象とします。分割された SysEx を含む SMF は通常の `play` や `render` で再生できます。展開する PCM は 512 MiB までです。合成に必要な音色が揃わない場合や割り当てに差がある場合は、`resolve` や `check-gm` も使って調べられます。

## 測定を再現する

Mac でリポジトリのルートから実行します。無指定では一時ディレクトリに正弦波の SF2 を生成して使い、デバイスを開きません。`--bank` で手元のバンク 0・プログラム 0 のある SF2 を選べます。録音は保存しません。

```sh
Scripts/benchmark.sh
Scripts/benchmark.sh --bank "/path/to/bank.sf2" --compare --all-presets
Scripts/benchmark.sh --frames 128 --seconds 8
Scripts/benchmark.sh --suite --compare --all-presets --seconds 1 --notes 32
Scripts/benchmark.sh --metal
```

- `--suite` は通常の合成、連続制御、ライブ演奏、XG、GS、パンとエフェクトの送り、打鍵時の測定をまとめて実行します。各版のエンジンは一度だけコンパイルします。`--notes` は打鍵時の試行数、`--seconds` は再生時間、`--all-presets` は全プリセットの照合を指定します。CI では短い条件で実行します。
- 0.15.0 の `--compare` は、既定で Git タグ `0.14.0` を使います。同じ Xcode のツールチェーンで旧版、現行版、事前展開版を比較します。48 kHz で最初の和音の処理時間と、その後のブロックの p50・p95・p99・最大値を µs で表示します。`load_pct` は 1 コア分の時間枠に占める処理時間の比率です。`keys` は最初に押した鍵数、`voices` は最初のブロック直後のボイス数です。減衰や波形終端で途中から発音数が減ることがあります。
- 発音開始も含めた PCM ハッシュが一致しないと終了コードが失敗になります。`--all-presets` は全音色に同一の演奏を与え、32・64・128・49 フレームを交互に使って比較します。展開する PCM の上限はこのテストでは 1 音色あたり 256 MiB です。ハッシュは同一アーキテクチャ・コンパイラ・音源・試験条件で比較してください。
- `--compare-timing` は版をまたぐ波形ハッシュの違いを数えます。イベント数や発音開始フレームなどの違いはエラーになります。現行版での通常読み込みと事前展開の波形は引き続き一致が必要です。
- 0.15.0 の [SF2 の変調の修正](Host.md#sf2-のベロシティとパン)により、2.01 の音源や独自のパン設定を持つ音色では、0.14.0 から波形が変わる場合があります。検出しきい値に達するフレームが変わると `--compare-timing` も失敗します。
- 高速化だけを比較する場合は、補正を適用して高速化を加える前のコミットを指定できます。`--compare` または `--compare-timing` に `--against コミットID` を加えます。7〜40 桁の 16 進表記で、手元の Git 履歴にある信頼できる版を指定してください。その版のビルドスクリプトとコードを実行します。0.15.0 なら、`Scripts/benchmark.sh --mixer-cpu --compare --against dee3ea802f80 --bank /path/to/bank.sf2` で[補正済みの版](https://github.com/shunnag/NeiroKit/commit/dee3ea802f8079e35d7f5c2c40acc968ceb33219)と波形まで比較できます。
- `controllers` は 96 kHz・64 フレームでピッチベンド、アフタータッチ、モジュレーション、エクスプレッションを読み込んだ後のレンダーを測ります。`events` が正なら同時刻、負なら 1 ブロック内に等間隔で配置します。別途ペダル操作も加えます。`events=256` は同じ時刻に大量の制御メッセージが届いた場合の負荷試験です。`--compare` は同じメッセージ列を 0.14.0 と現行版に送り、出力ハッシュとキュー超過数も照合します。
- `--metal` は Apple Silicon で 32 タップの補間計算を切り出し、CPU SIMD、GPU 実行時間、コマンド作成から GPU 完了を待つまでの時間を個別に測ります。合成器全体を GPU 化した比較ではありません。短いブロックを出力直前に作るライブ経路では、GPU への送信や完了待ちを挟まずに CPU で合成します。

### ライブ演奏の CPU 時間と発音位置

0.6.1 では空きボイスの探索や使っていないエフェクトへの送信を減らし、Apple Silicon では補間とフィルター処理を組み合わせます。処理をまとめる範囲は、ホストが要求した音声と次の MIDI イベントまでです。バッファの追加、先読み、補間タップ数の削減はありません。アプリ側の設定はそのまま使えます。

```sh
Scripts/benchmark.sh --live-cpu --compare --frames 64 --seconds 8 --bank "/path/to/bank.sf2"
```

この比較には既定で手元の Git タグ `0.14.0` を使います。現行版のみを測る場合は `--compare` を、生成した正弦波で試す場合は `--bank` とパスを省きます。出力機器は開きません。

48・96 kHz で、待機、単音、ペダル付きの8鍵、連続操作、連続操作とエフェクト、64鍵の和音を順に測ります。両版ともバンク0・プログラム0を事前展開し、最大64ボイスで `trimDefaultDelay` を有効にします。実際の発音数は音色のレイヤーや減衰により変わります。

波形ハッシュの違いを許容して、入力データや発音開始位置を比較するには `--compare-timing` を付けます。

```sh
Scripts/benchmark.sh --live-cpu --compare-timing --frames 64 --seconds 8 --bank "/path/to/bank.sf2"
```

比較対象は既定でタグ `0.14.0` です。レート、フレーム数、ケース、ブロック数、MIDI 件数、発音開始フレームのいずれかが違うと失敗します。両版の波形ハッシュはそのまま表示します。波形の一致が必要な場合は従来の `--compare` を使ってください。

### 打鍵時の処理時間を測る

```sh
Scripts/benchmark.sh --note-on --compare --frames 64 --notes 500 --bank "/path/to/bank.sf2"
```

[Swift の打鍵試験](../Benchmarks/Attacks.swift)は 48・96 kHz、最大 64 ボイスで、バンク 0 のプログラム 0 を事前展開し、`trimDefaultDelay` を有効にします。`--notes` は各条件の反復回数です。初めの 16 回は集計から除きます。`--compare` を付けると既定でタグ `0.14.0` と発音開始フレーム、最初のブロックの PCM ハッシュを照合します。

| 条件 | 測定する打鍵 | 直前の操作 |
| --- | ---: | --- |
| `single` | 1 鍵 | 消音 |
| `chord` | 8 鍵 | 消音 |
| `cluster` | 32 鍵 | 消音 |
| `held` | 8 鍵 | 64 鍵を押したまま 1 ブロック合成 |
| `releasing` | 8 鍵 | 上記の 64 鍵を離してさらに 1 ブロック合成 |

- `p50_us`、`p95_us`、`p99_us`、`max_us` は、Note On が届いた最初のブロックの合成にかかった実時間です。単位は µs です。`send_render_p99_us` には入力キューへの書き込みも含めます。音色の準備や先行する鍵の処理は除きます。
- `onset_frame` は最後の試行で振幅が最初に 0.000001 に達した位置です。先行音と区別できない 2 条件は `-1` とします。`late` は合成の実時間が 1 ブロックの長さを超えた回数で、スレッドの実行待ちも含みます。音声デバイスは開きません。

#### リセットと同時に打鍵したとき

```sh
Scripts/benchmark.sh --reset --compare --frames 64 --notes 500 --bank "/path/to/bank.sf2"
```

リバーブとコーラスに送った 8 鍵の和音を 1 ブロック合成し、次のブロックの先頭でパニック、GM System On、GS Reset、XG System On のいずれかと新しい打鍵をまとめて処理します。GS は SC-55 と SC-88Pro、XG は XG と XGlite の各設定で調べます。各設定で単音と 8 鍵を 48・96 kHz で測ります。さらに `xg-edited` では全 4 組のドラム設定で各 2 鍵のレベルや Note Off、EQ、ハイパスを計測前に変えます。通常の 24 条件にこの 4 条件を加えます。

`p50_us` などにはリセット処理とその直後の打鍵が入ります。`--compare` は発音位置と最初のブロックの波形ハッシュも照合します。`--suite` にもこの試験を含めます。デバイスの入出力や外部機器での初期化待ち時間は測りません。

#### 発音数の上限に達したとき

```sh
Scripts/benchmark.sh --saturation --compare-timing --frames 64 --notes 500 --bank "/path/to/bank.sf2"
```

XG と初代 SC-55 の各モードで、64 ボイスの楽器に 64 鍵を送った後、パート 1 に 8 鍵を追加したブロックを測ります。音源のレイヤー数や鍵域によって実際の発音数は変わります。`held`、`releasing` はパート 1 で保持中、離鍵後の条件です。`spread` は打楽器を除く 15 パートに順番に振り分け、`protected` はパート 1 以外の 14 パートで 1 鍵ずつ鳴らしてからパート 1 に 50 鍵を送ります。[予約による消音順](MIDI.md#同時発音数と予約)を変えた前後で負荷を比べられます。

前の音と重なるため全条件で `onset_frame` は `-1` です。`--compare-timing` は 0.14.0 とレート、フレーム数、条件、試行数、追加の鍵数、発音位置の欄を照合します。残る音が違う場合に備え、波形ハッシュを表示して比較の判定から外します。`--saturation --compare` では 0.14.0 と波形ハッシュまで照合します。`--suite --compare` も同じ検査を行います。

#### リセット後の最初の音（0.13.0 → 0.14.0）

音が鳴っている途中に初期化と打鍵をまとめて受けたときの合成時間を Apple M4 Max で測定しました。処理を始めるまでの待ち時間や機器の音声遅延は含みません。リセット時は未変更のパートを再利用します。残響はリセット前の音を読み出さず、次の演奏で必要な長さだけ音声がたまるまでは無音として扱います。

表は 1 組 500 回ずつ測った最初のブロックの合成時間です。各版の XCFramework で計測順を交互に入れ替えて 10 組測り、各組の p50 と p99 の中央値を載せました。単位は µs で、矢印の左が 0.13.0、右が 0.14.0 です。

| 96 kHz・64 フレーム | 222 プリセット p50 | p99 | 1,328 プリセット p50 | p99 |
| --- | ---: | ---: | ---: | ---: |
| 通常の 8 鍵 | 10.21 → 10.17 | 16.81 → 13.12 | 4.50 → 4.50 | 5.79 → 5.75 |
| GM 初期化と 1 鍵 | 9.69 → 2.58 | 12.46 → 3.33 | 8.92 → 1.88 | 11.56 → 2.44 |
| SC-88Pro 初期化と 1 鍵 | 9.71 → 2.62 | 12.58 → 3.40 | 9.02 → 1.92 | 11.62 → 2.52 |
| SC-88Pro 初期化と 8 鍵 | 18.31 → 11.25 | 26.08 → 16.04 | 12.75 → 5.58 | 16.42 → 7.15 |
| XG 初期化と 8 鍵 | 19.04 → 11.88 | 25.52 → 16.04 | 13.44 → 6.12 | 17.21 → 7.85 |
| XGlite 初期化と 8 鍵 | 18.52 → 11.25 | 24.10 → 14.46 | 12.83 → 5.56 | 16.38 → 7.15 |
| 設定変更後の XG 初期化と 8 鍵 | 19.25 → 11.92 | 24.83 → 15.42 | 13.60 → 6.17 | 17.52 → 7.94 |

次の表は 48 kHz と 96 kHz で 10 組の変化率の中央値を求め、さらに条件間で中央値を取ったものです。マイナスは短縮です。上の 4 行は実時間の p50、下の 3 行は 1 ブロック当たりのスレッド CPU 時間です。p99 はすべて実時間を使いました。連続制御は 96 kHz のみ、連続演奏の CPU 計測は待機を除いて通常と XG が 6 秒、GS が 2 秒です。

| 項目 | 条件数 | 222 プリセット | p99 | 1,328 プリセット | p99 |
| --- | ---: | ---: | ---: | ---: | ---: |
| 通常の打鍵 | 10 | -0.12% | +0.15% | +0.06% | -2.08% |
| 初期化と打鍵 | 28 | -52.70% | -53.34% | -62.98% | -62.77% |
| 発音上限での打鍵 | 16 | -0.16% | -1.76% | -0.26% | -0.69% |
| 連続制御 | 12 | +0.04% | +0.05% | 0.00% | +2.08% |
| 通常の演奏 | 10 | -0.16% | +1.14% | +0.29% | +1.94% |
| XG | 24 | -0.38% | -0.25% | +0.18% | 0.00% |
| GS 挿入とバイパス | 130 | +0.27% | +0.35% | +1.00% | +0.64% |

このベンチマークでは、最初の発音位置と波形ハッシュが両版で一致しました。初期化と打鍵は各版・各音源で 14 万回です。イベント送信を含む p99 の最大値は、222 プリセットで 33.42 → 24.71 µs、1,328 プリセットで 24.42 → 14.58 µs でした。

64 フレームの期限超過は、最初の XG 試験で 222 プリセットの 0.13.0 に 1 件、0.14.0 に 15 件ありました。各版の 1,755,000 ブロックのうち、新版の 14 件は 48 kHz の `xg-both` の初回 4,500 ブロックに集中し、その回の p99 は 214 µs、最大は 5,167 µs でした。1,328 プリセットの音源では全条件で超過 0 件でした。XG 以外の試験では両音源ともに超過 0 件でした。

再測定では実時間とスレッド CPU 時間を同時に記録しました。各版・各音源で XG を 1,755,000 ブロック、連続制御を 360,000 ブロックずつ調べ、期限超過はありませんでした。さらに超過があった 3 条件だけを 50 回ずつ測り、各版・各音源 1,125,000 ブロックで超過は 0 件でした。計測を追加すると実行条件が変わるため、初回の超過の原因や実出力での音切れの頻度までは判断できません。

#### 打鍵直後と連続演奏の負荷（0.12.0 → 0.13.0）

Apple M4 Max で各版の XCFramework を使い、先に測る版を交互に入れ替えて 10 組測定しました。表は 96 kHz・64 フレームで、1 条件 500 回ずつの中央値と 99 パーセンタイルを各組で求め、その中央値を取ったものです。旧が 0.12.0、新が 0.13.0 です。単位は µs、対象は最初のブロックを合成する時間です。`protected` は 15 パートの 64 鍵に続けて 8 鍵を足す条件です。

| 音源 | 打鍵 | 旧 p50 | 新 p50 | 旧 p99 | 新 p99 |
| --- | --- | ---: | ---: | ---: | ---: |
| 222 プリセット | 1 鍵 | 1.58 | 1.56 | 2.06 | 2.04 |
| 222 プリセット | 8 鍵 | 10.44 | 10.08 | 16.52 | 13.06 |
| 222 プリセット | XG の protected | 27.77 | 28.12 | 40.23 | 39.02 |
| 1,328 プリセット | 1 鍵 | 0.88 | 0.90 | 1.15 | 1.17 |
| 1,328 プリセット | 8 鍵 | 4.56 | 4.58 | 5.83 | 5.85 |
| 1,328 プリセット | XG の protected | 18.08 | 18.69 | 22.83 | 23.85 |

次の表は 48 kHz と 96 kHz で条件ごとに 10 組の変化率の中央値を求め、さらに条件間で中央値を取ったものです。マイナスは短縮です。通常の演奏と XG は 6 秒、GS は 2 秒の演奏中のスレッド CPU 時間を使い、待機中は除外しました。打鍵直後、発音数上限と 96 kHz の連続制御では経過時間の p50 を使いました。

| 確認項目 | 条件数 | 222 プリセット | 1,328 プリセット |
| --- | ---: | ---: | ---: |
| 通常の演奏 | 10 | -1.4% | +1.0% |
| 連続制御 | 12 | +1.0% | +0.8% |
| XG | 24 | -0.6% | +0.7% |
| GS 挿入とバイパス | 130 | -0.8% | +0.6% |
| 打鍵直後 | 10 | -1.8% | 0.0% |
| 発音数の上限に達したとき | 16 | +0.8% | +2.1% |

通常の打鍵では両版の発音開始フレームと波形が全条件で一致しました。発音上限の比較で波形が違うのは複数パートにまたがる `spread` または `protected` のみです。残す音を決める際に、0.13.0 からパートごとの予約を考慮します。

64 フレームの試験では旧版で延べ 3 件、新版で 4 件、ブロックの経過時間が 1 ブロックの長さを超えました。再測定では XG を各版・各音源 1,755,000 ブロック、連続制御を 360,000 ブロックずつ調べ、経過時間とスレッド CPU 時間を併記しました。再測定でも超過が 1 件ありました。0.13.0 の連続制御で、経過時間は 959.166 µs、その間のスレッド CPU 時間は 28.292 µs でした。追加測定の負荷もあるため、初回の超過の原因やデバイスでの音切れの頻度はこの数値からは判断できません。

#### 0.11.0 と 0.12.0 の比較

Apple M4 Max で 64 フレームを合成しました。各版の XCFramework を使い、先に測る版を交互に入れ替えて10組測定しました。表は 96 kHz で各組 500 回の p50 と p99 を求め、それぞれの中央値を取った結果です。単位は µs で、矢印の左が 0.11.0、右が 0.12.0 です。

| 条件 | FluidR3 GM GS の p50 | p99 | HiDef の p50 | p99 |
| --- | ---: | ---: | ---: | ---: |
| 単音 | 1.90 → 1.56 | 2.46 → 2.04 | 0.96 → 0.88 | 1.15 → 1.10 |
| 8 鍵 | 13.19 → 10.29 | 20.90 → 14.42 | 5.52 → 4.52 | 6.96 → 5.81 |
| 32 鍵 | 51.67 → 40.08 | 67.00 → 52.60 | 20.75 → 16.75 | 28.67 → 22.58 |
| 64 鍵の保持中に 8 鍵 | 31.33 → 26.90 | 43.19 → 35.08 | 18.44 → 17.31 | 27.25 → 24.81 |
| 64 鍵の離鍵後に 8 鍵 | 31.50 → 26.71 | 41.73 → 35.31 | 17.69 → 15.81 | 25.69 → 24.08 |

48 kHz を加えた 10 条件で、各組の p50 の変化率を条件ごとに集計し、さらにその中央値を取ると、FluidR3 は 14.4%、HiDef は 10.5% 短縮しました。両音源を合わせて各版 10 万回を測り、期限超過は 0、波形ハッシュと発音位置は一致しました。これは最初のブロックを作る時間です。機器の入出力待ちや音声の伝送時間は含みません。

#### 連続演奏中の負荷

同じ Mac で 0.11.0 → 0.12.0 の変化率を測りました。通常の演奏と XG では 6 秒、GS では 2 秒の演奏を 48・96 kHz で測り、待機時を除いてスレッド CPU 時間を比較しました。連続制御は 96 kHz での経過時間の p50 を示します。集計方法は打鍵時と同じです。

| 64 フレームでの測定 | FluidR3 GM GS | HiDef |
| --- | ---: | ---: |
| 通常の楽器 10 条件 | −6.33% | +0.54% |
| XG 24 条件 | −3.29% | +0.39% |
| GS 130 条件 | −4.63% | +0.63% |
| 連続制御 12 条件 | −16.85% | −0.18% |

HiDef の連続演奏はほぼ同じ負荷です。制御信号が同じ時刻に集中すると変更の効果が大きく、16 鍵への 256 件では FluidR3 が 12.10 → 8.92 µs、HiDef が 6.83 → 5.04 µs でした。

この表の条件では、96 kHz での 666.67 µs を超えたブロックが旧版で 2 回、新版で 1 回ありました。XG で CPU 時間もブロック別に記録した追加測定では、新版に経過時間 702 µs、CPU 時間 14 µs の例が 1 回ありました。スレッドの実行待ちが経過時間に含まれます。これらの試験ではオーディオ機器の音切れは判定できません。

### パンとエフェクトの送りを動かす

```sh
Scripts/benchmark.sh --mixer-cpu --bank "/path/to/bank.sf2" --seconds 4
```

[Swift の試験](../Benchmarks/GS.swift)では、SC-88Pro のパート 1 で 1 秒ごとに和音を弾き、900 ms で離鍵します。挿入エフェクトをバイパスし、リバーブ・コーラス・ディレイへの送りは有効です。48 kHz と 96 kHz で次の 5 条件をそれぞれ測ります。`--suite` にも含まれます。

| 条件 | 鍵数 | MIDI 操作 |
| --- | ---: | --- |
| `mix-held` | 32 | 追加の操作なし |
| `mix-pan` | 32 | パン（CC10）を毎秒 1,000 回変更 |
| `mix-sends` | 32 | CC91・93・94 の 3 つを同時に毎秒 1,000 回変更 |
| `mix-combined` | 8 | 4 つの操作を同時に毎秒 200 回変更 |
| `mix-spread` | 32 | 4 つの操作を 0.25 ms 間隔で 1 つずつ、毎秒 1,000 組変更 |

NeiroKit は読み込み時に、SF2 の主入力・副入力と変調先から、どの MIDI 操作に全体の再計算が必要かを音色の領域ごとに調べます。例えば、CC10 がフィルターにも割り当てられていれば両方を更新します。キューの先読みや演奏のバッファ長は変わりません。

### GS でエフェクト別に測る

```sh
Scripts/benchmark.sh --gs-cpu --compare --seconds 4 --frames 64 --bank "/path/to/bank.sf2"
```

[Swift の測定プログラム](../Benchmarks/GS.swift) は、SC-88Pro のパート 1 でバイパスと [64種類の挿入](MIDI.md#gs-の挿入エフェクト) を測ります。`gs-0000` がバイパス、残りの4桁が各タイプの16進表記です。音源を省くとテスト用の正弦波を生成します。`--compare` は全 65 条件で、発音位置と左右の波形ハッシュを 0.14.0 と照合します。各タイプとコーラス・ディレイの設定は計測前に両版に同じ GS DT1 を送ってそろえます。8鍵の和音を毎秒3回弾き、ペダルに加えて毎秒200回のベンド、ブレスコントローラーとエクスプレッションを送ります。挿入の制御元 1 は CC2 に設定します。これはモジュレーションホイールの初期ビブラート量の違いがエフェクト比較に入るのを防ぐためです。

`onset_frame` は出力の絶対値が初めて `0.000001` 以上になったフレームです。たとえば Lo-Fi は音量を粗い段階に丸めるため、弱い立ち上がりは数値が 0 のままになることがあります。音源のアタックやエフェクトの設定によっても値が変わります。デバイスの伝送時間は含みません。

### XG でエフェクト別に測る

```sh
Scripts/benchmark.sh --xg-cpu --compare --frames 64 --seconds 8 --bank "/path/to/bank.sf2"
```

同じ時刻付き MIDI を XG モードで再生します。`--xg-cpu` の比較対象は、生成音源でも手元の SF2 でも `0.14.0` です。音源によっては、CC91 や CC93 を 0 にしても SF2 側にエフェクトへの送りが残ります。直接音の比較では SysEx でリバーブとコーラス自体をオフにします。

- `xg-dry` と `xg-pedal` は直接音です。ペダル付きの演奏にはホイール、ベンド、エクスプレッションも含みます。
- `xg-pressure` はペダル演奏にチャンネルプレッシャーを加えます。XG モードでは初期状態で圧力によるビブラートがかからなくなり、0.9.0 と波形が変わります。
- `xg-single` は初期設定の単音です。`room` はリバーブ、`chorus` はコーラス、`both` と `chord` は両方を使います。`chain` はさらにコンプレッサー、オーバードライブ、オートパンを直列に通すため、音の立ち上がりが変わります。
- `--compare` は `chain` を含む全条件でイベント数とブロック数、発音開始フレーム、左右の PCM ハッシュを比較します。耳に届くまでの時間に含まれる出力機器の遅延は、これらの値に含みません。

### ライブベンチマークの出力

| 列 | 読み方 |
| --- | --- |
| `cpu_us` | 1ブロックあたりの平均スレッド CPU 時間（µs）。MIDI 送信と合成を含み、ソースノード、リミッター、機器の処理は含みません。 |
| `core_pct` | 上記の平均時間をブロックの再生時間で割った、1コアに対する比率（%）。 |
| `p50_us`、`p99_us`、`max_us` | ブロックごとの経過時間（µs）。スレッドが実行されなかった時間も含みます。待機時は時計の分解能で0になる場合があります。 |
| `late` | 経過時間が1ブロックの再生時間を超えた回数。 |
| `onset_frame`、`pcm_hash` | 最初に左右どちらかの絶対値が 0.000001 以上になったフレーム（無音は −1）と全ステレオ出力のハッシュ。旧版と異なる場合は比較に失敗します。 |

1回目の演奏で経過時間を測り、計測区間の外で PCM を検証します。2回目は演奏全体のスレッド CPU 時間を測ります。arm64 では [Apple の実装](https://github.com/apple-oss-distributions/Libc/blob/main/gen/clock_gettime.c#L99-L126) の `CLOCK_THREAD_CPUTIME_ID` を使います。x86_64 では Rosetta 上での単位換算のずれを避けるため、`thread_info` のユーザー時間とシステム時間を合計します。CPU 時間を比べるときは、同じ音源とフレーム数で複数回実行してください。実際の入力から発音までの推定時間は次の機器テストで確認します。

#### 0.6.1 の測定例

M4 Max、Apple Clang 21、96 kHz・64フレームで、手元の SF2 のピアノを使いました。8秒の演奏を各版8回、実行順を入れ替えて測り、各回の `cpu_us` の中央値を比較しました。数値は音源、機器、システム負荷で変わります。

| 入力 | 0.6.0（µs） | 0.6.1（µs） | 削減率 |
| --- | ---: | ---: | ---: |
| 単音 | 1.78 | 0.75 | 58% |
| ペダル付きの8鍵 | 17.00 | 11.79 | 31% |
| 上記に連続操作を追加 | 19.56 | 13.23 | 32% |
| 連続操作とエフェクト | 19.53 | 14.28 | 27% |
| 64鍵の和音 | 20.43 | 14.22 | 30% |

待機を含む6条件すべてで、発音開始フレームと PCM ハッシュは旧版と一致しました。同じ Mac の内蔵出力を使った別の測定では、96 kHz・64フレームで各版・各設定1,000打鍵ずつ比較しました。送信から発音予定時刻までの p99 は、標準設定で 3.357 → 3.359 ms、標準無音の短縮時に 2.384 → 2.380 ms でした。

### FluidSynth との比較

[Swift で書いた比較ツール](../Benchmarks/GMReference.swift)と、別にインストールした [FluidSynth](https://www.fluidsynth.org/) のコマンドを使います。NeiroKit は FluidSynth をリンクしません。ファイル出力でステレオの Float32 PCM が使える版が必要です。2.6.4 で確認しました。

```sh
Scripts/compare-fluidsynth.sh --sine
Scripts/compare-fluidsynth.sh "/path/to/bank.sf2" > notes.csv
Scripts/compare-fluidsynth.sh --velocity "/path/to/bank.sf2" > velocities.csv
Scripts/compare-fluidsynth.sh --pan "/path/to/bank.sf2" > balance.csv
Scripts/compare-fluidsynth.sh --pan-at 0:0:60:100,128:0:42:100 "/path/to/bank.sf2" > selected.csv
```

`fluidsynth` が PATH にない場合は環境変数 `FLUIDSYNTH` に実行ファイルのパスを指定します。音声デバイスやネットワークは使用しません。一時ディレクトリにテスト用の MIDI とレンダー結果を作り、終了時に削除します。1 回の処理に必要な一時ファイルの容量は約 80 MB です。

- `--sine` は自動生成した音源での動作確認です。手元の SF2 を指定すると、GM の 128 プログラムでキーとベロシティの 4 組（60/100、69/127、48/64、84/80）と、ドラムの 35〜81 をベロシティ 100 で測ります。合計 559 件です。
- `--velocity` は GM の各プログラムでキー 48、60、84 とベロシティ 31、62、63、64、65、96 を組み合わせます。計 2,304 件です。SF2 2.01 で既定のフィルター制御が変わる 63 と 64 を含みます。
- `--pan` は GM の各プログラムでキー 60、ベロシティ 100 を使い、CC10 を 0、16、32、48、64、80、96、112、127 と動かします。計 1,152 件です。`neiro_right` と `reference_right` は左右の信号の二乗和に占める右の割合で、`delta_right` は前者から後者を引いた値です。片方でも無音なら 3 列とも空欄になります。
- `--pan-at` では `バンク:プログラム:キー:ベロシティ` をコンマ区切りで 1〜128 組指定し、同じ 9 点を測ります。SF2 の番号は 0 始まりで、バンク 128 はドラムです。NeiroKit は直接プリセットを選び、FluidSynth は GS 方式のバンク選択とドラム用のチャンネル 10 を使います。NeiroKit で見つからないプリセットはエラーになります。外部プロセスが実際に選択した番号は検査できないため、そちらの警告も確認してください。
- 48 kHz で Note On から 800 ms 分の左右両チャンネルを測ります。CC7 と CC11 は 127、パンの試験以外では CC10 は中央です。CC91 と CC93 に加え、音源側に残響やコーラスの送りがある場合に備えて、エフェクトの戻りも消しています。
- `neiro_db` と `reference_db` は補正前の RMS 値（dBFS）です。`delta_db` は NeiroKit から FluidSynth を引いた値から、基準正弦波で求めたゲイン差を引いたものです。統計は NeiroKit が指定アドレスを選択し、両方で発音した組だけを対象にします。片方だけの無音、両方の無音、NeiroKit が要求されたプリセットを選べなかった場合は別に数えます。
- `neiro_frame` と `reference_frame` は、絶対振幅がその音のピークの 1% と 0.00005 の大きい方を初めて超えたフレームです。超えなければ −1 です。`envelope` は 10 ms ごとの信号の大きさの推移を比べたコサイン類似度です。ファイル再生の処理単位や各音色の先頭の無音も含むため、楽器として弾いたときの遅延とは区別してください。
- [FluidSynth の仕様差](https://github.com/FluidSynth/fluidsynth/blob/v2.6.4/doc/wiki/SoundFont.md)には、ベロシティによる既定のフィルター制御を無効にする動作があります。NeiroKit は [SF2 のバージョンとモジュレーター設定](Host.md#sf2-のベロシティとパン)に応じて制御します。差の大きな音色は音源側の設定も確認してください。GS や XG の音色と実機の一致を判定する試験ではありません。

### SoundFont 実機の録音との比較

[計測用の Swift パッケージ](../Benchmarks/Response)は macOS で動きます。S. Christian Collins 氏の [SoundFont Spec Implementation Test v3.1](https://github.com/mrbumpy409/SoundFont-Spec-Test/tree/07e9de77db6f4c9fdfeacdf69b9c576e1f5f481b) を別途用意し、`TEST` にそのディレクトリを指定してください。最初のコマンドは内蔵の正弦波だけで計算を確認できます。

```sh
swift run --package-path Benchmarks/Response -c release response --self-test
swift run --package-path Benchmarks/Response -c release response \
  "$TEST/sf_spec_test.sf2" "$TEST/sf_spec_test.mid" \
  "$TEST/recordings/Sound Blaster Audigy2 ZS, custom fx.flac" > response.csv
```

SF2 と MIDI が測定区間に対応したものかを SHA-256 で確認し、48 kHz のステレオ録音と NeiroKit のリミッター前の出力を先頭から順に読みます。結果の 148 行を標準出力、要約を標準エラーに出します。音源も録音もダウンロードせず、PCM をファイルに残しません。別の録音を使う場合は長さと形式だけでなく、先頭の無音を含めた時刻がそろっていることを確認してください。

- **試験 14** は 5 種類のモジュレーター設定を各 8 段階のベロシティで比べます。発音後 40〜245 ms の左右平均に Hann 窓を掛け、16,384 点の FFT で得たパワースペクトルの重心を、各組のベロシティ 127 の値で割ります。この比の差の絶対値を 40 点で平均すると、Audigy 2 ZS の公開録音とのずれは 0.14.0 の 18.86 ポイントから、0.15.0 で 0.34 ポイントになりました。
- **試験 22** はパンを音源内で指定したときと CC10 で指定したときの左右の音量を比べます。発音後 60〜235 ms の RMS を 9 段階 × 左右で測り、各組の最大値を 1 とします。左右に分かれた音色を片側まで寄せる E と F の最大差は 0.14.0 で 0.5782、0.15.0 で 0.0123、実機の録音で 0.0080 でした。この値は同じ音源内での 2 通りの指定の差です。

0.15.0 でベロシティからカットオフ周波数への既定の制御だけを無効にすると、試験 14 での実機との差は 18.60 ポイントでした。試験 22 の測定値は変化しませんでした。SF2 2.01 の音源で弱く弾いたときに FluidSynth との音量差が大きくても、既定の制御を有効にする理由です。

明るさと定位に関する限定的なテストです。実機や他のソフトと音量、周波数特性、残響がすべて一致することは保証しません。

### 出力機器での測定

`--device` は非公開の仮想 Core MIDI 音源からノート 69 を送り、実際の音声コールバックで左右いずれかの振幅が 0.000001 以上になる最初の位置を調べます。リミッターを含む通常のソースノードと同じレンダー処理を通した後、デバイスに渡す前にバッファをゼロにします。マイクは使いません。

```sh
Scripts/benchmark.sh --device --notes 500
Scripts/benchmark.sh --bank "/path/to/bank.sf2" --device --built-in --compare-trim
```

次のコマンドは **内蔵出力の共有バッファを一時変更します**。ほかのアプリの音が途切れる場合があります。`--quantum` を外すとバッファを変更しません。`--built-in` は測定プロセスの出力にだけ内蔵機器を指定します。測定終了時に元の値への復元を試み、結果を表示します。

```sh
Scripts/benchmark.sh --bank "/path/to/bank.sf2" --device --built-in --quantum 128 --compare-trim
Scripts/benchmark.sh --bank "/path/to/bank.sf2" --device --built-in --quantum 64 --compare-trim
```

`--compare-trim` は標準無音を残す場合と省く場合を各 500 打鍵ずつ測ります。`--trim` だけを指定すると省く場合のみを測ります。`--notes` で打鍵数を変更できます。音色がノート 69、強さ 115 で発音することを確認してください。実際のフレーム数は測定プロセスの `quantum` 欄で確認します。別プロセスで読み取った設定値と異なる場合があります。

| 表示 | 測定している区間 |
| --- | --- |
| `source to MIDI receiver` | 仮想音源から Core MIDI 受信まで |
| `render cost of first audible block` | 発音位置を含むブロックの合成とリミッター処理 |
| `MIDI receiver to PCM ready` | 受信から発音位置を含む PCM の完成まで |
| `source to onset host timestamp` | 送信から音声コールバックの先頭ホスト時刻に発音位置を足した時刻まで |

各行の単位は ms です。p99 は測定値の 99% が収まる時間です。最後の行は出力タイムスタンプに基づく推定値であり、物理鍵盤からスピーカーまでの音響測定は含みません。`render cost exceeded budget` は処理時間がそのブロックの長さを超えた回数です。システム全体の音切れを検出する計器ではありません。

[Apple のホストクロックの説明](https://developer.apple.com/library/archive/documentation/MusicAudio/Conceptual/CoreAudioOverview/CoreAudioEssentials/CoreAudioEssentials.html) · [AVAudioSourceNode](https://developer.apple.com/documentation/avfaudio/avaudiosourcenode) · [Core MIDI 受信ブロック](https://developer.apple.com/documentation/coremidi/midireceiveblock) · [Clang の関数効果解析](https://clang.llvm.org/docs/FunctionEffectAnalysis.html)
