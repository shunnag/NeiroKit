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

## 目的に合わせて比較相手を選ぶ

- **通常の音色や音量**は [FluidSynth](https://www.fluidsynth.org/) と [SpessaSynth Core](https://github.com/spessasus/spessasynth_core) で照合できます。両者に同じ SF2 を読み込み、リバーブとコーラスを切ります。GS や XG では、まずバンクと選択された音色が同じか確認します。単音が一致しても、実機の音色配列や SysEx の互換性までは確認できません。
- **打鍵の強さで音が変わるとき**は [SwiftySynth 0.4.2](https://github.com/jiyimeta/swiftysynth/tree/9886e8e4f70b186dd3ced46ae30e7afde3f160f4) で打鍵時のモジュレーターを切り替えると、原因を絞れます。鍵を押した後に変わるコントローラーには別の比較相手を使います。[RustySynth](https://github.com/sinshu/rustysynth) と SwiftySynth はどちらも [MeltySynth](https://github.com/sinshu/meltysynth) の移植です。[元の C# 版](https://www.nuget.org/packages/MeltySynth/2.4.1) との一致は移植の確認に使い、音量の解釈は別系統のシンセや実機録音でも確認します。
- **音色の強弱や定位**を比べるときは、[Polyphone 2.7.4](https://www.polyphone.io/documentation/manual/annexes/command-line) でも同じ MIDI を書き出せます。正弦波の試験では、既定のパンの変調量が Polyphone では 1000、NeiroKit と FluidSynth では 500 を明示した場合と一致しました。SF2 の内部設定と CC10 の効き方を区別して比べます。
- **ベロシティによるサンプルの選択**は [Csound の `sfplay3`](https://csound.com/manual/opcodes/sfplay3/) でも確認できます。振幅は別引数です。打鍵の強さを変えたときの音量や離鍵後の減衰を照合する場合は、呼び出し側で実装した処理も結果に含まれます。
- **macOS の音量やパン**は正弦波で確かめます。[AUMIDISynth](https://developer.apple.com/documentation/audiotoolbox/kaudiounitsubtype_midisynth-7sqwb) を別途試す場合は、異なる音色へ切り替える前と後のどちらに CC7 と CC10 を送るかで差が出る場合があります。両方のシンセに同じ順序で送り、音量と左右の変化を再確認してください。

`--peer` には、比較相手ごとに次の入出力に合わせた外部プログラムを用意します。測定に使った音源や MIDI ファイルはリポジトリに含めません。

### 同じプリセットが選ばれたか

1. 違う音高の正弦波を基本音とバリエーションに割り当てたテスト用の SF2 を用意します。最初に、同じバンクのプログラム変更だけで両方の音高が出るか確かめます。サンプルのルートキーを変更する方法と、半音単位で移調する方法で結果が変わる場合があります。
2. バンク切り替えにはメロディーの CC0 を使う GS 系と CC32 を使う XG 系があり、シンセの初期設定と曲中のリセットで挙動が変わります。たとえば [FluidSynth のバンク設定](https://www.fluidsynth.org/api/settings_synth.html) を記録し、両方で同じ初期化メッセージを送ります。XGlite は[機種別の収録範囲](MIDI.md#xglite)も確認します。
3. 打鍵した時点の選択結果を [NeiroKit の照会 API](MIDI.md#割り当てと確認) で読み、実際の音高と照合します。順番を入れ替えても同じ結果になるか、基本音への代替、音源の読み込み失敗、無音を分けて記録します。

この確認には各シンセの MIDI 入力を使います。下記の比較コマンドはチャンネルメッセージを扱い、モードを切り替える SysEx は渡しません。

## 外部レンダラーの入出力

```text
renderer BANK.sf2 TIMELINE.txt OUTPUT.raw
```

1. 第 1 引数の SF2 を使って、48,000 Hz、ステレオ、原則 256 ボイスで準備します。リバーブとコーラスを無効にします。プログラムは測定ごとに新しく起動され、1 回で 1〜128 音を処理します。
2. 第 2 引数のテキストは 1 行 1 イベントです。各行は空白で区切った 10 進整数 `frame status data1 data2` です。先頭からのフレーム位置まで合成してから、同じ位置のイベントを記載順に処理します。ステータスは毎回付いています。Program Change の 4 列目は埋め草の 0 です。
3. 1 音は 76,800 フレームです。冒頭で CC120 と CC121 を送り、バンク、音量、パンなどを設定します。続いて 8 ms で Program Change、16 ms でピッチベンドを中央に戻し、100 ms に Note On、900 ms に Note Off、1,552 ms に CC120 を送ります。メロディーには MIDI チャンネル 1、ドラムには 10 を使います。メロディーの SF2 バンクには CC0 の値を使い、ドラムはバンク 128 として扱います。
4. 最終行 `N 0 0 0` は終了位置です。第 3 引数のファイルに、合計 N フレームのヘッダーなし Float32 PCM をリトルエンディアンで左、右の順に交互に書きます。サイズは N × 8 バイトです。末尾に余韻を足すと比較は失敗します。失敗時は 0 以外の終了コードを返します。
5. スクリプトは終了時に一時ディレクトリを削除します。CSV を保存する場合は標準出力をファイルに送ります。診断は標準エラー出力に送ります。

## SpessaSynth Core を使う例

[SpessaSynth Core](https://github.com/spessasus/spessasynth_core) を [別プロセスで動かすプログラム](../Benchmarks/SpessaRenderer.mjs) も試せます。Node.js と npm が必要です。下の例では、比較するときだけ作業用ディレクトリに音源エンジンをインストールします。NeiroKit のビルドや利用に Node.js は不要です。

```sh
peer=$(mktemp -d)
npm install --prefix "$peer" --ignore-scripts --no-fund --no-audit spessasynth_core@4.4.16
cp Benchmarks/SpessaRenderer.mjs "$peer/"
chmod +x "$peer/SpessaRenderer.mjs"
Scripts/compare-sf2.sh --peer "$peer/SpessaRenderer.mjs" --sine
Scripts/compare-sf2.sh --peer "$peer/SpessaRenderer.mjs" --velocity "/path/to/bank.sf2" > velocities.csv
```

テストでは Node.js 26.15.1 を使いました。正弦波で 3 行の `paired` を確認してから、調べたい SF2 を指定します。比較が終わったら、作成した作業用ディレクトリを削除できます。

この例はリバーブとコーラスを切り、1 回に最大 64 フレームずつ処理します。通常は GM で開始し、`--pan-at` でメロディーのバンクに 1〜127 を含むときはバッチ全体で GS のバンク指定を使います。音符の直前に選択中のバンクとプログラムを検査し、代替音色に切り替わっていれば停止します。同じプリセット内のサンプル選択や、実機の GS・XG の音色配置は検証の対象外です。

## Comparing a local renderer

Run the commands above on macOS 15 or later. `--apple` builds an offline Apple sampler. `--peer` accepts a trusted executable path. The runner starts one process per batch, including the initial calibration batch. It passes a bank path, a timeline path and a new raw output path. Use 48 kHz stereo, up to 256 voices with chorus and reverb off.

Each timeline row contains four decimal integers, `frame status data1 data2`. Render up to that absolute frame, then apply messages in file order. Program Change has a zero padding byte. Use CC0 as the melodic bank, bank 128 for channel 10. Each strike occupies 76,800 frames. The final `N 0 0 0` row specifies the total length. Write exactly N pairs of interleaved little-endian Float32 samples, left first, without a header. Return a nonzero exit status on failure.

The CSV measures 800 ms starting at each Note On. The signed level difference subtracts the gain difference for a generated 440 Hz tone at velocity 127. Check preset selection, controller response and silent cases separately. The Apple peer renders and discards 64 silent frames before the first controller messages. Use the generated sine sweep to check that CC10 takes effect. Offline onset frames do not include hardware latency.

For standard SF2 voices, compare the same bank and dry settings in FluidSynth and SpessaSynth Core. Verify the selected bank and program before comparing GS or XG playback. SwiftySynth 0.4.2 lets you isolate note-on modulation. It shares its MeltySynth lineage with RustySynth. For a separate AUMIDISynth experiment, check CC7 and CC10 on both sides of a program change, using the same event order in both renderers. Use a separate executable for each external renderer.

[Polyphone 2.7.4](https://www.polyphone.io/documentation/manual/annexes/command-line) can render the same MIDI file for comparison. In sine tests, its default CC10 response matched an explicit pan amount of 1000. NeiroKit and FluidSynth matched 500. Check internal pan settings separately from controller depth. For velocity splits, [Csound’s `sfplay3`](https://csound.com/manual/opcodes/sfplay3/) selects samples by velocity and takes a separate amplitude argument. Level and release comparisons also depend on the calling orchestra.

For bank-selection tests use the MIDI inputs directly. The dry timeline carries channel messages only. With test tones at distinct pitches, check root keys and coarse tuning before testing the same program across different banks. Match the initial mode and reset messages. Compare the sound against the selected preset, then repeat with the order reversed. Track load failures, fallback presets and silent samples separately. Agreement between a port and [MeltySynth 2.4.1](https://www.nuget.org/packages/MeltySynth/2.4.1) is useful for checking the port. Use a separate implementation or hardware recording as another reference.

### Optional SpessaSynth Core example

The [standalone renderer](../Benchmarks/SpessaRenderer.mjs) uses [SpessaSynth Core](https://github.com/spessasus/spessasynth_core) 4.4.16. The commands above install it in a temporary directory with npm. Only this example needs Node.js. It was tested with Node.js 26.15.1. Check for three `paired` rows with `--sine`, then supply your own SF2. You can delete the temporary directory after the comparison.

The renderer processes up to 64 frames at a time, with reverb and chorus off. It starts in GM, switching to GS bank selection for a batch that includes melodic bank numbers 1–127. It stops if the selected bank or program differs from the request at Note On. Check the samples used within a preset and any device-specific mappings separately.
