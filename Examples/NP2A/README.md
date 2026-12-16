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
6. ゲスト側では `USEMPU98` とポート・IRQ を設定します。複数の出力が必要な場合、S-MPU の A と B はシンセを分け、バンクだけ共有します。使用しない出力は未接続のままにします。
7. 書き込みと合成はエミュレーションスレッドにそろえます。`sound_sync()` で入力前の時間を確定し、`neiro_synth_mix_i32` で 16 ビット相当の信号を 32 ビットのステレオミックスに加えます。既存のリングバッファ、ミュート、音量制御をそのまま利用できます。
8. リセット時には声を止め、ミキサー停止後に `neiro_port_dispose` で解放します。ミキサーがポートを参照している間は構造体のアドレスを維持します。

この例は出力専用です。外部 MIDI 入力、双方向 SysEx、セーブステートへの演奏状態の保存は扱いません。ホストの製品コードに組み込む際は、音源が見つからない場合の表示や復元時の再初期化もホスト側で用意してください。
