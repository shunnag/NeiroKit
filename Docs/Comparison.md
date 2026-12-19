# SF2 の再生をほかのシンセと比べる

macOS 15 以降の開発環境で実行します。NeiroKit と別のシンセに同じ SF2 と打鍵を渡し、48 kHz のステレオ出力を音ごとに比較します。まず、付属のコードが作る正弦波で試せます。

```sh
Scripts/compare-sf2.sh --apple --sine
Scripts/compare-sf2.sh --apple "/path/to/bank.sf2" > notes.csv
Scripts/compare-sf2.sh --peer "/path/to/renderer" --velocity "/path/to/bank.sf2" > velocities.csv
Scripts/compare-sf2.sh --peer "/path/to/renderer" --pan-at 0:0:60:100,128:0:42:100 "/path/to/bank.sf2" > pan.csv
```

- `--apple` は [AVAudioUnitSampler](https://developer.apple.com/documentation/avfaudio/avaudiounitsampler) を使います。[比較用の Swift プログラム](../Benchmarks/AppleSampler.swift)が音色を読み込んでから、オフラインで合成します。システムの音量やバッファ長は変わりません。
- `--peer` には下記の入出力を実装した実行ファイルを指定します。このプログラムに SF2 のパスを渡すため、自分が信頼するローカルのプログラムを選んでください。NeiroKit のライブラリは比較用のプログラムを起動しません。
- [FluidSynth との比較](Live.md#fluidsynth-との比較)には、既存の `Scripts/compare-fluidsynth.sh` を使えます。どの方法でも比較対象のシンセのコードや音源を NeiroKit に組み込む必要はありません。

## 比較の範囲

| 指定 | 1 音源あたりの条件 |
| --- | --- |
| なし | GM 128 音色 × 4 組のキーと強さ、ドラム 47 鍵 |
| `--velocity` | GM 128 音色 × キー 48、60、84 × 強さ 31、62、63、64、65、96 |
| `--pan` | GM 128 音色 × キー 60、強さ 100 × 9 段階の CC10 |
| `--pan-at LIST` | `バンク:プログラム:キー:強さ` の組をコンマで区切った 1〜128 件 × 9 段階の CC10 |

`--sine` で使う音源は小さいため、通常の試験では 3 音、強さとパンの試験ではメロディーの 2 音色だけを使います。バンクとプログラムはゼロから数えます。

[集計コード](../Benchmarks/GMReference.swift)は、テスト用の正弦波 A4、強さ 127 でシンセ間の出力ゲイン差を 1 回だけ測ります。その後、各音の Note On から 800 ms を比較します。`neiro_db` と `reference_db` は補正前の RMS レベルです。`delta_db` は前者から後者を引き、さらに正弦波のゲイン差を引いた値です。パンの試験では、左右のエネルギー合計に占める右側の割合も出力します。

`paired` は NeiroKit が指定の音色を選び、両者で音が出たことを示します。外部シンセが同じ音色やサンプルを選んだかは、各シンセの機能で確認してください。片側だけが無音の条件は別に数えます。Apple の比較プログラムは最初のコントローラー設定が反映されるよう、音色を読み込んだ直後に無音を 64 フレーム処理し、測定から除きます。パンの評価には、まず正弦波と CC10 で左右が変わることを確かめてください。

発音フレームは波形がしきい値を超えた位置です。MIDI 機器から耳に届くまでの時間、Bluetooth の途切れ、GS・XG の音色選択やエフェクトはこの試験からは判定できません。基準と違う音が必ずしも誤りとは限りません。[実機の録音を使う試験](Live.md#soundfont-実機の録音との比較)では機種、測定区間や単位も区別しています。

## 外部レンダラーの入出力

```text
renderer BANK.sf2 TIMELINE.txt OUTPUT.raw
```

1. 第 1 引数の SF2 を使って、48,000 Hz、ステレオ、原則 256 ボイスで準備します。リバーブとコーラスを無効にします。プログラムは測定ごとに新しく起動され、1 回で 1〜128 音を処理します。
2. 第 2 引数のテキストは 1 行 1 イベントです。各行は空白で区切った 10 進整数 `frame status data1 data2` です。先頭からのフレーム位置まで合成してから、同じ位置のイベントを記載順に処理します。ステータスは毎回付いています。Program Change の 4 列目は埋め草の 0 です。
3. 1 音は 76,800 フレームです。冒頭で CC120 と CC121 を送り、バンク、音量、パンなどを設定します。続いて 8 ms で Program Change、16 ms でピッチベンドを中央に戻し、100 ms に Note On、900 ms に Note Off、1,552 ms に CC120 を送ります。メロディーには MIDI チャンネル 1、ドラムには 10 を使います。メロディーの SF2 バンクには CC0 の値を使い、ドラムはバンク 128 として扱います。
4. 最終行 `N 0 0 0` は終了位置です。第 3 引数のファイルに、合計 N フレームのヘッダーなし Float32 PCM をリトルエンディアンで左、右の順に交互に書きます。サイズは N × 8 バイトです。末尾に余韻を足すと比較は失敗します。失敗時は 0 以外の終了コードを返します。
5. スクリプトは終了時に一時ディレクトリを削除します。CSV を保存する場合は標準出力をファイルに送ります。診断は標準エラー出力に送ります。

## Comparing a local renderer

Run the commands above on macOS 15 or later. `--apple` builds an offline Apple sampler. `--peer` accepts a trusted executable path. The runner starts one process per batch, including the initial calibration batch. It passes a bank path, a timeline path and a new raw output path. Use 48 kHz stereo, up to 256 voices with chorus and reverb off.

Each timeline row contains four decimal integers, `frame status data1 data2`. Render up to that absolute frame, then apply messages in file order. Program Change has a zero padding byte. Use CC0 as the melodic bank, bank 128 for channel 10. Each strike occupies 76,800 frames. The final `N 0 0 0` row specifies the total length. Write exactly N pairs of interleaved little-endian Float32 samples, left first, without a header. Return a nonzero exit status on failure.

The CSV measures 800 ms starting at each Note On. The signed level difference subtracts the gain difference for a generated 440 Hz tone at velocity 127. Check preset selection, controller response and silent cases separately. The Apple peer renders and discards 64 silent frames before the first controller messages. Use the generated sine sweep to check that CC10 takes effect. Offline onset frames do not include hardware latency.
