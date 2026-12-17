# NP2A の MPU-98II に接続する例

この例は NeiroKit 側だけで完結します。NP2A のチェックアウトを読み取り、元のファイルや設定は変更しません。アプリ全体や PC-98 のゲームを起動せずに MIDI とミキサーの境界を検証できます。

## 手元で確認する

NP2A のサブモジュールが展開済みの状態で、NeiroKit のルートから実行します。パスは手元のファイルに合わせてください。

```sh
NEIRO_NP2_ROOT="$HOME/Github/NP2_mac" swift test --filter np2aHostContract
Examples/NP2A/check.sh "$HOME/Github/NP2_mac" "/path/to/bank.sf2"
```

上のテストは数式から波形を生成します。下のスクリプトは外部 SF2 のバンク 0、プログラム 0 で C4、E4、G4 を鳴らします。この鍵域で発音する音源を選んでください。

ビルド済みの XCFramework を検証する場合は、第 3 引数で指定できます。この場合、テストはパッケージ内の公開ヘッダーと動的ライブラリを使います。

```sh
Scripts/build-xcframework.sh
Examples/NP2A/check.sh "$HOME/Github/NP2_mac" "/path/to/bank.sf2" .build/NeiroKit.xcframework
```

`check.sh` はローカルの NP2A から `cbus/mpu98ii.c` と `sound/sound.c` を直接コンパイルし、NeiroKit と一時的にリンクします。`Check.c` は割り込み、タイマー、録音、ホストの音声デバイスの代役です。MPU-98II の実装に UART コマンドを送り、MIDI のバイト列を出力します。

### PC-9821 と PC-9801 の比較

`Sources/NP2Core` で IA-32 構成を検査します。`Sources/NP2Core98` もある場合は i286 構成でも同じ MIDI を入力し、出力レートごとに左右両チャンネルの全フレームから計算したチェックサムと件数を比較します。成功時には `IA-32 and i286 results match` と表示します。音声はファイルに保存しません。比較するのは各 CPU 構成でビルドした MPU とミキサーです。ゲスト CPU の命令実行や、両コアを同じプロセスで起動した際の動作は別に確認してください。

外部音源がなくても、次の手順で正弦波のテスト音源を一時生成して同じ検査ができます。

```sh
(
    set -eu
    temp=$(mktemp -d)
    trap 'if [ -f "$temp/test.sf2" ]; then unlink "$temp/test.sf2"; fi; rmdir "$temp"' EXIT
    swift run -c release neiro make-test-bank "$temp/test.sf2" --name "MPU Test"
    Examples/NP2A/check.sh "$HOME/Github/NP2_mac" "$temp/test.sf2"
)
```

既存のミキサーに加えた別の定数信号を基準に、次の点を検査します。

- ゲスト時刻を進めた 2.5 ms の範囲には新しい音が混ざらない
- 0.4.0 以降では、音源を読み込んだ直後にファイル記述子を閉じても発音できる。出力レートや初期モードが不正なら、それぞれ別のエラーコードを返して元のシンセを維持する
- 0.4.0 以降では、MIDI を無音送りする区間でも、他の音源の信号がそのまま残る
- バッファから取り出した PCM に演奏の振幅がある
- MIDI パニックと切断の後には元の定数信号だけが残る
- リセットして再接続した後も 44.1 kHz と 48 kHz で鳴る
- 0.5.0 以降では、MT-32 の最初のパートをチャンネル 1 に移し、ノートオンの途中で保存。リセット、復元後に残りのバイトから演奏を続けたときのピークが、保存直後と一致する
- MIDI のゲインを半分にすると、他の音源の信号を維持したまま MIDI のピークだけが半分になる
- XG で指定した効果音だけを無音にし、GS Reset で SC-88、CC32 で SC-55 マップへ切り替え、ホストリセットで設定した SC-88 に戻る

テスト用のオブジェクトと実行ファイルは終了時に削除します。NP2A のソースや実行ファイル、音源はこのリポジトリに含みません。NP2A 側の各ファイルには元のライセンスが適用されます。

## ホストに取り込むときの要点

1. SwiftPM の `NP2Core` ターゲットに `.product(name: "NeiroCore", package: "NeiroKit")` を追加し、`NeiroPort.c` と `NeiroPort.h` をポート層でビルドします。`Check.c` はテスト専用です。
2. [選択した SF2 を開く](#選択した-sf2-を開く) 手順で、ファイル記述子をエミュレーションスレッドに渡します。読み込みと音源の差し替えはオーディオコールバックの外で行います。
3. 各ポートにゼロ初期化した `static NeiroPort` を一つ置きます。コアが停止中に `neiro_port_configure_ex(&midi, bank, rate, NEIRO_AUTO, &info)` を呼びます。出力レートの変更時も同様です。各シンセがバンクを保持するので、全ポートの設定後に `neiro_bank_free(bank)` を呼べます。
4. 通信ポートを開く `commng_create` で `COMCREATE_MPU98II` を振り分けます。未設定の場合は既存の未接続ハンドルを返してください。MPU は戻り値をそのまま参照します。

```c
if (device == COMCREATE_MPU98II) {
    COMMNG output = neiro_port_open(&midi);
    if (output) return output;
}
return &com_nc;
```

5. `sound_reset()` でコールバック一覧が消えるため、その後に一度だけ `neiro_port_register(&midi)` を呼びます。通常のリセット、ステート復元、音声の再初期化の各経路で登録を確認してください。NP2kai のストリーム数には上限があります。通信ポートを開くたびに登録すると同じ音が重複します。
6. ゲスト側では `USEMPU98` とポート・IRQ を設定します。使用しない出力は未接続のままにします。
7. 書き込みと合成はエミュレーションスレッドにそろえます。`sound_sync()` で入力前の時間を確定し、`neiro_synth_mix_i32` で 16 ビット相当の信号を 32 ビットのステレオミックスに加えます。既存のリングバッファ、ミュート、音量制御をそのまま利用できます。
8. リセット時には声を止め、ミキサー停止後に `neiro_port_dispose` で解放します。ミキサーがポートを参照している間は構造体のアドレスを維持します。

### 選択した SF2 を開く

NeiroKit 0.4.0 以降の例です。すでに MIDI 出力を持つホストでは、既存のポート層の参考にしてください。ミキサーや通信ハンドルを二重に登録しないでください。

1. サンドボックス内では、ユーザーが選択した URL かブックマークから復元した URL で [読み取りアクセス](https://developer.apple.com/documentation/foundation/url/startaccessingsecurityscopedresource%28%29) を開始します。ファイルプロバイダを使う場合は `NSFileCoordinator` で読み取りを調整します。
2. そのアクセス中にホストが読み取り専用で開き、ファイル記述子をエミュレーションスレッドで実行する次の関数に渡します。渡した後は受け手が所有し、呼び出し元は閉じません。キューに渡せなかった場合は呼び出し元で閉じます。

```c
#include <unistd.h>
#include "NeiroPort.h"

int replace_bank(NeiroPort *port, int fd, unsigned rate, NeiroErrorInfo *info) {
    NeiroBank *bank = neiro_bank_open_fd(fd, NEIRO_BANK_MAPPED, info);
    close(fd);  // 成否を問わず、同期読み込みが戻ったらすぐ閉じる
    if (!bank) return 0;
    int ok = neiro_port_configure_ex(port, bank, rate, NEIRO_AUTO, info);
    neiro_bank_free(bank);
    return ok;
}
```

3. `neiro_bank_open_fd` は記述子を借り、ファイルの先頭から読みます。位置を変えず、記述子も閉じません。マップと記述子は寿命が異なります。**数 GB の SF2 には既定の `NEIRO_BANK_MAPPED`** を使い、最後のシンセとバンクの解放まで元ファイルを変更せずアクセスを維持します。小さな音源で元ファイルから独立させたい場合は `NEIRO_BANK_COPY` を使えます。ファイル全体分のメモリが必要で、読み込み後は元ファイルへのアクセスを終えられます。
4. 失敗時には新しい音源のアクセスを終了し、従来の音源を維持します。成功時には古い音源を使う最後のシンセがなくなった時点で、古いアクセスを終了します。`startAccessingSecurityScopedResource()` が成功した回数だけ `stopAccessingSecurityScopedResource()` を呼びます。ファイル提供元の読み取り調整が必要な場合、読み取りが終わるまで調整区間を抜けないようにします。

[NeiroPort.c](NeiroPort.c) の `neiro_port_configure_ex` は `neiro_synth_create_ex` と `neiro_synth_configure_ex` の両方が成功してから旧シンセを置き換えます。失敗したときは [エラーコード表](../../Docs/Host.md#エラーを翻訳する) を使い、`info.code` から表示文を選んでください。例えば `NEIRO_ERROR_NOT_SF2` は音源の再選択、`NEIRO_ERROR_PROFILE` は機種設定の見直しを案内します。`info.message` は診断用です。表示用のコードは次の呼び出しで書き換わる前にコピーします。ファイルを開く段階の失敗はホストのエラーとして処理します。

### 早送りやミュートで音を捨てるには

**ミックスする前に MIDI の出力を捨てると確定した区間だけ**、エミュレーションスレッドで `neiro_port_set_discard(&midi, 1)` を呼び、再開時に `neiro_port_set_discard(&midi, 0)` に戻します。切り替え直前に `sound_sync()` で前の区間を確定します。途中の MIDI イベントも通常どおり送ります。

この例のミキサーは捨てる区間に `neiro_synth_advance`、それ以外に `neiro_synth_mix_i32` を使います。どちらも時間が進みます。**同じフレームには片方だけ**を呼びます。無音送りはフィルターとエフェクトの履歴を捨て、残ったボイスを再開時に 2 ms かけて立ち上げます。

ノーウェイトでも録音する場合や、ミュート解除後に残響を保ちたい場合は通常の合成を続けます。リングバッファのあふれなどで、他の音源と混ぜた後に破棄が決まる場合も通常の合成だけで十分です。後から無音送りを追加すると演奏位置が先に進みます。

### GS・XG の設定と入力ポート

初代 SC-55 向けなら初期化時の `NEIRO_AUTO` を `NEIRO_SC55` に変更できます。すでに使用中のシンセで機種を変更する場合は次の関数を使います。

```c
int use_sc55(NeiroPort *port, NeiroErrorInfo *info) {
    return neiro_synth_configure_ex(port->synth, NEIRO_SC55, 0, NULL, 0, info);
}
```

後期機の SC-55 マップは `NEIRO_SC55_MAP`、XG は `NEIRO_XG` です。曲中のモード変更は引き続き有効です。合成中に設定を変えると発音状態が初期化されます。シンセを作り直した場合は設定を再適用してください。[音色の上書きと選択結果の確認](../../Docs/MIDI.md) も参照してください。

この例の MPU-98II はポート A を使用します。S-MPU で 32 パートを共有する場合は、A と B の受信ごとに `sound_sync()` を呼び、同じシンセに `neiro_synth_write_port(synth, portIndex, byte)` で入力します。A は 0、B は 1 です。ミキサーには 1 回だけ登録します。完全に独立した 2 台の音源が必要な場合は、それぞれの `NeiroPort` で同じ `NeiroBank` を共有できます。S-MPU の本体側への接続はこの検証に含みません。

### S-MPU、リセット、呼び出し順の注意点

- S-MPU の非ネイティブモードでは、ポート B が接続されていて `muteB` が無効だと、A のバイト列が B にも転送されます。両方を同じシンセへ送るとノートが重複します。このモードではホストで B のミラー出力を止めます。ネイティブモードで別々に送られる A・B のデータは、そのまま各入力へ渡します。
- 1 台のシンセを共有すると、非デュアルモードでは片方の GM On や GS Reset が両方のパートを初期化します。リセットまで独立させたい場合はシンセを 2 台作成してください。同じバンクを共有できます。
- UART モードはゲストのデータをそのまま渡します。ストリーム中の `FFh` は System Reset で、デュアルモードでも両ポートの演奏と受信途中のデータをリセットします。伝えたくない場合はホストのストリーム入力で取り除いてください。SMF のメタイベントを示す `FFh` はファイルパーサーが処理します。
- 音量変更の `neiro_synth_set_gain`、音色照会の `neiro_synth_selection`、発音数の `neiro_synth_active_voices` もこの例ではエミュレーションスレッドに集約します。UI やオーディオスレッドから同じシンセを並行操作しないでください。
- `neiro_synth_*` はシンセが `NULL` の場合、何も書き込まず、数値を返す関数は 0 を返します。再生停止後は解放済みのポインターを `NULL` に戻してください。

`NeiroCore.h` には 0.4.0 から `NEIRO_VERSION_MAJOR`、`NEIRO_VERSION_MINOR`、`NEIRO_VERSION_PATCH` があります。既存の `NeiroProfile` の数値は固定です。マクロはコンパイル時のヘッダーを表すので、リンク先も対応するバージョンにそろえてください。

### MIDI の音量を調整する

SF2 の音量は音色ごとに異なります。重なった音や一部の強い音色は、既定ゲインでも 16 ビットの範囲を超えます。NeiroKit はミックス前の振幅を保つので、ホスト側で FM、PCM などの音量とのバランスを取ってください。たとえば次の処理で MIDI の振幅を既定値の半分にできます。

```c
// エミュレーションスレッドで、再生中の音量変更をゲスト時刻に合わせます。
sound_sync();
neiro_synth_set_gain(midi.synth, 0.25f);
```

ゲインは 0〜16 の線形倍率で、既定値は 0.5 です。MIDI のリセット後にも保持します。`neiro_port_configure_ex` でシンセを作り直したときは、設定値を再適用してください。最後に、ホスト側で全音源の合計を出力形式に合わせて制限します。

### 演奏設定をゲストの状態に合わせる

`sound_sync()` でゲスト時刻までの演奏を済ませ、[保存・復元 API](../../Docs/Host.md#演奏設定の保存と復元) で得たバイト列をホストの状態と一緒に管理できます。復元は、ホスト側でミキサーと出力先を再設定し終えた後、次のバイトを受け取る前に行ってください。復元直後の MIDI リセットは復元した設定を消します。古い再生バッファはホスト側で破棄します。ホスト側のシーケンサーと UART の状態も別途必要です。

### この例の範囲

この例は出力専用です。外部 MIDI 入力、双方向 SysEx、エミュレーターのセーブファイルへの書き込みは扱いません。ホストの製品コードに組み込む際は、音源が見つからない場合の表示や復元時の再初期化もホスト側で用意してください。
