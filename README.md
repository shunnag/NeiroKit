# NeiroKit (音色Kit)

[![macOS and iOS](https://github.com/shunnag/NeiroKit/actions/workflows/ci.yml/badge.svg)](https://github.com/shunnag/NeiroKit/actions/workflows/ci.yml)
[![License](https://img.shields.io/badge/license-MIT-blue)](LICENSE)

**macOS 15・iOS 18 以降で MIDI キーボードの演奏と MIDI ファイルの再生ができるフレームワークです。** ユーザーが選んだ SoundFont 2 で音を合成し、AVAudioEngine またはアプリのミキサーに渡せます。

[English guide](Docs/English.md) · [ライブ演奏と測定](Docs/Live.md) · [アプリへの組み込み](Docs/Host.md) · [iOS の SwiftUI 例](Examples/iOS/) · [GM・GM2・GS・XG・XGlite・MT-32 の音色設定](Docs/MIDI.md) · [C API](Sources/NeiroCore/include/NeiroCore.h) · [NP2A 接続例](Examples/NP2A/)

MIDI の解釈、テンポ計算、SF2 の読み込み、波形合成、エフェクト、ライブ入力キューを [Swift で実装](Sources/NeiroEngine/) しています。Core MIDI と音声ノードのコールバック登録には [Objective-C](Sources/NeiroAudio/) を使います。サードパーティーのライブラリへの依存はありません。

| 用途 | 使う API |
| --- | --- |
| 外部 MIDI 入力、画面鍵盤、ライブ演奏 | [`LiveInstrument`](Docs/Live.md) |
| MIDI ファイルの再生、一時停止、音量調整 | [`MIDIPlayer`](#swift-から再生する) |
| アプリのミキサー、MIDI バイト列、オフライン合成 | [`Synthesizer`・`MIDIRenderer`](Docs/Host.md) |

**音源は同梱しません。** 手元の展開済み `.sf2` を選んでください。自動ダウンロードや音源のアップロードは行いません。音源の利用条件は各ファイルに従ってください。

**0.61.0 の変更**　[XG の効果音と打楽器](Docs/MIDI.md#xg)で、SF2 のドラムバンクにある Sound Effects 1・2 と GM2 配列の Sound Effects を識別します。標準キットが持つ指鳴らしやクリックも利用できます。

**0.60.0 の変更**　[XG のドラム](Docs/MIDI.md#xg)で、Rock Kit、Electro Kit、Analog Kit の名前と実際の鍵配置を照合します。GM2 配列のキットしかないときも、低い鍵の打音を探します。

**0.59.0 の変更**　[XG の代替スネアロール](Docs/MIDI.md#xg) を止めた後、音声バッファの長さによって残響が変わる場合がありました。重ねた波形がそれぞれ終わる時点で、エフェクトに送る量を更新します。

**0.58.0 の変更**　[波形の種別が未設定の SF2](Docs/Host.md#波形の種別が未設定の-sf2) も、全サンプルを独立したモノラルと判断できる場合は開けます。元のファイルは変更しません。

**0.57.0 の変更**　[和音を鳴らし始めるとき](Docs/Live.md#和音を鳴らし始めるとき)の CPU 負荷を軽くしました。手元の SF2 で、打鍵直後と次のブロックの処理時間、発音位置、波形の一致を確認できます。

**0.56.0 の変更**　[GM2 で効果音を選ぶ](Docs/MIDI.md#gm2-の音色選択)ときに、同じ SF2 の XG バンクからも探します。例えば、サイレンが XG 用にだけ収録されていれば、その音を使えます。

**0.55.0 の変更**　[音色の準備に必要なメモリ](Docs/Live.md#音色とメモリ)を展開前に調べられます。NeiroPlayer と iOS 例の鍵盤では 1 音色につき最大 128 MiB まで扱えます。

**0.54.0 の変更**　[音量の立ち上がりが異なるレイヤー](Docs/Live.md#レイヤーの立ち上がり)を重ねるとき、後から鳴る層の波形も先に進めます。音が打ち消し合って細くなる場合を改善しました。

<details>
<summary>0.9.0〜0.53.0 の変更</summary>

**0.53.0 の変更**　[GM2 のドラム](Docs/MIDI.md#gm2-のドラム)で、キットごとに音を止める鍵と同時に鳴らさない組を扱います。SFX キットがない場合は個別の効果音も探します。

**0.52.0 の変更**　[XG の効果音](Docs/MIDI.md#xg)で、SF2 のバンク 125 にある「Feed」や「Fireworks」などを自動で選べます。GS の別バンクにある効果音も、対応する番号と音色名を照合して XG や GM2 から使えます。

**0.51.0 の変更**　[GM2 の音色選択](Docs/MIDI.md#gm2-の音色選択)に対応しました。GM2 System On の後は CC32 をバリエーションとして扱い、未収録のときは同じ番号の GM 基本音を探します。NeiroPlayer でも初期モードを選べます。

**0.50.0 の変更**　[手元の曲で 2 つのビルドを交互に測定](Docs/Live.md#手元の曲で-2-つのビルドを比べる)できます。フィルターを通さない音の音量計算とループ端の読み出しを見直しました。Apple Silicon では XG の初期反射を 4 フレームずつ計算できます。

**0.49.0 の変更**　Apple Silicon で、[同じ鍵を音量の異なる複数パートで鳴らす](Docs/Live.md#同じ鍵を複数パートで鳴らす)ときのフィルター計算を減らしました。出力機器を開かずに[伴奏中の打鍵の CPU 時間を測れます](Benchmarks/Latency/README.md#出力機器を使わずに合成時間を測る)。

**0.48.0 の変更**　Apple Silicon で、MIDI イベントの間隔が短いときも[条件の合う 2 音をまとめて合成](Docs/Live.md#短い区間での和音の合成)します。検査用コマンドでは [MIDI を受信してから発音予定時刻までの時間](Benchmarks/Latency/README.md#受信アプリから見た遅延を調べる) も測れます。

**0.47.0 の変更**　Apple Silicon で[同じ鍵を複数パートで鳴らす](Docs/Live.md#同じ鍵を複数パートで鳴らす)とき、条件が合えばフィルター計算を共有します。音量やパンを別々に設定したまま使えます。

**0.46.0 の変更**　Apple Silicon で 2 音をまとめてミックスできるようにしました。手元の SF2 を使い、[伴奏中に弾いた和音の発音時間を内蔵出力で測れます](Docs/Live.md#伴奏中の和音を-mac-の内蔵出力で測る)。

**0.45.0 の変更**　[ブレスやチャンネルプレッシャーを変えながら弾く](Docs/Live.md#ブレスやチャンネルプレッシャーを変えながら弾く)とき、鳴っている VL 音色の更新にかかる CPU 時間を減らしました。手元の SF2 で MIDI 1.0 と 2.0 の入力を比べられます。

**0.44.0 の変更**　[伴奏のペダルや明るさを変えながら弾く](Docs/Live.md#伴奏のペダルや明るさを変えながら弾く)とき、次の音を出すブロックでの計算を減らしました。MIDI 1.0 と 2.0 の入力から合成までを手元の音源で測れます。

**0.43.0 の変更**　XG で [Variation の送り量](Docs/MIDI.md#xg-のエフェクト)を指定する CC94 は、System 接続中だけ受け付けます。GS と XG では CC121 でポルタメントを切った後も、前の移動時間を使えます。

**0.42.0 の変更**　[和音を鳴らしながら音程を変える](Docs/Live.md#和音を鳴らしながらチューニングを変える)とき、同じ時刻に届いた一連の RPN をまとめてボイスに反映します。次の打鍵までの処理時間を MIDI 1.0 と 2.0 で測れるようになりました。

**0.41.0 の変更**　[ピッチベンドの幅](Docs/MIDI.md#ピッチベンドの幅を指定する)を GS と XG では半音単位で受け取ります。GM1 とモード未指定ではこれまでどおりセント単位で調整できます。

**0.40.0 の変更**　Apple Silicon で[複数のパートに同じ音を重ねたとき](Docs/Live.md#同じ鍵を複数パートで鳴らす)、波形の補間計算を減らしました。音量やフィルターは各音で独立して調整できます。

**0.39.0 の変更**　[GS・XG の音程を Hz 単位でずらす設定](Docs/MIDI.md#gs-と-xg-の音程を-hz-単位でずらす)で、旋律を移調しても指定した周波数差を保つようにしました。2 つの音を 1 Hz ずらして重ねると、1 オクターブ上げても毎秒 1 回のうなりになります。

**0.38.0 の変更**　NeiroPlayer で曲の途中に出力先が変わると、一時停止して再生位置を保ちます。出力先を確認してからスペースキーで再開できます。[アプリでの使い方と制約](#出力先が変わったときに曲の途中から再開する)

**0.37.0 の変更**　Apple Silicon でビブラートをかけた和音を弾くとき、事前展開した音色の 2 ボイスを並行して処理できるようにしました。[ホイールを動かしながら CPU 負荷を比較する方法](Docs/Live.md#ビブラートをかけた和音の負荷を測る)を追加しました。

**0.36.0 の変更**　XG の [SG パートの旋律](Docs/MIDI.md#sg-パートの旋律)に手元の SF2 を割り当てると、音が重なる箇所でも単音で演奏します。ボードを割り当てるパートも MIDI で指定できます。歌詞の発音には対応していません。

**0.35.0 の変更**　Apple Silicon で音を重ねたときの補間とフィルターの計算を減らしました。音声バッファの長さを保ったまま、[手元の SF2 で CPU 負荷を比較](Docs/Live.md#短いバッファで同時発音の負荷を測る)できます。

**0.34.0 の変更**　[合成中に届く入力を処理する](Docs/Live.md#合成中に届く入力を処理する)設定を Swift と C に追加しました。楽器の音を合成している途中で鍵を弾いたとき、同じバッファの残りの部分から鳴らせます。既定の動作は変わりません。

**0.33.0 の変更**　[アプリから和音をまとめて送る](Docs/Live.md#アプリから和音をまとめて送る) API を Swift と C に追加しました。画面鍵盤ではサンプルがある音域を探しやすくし、iOS で指が入れ替わったときの不要な弾き直しを防ぎます。

**0.32.0 の変更**　MIDI 1.0 と MIDI 2.0 の[同じパケットの和音](Docs/Live.md#同じパケットの和音をそろえる)をまとめて音声処理に渡します。受信と合成が重なったときに一部だけが次のブロックへ回るのを防ぎます。

**0.31.0 の変更**　XG の VL 音色で、[音域ごとに音量と明るさを変える](Docs/MIDI.md#vl-の音量と明るさを音域で変える)指定を受け取ります。VL70-m 形式の下向きのベンド幅とフィルターのエンベロープの深さにも対応しました。

**0.30.0 の変更**　同時発音数が上限に達した後、[和音を追加するとき](Docs/Live.md#上限で和音を追加したとき) の処理を軽くしました。どの音を残すかの規則とオーディオバッファの長さは従来どおりです。

**0.29.0 の変更**　GS の [Gate Reverb](Docs/Live.md#gate-reverb-を単音と和音で測る) で、連続するフレームの反射音をまとめて計算します。単音と和音で処理時間と波形を比較できるようになりました。

**0.28.0 の変更**　XG と XGlite の電子ドラムで GS 配列の音源を使うとき、[スクラッチの鍵（78・79 番）](Docs/MIDI.md#電子ドラムのスクラッチ)でクイーカが鳴る問題を修正しました。XG では高低のスクラッチを交互に鳴らすと、前の音が止まります。アプリから[受信中の SysEx を中断せずに鍵を鳴らす](Docs/Host.md#受信中のデータを保ったまま鍵を鳴らす)こともできます。macOS の鍵盤画面では、短いバッファを選んでから[出力機器を外すと演奏を再開できない問題](Docs/Live.md#演奏中に出力機器を外したとき)を修正しました。

**0.27.0 の変更**　Apple Silicon で、音を途中で止めた後も発音中のボイスを 2 つずつ処理できる場面を増やしました。ビブラートとトレモロを併用した音色や、[波形の先頭とループ端の補間](Docs/Live.md#ループ端とサンプルの前後を測る)の負荷も抑えます。アプリ側の変更は不要です。

**0.26.0 の変更**　アプリが受信した [MIDI 2.0 の演奏](Docs/Live.md#midi-20-の入力を変換する)を、パケットの時刻を保って MIDI 1.0 の分解能で再生できます。従来の入力 API も引き続き使えます。

**0.25.0 の変更**　複数のパートで同時にパンやピッチベンドを動かすときや、ペダルを操作するときの処理を軽くしました。ハイハットなどの排他処理と、VL の和音を制限するときも、該当するパートの音だけを調べます。手元の SF2 で[操作しながら打鍵したときの負荷](Docs/Live.md#パート数と連続操作の負荷を比べる)を比較できます。

**0.24.0 の変更**　XG で[ブレスに応じて VL 音色に強弱を付ける](Docs/MIDI.md#ブレスで-vl-音色の強弱を付ける)設定を追加しました。ウインドコントローラーや CC2 を使う曲向けで、初期設定はオフです。[ブレス操作の負荷](Docs/Live.md#ブレス操作の負荷を比べる)も測定できます。

**0.23.0 の変更**　[ハイハットとピアノ](Docs/Live.md#ハイハットとピアノの負荷を比べる)のように、少数の音を鳴らすときのボイスの探索を短縮しました。XG の [VL 音色の調律とピッチの変化](Docs/MIDI.md#vl-の音律と発音時の音程)を再生に反映します。エフェクトの送り先が AD1 や AD2 に移ったとき、直前の MIDI パートにかかり続ける問題も直しました。

**0.22.0 の変更**　XG 曲で指定された [VL のパート割り当て](Docs/MIDI.md#vl-のパート割り当て) を受け取り、モノ演奏では新しい鍵を離すと押さえたままの鍵に戻ります。ペダルを踏んだままモノとポリを切り替えたときの消音も機種別に調整しました。VL の音作りには SF2 を使います。

**0.21.0 の変更**　GS 曲が送る[ユーザー音色、ドラムセット、挿入エフェクト](Docs/MIDI.md#gs-のユーザー音色とエフェクト)の個別設定を再生に反映します。SF2 の[コントローラーと音量の揺れ](Docs/Host.md#sf2-の連続コントローラーとプレッシャー)、離鍵後の変調、大容量音源でのサンプル位置の計算も修正しました。

**0.20.0 の変更**　手持ちの別の SF2 から[使いたい音色だけを追加](#複数の-sf2-を組み合わせる)できます。旋律の[鍵域を広げる設定](Docs/MIDI.md#旋律の鍵域を広げる)と [XG の SG パートに音色を割り当てる方法](Docs/MIDI.md#sg-パートの旋律)を追加し、一部の GS と XG の打楽器の選択を修正しました。

**0.19.0 の変更**　XG で [VL の音量・音色の制御と MU100 の設定](Docs/MIDI.md#vl-音色の選択)を受け取れます。SF2 に VL 音色がない場合に、[GM 音色で代用](Docs/MIDI.md#gm-音色で代用する)するかを選べます。既定ではオフです。 [Active Sensing](Docs/Live.md#入力の切断と-active-sensing) に対応した機器との通信が途絶えたときに、対象ポートの発音を止めます。

**0.18.0 の変更**　[マスター音量と調律](Docs/MIDI.md#マスター音量と調律)を機種ごとに処理し、音量をゼロまで下げる演奏で小さな音が残る問題を修正しました。GS の連打とポルタメント、XG のレガート、XG・XGlite のドラムの一部で鳴る音が変わります。

**0.17.0 の変更**　Apple シリコンでは、条件の合う2音のフィルターを同時に計算します。離鍵時は指定した鍵のボイスを直接探します。大音量の後に出力リミッターが通常の音量に戻ると、処理の軽い経路に復帰します。いずれも先読みや出力バッファを増やしません。手元の音源で[離鍵時の処理時間](Docs/Live.md#鍵を離したとき)を測れます。 [SF2 の比較ツール](Docs/Comparison.md)に macOS のサンプラーと外部のシンセを使えます。

**0.16.0 の変更**　XG のコーラスなどで遅延音を読み出す負荷を減らしました。手元の曲で [合成時間と CPU 負荷](Docs/Live.md#曲を使って処理時間を測る) を測れます。Swift パッケージで使う場合の [エフェクト別の比較](Docs/Live.md#xg-のコーラスを種類ごとに測る) も追加しました。

**0.15.0 の変更**　[SF2 2.01 のベロシティと明示的なパン指定](Docs/Host.md#sf2-のベロシティとパン)を修正しました。音源によって音の明るさや左右のバランスが変わります。演奏中は音色ごとの変調設定に応じて[パンやエフェクトの送りの計算](Docs/Live.md#パンとエフェクトの送りを動かす)を減らします。[実機の録音との比較](Docs/Live.md#soundfont-実機の録音との比較)と、FluidSynth との比較にベロシティや左右の音量を測るツールを追加しました。

**0.14.0 の変更**　[リセットと同時に打鍵したとき](Docs/Live.md#リセットと同時に打鍵したとき)の処理を高速化しました。GS では[リバーブのプリディレイ、入力フィルターとエフェクト間の送り](Docs/MIDI.md#gs-のリバーブとコーラスとディレイ)を追加しました。ドラムの排他グループは音源マップとキットで切り替わります。GS のコーラスやディレイの初期値、同時に鳴る打楽器の組み合わせが変わる場合があります。

**0.13.0 の変更**　[GS のコントローラー](Docs/MIDI.md#gs-のパートごとのコントローラー)、[XG のピッチエンベロープ](Docs/MIDI.md#xg-のピッチエンベロープ)、パートとドラムの EQ、VL 音色のベンドとフィルターを追加しました。XG と初代 SC-55 は[同時発音数の予約](Docs/MIDI.md#同時発音数と予約)を使えます。和音を重ねたときに残る音やミックス後のピークが変わる場合があります。検証には `neiro verify-live --polyphony` と[発音数の上限での打鍵試験](Docs/Live.md#発音数の上限に達したとき)を使えます。

**0.12.0 の変更**　[打鍵直後の処理](Docs/Live.md#打鍵時の処理時間を測る)を高速化しました。発音開始フレームとデバイスのバッファ設定は従来通りです。[XG のドラムと効果音](Docs/MIDI.md#xg)は、一部の GS 配列の SF2 でも対応するキーで鳴らせます。短い打音の余韻やロールの長さ、ミックス後のピークが変わる場合があります。[ノートごとの割り当て](Docs/MIDI.md#ノートごとの確認)を調べる API と、[曲に必要な音色を事前展開する API](Docs/Live.md#音色とメモリ)を追加しました。

**0.11.0 の変更**　[SC-88Pro の挿入エフェクト64種類](Docs/MIDI.md#gs-の挿入エフェクト) と [GS の CPU 測定](Docs/Live.md#gs-でエフェクト別に測る) を追加しました。GS・XG でピッチを変えたときの音程と、和音に音を重ねたときの発音タイミングを改善しました。XG・XGlite の一部の効果音は、対応する音色を収録した GS 音源でも鳴らせます。[SF2 の変調エンベロープ](Docs/Host.md#sf2-の変調エンベロープ) の変更により、音色によっては立ち上がりが変わります。

**0.10.0 の変更**　[XG の挿入 2 系統、Variation、リバーブ、コーラス](Docs/MIDI.md#xg-のエフェクト) と、演奏中のコントローラー割り当てを追加しました。指定された効果が有効になるため、以前と音量や響きが変わる曲があります。SF2 の短いループの補間も高速化しました。[XG の CPU 測定](Docs/Live.md#xg-でエフェクト別に測る) で使用中の音源を比較できます。

**0.9.0 で追加した機能**　[時刻付き SysEx と Core MIDI SysEx7](Docs/Live.md)、[XGlite・VL-XG 音色選択、GS と XG の EQ、GS Gate Reverb、XG の一括転送](Docs/MIDI.md) に対応しました。GM の音色収録状況は `neiro check-gm`、ファイル再生とライブ合成の一致は `neiro verify-live` で確認できます。

</details>

**更新時の注意**　0.8.0 以降の最低対応 OS は macOS 15 と iOS 18 です。0.61.0 でも従来の保存状態を読み込めます。GM2 で保存した状態の復元には 0.51.0 以降が必要です。SG のボード割り当てを保存した場合は、復元に 0.36.0 以降が必要です。VL の音域別の音量や明るさを変更した保存状態の復元には 0.31.0 以降が必要です。VL 独自の調律やピッチエンベロープ、AD1・AD2 へのエフェクトの割り当てを含む保存状態の復元には 0.23.0 以降が必要です。ほかの設定ごとの対応版は[保存形式と互換性](Docs/Host.md#保存形式と互換性)を参照してください。

0.8 以前から更新し、公開 enum を `switch` で列挙するアプリでは新しいプロファイルと音色区分を追加してください。C のホストでは SwiftPM の `NeiroCore` プロダクトか XCFramework をリンクしてください。ライブ演奏には最適化を有効にした Release ビルドを使います。

**0.6 系以前から更新する場合**　Sound Blaster の実機録音に合わせ、SF2 に記録された初期減衰を 50 あたり 2 dB に統一しました。ベロシティや音量操作のカーブは従来通りです。[測定結果とミックス時の注意](Docs/Host.md#sf2-の初期減衰)

## iPhone・iPad で試す

Xcode の iOS アプリに下記の `NeiroKit` プロダクトを追加し、[SoundFontPlayerView.swift](Examples/iOS/SoundFontPlayerView.swift) をターゲットに入れます。`WindowGroup { SoundFontPlayerView() }` で「ファイル」から音源と曲を選んで再生できます。[ライブ演奏の追加手順](Examples/iOS/#ライブ演奏を追加する) に従うと、マルチタッチ鍵盤や外部 MIDI 入力も使えます。

## Mac で試す

macOS 15 以降と Swift 6.2 以降を使用します。アプリと XCFramework のビルドには Xcode が必要です。

```sh
git clone https://github.com/shunnag/NeiroKit.git
cd NeiroKit
Scripts/build-player.sh
open .build/NeiroPlayer.app
```

1. **SoundFont を追加**（⇧⌘O）で 1 個以上の `.sf2` を選択します。`.7z` や `.zip` は先に展開してください。
2. サイドバーで音源を選びます。名前、バンク番号、プログラム番号で音色を検索し、ダブルクリックで試聴できます。
   音色を選んで **演奏** を押すと、画面鍵盤、Mac のキーボード、Core MIDI からその音色で演奏できます。
3. ほかの音源の音色を使う場合は **音色の組み合わせ** を開き、追加元と音色を選びます。「適用」で反映し、チェックを外すと元に戻せます。追加元が見つからないときは元の音源だけを使い、組み合わせを選び直せます。
4. **MIDI 音色設定**（スライダーのボタン）で初期モードを選べます。初代 SC-55 向けの曲は「SC-55（初代）」、初期化メッセージのない XG 曲は「XG」、MT-32 向けの曲は「MT-32・CM-32L」を試してください。XGlite では音色リストを「339音色」または「458音色」から選びます。「追加」で特定の音色を試聴して差し替えられます。
5. **MIDI を開く**（⌘O）で `.mid` または `.midi` を選び、スペースキーで再生・一時停止します。曲中の音色は MIDI のプログラムチェンジに従います。

アプリはブックマーク、選択中の音源 ID、音色の組み合わせ、音源別の MIDI 設定を Mac に保存します。音源の切り替え時は再生を停止します。一覧から外すとその音源の設定が消え、元ファイルは残ります。音源を差し替えるときは、必要な設定を JSON に書き出し、再生を止めて一覧から外してください。

### コマンドライン

```sh
swift run -c release neiro inspect "/path/to/bank.sf2"
swift run -c release neiro check-gm "/path/to/bank.sf2"
swift run -c release neiro probe   "/path/to/bank.sf2"
swift run -c release neiro resolve "/path/to/bank.sf2" 0 64 33 --profile xg
swift run -c release neiro resolve "/path/to/bank.sf2" 0 0 68 --profile mt32
swift run -c release neiro verify-live "/path/to/bank.sf2" "/path/to/song.mid" --profile xg --measure 64
swift run -c release neiro play    "/path/to/bank.sf2" "/path/to/song.mid"
swift run -c release neiro render  "/path/to/bank.sf2" "/path/to/song.mid" "/path/to/new.wav"
swift run -c release neiro make-test-bank "/path/to/new.sf2"
swift run -c release neiro make-test-bank "/path/to/other.sf2" --name "Bank B"
```

`inspect` は音色一覧を表示します。`check-gm` は [GM1 の基本音色と打楽器の収録範囲](Docs/Host.md#gm-の収録範囲を調べる) と、未収録の番号を表示します。`probe` は既定の楽器で短い和音を合成し、スピーカーを使わずピークと実効値を表示します。`render` は 48 kHz、16 ビットのステレオ WAV を作成し、既存のファイルは上書きしません。

`resolve` は CC0、CC32、PC の順に 0〜127 を受け取り、実際の SF2 の番号と選択理由を表示します。[`verify-live`](Docs/Live.md#実曲でライブ入力を検査する) は曲末までファイル再生と時刻付きライブ入力を比較します。上の例では、照合後に [64 フレームごとの処理時間](Docs/Live.md#曲を使って処理時間を測る) も測ります。`probe`、`resolve`、`verify-live`、`play`、`render` には `--profile` と `--map` を指定できます。`verify-live`、`play`、`render` で `--polyphony 64` のように指定すると、[同時発音数の上限](Docs/MIDI.md#同時発音数と予約)を 1〜1,024 に設定できます。既定は 256 です。[音色マップと欠番処理](Docs/MIDI.md) と [JSON 設定例](Examples/Mappings/Custom.json) を参照してください。

## プロジェクトに追加する

### Swift Package Manager

Swift 6.2 以降を使い、`Package.swift` の `dependencies` にパッケージを追加します。ライブラリ製品は macOS・iOS 共通です。`NeiroPlayer` と CLI の `neiro` は Mac 用です。

```swift
.package(url: "https://github.com/shunnag/NeiroKit.git", from: "0.61.0")
```

ホストのターゲットに必要なプロダクトを指定します。

| プロダクト | 用途 |
| --- | --- |
| `.product(name: "NeiroKit", package: "NeiroKit")` | Swift からのライブ演奏、ファイル再生、音源管理、PCM 合成 |
| `.product(name: "NeiroCore", package: "NeiroKit")` | C／C++ からの時刻付き MIDI 入力、逐次合成、ミキサーへの加算 |
| `.product(name: "NeiroTestSupport", package: "NeiroKit")` | テスト専用の正弦波 SF2 生成 |

外部ファイルを使う場合の読み込み方式、エラーの分類、無音での時間送り、ミキサーの基準レベル、テスト音源の生成方法は [アプリへの組み込み](Docs/Host.md) にまとめています。

### Xcode 用 XCFramework

```sh
Scripts/build-xcframework.sh
```

生成された `.build/NeiroKit.xcframework` を Xcode のターゲットに追加し、アプリ側で **Embed & Sign** を選びます。macOS（arm64・x86_64）、iOS 実機（arm64）、iOS Simulator（arm64・x86_64）の 3 種類を含みます。Swift は `import NeiroKit`、C は `#include <NeiroKit/NeiroCore.h>` で使えます。SwiftPM 版と XCFramework 版は同じターゲットに重複してリンクしないでください。

SwiftPM の `NeiroKit` と `NeiroCore`、および各 XCFramework スライスに [プライバシーマニフェスト](Docs/Host.md#プライバシーマニフェスト) が含まれます。

## キーボードで演奏する

出力レートが確定したら、読み込み用のスレッドで楽器を作ります。音色の波形を事前に展開するため、入力のたびに音源を読み込む必要はありません。

```swift
import AVFAudio
import NeiroKit

func piano(_ bank: SoundFont, rate: Double) throws -> LiveInstrument {
    try LiveInstrument(soundFont: bank, preset: .init(bank: 0, program: 0),
                       sampleRate: rate, trimDefaultDelay: true)
}
```

`live.makeSourceNode(limiting: true)` を `live.audioFormat` で AVAudioEngine につなぎます。押鍵時は `live.send(0x90, 60, 106)`、離鍵時は `live.send(0x80, 60)` で中央のドを演奏できます。時刻付きの入力、外部機器の接続、C からの利用、バッファの選び方は [ライブ演奏ガイド](Docs/Live.md) を参照してください。

## Swift から再生する

```swift
import Foundation
import NeiroKit

@MainActor
func play(songURL: URL, bankURL: URL) async throws {
    let bank = try SoundFont(url: bankURL)
    let song = try MIDIFile(contentsOf: songURL)
    let player = MIDIPlayer()
    let settings = MIDIConfiguration(profile: .automatic)
    try await player.play(song, soundFont: bank, configuration: settings)
}
```

`play` は曲の終了または停止まで待ちます。音量調整、一時停止、再開、停止には同じ `MIDIPlayer` を保持して `volume`、`pause()`、`resume()`、`stop()` を使います。`state`、`currentTime`、`duration` を SwiftUI から監視できます。大きなファイルの解析は UI スレッドの外で行うと、読み込み中も操作できます。

ファイル再生では、音の合成と次のバッファの補充を画面更新とは別に行います。途中はプレーヤーが[バッファを処理した時点](https://developer.apple.com/documentation/avfaudio/avaudioplayernodecompletioncallbacktype/datarendered)で補充するため、Bluetooth などで機器の出力に時間がかかっても次の補充を待たせません。曲末のみ[機器での再生完了](https://developer.apple.com/documentation/avfaudio/avaudioplayernodecompletioncallbacktype/dataplayedback)を待ちます。`currentTime` は出力経路の遅延を考慮した表示用の概算です。鍵盤入力は引き続き `LiveInstrument` を使います。

### 出力先が変わったときに曲の途中から再開する

NeiroPlayer で曲を再生中にヘッドホンを外したときは、出力先を確認してから再生ボタンかスペースキーで再開してください。音色の試聴とライブ演奏にはこの機能を使いません。

アプリで使うには、ビューなどで保持している `MIDIPlayer` に、再生を始める前に次の設定を加えます。

```swift
player.pausesOnOutputChange = true
try await player.play(song, soundFont: bank)
```

- 出力の変更で一時停止すると `state == .paused` かつ `isWaitingForOutput == true` になります。`play` はそのまま待機します。ユーザーが再生を選んだら同じプレーヤーの `resume()` を呼んでください。`stop()`、タスクのキャンセル、別の曲の再生で待機を終了できます。
- [オーディオエンジンの構成変更](https://developer.apple.com/documentation/foundation/nsnotification/name-swift.struct/avaudioengineconfigurationchange)に加え、Mac では既定の出力機器の変更、iOS では[出力機器の取り外し](https://developer.apple.com/documentation/avfaudio/responding-to-audio-route-changes)を監視します。通知が届く前の音を止めることはできません。iOS の割り込みやメディアサービスの停止では再生を終了します。
- 合成済みの音声と楽器・ペダル・エフェクトの状態を保持します。再開位置には、最後に処理を確認したサンプルと機器が報告した遅延を使います。機器の遅延に対して最大2秒分、予約と再生時刻の確認のために合わせて最大約0.43秒分の音声を保持します。実際に聞こえた位置とのずれにより、短い区間が重なることがあります。
- 初期値は `false` です。従来どおり、再生中のエンジンが出力変更で停止すると `play` がエラーを返します。音声の経路や機器のバッファサイズは変更しません。

### 複数の SF2 を組み合わせる

別の音源のピアノだけを使う例です。バンクとプログラムは 0 から数えます。指定した番号が元の音源になければ追加し、同じ番号なら置き換えます。どちらのファイルも書き換えません。

```swift
import NeiroKit

func alternatePiano(base: SoundFont, other: SoundFont) throws -> SoundFont {
    let piano = SoundFontAddress(bank: 0, program: 0)
    return try base.importing([piano], from: other)
}
```

NeiroPlayer の「音色の組み合わせ」で追加元を選んでから「番号で選択」を押すと、`0:0,0:4` のように複数の音色をまとめて選べます。Swift では `try SoundFontAddress.parseList("0:0,0:4")` で同じ指定を読み取れます。

**同じ番号の 2 音色を両方使う**には、`追加元=適用先` と書きます。たとえば追加元の大正琴がピアノと同じ `0:0` にあるときは、`0:0=8:107,0:0=96:107` と入力します。元のピアノを残して 2 か所に同じ大正琴を割り当てられます。「選択分のみ」で適用先を確認し、不要な行のチェックを外してください。[Swift と C での使い方](Docs/Host.md#別の番号に追加する)もあります。

**一部の鍵だけを差し替える**には、「番号で選択」で `0:0=128:0` のように指定し、「鍵を指定」を選びます。追加元の 48 番がキック、50 番がスネアなら `48=36,50=38` と入力すると、元のキットのほかの鍵を残して 2 音だけ移せます。適用先のドラムが空き番号なら、元の標準キットを先に複製するオプションで他の鍵も残せます。旋律用の音色なら「収録範囲のみ」で、追加元にない音域や強弱を元の音色で補えます。[Swift と C の例と注意点](Docs/Host.md#一部の鍵だけを差し替える)を参照してください。

準備は読み込み用のスレッドで行います。戻り値を `Synthesizer` や `MIDIPlayer` に渡せます。ライブ演奏では組み合わせた後に必要な音色を [事前に展開](Docs/Host.md#複数の音源から音色を選ぶ)してください。特定の機種や MIDI の指定に対してだけ音色を変更したい場合は、組み合わせた後に [MIDI の割り当て](Docs/MIDI.md#割り当てと確認)を指定します。

```sh
swift run -c release neiro verify-live base.sf2 song.mid --import other.sf2 0:0,0:4
swift run -c release neiro resolve base.sf2 121 1 107 --profile gm2 --import koto.sf2 0:0=8:107,0:0=96:107
```

CLI では `--overlay` で収録範囲を、`--overlay-keys` で指定した鍵を差し替えます。`--import` を含め、左から順に適用します。

```sh
swift run -c release neiro verify-live base.sf2 song.mid --overlay bass.sf2 0:0=0:38
swift run -c release neiro check-gm base.sf2 --overlay-keys kit.sf2 0:0=128:0 48=36,50=38
```

`--import` は繰り返し指定でき、同じ番号は後の指定を優先します。必要な音色が追加元にない場合はエラーになります。メモリ使用量を抑えるには、同じ音源の音色をカンマ区切りでまとめます。

### 追加した音源を次回も開く

`SoundFontReference` は `Codable` に対応し、複数の参照をアプリのローカル設定に保存できます。iOS はファイル選択画面から受け取った URL をそのまま渡します。サンドボックス付きの Mac アプリでは読み取り専用の参照を作成します。

```swift
#if os(macOS)
var entry = try SoundFontReference(url: selectedURL, securityScoped: true)
#else
var entry = try SoundFontReference(url: selectedURL)
#endif
let bank = try entry.open()
let saved = try JSONEncoder().encode(entry)
```

`open()` は古くなったブックマークを更新するので、更新後の値を保存してください。Mac では [Apple のファイルアクセス設定](https://developer.apple.com/documentation/security/accessing-files-from-the-macos-app-sandbox) を確認してください。サンドボックスを使わない場合は `securityScoped` を省略できます。実装例は [NeiroPlayer の音源管理](Sources/NeiroPlayer/Library.swift) にあります。

### MIDI バイト列を合成する

```swift
let synth = try Synthesizer(soundFont: bank, sampleRate: 48_000)
synth.send([0xC0, 0])           // 1 チャンネル目の音色
synth.send([0x90, 60, 100])     // C4 を発音
let pcm = synth.render(frames: 24_000)
synth.send([0x80, 60, 0])       // 離鍵
let tail = synth.render(frames: 48_000)
```

配列で受け取る PCM は左右交互の Float32 です。入力元が既存のメモリを持っている場合は `send(_:port:)` に `UnsafeBufferPointer<UInt8>` を渡せます。呼び出し中にバイト列を処理します。`MIDIRenderer` は MIDI ファイル中のイベントをサンプル位置に合わせて合成します。`writeWave(to:)` で曲全体を書き出せます。末尾の余韻を含む WAV のサイズは `44 + 4 * renderer.totalFrames` バイトです。48 kHz では 1 分あたり約 11 MiB です。保存先に同名のファイルがある場合は、合成を始める前にエラーを返します。

### 演奏設定を保存する

```swift
let state = try synth.snapshot()
// 後から同じシンセや別のシンセに読み込めます。
try synth.restore(state)
```

音色、コントローラー、エフェクトの設定や受信途中のメッセージを保存できます。発音中のノートと残響は復元時に消えます。シーケンサーの再生位置はアプリ側で保存します。[C の使用例と保存形式](Docs/Host.md#演奏設定の保存と復元) も参照してください。

### 自分のアプリのミキサーに渡す

`AVAudioPCMBuffer` を使う場合、サンプルレートが一致するステレオ Float32 のバッファを用意します。左右別・左右交互のどちらの配置でも使えます。

```swift
import AVFAudio
import NeiroKit

func nextBlock(_ renderer: MIDIRenderer, into buffer: AVAudioPCMBuffer) throws -> Bool {
    try renderer.render(into: buffer) > 0
}
```

1 回で最大 `frameCapacity` フレームを合成し、実際の長さを `frameLength` に設定します。曲の最後のブロックは短くなることがあります。上の関数が `false` を返したら終了です。再生中のバッファは使い終わってから再利用してください。

| 操作 | Swift | C |
| --- | --- | --- |
| 左右交互に出力 | `render(into:)` | `neiro_synth_render` |
| 左右を別々に出力 | `render(left:right:)` | `neiro_synth_render_planar` |
| 左右交互の信号に加算 | `mix(into:)` | `neiro_synth_mix_f32` |
| 左右別の信号に加算 | `mix(left:right:)` | `neiro_synth_mix_planar` |

加算は `Synthesizer` で行います。`AVAudioPCMBuffer` への加算では、既存の `frameLength` だけが対象です。生の Float32 出力は ±1 を超える場合があるので、最終出力の音量はアプリ側で調整してください。

## C から使う

SwiftPM の `NeiroCore` に依存する C ターゲットでは `#include <NeiroCore.h>` を使います。1 バイトずつの入力に対応し、ランニングステータスやシステムリアルタイムの挿入も処理します。

```c
#include <NeiroCore.h>

NeiroSynth *open_midi(const char *path, unsigned rate, NeiroErrorInfo *info) {
    NeiroBank *bank = neiro_bank_open_ex(path, NEIRO_BANK_MAPPED, info);
    if (!bank) return NULL;
    NeiroSynth *synth = neiro_synth_create_ex(bank, rate, 256, info);
    neiro_bank_free(bank);
    return synth;
}

void write_midi(NeiroSynth *synth, uint8_t byte) {
    neiro_synth_write(synth, byte);
}

void mix_audio(NeiroSynth *synth, int32_t *stereo, size_t frames) {
    neiro_synth_mix_i32(synth, stereo, frames);
}
```

音源を開けなかった場合は `info->code` から表示文を選べます。マップ中のファイルは変更しないでください。すでに開いたファイル記述子を渡す場合は [組み込みガイド](Docs/Host.md) の `neiro_bank_open_fd` を使えます。

MIDI 入力の時刻までの音声を合成してから、その入力をシンセに渡します。終了時に `neiro_synth_free` で解放します。上の例は 16 ビット PCM を基準にした 32 ビット整数のミキサー向けです。[NP2A 接続例と検証手順](Examples/NP2A/) では MPU-98II と既存のミキサーを使った実装を確認できます。

## 対応範囲

| 項目 | 実装内容 |
| --- | --- |
| MIDI ファイル | SMF 形式 0・1、複数トラック、MIDI Port（FF 21）、テンポ変更、PPQ・SMPTE、SysEx の継続 |
| MIDI ストリーム | A／B 各 16 チャンネル、32 パート、ピッチベンド、RPN・NRPN、ペダル、ポルタメント、アフタータッチ |
| ライブ演奏 | Core MIDI の MIDI 1.0 と SysEx7、MIDI 2.0 の演奏データの変換、時刻付きイベント、複数入力、AVAudioSourceNode、手動レンダー、全消音 |
| MT-32・CM-32L・CM-64 の LA 部 | 専用バンクと GM 代替音色、リズムと効果音、受信チャンネル、12 半音のベンド幅、音量とリバーブ。転送音色は無視します。[対応範囲](Docs/MIDI.md#mt-32cm-32lcm-64) |
| GM2 | [初期化、音色の選択と GM 基本音への代替](Docs/MIDI.md#gm2-の音色選択)、[チャンネルごとのドラムキットと鍵の対応](Docs/MIDI.md#gm2-のドラム) |
| GM・GS・XG・XGlite | モード変更、SC-55・SC-88・SC-88Pro・XG の音色選択、効果音、ドラムの共有とキー別編集、主要なマスター／パート設定、SF2 ごとの上書き |
| SoundFont | 非圧縮 SF2 の 16／24 ビット PCM、プリセットと楽器のゾーン、ループ、エンベロープ、LFO、フィルター、主要なモジュレーター、排他クラス |
| 合成 | 32 タップの帯域制限付き補間、コーラス、リバーブ、GS ディレイ、SC-88Pro の挿入 1 系統、XG の挿入 2 系統と Variation。既定はライブ 64 ボイス、通常のシンセ 256 ボイス、最大 1,024 ボイス。重なったサンプルは別々に数えます |
| 出力 | AVAudioEngine、AVAudioPCMBuffer、Float32 ステレオ（左右別・左右交互）、Int32 ミキサー、PCM WAV |

SF3、DLS、圧縮アーカイブの直接再生、SMF 形式 2 には未対応です。ライブ入力は [SysEx7](Docs/Live.md#ライブ演奏で-sysex-を送る) に対応し、固定音色モードでは無視します。MIDI 2.0 のノート単位のピッチベンドや SysEx8 は未対応です。音色は選択した SF2 に依存します。GS／XG の一部のパラメーターやエフェクトは未対応です。機種別の対応範囲は [MIDI 設定](Docs/MIDI.md) で確認できます。

`SoundFont` は複数のシンセで共有できます。`Synthesizer` と `MIDIRenderer` はそれぞれ 1 本の直列実行経路で、音声デバイスのコールバック外で操作してください。`LiveInstrument` には複数の送信元から入力でき、出力側は 1 系統でレンダーします。既定のメモリマップでは使用中の SF2 を変更しないでください。生の PCM は ±1 を超えることがあります。プレーヤーと WAV 出力にはステレオリミッターがあります。

## テスト

[FluidSynth との音量・パン比較](Docs/Live.md#fluidsynth-との比較)は、別途用意した FluidSynth を使います。通常のテストとライブラリの利用には不要です。

```sh
swift test
swift test -c release
Scripts/check-realtime.sh
Scripts/benchmark.sh
Scripts/benchmark.sh --live-cpu --frames 64 --seconds 8
Scripts/test-ios.sh --build-only
Scripts/test-ios.sh --simulator
```

通常のテストと GitHub Actions は波形と MIDI を生成して使います。ベンチマークは既定でデバイスを開きません。[ライブ演奏の CPU 時間と発音位置](Docs/Live.md#ライブ演奏の-cpu-時間と発音位置) や [全音色の照合、実出力タイミングの測定](Docs/Live.md#測定を再現する) も確認できます。追加のローカル検証は環境変数で個別に有効にできます。

```sh
NEIRO_SF2="/path/to/bank.sf2" \
NEIRO_NP2_ROOT="$HOME/Github/NP2_mac" \
NEIRO_AUDIO_TEST=1 \
swift test -c release
```

GM1 対応を想定した音源では `NEIRO_GM_SF2="/path/to/bank.sf2" swift test -c release --filter externalGeneralMIDISoundSet` で基本128音色と打楽器47キーをベロシティ 40・100・127 で発音させます。意図的な無音や特殊な鍵域の音色は個別に確認してください。

`NEIRO_SF2` は各プリセットに代表的なキーとベロシティを送り、有限の音声が得られるか検査します。特殊な鍵域や意図的な無音のプリセットでは検査に失敗することがあります。`NEIRO_AUDIO_TEST` はアプリ側を消音して実際の出力デバイスで再生と停止を検証します。音色の主観的な評価は含みません。

出力変更時の動作だけを試すには `NEIRO_AUDIO_TEST=1 swift test -c release --filter PlaybackRouteTests` を実行します。テストの再生エンジンだけを停止し、2 回の変更からの再開、エンジン再起動直後の構成変更通知、待機中の停止・キャンセル・曲の差し替え、初期設定でのエラーを確認します。システムの出力先は切り替えません。

## ライセンスと資料

NeiroKit のコードは [MIT](LICENSE) です。実装時には [SoundFont 2.04 技術仕様](https://www.synthfont.com/sfspec24.pdf) と [MIDI Association の Standard MIDI Files 資料](https://midi.org/standard-midi-files) を参照しました。外部の音源、楽曲、ホスト側のソフトウェアにはそれぞれの利用条件が適用されます。
