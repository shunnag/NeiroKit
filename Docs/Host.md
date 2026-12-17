# アプリから NeiroKit を使う

[日本語ガイド](../README.md) · [English](English.md) · [C 宣言](../Sources/NeiroCore/include/NeiroCore.h) · [iOS 例](../Examples/iOS/) · [MIDI マップ](MIDI.md)

音源を開く処理、シンセの設定、演奏を分けて扱えます。再生アプリ、シーケンサー、ゲームなどのホストが時刻と出力先を決めます。1 台のシンセの操作は音色や発音数の取得も含めて直列化してください。1 つのバンクは複数のシンセで共有できます。

## 音源を開く

| 入力 | メモリマップ | 全体をコピー |
| --- | --- | --- |
| パス | `neiro_bank_open` または `neiro_bank_open_ex` | `neiro_bank_open_ex` |
| ファイル記述子 | `neiro_bank_open_fd` | `neiro_bank_open_fd` |
| メモリ上の完全な SF2 データ | — | `neiro_bank_open_memory` |
| Swift の URL | `SoundFont(url: url)` | `SoundFont(url: url, storage: .copy)` |

`NEIRO_BANK_MAPPED` は既定の動作です。大きな音源でも必要なページだけを読み込めます。バンクと、それを使うすべてのシンセを解放するまで、ファイルを変更したり切り詰めたりしないでください。

`NEIRO_BANK_COPY` では読み込み中だけ元ファイルが必要です。ファイル記述子は先頭から読み、位置を変えず、呼び出し側で閉じます。`neiro_bank_open_memory` は渡したバッファをコピーし、呼び出し終了後にその領域を再利用できます。Swift では `try entry.open(storage: .copy)` でも同じ方式を選べます。ファイル提供元へのアクセスは読み込み終了時に解放します。

コピーには SF2 全体と解析結果を保持できるメモリが必要です。とくにモバイルでは、読み込む前にファイルサイズを確認してください。メモリの常駐やリアルタイム性は保証しません。どちらの方式でも合成はデバイスのコールバックより先に、別の処理経路で行います。C API を直接使う場合、サンドボックスのアクセス権とファイルの読み取り調整はホストで管理します。

```c
#include <NeiroCore.h>

NeiroSynth *open_synth(int fd, NeiroErrorInfo *info) {
    NeiroBank *bank = neiro_bank_open_fd(fd, NEIRO_BANK_COPY, info);
    if (!bank) return NULL;
    NeiroSynth *synth = neiro_synth_create_ex(bank, 48000, 64, info);
    neiro_bank_free(bank);
    return synth;
}
```

## エラーを翻訳する

`neiro_bank_open_ex`、`neiro_bank_open_fd`、`neiro_bank_open_memory`、`neiro_synth_create_ex`、`neiro_synth_configure_ex` は末尾の引数に `NeiroErrorInfo *` または `NULL` を受け取ります。成功時も結果を更新します。`message` は診断用です。表示文は安定した `code` から選べます。

| code | 意味 |
| --- | --- |
| `NEIRO_OK` | 成功 |
| `NEIRO_ERROR_ARGUMENT` | 無効な引数、サンプルレートや発音数の範囲外 |
| `NEIRO_ERROR_IO` | ファイルを開けない、読み取りやマップに失敗 |
| `NEIRO_ERROR_NOT_SF2` | RIFF SoundFont 以外 |
| `NEIRO_ERROR_UNSUPPORTED` | 非対応の版、SF3、圧縮サンプル、認識した圧縮アーカイブ |
| `NEIRO_ERROR_CORRUPT` | 切り詰め、破損、再生可能な領域がない |
| `NEIRO_ERROR_OUT_OF_MEMORY` | メモリ確保失敗 |
| `NEIRO_ERROR_PROFILE` / `NEIRO_ERROR_DEVICE` | 初期モードまたは機器番号が不正 |
| `NEIRO_ERROR_RULE` | 規則配列やアドレスが不正 |
| `NEIRO_ERROR_DUPLICATE_RULE` | 入力アドレスが重複 |
| `NEIRO_ERROR_MISSING_PRESET` | 規則が参照する音色が存在しない |
| `NEIRO_ERROR_INTERNAL` | その他の予期しないエラー |

`rule_index` は元の配列の 0 始まりのインデックスです。重複した場合は後から現れた規則を指します。該当する規則がなければ `SIZE_MAX` です。設定が失敗した場合は変更前の音色と演奏が続きます。

## 無音で時間を進める

`neiro_synth_advance(synth, frames)` と Swift の `synth.advance(frames:)` はサンプルを読み出さず、音の位置、ループ、エンベロープ、LFO、離鍵後の終了判定を進めます。外部から届くイベントの時刻ごとにフレームを区切り、その時刻まで進めてから MIDI データを入力してください。0 フレームでは何も変わりません。

出力を再開すると、残っているボイスが 2 ms かけて立ち上がります。フィルターの履歴とエフェクトの残響は消えます。残響まで含めた同一波形が必要な場合は通常の合成を使ってください。`MIDIRenderer.advance(frames:)` は曲中の MIDI イベントも適用し、曲末までに実際に進んだフレーム数を返します。

## レベルを決める

フルスケールのモノラル音源 1 ボイス、ベロシティ 127、CC7 と CC11 が 127、パンが中央、マスター音量最大、エンベロープのレベル 1、追加の減衰やエフェクトなしを基準にします。左右それぞれの公称ピークはゲインを g とすると `g / √2`、dBFS では `20 log10(g / √2)` です。g が 0 なら無音です。

| 条件 | 左右それぞれの公称ピーク | PCM16 換算 |
| --- | ---: | ---: |
| g = 1 | −3.01 dBFS | 約 23,170 |
| g = 0.5（既定値） | −9.03 dBFS | 約 11,585 |
| g = 0.5、下記の振幅 0.5 の正弦波 | −15.05 dBFS | 約 5,793 |

初期状態の CC7 は 100 です。標準の SF2 モジュレーターでは、CC7 を 127 にした場合に比べ約 4.15 dB 下がります。音色固有の減衰、レイヤー、フィルター、音の重なりによって実際のピークは変わります。位相がそろった同じ音を 2 つ重ねると約 6 dB 上がります。曲全体の最大音量はこの表からは決まりません。

`neiro_synth_mix_i32` は各チャンネルのサンプルに 32,768 を掛けて四捨五入し、既存の値に加算します。NaN はそのチャンネルに 0 を加え、正負の無限大や範囲外の値は Int32 の上下限で飽和します。PCM16 への最終的な制限は全音源の加算後にホストで行います。

## テスト音源を生成する

```sh
swift run -c release neiro make-test-bank /path/to/new.sf2
```

または SwiftPM のテストターゲットに `.product(name: "NeiroTestSupport", package: "NeiroKit")` を追加します。テスト専用の製品は演奏用のライブラリや XCFramework には含まれません。

```swift
import NeiroTestSupport

let bytes = TestSoundFont.data()
try TestSoundFont.write(to: newURL)
```

数式から生成した 44,000 Hz、16 ビット、ピーク 16,384 の正弦波サンプルを 1 つ使います。ノート 69 でバンク 0 のプログラム 0 は 440 Hz、プログラム 1 は 880 Hz、バンク 128 のプログラム 0 は 440 Hz です。出力先に既存のファイルがあれば失敗します。生成したデータはホスト側のテスト終了時に破棄できます。
