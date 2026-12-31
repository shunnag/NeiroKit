# アプリから NeiroKit を使う

[日本語ガイド](../README.md) · [English](English.md) · [C 宣言](../Sources/NeiroCore/include/NeiroCore.h) · [iOS 例](../Examples/iOS/) · [MIDI マップ](MIDI.md)

音源を開く処理、シンセの設定、演奏を分けて扱えます。再生アプリ、シーケンサー、ゲームなどのホストが時刻と出力先を決めます。`Synthesizer` の操作は音色や発音数の取得も含めて 1 台ごとに直列化してください。1 つのバンクは複数のシンセで共有できます。

**外部機器や画面鍵盤から演奏する場合** は [ライブ演奏ガイド](Live.md) を参照してください。`LiveInstrument` は複数の入力元からメッセージを受け、1 本の音声コールバックで合成できます。シーケンサーやエミュレーターですでに仮想時刻に同期した MIDI と音声処理を行っている場合は、以下の逐次合成をそのまま使えます。

## 音源を開く

| 入力 | メモリマップ | 全体をコピー |
| --- | --- | --- |
| パス | `neiro_bank_open` または `neiro_bank_open_ex` | `neiro_bank_open_ex` |
| ファイル記述子 | `neiro_bank_open_fd` | `neiro_bank_open_fd` |
| メモリ上の完全な SF2 データ | — | `neiro_bank_open_memory` |
| Swift の URL | `SoundFont(url: url)` | `SoundFont(url: url, storage: .copy)` |

`NEIRO_BANK_MAPPED` は既定の動作です。大きな音源でも必要なページだけを読み込めます。バンクと、それを使うすべてのシンセを解放するまで、ファイルを変更したり切り詰めたりしないでください。

`NEIRO_BANK_COPY` では読み込み中だけ元ファイルが必要です。ファイル記述子は先頭から読み、位置を変えず、呼び出し側で閉じます。`neiro_bank_open_memory` は渡したバッファをコピーし、呼び出し終了後にその領域を再利用できます。Swift では `try entry.open(storage: .copy)` でも同じ方式を選べます。ファイル提供元へのアクセスは読み込み終了時に解放します。

コピーには SF2 全体と解析結果を保持できるメモリが必要です。とくにモバイルでは、読み込む前にファイルサイズを確認してください。メモリの常駐やリアルタイム性は保証しません。通常のシンセではデバイスのコールバック外で先に合成します。C API を直接使う場合、サンドボックスのアクセス権とファイルの読み取り調整はホストで管理します。

選んだ音色だけでよい場合は `font.preparing(_:maximumSampleBytes:)` または `neiro_bank_prepare` を使います。指定範囲の PCM を Float32 で展開した独立のバンクを返し、展開が済めば元の SF2 やバンクがなくても再生できます。そちらを通常のシンセでも使えます。既定の Swift の PCM 上限は 64 MiB で、メタデータやボイスは別に必要です。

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

### 波形の種別が未設定の SF2

[SF2 の仕様書 7.10 節](https://musescore.org/sites/musescore.org/files/2023-01/sfspec24.pdf#page=29) では、モノラルの `sfSampleType` は 1 です。[OpenJDK の SF2Sample](https://github.com/openjdk/jdk/blob/master/src/java.desktop/share/classes/com/sun/media/sound/SF2Sample.java) は種別とリンク先の初期値がどちらも 0 で、[自動生成の音源](https://github.com/openjdk/jdk/blob/master/src/java.desktop/share/classes/com/sun/media/sound/EmergencySoundbank.java) では、そのまま保存される場合があります。

0.58.0 から、終端レコードを除く**すべて**のサンプルが次の条件を満たす場合に限り、モノラルとして読み込みます。

- 種別とリンク先が両方とも 0
- 開始位置が終了位置より前で、終了位置が `smpl` のサンプル数以下
- サンプルレートが 1〜768,000 Hz

種別が混在するファイルでは、従来どおり種別 0 のサンプルを読み飛ばします。圧縮フラグ付きの音源には対応していません。Swift、C ともファイルを開く処理だけで判定します。元の SF2 への書き込みや、アプリへの Java の導入は不要です。

## 複数の音源から音色を選ぶ

`SoundFont.importing(_:from:maximumSampleBytes:)` は新しい `SoundFont` を返します。元の音源は引き続き使えます。追加元から選んだ音色だけを Float32 に展開し、重なるサンプルは 1 回の呼び出しにつき一度だけ保持します。追加元のファイルは処理の完了後に閉じられます。基になる音源がマップされている場合、使用中はそのファイルを維持してください。

- 音色名や鍵域に基づく GS・XG の代替先は、組み合わせ後の一覧から再判定します。代替先を参照していた MIDI 音色の演奏も変わる場合があります。必要な音色の絞り込みは最後に行います。
- `decodedSampleBytes` は保持する Float32 波形の合計です。元の SF2 のデータやメタデータを除きます。読み込み時の上限（Swift の既定値は 64 MiB）には、前に追加した音色や置き換えた音色のうち元の音源と共有している波形も含みます。
- `preparedSampleBytes` が 0 の場合はライブ用の展開がまだ必要です。例えばファイル演奏には `preparing(for:configuration:maximumSampleBytes:)`、楽器用には `preparing(_:maximumSampleBytes:)` を使えます。この操作で必要な音色だけを持った独立した音源ができます。
- `url` と `name` は基にした音源のものです。`bitDepth` は入力の大きい方です。組み合わせを復元するときは元のブックマークと、追加元ごとのブックマークと番号をアプリに保存してください。

C では同じ操作を次のように書けます。上限はバイト単位で、失敗時は NULL を返します。戻り値と元のハンドルは別々に解放します。

```c
NeiroPresetAddress piano = {0, 0};
NeiroErrorInfo info = {0};
NeiroBank *mixed = neiro_bank_import_presets(base, other, &piano, 1, 64u << 20, &info);
if (mixed) {
    size_t bytes = neiro_bank_decoded_bytes(mixed);
    // Save the count for diagnostics or prepare a live subset here.
    (void)bytes;
    neiro_bank_free(mixed);
}
```

### 別の番号に追加する

単体の楽器を収めた SF2 では、いくつものファイルが `0:0` を使う場合があります。以下ではピアノを残して、同じ大正琴を 2 か所で選べるようにします。バンクとプログラムはどちらも 0 始まりの SF2 の番号です。指定した適用先に別のプリセットがある場合は、その音色が置き換わります。

```swift
import NeiroKit

func addingKoto(to base: SoundFont, from donor: SoundFont) throws -> SoundFont {
    let source = SoundFontAddress(bank: 0, program: 0)
    let entries = [SoundFontImport(source: source, destination: .init(bank: 8, program: 107)),
                   SoundFontImport(source: source, destination: .init(bank: 96, program: 107))]
    return try base.importing(presets: entries, from: donor)
}
```

- [GS](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=161) では CC0 が 8、[XG](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=85) では CC0 が 0、CC32 が 96 のときの PC 107 に対応します。[GM2](https://amei.or.jp/midistandardcommittee/Recommended_Practice/GM2_japanese.pdf#page=34) の 121/1/107 では、専用音色がなく名称の条件を満たすときに `8:107` の Taisho Koto を試します。[XGlite の 2 機種](MIDI.md#xglite)でも XG と同じ 0/96/107 を受けます。機種ごとに選択結果を `Synthesizer.selection()` で確認できます。
- `try SoundFontImport.parseList("0:0=8:107,0:0=96:107")` でも同じ指定を作れます。NeiroPlayer の「番号で選択」と CLI の `--import` もこの書式です。従来の `0:4` は `0:4=0:4` と同じ意味です。1 回の指定内で同じ適用先に異なる追加元を指定すると失敗します。同じ組は 1 回と数えます。入力は重複を含めて 1〜65,536 組です。
- 同一の追加元を 2 か所に展開しても、1 回の呼び出しの中では波形を共有します。展開する領域やモジュレーターの総数には SF2 読み込み時と同じ上限があります。各指定は呼び出し開始時の追加元を参照するため、同じ音源の中での音色の交換にも使えます。
- C では次のように指定します。エラー確認、ハンドルの寿命、上限の扱いは上の例と同じです。

```c
NeiroPresetImport entries[] = {
    {{0, 0}, {8, 107}},
    {{0, 0}, {96, 107}}
};
NeiroErrorInfo info = {0};
NeiroBank *mixed = neiro_bank_import_mapped_presets(base, other, entries, 2, 64u << 20, &info);
if (mixed) {
    // Use the combined bank.
    neiro_bank_free(mixed);
}
```

NeiroPlayer は従来の同一番号の設定も読み込みます。別の番号に割り当てた設定は旧版から読み込めません。旧版に戻す場合は、番号を変えた行を解除して「適用」してください。音源の組み合わせは MIDI 設定の JSON には含まれません。

### 一部の鍵だけを差し替える

例として、追加元の 0:0 の鍵 48 にキック、50 にスネアがある場合を考えます。標準キット 128:0 の 36 と 38 だけにこの 2 音を使い、他の鍵は残せます。ここで指定するのは SF2 内の鍵番号です。追加元の配列を確認してから指定してください。

```swift
import NeiroKit

func customizeKit(base: SoundFont, donor: SoundFont) throws -> SoundFont {
    let slots = try SoundFontImport.parseList("0:0=128:0")
    let keys = try SoundFontKeyMapping.parseList("48=36,50=38")
    return try base.overlaying(presets: slots, from: donor, keys: keys)
}

func customizeBass(base: SoundFont, donor: SoundFont) throws -> SoundFont {
    let slots = try SoundFontImport.parseList("0:0=0:38")
    return try base.overlaying(presets: slots, from: donor)
}
```

- `keys` を省くと、追加元の鍵域とベロシティ範囲に重なる部分だけを差し替えます。重なるレイヤーは追加元のものをすべて使います。範囲内の波形が無音でも元の音には戻りません。
- 指定する場合は 1〜128 組で、それぞれ 0〜127 の `追加元=適用先` です。`48` は `48=48` と同じです。移動した音は元の音程と、音源側で指定された固定キーを保ちます。演奏やノートオフには適用先の鍵を使います。音源の排他クラスや各機種のドラム設定は別に働きます。
- 同時に指定した全音色に同じ鍵の指定を適用します。どれか一つに指定した鍵の発音領域がない場合や、同じ適用先に異なる追加元がある場合はエラーになります。複数の適用先に同じ波形を使う場合は 1 回の呼び出しで共有できます。
- 既存の音色名は残ります。空き番号に追加すると、その番号には指定範囲の音だけが入ります。それまでは別のキットに代替できた音が鳴らなくなることがあります。たとえば 128:24 が空なら、必要に応じて `base.importing(presets: SoundFontImport.parseList("128:0=128:24"), from: base)` を `try` で先に実行してください。代替の判定は組み合わせた後の音色構成に基づきます。
- 読み込み時に範囲を確定します。オーディオコールバックでは実行しないでください。追加分は指定した鍵が使う波形だけを展開し、保持中の PCM を合わせて既定 64 MiB が上限です。ライブ用に必要な範囲を `requiredSampleBytes(for:)` で確認し、`preparing(_:maximumSampleBytes:)` で準備すると、元のファイルを使わず演奏できます。再準備中は両方の PCM がメモリにあることに注意してください。

C でも寿命と上限の扱いは通常の追加と同じです。収録範囲のみを差し替える場合は、鍵の配列と件数に `NULL, 0` を渡します。

```c
NeiroPresetImport slot = {{0, 0}, {128, 0}};
NeiroKeyMapping keys[] = {{48, 36}, {50, 38}};
NeiroErrorInfo info = {0};
NeiroBank *mixed = neiro_bank_overlay_presets(base, other, &slot, 1, keys, 2, 64u << 20, &info);
if (mixed) {
    // Prepare the desired presets before live playback.
    neiro_bank_free(mixed);
}
```

NeiroPlayer の「音色の組み合わせ」から「番号で選択」を開くと、既定の「音色全体」のほかに「収録範囲のみ」「鍵を指定」を使えます。適用先ごとに 1 つの追加元を保存できます。元の音源に 128:0 があり、空いているドラム番号を選んだ場合は「空きドラムに元の標準キット（128:0）を複製」を使えます。チェックすると標準キットを複製してから指定範囲を差し替えます。既存のキットはこの複製の対象外です。旧版に戻す場合は、部分的な差し替えを解除して「適用」してください。

## プライバシーマニフェスト

NeiroKit はユーザーが選んだファイルやアプリ内の SF2 を開くとき、`fstat` で通常ファイルかどうかとサイズを確認します。再生用ライブラリはファイルの内容やメタデータを外部へ送信しません。[Apple の利用目的の分類](https://developer.apple.com/documentation/bundleresources/app-privacy-configuration/nsprivacyaccessedapitypes/nsprivacyaccessedapitype)に従い、[マニフェスト](../Sources/NeiroEngine/PrivacyInfo.xcprivacy)にユーザーがアクセスを認めたファイルの `3B52.1` とアプリのコンテナ内のファイルの `C617.1` を記載しています。

0.16.0 以降の SwiftPM では両ライブラリが使う `NeiroEngine` のリソースとして、XCFramework では各プラットフォームのフレームワーク内に収録します。独自のビルド手順を使う場合は [Apple の配置方法](https://developer.apple.com/documentation/bundleresources/adding-a-privacy-manifest-to-your-app-or-third-party-sdk)を参照し、アプリのアーカイブに含まれることを確認してください。NeiroPlayer は最後に使った音源などをアプリ専用の `UserDefaults` に保存するため、アプリ側で `CA92.1` を追加しています。

## GM の収録範囲を調べる

`SoundFont.generalMIDICoverage` は SF2 のバンク 0 の PC 0〜127 と、バンク 128 の PC 0 のキー 35〜81 を調べます。NeiroPlayer の MIDI 音色設定でも件数を確認できます。SF2 に少なくとも1つの有効な Note On の範囲があるかを調べるため、波形が無音か、音色名が正しいかは判定しません。マッピングや代替音の適用前の値です。

```swift
let coverage = bank.generalMIDICoverage
print(coverage.missingPrograms, coverage.missingPercussionKeys)
let standardKit = SoundFontAddress(bank: 128, program: 0)
let hasSnare = bank.hasRegion(at: standardKit, key: 38, velocity: 100)
```

`hasRegion` は `key` または `velocity` を省略しても使えます。C では `neiro_bank_has_region(bank, 128, 0, 38, 100)` を使います。省略する引数には -1 を渡します。キーは 0〜127、ベロシティは 1〜127 が有効です。発音前の読み込み時に検査してください。事前展開した音源では展開した範囲のみを対象にします。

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

## 演奏設定の保存と復元

シーケンサーの再生位置を記録するときに、同じ時刻のシンセ設定も保存できます。時刻まで合成または無音送りを済ませ、MIDI の送信と直列に呼び出します。処理中に一時メモリを確保するので、音声デバイスのコールバックでは使わないでください。

```swift
let bytes = try synth.snapshot()
try bytes.write(to: stateURL, options: .atomic)
// 再開時にユーザーの音源と設定でシンセを用意し、次のイベントより前に復元します。
try synth.restore(Data(contentsOf: stateURL))
```

```c
#include <NeiroCore.h>
#include <stdlib.h>

// 成功時は呼び出し側が free します。
void *save_settings(const NeiroSynth *s, size_t *size) {
    *size = 0;
    size_t n = neiro_synth_snapshot_size(s);
    if (!n) return NULL;
    void *bytes = malloc(n);
    if (!bytes) return NULL;
    *size = neiro_synth_snapshot(s, bytes, n);
    if (!*size) { free(bytes); return NULL; }
    return bytes;
}

int load_settings(NeiroSynth *s, const void *bytes, size_t size) {
    return neiro_synth_restore(s, bytes, size);
}
```

保存時の戻り値は書き込んだバイト数、復元時は成功で 1 です。どちらも失敗すると 0 を返します。容量不足のときは書き込みません。破損、未知の版、サイズ違い、メモリ確保失敗があれば、復元前の設定と演奏を維持します。

| 対象 | 復元後の動作 |
| --- | --- |
| 動作中のモード、デュアル設定、32 パートの受信先、音色、保留中の CC0・32、コントローラー、RPN・NRPN、ベンド、調律、ドラム編集、エフェクト設定、マスター音量 | 保存時の設定に戻る |
| 両ポートのランニングステータスと受信途中のデータ | 次の 1 バイトから続けられる。受信済みのバイトを再送しない |
| 発音中のノート、フィルターの履歴、残響 | 復元に成功したときに消える。保存だけでは音は止まらない |
| SF2、音色の上書き規則、リセット時の初期モード、機器 ID、出力レート、最大発音数、出力ゲイン | 復元先のシンセの設定を使う |
| 曲の時刻、次に送るイベントの位置、出力待ちの PCM | アプリで管理する。復元時には古い出力待ちバッファも破棄する |

保存された音色の要求を復元先の音源と規則で解決し直します。無効な PC が無視された場合は、その直前に採用された要求を使います。`neiro_synth_select` で直接指定した SF2 番号が新しい音源になければ、そのパートは無音になります。

### 受信中のデータを保ったまま鍵を鳴らす

画面の鍵盤やシーケンサーから、完結した MIDI 1.0 チャンネルメッセージを 1 件送れます。受信中のバイト列に別のステータスバイトを挿入すると、途中のメッセージや SysEx が途切れます。ホスト側の操作には `sendChannelMessage` を使うと、どちらのポートも次の 1 バイトから受信を続けられます。

設定の復元時に音を再開する例です。シンセの設定とは別に、アプリで押鍵時のポート、チャンネル、鍵番号、ベロシティ、ペダルで保持中かどうかを記録しておきます。ここではポート A、チャンネル 1、鍵 69、ベロシティ 100 を使います。

```swift
try synth.restore(bytes)
synth.sendChannelMessage(0x90, 69, 100, port: .a)
if heldBySustain {
    synth.sendChannelMessage(0x80, 69, port: .a)
}
```

```c
if (neiro_synth_restore(synth, bytes, size)) {
    neiro_synth_send_channel(synth, 0, 0x90, 69, 100);
    if (held_by_sustain) {
        neiro_synth_send_channel(synth, 0, 0x80, 69, 0);
    }
}
```

- 音はアタックから始まります。元の波形の途中からは再開できません。サステインで保持していた場合は、復元した CC64 が有効なうちに離鍵します。ドラムのような一度だけ鳴らす音を再発音するかどうかはホストが決めます。
- ステータスは `0x80...0xEF` で下位 4 ビットがチャンネルです。各データは 0〜127 です。プログラムチェンジとチャンネルプレッシャーでは第 2 データに 0 を指定します。Swift では省略できます。C ではポート 0 が A、1 が B です。入力が不正な場合は Swift で `false`、C で 0 を返して何も変更しません。成功は入力を受け付けたことを表します。受信スイッチや音色の設定によっては音が出ません。
- 呼び出し時に反映されます。イベント時刻まで音声を出力してから同じシンセの操作を直列に実行します。設定や発音中の音は通常の MIDI 入力と共有します。別スレッドの入力を時刻付きで受けるときは [LiveInstrument](Live.md) が使えます。
- ホストのメッセージは Active Sensing のタイマーを延長しません。監視対象の機器から届くデータには従来の `send(_:port:)` または `neiro_synth_send_port` を使います。

### 別の版で保存した設定を試す

[照合用のスクリプト](../Scripts/test-snapshots.sh)は、macOS で保存側と復元側の XCFramework を別のプロセスに読み込みます。復元側は `sendChannelMessage` を備えた 0.28.0 以降を使います。スクリプトはリポジトリのルートから実行できます。

```bash
Scripts/build-xcframework.sh
Scripts/test-snapshots.sh /path/to/old/NeiroKit.xcframework .build/NeiroKit.xcframework
```

[Swift の検証プログラム](../Benchmarks/Snapshots.swift)では、GM、GS、XG、XGlite、自動判定とエフェクト設定を含む 13 条件を 44.1 kHz で保存し、44.1・48・96 kHz で復元します。保存形式、両ポートの受信状態、全 32 パートの音色、保持鍵の再発音、短すぎるデータを渡した後の状態を確認します。復元した音を、同じ復元先で最初から設定した音とサンプルごとに比較します。版をまたいだ音質の差はこの検査では判定しません。

第 3 引数を省くと一時フォルダーに正弦波の SF2 を作ります。3 番目の引数に手元の SF2 を渡す場合はバンク 0 のプログラム 0・1 で鍵 69 を持続できるものを使います。出力機器を開かずに合成し、生成したデータは終了時に削除します。

### 保存形式と互換性

バージョン 1 のデータは引き続き読み込めます。以前からある設定だけを使う場合は同じ形式で保存します。GS 挿入エフェクトや EQ、XG の追加エフェクト、GS や XG の制御先の設定、発音数の予約、XG の MIDI Master Tuning、VL や MU の追加設定を変更した場合、VL や SG の音色を選択中かボードの割り当てを保存する場合、GM2 または XGlite を使用中の場合、SysEx の本文を 1,024 バイトを超えて受信中の場合はバージョン 2 になります。0.8 以前はバージョン 2 を読み込めません。0.9 は 0.10 で増えた選択ビットを含むデータを読み込めません。0.10 以前は、0.11 で追加した種類や制御設定を含む GS 挿入エフェクトのデータを読み込めません。C からは毎回、保存の直前に `neiro_synth_snapshot_size` で容量を問い合わせてください。

#### バージョン 1

ホストはバイト列をそのまま保存してください。先頭の 4 フィールドは順に、版番号 1、識別子 `NKSY`、ヘッダー込みのサイズ、本文の CRC-32/ISO-HDLC です。各 4 バイトで数値はリトルエンディアンです。ライブラリのバージョン番号とは別に管理します。

| 先頭からのバイト位置 | 内容 |
| ---: | --- |
| 0 | ヘッダー、16 バイト |
| 16 | デュアル設定とランダムパンのシーケンス、5 バイト |
| 21 | モジュール 2 台分、各 156 バイト |
| 333 | 受信途中の状態 2 ポート分、各 1,031 バイト |
| 2,395 | 32 パート、各 344 バイト |
| 13,403 | 共有ドラム設定 4 組、各 2,059 バイト |
| 21,639 | パート別ドラム設定 32 組、各 2,059 バイト |

合計は 87,527 バイトです。容量は API に問い合わせてください。SF2 やファイルへの参照は入りません。受信途中の SysEx はデータの一部を含むため、保存ファイルは利用者のローカルに置いてください。[実装](../Sources/NeiroEngine/Snapshot.swift) と [動作テスト](../Tests/NeiroKitTests/SnapshotTests.swift) で各フィールドと互換性を確認できます。

#### バージョン 2

GM2 の受信状態（プロファイル番号 10）は 0.51.0 から保存・復元できます。GS Mode 2 の片方のポートだけが GM2 の場合も同じです。GM2 を使っていない保存状態の要件は変わりません。

バージョン 1 と同じ順序の基本データに、GS 挿入エフェクト用のパート選択 4 バイト、種類 2 バイト、パラメーター 32 バイトを追加します。0.11 では先頭の予約領域の2バイトに制御元 1、2 の最終値を保存します。未割り当ての値とベンドの中央は 0、深さも中立が 0 となるように格納します。XGlite では新しいプロファイル番号、VL では新しい音色区分 4 を使います。追加設定があれば、さらに 4 バイトの選択ビット列と設定値が続きます。ビット 0 は EQ で、GS のパート選択 4 バイト・設定値 4 バイトと XG の設定値 21 バイトです。ビット 1 は受信中の長い SysEx で、両ポートの 1,025 バイト目以降を各 1,024 バイトずつ保持します。未使用領域はゼロです。2,048 バイトを超えると内容を破棄し、次のステータスまで読み飛ばす状態はバージョン 1 と同じ形式で保存します。ヘッダーの版番号は 2 で、サイズと CRC の計算には追加データを含めます。復元時は出力レートに合わせて時間とフィルター係数を計算し直します。

次のデータを初期設定と異なるときだけ追加します。ビット 2〜5、7〜11、14〜18 は XG 用です。古いバージョンの基本データにあるディレイの時間やリターンの値は従来の位置に残ります。

| 選択ビット | バイト数 | 内容 |
| ---: | ---: | --- |
| 2 | 120 | 挿入 1、挿入 2、Variation の各 40 バイト。タイプ、パート、5 つの制御入力の深さと 16 個のパラメーター |
| 3 | 1,184 | 32 パート分の制御先と深さ。ベンド幅は従来の RPN と共有し、重複保存しない |
| 4 | 36 | リバーブとコーラス各 18 バイト。タイプと 16 個のパラメーター |
| 5 | 64 | 0.12 以降。DrumS1〜4 の Rcv NOTE OFF を明示的にオンにしたキー。各 128 ビットでキー 0 が最下位 |
| 6 | 2,144 | 0.13 以降。GS の 32 パート × 67 バイト。CC1、CC2 の番号、アドレス順の 65 設定。ベンド幅は RPN 0 に保存 |
| 7 | 128 | 0.13 以降。XG 32 パート × 4 バイト。ピッチエンベロープの `08 nn 69`〜`6C` |
| 8 | 160 | 0.13 以降。XG 32 パート × 5 バイト。低域・高域ゲイン、低域・高域周波数とハイパス |
| 9 | 1,580 | 0.13 以降。DrumS1〜4 の各キー 13〜91。設定の順序はビット 8 と同じ |
| 10 | 64 | 0.13 以降。VL の 32 パート × 2 バイト。ベンド下端（未指定は 0）とフィルターのエンベロープの深さ |
| 11 | 632 | 0.13 以降。DrumS1〜4 の各キー 13〜91。音程とカットオフのベロシティ感度を各 1 バイトの符号付き整数で記録 |
| 12 | 32 | 0.13 以降。XG または初代 SC-55 の発音数予約。A1〜A16、B1〜B16 の順で各 1 バイト |
| 13 | 16 | 0.14 以降。GS のモジュールごとに 8 バイト。リバーブのキャラクター・時間・反復量・プリディレイ、リバーブ・コーラス・ディレイの入力ローパス、リバーブからコーラスへの送りの順 |
| 14 | 1 | 0.18 以降。XG の MIDI Master Tuning 基準値（既定の 128 を除く） |
| 15 | 336 | VL の制御元と深さを各 10 バイト、CC2・4・13 の明示的なゼロを示すフラグ 1 バイト。計 16 パート |
| 16 | 4 | MU の音色マップ、EQ 固定、GM/XG System On とバンク選択の受信設定 |
| 17 | 128 | VL Internal の参照先 64 組。バンク値は 0 が未指定、1・2 がプリセット、3 が Custom。続いて 0〜127 のプログラム番号 |
| 18 | 13 | VL システムの `00 00 0B`〜`00 00 17` の順にブレスとリップ入力の追加設定 |
| 19 | 2,816 | GS ユーザー音色 256 個。マップ、バンク、プログラムと内部順の 8 補正値 |
| 20 | 3,096 | GS ユーザードラム 2 組。名称各 12 バイトと 256 鍵分の各 12 項目 |
| 21 | 1,408 | GS ユーザーエフェクト 64 個。各タイプ 2 バイトとパラメーター 20 個 |
| 22 | 8 | [VL ボードの割り当て](MIDI.md#vl-のパート割り当て) を番号順に 1 バイトずつ保存。パートは 0〜15、未割り当ては 127 |
| 23 | 256 | [VL の調律とピッチエンベロープ](MIDI.md#vl-の音律と発音時の音程)。パート 1〜16 の順に 12 音の調律を符号付きで 12 バイト、ピッチ設定を 4 バイト |
| 24 | 4 | [VL の音域別の設定](MIDI.md#vl-の音量と明るさを音域で変える)。音量の基準鍵、深さ、カットオフの基準鍵、深さの順に各 1 バイト |
| 25 | 8 | [SG ボードの割り当て](MIDI.md#sg-のパート割り当て)を番号順に各 1 バイト。パートは 0〜15、未割り当ては 127 |

ビット 5 は XG の標準設定では最後まで鳴らす単発音を、曲の指定で Note Off に従わせるときに使います。通常の Note Off スイッチは基本データに残ります。明示的なオンがないときはこのブロックを保存しません。未知の選択ビットは復元を拒否するため、ビット 5 の付いた状態には 0.12 以降、ビット 6〜12 には 0.13 以降、ビット 13 には 0.14 以降、ビット 14 には 0.18 以降、ビット 15〜18 には 0.19 以降、ビット 19〜21 には 0.21 以降、ビット 22 には 0.22 以降、ビット 23 には 0.23 以降、ビット 24 には 0.31 以降が必要です。

[GS ユーザー設定](MIDI.md#gs-のユーザー音色とエフェクト)は音色・ドラム・エフェクトを独立して保存します。3 種類とも使うと最大 7,320 バイト分の値が加わります。ユーザーエフェクトの保存値と現在使用中の挿入エフェクトは別々です。参照先が未確定の音色や書き込み途中のドラム設定も保持します。復元時は受け側の SF2 と手動の割り当てを使って音色を選び直します。

VL の調律とピッチエンベロープは、通常の XG 音色と設定が異なる場合だけ独立して保存します。ビット 23 のないデータでは XG パートの保存値を VL 音色にも適用します。Variation や Insertion の送り先を AD1・AD2 にした状態は、既存の送り先の欄に 64・65 を記録するため、復元には 0.23 以降が必要です。

VL の音域別の設定は、4 個の値のいずれかが初期値（60、64、60、64）と異なるときだけ保存します。どれも 0〜127 です。ビット 24 のない保存状態ではこの 4 個を初期値にします。ベンド下端とフィルターのエンベロープの深さは、既存の VL のパート設定に保存します。

SG の Part Assign を受け付けると、バージョン 2 のビット 25 を使います。復元には 0.36 以降が必要です。8 台とも未割り当てなら SG は全パートで無音です。ビット 25 がない以前の状態では、どのパートでも音色の選択だけで SG を使えます。SG の音色規則は復元先で指定してください。

VL ボードの割り当ては XG で 1 台以上割り当てた場合だけ保存します。割り当てを含む状態の復元には 0.22 以降が必要です。発音中のサンプルや打鍵の順番は復元しません。

[ブレスによる圧力の初期設定](MIDI.md#ブレスで-vl-音色の強弱を付ける)には、`neiro_synth_configure_options` のオプションに `NEIRO_VL_BREATH_PRESSURE` を渡します。現在の圧力の制御元と深さは、既存の VL パートの保存欄から復元します。その後の再初期化には復元先で指定したオプションが働きます。

MU の設定と VL の参照先は、XG から自動判定で GM に切り替わった間も保持します。SG の選択を含む保存状態の復元には 0.20 以降が必要です。音源、音色の組み合わせ、手動規則、`useGMForMissingVL`、`extendMelodicRange`、`useBreathForVLPressure` はホスト側の設定です。復元先で同じ音を使うには、復元前にこれらをそろえてください。`neiro_synth_configure_options` は不明なビットを受け取ると設定を変更せずに失敗します。従来の `neiro_synth_configure` と `neiro_synth_configure_ex` はオプションを 0 に戻します。ドラムの排他グループは以前からあるキー単位の値を復元します。シンセ全体をリセットすると他の演奏設定とともに、現在のマップの初期グループに戻ります。

0.18 以降の GS と `automatic` では、パートごとの発音方法のバイト値 2 が Limited Multi を表します。0 と 1 は従来どおり Single と Full Multi です。これは保存形式の値で、GS の DT1 の値とは順序が違います。以前の版のデータにある 1 は Full Multi として復元し、XG の値 2 は従来どおり音色の指定に従います。設定の再現には保存した版以降の NeiroKit を使ってください。

以前のデータには XG の MIDI Master Tuning の基準値がありません。復元時に演奏中の調律設定は維持し、次の XG System On では基準値 128 に戻ります。

## レベルを決める

フルスケールのモノラル音源 1 ボイス、ベロシティ 127、CC7 と CC11 が 127、パンが中央、マスター音量最大、エンベロープのレベル 1、追加の減衰やエフェクトなしを基準にします。左右それぞれの公称ピークはゲインを g とすると `g / √2`、dBFS では `20 log10(g / √2)` です。g が 0 なら無音です。

| 条件 | 左右それぞれの公称ピーク | PCM16 換算 |
| --- | ---: | ---: |
| g = 1 | −3.01 dBFS | 約 23,170 |
| g = 0.5（既定値） | −9.03 dBFS | 約 11,585 |
| g = 0.5、下記の振幅 0.5 の正弦波 | −15.05 dBFS | 約 5,793 |

初期状態の CC7 は 100 です。標準の SF2 モジュレーターでは、CC7 を 127 にした場合に比べ約 4.15 dB 下がります。音色固有の減衰、レイヤー、フィルター、音の重なりによって実際のピークは変わります。位相がそろった同じ音を 2 つ重ねると約 6 dB 上がります。曲全体の最大音量はこの表からは決まりません。

`neiro_synth_mix_i32` は各チャンネルのサンプルに 32,768 を掛けて四捨五入し、既存の値に加算します。NaN はそのチャンネルに 0 を加え、正負の無限大や範囲外の値は Int32 の上下限で飽和します。PCM16 への最終的な制限は全音源の加算後にホストで行います。

### SF2 のベロシティとパン

0.15.0 から、SF2 の `ifil` が **2.01** のときだけ、既定のベロシティからフィルターへの変調が 63 以下で有効になります。64 以上ではこの経路による音色の変化はありません。2.04 を含むそれ以外の対応バージョンは、従来どおり連続的に変化します。どちらでも、同じ入力・出力・副入力・変換を持つ楽器側のモジュレーターは既定の経路を置き換えます。量が 0 なら無効化されます。プリセット側のモジュレーターは加算します。

この区別は [2.01 の 8.4.2](https://www.suonoelettronico.com/downloads/soundfont_specifications_2_1.pdf#page=53) と [2.04 の 8.4.2](https://www.synthfont.com/sfspec24.pdf#page=42) に沿っています。2.01 の副入力は、表の数値とビットの説明が食い違うため、負方向・単極のスイッチとして `0x0d02` と解釈します。[境界値と上書きのテスト](../Tests/NeiroKitTests/VelocityFilterTests.swift) では、指定ベロシティを使う音色も確認します。

CC10 による通常のパンは従来と同じく中央から左右に最大 500 単位です。SF2 が CC10 からパンへの変調を明示している場合は、その量を半分にせず使います。例えば、左右に振り分けた 2 枚のサンプルに量 1,000 を指定すると、端まで動かしたときには [両方の音が同じ側に寄ります](../Tests/NeiroKitTests/PanModulatorTests.swift)。既定のパンと同じ変化幅を明示したい場合は 500 を使います。

これらの変更は、GM、GS、XG、XGlite と直接指定した音色のすべてに共通です。同じ MIDI を再生しても、SF2 によって明るさや定位、左右それぞれのピークが変わります。タイムスタンプの扱いは変わりません。

### SF2 の持続音量と負の補正値

[持続音の減衰量](https://musescore.org/sites/musescore.org/files/2023-01/sfspec24.pdf#page=34)（ジェネレーター 37）は、楽器の設定とプリセットの補正を足した後、0〜1,440 センチベルに収めます。例えば 100 と −50 なら、持続音はピークから 5 dB 下がります。100 と −1,000 なら 0 dB です。発音中のレイヤーにかかる初期減衰量（48）は別に残ります。[ライブと通常合成のテスト](../Tests/NeiroKitTests/AttenuationTests.swift)では、初期減衰量を 260 にした場合に 10.4 dB 下がることも確かめます。

### SF2 の連続コントローラーとプレッシャー

CC、ポリフォニックキープレッシャー、チャンネルプレッシャーを直線・単極の入力に使うモジュレーターは、MIDI 値 `n` を正方向では `n / 128`、負方向では `(127 - n) / 128` に変換します。変調量を調節する副入力にも同じ計算を使います。以前は 127 で割っていたため、正方向では 127、負方向では 0 で変調が少し深くなっていました。

[SF2 2.04 の 8.4.8 と 8.4.9](https://musescore.org/sites/musescore.org/files/2023-01/sfspec24.pdf#page=44) にある既定の CC91 と CC93 は、値 127 でリバーブとコーラスへの送り量にそれぞれ **19.84375%** を加えます。音源が送り量を設定した場合はその値と合わせ、上限を 100% にします。出力の音量はエフェクトや戻り量によって変わります。音源側で既定の経路を置き換えた場合は、その指定を優先します。

[合成結果の確認](../Tests/NeiroKitTests/LinearSourceTests.swift)では入力を音程に割り当て、打鍵後の周波数を測ります。[内部値の検査](../Tests/NeiroCoreChecks/ControlScaleChecks.swift)では 128 段階をすべて調べます。既定のパン、音量、ピッチベンド、GS・XG 固有のモジュレーションホイールの深さは従来どおりです。

### SF2 の音量 LFO

[ジェネレーター 13](https://musescore.org/sites/musescore.org/files/2023-01/sfspec24.pdf#page=32) は音量の揺れ幅をセンチベルで指定します。NeiroKit は [SoundFont Spec Test の試験 5](https://github.com/mrbumpy409/SoundFont-Spec-Test#test-5-modulation-lfo) にある Sound Blaster の動作に合わせ、SF2 の音量が減衰前の大きさを超えないようにします。例えば ±6 dB のトレモロをかけると、減衰がない音では 0 から −6 dB の範囲で変化します。6 dB 以上減衰している音では上下に 6 dB ずつ変化します。

[自動テスト](../Tests/NeiroKitTests/VolumeLFOTests.swift) でアタック中の変化、演奏中のエクスプレッション、途中再生のフェード、XG の AMOD との併用を検査します。上限は SF2 の各レイヤーに適用します。複数の音を足した後のピークは 0 dBFS を超えることがあります。

### SF2 内の波形の位置

サンプルの読み出し位置は各レイヤーの先頭を 0 として計算します。以前は SF2 のサンプルプール内の位置を小数部と一緒に進めていたため、大きな音源の後ろにある音を長く伸ばすと丸め誤差が蓄積しました。同じ音をファイルのどこに置いても再生時の位相がそろいます。設定の変更は不要です。以前の版で保存した波形のハッシュは変わることがあります。

[配置を変えるテスト](../Tests/NeiroKitTests/SamplePositionTests.swift)は 16 bit と 24 bit の同じ音を 2 GiB 離して置き、メモリーマップと事前に展開した音源の両方で波形を比べます。

### SF2 の変調エンベロープ

[ジェネレーター 30](https://musescore.org/sites/musescore.org/files/2023-01/sfspec24.pdf#page=33) の時間は変調量が 100% から 0% に戻るときの値です。例えば 1 秒に設定して変調量 50% で離鍵すると、0.5 秒で基準の音程とカットオフに戻ります。以前は途中で離鍵しても 1 秒かかっていました。変調が残っている音の余韻や曲のピークが変わることがあります。音量エンベロープの時間、発音開始位置と出力バッファは変わりません。

[再生テスト](../Tests/NeiroKitTests/ModulationEnvelopeTests.swift) は 44 kHz と 96 kHz の生成音で、途中離鍵後の音程とバッファを分けたときの一致を検査します。[エンジンのテスト](../Tests/NeiroCoreChecks/ReleaseChecks.swift) は 1 フレーム未満の変調から長いリリースまで、残り時間と変調量を検査します。

0.11.0 では [SF2 2.04 のジェネレーター 26](https://www.synthfont.com/sfspec24.pdf#page=33) に合わせて、変調エンベロープの立ち上がりを凸曲線に変更しました。途中で離鍵すると、その時点の変調量からリリースに入ります。ピッチやフィルターの動く速さが変わるため、同じ SF2 と MIDI でも波形、音量、響きが変化することがあります。音量エンベロープのアタックと、ライブ入力の `trimDefaultDelay` の適用条件は従来と同じです。[合成テスト](../Tests/NeiroKitTests/ModulationEnvelopeTests.swift) では音程、カットオフと途中離鍵を検査します。

### SF2 の初期減衰

0.7.0 から、SF2 のプリセットと楽器に記録された `initialAttenuation`（ジェネレーター48）は、合計50ごとに 2 dB 下がります。[仕様書の単位](https://musescore.org/sites/musescore.org/files/2023-01/sfspec24.pdf#page=36) をそのまま適用していた 0.6.2 以前では 5 dB 下がりました。実機で作られた音色のバランスに近づけるため、すべての MIDI プロファイル、ライブ演奏、ファイル再生で同じ換算を使います。

音源に記録された符号付きの合計だけを 0.4 倍してセンチベルに換算します。既定のベロシティ、CC7、CC11 や音源側のモジュレーターが加える減衰量には 0.4 倍の換算を適用しません。負の値はこれらの減衰を相殺できます。合算後に減衰量の下限を 0 に制限します。以前より大きく鳴る音色があるため、ホストでミックスした後のピークを再確認してください。

[SoundFont Spec Test #11](https://github.com/mrbumpy409/SoundFont-Spec-Test#test-11-attenuation-amount) の[公開録音](https://github.com/mrbumpy409/SoundFont-Spec-Test/tree/07e9de77db6f4c9fdfeacdf69b9c576e1f5f481b/recordings)と比較しました。値 0〜300 を 50 刻みで設定した 7 音について、最初の音を基準にした相対レベルの誤差です。

| 録音 | 値300での実測減衰 | 0.6.2 の RMSE | 0.7.0 の RMSE |
| --- | ---: | ---: | ---: |
| Sound Blaster Live! | 12.04 dB | 10.88 dB | 0.13 dB |
| AWE64 Gold | 12.80 dB | 10.72 dB | 0.33 dB |
| Audigy 2 ZS | 11.67 dB | 11.02 dB | 0.23 dB |

各録音の試験開始位置を合わせ、各音の開始後 100〜300 ms の左右を合わせた RMS から求めました。Live!、AWE64 Gold は試験 v3.0、Audigy 2 ZS は v3.1 です。これは SF2 の初期減衰についての比較です。GS・XG 専用音源の波形やエフェクトは評価していません。[自動テスト](../Tests/NeiroKitTests/AttenuationTests.swift) は生成した正弦波だけで音量とコントローラーの動作を検証します。

## テスト音源を生成する

```sh
swift run -c release neiro make-test-bank /path/to/new.sf2
swift run -c release neiro make-test-bank /path/to/other.sf2 --name "Bank B"
```

または SwiftPM のテストターゲットに `.product(name: "NeiroTestSupport", package: "NeiroKit")` を追加します。テスト専用の製品は演奏用のライブラリや XCFramework には含まれません。

```swift
import NeiroTestSupport

let bytes = TestSoundFont.data()
let other = TestSoundFont.data(name: "Bank B")
try TestSoundFont.write(to: newURL, name: "Bank A")
try TestSoundFont.write(to: otherURL, name: "Bank B")
```

名前を省略すると `Neiro Sine` になります。音源を差し替えた後に `SoundFont.name` または `neiro_bank_name` で読み分けられます。変更するのはファイル内のバンク名と関連するサイズだけです。プリセットの番号、名前、発音は同じです。

[SF2 2.04 の 5.3 節](https://www.polyphone.io/doc/files/sf_specifications_v2.04.pdf#page=17) に合わせて、`INAM` には最大 255 バイトの ASCII 文字列を入れ、末尾に 1 個か 2 個の NUL を足して偶数長にします。印字可能な ASCII 以外は `\u{97F3}`（音）のように表し、上限を超える文字以降を省きます。末尾のスペースは除き、空なら既定名を使います。判定に使う名前は短い英数字で先頭から違いを付けてください。

数式から生成した 44,000 Hz、16 ビット、ピーク 16,384 の正弦波サンプルを 1 つ使います。ノート 69 でバンク 0 のプログラム 0 は 440 Hz、プログラム 1 は 880 Hz、バンク 128 のプログラム 0 は 440 Hz です。出力先に既存のファイルがあれば失敗します。生成したデータはホスト側のテスト終了時に破棄できます。
