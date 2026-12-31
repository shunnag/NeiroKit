# MIDI キーボードで演奏する

[導入](../README.md) · [SwiftUI の演奏画面](../Examples/Live/) · [iOS アプリの作り方](../Examples/iOS/) · [C API](../Sources/NeiroCore/include/NeiroCore.h) · [English](English.md#live-performance)

`LiveInstrument` は macOS 15・iOS 18 以降で使える低遅延の演奏用シンセです。選んだ音色の波形を演奏前に展開し、出力側が要求したフレームだけを合成します。音声セッション・接続する機器・バッファの設定はアプリで決めます。

| やりたいこと | 使う API |
| --- | --- |
| USB 鍵盤や仮想 MIDI 入力で弾く | `LiveInstrument.makeMIDIInputPort` と `makeSourceNode` |
| アプリが持っている入力を渡す | `send` でメッセージを 1 件ずつ、または `receive` で MIDI 1.0 の `MIDIEventList` を渡す |
| アプリで作った和音や指の移動を一度に送る | [`sendChannelMessages`](#アプリから和音をまとめて送る) |
| 長い出力要求の途中に届いた鍵を鳴らす | [`refreshesInputDuringRender`](#合成中に届く入力を処理する) |
| 既存のミキサーに合わせて発音する | `LiveInstrument.render` または `neiro_live_render_planar` |
| MIDI ファイルを先読みして再生する | `MIDIPlayer`、`MIDIRenderer` |
| ランニングステータスやエミュレーターの仮想時刻を使う | 直列に操作する `Synthesizer` または `NeiroSynth`。詳しくは[ホストガイド](Host.md) |

## まず弾いてみる

Mac では [NeiroPlayer](../README.md#mac-で試す) に手元の SF2 を追加し、音色を選んで **演奏** を押します。画面の鍵盤をクリックすると、A W S E D F T G Y H U J K でドから 1 オクターブ上のドまで弾けます。iPhone と iPad では複数の指で和音を弾けます。横向きで設定が隠れる場合は縦向きで音源やバッファを選んでください。

**MIDI 入力** で機器を選ぶまで外部入力には接続しません。機器と画面の鍵盤には別のポートを使います。音が止まらないときは **全消音** を押します。音色名のボタンから別の音色を検索できます。音色の切り替え時には演奏を停止し、選んだ音色だけを準備し直します。

[画面の鍵盤](../Examples/Live/Keys.swift)では、打鍵の強さを 106 に固定しています。選んだ音色にその強さのサンプルがない鍵には消音マークが付きます。表示範囲の全鍵にサンプルがない場合は、サンプルのある範囲へ移るボタンが表示されます。移動先がなければ案内だけが出ます。外部 MIDI の音域や SF2 の割り当ては変わりません。iOS で複数の指が同時に動いても、指の交代で押さえたままの音は弾き直しません。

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

- ポートと音声ノードはそれぞれ楽器を保持します。接続解除時は `MIDIPortDisconnectSource`、`MIDIPortDispose`、`live.panic()` の順で処理します。演奏を終えたら `graph.stop()` を呼びます。クライアントはアプリ内で共有し、画面を閉じても保持します。最後のクライアントを破棄すると、[MIDI サーバーが終了して再接続できなくなる場合があります](https://developer.apple.com/documentation/coremidi/midiclientdispose%28_%3A%29)。[鍵盤の例](../Examples/Live/Performance.swift)では画面ごとに入力ポートを作り、クライアントの解放はアプリの終了時にシステムに任せます。
- MIDI 1.0 のチャンネルボイス、Active Sensing、SysEx7 を受け取れます。`.a` と `.b` は各 16 チャンネルです。`group:` は UMP の 0〜15 を指定し、省略時は全グループをそのポートに送ります。MIDI 2.0 のリストを受け取っている場合は[入力の変換](#midi-20-の入力を変換する)が使えます。
- すでに MIDI 1.0 の入力を受けている場合は、コールバック中に `live.receive(events)` を呼べます。引数のリストは呼び出し中だけ参照し、受理したチャンネルボイス、Active Sensing、SysEx7 パケットの合計件数を返します。接続を二重にすると音も重複します。

[Performance.swift](../Examples/Live/Performance.swift) に入力機器の列挙、抜き差し、割り込み、音声グラフの破棄を含む実装があります。

### 合成中に届く入力を処理する

たとえば出力先が一度に 512 フレームを求めてくるとき、前の和音を合成している間に新しい鍵を弾くことがあります。残りのフレームにその音を入れたいときは、楽器を作ったあとに次の設定を加えます。

```swift
live.refreshesInputDuringRender = true
```

初期値は `false` です。設定はレンダーごとに先頭で読みます。C では `neiro_live_set_input_refresh(live, 1)` で有効にし、`neiro_live_input_refresh(live)` で設定を読み取れます。付属の画面鍵盤では有効にしています。

- 65 フレーム以上の出力要求で、合成処理の区切りにも受信キューを確認します。発音中は通常 64 フレームごとに区切りがあり、予約したイベントの位置でも区切ります。無音区間はまとめて埋めることがあります。64 フレーム以下の要求では従来どおり先頭でだけ確認します。
- 時刻 0 の入力や遅れて届いた入力は、その時点でまだ書き込んでいない最初のフレームから処理できます。未来の時刻は元のバッファの先頭を基準にします。すでに書いた部分は変更しません。たとえば 512 フレームのうち 128 フレームを合成した時点で即時入力を受け付けると、次のバッファまで待つ場合より 384 フレーム分早く適用できます。96 kHz なら 4 ms に相当します。
- `sendChannelMessages` で送った和音や同じパケット内の同時打鍵はまとめて受け取ります。複数回の `send` に分けると、呼び出しの間に入力を確認することがあります。
- 1 回のレンダーで取り込む受信キューの枠は合計 1,024 個までです。SysEx は複数枠を使うことがあります。途中で確認した範囲が残りの枠に収まらない場合は、その範囲を次回に回します。書き込み途中の送信を待ちません。
- 出力機器の設定は変わりません。効果があるのは、合成中に入力が届き、まだ出力を作る余地があるときです。音色のアタック、アプリの入力処理、音声出力経路の遅延は別に残ります。

### アプリから和音をまとめて送る

画面の和音ボタンなど、アプリで MIDI 1.0 のバイト列を作る場合に使います。たとえばドミソを押してレファラへ移るなら、指を動かした瞬間の離鍵と打鍵をまとめて送れます。

```swift
func changeChord(_ live: LiveInstrument, at time: MIDITimeStamp = 0) -> Bool {
    let change: [UInt8] = [
        0x80, 60, 0,  0x80, 64, 0,  0x80, 67, 0,
        0x90, 62, 96, 0x90, 65, 96, 0x90, 69, 96
    ]
    return live.sendChannelMessages(change, port: .b, at: time)
}
```

この例ではポート B のチャンネル 1 に送ります。時刻はホスト時刻で、0 は次に処理できる位置を指します。1 回の呼び出しに含めたメッセージは、同じフレームで先頭から順に処理します。受信中に合成が始まったときは、全体が次の処理に回ることがあります。和音を待つ時間や追加の出力バッファはありません。音色ごとのアタックは変わりません。

- 1 ポートにつき 1〜1,024 件を一度に送れます。各メッセージはステータスバイト `0x80`〜`0xEF` で始め、続けて 0〜127 の値を 2 バイト送ります。プログラム変更とチャンネルプレッシャーだけは 1 バイトです。
- 空の配列、欠けたデータ、ランニングステータス、システムメッセージや件数超過は `false` を返し、何も送りません。正しい入力がキューに収まらないときも `false` を返します。その場合は全件を破棄し、`overruns` が 1 増え、音の鳴り残りを防ぐために全消音します。先の時刻の入力がたまっていると、送信成功後にスケジュールの上限を超えることもあります。`overruns` も確認してください。
- 配列を作る例はアプリ側で使います。リアルタイムスレッドで準備済みのバイト列を渡すには `UnsafeBufferPointer<UInt8>` 版を使います。C では `neiro_live_send_channels` の `count` にバイト数を渡します。どちらもバッファは呼び出し中だけ必要です。
- 1 件だけなら `send` も使えます。Core MIDI のリストを受け取った場合は[そのまま渡せます](#同じパケットの和音をそろえる)。同じ時刻を指定した別々の呼び出しは独立して扱います。

[送信と合成の測定方法](#個別送信と一括送信を比べる)も用意しています。

### 同じパケットの和音をそろえる

0.32.0 から、1 つの `MIDIEventPacket` に入った和音が受信中のレンダー処理をまたいでも、先頭の数音だけが先に鳴るのを防ぎます。`receive`、`receiveTranslatingMIDI2` と `makeMIDIInputPort` で使えます。Core MIDI から受け取ったリストは、メッセージごとに分けずそのまま渡してください。

次の例は、アプリの操作からハ長調の和音を押すときと離すときに、各 3 音を 1 パケットにまとめます。`time` はホスト時刻で、すぐに送る場合は 0 にします。配列を作るこの例はアプリ側で実行します。

```swift
func triad(_ live: LiveInstrument, down: Bool, at time: MIDITimeStamp) -> Int {
    let base: UInt32 = down ? 0x2090_0060 : 0x2080_0000
    let words = [base | 0x3c00, base | 0x4000, base | 0x4300]
    var storage = MIDIEventList()
    return withUnsafeMutablePointer(to: &storage) { list in
        let first = MIDIEventListInit(list, ._1_0)
        _ = MIDIEventListAdd(list, MemoryLayout<MIDIEventList>.size,
                             first, time, words.count, words)
        return live.receive(list, group: 0)
    }
}
```

- パケット全体が同じプロトコルのチャンネルボイスで、最大 1,024 メッセージまでが対象です。指定グループのメッセージがすべて変換可能で、受信キューに収まる場合にまとめます。プログラム変更やペダルも元の順序を保ちます。
- 受信側は全件の準備が済んでから先頭のメッセージを公開します。音声処理が先に始まっていた場合、和音全体が次の処理に回ることがあります。音声側で入力を待つ処理や追加のバッファはありません。SF2 の音色ごとの立ち上がり時間は変わりません。
- 別のパケット同士は、同じ時刻でも結合しません。SysEx7 やクロックを含む入力、非対応のメッセージ、空きが足りない場合は従来どおり個別に処理します。あふれを検出するには `live.overruns` を確認します。

[和音と音声処理の境界を試す](#和音と音声処理の境界を試す)では、単音と和音を使ってこの動作を検証できます。

### MIDI 2.0 の入力を変換する

すでにアプリが Core MIDI の入力を受けている場合は、コールバックで `live.receiveTranslatingMIDI2(events)` を呼びます。MIDI 1.0 と MIDI 2.0 のどちらの `MIDIEventList` も渡せます。パケットの時刻はそのまま使います。リストを後から参照することはありません。

新しく MIDI 2.0 の入力を作る場合は、次のように接続できます。この例はグループ 0 の演奏だけをポート A に送ります。全グループをまとめる場合は `group:` を省きます。

```swift
import CoreMIDI
import Foundation
import NeiroKit

func connectMIDI2(_ live: LiveInstrument, client: MIDIClientRef,
                  source: MIDIEndpointRef) throws -> MIDIPortRef {
    var input = MIDIPortRef()
    let created = MIDIInputPortCreateWithProtocol(
        client, "Keyboard" as CFString, ._2_0, &input
    ) { @Sendable events, _ in
        live.receiveTranslatingMIDI2(events, port: .a, group: 0)
    }
    guard created == noErr else {
        throw NeiroError.invalidMIDI("Core MIDI \(created)")
    }
    let status = MIDIPortConnectSource(input, source, nil)
    guard status == noErr else {
        MIDIPortDispose(input)
        throw NeiroError.invalidMIDI("Core MIDI \(status)")
    }
    return input
}
```

上の `connect` と `connectMIDI2` はどちらか一方を使います。終了時は同じ順で入力元を切り離し、ポートを破棄してから `live.panic()` を呼びます。既存の `makeMIDIInputPort` は引き続き MIDI 1.0 でポートを作成し、`receive` は MIDI 1.0 のリストだけを受け付けます。

変換は [M2-104-UM v1.1.1 の付録 D.2](https://amei.or.jp/midistandardcommittee/MIDI2.0/MIDI2.0-DOCS/M2-104-UM_v1-1-1_UMP_and_MIDI_2-0_Protocol_Specification.pdf#page=98) に沿って、音源の MIDI 1.0 の分解能に合わせます。

| MIDI 2.0 入力 | 音源に渡す内容 |
| --- | --- |
| Note On・Off | ベロシティの上位 7 ビット。Note On で変換後の値が 0 になる場合は 1 |
| キー別／チャンネルのプレッシャー、通常の CC | 上位 7 ビット。CC 0・6・32・38・98〜101 の直接指定は無視 |
| チャンネルのピッチベンド | 上位 14 ビット |
| Program Change | バンク指定があれば CC0、CC32、プログラムの順。指定がなければプログラムのみ |
| 絶対値の Registered／Assignable Controller | RPN は CC101・100、NRPN は CC99・98 の後に上位 14 ビットを CC6・38 で送信 |

バンク付きの音色変更や RPN・NRPN も、受理した入力 1 件につきキューを 1 枠だけ使います。レンダー時に同じフレームで順に適用するので、別の入力が途中に割り込みません。固定音色の場合は音色を変更しません。戻り値は受理したチャンネルメッセージ、Active Sensing、SysEx7 パケットの合計件数です。

ノートの属性は無視します。ノート単位のピッチベンドやコントローラー、相対値の RPN・NRPN、SysEx8 は変換しません。SysEx7 は従来通り扱い、グループを持たない UMP Stream でも受信途中のデータを保ちます。

### 入力の切断と Active Sensing

弾いている鍵盤から `FE` を受け取ると、そのポートの切断を監視します。通常のチャンネルメッセージだけで演奏する機器では長い音を切りません。Core MIDI からは `live.receive(events)` が処理します。ホストが MIDI 1.0 を分解している場合は、受け取った `FE` が届くたびに次のように渡します。

```swift
live.send(0xfe, 0, port: .a, at: hostTime)
```

- 間隔の上限は [MIDI 1.0 の Active Sensing](https://midi.org/summary-of-midi-1-0-messages) と [MU100](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=38) に合わせて 300 ms、[GS](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=193) では 420 ms です。時刻付きイベントは発音と同じフレームに反映します。合成または `advance` で進んだ時間を数えるので、音声処理を停止している間は進みません。
- そのポートで別の信号を受け取ると期限が延びます。`F8`、`FA`、`FB`、`FC` はデータバイトを 0 にして渡せます。演奏のテンポや開始・停止はホストが管理します。監視単位は `.a` と `.b` です。同一ポートで複数の機器や UMP グループを混ぜると、ほかの入力で期限が延びます。
- 期限を過ぎるとその入力を受ける全パートを消音し、ペダルやベンドなどを初期化します。選択中の音色は保持します。途中までの MIDI メッセージは破棄し、次の `FE` まで監視を休止します。監視状態はスナップショットには含めません。入力の取り外しを検知できるホストでは `live.panic()` でも全入力をまとめて停止できます。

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

音声ノードは各ブロックの先頭の `mHostTime` を使います。すでに過ぎたイベントは未処理の先頭フレームに寄せ、未来のイベントは該当ブロック内で最も近いサンプル位置に反映します。既定ではレンダー開始後に届いた入力を次のブロックで処理します。同じタイムスタンプのイベントは入力順に適用します。時刻順に届いたイベントは先頭から取り出し、それ以前の時刻の入力が届いたときなどに残りを最小ヒープとして扱います。離鍵と再打鍵の順序、ペダルの状態を保ちます。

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
- `panic()` は次の入力確認時に待機イベント、発音、残響を破棄し、チャンネルとコントローラーを初期状態に戻します。楽器の固定音色は維持します。切断時や演奏をやり直すときに使います。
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

### 展開前に PCM 容量を調べる

0.55.0 以降は `requiredSampleBytes(for:)` で、これから作る音源の Float32 波形に必要なバイト数を確認できます。事前の計算では音源の管理情報を読み、波形は展開しません。同じ音色を複数回指定した場合や、レイヤー間でサンプルの一部が重なる場合も、共有する範囲は 1 回だけ数えます。別の SF2 から音色を追加した場合は、追加後の音源で計算してください。

```swift
func prepareIfPossible(_ font: SoundFont, presets: [SoundFontAddress],
                       budget: Int) throws -> SoundFont? {
    let bytes = try font.requiredSampleBytes(for: presets)
    guard bytes <= budget else { return nil }
    return try font.preparing(presets, maximumSampleBytes: budget)
}
```

演奏中のメモリ消費を見積もるときは、すでに保持している音源と波形、管理情報やミキサーの領域も考慮してください。計算ではメモリを予約しないため、上限内でも実際の展開時にエラーが起こることがあります。計算と展開は読み込み用のスレッドで行います。C では `neiro_bank_required_sample_bytes` が同じバイト数を返し、失敗時は 0 とエラー情報を返します。

NeiroPlayer と iOS 例の鍵盤は、選択した音色 1 つに限って 128 MiB を上限にします。実際に展開するのは必要な分だけです。これを超える場合は、出力設定を変更する前に必要量を表示します。Swift API の既定値は引き続き 64 MiB です。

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

**macOS** のバッファ変更は他のアプリに影響し得ます。演奏画面の **標準** は変更を行いません。短い設定を選んだときだけ元の値を記憶し、停止時に復元を試みます。ほかのアプリが異なるサイズに変更していた場合はその値を残します。異常終了時は復元できないことがあります。

**iOS** ではホスト側で `AVAudioSession` のカテゴリを選び、アクティブ化の前に [希望する入出力バッファ時間](https://developer.apple.com/documentation/avfaudio/avaudiosession/setpreferrediobufferduration%28_%3A%29) を設定します。アクティブ化後に実際の `sampleRate` と `ioBufferDuration` を読み直してください。機器やほかのアプリの状況によって異なる値になることがあります。[Apple の設定手順](https://developer.apple.com/library/archive/qa/qa1631/_index.html) と [サンプルの設定コード](../Examples/Live/OutputBuffer.swift) を参照してください。経路変更や割り込みの後は、出力を再確認してから音声グラフを組み直します。

### レイヤーの立ち上がり

0.54.0 から、同じ鍵のレイヤーは音量がゼロの間も共通の時点から波形を進めます。[SF2 のジェネレーター 33](https://www.synthfont.com/sfspec24.pdf#page=34) は音量エンベロープの立ち上がりを遅らせます。たとえば、同じ波形を 2 層で鳴らし、後の層だけを約 10 ms 遅らせる場合、後の層が途中から加わっても位相が揃います。ピッチベンドやループの境界も無音中に処理します。短い非ループ波形が待ち時間内に終われば、その層は鳴りません。

NeiroKit では短い打楽器の先頭と従来の低遅延演奏を保つため、SF2 既定の約 1 ms は共通の待ち時間として扱います。同じ発音の中に即時開始の層があれば、全層とも待ち時間はゼロです。48 kHz で先頭が既定の 47 フレーム、後の層が 480 フレームなら、後の層は 433 フレーム分進んだ位置から聞こえます。実際に進むサンプル数はピッチと元のサンプルレートによって変わります。

`trimDefaultDelay` を有効にすると、この例では両方の発音を 47 フレーム早めます。層どうしの間隔は 433 フレームのままです。各レイヤーの強さ、定位、アタックの長さは SF2 で決まります。

### 演奏中に出力機器を外したとき

接続を変えると、音声を出す前でもエンジンが停止することがあります。[鍵盤のサンプル](../Examples/Live/Performance.swift)は [AVAudioEngineConfigurationChange](https://developer.apple.com/documentation/foundation/nsnotification/name-swift.struct/avaudioengineconfigurationchange) を監視し、監視を始めた時点でもエンジンの動作を確認します。通知の中でエンジンを直接破棄せず、メインアクターに処理を移し、現在の演奏に対応する通知だけを扱います。

出力を切り替えた後は、音の出る先と音量を確認してから **演奏を再開** を押します。出力のサンプルレートを再取得して、新しい楽器とオーディオグラフを作ります。前に押していた鍵は弾き直してください。

macOS の [バッファ設定](../Examples/Live/OutputBuffer.swift)は、短いサイズを明示的に選んだときだけ、機器の [UID](https://developer.apple.com/documentation/coreaudio/audiohardwareclock/uid) と変更前後のフレーム数をメモリに保持します。停止時には機器が[利用可能](https://developer.apple.com/documentation/coreaudio/audiohardwareclock/isalive)で、UID と変更後のフレーム数が一致するときだけ元に戻します。切断で無効になった機器には復元を繰り返しません。取り外した機器の設定が元に戻らないことがあります。

## 実曲でライブ入力を検査する

```sh
swift run -c release neiro verify-live /path/to/bank.sf2 /path/to/song.mid --profile xg --polyphony 64
```

`MIDIRenderer` で元の SF2 を使った出力と、曲に必要な音色を事前展開した `LiveInstrument` に各イベントを時刻付きで渡した出力を比較します。音源と曲はローカルのものを使います。音声機器は開かず、録音も保存しません。既定は 48 kHz で、先頭の遅延は省略しません。`--polyphony` は SF2 レイヤー数の上限で、1〜1,024、既定は 256 です。上の例では `LiveInstrument` の既定と同じ 64 にそろえています。実際に使う上限で [パートの予約](MIDI.md#同時発音数と予約)や、音の重なり方を確認してください。31〜1,024 フレームでブロック長を変えながら、両チャンネルの Float32 ビット列を照合します。

- `frames` は曲末までのフレーム数です。曲末ちょうどのメッセージ、プレイヤーが追加する全離鍵とその残響は含みません。`messages` は比較中に投入した件数、`sysex` はそのうちの SysEx 件数です。
- `diff=0`、`first=-1`、`overruns=0` なら出力差とキュー超過はありません。`peak=0` は両者が一致していても無音です。音色や音響の実機との近さ、機器までの伝送遅延は別の指標です。
- 1イベントに収まったチャンネルボイスまたは SysEx の曲を対象とします。分割された SysEx を含む SMF は通常の `play` や `render` で再生できます。展開する PCM は 512 MiB までです。合成に必要な音色が揃わない場合や割り当てに差がある場合は、`resolve` や `check-gm` も使って調べられます。

### 曲を使って処理時間を測る

```sh
swift run -c release neiro verify-live /path/to/bank.sf2 /path/to/song.mid \
    --profile xg --polyphony 64 --rate 96000 --measure 64
```

`--rate` で 8,000〜384,000 Hz を指定します。既定は 48,000 Hz です。`--measure` に 1〜4,096 フレームを指定すると、上の照合後に同じ演奏をそのブロック長で 2 回繰り返します。音声機器やシステムの設定は変更しません。

1. 各ブロックへの MIDI 送信と合成にかかった実時間を測ります。出力のハッシュも照合しますが、計算時間には含めません。
2. 新しい楽器で、ブロックごとの計時とハッシュ計算を省いて再演奏し、スレッドの CPU 時間を測ります。どちらの演奏でも、音色の読み込みと楽器の作成は計測前に済ませます。

| 出力 | 読み方 |
| --- | --- |
| `rate`、`quantum`、`blocks` | サンプルレート、1 ブロックのフレーム数、処理回数。末尾の余りは 1 回として含みます |
| `budgetUs`、`late` | 指定ブロック長の再生時間（µs）と、それを超えた回数。末尾も同じ基準です |
| `p50Us`、`p99Us`、`maxUs` | 実時間の中央値、99 パーセンタイル、最大値（µs） |
| `worstFrame` | 最も長くかかったブロックの先頭フレーム。秒に直すには `rate` で割ります |
| `cpuUs`、`corePercent` | 平均 CPU 時間（µs／ブロック）と、曲の長さに対するスレッド CPU 時間の割合（%） |

`--trace-cpu` を `--measure` と併用すると、1 回目の実時間計測の外側で毎回スレッドの CPU 時計も読みます。`worstCpuUs` は実時間が最長のブロックでの CPU 時間、`lateBoth` は実時間と CPU 時間が両方とも予算を超えた回数、`maxLateCpuUs` は実時間で超過したブロックの CPU 時間の最大値です。超過しなければ `maxLateCpuUs` は 0 です。時計の読み取り自体にも時間がかかるため、原因を調べるときは通常の測定と分けてください。2 回目の平均 CPU 時間の計り方は同じです。

繰り返し測るときは `--trials 5` のように 1〜1,000 回を指定できます。最初に不定長ブロックで出力を照合するのは 1 回です。試行ごとに新しい楽器を作り、上の 2 回の演奏を行います。デコード済みのサンプルは共有します。出力の先頭 1 行は照合結果、続く各行は 1 試行の測定値です。

2 つのビルドを交互に実行する場合は、各プロセスで `--trials stdin` を使えます。照合結果を読んだら、一方の標準入力に改行（LF）を 1 バイト送って測定結果を 1 行読みます。次にもう一方のプロセスで同じ操作を行います。標準入力を閉じると終了します。改行待ちの時間は測定に含みません。

タイムスタンプは楽曲内の時刻を使います。計測値には実際の入力機器、OS のオーディオコールバック待ち、Bluetooth やスピーカーの遅延は含みません。処理のばらつきや最大値はほかのアプリの影響を受けます。同じ曲・音源・ビルド設定で複数回測り、発音フレームの時間は [出力機器での測定](#出力機器での測定) で確認してください。

### 手元の曲で 2 つのビルドを比べる

[CompareSong.swift](../Benchmarks/CompareSong.swift) で 2 つの `neiro` を交互に動かせます。各版のソースのルートで `swift build -c release --product neiro` を実行し、`swift build -c release --show-bin-path` が示すフォルダの `neiro` を指定します。両方で同じ Mac、同じビルド設定を使ってください。

```sh
swift Benchmarks/CompareSong.swift /path/to/old/neiro /path/to/new/neiro \
    "/path/to/bank.sf2" "/path/to/song.mid" --profile xg --rate 48000 --measure 64 --pairs 4
```

- 既定は 48 kHz・64 フレームで 4 組です。`--pairs` には 1〜1,000 を指定できます。奇数組は旧版、偶数組は新版から始めます。両方のプロセスが音源を保持し、曲の合成は片方ずつ行います。音声機器も MIDI ポートも開きません。
- `pair=0` の 2 行で、曲の長さ、イベント数、出力波形のハッシュなどを照合します。食い違う場合は比較を中止します。両方の CLI が `verify-live --trials stdin` に対応している必要があります。
- 最後の行の `oldCpuUs` と `newCpuUs` は 1 ブロックの平均 CPU 時間、`oldP99Us` と `newP99Us` は経過時間の p99 です。それぞれ試行間の中央値を µs で示します。`cpuChangePercent` は各組で旧版からの変化率を求めた後の中央値です。`oldLate` と `newLate` は時間枠を超えたブロックの合計です。

フィルターを通さない音では、補間したサンプルにその場で音量を掛け、音量を適用するためにバッファを読み直す処理を省きます。ループ端で補間に必要な範囲がループ内に収まる場合は、反対側の端からまとめて読みます。ループが短い場合は必要な回数だけ折り返します。

Apple Silicon では、XG のシステムリバーブの初期反射に使う過去のサンプルがそろい、処理途中で履歴が消えない場合に 4 フレーム分を並行して計算します。残響のフィードバックは 1 フレームずつ進めます。どの経路でも次の出力要求や MIDI イベントの先まで計算しません。

## 測定を再現する

Mac でリポジトリのルートから実行します。無指定では一時ディレクトリに正弦波の SF2 を生成して使い、デバイスを開きません。`--bank` で手元のバンク 0・プログラム 0 のある SF2 を選べます。録音は保存しません。

```sh
Scripts/benchmark.sh
Scripts/benchmark.sh --bank "/path/to/bank.sf2" --compare-timing --all-presets
Scripts/benchmark.sh --frames 128 --seconds 8
Scripts/benchmark.sh --suite --compare --all-presets --seconds 1 --notes 32
Scripts/benchmark.sh --metal
```

- `--suite` は通常の合成、連続制御、ライブ演奏、XG、GS、Gate Reverb、パンとエフェクトの送り、打鍵時と離鍵時の測定をまとめて実行します。各版のエンジンは一度だけコンパイルします。`--notes` は打鍵時の試行数、`--seconds` は再生時間、`--all-presets` は全プリセットの照合を指定します。CI では短い条件で実行します。
- CI では、上の正弦波を使う `--suite` の条件で、入力件数、発音開始フレームと波形を比較します。現行版と比較対象の波形ハッシュが 1 件でも違えば失敗します。[VL の和音と離鍵](#vl-の和音とモノ演奏での離鍵)、[ブレス操作](#ブレス操作の負荷を比べる)、[パートごとの操作](#パート数と連続操作の負荷を比べる)も検査します。音源を省略し、16〜256 フレームに設定した場合は、[専用のテストキット](#ハイハットとピアノの負荷を比べる)の波形も照合します。
- 0.51.0 の `--compare` は、既定で Git タグ `0.50.0` を使います。同じ Xcode のツールチェーンで旧版、現行版、事前展開版を比較します。48 kHz で最初の和音の処理時間と、その後のブロックの p50・p95・p99・最大値を µs で表示します。`load_pct` は 1 コア分の時間枠に占める処理時間の比率です。`keys` は最初に押した鍵数、`voices` は最初のブロック直後のボイス数です。減衰や波形終端で途中から発音数が減ることがあります。
- 発音開始も含めた PCM ハッシュが一致しないと終了コードが失敗になります。`--all-presets` は全音色に同一の演奏を与え、32・64・128・49 フレームを交互に使って比較します。展開する PCM の上限はこのテストでは 1 音色あたり 256 MiB です。ハッシュは同一アーキテクチャ・コンパイラ・音源・試験条件で比較してください。
- `--compare-timing` は版をまたぐ波形ハッシュの違いを数え、該当する条件を出力します。イベント数や発音開始フレームなどの違いはエラーになります。現行版での通常読み込みと事前展開の波形は引き続き一致が必要です。
- 0.15.0 の [SF2 の変調の修正](Host.md#sf2-のベロシティとパン)により、2.01 の音源や独自のパン設定を持つ音色では、0.14.0 から波形が変わる場合があります。検出しきい値に達するフレームが変わると `--compare-timing` も失敗します。
- 高速化だけを比較する場合は、補正を適用して高速化を加える前のコミットを指定できます。`--compare` または `--compare-timing` に `--against コミットID` を加えます。7〜40 桁の 16 進表記で、手元の Git 履歴にある信頼できる版を指定してください。その版のビルドスクリプトとコードを実行します。0.15.0 なら、`Scripts/benchmark.sh --mixer-cpu --compare-timing --against dee3ea802f80 --bank /path/to/bank.sf2` で[補正済みの版](https://github.com/shunnag/NeiroKit/commit/dee3ea802f8079e35d7f5c2c40acc968ceb33219)と波形まで比較できます。
- `controllers` は 96 kHz・64 フレームでピッチベンド、アフタータッチ、モジュレーション、エクスプレッションを読み込んだ後のレンダーを測ります。`events` が正なら同時刻、負なら 1 ブロック内に等間隔で配置します。別途ペダル操作も加えます。`events=256` は同じ時刻に大量の制御メッセージが届いた場合の負荷試験です。`--compare` は同じメッセージ列を 0.50.0 と現行版に送り、出力ハッシュとキュー超過数も照合します。
- `--metal` は Apple Silicon で 32 タップの補間計算を切り出し、CPU SIMD、GPU 実行時間、コマンド作成から GPU 完了を待つまでの時間を個別に測ります。合成器全体を GPU 化した比較ではありません。短いブロックを出力直前に作るライブ経路では、GPU への送信や完了待ちを挟まずに CPU で合成します。

連続制御だけを測るには `Scripts/benchmark.sh --controllers --compare-timing --bank "/path/to/bank.sf2"` を使います。`--trace-cpu` を追加すると各ブロックの実時間の外側でスレッドの CPU 時間を読みます。最も遅いブロックの先頭フレーム `worst_frame` は、最初の準備用 64 フレームを含みます。1 条件につき 3,000 ブロックです。通常合成、プリセット巡回、連続制御の[測定コード](../Benchmarks/Offline.swift)は Swift です。

### 出力リミッター

大音量の後には、左右共通のゲインが約 80 ms の時定数で戻ります。次の 1 フレームでゲインが変わらず、単精度で 1 になるときは、十分小さいサンプルを Swift の SIMD でまとめて確認します。内部の倍精度のゲインは保持します。閾値に達したサンプルや非有限値は 1 フレームずつ処理します。先読みはありません。

`Scripts/benchmark-limiter.sh` は音源や出力機器を使いません。比較する場合は、同じリミッター API がある手元のコミットを `--against` に指定します。

```sh
Scripts/benchmark-limiter.sh --against "$(git rev-parse '0.16.0^{commit}')"
```

64、128、1,024 フレームで、左右別のバッファ（`planar`）と交互のバッファ（`interleaved`）を処理します。定常時（`quiet`）、ピークから 3 秒後（`rested`）、毎ブロックの大音量入力（`loud`）の 3 条件です。最初の 1 組を除き、順番を交互に入れ替えて 8 回測ります。`cpu_ns` は入力のコピーと出力の抜き取り検査を含む 1 ブロックあたりの平均スレッド CPU 時間です。単位はナノ秒です。音源全体の処理時間や出力遅延は別に測ります。

### ライブ演奏の CPU 時間と発音位置

Apple M4 Max で [各版の処理時間](Measurements.md) を比較しています。打鍵・離鍵の p99、曲全体の CPU 時間、時間枠の超過を調べられます。

0.6.1 では空きボイスの探索や使っていないエフェクトへの送信を減らし、Apple Silicon では補間とフィルター処理を組み合わせます。処理をまとめる範囲は、ホストが要求した音声と次の MIDI イベントまでです。バッファの追加、先読み、補間タップ数の削減はありません。アプリ側の設定はそのまま使えます。

```sh
Scripts/benchmark.sh --live-cpu --compare-timing --frames 64 --seconds 8 --bank "/path/to/bank.sf2"
```

この比較には既定で手元の Git タグ `0.50.0` を使います。現行版のみを測る場合は比較オプションを、生成した正弦波で試す場合は `--bank` とパスを省きます。出力機器は開きません。

48・96 kHz で、待機、単音、ペダル付きの8鍵、連続操作、連続操作とエフェクト、64鍵の和音を順に測ります。両版ともバンク0・プログラム0を事前展開し、最大64ボイスで `trimDefaultDelay` を有効にします。実際の発音数は音色のレイヤーや減衰により変わります。

`--compare-timing` は入力データと発音開始位置を照合します。波形ハッシュが異なる条件も出力します。

比較対象は既定でタグ `0.50.0` です。レート、フレーム数、ケース、ブロック数、MIDI 件数、発音開始フレームのいずれかが違うと失敗します。両版の波形ハッシュはそのまま表示します。波形の一致が必要な場合は従来の `--compare` を使ってください。

### 打鍵時の処理時間を測る

```sh
Scripts/benchmark.sh --note-on --compare-timing --frames 64 --notes 500 --bank "/path/to/bank.sf2"
```

[Swift の打鍵試験](../Benchmarks/Attacks.swift)は 48・96 kHz、最大 64 ボイスで、バンク 0 のプログラム 0 を事前展開し、`trimDefaultDelay` を有効にします。`--notes` は各条件の反復回数です。初めの 16 回は集計から除きます。`--compare` を付けると既定でタグ `0.50.0` と発音開始フレーム、最初のブロックの PCM ハッシュを照合します。

| 条件 | 測定する打鍵 | 直前の操作 |
| --- | ---: | --- |
| `single` | 1 鍵 | 消音 |
| `chord` | 8 鍵 | 消音 |
| `cluster` | 32 鍵 | 消音 |
| `held` | 8 鍵 | 64 鍵を押したまま 1 ブロック合成 |
| `releasing` | 8 鍵 | 上記の 64 鍵を離してさらに 1 ブロック合成 |

- `p50_us`、`p95_us`、`p99_us`、`max_us` は、Note On が届いた最初のブロックの合成にかかった実時間です。単位は µs です。`send_render_p99_us` には入力キューへの書き込みも含めます。音色の準備や先行する鍵の処理は除きます。
- `onset_frame` は最後の試行で振幅が最初に 0.000001 に達した位置です。先行音と区別できない 2 条件は `-1` とします。`late` は合成の実時間が 1 ブロックの長さを超えた回数で、スレッドの実行待ちも含みます。音声デバイスは開きません。

#### 鍵を離したとき

```sh
Scripts/benchmark.sh --note-off --compare-timing --frames 64 --notes 500 --bank "/path/to/bank.sf2"
```

[離鍵の試験](../Benchmarks/Attacks.swift)では、鍵番号 36〜99 を鳴らしてから、最後のパートに Note Off を送ります。準備とペダルの設定は計測の外です。48・96 kHz で 1 パート（最大 64 ボイス）と 4 パート（最大 256 ボイス）を使います。同じ鍵に複数の波形を重ねる SF2 では、上限に達して一部が消えている場合があります。

| 条件 | 測定するブロックの操作 |
| --- | --- |
| `lift` | 69 番の 1 鍵を離す |
| `liftChord` | 65〜72 番の 8 鍵を離す |
| `liftAll` | 全 64 鍵を離す |
| `liftPedal` | サステインペダルを踏んだまま 64 鍵を離す |
| `liftMissing` | 演奏していない隣のチャンネルへ同じ 64 鍵の Note Off を送る |

`onset_frame` は全条件で `-1`、`keys` は送信した Note Off の数です。余韻を含む最初のブロックの PCM を比較します。コールバックの時間は、指を離してから音が消えるまでの時間と区別してください。音が消える時刻は音色のリリースやペダルに左右されます。

鍵ごとに、どのボイスがその音を鳴らしているかをビットで記録します。64 ボイスで 1 KiB、256 ボイスで 4 KiB を準備時に確保します。該当するパートのうち、まだ鍵を押している最も古い打鍵のレイヤーをまとめて離します。

Apple シリコンでは、隣り合う 2 ボイスのフィルターに SIMD を使います。音程が一定で、フィルターが固定の区間や、カットオフだけがエンベロープに従って変わる区間が対象です。事前展開した音色に加え、ファイルから直接読む 16 ビットと 24 ビットの波形にも使えます。波形の端やループの折り返し、エンベロープの段階が変わる付近では各音を個別に処理します。2 音分の計算結果は元の順で合成します。2 音目の到着を待つことはありません。

#### ハイハットとピアノの負荷を比べる

```sh
Scripts/benchmark.sh --drums --compare --frames 64 --notes 500
Scripts/benchmark.sh --drums --compare --frames 64 --notes 500 --bank "/path/to/bank.sf2"
```

[打楽器の試験](../Benchmarks/Slots.swift) では、同時発音数の上限を 64、256、1,024 に変えて、同じフレーズを弾きます。上限まで同時に鳴らす試験は [発音数の上限に達したとき](#発音数の上限に達したとき) を参照してください。

SF2 に排他クラスが設定されていると、開いたハイハットを閉じたりペダルを踏んだりしたときに、直前の音を短く消せます。NeiroKit は通常の音をボイス配列の先頭側から、排他クラスを持つ音を末尾側から割り当てます。0.23 以降では、その間の未使用の連続区間を飛ばして処理します。ボイスを使う順序、左右に加算する順序、先読み、バッファの長さは変えません。

| 条件 | 打鍵時に鳴らす音 |
| --- | --- |
| `piano`、`chord` | ピアノの 69 番、または 52〜67 番の和音 |
| `snare`、`open` | スネア 38 番、またはオープンハイハット 46 番 |
| `close`、`pedal` | 46 番を鳴らしてから 42 番または 44 番 |
| `band` | 56〜63 番のピアノと 46 番を鳴らしてから 42 番 |

- 音源を省くと、正弦波のピアノとテスト用のキットを生成します。42・44・46 番を同じ排他クラスに置き、44 番には排他クラスのない音も重ねます。手元の SF2 を使う場合は、バンク 0 と 128 のプログラム 0 にこれらの鍵が必要です。実際の排他クラスやレイヤー数は SF2 によって異なります。
- GM、48・96 kHz、16〜256 フレームで測れます。ピアノとドラムを事前展開し、`trimDefaultDelay` を有効にして、CC91 と CC93 を 0 に設定します。16 回の予備演奏を除き、`--notes` 回ずつ測ります。
- `p50_us`、`p95_us`、`p99_us` と `late` は打鍵を処理する最初のブロックの実時間と時間枠の超過回数です。`incl_send99_us` は MIDI 送信から最初のブロックができるまで、`sustain_cpu_us` はその後 16 ブロックの平均スレッド CPU 時間です。いずれもスピーカーまでの遅延は含みません。
- `onset_frame` は測定後に残響を消して確認します。先に音を鳴らす `close`、`pedal`、`band` では `-1` です。`pcm_hash` は各回の最初と最後のブロック、および測定後の確認演奏を対象にしています。

#### ブレス操作の負荷を比べる

```sh
Scripts/benchmark.sh --breath-cpu --compare --seconds 4 --frames 64
Scripts/benchmark.sh --breath-cpu --bank /path/to/bank.sf2 --compare --trace-cpu
```

[ブレスを割り当てた演奏](MIDI.md#ブレスで-vl-音色の強弱を付ける)を、48・96 kHz で比較します。打鍵は 1 秒ごと、離鍵はその 900 ms 後です。1 音に毎秒 200 回、8 音と 32 音の和音に毎秒 1,000 回の CC2 を送ります。信号は 127 から 0 まで下がり、再び 127 に戻ります。

| 条件 | 演奏内容 |
| --- | --- |
| `held` | XG のピアノ。CC2 は送らない |
| `ordinary` | 同じピアノに CC2 を送る |
| `unassigned` | VL を選択し、ブレスの割り当てを追加しない |
| `pressure` | ブレスを圧力に割り当てる |
| `texture` | 圧力と息のノイズを同時に変える |

バンク 0 のプログラム 0 だけを準備し、VL の 97 / 112 / 0 でも同じピアノを使います。圧力とノイズは両版に同じ SysEx を送って指定します。これにより、設定項目がない版とも出力と処理時間を比べられます。SF2 独自の変調や制御を受けたときの更新時刻によっては、最初の 3 条件でも波形が異なります。

#### VL の和音とモノ演奏での離鍵

```sh
Scripts/benchmark.sh --vl-keys --compare-timing --frames 64 --notes 500 --bank "/path/to/bank.sf2"
```

音色差を避けるため、XG の MSB 97・LSB 112・プログラム 0 から、事前展開したバンク 0 のピアノを鳴らします。鍵 48〜55 と 60〜72 を使います。音源を省くと正弦波で試せます。

| 条件 | 計測するブロック |
| --- | --- |
| `vl-single` | 1 台を割り当てて無音から 69 番を弾く |
| `vl-free`、`vl-one`、`vl-eight` | 8 鍵を押したまま別の 8 鍵を追加する。順に割り当てなし、1 台、8 台 |
| `vl-recall`、`vl-replay` | モノで 60、61 の順に弾いた後、61 を離す場合と 60 を明示的に弾き直す場合を比べる |
| `vl-slide` | ポルタメントをオンにして 61 を離す |
| `vl-run` | 60〜68 を押した後、68 から 61 までの 8 鍵を降順で離す |

[パートの割り当て](MIDI.md#vl-のパート割り当て) と先に押した鍵の処理は計測前に行います。無音から始める `vl-single` だけが発音開始位置を報告します。[前の鍵への戻り](MIDI.md#vl-のモノ演奏で前の鍵に戻るとき)を含めて 0.50.0 と比較する場合は、`--compare` で波形ハッシュも照合できます。

#### リセットと同時に打鍵したとき

```sh
Scripts/benchmark.sh --reset --compare-timing --frames 64 --notes 500 --bank "/path/to/bank.sf2"
```

リバーブとコーラスに送った 8 鍵の和音を 1 ブロック合成し、次のブロックの先頭でパニック、GM System On、GS Reset、XG System On のいずれかと新しい打鍵をまとめて処理します。GS は SC-55 と SC-88Pro、XG は XG と XGlite の各設定で調べます。各設定で単音と 8 鍵を 48・96 kHz で測ります。さらに `xg-edited` では全 4 組のドラム設定で各 2 鍵のレベルや Note Off、EQ、ハイパスを計測前に変えます。通常の 24 条件にこの 4 条件を加えます。

`p50_us` などにはリセット処理とその直後の打鍵が入ります。`--compare` は発音位置と最初のブロックの波形ハッシュも照合します。`--suite` にもこの試験を含めます。デバイスの入出力や外部機器での初期化待ち時間は測りません。

#### 発音数の上限に達したとき

```sh
Scripts/benchmark.sh --saturation --compare-timing --frames 64 --notes 500 --bank "/path/to/bank.sf2"
```

XG と初代 SC-55 の各モードで、64 ボイスの楽器に 64 鍵を送った後、パート 1 に 8 鍵を追加したブロックを測ります。音源のレイヤー数や鍵域によって実際の発音数は変わります。`held`、`releasing` はパート 1 で保持中、離鍵後の条件です。`spread` は打楽器を除く 15 パートに順番に振り分け、`protected` はパート 1 以外の 14 パートで 1 鍵ずつ鳴らしてからパート 1 に 50 鍵を送ります。[予約による消音順](MIDI.md#同時発音数と予約)を変えた前後で負荷を比べられます。

前の音と重なるため全条件で `onset_frame` は `-1` です。`--compare-timing` は 0.50.0 とレート、フレーム数、条件、試行数、追加の鍵数、発音位置の欄を照合します。残る音が違う場合に備え、波形ハッシュを表示して比較の判定から外します。`--saturation --compare` では 0.50.0 と波形ハッシュまで照合します。`--suite --compare` も同じ検査を行います。

#### 和音を鳴らし始めるとき

重いピアノ音色などで、多数の鍵を同時に押したときだけ音が途切れる場合に使います。Mac 上で [ライブ入力](../Benchmarks/Burst.swift) に和音を送り、音声機器を開かずに最初の 2 ブロックを測ります。コマンドはリポジトリ直下で実行します。

```sh
Scripts/benchmark-burst.sh "/path/to/bank.sf2"
Scripts/benchmark-burst.sh --compare --rounds 4 "/path/to/bank.sf2" 48000 64 180 single 1,8,64,256 gm,gm2,gs,xg,varied
```

2 行目は 48 kHz、64 フレームで、各条件 180 回を 4 周します。手元の Git タグ `0.56.0` と現在のソースに同じドライバーをリンクし、先に測る版を周ごとに入れ替えます。別の互換コミットを調べる場合は、信頼できるリビジョンを `--compare-with REV` で指定できます。入力条件、測定した最初の発音位置、波形ハッシュが異なると比較を停止します。

- バンク 0、PC 0 のサンプルを 256 MiB まで準備し、既定のディレイ短縮を有効にします。最大 1,024 ボイスで、1〜256 鍵を最大 8 パートに分けて送ります。1 鍵で何ボイス使うかは音源で変わります。`single` は 1 メッセージずつ、`batch` は 1 回で全鍵をキューに送ります。
- `gs` は SC-88Pro、`varied` は GM2 でパートごとに明るさを変え、最初の演奏パートにモジュレーションをかけます。各試行の前に前回の音を止め、制御メッセージを反映します。初めの 16 試行は集計から外します。
- `start` は入力を取り込んで発音するブロック、`next` は直後のブロックです。CPU 時間と経過時間を µs で記録します。計時の呼び出しによるわずかな差があります。`cpu_late` と `wall_late` は 1 ブロック分を超えた回数、`both_late` は同じ試行で両方が超えた回数です。送信側の処理、機器までの遅延、波形の集計時間は含みません。
- 2 行の `onset` と `pcm` は共通です。`onset` は集計対象の最初の試行で左右どちらかの絶対値が 10⁻⁷ 以上になるフレーム位置です。先頭を 0 とします。2 ブロック以内に信号が出なければフレーム数を増やしてください。`pcm` は集計対象の全試行で両ブロックの波形を順に取り込んだハッシュです。

#### 上限で和音を追加したとき

発音中の音を残したまま別の和音を重ねると、空きが足りずに先に鳴らした音を止めることがあります。NeiroKit は [パートごとの予約と優先度](MIDI.md#同時発音数と予約) に従って、止めるボイスをレイヤーごとに選びます。上限が 128 ボイス以上で、次の合成までに 3 回目の入れ替えが必要になると、連続した 16 ボイスごとに候補を記録し、さらに 8 組ごとに候補を 1 つに絞ります。同順位なら元のスロット順で選びます。次の入れ替えでは、候補が変わらない区間をもう一度調べずに済みます。上限が 64 の標準設定や、1 回の打鍵で 2 ボイスだけ入れ替える場合は従来どおりです。離鍵やレガートで優先度が変わった箇所は計算し直します。音を合成した後はすべての候補を破棄します。

[測定スクリプト](../Scripts/benchmark-replacements.sh) は Mac 上で動作し、機器の設定を変更しません。既定の条件は音源ファイルだけで実行できます。2 つ目のコマンドでは、手元の Git タグ `0.50.0` と同じ[ドライバー](../Benchmarks/Replacement.swift)で比較し、入力条件と波形ハッシュも照合します。

```sh
Scripts/benchmark-replacements.sh "/path/to/bank.sf2"
Scripts/benchmark-replacements.sh --compare "/path/to/bank.sf2" 96000 64 500 trace 64,256,1024 1,8,32 held,tails,parts,split,xg,gs,mixed
```

引数は SF2、サンプルレート（48000・96000）、フレーム数（16・32・64）、試行数（1〜5000）、時計、同時発音上限（1〜1024）、追加の鍵数（1〜48）、演奏の順です。最後の 3 項目はコンマ区切りで複数指定できます。バンク 0、プログラム 0 の鍵域 36〜99 を使います。

- `held` は 1 パートで音を保持し、`tails` は全鍵を離して余韻が続く間に弾きます。`parts` は 15 パートに分け、`split` は両ポートの 30 パートに分けて使います。
- `xg` と `gs` は XG と初代 SC-55 を選びます。同じ鍵を重ねて以前の音を消さないように、64 鍵ごとに次の旋律パートに移ります。`mixed` は XG で両ポートの旋律パートに分散します。
- `host` は MIDI を即座に処理し、計測前に実際の発音数が上限に達したことを確認します。`live` は同じ入力をキューに送り、楽器側で SF2 の標準の発音待ちを短縮します。各条件で鍵を追加しない対照を 2 回測り、対照が安定し、追加後の出力が異なることも確認します。鍵域の不足や短い余韻などで条件を満たせない SF2 では中止します。
- `p50`、`p99`、`peak` は最初のメッセージを送る直前から最初のブロックの合成完了まで、`send50`、`send99` は送信部分の所要時間です。単位は µs です。送信の中で `host` はボイスを選び、`live` はイベントを登録します。`late` は送信と合成の合計が時間枠を超えた回数です。
- `wall` は経過時間だけを測ります。`trace` はこの区間の外側でスレッドの CPU 時間も取得し、平均と最大の µs、CPU 時間の超過回数、両方の超過回数を記録します。CPU 関連の 4 列は `wall` では 0 です。
- `pcm` は計測したブロックと、さらに約 2 ms 分のブロックを処理した最後のブロックから計算します。既存の音が重なるため、単独の発音位置は測りません。入力方法が同じ行を版の間で比較してください。

#### 同じ鍵を複数パートで鳴らす

Apple Silicon では、事前展開した音色を多数重ねるとき、2 ボイスずつ補間したサンプルを同じ合成ブロック内で再利用します。例として、同じピアノを左右に振り分けて同時に弾く場合があります。両方の波形データ、読み取り位置、再生速度と補間用フィルターがそれぞれ一致するときに限ります。音量、パン、フィルターの履歴、エフェクトへの送りは各音で独立しています。

この処理は、ボイスを使っている 2 つの範囲が合計 192 枠以上で、合成区間が 32 フレーム以上のときに限ります。音程やフィルターが一定の 2 音は、フィルターの係数と直前の入出力を照合します。両方とも一致すれば、フィルターを通った値を共有できます。音量と音量エンベロープの変化も一致する場合は、音量をかけた後の結果を使えます。各ボイスの再生位置とエンベロープはそれぞれ進め、パンやエフェクトの送り量を個別に適用します。

同じ鍵でも、パートごとの音量を変えるとフィルターの出力にかける倍率が異なります。直前に共有を試した区間でこの違いがあった場合、今回は音量をかける前の値を保存します。これで 2 つ目のパートのために同じフィルターを計算し直す回数を減らせます。前回の情報は保存方法を選ぶための 2 つの 64 ビット値だけです。以前の波形は使いません。音量エンベロープは元の順序で進め、各音に対する 4 フレーム分の音量計算をまとめて行います。

1 回の合成は最大 64 フレームです。途中で MIDI を受けて合成を区切れば、共有した結果もそこで破棄します。打鍵時刻、音を加算する順序、出力バッファ長は変わりません。事前展開したサンプルがあり、ボイス枠を 192 以上に設定すると、合成器の作成時に約 83.5 KiB の作業領域を確保します。このうち約 47.5 KiB は、0.47.0 で追加したフィルター結果の共有に使います。既定の 64 ボイスで使う `LiveInstrument` にこの領域は必要ありません。

次の 3 条件では、バンク 0 のプログラム 0 を 2 ポートの旋律パートに分け、パートごとに音量、パン、明るさを変えます。1 つの鍵に複数のレイヤーがある場合は、各レイヤーが 1 ボイスを使います。

| 演奏 | 伴奏の違い |
| --- | --- |
| `layered` | 各パートで同じ音程を同時に鳴らす |
| `detuned` | 開始時刻をそろえ、パートごとに異なるピッチベンドを送る |
| `staggered` | 音程をそろえ、10 パートずつ 1 ブロック間隔で鳴らす |

```sh
Scripts/benchmark-replacements.sh --compare --rounds 10 "/path/to/bank.sf2" 96000 64 120 trace 64,256,1024 1,8,32 layered,detuned,staggered
```

`round`、`voices`、`keys`、`load`、`kind` が同じ行で `cpuMean` と `p99` を比較します。`late` は経過時間、`lateCPU` はスレッドの CPU 時間、`both` はその両方が 1 ブロック分の時間を超えた回数です。音源によって同時に使うボイス数とサンプルが異なります。普段の演奏でピッチをずらす場合は `detuned` も確認してください。

この 3 条件の `pcm` には、追加の鍵を押す前の伴奏も 1 回分含めます。例えば 64 ボイスで 2 レイヤーの鍵を 32 個追加すると、伴奏がすべて置き換わり、打鍵後の波形だけでは伴奏の違いを確認できない場合があります。

#### 短い区間での和音の合成

出力バッファが 512 フレームでも、先頭から 12 フレーム後に MIDI イベントがあれば、まずその 12 フレームを合成します。Apple Silicon では、音程とフィルターが安定した 2 音を 1 フレームからまとめて処理できます。音の立ち上がりやループの折り返しなど、区間の途中で処理を変える必要があれば各音を個別に合成します。ビブラートやフィルターの変化を扱う処理の区切りは従来どおりです。

補間結果を別のボイスと共有しない場合は、同じ区間内で 2 フレーム分ずつ補間してから、フィルターを時刻順に通します。波形の読み出し位置は 1 フレームごとに進めます。区間を越えて先の音を合成したり、MIDI 入力や出力を待たせたりしません。

次の例では出力機器を開かず、1 回に合成するフレーム数を指定します。12 フレームは短い区間の負荷を調べる値です。デバイスのバッファ長を変更する必要はありません。

```sh
Scripts/benchmark.sh --xg-cpu --bank "$SF2" --frames 12 --seconds 2 --compare
Scripts/benchmark.sh --mixer-cpu --bank "$SF2" --frames 64 --seconds 3 --compare
```

#### 短いバッファで同時発音の負荷を測る

0.35.0 では Apple Silicon で 2 音を並べて合成する際に、読み出し位置、速度、補間用の係数がそろえば、両方の音で係数を共有します。展開済みの同じ波形を同じ位置で読む場合は補間も 1 回で済みます。各音のフィルターの履歴と音量は別々に保ちます。次の制御時点でフィルターの動きが止まる場合も、16 フレームからこの処理を使えます。音符の時刻やバッファ長を変える設定は不要です。

効果は音源のレイヤー構成や音の重なり方で変わります。手元の SF2 で調べるには、タグ `0.50.0` を取得し、ほかの重い処理がない状態で次を実行します。同じ打鍵を両版に送り、先に測る版を毎回入れ替えます。

```sh
for frames in 16 32 64; do
    Scripts/benchmark-replacements.sh --compare --rounds 6 "/path/to/bank.sf2" \
        96000 "$frames" 160 trace 1024 1,32 held,tails,mixed > "chords-$frames.csv"
done
```

`--rounds` は `--compare` の後に付け、2〜20 の偶数を指定します。CSV 先頭の `round` が同じ 2 版を、同一条件で比べます。先に CPU 時間の差を各組で求め、組ごとの中央値を取ります。次に p99 と時間枠を超えた回数を確認します。96 kHz の 16 フレームでは約 167 µs の間に送信と合成を終える必要があります。この試験は高負荷時の余裕を測るもので、実際に耳に届くまでの遅延は含みません。すべての組で入力条件と波形ハッシュが初回と一致した場合だけ CSV を出力します。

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

### ビブラートをかけた和音の負荷を測る

Apple Silicon では、事前展開した音色でビブラートの制御時点がそろったとき、隣り合う 2 ボイスの補間とフィルターを並行して計算します。片方の鍵の音量やフィルターを変えても、もう片方の設定や履歴は独立しています。計算のために MIDI を待たせたり、音声バッファを増やしたりする設定は不要です。

```sh
Scripts/benchmark.sh --vibrato-cpu --bank /path/to/bank.sf2 --compare --frames 64 --seconds 4
Scripts/benchmark.sh --vibrato-cpu --compare --frames 128 --seconds 4 --trace-cpu
```

[測定プログラム](../Benchmarks/Instrument.swift)は XG のパート 1 で、バンク 0・プログラム 0 の音色を使います。上限は 64 ボイスです。各秒の先頭で 1・8・32 鍵を弾き、各鍵を 900 ms 後に離します。48 kHz と 96 kHz で計 28 条件です。`--compare` は既定で Git タグ `0.50.0` と発音位置、イベント数、ブロック数、左右の波形ハッシュを照合します。時間を比較するときは、同じ SF2 とフレーム数を使ってください。

| 条件 | ホイール（CC1） | XG の音量変調の深さ | 打鍵 |
| --- | ---: | ---: | --- |
| `plain` | 0 | 0 | 同時 |
| `pitch` | 96 | 0 | 同時 |
| `level` | 96 | 32 | 同時 |
| `offset` | 96 | 32 | 8・32 鍵を 5 フレームずつずらす |
| `sweep` | 32〜96 を 200 Hz で更新 | 32 | 同時 |

SF2 自体にビブラートや音量変調の指定がある場合、ホイールを 0 にしても変調が残ることがあります。音色のレイヤー、ループの短さ、ピッチベンドやほかの制御の組み合わせによって、2 ボイスを並行して処理できる割合が変わります。制御時点がずれた場合や、途中でループ境界をまたぐ場合は、元の順番で個々のボイスを処理します。

### パート数と連続操作の負荷を比べる

```sh
Scripts/benchmark.sh --parts-cpu --compare --frames 64 --seconds 4
Scripts/benchmark.sh --parts-cpu --bank /path/to/bank.sf2 --compare --trace-cpu
```

1 パートで 8 鍵、8 パートで各 8 鍵、32 パートで各 2 鍵と各 8 鍵を押さえ、48 kHz と 96 kHz でまず 68 条件を測ります。たとえば `parts-keyboard-32x2` なら、ポート A、B の全 32 パートが 2 鍵ずつ押さえ、パンを動かしながら別の鍵を演奏します。

音色は全パートで事前に展開したバンク 0、プログラム 0 に固定します。各秒の先頭で和音を弾き、800 ms 後に離します。上限は 1,024 ボイスです。SF2 のステレオや重ねた音色は 1 鍵で複数のボイスを使います。操作は 8 ms 周期で、測定時間には MIDI キューへの送信と次の合成を含みます。

| 条件 | 和音に加える操作 |
| --- | --- |
| `held` | 操作なし |
| `single` | 1 パートずつ順にエクスプレッションを変更 |
| `pan` | 全パートのパンを同時に変更 |
| `staggered` | パートごとに送信時刻を等間隔にずらしてパンを変更 |
| `bend` | 全パートのピッチベンドを同時に変更 |
| `pedals` | 全パートでダンパーとソステヌートを交互に操作 |
| `gaps` | 各秒の 125 ms 後に 4 分の 3 のパートを CC120 で消音し、全パートのパン操作を継続 |
| `repeatKey` | 1 パートずつ順に 4 ms の短い音を追加 |
| `keyboard` | 全パートのパンを変更し、64 ms ごとに同じ時刻で別の鍵を 24 ms 押す |

`layers-` で始まる 16 条件も同じコマンドで測ります。XG で 2 ポートのチャンネル 10 を旋律用に切り替え、32 パートに 8 鍵ずつ送ります。以下の 8 種類を 48 kHz と 96 kHz で試します。

| 条件 | パートごとに変えるもの |
| --- | --- |
| `held`、`pan` | 操作なし、またはパンのみ |
| `level`、`strength` | CC7 の音量、または打鍵のベロシティ |
| `brightness` | CC74 の明るさ |
| `history` | CC74 を変更し、8 ms 後に全パートを 64 に戻す。戻した後もしばらく異なるフィルター履歴が残る |
| `sends` | リバーブとコーラスへの送り量 |
| `releaseOrder` | 離鍵を 5 ms 刻みでずらす |

1 パートでは `staggered` と `gaps` を省きます。最初の和音には音色の立ち上がりが含まれます。`onset_frame` は曲頭からの最初の発音位置で、個々の打鍵が耳に届くまでの時間は含みません。実機では[出力機器での測定](#出力機器での測定)も行ってください。

この試験に限り、通常の列に続いて、入力の種類別に `blocks`、`events`、`p50_us`、`p99_us`、`max_us`、`late` を出します。たとえば `attack_p99_us` は、最初のブロックを除き、打鍵を含むブロックの処理時間の p99 です。`attack_blocks` が 100 未満なら p99 は最大値と同じです。ブロックが 0 個なら時間の欄は空です。

各ブロックを計測後、次の順に 1 つだけに分類します。打鍵と同時にパンを動かしたブロックは `attack` に入り、両方の処理時間が含まれます。

1. `initial` は最初のブロックです。
2. `attack` は 1 つ以上の Note On を含みます。ベロシティ 0 は離鍵として扱います。
3. `release` は離鍵、CC120 または CC123 を含みます。
4. `control` はそのほかの MIDI 入力を含みます。ペダルの操作も対象です。
5. `plain` は入力がないブロックです。

パート単位の操作では、事前に確保したビット列を使って、そのパートで鳴っているボイスを元の順で探します。ビット列の追加分は 256 ボイスなら 1 KiB、1,024 ボイスなら 4 KiB です。先読みや音声バッファの設定は変えません。

ハイハットなど SF2 の排他クラスが指定された打鍵では、同じパートの同じ音色から、止める対象だけを選びます。発音枠の末尾から空きを探し、満杯のときは従来の発音数予約と置き換え規則を使います。VL の同時発音数を制限するときも、指定されたパート内だけで残す音を決めます。

[2 ポートのテスト](../Tests/NeiroKitTests/PartUpdateTests.swift) では、バッファの最後のフレームでポート A の音を止め、次の先頭でポート B が空いた発音枠を使います。両ポートが同じ MIDI チャンネル番号を使い、イベントが時刻順に届かない場合も、B だけを鳴らした結果と比較します。

### パンとエフェクトの送りを動かす

```sh
Scripts/benchmark.sh --mixer-cpu --bank "/path/to/bank.sf2" --seconds 4
```

[Swift の試験](../Benchmarks/Instrument.swift)では、SC-88Pro のパート 1 で 1 秒ごとに和音を弾き、900 ms で離鍵します。比較する両版ともパート 1 の[連打時の設定](MIDI.md#gs-で同じ鍵を弾き直したとき)を Full Multi にします。余韻が長い音色で、前の音が重なる数の違いをミキサーの負荷の差に含めないためです。挿入エフェクトをバイパスし、リバーブ・コーラス・ディレイへの送りは有効です。48 kHz と 96 kHz で次の 5 条件をそれぞれ測ります。`--suite` にも含まれます。

| 条件 | 鍵数 | MIDI 操作 |
| --- | ---: | --- |
| `mix-held` | 32 | 追加の操作なし |
| `mix-pan` | 32 | パン（CC10）を毎秒 1,000 回変更 |
| `mix-sends` | 32 | CC91・93・94 の 3 つを同時に毎秒 1,000 回変更 |
| `mix-combined` | 8 | 4 つの操作を同時に毎秒 200 回変更 |
| `mix-spread` | 32 | 4 つの操作を 0.25 ms 間隔で 1 つずつ、毎秒 1,000 組変更 |

NeiroKit は読み込み時に、SF2 の主入力・副入力と変調先から、どの MIDI 操作に全体の再計算が必要かを音色の領域ごとに調べます。例えば、CC10 がフィルターにも割り当てられていれば両方を更新します。キューの先読みや演奏のバッファ長は変わりません。

#### パンと送りを動かしたときの負荷

Apple M4 Max で 48・96 kHz、64 フレームのまま、パンか送りを変える 8 条件を測りました。ブロック当たりの CPU 時間は、0.14.0 比で 2 音源それぞれ 15.45%・16.62%、音の補正をそろえた比較用の版からは 19.63%・20.37% 短縮しました。いずれも条件別変化率の中央値です。操作を加えない場合の差は小さく、すべての演奏で同じだけ軽くなるわけではありません。

表は 96 kHz での測定例です。左から **0.14.0 → [音の補正のみ](https://github.com/shunnag/NeiroKit/commit/dee3ea802f8079e35d7f5c2c40acc968ceb33219) → 0.15.0** の順で、各値は測定順を入れ替えた 10 組の中央値です。1 回 4 秒で、1 ブロックの時間枠は約 667 µs です。CPU 時間は合成スレッドで消費した時間の平均、p99 は MIDI の投入と合成にかかった実時間の 99 パーセンタイルです。変化率は同じ組の補正のみの版に対する CPU 時間の変化を計算してから中央値を取りました。

| 音源 | 条件 | CPU 時間（µs） | 高速化による変化 | 実時間 p99（µs） |
| --- | --- | ---: | ---: | ---: |
| 音源 A | `mix-held` | 13.58 → 13.58 → 13.50 | -0.55% | 23.67 → 23.56 → 23.75 |
| 音源 A | `mix-pan` | 16.00 → 16.58 → 14.11 | -14.95% | 26.31 → 27.19 → 24.94 |
| 音源 A | `mix-sends` | 17.80 → 18.44 → 15.79 | -14.44% | 28.42 → 29.48 → 26.67 |
| 音源 A | `mix-combined` | 9.12 → 9.16 → 8.97 | -2.25% | 14.94 → 15.06 → 13.77 |
| 音源 A | `mix-spread` | 25.41 → 27.91 → 17.53 | -37.15% | 35.77 → 39.27 → 30.98 |
| 音源 B | `mix-held` | 11.21 → 11.19 → 11.22 | +0.41% | 17.35 → 17.19 → 17.71 |
| 音源 B | `mix-pan` | 13.36 → 13.84 → 11.71 | -15.40% | 20.90 → 22.38 → 19.08 |
| 音源 B | `mix-sends` | 15.12 → 15.60 → 13.36 | -14.28% | 23.56 → 24.35 → 19.92 |
| 音源 B | `mix-combined` | 5.21 → 5.21 → 5.06 | -2.72% | 9.15 → 9.92 → 8.69 |
| 音源 B | `mix-spread` | 21.61 → 23.57 → 14.80 | -37.29% | 32.81 → 36.00 → 24.00 |

- 追加操作がある 8 条件の実時間 p99 は、補正のみの版から A で 9.83%、B で 21.31% 短縮しました。操作のない 2 条件も含め各版・各音源 45 万ブロックで期限超過は 0 でした。補正のみの版と 0.15.0 で波形と発音位置がすべて一致しました。
- 96 kHz の単音を別に 5,000 回測りました。最初のブロックの合成時間の中央値は A で 1.58 → 1.58 → 1.58 µs、B で 0.88 → 0.92 → 0.90 µs でした。機器への出力時間は含みません。

パンと送りを含め、通常の打鍵、初期化直後、発音数の上限、連続操作、通常演奏、XG、GS も同じ 3 版で測りました。音源 A の GS は 0.14.0 と比べて 130 条件中 10 件で発音の検出位置が 1〜2 フレーム動きました。これは SF2 の応答で振幅が変わった影響です。音の補正のみと 0.15.0 の間では、全試験で波形が一致しました。

音源 B の XG 試験で、0.14.0 の 1,755,000 ブロック中 11 件が時間枠を超えました。同じ音源での GS 挿入試験は、補正のみの版で 2,925,000 ブロック中 17 件の超過がありました。0.15.0 の超過はどちらも 0 件です。実時間とスレッド CPU 時間を個別に記録して同じ試験を繰り返すと、両方の音源・全 3 版で XG と GS の超過は 0 件でした。初回の原因は不明で、これらの値だけで音の途切れが解消したとはいえません。

### GS でエフェクト別に測る

```sh
Scripts/benchmark.sh --gs-cpu --compare-timing --seconds 4 --frames 64 --bank "/path/to/bank.sf2"
```

[Swift の測定プログラム](../Benchmarks/Instrument.swift) は、SC-88Pro のパート 1 でバイパスと [64種類の挿入](MIDI.md#gs-の挿入エフェクト) を測ります。パンと送りの試験と同様に、連打の設定は Full Multi にそろえます。`gs-0000` がバイパス、残りの4桁が各タイプの16進表記です。音源を省くとテスト用の正弦波を生成します。`--compare` は全 65 条件で、発音位置と左右の波形ハッシュを 0.50.0 と照合します。各タイプとコーラス・ディレイの設定は計測前に両版に同じ GS DT1 を送ってそろえます。8鍵の和音を毎秒3回弾き、ペダルに加えて毎秒200回のベンド、ブレスコントローラーとエクスプレッションを送ります。挿入の制御元 1 は CC2 に設定します。これはモジュレーションホイールの初期ビブラート量の違いがエフェクト比較に入るのを防ぐためです。

`onset_frame` は出力の絶対値が初めて `0.000001` 以上になったフレームです。たとえば Lo-Fi は音量を粗い段階に丸めるため、弱い立ち上がりは数値が 0 のままになることがあります。音源のアタックやエフェクトの設定によっても値が変わります。デバイスの伝送時間は含みません。

#### Gate Reverb を単音と和音で測る

```sh
Scripts/benchmark.sh --gate-cpu --compare --frames 64 --seconds 4 --bank "/path/to/bank.sf2"
Scripts/benchmark.sh --gate-cpu --compare --frames 64 --seconds 4 --swiftpm --trace-cpu
```

GS の挿入エフェクト `01 56` を単音と 8 鍵の和音で測ります。48・96 kHz でそれぞれ下の 6 条件を演奏します。2 行目は SwiftPM でビルドし、テスト用の正弦波で動かす例です。手元の音源で比較するには両方に同じ `--bank` を指定してください。

| 条件名 | タイプ | プリディレイ | ゲート時間 |
| --- | ---: | ---: | ---: |
| `bypass` | オフ | — | — |
| `normal` | 0 | 5 | 12 |
| `reverse` | 1 | 29 | 2 |
| `sweep1` | 2 | 0 | 0 |
| `sweep2` | 3 | 25 | 3 |
| `long` | 0 | 127 | 99 |

表の数値は GS DT1 のアドレス `40 03 03`〜`40 03 05` に送るデータを十進数で表したものです。8 鍵の `normal` と `bypass` は `--gs-cpu` の `gs-0156` と `gs-0000` と同じ演奏です。出力の一致は `onset_frame` と `pcm_hash`、負荷は `cpu_us` と `p99_us` で確認します。

合成側は、32 本の反射音の加算順を保ち、連続する複数のフレームを Swift の SIMD 型で計算します。開始直後やブロック端などでは 1 フレームずつ処理します。次のブロックを待つ処理や先読みはありません。

### XG でエフェクト別に測る

```sh
Scripts/benchmark.sh --xg-cpu --compare-timing --frames 64 --seconds 8 --bank "/path/to/bank.sf2"
```

同じ時刻付き MIDI を XG モードで再生します。`--xg-cpu` の比較対象は、生成音源でも手元の SF2 でも `0.50.0` です。音源によっては、CC91 や CC93 を 0 にしても SF2 側にエフェクトへの送りが残ります。直接音の比較では SysEx でリバーブとコーラス自体をオフにします。

- `xg-dry` と `xg-pedal` は直接音です。ペダル付きの演奏にはホイール、ベンド、エクスプレッションも含みます。
- `xg-pressure` はペダル演奏にチャンネルプレッシャーを加えます。XG モードでは初期状態で圧力によるビブラートがかからなくなり、0.9.0 と波形が変わります。
- `xg-single` は初期設定の単音です。`room` はリバーブ、`chorus` はコーラス、`both` と `chord` は両方を使います。`chain` はさらにコンプレッサー、オーバードライブ、オートパンを直列に通すため、音の立ち上がりが変わります。
- `--compare` は `chain` を含む全条件でイベント数とブロック数、発音開始フレーム、左右の PCM ハッシュを比較します。耳に届くまでの時間に含まれる出力機器の遅延は、これらの値に含みません。

### XG のコーラスを種類ごとに測る

```sh
Scripts/benchmark.sh --xg-motion --compare-timing --frames 64 --seconds 4 --bank "/path/to/bank.sf2"
Scripts/benchmark.sh --xg-motion --swiftpm --compare-timing --frames 64 --seconds 4 --bank "/path/to/bank.sf2"
```

[Swift の演奏試験](../Benchmarks/Instrument.swift)で、リバーブを無効にし、CC93 を 64 にします。XG のコーラスに以下の 6 種類を順に設定します。タイプの LSB は 0 です。

| 試験名 | MSB（16 進） | 種類 |
| --- | --- | --- |
| `chorus` | 41 | コーラス |
| `celeste` | 42 | セレステ |
| `flanger` | 43 | フランジャー |
| `symphonic` | 44 | シンフォニック |
| `phaser` | 48 | フェイザー |
| `ensemble` | 57 | アンサンブルデチューン |

`-1` は A4 を 1 秒ごとに 800 ms ずつ鳴らします。`-8` は毎秒 3 回の 8 鍵の和音とペダル、毎秒 200 回のベンド・ホイール・チャンネルプレッシャー・エクスプレッションを組み合わせます。48 kHz と 96 kHz で計 24 条件です。各プログラムの設定と SysEx の送信は測定前に済ませます。

`--swiftpm` を加えると、NeiroPlayer で使うのと同じ Swift パッケージの `NeiroEngine` ターゲットを Release でビルドします。省略時は XCFramework のビルドスクリプトと同じ設定を使います。Swift コンパイラによるインライン化や一時コピーの有無はビルド方法で変わるため、実際のアプリに合わせて選んでください。比較時は両版で同じビルド方法を使います。

`--live-cpu`、`--xg-cpu`、`--xg-motion`、`--gs-cpu`、`--gate-cpu`、`--mixer-cpu`、`--controllers` に `--trace-cpu` を追加すると、実時間と CPU 時間をブロック単位で測ります。

```sh
Scripts/benchmark.sh --xg-motion --swiftpm --trace-cpu --frames 64 --seconds 4 --bank "/path/to/bank.sf2"
```

| 追加列 | 意味 |
| --- | --- |
| `worst_frame` | 最も時間がかかったブロックの先頭フレーム。演奏の先頭は 0 |
| `worst_cpu_us` | 同じブロックでのスレッド CPU 時間（µs） |
| `late_both` | 実時間と CPU 時間がともに 1 ブロック分の時間を超えた回数 |
| `max_late_cpu_us` | 実時間の超過があったブロックのうち最も長い CPU 時間（µs）。超過なしなら 0 |

CPU 時間の計測には実時間用の時計を読む時間も含みます。CPU 時間が短くても実時間が延びた場合、合成スレッドが実行されなかった時間が含まれる可能性があります。これだけで音切れの原因は判定できません。通常の測定を先に行い、同じ設定で診断時にだけオプションを付けてください。2 回目の演奏ではブロックごとの計時をせず、通常と同じ方法で `cpu_us` を測ります。

#### コーラスの種類と音数による負荷の変化

Apple M4 Max で、2 種類の SF2 を使って 0.15.0 → 0.16.0 を比較しました。64 フレームのまま、先に測る版を交互に入れ替えて 10 組測定しました。1 条件は 6 秒間です。波形のハッシュと最初に音を検出したフレームはすべての条件で一致しました。

| 音源 | ビルド | 単音の CPU | 8 鍵の CPU | CPU 時間が短縮した条件 | 全条件の p99 | 超過 |
| --- | --- | --- | --- | --- | --- | --- |
| A | XCFramework | -7.86% | -0.43% | 22 / 24 | -2.22% | 0 → 0 |
| A | SwiftPM | -29.19% | -3.47% | 24 / 24 | -12.06% | 0 → 0 |
| B | XCFramework | -9.40% | -1.39% | 22 / 24 | -3.02% | 0 → 0 |
| B | SwiftPM | -33.17% | -5.92% | 24 / 24 | -17.66% | 0 → 0 |

CPU は 1 ブロック当たりの平均スレッド CPU 時間、p99 は MIDI の送信と合成にかかった実時間の 99 パーセンタイルです。各組の変化率から条件ごとの中央値を求めました。単音と 8 鍵の列はそれぞれ 12 条件、p99 は 24 条件の中央値です。超過は各版 1,620,000 ブロックのうち処理時間が再生時間より長かった回数です。時間枠は 48 kHz で約 1,333 µs、96 kHz で約 667 µs です。

このほか、通常演奏、GS 挿入、XG の各種エフェクト、パンと送り、打鍵と連続操作を確認しました。コーラスを含む各版・各音源 13,275,000 回の計測で、時間枠の超過は音源 B の「パンと送り」で 1 → 0 件、音源 B の「GS 挿入」で 1 → 0 件でした。

ブロックごとのスレッド CPU 時間を加えて別に測ると、次の結果になりました。音源 A の「GS 挿入」は各版 2,925,000 ブロック中、実時間の超過が 10 → 7 件、CPU 時間も超えたものが 0 → 0 件でした。超過は第 5 組に集中しました。超過時の CPU 時間は両版を通じて最大 117.7 µs でした。通常の測定とは計測の負荷も異なります。いずれもオフラインの計測で、出力機器や通信による音切れは測定の対象外です。

同じ Mac で [曲全体の処理時間](#曲を使って処理時間を測る) も測りました。7 曲は XG 系 3 曲と GS 系 4 曲、50 曲は XG の短い曲です。各曲の冒頭から最後まで 64 フレームずつ合成し、最初の 1 組を集計から外しました。曲ごとの変化率は各組の中央値、表の変化率はその曲間の中央値です。2 組の結果は参考値です。

| 音源 | 曲数 | kHz | 組数 | 1 曲ごとの CPU | 実時間 p99 | CPU 時間が短縮した曲 | 超過 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| A | 7 | 48 | 10 | -2.76% | -2.07% | 7 / 7 | 0 → 82 |
| A | 7 | 96 | 10 | -1.41% | -1.03% | 7 / 7 | 3 → 39 |
| A | 50 | 48 | 2 | -2.33% | -1.76% | 41 / 50 | 0 → 0 |
| B | 7 | 48 | 10 | -0.36% | -1.43% | 6 / 7 | 0 → 0 |
| B | 7 | 96 | 10 | -0.58% | -1.46% | 7 / 7 | 0 → 26 |
| B | 50 | 48 | 2 | -1.14% | -1.96% | 40 / 50 | 0 → 1 |

同じ 7 曲を別に 2 組測り、ブロックごとにスレッド CPU 時間も記録しました。48 kHz では各版・各音源 2,121,090 ブロックのうち実時間の超過が音源 A で 0 → 18 件（うち CPU 時間も超過 0 → 0 件）・音源 B で 0 → 1 件（うち CPU 時間も超過 0 → 0 件）でした。96 kHz では各版・各音源 4,242,176 ブロックのうち実時間の超過が音源 A で 25 → 211 件（うち CPU 時間も超過 0 → 0 件）・音源 B で 0 → 0 件（うち CPU 時間も超過 0 → 0 件）でした。この追試から、先の測定で起きた遅れの原因を特定することはできません。

どの曲でも両版の波形ハッシュが一致し、各版でライブ入力とファイル再生の出力サンプルが一致しました。これらの測定には音声デバイスや Bluetooth の通信時間は含まれません。

別の追試では、7 曲の通常測定・CPU 診断、50 曲の通常測定で実時間の超過があった場合に、その試行で最も処理に時間がかかった位置を選びました。位置は延べ 16 か所です。両版の XCFramework で曲頭から 64 フレームずつ合成し、最初の 1 組を除いて順番を変えた 2 組を集計しました。

| 音源 | kHz | 対象位置 | 当該ブロックの最長 µs | 前後を含む超過 | 前後で CPU も超過 | 曲全体の超過 |
| --- | --- | --- | --- | --- | --- | --- |
| A | 48 | 2 | 38.33 → 37.21 | 0 → 0 | 0 → 0 | 0 → 0 |
| B | 48 | 2 | 8.83 → 8.83 | 0 → 0 | 0 → 0 | 0 → 0 |
| A | 96 | 10 | 58.50 → 54.75 | 0 → 0 | 0 → 0 | 0 → 0 |
| B | 96 | 2 | 10.83 → 10.42 | 0 → 0 | 0 → 0 | 0 → 0 |

表は 0.15.0 → 0.16.0 の順です。「前後」には当該ブロックとその前後各 128 ブロックを含みます。複数の範囲が重なると各範囲に数えます。時間枠は 48 kHz で 1,333 µs、96 kHz で 667 µs です。この追試で同じ位置の負荷が再現するかは確認できますが、最初の通常測定で遅れたときの CPU 時間は特定できません。

音源 A での 96 kHz の診断で時間枠を大きく超えた 1 曲を、AVAudioEngine の出力コールバックで最後まで合成しました。出力先は 96 kHz で、機器の設定は変えていません。入力は曲の時刻に合わせて送ります。機器が要求したフレームを最大 64 フレームずつ合成し、作業用バッファの出力ハッシュを検査しました。アプリのミキサーをミュートして、このテストの出力を無音にしました。

| 版 | 要求フレーム | 呼び出し回数 | p99 µs | 最長 µs | 要求時間に対する最大値 | 超過 | 64 フレームの超過 |
| --- | --- | --- | --- | --- | --- | --- | --- |
| 0.15.0 | 512 | 54,128 | 520.79 | 691.58 | 13.0% | 0 | 0 / 433,022 |
| 0.16.0 | 512 | 54,128 | 512.13 | 660.13 | 12.4% | 0 | 0 / 433,022 |

各版 1 回です。両版でハッシュと送信数は通常測定と一致しました。サンプル時刻の不連続は計 0 件、時刻を取得できなかったのは計 0 件でした。コールバック内の処理時間には MIDI の送信、合成、出力の検査とゼロ埋めを含みます。「64 フレームの超過」は各回の送信と合成が 64 フレーム分の時間（約 667 µs）を超えた回数です。出力先の要求サイズは表のとおりです。機器の先の音切れや、鍵を押してから音が届くまでの時間は判定できません。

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

### Apple のサンプラーや外部シンセと比べる

`Scripts/compare-sf2.sh --apple --sine` で macOS のサンプラーと正弦波を比べます。`--sine` を自分の SF2 のパスに替えると、メロディーとドラムを音ごとに測れます。`--peer` では独立したプログラムの音声を同じ条件で比較します。[入出力と測定方法](Comparison.md)を参照してください。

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

### マスター音量を FluidSynth と比較する

```sh
Scripts/compare-fluidsynth.sh --master --sine > master.csv
```

発音を続けながらユニバーサルマスター音量を変え、GM、SC-88Pro、XG の 3 通りで効果を調べます。CC7 も変化させ、比較先が演奏中の音量操作を受け取っていることを確認します。同じ設定の音に対する相対振幅を比較してください。FluidSynth は別プロセスで起動し、ライブラリにはリンクしません。受理するメッセージや音量の解釈は機種ごとに異なるため、実機の仕様も併せて確認してください。

### リバーブとコーラスを分けて測る

```sh
Scripts/compare-fluidsynth.sh --returns-at 0:0:60:100,128:0:38:100 bank.sf2 > returns.csv
```

各指定は SF2 のバンク、プログラム（0 始まり）、鍵盤、ベロシティです。各音を独立して鳴らし、発音から 800 ms の実効値と、ノートオフから 100〜600 ms の実効値を記録します。

| `returns` | 有効なエフェクト | CC91 | CC93 |
|---|---|---:|---:|
| `dry` | なし | 0 | 0 |
| `embedded` | 両方。音色に含まれる送り量を確認 | 0 | 0 |
| `reverb` | リバーブ | 80 | 0 |
| `chorus` | コーラス | 0 | 64 |
| `both` | 両方 | 80 | 64 |

`delta_db` は生成した正弦波で出力レベルの差を補正した発音中の差です。末尾の 2 列は各シンセの補正前の値で、音色自体のリリースも含みます。同じシンセの `dry` 行と比較してください。エフェクトの種類や減衰時間はシンセごとに異なります。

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

#### リバーブとコーラスの送り量を比べる

同じファイルを指定して `--effects` を付けると、試験 17 のリバーブと試験 18 のコーラスで計 96 行を出力します。

```sh
swift run --package-path Benchmarks/Response -c release response --effects \
  "$TEST/sf_spec_test.sf2" "$TEST/sf_spec_test.mid" \
  "$TEST/recordings/Sound Blaster Audigy2 ZS, custom fx.flac" > effects.csv
```

各試験では A が SF2 の送り量、B が CC91 または CC93、C がその両方を 4 段階で変えます。各組の最初の音を基準に、左右の平均パワーを dB で比較します。音の出始めは 45〜590 ms で測り、同じ区間で左右の差の半分（`side`）も測ります。`at955ms` は発音後 870〜1,040 ms、`at1275ms` は 1,150〜1,400 ms での値です。表示の下限は −140 dB です。機器のノイズや残響も含みます。

[SoundFont 仕様書の 8.4.8、8.4.9](https://www.suonoelettronico.com/downloads/soundfont_specifications_2_1.pdf#page=56) では、既定の CC91 と CC93 が加える送り量の上限は約 20% です。A と B では最大の送り量が違います。公開録音はエフェクトを調整しているため、減衰時間や音量をメーカーの初期値とみなすことはできません。

### 和音と音声処理の境界を試す

```sh
swift run --package-path Benchmarks/UMP -c release ump --boundary 10000
```

[測定コード](../Benchmarks/UMP/Sources/ump/Boundary.swift)は、生成した正弦波の音源に、MIDI 1.0 と MIDI 2.0 で 1、2、8、24 音を 1 パケットずつ送ります。数値は条件ごとの試行数です。送信と合成を別スレッドで動かし、処理開始の間隔を少しずつ変えます。音声機器や外部鍵盤は使いません。

96 kHz、64 フレームで連続した 2 ブロックの左右すべてのサンプルを照合します。あらかじめ、先頭から何音を最初のブロックに渡したかで異なる波形が得られることも確認します。`allFirst` と `allNext` は全音が一緒に処理された回数、`split` は先頭の一部だけが最初のブロックに入った回数です。`prefixHistogram` は先に入った音数が 0 から全音までの各回数です。分割や参照にない波形があればコマンドは失敗します。

受信と合成が重なる状況を意図的に作ります。実際の演奏中の発生率や、スピーカーまでの遅延はこの試験からは分かりません。

### 合成中の入力が反映された位置を調べる

```sh
Scripts/build-xcframework.sh
Scripts/benchmark-refresh.sh --trials 300
Scripts/benchmark-refresh.sh --trials 300 --bank /path/to/your.sf2
```

96 kHz、512 フレームで先に 12、64、256、1,024 鍵を鳴らし、別スレッドから 1 鍵または 8 鍵を一括送信します。標準の試験は組み立てた正弦波音源を使います。手元の SF2 にはバンク 0・プログラム 0 に、指定した鍵域で音が鳴り続け、打鍵の違いが波形に出る音色が必要です。出力装置には接続しません。

各回でステレオ 3 ブロックの全サンプルを、同じ音をあらかじめ時刻指定して鳴らした 25 通りの対照と照合します。どれにも一致しない場合や、対照同士が同じ波形で区別できない場合は停止します。出力の `voices` は先行する打鍵の発音数を直接入力で調べた値です。

- `refresh` が 0 の行は先頭でのみ受信し、1 の行は途中でも確認します。`immediate` は即時、`late` は先頭より前の時刻、`scheduled` は 192 フレーム目を指定します。位置は 0 から数えます。
- `first` は指定できる最も早い位置で反映された回数です。即時と過去なら 0、時刻指定なら 192 です。`middle` はそれより後で同じバッファに入った回数、`next` は次のバッファの先頭に入った回数です。各行の和は `trials` と一致します。
- 合成開始付近に意図的に送信します。回数はスレッドの実行順に左右されます。普段の演奏での発生率や、耳に音が届くまでの時間を表す数値ではありません。

### 個別送信と一括送信を比べる

```sh
swift run --package-path Benchmarks/UMP -c release ump --channel-boundary 10000
Scripts/build-xcframework.sh
Scripts/benchmark-batches.sh --trials 4000
Scripts/benchmark-batches.sh --trials 4000 --bank /path/to/bank.sf2
```

最初のコマンドは[パケットの試験](#和音と音声処理の境界を試す)と同じ方法で、MIDI 1.0 のバイト列を個別に送る場合（`separate`）と `sendChannelMessages` で一括送信する場合（`together`）を比べます。個別の呼び出しをまたいで合成が始まることは許容します。一括送信で和音が分かれるか、いずれかで参照にない波形が出ると失敗します。

[処理時間の試験](../Benchmarks/ChannelTiming.swift)では同じ XCFramework で 1、2、3、8、24、48 鍵の送信順を毎回入れ替えます。各 64 回の準備後、個別（`batch=0`）と一括（`batch=1`）で 96 kHz の先頭 64 フレームを合成し、左右の波形ハッシュと最初の非ゼロフレーム（`firstFrame`、ブロック内にない場合は −1）を照合します。`--bank` を省くと正弦波を生成します。SF2 を指定する場合はバンク 0・プログラム 0 を使います。

`send50` と `send99` は送信だけ、`all50` と `all99` は送信開始から合成完了までの経過時間の p50 と p99 です。`max` は後者の最大値、`avgCPU` は同じ範囲で計った平均スレッド CPU 時間です。単位は µs です。`late`、`over`、`both` は経過時間、CPU 時間、両方が 1 ブロック分の時間を超えた回数です。音声機器や鍵盤からの伝送時間は含みません。

### 伴奏中の打鍵をオフラインで測る

[和音の測定プログラム](../Benchmarks/Latency/README.md#出力機器を使わずに合成時間を測る) に `--offline` を付けると、Mac の音声出力や MIDI ポートを開かずに同じ伴奏を使えます。例えば、パンと音量の異なる 8 パートで各 32 鍵を押さえ、その上で 8 鍵を同時に打鍵する場合は、次のように測ります。

```sh
swift run -c release --package-path Benchmarks/Latency latency --offline \
    --bank "$SF2" --held 256 --backing volume --rate 96000 --frames 512 --trials 256
```

`cpuUs` は打鍵を含む 1 ブロックの合成に使ったスレッド CPU 時間の平均、`cpu99Us` は p99、`heldCpuUs` は伴奏だけの平均です。音源の違いや、`--backing` を `pan` や `varied` に変えたときの負荷を比較できます。実際に MIDI が届いてから発音するまでの遅延は次の内蔵出力での試験を使ってください。

### 伴奏中の和音を Mac の内蔵出力で測る

`--held 64` または `--held 256` では、伴奏のパート間でパンだけを変える `--backing pan` と、パンと音量を変える `--backing volume` を使えます。指定しなければ、明るさと音程も変える従来の条件です。[設定と CSV の読み方](../Benchmarks/Latency/README.md)も参照してください。

音声バッファが大きいと、打鍵が届いた時点でもう次の出力を作り終えていることがあります。[内蔵出力での測定](../Benchmarks/Latency/README.md)では同じ伴奏に和音を加え、`refreshesInputDuringRender` のオンとオフで、実際の送信時刻から発音予定時刻までを比べます。合成結果はメモリ上で照合し、出力に渡す音は無音にします。Mac の出力先、音量、サンプルレート、バッファ長は変えません。

```sh
swift run -c release --package-path Benchmarks/Latency latency --self-test
swift run -c release --package-path Benchmarks/Latency latency --built-in \
    --bank "$SF2" --held 64 --keys 8 --midi 2 --trials 250 --input-timing
```

1 行目はデバイスを開かない自己テストです。2 行目は `SF2` に音源のパスを指定して実行します。`--bank "$SF2"` を省けば正弦波で試せます。測定前に和音から 1 鍵ずつ抜き、抜いても立ち上がりが変わらない鍵があればノート番号を表示して終了します。仮想 Core MIDI 送信元から 1 パケットで和音を送り、伴奏だけの場合と最初に異なるフレームのホスト時刻を求めます。物理鍵盤やスピーカーの遅延は含みません。

- `onset99Us` が送信から発音予定時刻までの p99、`widthUs` が p99 と p1 の差です。単位は µs です。
- `--input-timing` を付けると、アプリの受信から発音予定時刻までの `inputOnset99Us` と、受信から合成完了までの `inputReady99Us` も表示します。[最大値とパケットごとの確認方法](../Benchmarks/Latency/README.md#受信アプリから見た遅延を調べる) も参照してください。
- `cpuUs` と `heldCpuUs` はそれぞれ打鍵を含むブロックと伴奏の平均 CPU 時間です。`late` や `gaps` があれば、処理期限や音声時刻の連続性も確認してください。
- `midBlock` は合成途中で届いた打鍵をそのバッファに取り込めた回数です。64 フレーム以下では途中で入力を確認する区切りがありません。合成が短時間で終わると、大きなバッファでも 0 回になることがあります。

### ブレスやチャンネルプレッシャーを変えながら弾く

[VL 音色でブレスを使う設定](MIDI.md#ブレスで-vl-音色の強弱を付ける)は `LiveInstrument` でも使えます。たとえば、バンク 0・プログラム 0 の音色を準備した `prepared` を渡す場合、次のように始めます。チャンネル 1 で XG の MSB 97・LSB 112・プログラム 0 を選ぶので、専用の VL プリセットがなければ基本バンクのプログラム 0 で代用します。

```swift
var settings = MIDIConfiguration(profile: .xg)
settings.useBreathForVLPressure = true
let live = try LiveInstrument(prepared: prepared, sampleRate: rate, polyphony: 64,
                              trimDefaultDelay: true, configuration: settings)
let ready = live.sendChannelMessages([
    0xb0, 0, 97, 0xb0, 32, 112, 0xc0, 0,    // 音色を選択
    0xb0, 2, 90, 0x90, 69, 105                // 息の強さと打鍵
])
```

`ready` は入力がキューに入ったかを示します。続く CC2 で吹き込む強さを変え、Note Off で鍵を離します。音を出すには[音声グラフ](#アプリで音声グラフを作る)からこの楽器を呼び出します。設定と MIDI 入力は macOS と iOS で共通です。SF2 のサンプルに強弱・音程・明るさの変化を加える近似で、管楽器の物理モデルや機種固有の波形は含みません。

次の測定は macOS で動きます。1 行目は生成した正弦波を使います。手元の SF2 を試す場合はバンク 0・プログラム 0 が鳴るファイルを指定します。

```sh
swift run -c release --package-path Benchmarks/UMP ump --held-wind --trials 200 --rounds 2
swift run -c release --package-path Benchmarks/UMP --skip-build ump --held-wind \
    --bank "$SF2" --rate 96000 --frames 64 --trials 200 --rounds 2
```

| CSV の `control` | チャンネル 1 の操作 |
| --- | --- |
| `breath` | CC2 を 66 にする |
| `expression` | CC11 を 106 にする |
| `brightness` | CC74 を 40 にする |
| `expressionBreath` | CC11 をブレス入力にも設定し、106 にする |
| `wheel` | CC1 を 103 にする |
| `volume` | CC7 と CC11 を順に送る |
| `mix` | CC74、CC71、CC2、CC11 を順に送る |
| `touch` | タッチ EG が打鍵の強さから押し込む強さへ移る間に、チャンネルプレッシャー 98 を送る |
| `ordinary` | 比較用に通常の XG ピアノで CC11 を 106 にする |

伴奏は 0・1・8・32・96 鍵です。操作とチャンネル 2 の打鍵を同じ UMP パケットに入れ、MIDI 1.0 と 2.0 で発音位置と波形ハッシュを照合します。`onset` は伴奏だけに同じ操作をしたときとの差が初めて出るフレームです。`cpu` は入力と最初のブロックの合成に使った平均スレッド CPU 時間、`p99` は同じ区間の経過時間の 99 パーセンタイルで、単位は µs です。デバイスの遅延は含みません。

### 伴奏のペダルや明るさを変えながら弾く

`LiveInstrument` に MIDI を送る手順とバッファ長はそのままです。サステイン（CC64）とソステヌート（CC66）は、押した鍵とペダルで保持した鍵を順番に処理します。ペダルをほかの制御にも割り当てた場合、VL 音色を使う場合、SF2 に独自のモジュレーターがある場合は、音色の設定も計算し直します。

明るさ（CC74）、レゾナンス（CC71）、ソフトペダル（CC67）の操作では、音程が変わらないボイスの再計算を減らします。たとえば、続けて明るさを変えてからピッチベンドを送ると、次のサンプルには両方が反映されます。サンプルが進む前にフィルターを一度開いて閉じても、フィルター内部の履歴を保ちます。

次のコマンドで、演奏中の操作と打鍵を同じ Core MIDI パケットに入れたときの処理時間を測れます。macOS 上で実行します。最初のコマンドは生成した正弦波を使います。次のコマンドでは、バンク 0・プログラム 0 が使える手元の SF2 を指定してください。

```sh
swift run -c release --package-path Benchmarks/UMP ump --held-controls --trials 200 --rounds 2
swift run -c release --package-path Benchmarks/UMP --skip-build ump --held-controls \
    --bank "$SF2" --rate 96000 --frames 64 --trials 200 --rounds 2
```

XG のチャンネル 1 を伴奏にし、チャンネル 2 に 1 鍵を加えます。伴奏は 0・1・8・32・96 鍵です。MIDI 1.0 と 2.0 を交互に試し、2 周目は順序を逆にします。ペダルを離す試験では、直前の 1 フレームでペダルを踏んで鍵を離し、ペダルだけで伴奏を保ちます。

| CSV の `control` | 追加の打鍵と一緒に送る操作 |
| --- | --- |
| `hold` / `lift` | サステインを踏む / 離す |
| `capture` / `release` | ソステヌートを踏む / 離す |
| `soft` | ソフトペダルを踏む |
| `brightness` / `resonance` | CC74 を 40 / CC71 を 89 にする |
| `sweep` | CC71、CC74、CC11 をこの順に送る |
| `expression` | 比較用に CC11 だけを 106 にする |

`mean` と `p99` は入力処理の開始から最初のブロックの合成完了までの経過時間、`cpu` と `cpu99` は同じ区間のスレッド CPU 時間です。単位は µs です。`onset` は伴奏に同じ操作だけを加えた波形と最初に異なるフレーム（0 始まり）です。`hash` は計測対象の全試行の出力から計算するため、同じ音源、条件、試行数で比較します。この試験では音声デバイスを開きません。

### 和音を鳴らしながらチューニングを変える

`LiveInstrument` は、演奏中にチャンネルごとのベンド幅、微調整、粗調整を変更できます。同じポート、グループ、チャンネル、タイムスタンプの RPN が続く場合、入力順に値を変更し、鳴っているボイスにまとめて反映します。別の時刻のイベントや、打鍵、ペダル操作、プログラム変更を処理する前に、直前の変更を反映します。MIDI 1.0 の CC、MIDI 2.0 の Registered Controller のどちらでも使えます。

発音中に各変更を処理する必要がある場合は、従来どおり 1 件ずつ処理します。たとえば、音源独自のモジュレーターがベンド幅を参照するとき、パートの制御に RPN のデータ入力などを割り当てたとき、イベントが時刻順に届かなかったときです。XG のホイールによる音量変調など、変更する CC と無関係な設定はそのまま使えます。NRPN や RPN Null などの選択順序は変わりません。

```sh
swift run -c release --package-path Benchmarks/UMP ump --held-tuning --trials 200 --rounds 2
swift run -c release --package-path Benchmarks/UMP --skip-build ump --held-tuning \
  --rate 48000 --frames 64 --bank "/path/to/piano.sf2" --trials 200 --rounds 2
```

[測定コード](../Benchmarks/UMP/Sources/ump/HeldChord.swift) は 0・1・8・32・96 鍵を押した状態で、1・3・48 回の RPN 変更と別チャンネルの打鍵を 1 個の UMP パケットにまとめます。ピッチベンドは中心から上に半分動かし、RPN 0、1、2 の順で変更します。48 回は負荷を調べるための条件です。送信処理の開始から最初のブロックの合成が終わるまでを測り、準備と波形の確認は計測の外で行います。MIDI 機器や音声出力を開かずに実行できます。

- `mean`、`p99`、`max` は経過時間、`cpu`、`cpu99`、`cpuMax` は同じスレッドの CPU 時間です。単位は µs です。CPU 時間の計測には時計を読む時間も含まれます。Apple Silicon では arm64 で実行してください。
- `late`、`lateCPU`、`both` は 1 ブロック分の時間を経過時間、CPU 時間、両方で超えた試行数です。入力がホストに届くまでの時間や音声機器の遅延は含みません。
- `onset` は同じ調整を伴奏だけに適用した波形と初めて異なるフレームです。先頭は 0 です。各回でこの位置を確認し、同じ条件の MIDI 1.0 と 2.0 で発音位置と全試行の波形のハッシュを照合します。

既定値は 96 kHz、64 フレーム、各 256 回、3 周です。`--rate` は 48000 または 96000、`--frames` は 16〜512 の 2 の累乗を指定できます。音源を省略すると正弦波を生成します。実際の SF2 には、バンク 0、プログラム 0 の 69 番の鍵の音が最初のブロック内で確認できるものを指定してください。

### MIDI 入力から最初の 64 フレームまで

アプリが `MIDIEventList` を受け取った後の処理時間を[Swift で測ります](../Benchmarks/UMP/Sources/ump/Benchmark.swift)。MIDI 機器や音声出力は使いません。Mac で次のコマンドを実行します。

```sh
swift run -c release --package-path Benchmarks/UMP ump --self-test
swift run -c release --package-path Benchmarks/UMP ump --trials 4096 --rounds 6
swift run -c release --package-path Benchmarks/UMP ump --bank "/path/to/bank.sf2" --trials 4096 --rounds 6
```

`--self-test` は正弦波で各条件を 8 回ずつ試します。通常は各 4,096 回を 3 周します。手元の SF2 を指定する場合は、バンク 0・プログラム 0 のノート 69 が標準無音の短縮後 64 フレーム以内に鳴る音源を使います。ノート 69 を中心にした 8 鍵と 32 鍵の和音でも、少なくとも 1 音がこの範囲で鳴る必要があります。

| `mode` | 入力リスト | 呼び出すメソッド |
| --- | --- | --- |
| 0 | MIDI 1.0 | `receive` |
| 1 | MIDI 1.0 | `receiveTranslatingMIDI2` |
| 2 | MIDI 2.0 | `receiveTranslatingMIDI2` |

`note`、`chord`、`cluster` は 1・8・32 鍵を同時に押します。残る 4 条件では同じパケットに制御と打鍵を入れます。`edits` は CC11 を 96 回、`patch` はバンクとプログラムを送ります。`controls` と `many` はさらに RPN を 1 回または 48 回、NRPN とピッチベンドを各 1 回送ります。`many` の入力は MIDI 1.0 で 201 件、MIDI 2.0 で 52 件です。

48・96 kHz、64 ボイス、`trimDefaultDelay: true` で実行し、各条件の最初の 64 試行は計測値から除きます。前の音を止める処理とイベントリストの組み立ては計測に含めません。CSV の `send99` はリストを渡す処理だけ、`total99` は渡し始めてから 64 フレームの合成が終わるまでの p99 で、単位は µs です。`late` はこの合計が 64 フレームの時間を超えた試行数です。条件ごとに 3 経路の波形ハッシュと最初の非ゼロフレームの範囲を照合します。

### ループ端とサンプルの前後を測る

```sh
Scripts/benchmark.sh --loop-edges --compare > loop-edges.csv
```

[補間の測定プログラム](../Benchmarks/LoopEdges.swift) は生成した正弦波を使います。再生機器や手元の音源は不要です。32 タップの補間で波形の先頭やループ端をまたぐときに、最大 8 フレーム分の補間を並行して進めます。各サンプルの積和演算の順番を保ち、次の出力要求まで音をためません。

- 波形の中央、立ち上がり、ループの先頭と末尾、短いループ、最初の周回と波形の末尾を 4 段階の読み出し速度で試します。事前に展開した波形、16 ビットのデータ、下位 8 ビットを生成した 24 ビットのデータの 3 種類で、計 84 条件です。
- 各条件で 512 通りの開始位置を使い、1 サンプルずつ補間した波形と最後の読み出し位置を比較します。`--compare` を指定したときは、2 つの版の測定順を入れ替えながら 10 回ずつ実行し、波形のハッシュと条件も照合します。
- `frames` は 1 回の補間で作るフレーム数です。`cpuNs` と `wallNs` は `calls` 回の合計を回数で割った値で、単位はナノ秒です。打鍵時の処理時間には入力処理やミキシングも含まれます。[実際の曲での測定](#曲を使って処理時間を測る)とあわせて確認してください。

### 出力機器での測定

`--device` は非公開の仮想 Core MIDI 音源からノート 69 を送り、実際の音声コールバックで左右いずれかの振幅が 0.000001 以上になる最初の位置を調べます。リミッターを含む通常のソースノードと同じレンダー処理を通した後、デバイスに渡す前にバッファをゼロにします。マイクは使いません。

```sh
Scripts/benchmark.sh --device --notes 500
Scripts/benchmark.sh --bank "/path/to/bank.sf2" --device --built-in --compare-trim
```

MIDI 2.0 の受信経路も同じ鍵盤、強さ、出力設定で比べられます。1 行目は送受信とも MIDI 1.0、2 行目は Core MIDI が MIDI 1.0 に変換、3 行目は NeiroKit が MIDI 2.0 のリストを受け取って変換します。

```sh
Scripts/benchmark.sh --device --bank "/path/to/bank.sf2" --trim
Scripts/benchmark.sh --device --bank "/path/to/bank.sf2" --trim --system-midi2
Scripts/benchmark.sh --device --bank "/path/to/bank.sf2" --trim --midi2
```

出力の `quantum` とサンプルレートがそろった試行を比較します。遅延は MIDI の送信時刻と出力予定時刻から求めた値です。鍵盤の走査やスピーカーから耳までの時間は含みません。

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
