# iPhone・iPad で音源を選んで再生する

[SoundFontPlayerView.swift](SoundFontPlayerView.swift) は iOS 18 以降向けの SwiftUI 画面です。「ファイル」で SoundFont と MIDI ファイルを選ぶと、再生・一時停止・再開・停止を行えます。音源の参照と初期モードをアプリ内に保存します。サンプル音源や楽曲は含みません。

通常は「Initial mode」を「Automatic」にします。初期化メッセージがない曲では、作曲時に想定した [MIDI 音源](../../Docs/MIDI.md) を選べます。たとえば MT-32 用の曲は「MT-32 / CM-32L」を選択します。切り替えるときは先に再生を停止してください。

## アプリに追加する

1. Xcode で SwiftUI の iOS アプリを作成し、[NeiroKit](https://github.com/shunnag/NeiroKit.git) のライブラリ製品 `NeiroKit` をアプリのターゲットに追加します。ビルド済みの XCFramework を使う場合は [導入手順](../../README.md#xcode-用-xcframework) に従います。
2. `SoundFontPlayerView.swift` を同じターゲットに追加します。
3. アプリの `WindowGroup` で次の画面を表示します。

```swift
import SwiftUI

@main
struct PlayerApp: App {
    var body: some Scene {
        WindowGroup { SoundFontPlayerView() }
    }
}
```

4. 端末で **Choose a SoundFont** をタップし、展開済みの `.sf2` を選びます。**Choose a MIDI file** で `.mid` または `.midi` を開き、**Play** をタップします。最初の動作確認には、端末に保存した小さな音源がおすすめです。

## ライブ演奏を追加する

1. 同じアプリターゲットに [Examples/Live](../Live/) の Swift ファイルをすべて追加します。アプリが `NeiroKit` にリンクしていることを確認してください。
2. アプリターゲットの **Build Settings → Active Compilation Conditions** に `NEIRO_LIVE_EXAMPLE` を追加します。Debug と Release の両方に指定します。ファイル再生だけの例はこの手順なしで引き続き使えます。
3. 「Choose a SoundFont」で SF2 を選び、**ライブ演奏** を開きます。画面上部の音色名を押すと、名前やバンク番号で音色を探せます。マルチタッチ鍵盤で和音を弾けます。MIDI 機器を使う場合は **MIDI 入力** で選択します。

既存アプリからは `LiveKeyboardView(font: font, preset: preset)` をシートで表示できます。自作の演奏画面では `LiveInstrument` だけを利用できます。バッファの希望値や音声セッションはアプリで決めます。表示される時間は 1 ブロック分の長さです。割り込みや端末の出力変更があった場合は、再開ボタンで出力を確認し直します。[ライブ演奏ガイド](../../Docs/Live.md) に API の例と測定方法があります。

## ファイルを扱うとき

- `SoundFontReference(url:)` に選択した URL をそのまま渡します。iOS ではアクセス可能な間に最小限のブックマークを作ります。パス文字列に変換すると、選択時のアクセス権を失う場合があります。
- `open()` は古くなったブックマークを更新することがあります。開いた後の参照をローカルに保存します。権限を取り消した場合やファイルを移動した場合は、元のファイルを再選択してください。ブックマークのデータは他のユーザーと共有しないでください。
- `SoundFont` は必要な範囲を読み込むため、使用中はファイルを読み取り専用でメモリマップします。演奏中にファイルを変更・切り詰めないでください。クラウド上で差し替わる音源は、安定したローカルファイルとして用意してから使ってください。大きなファイルを開けるかは端末のアドレス空間やストレージの状況にも依存します。
- 小さな音源を読み込み直後にファイル提供元から切り離したい場合は、`try entry.open(storage: .copy)` を使えます。音源の全データと解析結果がメモリに収まることを確かめてください。[読み込み方式の選び方](../../Docs/Host.md) も参照してください。
- この例は同時発音数を 64 ボイスにしています。複数のサンプルを重ねる楽器は 1 音に複数ボイスを使用します。曲や端末に合わせて調整できます。

[Apple のファイルアクセスとブックマークの説明](https://developer.apple.com/documentation/uikit/providing-access-to-directories) に、ファイル選択画面から受け取る URL の扱いがまとめられています。

## 音声セッションと割り込み

音声セッションのカテゴリ、ほかのアプリとの同時再生、バックグラウンド再生はホストアプリで決めます。この例はシステムの既定設定を使うため、消音モードを確認してください。`MIDIPlayer` は着信などの割り込みやメディアサービスの停止時に再生を終了します。再生を再び要求すると曲頭から始まります。[Apple の割り込み処理の説明](https://developer.apple.com/documentation/avfaudio/handling-audio-interruptions) も参照してください。

曲の再生時は [`pausesOnOutputChange`](../../README.md#出力先が変わったときに曲の途中から再開する) を有効にしています。ヘッドホンを外して一時停止したら、出力先を確認して「Resume」をタップすると、同じ再生処理が続きから始まります。「Stop」で再開の待機も終わります。

独自の音声グラフを使うアプリでは、`MIDIRenderer` や `Synthesizer` から直接 `AVAudioPCMBuffer` に書き込めます。先に別スレッドで合成し、使用中のバッファを上書きしないようにします。音声デバイスのコールバックで音源ファイルを読み込むと、音切れの原因になります。

## 確認する

リポジトリのルートで実行します。次のコマンドはテスト用の波形と MIDI を生成し、外部 SF2 は使いません。

```sh
Scripts/test-ios.sh --build-only
Scripts/test-ios.sh --simulator
```

最初のコマンドは実機・シミュレータ用のビルドを確認します。次のコマンドはインストール済みの iPhone シミュレータでテストを実行します。端末を指定する場合は `NEIRO_SIMULATOR_ID` に UDID を設定します。

実機では音量を控えめにして再生と一時停止を確認し、アプリを再起動して音源が再び開くことを確かめてください。再生中に割り込みが発生した場合の停止と、手動での再生も確認します。
