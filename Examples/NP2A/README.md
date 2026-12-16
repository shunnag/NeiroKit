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

`check.sh` はローカルの NP2A から `cbus/mpu98ii.c` と `sound/sound.c` を直接コンパイルし、NeiroKit と一時的にリンクします。`Check.c` は割り込み、タイマー、録音、ホストの音声デバイスの代役です。実際の MPU-98II に UART コマンドを送り、MIDI のバイト列を出力します。既存のミキサーに加えた別の定数信号を基準に、次の点を検査します。

- ゲスト時刻を進めた 2.5 ms の範囲には新しい音が混ざらない
- バッファから取り出した PCM に演奏の振幅がある
- MIDI パニックと切断の後には元の定数信号だけが残る
- リセットして再接続した後も 44.1 kHz と 48 kHz で鳴る
- MIDI のゲインを半分にすると、他の音源の信号を維持したまま MIDI のピークだけが半分になる
- XG で指定した効果音だけを無音にし、GS Reset で SC-88、CC32 で SC-55 マップへ切り替え、ホストリセットで設定した SC-88 に戻る

テスト用のオブジェクトと実行ファイルは終了時に削除します。NP2A のソースや実行ファイル、音源はこのリポジトリに含みません。NP2A 側の各ファイルには元のライセンスが適用されます。

## ホストに取り込むときの要点

1. SwiftPM の `NP2Core` ターゲットに `.product(name: "NeiroCore", package: "NeiroKit")` を追加し、`NeiroPort.c` と `NeiroPort.h` をポート層でビルドします。`Check.c` はテスト専用です。
2. ユーザーが選んだ SF2 をオーディオコールバックの外で `neiro_bank_open` に渡します。サンドボックス内ではホストが読み取り用のセキュリティスコープ付きブックマークを管理し、使用中のファイルへのアクセスを維持します。
3. 各ポートにゼロ初期化した `static NeiroPort` を一つ置きます。コアが停止中に `neiro_port_configure(&midi, bank, rate)` を呼びます。出力レートの変更時も同様です。各シンセがバンクを保持するので、全ポートの設定後に `neiro_bank_free(bank)` を呼べます。
4. `np2a_misc.c` の `commng_create` で `COMCREATE_MPU98II` を振り分けます。未設定の場合は既存の未接続ハンドルを返してください。MPU は戻り値をそのまま参照します。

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

### GS・XG の設定と入力ポート

`neiro_port_configure` の直後に、ゲームに合わせた初期モードを指定できます。初代 SC-55 向けなら次の関数を使えます。自動判定のまま使う場合は設定を省略できます。

```c
int use_sc55(NeiroPort *port) {
    return neiro_synth_configure(port->synth, NEIRO_SC55, 0, NULL, 0);
}
```

後期機の SC-55 マップは `NEIRO_SC55_MAP`、XG は `NEIRO_XG` です。曲中のモード変更は引き続き有効です。合成中に設定を変えると発音状態が初期化されます。シンセを作り直した場合は設定を再適用してください。[音色の上書きと選択結果の確認](../../Docs/MIDI.md) も参照してください。

この例の MPU-98II はポート A を使用します。S-MPU で 32 パートを共有する場合は、A と B の受信ごとに `sound_sync()` を呼び、同じシンセに `neiro_synth_write_port(synth, portIndex, byte)` で入力します。A は 0、B は 1 です。ミキサーには 1 回だけ登録します。完全に独立した 2 台の音源が必要な場合は、それぞれの `NeiroPort` で同じ `NeiroBank` を共有できます。S-MPU の本体側への接続はこの検証に含みません。

### MIDI の音量を調整する

SF2 の音量は音色ごとに異なります。重なった音や一部の強い音色は、既定ゲインでも 16 ビットの範囲を超えます。NeiroKit はミックス前の振幅を保つので、ホスト側で FM、PCM などの音量とのバランスを取ってください。たとえば次の処理で MIDI の振幅を既定値の半分にできます。

```c
// エミュレーションスレッドで、再生中の音量変更をゲスト時刻に合わせます。
sound_sync();
neiro_synth_set_gain(midi.synth, 0.25f);
```

ゲインは 0〜16 の線形倍率で、既定値は 0.5 です。MIDI のリセット後にも保持します。`neiro_port_configure` でシンセを作り直したときは、設定値を再適用してください。最後に、ホスト側で全音源の合計を出力形式に合わせて制限します。

### この例の範囲

この例は出力専用です。外部 MIDI 入力、双方向 SysEx、セーブステートへの演奏状態の保存は扱いません。ホストの製品コードに組み込む際は、音源が見つからない場合の表示や復元時の再初期化もホスト側で用意してください。
