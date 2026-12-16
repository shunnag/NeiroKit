# GS・XG の音色設定

[使い方](../README.md) · [JSON の例](../Examples/Mappings/Custom.json) · [Swift API](../Sources/NeiroKit/MIDIConfiguration.swift) · [C API](../Sources/NeiroCore/include/NeiroCore.h) · [NP2A 接続例](../Examples/NP2A/)

NeiroKit は曲が要求した音色を、選択中の SF2 のプリセットに割り当てます。**PC-98 の初代 SC-55 向けの曲は `sc55`、XG 用で初期化のない曲は `xg`** から試してください。初期化メッセージがある曲は `automatic` で再生できます。

本書では CC0（MSB）、CC32（LSB）、プログラムチェンジ（PC）を **0 始まりの 10 進数**で書きます。音色表が 1〜128 表記なら PC から 1 を引きます。`8:3` は SF2 のバンク 8、プリセット番号 3 です。SysEx のバイト列とアドレスは 16 進数です。

## NeiroPlayer で調整する

1. 展開した SF2 を追加し、サイドバーで選びます。ツールバーのスライダーのボタンから「MIDI 音色設定」を開きます。
2. 初期モードを選びます。特定の音だけ変更する場合は「追加」でマップ、種類、バンクと PC を入力します。
3. 再生する音色を検索し、「試聴」で確認します。不要な指定は「無音にする」で止められます。「決定」の後に「適用」を押し、曲を再生します。

設定は音源ごとにこの Mac に保存されます。「適用」と試聴は再生中の曲を停止します。一覧から音源を外すと、その登録に対応する設定も消えます。使い回す場合は先に JSON を書き出してください。JSON に含まれるのは設定と番号だけです。SF2、音声、ファイルへのパスは入りません。

## マップを選ぶ

| 初期モード | 音色の選び方 |
| --- | --- |
| `automatic` | 初期化前は主に CC0 を SF2 バンクとして使用。CC32 が 1〜3 なら GS のマップ指定として処理。GS Reset の既定は SC-88Pro |
| `gm` | GM1。バンク選択と NRPN の受信を停止し、通常音色はバンク 0、ドラムは 128 から選択 |
| `sc55` | 初代 SC-55 の欠番処理を使用。CC32 によるマップ切り替えは無効 |
| `sc55Map` | 後期 GS 機の SC-55 マップ。未定義の指定では直前の音色を維持 |
| `sc88`、`sc88Pro` | 対応する GS マップを既定に設定。未定義の指定では直前の音色を維持 |
| `xg` | XG の通常音色、効果音、効果音キット、ドラムを分けて解決 |

バンク選択は次の PC まで保留します。既に発音したノートは古い音色のままです。GS Reset は設定済みの GS モデルを選び、設定が GS 以外なら SC-88Pro を使います。GM System On や XG System On を受けるとそのモードに移ります。ホスト側の `reset()` は初期モードに戻し、機器 ID、割り当てと出力ゲインを保持します。

### GS

CC0 がバリエーションです。後期 GS では CC32 の 0 がそのパートの既定マップ、1 が `sc55Map`、2 が `sc88`、3 が `sc88Pro` です。Tone Map-0 Number の変更は曲内の GS Reset 後も保持します。初代 SC-55 を想定した `sc55` では、未定義の通常音色を同じ 8 番ごとのグループの先頭や基本音で代替します。たとえば CC0 が 10、PC が 4 の場合、バリエーション 8 を試します。未定義の効果音などは無音になります。

音色表で有効な指定かどうかと、SF2 に対応するプリセットが存在するかどうかは別々に調べます。GS と XG をまとめた音源では、旧マップの一部を名前と番号の組み合わせで別のプリセットに割り当てます。初代と後期の欠番規則は [SC-55 の代替音と例](https://cdn.roland.com/assets/media/pdf/SC-55_OM.pdf#page=43) および [SC-88Pro のマップ選択](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=128) に基づきます。

### XG

| CC0 | 種類 | 探索先と欠番処理 |
| --- | --- | --- |
| 0 | `melodic` | CC32 がバリエーション。未対応バンクなら直前の有効な通常音色のバンク、対応バンク内の欠番なら同じ PC の基本音を試す |
| 64 | `sfx` | `8192 + CC32` のバンクを優先。CC32 が 0 の場合は 64、125 にある効果音名の候補も調べる |
| 126 | `sfxKit` | バンク 16128、続いてバンク 126 にある効果音キットの候補 |
| 127 | `drum` | バンク 16256、バンク 128 の XG 用キット候補、バンク 128 の同じ PC の順。未対応なら直前のキットを維持 |

通常音色の `0 / 64 / 33` と効果音の `64 / 0 / 33` は別の指定です。効果音と通常音色が同じ SF2 番号で衝突するときは、効果音名のプリセットが通常音色に混ざるのを防ぎます。効果音やキットの候補がない場合と、未使用の MSB では無音になります。通常のドラムパートになっているチャンネル 10 は CC0 と CC32 を受け付けません。詳しくは [MU80 の Bank Select と欠番処理](https://data.yamaha.com/files/download/other_assets/8/320948/MU80E1.pdf#page=126) を参照してください。

併用音源の推定には、バンク 126 の XG 効果音キットと、バンク 64 の効果音名または 128:100 の XG キット名を使います。この配置なら MU80 の音色表も参照します。ファイル名やパスには依存しません。一般の SF2 では、独自バリエーションも扱えるように収録バンクを優先します。名称や配置が異なる場合は手動で上書きできます。

## 割り当てと確認

[設定例](../Examples/Mappings/Custom.json) は `sc55Map` の `8 / 1 / 3` を SF2 の `0:3` に、XG 通常音色の `0 / 64 / 33` を `0:33` に割り当て、XG 効果音の `64 / 0 / 2` を無音にします。**音源が 0:3 と 0:33 を収録している場合の例**です。組み込みの判定を試すときは `--map` を省略します。

```sh
swift run -c release neiro resolve /path/to/bank.sf2 8 1 3 --profile sc88Pro
swift run -c release neiro resolve /path/to/bank.sf2 0 64 33 --profile xg
swift run -c release neiro resolve /path/to/bank.sf2 64 0 33 --profile xg
swift run -c release neiro resolve /path/to/bank.sf2 0 0 25 --channel 10 --profile sc88
swift run -c release neiro resolve /path/to/bank.sf2 0 64 33 --profile xg --map Examples/Mappings/Custom.json
```

`resolve` は起動直後のチャンネルに CC0、CC32、PC を送り、要求と実際の選択結果を表示します。`--channel` は 1〜16、既定は 1 です。直前の演奏に依存する選択を調べるには、同じシンセへ連続して MIDI を送ります。`probe`、`play`、`render` でも設定を使えます。`--profile` は JSON の初期モードだけを上書きします。

- `profile` の既定は `automatic`。`deviceNumber` は 0〜15 で、SysEx の機器 ID `10`〜`1F` に対応します。初期値は 0 です。
- `mappings` 内の各規則は有効な `map`、`kind`、`variation`、`program` の組に一致します。`automatic` は初期化前の自動モード用で、全モードを対象にする指定ではありません。
- `kind` の既定は `melodic`。`variation` の既定は 0、GS は CC0、XG 通常音色と効果音は CC32 です。GM と各キットは 0 固定です。`program` と `variation` の範囲は 0〜127 です。
- `target` は SF2 の `bank` と `program` を持つオブジェクトです。明示的な `null` で無音を選べます。重複、範囲外、存在しない宛先、65,536 件を超える規則は拒否します。失敗しても再生中のシンセの設定やノートは変わりません。

| `selection().resolution` | 意味 |
| --- | --- |
| `exact` | 標準の検索先で見つかった。実機の音色との一致を保証するものではない |
| `rule` | 利用者の割り当てを使用。無音の指定を含む |
| `alias` | 別の配置にある候補を使用 |
| `fallback` | 代替バンクや基本音を使用 |
| `retained` | 直前の音色または有効なキットを保持 |
| `silent` | 選択できる音色がなく無音 |
| `direct` | ホストが SF2 の番号を直接指定 |

`reason` は必要な場合に、マップ上の欠番 `unknownProgram`、未対応バンク `unknownBank`、SF2 側の欠落 `missingPreset`、配置の衝突 `conflictingPreset`、未使用 MSB `unusedMSB`、GS でドラムに非ゼロの CC0 を送った場合の `drumBank` を返します。`target` が実際の SF2 番号です。選択後も、ノートの鍵域、ベロシティ、音量などにより無音になることがあります。

## ホストから使う

### Swift

```swift
import Foundation
import NeiroKit

func renderStart(bankURL: URL, settingsURL: URL) throws -> [Float] {
    let bank = try SoundFont(url: bankURL)
    let settings = try MIDIConfiguration(contentsOf: settingsURL)
    let synth = try Synthesizer(soundFont: bank, configuration: settings)

    // A1 で XG に初期化。B1 で通常音色のバリエーションを選んで打鍵。
    synth.send([0xF0, 0x43, 0x10, 0x4C, 0, 0, 0x7E, 0, 0xF7])
    synth.send([0xB0, 0, 0, 32, 64, 0xC0, 33, 0x90, 48, 100], port: .b)
    if let s = synth.selection(port: .b) {
        print(s.map, s.kind, s.resolution, s.reason as Any, s.target as Any)
    }
    let start = synth.render(frames: 24_000)
    synth.send([0x80, 48, 0], port: .b)
    return start + synth.render(frames: 48_000)
}
```

この例は機器 ID `10` を使います。`MIDIConfiguration(profile: .sc55)` のようにコードでも作れます。`MIDIRenderer(file:soundFont:configuration:)` と `MIDIPlayer.play(_:soundFont:configuration:)` にも同じ設定を渡せます。`configure(_:)` は成功時に演奏状態を初期化します。`select(bank:program:channel:port:)` は音色マップを経由せず SF2 を直接選択します。

### C

```c
#include <NeiroCore.h>

int configure_music(NeiroSynth *synth) {
    const NeiroMappingRule rules[] = {
        { .map = NEIRO_XG, .kind = NEIRO_SFX, .program = 2, .silent = 1 }
    };
    return neiro_synth_configure(synth, NEIRO_SC55, 0, rules, 1);
}

int receive_b(NeiroSynth *synth, uint8_t byte, NeiroSelection *part_b1) {
    neiro_synth_write_port(synth, 1, byte);
    return neiro_synth_selection(synth, 16, part_b1);
}
```

SwiftPM では `<NeiroCore.h>`、XCFramework では `<NeiroKit/NeiroCore.h>` を使います。`neiro_synth_configure` は規則をコピーし、成功すると 1 を返します。変更が不要なら `NULL, 0` で規則を空にできます。`neiro_synth_selection` の戻り値はパートが有効かどうかを表します。音色の有無は `has_preset` で判断します。

### ポートと時刻

- Swift の `channel` はポート内の 0〜15、C の直接指定パートは A が 0〜15、B が 16〜31 です。入力チャンネルの変更後も `selection` は音を出すパートを指定します。ポート省略時の入力は A です。両ポートともバイト途中から継続でき、ランニングステータスと SysEx の受信状態は独立しています。
- SMF の MIDI Port（`FF 21 01 pp`）をトラックごとに保持します。ポート指定のないイベントは 0、0 と 1 の組は A と B、1 だけなら B です。独自の 2 番号は昇順に A と B、1 以外の単一番号は A に対応付けます。`MIDIRenderer.ports` で確認できます。3 ポート以上を使う場合はエラーにします。[SMF のイベント構造](https://www.somascape.org/midi/tech/mfile.html)
- GS Mode 1 と XG は 32 パートでマスターとエフェクトを共有します。GS Mode 2 は 16 パートずつに分け、GS Reset、マスターとエフェクトを個別に扱います。任意のモードを同時に使う場合は、同じ `SoundFont` から独立したシンセを 2 台作れます。
- 入力時刻まで PCM を合成してからバイトを渡します。1 台のシンセを両ポートで共有する場合、同じ時間範囲の合成は 1 回だけです。プリセットの検索、設定と合成は同じ直列の実行経路で行います。

## 演奏制御の対応範囲

| 種別 | 主な実装 |
| --- | --- |
| 共通 | GM1、ユニバーサルマスター音量、ピッチベンド、RPN のベンド幅・微調整・粗調整、NRPN のビブラート・フィルター・エンベロープ・キー別ドラム設定、ポルタメント、ペダル |
| GS | System Mode Set、GS Reset、DT1 の機器 ID・サイズ・チェックサム、マップ選択、入力の変更、受信スイッチ、音量・パン・移調・スケール調律、リズムマップ 1／2、ドラムパラメーター |
| XG | XG System On、システムとマルチパートの主要な設定、受信スイッチ、鍵域・ベロシティ範囲、CC71〜74、DrumS1〜4 のパラメーターと初期化 |
| エフェクト | CC91 リバーブ、CC93 コーラス、GS の CC94 ディレイ（Mode 2 と初代 SC-55 は除く）、XG Variation のディレイ 4 種 |

XG の初期ドラムは [MU80 の Multi モード](https://data.yamaha.com/files/download/other_assets/8/320948/MU80E1.pdf#page=64) に合わせ、A10 を DrumS1、B10 を DrumS3 とします。同じセットアップを選ぶパートでキーごとの設定を共有します。通常の DRUM モードではドラム NRPN を適用しません。

XG Variation はタイプ MSB `05`（Delay L,C,R）、`06`（Delay L,R）、`07`（Echo）、`08`（Cross Delay）で LSB `00` を扱います。System 接続では CC94、リターン、パン、リバーブ／コーラスへの送りを使用します。Insertion 接続では指定した 1 パートの直接音に対して Dry/Wet を適用します。初期状態は Insertion で対象パートは未指定です。未知のタイプはバイパスします。[XG のタイプ番号](https://dk.yamaha.com/files/download/other_assets/2/318072/MU50E2.pdf#page=24) と [MU80 のパラメーター](https://data.yamaha.com/files/download/other_assets/9/320949/MU80E2.pdf#page=3) を参照しました。

**互換性の範囲**　発音は SF2 の波形、鍵域とプリセットに依存します。音色名による推定と DSP は NeiroKit 独自の近似です。すべての GS／XG 機種、SysEx 一括転送、双方向の問い合わせ、全エフェクト、GS の挿入エフェクト、独立した XG Insertion Effect ブロック、GM2 の音色規則には対応していません。機種の ROM やサンプルは含めていません。

### 実装時の参照資料

[音色番号の定義](../Sources/NeiroCore/Programs.hpp) は有効な番号をビットで表現しています。参照した範囲は [SC-55 の音色表](https://cdn.roland.com/assets/media/pdf/SC-55_OM.pdf#page=68)、[SC-88Pro のマップとドラム表](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=156)、[MU80 の音色と効果音表](https://data.yamaha.com/files/download/other_assets/9/320949/MU80E2.pdf#page=25) です。

受信処理では Roland の [MIDI Implementation](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=190) と [DT1 と各アドレス](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=195)、Yamaha の [MIDI Data Format](https://data.yamaha.com/files/download/other_assets/9/320949/MU80E2.pdf#page=10)、[エフェクト](https://data.yamaha.com/files/download/other_assets/9/320949/MU80E2.pdf#page=15)、[マルチパートとドラム設定](https://data.yamaha.com/files/download/other_assets/9/320949/MU80E2.pdf#page=18) を参照しました。
