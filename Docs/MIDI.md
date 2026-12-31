# GM・GM2・GS・XG・XGlite・MT-32 の音色設定

[使い方](../README.md) · [JSON の例](../Examples/Mappings/Custom.json) · [Swift API](../Sources/NeiroKit/MIDIConfiguration.swift) · [C API](../Sources/NeiroCore/include/NeiroCore.h) · [NP2A 接続例](../Examples/NP2A/)

NeiroKit は曲が要求した音色を、選択中の SF2 のプリセットに割り当てます。**PC-98 の初代 SC-55 向けの曲は `sc55`、XG 用で初期化のない曲は `xg`、MT-32 用は `mt32`** から試してください。初期化メッセージがある曲は `automatic` で再生できます。

本書では CC0（MSB）、CC32（LSB）、プログラムチェンジ（PC）を **0 始まりの 10 進数**で書きます。音色表が 1〜128 表記なら PC から 1 を引きます。`8:3` は SF2 のバンク 8、プリセット番号 3 です。SysEx のバイト列とアドレスは 16 進数です。

## NeiroPlayer で調整する

1. 展開した SF2 を追加し、サイドバーで選びます。ツールバーのスライダーのボタンから「MIDI 音色設定」を開きます。
2. 初期モードを選びます。特定の音だけ変更する場合は「追加」でマップ、種類、バンクと PC を入力します。
3. 再生する音色を検索し、「試聴」で確認します。不要な指定は「無音にする」で止められます。「決定」の後に「適用」を押し、曲を再生します。

設定は音源ごとにこの Mac に保存されます。「適用」と試聴は再生中の曲を停止します。一覧から音源を外すと、その登録に対応する設定も消えます。使い回す場合は先に JSON を書き出してください。JSON に含まれるのは MIDI 設定と番号だけです。[音色の組み合わせ](../README.md#複数の-sf2-を組み合わせる)は別に保存されます。SF2、音声、ファイルへのパスは入りません。

## マップを選ぶ

| 初期モード | 音色の選び方 |
| --- | --- |
| `automatic` | 初期化前は主に CC0 を SF2 バンクとして使用。CC32 が 1〜3 なら GS のマップ指定として処理。GS Reset の既定は SC-88Pro |
| `gm` | GM1。バンク選択と NRPN の受信を停止し、通常音色はバンク 0、ドラムは 128 から選択 |
| `gm2` | [GM2 の音色選択](#gm2-の音色選択)。CC0 が 121 なら通常音色、120 ならドラム。未収録の通常音色は同じ PC の基本音へ |
| `sc55` | 初代 SC-55 の欠番処理を使用。CC32 によるマップ切り替えは無効 |
| `sc55Map` | 後期 GS 機の SC-55 マップ。未定義の指定では直前の音色を維持 |
| `sc88`、`sc88Pro` | 対応する GS マップを既定に設定。未定義の指定では直前の音色を維持 |
| `mt32` | MT-32、CM-32L と CM-64 の LA 部。専用バンク 127 を優先し、ない音色は GM で近似 |
| `xg` | XG の通常音色、効果音、効果音キット、ドラムを分けて解決 |
| `xgLite` | PSR-E373 の XGlite 339音色と22キット |
| `xgLiteExtended` | PSR-E473 の XGlite 458音色と28キット |

バンク選択は次の PC まで保留します。既に発音したノートは古い音色のままです。GS Reset は設定済みの GS モデルを選び、設定が GS 以外なら SC-88Pro を使います。初期設定が `automatic` のときは GM System On、GM2 System On、XG System On を受けるとそのモードに移ります。XGlite での扱いは[下記](#xglite)を参照してください。ホスト側の `reset()` は初期モードに戻し、機器 ID、割り当てと出力ゲインを保持します。

### GM1

- [General MIDI Level 1](https://midi.org/general-midi-level-1) の System On (`F0 7E id 09 01 F7`) で全パートを初期化します。`id` は `7F` または `10` ＋設定の機器番号です。XG モードには下記の例外があります。音量 100、パン 64、エクスプレッション 127、ベンド幅 ±2 半音、通常音色は PC 0、10チャンネルはドラムです。
- GM1 または GM2 で System Off (`F0 7E id 09 02 F7`) を受けると、NeiroKit は発音を止め、ホストが設定した初期モードで初期化します。初期モードが `gm` か `gm2` なら `automatic`、GS Mode 2 なら受信側の GS グループに戻します。GM1 と GM2 以外では無視します。ホストの初期設定は書き換えません。
- [開発者ガイド](https://midi.org/general-midi-level-1-developer-guidelines) に合わせ、ドラムではハイハット（42・44・46）とトライアングル（80・81）を別々の排他グループとして扱います。SF2 の `exclusiveClass` も有効です。直接選んだプリセットは SF2 の設定に従います。
- CC121 はペダル、モジュレーション、ベンド位置、プレッシャー、エクスプレッション、パラメーター選択を戻します。音色、音量、パン、ベンド幅と調律、音色調整 CC71〜74、効果量 CC91・93・94 は維持します。NRPN は音色を変更せず、直前の RPN 選択を解除します。CC123 はペダルによる保留を尊重します。
- [MU100](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=34) に合わせ、XG モードでは GM System On とユニバーサルマスター音量は機器番号が下位 4 ビットで一致する指定と一斉指定 `7F` を受け付けます。ホストが `xg` を選んだ場合は GM System On でも XG の初期音色と受信設定を使います。`automatic` では GM1 に切り替わります。ローランド DT1 とヤマハの機種固有メッセージはそれぞれの機器番号を使います。

### GM2 の音色選択

[GM2 System On](https://amei.or.jp/midistandardcommittee/Recommended_Practice/GM2_japanese.pdf#page=25)（`F0 7E id 09 03 F7`）を受けると、通常音色で CC0 = 121、ドラムで CC0 = 120、どちらも CC32 = 0、PC = 0 から始めます。機器 ID は GM1 と共通です。10 チャンネルだけがドラムで始まり、11 チャンネルを含めて[各チャンネルで切り替えられます](https://amei.or.jp/midistandardcommittee/Recommended_Practice/GM2_japanese.pdf#page=9)。CC0 と CC32 の後に PC を送ると、その後の打鍵から新しい音色になります。チャンネルごとに別のキットを使えます。

初期化メッセージのない曲では、NeiroPlayer の「GM2（音色選択）」、Swift の `MIDIConfiguration(profile: .gm2)`、C の `NEIRO_GM2`、または CLI の `--profile gm2` で指定します。次の例は通常音色の第 1 バリエーションと、11 チャンネルの標準ドラムを調べます。

```sh
neiro resolve /path/to/bank.sf2 121 1 0 --profile gm2
neiro resolve /path/to/bank.sf2 120 0 0 --profile gm2 --channel 11
```

SF2 への対応付けは NeiroKit の方針です。ユーザーの割り当てを優先し、その次に 2 つのバンク番号をまとめた `CC0 × 128 + CC32` の同じ PC を探します。

- 通常音色では、例えば 121/1/0 を `15489:0` から探します。見つからなければ一部の楽器と効果音について、[別バンクの番号と音色名](../Sources/NeiroEngine/GM2Aliases.swift)を照合した結果を使います。例えば 121/2/25 ではバンク 16 の同じ PC にあるマンドリン、121/1/122 では `1:122` の雨が候補です。一致すると `alias` になります。名前は読み込み時に調べます。バンク番号だけの一致では選びません。
- [GM2 の 33 種類の効果音](https://amei.or.jp/midistandardcommittee/Recommended_Practice/GM2_japanese.pdf#page=35)では、対応する GS 音色の次に、同じ SF2 の [XG 効果音](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=88)を探します。例えばサイレン（121/5/125）は、GM2 の `15493:125`、GS の `5:125` の後に、`8192:84`、効果音の印がある `64:84`、`125:84` の順です。XG の候補は名前も一致する場合に限ります。CC0、CC32、PC はすべて 0 始まりです。
- `neiro resolve /path/to/bank.sf2 121 5 125 --profile gm2` で、要求と実際に使うプリセットを確認できます。XG の手動割り当ては GM2 には適用しません。以前のヘリコプターを使い続けるには、GM2 の PC 125、variation 5 に手元の基本音（例 `0:125`）を指定します。
- 対応する音色がなければ同じ PC の基本音に戻ります。基本音は CC32 = 0 の割り当て、バンク 15488、バンク 0 の順です。基本音もなければ無音です。
- ドラムではバンク 15360、128 の同じ PC を探し、見つからなければ標準キット（PC 0）を探します。15360 の全 128 音がバンク 0 と同じ名前・同じサンプルと設定なら、ドラム候補から外します。キットを手動で割り当てるときは `variation` を 0 にします。
- `selection()` で、要求した番号、実際のプリセット、`fallback` や `silent` などの選択結果を読めます。SF2 に拡張音色がなくても、同じ PC に戻すことで楽器の種類を維持できます。代替時に拡張音色固有の音は再現できません。

音色名による判定は近似です。例えば、試聴してバンク 1 の PC 0 を使いたい場合は次のように指定します。対象のプリセットがある SF2 で使ってください。初期モードが `automatic` でも、GM2 System On の後にこの割り当てが有効になります。

```swift
let configuration = MIDIConfiguration(mappings: [
    MIDIMapping(map: .gm2, variation: 1, program: 0,
                target: SoundFontAddress(bank: 1, program: 0))
])
```

音色番号は [AMEI の GM2 仕様書の付録 A](https://amei.or.jp/midistandardcommittee/Recommended_Practice/GM2_japanese.pdf#page=29) と [Roland の GM2 マップ](https://www.rolandcloud.com/getmedia/90b7ffb0-5a2d-4f2c-a7ba-8ec5d620f1c2/SC-VA-Manual-J.pdf#page=93)を参照しました。[GM2](https://midi.org/general-midi-level-2-2) の初期化、音色選択とドラムの一部に対応しています。コントローラーやエフェクトを含めた規格全体への準拠は検証していません。[音色選択のテスト](../Tests/NeiroKitTests/GM2Tests.swift) は合成した波形だけで実行できます。

### GM2 のドラム

GM2 モードで CC0 = 120、CC32 = 0 を送り、PC でキットを選びます。以下の PC は 0 始まりです。[GM2 仕様書の付録 B](https://amei.or.jp/midistandardcommittee/Recommended_Practice/GM2_japanese.pdf#page=36)の 9 キットが対象です。

| PC | キット | 27〜88 のうち発音する鍵 | Note Off で止める鍵 |
| --- | --- | --- | --- |
| 0、8、16、24、25、32、40 | 標準、ルームなど | 27〜87 | なし |
| 48 | オーケストラ | 27〜88 | 88 |
| 56 | SFX | 39〜84 | 47〜84 |

- [仕様書 2.8.1](https://amei.or.jp/midistandardcommittee/Recommended_Practice/GM2_japanese.pdf#page=8)に合わせ、例えば標準キットのオープンハイハット（46）はクローズ（42）で短く減衰します。オーケストラでは 42 と 46 はティンパニなので同時に鳴ります。そのほかの組は[実装とテスト](../Tests/NeiroKitTests/GM2PercussionTests.swift)を参照してください。
- Note Off の対象外の打音は自然に減衰させます。ループする SF2 のレイヤーは鳴り続けるのを防ぐため Note Off を受け付けます。SF2 自身の排他設定も有効です。
- 専用キットがないときは標準キットを基にします。SFX では 39〜46 を対応する打音に、47〜84 を GM2、GM、XG などの個別音色に振り分けます。対応する効果音がない鍵は無音になります。オーケストラはハイハットを移し、41〜53 にティンパニ、88 に拍手を探します。
- バンク 128 に [XG の鍵配置](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=100)を持つ特定のキットでは、カスタネットやスルドなどの位置も補います。読み込み時に[音色名と 13〜84 の全鍵の配置](../Sources/NeiroEngine/GM2Percussion.swift)を照合します。音色の代替は近似です。ユーザーが直接指定したプリセットと明示的な割り当ては元の鍵配置を保ちます。

`selection()` はチャンネルが選んだキットを返します。1 鍵ごとの実際の SF2 音色とキーを調べる場合は `noteTarget` を使います。次の例はチャンネル 10 で SFX の雨を調べます。チャンネルの引数も 0 始まりです。

```swift
let synth = try Synthesizer(soundFont: bank, configuration: .init(profile: .gm2))
synth.send([0xb9, 0, 120, 32, 0, 0xc9, 56])
if let note = synth.noteTarget(key: 79, velocity: 100, channel: 9) {
    print(note.preset, note.key)
}
```

### ペダルとモノ／ポリの切り替え

XG では、サステイン（CC64）を踏むと VL 音色も伸びます。[MU100 のソステヌート（CC66）](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=29)は VL 音色を保留しません。同じパートに通常音と VL 音が重なっているときは、打鍵時の音色を 1 音ずつ確認し、踏んだ時点で押していた通常音だけを保留します。

CC123〜125 は対象のパートに All Notes Off を行います。サステインやソステヌートで保留中の音はペダルを離すまで残ります。CC126 と CC127 の動きは音源によって異なります。

| モード | CC126・127 の受信時 | 以後の演奏 |
| --- | --- | --- |
| 初代 [SC-55](https://cdn.roland.com/assets/media/pdf/SC-55_OM.pdf#page=76) | All Notes Off。ペダルを尊重 | CC126 でモノ、CC127 でポリ |
| [SC-88](https://cdn.roland.com/assets/media/pdf/SC-88_OM.pdf#page=127)・[SC-88Pro](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=192) とその SC-55 マップ | All Sound Off。ペダルで保留中の音も停止 | CC126 でモノ、CC127 でポリ |
| [XG](https://jp.yamaha.com/files/download/other_assets/1/321741/spec.pdf#page=15) | All Sound Off | CC126 の値が 0〜16 ならモノ、CC127 でポリ。ドラムの同時発音は制限しない |
| [XGlite](#xglite) | All Sound Off | モノ／ポリを切り替えない |

消音してもペダルの状態や音量は維持されます。音を止めた後の打鍵にもその設定が効きます。SC-88 系と XG では、発音していないパートへの CC126・127 だけで別のパートの残響やコーラスの動きを初期化しません。明示的な CC120 では、同じ出力に発音中のパートがなければ共通エフェクトの残響も消します。

### マスター音量と調律

ユニバーサルマスター音量 `F0 7F id 04 01 ll mm F7` は再生中の音にも適用します。[SC-88](https://cdn.roland.com/assets/media/pdf/SC-88_OM.pdf#page=128)・[SC-88Pro](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=193) の各マップ（`sc55Map` を含む）、XG と XGlite は上位の `mm` を使います。`ll` が残っていても `mm = 0` で消音します。GM1 と未確定の `automatic`、初代 `sc55` と MT-32 向けの互換機能は従来どおり 14 ビットで受けます。GS Mode 2 では入力ポートごとに独立します。

[XG 仕様書](https://jp.yamaha.com/files/download/other_assets/1/321741/spec.pdf#page=16)の MIDI Master Tuning `F0 43 1n 27 30 00 00 mm ll cc F7` で基準の調律を指定できます。`n` は機器番号です。`mm` と `ll` は各 0〜15 で、合わせた値が 128 のときに変化はありません。256 段階で 200 セントの幅です。XG パラメーター `00 00 00` のチューニングで一時的に変更しても XG System On でその基準に戻ります。All Parameters Reset は基準も初期化します。

### MT-32・CM-32L・CM-64

`mt32` は旧来の MIDI データをユーザーの SF2 で演奏するモードです。機器の ROM は使いません。CM-64 のうち PCM 部は対象外です。**転送される音色データは無視します。** 独自音色やパッチの書き換えを使う曲では、作曲者の意図と大きく異なる楽器が鳴る場合があります。必要に応じて音色の割り当てを保存してください。

```swift
let synth = try Synthesizer(soundFont: bank, configuration: .init(profile: .mt32))
synth.send([0xc1, 68, 0x91, 48, 100])   // MIDI チャンネル 2
let tone = synth.selection(channel: 1)  // API のスロット番号は 0 始まり
```

- C では `neiro_synth_configure(synth, NEIRO_MT32, 0, NULL, 0)` を使います。プロファイル番号は 7 です。初期状態で A・B それぞれの MIDI チャンネル 2〜9 を通常音色、10 をリズムに使います。1 と 11〜16 は無音です。チャンネルを再割り当てしても、問い合わせ用のスロットは A が 1〜9、B が 17〜25 のままです。
- 通常音色の初期 PC は順に `68, 48, 95, 78, 41, 3, 110, 122`、ベンド幅は上下 12 半音です。RPN 0 の CC6 で 0〜24 半音に変更できます。バンク選択は無視します。手動の規則、SF2 のバンク 127 の同じ PC、[楽器の種類から選んだ GM 代替音色](../Sources/NeiroEngine/MT32.swift) の順に探します。候補がなければ 0:0、さらに SF2 内で最初の通常音色の順に試します。
- リズムの PC は固定です。手動の規則は `map: mt32`、`kind: drum`、`variation: 0`、`program: 0` で、CM-32L 配列のキットを割り当てます。既定では 128:127 を使います。発音キーは 35〜51、54、56、60〜73、75〜108 の 67 個です。音の長さと Note Off への反応は SF2 に依存します。
- 専用キットがなければ 128:0 を使い、35 と 44 を 36 と 46 に読み替えます。76〜108 の効果音は 128:56 にある GS の効果音 52〜84 に対応します。標準キットのみで効果音キットがない場合、この範囲は無音です。演奏中のキーの読み替えはキットの選択結果に影響しません。

モデル 16h の DT1 は機器 ID とチェックサムを確認してから反映します。システム領域には連続した書き込みもできます。次の表のアドレスは 16 進、値は 10 進です。

| アドレス | 反映する内容 |
| --- | --- |
| `10 00 00` | マスターチューン。64 を中央に近似 |
| `10 00 01`〜`10 00 03` | 残響のモード 0〜3、時間 0〜7、レベル 0〜7。ルーム、ホール、プレート、タップディレイを内蔵エフェクトで近似 |
| `10 00 0D`〜`10 00 15` | 先頭 8 パートとリズムの受信先。0〜15 がチャンネル 1〜16、16 で停止。変更時はそのパートのノートとコントローラーをリセット |
| `10 00 16` | マスター音量 0〜100 |
| `7F xx xx` | MT-32 初期化 |

初期モードが `automatic` または `mt32` なら、前の曲で GM・GS・XG に切り替わっていても、次の曲の MT-32 初期化で `mt32` に移ります。デュアル時は受信したポートのモジュールだけを初期化します。非デュアル時の音量・残響・初期化は両ポートに共通です。

モードがまだ `automatic` のときは、有効なモデル 16h のシステム設定でも `mt32` に切り替わります。GM・GS・XG の演奏中は、音量や残響などの設定を受けても機種を変更しません。音色やディスプレイへの転送は常に無視します。

番号と設定の確認には Roland の [MT-32 初期値](https://cdn.roland.com/assets/media/pdf/MT-32_OM.pdf#page=30)、[CM-32L の音色とリズム](https://cdn.roland.com/assets/media/pdf/CM-32L_OM.pdf#page=13)、[CM-32L のシステム領域](https://cdn.roland.com/assets/media/pdf/CM-32L_OM.pdf#page=31)、[CM-64 の LA 部と PCM 部](https://cdn.roland.com/assets/media/pdf/CM-64_OM.pdf#page=20)、[SC-88Pro の効果音配置](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=177) を参照しました。

### GS

CC0 がバリエーションです。後期 GS では CC32 の 0 がそのパートの既定マップ、1 が `sc55Map`、2 が `sc88`、3 が `sc88Pro` です。Tone Map-0 Number の変更は曲内の GS Reset 後も保持します。初代 SC-55 を想定した `sc55` では、未定義の通常音色を同じ 8 番ごとのグループの先頭や基本音で代替します。たとえば CC0 が 10、PC が 4 の場合、バリエーション 8 を試します。未定義の効果音などは無音になります。

音色表で有効な指定かどうかと、SF2 に対応するプリセットが存在するかどうかは別々に調べます。GS と XG をまとめた音源では、旧マップの一部を名前と番号の組み合わせで別のプリセットに割り当てます。初代と後期の欠番規則は [SC-55 の代替音と例](https://cdn.roland.com/assets/media/pdf/SC-55_OM.pdf#page=43) および [SC-88Pro のマップ選択](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=128) に基づきます。

[SC-88Pro のドラムセット表](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=166)に沿って、一部の GS キットに欠けている High Q（27）と Slap（28）を同じ音源の標準キットから補います。キット名と主要な鍵の配置を識別できた場合に限ります。元の鍵に領域があるときは、ベロシティが合わなくても置き換えません。

音源に Dance（PC 26）がない場合は、[SC-88](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=174) と [SC-88Pro](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=168) の鍵配置を基に Electronic を使い、一部の鍵には TR-808 を使います。対応する音色を識別できない場合は従来どおりです。手動の割り当てと SF2 を直接選択する操作では、元の鍵配置を保ちます。

### GS のユーザー音色とエフェクト

曲の先頭で音色を編集してから、その番号を指定して演奏する GS データに対応します。編集には [SC-88Pro の個別パラメーター](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=202)を使います。**SF2 ファイルには書き込みません。** 参照先は手持ちの SF2 と、アプリで設定した音色の割り当てで決まります。

| 編集の対象 | GS DT1 のアドレス（16 進） | 呼び出し方 |
| --- | --- | --- |
| ユーザー音色 256 個 | `20 b0 pp` から `20 bA pp` | SC-88 または SC-88Pro マップで CC0 が 64 または 65、PC が 0〜127 |
| ユーザードラム 2 組 | `21 d0 00`、`21 d1 rr` から `21 dC rr` | 同じ 2 マップのリズムパートで CC0 が 0、PC が 64 または 65 |
| ユーザーエフェクト 64 個 | `22 00 ss`、`22 03 ss` から `22 16 ss` | SC-88Pro で `40 03 00` にタイプ `40 ss` を送信 |

左から 2 列目の `b` と `d` は 0 または 1、`pp` はプログラム、`rr` は入力ノート、`ss` は 00〜3F です。表の PC はいずれも 0 始まりで、リズムの PC 64 と 65 が機器の表示 65 と 66 に当たります。

#### 音色を作って選ぶ

次は、元のバンク 0・プログラム 1 から、明るさを少し下げた音色を作る例です。元の音色がある SF2 を開き、`sc88Pro` で演奏します。各行にチェックサムを含めてあります。

```swift
let config = MIDIConfiguration(profile: .sc88Pro)
let synth = try Synthesizer(soundFont: bank, configuration: config)
synth.send([0xf0, 0x41, 0x10, 0x42, 0x12, 0x20, 0x00, 0x09, 0x03, 0x54, 0xf7])
synth.send([0xf0, 0x41, 0x10, 0x42, 0x12, 0x20, 0x01, 0x09, 0x00, 0x56, 0xf7])
synth.send([0xf0, 0x41, 0x10, 0x42, 0x12, 0x20, 0x02, 0x09, 0x01, 0x54, 0xf7])
synth.send([0xf0, 0x41, 0x10, 0x42, 0x12, 0x20, 0x05, 0x09, 0x38, 0x1a, 0xf7])
synth.send([0xb0, 0, 64, 32, 3, 0xc0, 9, 0x90, 69, 100])
let audio = synth.render(frames: 1024)
synth.send([0x80, 69, 0])
```

先頭の 3 通で、元のマップ、バリエーション、プログラムを指定します。マップは 1 が SC-55 マップ、2 が SC-88、3 が SC-88Pro です。4 通目の `38` は中心の `40` から −8 を意味します。`b3`〜`bA` の順は、ビブラートの速さと深さ、フィルターのカットオフと共振、アタック、ディケイ、リリース、ビブラートの遅れです。パート側の補正値も加算します。変更前から鳴っている音は、その音の打鍵時の音色設定を保ちます。

ユーザー番号自体に手動の割り当てがあればそれを優先します。元の音色に設定した割り当ても利用できます。参照先をさらに別のユーザー音色として再帰的にたどることはありません。[音色選択とライブ演奏のテスト](../Tests/NeiroKitTests/GSUserToneTests.swift)で、両方のバンクと全プログラムを確認しています。

#### ドラムとエフェクト

- **ドラム**では鍵ごとに `dA`〜`dC` で元のマップ、キット、ノートを指定します。未指定の鍵には標準キットを使います。参照先の指定を始めた鍵は、3 項目がそろうまで鳴りません。`d1`〜`d9` で再生音程、レベル、排他グループ、パン、リバーブ、コーラス、Note Off と Note On の受信、ディレイを指定します。`d0 00` の名前は 12 バイトです。個々の打鍵で選んだ音色は `noteTarget` で確認できます。[ドラムのテスト](../Tests/NeiroKitTests/GSUserKitTests.swift)
- **エフェクト**では、`22 00 ss` に元のタイプを 2 バイト、残りのパラメーターを各 1 バイトで設定します。保存済みの設定を編集した後、再度呼び出した時点で処理に反映します。パートごとの適用先と信号経路はそのままです。[挿入エフェクトの使い方](#gs-の挿入エフェクト)と[全 64 枠のテスト](../Tests/NeiroKitTests/GSUserEffectTests.swift)も参照してください。

#### 設定の保持

ユーザー設定は 1 つのシンセ内で両ポートから共有します。曲中の GS Reset で設定を保持し、ホストが `reset()` を呼ぶと消去します。続けて別の曲を演奏するときは、設定を引き継ぐかどうかに応じてシンセをリセットしてください。途中から再開するには [保存状態](Host.md) を使えます。

対応範囲は個別の DT1 です。[一括転送](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=207)のアドレス `28`〜`2B` やユーザーパッチ、機器へのダンプ要求には対応していません。

### XG

| CC0 | 種類 | 探索先と欠番処理 |
| --- | --- | --- |
| 0 | `melodic` | CC32 がバリエーション。未対応バンクなら直前の有効な通常音色のバンク、対応バンク内の欠番なら同じ PC の基本音を試す |
| 33 | `vl` | CC32 が 0〜3 のボード専用音色。工場出荷時の 2 バンクに限り GM 代替を選択可能 |
| 64 | `sfx` | `8192 + CC32` のバンクを優先。CC32 が 0 の場合は 64、125 にある効果音名の候補も調べる |
| 81 | `vl` | CC32 が 112〜119 の VL-XG 音色。既定では GM 代替なし |
| 82 | `sg` | CC32 が 0 の歌声パート。XG でのみ手動規則かバンク 10496 を使用 |
| 97 | `vl` | CC32 が 112〜119 の VL-XG 音色。同じ PC の基本音に代替可能 |
| 126 | `sfxKit` | バンク 16128、バンク 126 の効果音キット候補の順。PC 0・1 は下記の効果音キット、PC 32 は XG でのみ下記の Sakura を試す |
| 127 | `drum` | バンク 16256、バンク 128 の XG 用キット候補、バンク 128 の同じ PC の順。未対応なら直前のキットを維持 |

通常音色の `0 / 64 / 33` と効果音の `64 / 0 / 33` は別の指定です。効果音と通常音色が同じ SF2 番号で衝突するときは、効果音名のプリセットが通常音色に混ざるのを防ぎます。効果音やキットの候補がない場合と、未使用の MSB では無音になります。詳しくは [MU80 の Bank Select と欠番処理](https://data.yamaha.com/files/download/other_assets/8/320948/MU80E1.pdf#page=126) を参照してください。

SF2 のバンク 125 には、名前に「SFX」を付けずに効果音を収録しているものがあります。たとえば `64 / 0 / 37`（Feed）で専用音色やバンク 64 の効果音が見つからない場合、`125:37` の名前が Feed なら `alias` として選びます。判定は読み込み時に行い、[対応する名前](../Sources/NeiroEngine/EffectAliases.swift)全体と番号を照合します。バンク 0 の同じ PC と同名の候補は除きます。バンク 64 の通常音色にこの推定は使いません。

[MU100 の効果音表](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=74)では風が PC 34、小川が PC 35 です（0 始まり）。SF2 のバンク 125 で両方の名前が逆の配置だと確認できた場合だけ、選択先を入れ替えます。手動の割り当て、専用の結合バンク、バンク 64 で明示された効果音の順で優先します。XGlite の自動選択では機種の音色リストも確認します。

`64 / 0 / PC` の専用音色が見つからないときは、[41種類の対応表](../Sources/NeiroEngine/EffectAliases.swift) で GS の単体効果音を探します。たとえば `64 / 0 / 32` に `1:122` の Rain、`64 / 0 / 85` に `6:125` の Train を使用できます。Scratch Split（PC 68）は `7:124` の Scratch 2 を優先し、元の音源にないときは `4:124` の Scratch でも代用できます。指定のバンクとプログラムにあり、音色名全体が候補と一致する場合だけ `fallback`、理由 `missingPreset` として使います。これは [MU100 の前半](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=74) と [後半](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=88)、[SC-88Pro の音色表](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=162) をもとにした NeiroKit 独自の代替です。XGlite では各機種が受信する番号だけを対象にします。検出は SF2 読み込み時に行い、演奏中は名前を検索しません。明示した上書き規則と消音が最優先です。

XG でパート A10 または B10 がリズムのとき、[XG 1.35 のドラム保護](https://jp.yamaha.com/files/download/other_assets/1/321741/spec.pdf#page=6)に従い、CC0 の 126 と 127 で効果音キットとドラムキットを切り替えられます。通常音色への切り替えと CC32 は引き続き無視します。SysEx によるパートの直接設定は別です。

XG の Sakura キット `126 / 0 / 32` で専用キットが見つからない場合は、[MU100 の鍵配置](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=104)を基に [GS の Asia キット](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=170)や標準キットの近い打楽器を選びます。対象は 36〜58 の鍵です。ほかの代替先がなければ、13〜84 の全鍵が単鍵でそろったバンク 128 の Standard Kit 1（PC 0）や Standard Kit 2（PC 1）を使います。XGlite と手動で割り当てたキットにはこの読み替えを使いません。

XG の効果音キット `126 / 0 / 0` と `126 / 0 / 1` は、専用キットもバンク 126 の同じ PC もない場合に、`128:98` の Sound Effects 1 と `128:99` の Sound Effects 2 を探します。音色名に加えて、XGlite のキットと同じ鍵だけが単鍵でそろっているかを読み込み時に確認します。キット 1 は XG 用の 90 を含む配置にも対応します。XGlite で 90 は鳴りません。手動で指定したキットは元の鍵配置で鳴ります。

見つからないキットや未収録の鍵は `128:56` の GS SFX キットで補います。Sound Effects という名前の場合は、[GM2 の付録 B](https://amei.or.jp/midistandardcommittee/Recommended_Practice/GM2_japanese.pdf#page=38) と同じ 39〜84 の全鍵が単鍵でそろうことが条件です。既存の鍵でベロシティが対象外のときは無音を保ちます。SFX 用の音色名と複数の単鍵領域がそろった場合だけ、[MU100 の鍵配置](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=104) と [SC-88Pro の鍵配置](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=171) に基づいて[対応する鍵](../Sources/NeiroEngine/PercussionMap.swift)を選びます。たとえばキット 2 のドアのきしみは 37 → 59 です。対応のない音は無音です。キット 2 の 73（拍手）は [PSR-E373](https://data.yamaha.com/files/download/other_assets/2/1342562/psre373_en_fr_es_de_dkl_b0.pdf#page=5) と [PSR-E473](https://data.yamaha.com/files/download/other_assets/4/1544204/psre473_en_fr_es_de_ja_dl_b0.pdf#page=15) では空欄なので、XG の場合に限って代替します。発音を止める鍵とドラム編集の鍵は元のままです。手動の規則や直接指定した SF2 の鍵は変換しません。

GS に同じ効果音が単鍵で収録されていない場合、MSB 64 に対応する単体音色も探します。たとえばキット 2 の 60（Burst）では PC 88 の音色、または GS `9:125` の Burst Noise を使えます。GS キットの 72 は銃声なので代替には使いません。選択結果の `selection()` はキットを指し、`noteTarget(key:velocity:)` は個々の音色と発音する鍵を返します。

同じドラム名でも SF2 の鍵配置が異なることがあります。XG と XGlite の MSB 127 で、バンク 128 の PC 16 の Rock Kit、24 の Electro Kit、25 の Analog Kit が [GM2 付録 B](https://amei.or.jp/midistandardcommittee/Recommended_Practice/GM2_japanese.pdf#page=36) の 27〜87 番をすべて単鍵で持ち、ほかに発音域がない場合は、下の読み替えを使います。PC は 0 始まりです。たとえば 15 番の High Q は 27 番を使います。13〜84 番の [XG 配列](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=101)や独自の鍵域はそのままです。名前だけでほかのキットに切り替えることはありません。専用キット、手動割り当て、直接指定、GM2 と GS の選択にはこの追加判定を適用しません。

XG の通常ドラム（MSB 127）で、専用キットがなく、同じ PC にあるバンク 128 の音色が GS 配列なら、次のように鍵を読み替えます。キットの名前、低い鍵の有無、27〜34 の単鍵領域と主要な楽器の配置を SF2 読み込み時に確認します。[MU100 の標準キット](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=100)・[電子ドラム](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=101)・[ジャズなど](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=102)、[MU80](https://uk.yamaha.com/files/download/other_assets/9/320949/MU80E2.pdf#page=38)、[SC-88Pro の通常キット](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=166)と[オーケストラ](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=169)の配置に基づく近似です。

| XG のキー | GS 配列の SF2 を使う場合の例 |
| --- | --- |
| 13・14 | スルドの 86・87 |
| 19 | フィンガースナップの 26、[単体の音色](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=162) `24:115`、[Ethnic キット](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=170)の 25、XG 標準キットの 19 の順 |
| 23・24 | シーケンサーのクリック。22・23、SFX キットの 21・22、[単体の MC-500 Beep](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=163) `11:124`、XG 標準キットの 23・24 の順 |
| 25〜28 | Brush キットの 38・39・40。電子ドラムの 28 は Reverse Cymbal を優先 |
| 29 | スネアロールの 25。なければスネアを押鍵中に繰り返す |
| 33・34 | キックの 35 とリムの 37 |
| Electronic・Analog キットの 78・79 | スクラッチの 29・30 |
| Symphony キットの 41〜53 | ティンパニ列を避け、ジャズまたは標準キットのタムやシンバルを使用 |

この代替では XG の鍵を 13〜84 に限定し、対応する音が音源内になければ発音しません。代替ロールは初回の音をそのまま使い、35、30、36、31 ms の間隔で強弱を付けて繰り返します。発音数はレイヤーごとに 1 のままです。Note Off を受けない設定なら単発にし、演奏中に設定を変えた場合も次の打音を止めます。音量変更や消音は曲の元のキーで行います。

XG のインサーションエフェクトを通すと、同じパートの打音がまとまってからリバーブやコーラスに送られます。レイヤーごとの送り量が違う場合、NeiroKit は発音中のレイヤーのゲインで重み付けした平均を使います。押鍵中の代替ロールは、短い波形が次の打音の前に終わっても、次の打音のために発音枠を保ちます。

0.59.0 から、離鍵後は各レイヤーを再生し終えた位置で平均の計算から外します。以前は短い波形が終わっても、その処理ブロックの末尾まで送り量に影響することがありました。残響の長さ、押鍵中の打音間隔、出力バッファの設定は変えていません。

GS と XG の両方を収めた音源で標準 XG キット `128:100` を識別できたときは、ほかの XG キット候補で抜けた低い鍵（13〜28）を標準キットの同じ鍵から補います。候補は `128:101`〜`128:107` と標準キットのバリエーション PC 1 です。音色名と配列の両方を確認し、もとのキットに鍵域がある場合は、その鍵の音が特定の強さで鳴らなくても補いません。電子系キットで役割が異なる鍵 28 は除きます。専用バンクと手動マッピングにも適用しません。対応する鍵の例は [MU100](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=100)、[PSR-E373](https://data.yamaha.com/files/download/other_assets/2/1342562/psre373_en_fr_es_de_dkl_b0.pdf#page=2)、[PSR-E473](https://data.yamaha.com/files/download/other_assets/4/1544204/psre473_en_fr_es_de_ja_dl_b0.pdf#page=12) のドラム表を参照してください。

`selection` はパートの選択、`noteTarget` は発音する個別の鍵とプリセットを示します。`SoundFont.hasRegion` は SF2 の生の鍵域を調べます。ファイルの演奏に必要な音色を先読みするときは、[曲ごとの準備](Live.md)を使うと代替キットも含まれます。手動の割り当て、SF2 の直接選択、XG 専用キットにはこの読み替えを使いません。

併用音源の推定には、バンク 126 の XG 効果音キットと、バンク 64 の効果音名または 128:100 の XG キット名を使います。この配置なら通常音色には MU80、MSB 64 の効果音には MU100 の一覧を参照します。ファイル名やパスには依存しません。一般の SF2 では、独自バリエーションも扱えるように収録バンクを優先します。名称や配置が異なる場合は手動で上書きできます。

#### 電子ドラムのスクラッチ

[MU100](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=101)、[PSR-E373](https://data.yamaha.com/files/download/other_assets/2/1342562/psre373_en_fr_es_de_dkl_b0.pdf#page=2)、[PSR-E473](https://data.yamaha.com/files/download/other_assets/4/1544204/psre473_en_fr_es_de_ja_dl_b0.pdf#page=13) の Electronic・Analog キット（MSB 127、PC 24・25、0 始まり）では、鍵番号 78・79 にスクラッチがあります。[GS の標準的な配列](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=166)では同じ鍵がクイーカなので、認識した GS 代替キットでは 29・30 を使います。XG 専用キットがあれば、元の 78・79 を使います。標準キットのクイーカ、手動の割り当て、SF2 の直接選択は変わりません。

たとえばチャンネル 10 で `B9 00 7F 20 00 C9 19` を送ると Analog を選びます。続けて `99 4F 60` を送ると 79 番のスクラッチが鳴ります。代替先が 30 番でも、離鍵には `89 4F 00` を使います。

XG では、認識した両キットの 17・18・78・79 番を同じ排他グループ 4 に入れます。基準は XG Format 1.26 のキット別初期値（44〜45 ページ）です。DrumS1 で 79 番を外すには `F0 43 10 4C 30 4F 03 00 F7` を送ります。保存した状態から復元すると、その時点のグループ指定が残ります。キットを選び直すか、DrumS1 を初期化すると新しい既定値に戻ります。XGlite では鍵番号の読み替えのみを行います。

#### MU100 の音色マップと受信設定

XG モードでは [MU100 の本体設定](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=51)のうち、次の 4 項目を受信します。個別の設定は `F0 43 1n 49 00 00 aa vv F7` です。`n` は機器番号、`aa` は表のアドレス下位、`vv` は 0 または 1 です。一括転送では `00 00 00` からの 10 バイトと `00 00 12` の 1 バイトを受け付けます。

| 下位 | 0 | 1 |
| --- | --- | --- |
| `02` | EQ の変更を受信 | マルチ EQ の設定を固定 |
| `03` | GM System On と XG System On を無視 | 両方を受信 |
| `04` | バンク選択の CC0 と CC32 を無視 | 両方を受信 |
| `12` | MU Basic | MU100 Native |

MU の音色マップ指定を受けた後は、XG の通常音色 `0 / 0 / PC` に対応する手動規則を、Basic なら `variation: 127`、Native なら `variation: 126` から探します。`variation: 0` の明示的な割り当てや消音があればそちらを優先します。対応する規則がなければ通常の基本音色を使います。SF2 のバンク 126 や 127 には効果音や MT-32 が入っていることがあるため、バンク番号だけから MU の音色とは判断しません。

たとえば Native の先頭音だけを SF2 のバンク 8、プログラム 0 にしたい場合は、次の規則を追加します。設定を使うには指定先の音色を収録した SF2 が必要です。

```swift
let piano = MIDIMapping(map: .xg, variation: 126, program: 0,
                        target: SoundFontAddress(bank: 8, program: 0))
let config = MIDIConfiguration(profile: .xg, mappings: [piano])
```

マップを変えても、すでに鳴っている音と次のプログラム変更を待つバンク番号は維持します。MU の設定は受信した GM System On や XG System On の後も残ります。All Parameter Reset、System Reset またはホストからのリセットで解除します。

#### SG パートの旋律

XG で `82 / 0 / PC` が指定された場合は [PLG100-SG の歌声パート](https://data.yamaha.com/files/download/other_assets/5/321735/read_sg.pdf#page=17)として区別します。手動で音色を指定するか、SF2 のバンク 10496 に同じ PC の音色を用意すると、その音色でメロディーを演奏できます。どちらもなければ無音です。歌詞データによる発音や歌声合成は行いません。XGlite の場合は対象外です。

たとえば次の規則を `MIDIConfiguration.mappings` に加えると、SG の PC 20 にバンク 0 のコーラスを使えます。NeiroPlayer ではマップ「XG」、種類「SG 歌声メロディー」、CC32 が 0、PC が 20 の規則を設定します。C の種別は `NEIRO_SG`、バリエーションは 0 です。

```swift
let singingPart = MIDIMapping(map: .xg, kind: .sg, program: 20,
                              target: .init(bank: 0, program: 52))
```

[PLG100-SG の単音動作](https://jp.yamaha.com/files/download/other_assets/5/321735/read_sg.pdf#page=10)に合わせて、パートごとに最後に弾いた SG の音を優先します。次の音が鳴ると、前の音はペダルを踏んでいても最長 5 ミリ秒で消えます。これは音の切れ目でクリックが出にくくなるように設けた時間です。同じ打鍵で鳴る SF2 の複数レイヤーは一緒に残ります。鍵域やベロシティ範囲の外で鳴らせない打鍵では、前の音を止めません。後の鍵を離しても、前の鍵の音は弾き直しません。

#### SG のパート割り当て

[MU128 のプラグインボード設定表 1-12](https://www.manualowl.com/m/Yamaha/MU128/Manual/521279?page=49) の Part Assign を使えます。次の例では、SG のボード 0 をパート 2 に割り当て、既定の受信チャンネル A2 で演奏します。先に XG を選び、上の規則か専用プリセットを用意してください。

```swift
synth.send([0xF0, 0x43, 0x10, 0x4C, 0x70, 0x01, 0, 1, 0xF7])
synth.send([0xB1, 0, 82, 0xB1, 32, 0, 0xC1, 20])
synth.send([0x91, 60, 96])
```

- 書式は 16 進数で `F0 43 1n 4C 70 01 ss pp F7` です。`n` は機器番号、`ss` はボード番号です。NeiroKit は SG と VL でそれぞれ 0〜7 を扱います。`pp` の `00`〜`0F` がパート 1〜16、`7F` が解除です。`71` の Note Filter は未対応です。
- 明示的な指定がない曲では、各パートで SG を選べます。最初の有効な SG 割り当て以降は、ボードのあるパートだけが SG の打鍵を受け付けます。パートの受信チャンネルを変えても割り当てはパートに付きます。複数のボードを同じパートに割り当てても、旋律は単音です。
- パートから最後のボードを外すと、そのパートの SG の音だけが最長 5 ミリ秒で消えます。すべて外した状態は XG の再初期化か次の割り当てまで続きます。選択した音色は `selection()` で確認できます。割り当てのないパートで SG を選んだ場合、`noteTarget(key:velocity:)` は `nil` です。

#### VL 音色の選択

XG と XGlite では、まず手動規則の `kind: "vl"` を探します。規則の `variation` は CC32 です。CC0 が 81 と 97 の音色には同じ規則を使います。消音を含めて指定があれば、それで確定します。規則がない場合は SF2 のバンク `CC0 × 128 + CC32` で同じプログラム番号を探します。専用プリセットもなければ、次の順で調べます。

- **CC0 が 97** のときは、同じ番号の通常音色の基本設定を使えます。基本音色の手動規則、バンク 0 の順です。
- **CC0 が 81** のときは、[VL-XG 音色表](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=30)と[追加音色表](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=31)で空欄のバリエーションなら、CC32 が 112 の同じ番号を試します。表にある音が手元の SF2 にない場合、その音を空欄として扱うことはありません。
- **CC0 が 33** のときは CC32 が 0・1 でプリセット 1・2、2 で Custom、3 で Internal です。XG で [Internal の一括転送](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=45)があった場合、Internal の音色 0〜63 から参照する元の音色を調べます。機器番号に合う `43 0n 57 01 23 40 00 nn` の 163 バイトのブロックで、長さとチェックサムを検査します。参照先の手動規則または専用バンクを使えます。物理モデルや音色名は取り込みません。

#### GM 音色で代用する

CC0 が 81 または 33 の場合、上記で見つからない音は既定で無音です。代用するには NeiroPlayer の「MIDI 音色設定」で「未収録の VL 音色を GM で代用」をオンにして「適用」を押します。Swift とコマンドラインでも同じ設定を使えます。

```swift
var config = MIDIConfiguration(profile: .xg)
config.useGMForMissingVL = true
let ready = try soundFont.preparing(for: file, configuration: config)
let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
```

```sh
neiro resolve /path/to/bank.sf2 33 1 4 --profile xg --vl-gm
neiro verify-live /path/to/bank.sf2 /path/to/song.mid --vl-gm
```

たとえば `33 / 1 / 4` は GM のトランペット（バンク 0、プログラム 56）で代用します。音色番号はすべて 0 から数えます。対応表は [NeiroKit が選んだ近い楽器](../Sources/NeiroEngine/VLPrograms.swift)です。VL には GM と番号の対応しない効果音もあり、音色や鍵域は異なります。通常音色の手動規則と消音も反映します。元の音色が分からない Internal と Custom は利用者が割り当ててください。JSON には `"useGMForMissingVL": true` を指定できます。省略時はオフです。C では `neiro_synth_configure_options` に `NEIRO_VL_GM_FALLBACK` を渡します。

選択結果は `selection()` の `msb`、`lsb`、`program` に受信した値、`target` に選んだ SF2 の番号を返します。各鍵の発音先は `noteTarget(key:velocity:)` で調べられます。事前展開と演奏では同じ設定を渡してください。

#### ブレスで VL 音色の強弱を付ける

VL 音色に CC2 が送られているのに強弱が付かない曲では、NeiroPlayer の「MIDI 音色設定」で「VL の息の強さを反映」をオンにして「適用」を押してください。既定はオフです。この設定は MIDI ファイルの再生に使います。音色を固定して弾く「演奏」画面には適用しません。

```swift
var config = MIDIConfiguration(profile: .xg)
config.useBreathForVLPressure = true
let ready = try soundFont.preparing(for: file, configuration: config)
let live = try LiveInstrument(prepared: ready, sampleRate: 48_000, configuration: config)
```

```sh
neiro verify-live /path/to/bank.sf2 /path/to/song.mid --profile xg --vl-breath
neiro play /path/to/bank.sf2 /path/to/song.mid --profile xg --vl-breath
```

ウインドコントローラーから直接演奏するときは、SF2 の発音先を事前展開したうえで、`fixedPreset` を省略します。たとえばバンク 0 のプログラム 73 がある場合は次のように設定できます。ホストの実際の出力レートを `rate` に渡してください。

```swift
let bank = try soundFont.preparing([SoundFontAddress(bank: 0, program: 73)])
var wind = MIDIConfiguration(profile: .xg)
wind.useBreathForVLPressure = true
let flute = try LiveInstrument(prepared: bank, sampleRate: rate,
                               trimDefaultDelay: true, configuration: wind)
let selected = flute.send(0xb0, 0, 97) && flute.send(0xb0, 32, 113)
    && flute.send(0xc0, 73)
```

`selected` が真なら、音色指定の 3 件をキューに登録できています。[音声グラフと MIDI 入力](Live.md#アプリで音声グラフを作る)を接続し、ポート A のチャンネル 1 に送ります。プログラム変更やリセットも受けるため、`panic()` の後は音色を選び直します。

- XG の初期化時に A1〜A16 の圧力の制御元をブレス（2）、深さを +63（送信値 127）にします。自動判定では XG に切り替わったときから有効です。通常の XG 音色、ポート B、XGlite とその拡張には適用しません。
- [VL の演奏制御](#vl-音色の演奏制御) を曲中で変更すると、その値を使います。ブレスモードによっては CC2 の代わりに CC11 や打鍵の強さ、アフタータッチが働きます。CC2 が 0 になると、通常のブレス設定では息を止めたように音が消えます。
- この設定は**発音先を変えません**。VL 専用の音色を持たない SF2 では、必要に応じて音色の割り当てや `--vl-gm` を併用してください。圧力で音量、明るさと音程を変える処理は SF2 向けの近似です。実機の音色ごとの初期設定とは異なります。

#### VL 音色の演奏制御

XG モードでは [PLG100-VL のパート設定](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=41)のうち、`09 pp 03`〜`09 pp 16` の 10 組を扱います。アドレスは 16 進数、`pp` はパート番号 `00`〜`0F` です。各組の先頭が制御元、次が深さで、64 が中立です。CC1〜95（32 を除く）、96 でチャンネルプレッシャー、97 で打鍵の強さ、98 でピッチベンドを選びます。深さの向きと効果は項目ごとに変わります。ブレスの初期設定を有効にしない限り、明示した制御だけが働きます。

| 設定 | SF2 の音に加える変化 |
| --- | --- |
| 圧力、舌の動き | 音量、明るさ、音程 |
| アンブシュア | 口の締め方に応じた上下の音程と明るさ |
| スクリーム、息のノイズ、グロウル | 歪み、元の音量に連動する雑音、周期的な音量の揺れ |
| 喉の共鳴、倍音 | 特定の帯域の強調と波形の加工 |
| 減衰、吸収 | 主に高域の減衰 |

たとえば、パート 1 の圧力を CC2 で操作するには `F0 43 10 4C 09 00 03 02 F7` と `F0 43 10 4C 09 00 04 7F F7` を送ります。発音時に VL として選んだ音が対象で、発音後に CC2 を下げても音量が変わります。CC2 と CC4 の初期値は 127、CC13 は 64 として扱います。演奏中の音量などは約 1 ms で移行します。発音のための先読みは増えません。音がないところには雑音を加えません。23 バイトの `09 pp 00` 一括転送でも同じ 10 組を更新できます。

XG での [VL システム設定](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=38)はモデル ID `57` のパラメーター変更 `F0 43 1n 57 00 00 aa vv F7` を使います。パート 1〜16 の VL 音色に共通です。通常の XG パートと SF2 の CC 番号は書き換えません。

- CC2 を割り当てた制御には `10` のブレスモードが効きます。0 の BC/WX では `0B` で CC2 と CC11 を選び、`0C` で弱い息に敏感なカーブから強い息が必要なカーブまでを指定できます。CC11 自体の音量調整も有効です。
- 1 は打鍵の強さ、2 は Touch EG です。Touch EG は打鍵からチャンネルプレッシャーへ移行します。`11`〜`17` の順に打鍵の深さとオフセット、移行時間、アフタータッチ下限と上限の深さとオフセットを指定します。変化量はベロシティ 64 を中心に近似し、移行は [VL Version 2](https://th.yamaha.com/files/download/other_assets/4/320964/VLv2E1.pdf#page=59) を参考に約 18 ms〜4.4 秒としています。
- `0F` を 1 にすると、[WX のリップ入力](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=25)の −16〜+32 をベンドの全域に拡大します。[ロック設定](https://data.yamaha.com/files/download/other_assets/4/316804/VL70mJ1.pdf#page=154)の `0D` はリップ入力、`0E` はブレスモードと CC 番号とカーブの設定を XG System On から保護します。All Parameter Reset と音源のリセットで解除されます。

これらは SF2 に対する独自の近似です。管体やリードの物理モデル、機種固有の波形は再現しません。XGlite は上記の音色選択に対応し、VL 専用の編集メッセージは無視します。

XG モードの [VL 用のパート設定](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=40) は音色選択に先立って送れます。`08 nn 70` はベンド下端の移調量（−24〜+24 半音、既定 −2）を指定します。下端の明示がない場合は、通常の RPN 0 によるベンド幅を上下両方に適用します。上端 `08 nn 23` の向きを反転すると下端も反対方向にそろえます。[VL70-m の設定例](https://de.yamaha.com/files/download/other_assets/6/314686/VL70mG1.pdf#page=56) も参照してください。`08 nn 71` と NRPN 1/34（10 進）はフィルターのエンベロープの深さです。64 を基準に 1 段階を約 100 セントとして SF2 のモジュレーションエンベロープに加えます。正の設定では低めの周波数から音色本来のカットオフに向けて開きます。どちらの設定も、発音時に VL として選んだ音だけに適用します。

#### VL の音律と発音時の音程

XG モードでは [VL70-m のネイティブ形式](https://data.yamaha.com/files/download/other_assets/7/314687/VL70mG2.pdf#page=31)で `F0 43 1n 57 08 0p aa dd … F7` を受け取れます。数値は 16 進数で、`n` は機器番号です。VL-XG モードの受信仕様に合わせ、`p` が `0`〜`F` のどれでも同じ設定を受け取ります。NeiroKit では、パート 1〜16 の VL 音色で共有します。VL を指定して GM 音色で代用した場合にも効きます。

モデル ID は [VL70-m 英語版](https://data.yamaha.com/files/download/other_assets/7/314687/VL70mG2.pdf#page=31)と [PLG100-VL](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=36)に合わせて `57` を使います。[日本語版リストブック](https://jp.yamaha.com/files/download/other_assets/5/316535/VL70mJ2.pdf#page=33)にある `55` は VL の指定として扱いません。機器番号を変えるときは `1n` の `n` を変更してください。

[VL70-m のパラメーター表](https://data.yamaha.com/files/download/other_assets/5/316535/VL70mJ2.pdf#page=37)と [VL70-m 英語版の続き](https://data.yamaha.com/files/download/other_assets/7/314687/VL70mG2.pdf#page=36)のうち、次の 3 組に対応します。`aa` から始まる連続した値を、同じ組の中でまとめて送れます。

| アドレス末尾 | 役割 | 値 |
|---|---|---|
| `41`〜`4C` | ドからシまで、半音ごとに全オクターブの調律を変更 | `40` が基準。1 段が 1 セントで、−64〜+63 セント |
| `69`〜`6C` | [発音と消音のピッチエンベロープ](#xg-のピッチエンベロープ) | 初期音程、戻り時間、離鍵後の目標音程、移行時間。換算は XG と同じ近似 |
| `70`・`71` | ベンド下端とフィルターのエンベロープの深さ | 下端は `28`〜`58`（−24〜+24 半音）。深さは `00`〜`7F` で `40` が中立 |

たとえば、すべての VL 音色のラを 5 セント上げ、発音直後に低い位置から本来の音程に戻す例です。

```swift
synth.send([0xF0, 0x43, 0x10, 0x57, 8, 0, 0x4A, 0x45, 0xF7])
synth.send([0xF0, 0x43, 0x10, 0x57, 8, 0, 0x69, 0x38, 0x40, 0xF7])
```

- 設定は音色選択の前に送れます。調律変更は発音中の VL 音色にも反映します。別のプログラムに切り替えた後も、音を出した時点で VL だったかどうかで制御先を決めます。
- 特定のパートだけを変更する場合は通常の XG 形式 `F0 43 1n 4C 08 pp aa dd F7` で 1 項目ずつ送ります。調律とピッチエンベロープはそのパートの通常音色と VL 音色に、`70`・`71` は VL 音色だけに効きます。同じ項目には後で受けた値を使います。
- [ネイティブのバルク転送](https://data.yamaha.com/files/download/other_assets/7/314687/VL70mG2.pdf#page=31)では `43 0n 57`、アドレス `08 0p 30` の 63 バイトのブロックから調律とピッチエンベロープを読みます。`08 0p 70` の 4 バイトのブロックでは先頭の 2 バイトを使い、低音と高音の EQ は変更しません。受信スイッチやその他のコントローラーの割り当てはこのブロックから取り込みません。
- XG System On でこの設定は初期化されます。XGlite は VL 専用の編集を受け取りません。音源の物理モデルや原音の波形を復元する機能はありません。

#### VL の音量と明るさを音域で変える

同じ息の強さで弾いても、低音だけを控えめにしたり、高音だけを柔らかくしたりできます。フル XG モードで [VL70-m のネイティブ形式](https://data.yamaha.com/files/download/other_assets/7/314687/VL70mG2.pdf#page=36)を使います。パート 1〜16 で VL として発音した音に共通で、押さえている音にも効きます。通常の XG 音色と XGlite では変化しません。

たとえば音量とカットオフの基準をともに MIDI ノート 60 に置き、低い側で音量を下げ、高い側でカットオフを下げます。音色を選ぶ前に送ることもできます。

```swift
synth.send([0xF0, 0x43, 0x10, 0x57, 9, 0, 0x17, 60, 127, 60, 0, 0xF7])
```

- [音量](https://jp.yamaha.com/files/download/other_assets/4/316804/VL70mJ1.pdf#page=92)の基準鍵と深さは `09 00 17` と `09 00 18`、[カットオフ](https://jp.yamaha.com/files/download/other_assets/4/316804/VL70mJ1.pdf#page=90)は `09 00 19` と `09 00 1A` です。既定値はそれぞれ 60 と 64（10 進）です。深さが 64 なら変化せず、64 より大きいと基準より低い側、小さいと高い側だけを弱めます。音域外を補うために別の SF2 サンプルを使っても、判定には演奏した鍵を使います。
- 最大の深さでは、基準から 1 オクターブ離れるごとに音量を 6 dB、カットオフを 1 オクターブ下げる設定です。例では鍵 48 の音量を 6 dB 下げ、鍵 72 のカットオフを半分にします。鍵 60 は変わりません。傾きは NeiroKit の近似で、SF2 側のフィルターにも左右されます。
- [一括転送](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=41)は `43 0n 57` の `09 00 17` から 6 バイトを受け、先頭の 4 バイトを使います。残りの 2 バイトで音色は切り替えません。通常の XG 形式（モデル `4C`）のコントローラー設定は `09 pp 16` までです。

#### VL のパート割り当て

XG モードで [PLG100-VL の Part Assign](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=37) を受信すると、ボードの番号ごとに演奏先が決まります。たとえば [S-YXG100plus の設定例](https://jp.yamaha.com/files/download/other_assets/4/321734/read_va.pdf#page=25) と同じく、最初のボードをパート 2 に割り当てるには、次のメッセージを送ります。

```swift
synth.send([0xF0, 0x43, 0x10, 0x4C, 0x70, 0, 0, 1, 0xF7])
```

書式は `F0 43 1n 4C 70 00 ss pp F7` です。数値は 16 進数で、`n` は機器番号、`ss` はボード番号、`pp` はパートです。パート 1〜16 は `00`〜`0F`、割り当ての解除は `7F` です。パートの受信チャンネルを変更しても割り当てはそのパートに残ります。

- 1 台の [PLG100-VL](https://data.yamaha.com/files/download/other_assets/7/321047/PLG100VLE.pdf#page=6) は後から弾いた音を優先する単音の音源です。NeiroKit では複数の VL を使う曲に合わせ、`ss` の `00`〜`07` を 8 台分として扱います。同じ番号の再指定は移動です。同じパートに 3 台を割り当てると、そのパートの VL 音色で 3 音まで和音を作れます。モノ指定なら 1 音です。
- ボード数と、SF2 の再生に使うサンプルの数は別です。左右に分かれたサンプルや複数のレイヤーを同時に鳴らしても、1 回の打鍵として数えます。ホストが指定する `polyphony` はサンプルごとの上限です。
- 発音数を超えたら、ペダルで保留中を含めた演奏中の音を余韻より優先し、同じ条件の中では新しい音を残します。外れた音は最大 5 ms かけて消音します。演奏中に台数を減らしたときも同じ処理をします。台数の合算と消音の時間は NeiroKit の近似です。
- 割り当てを受けていないパートと、最後のボードを解除した後の新しい打鍵では、従来どおり SF2 の音色を使えます。割り当ては XG System On、All Parameters Reset、ホストのリセット、他のモードへの変更で消去します。XGlite には適用しません。
- VL の代用に使う SF2 音色にも発音数を適用します。同じ音色を通常の XG パートから選んだときには適用しません。VL と通常の音を切り替えたときは、同じ SF2 音色でも前の発音の制御を引き継ぎません。

#### VL のモノ演奏で前の鍵に戻るとき

[XG の VL 音色をモノに設定](https://jp.yamaha.com/files/download/other_assets/4/316804/VL70mJ1.pdf#page=127)すると、押さえたままの鍵に戻れます。たとえば A3 を押したまま A4 を弾くと、A4 を離した時点で A3 が戻り、A3 を離すと音が止まります。ポリのときは、1 台だけ割り当てていてもこの戻りは起きません。

```swift
// XG モードのパート 1。フルートはバンク 0 の PC 73 で代用できます。
synth.send([0xB0, 0, 97, 32, 113, 0xC0, 73, 0xB0, 126, 0])
synth.send([0x90, 57, 82])    // A3
// 演奏の時間に合わせて、以下を順に送ります。
synth.send([0x90, 69, 116])   // A4
synth.send([0x80, 69, 0])     // A3 に戻る
synth.send([0x80, 57, 0])     // A3 も離す
```

- 同じパートで押したままの鍵のうち、直近の弾ける鍵を選びます。まだ離していない同じ鍵を弾き直した場合は最後の打鍵を残します。ペダルで音だけが残っている鍵は選びません。
- 戻る音には元の打鍵の強さと、離鍵を受けた時点の音域とベロシティ設定を使います。CC65 がオンでレガートの条件を満たす場合、元の鍵に向かって音程を変えます。条件を満たさないときは新しい発音として扱います。ベロシティや音のつなぎ方は SF2 での近似です。
- 音色や受信先の切り替え、モノ／ポリの変更、一括消音、リセット、接続のタイムアウトなどで、押した順の記録を消します。状態の復元時も同様です。演奏中の鍵の記録は最大 128 鍵分をパートごとに初期化時に用意します。

### XGlite

XGlite は受信する機種によって収録音色が異なります。XG System On だけでは機種を特定できません。NeiroPlayer の音色設定、Swift の `MIDIConfiguration(profile: .xgLite)`、C の `NEIRO_XG_LITE` または `NEIRO_XG_LITE_EXTENDED`、CLI の `--profile xgLite` または `--profile xgLiteExtended` で指定します。

| プロファイル | 通常音色 | 効果音 | ドラムキット | 効果音キット |
|---|---:|---:|---:|---:|
| [PSR-E373 の音色表](https://data.yamaha.com/files/download/other_assets/3/1334923/psre373_en_om_c0.pdf#page=71) に基づく `xgLite` | 298 | 41 | 11 | 11 |
| [PSR-E473 の音色表](https://data.yamaha.com/files/download/other_assets/4/1544204/psre473_en_fr_es_de_ja_dl_b0.pdf#page=7) に基づく `xgLiteExtended` | 417 | 41 | 15 | 13 |

- 通常音色の LSB 0 では、別の表に掲載された基本音色を含めて GM の128プログラムを選べます。上の表は XGlite 欄とキット欄の件数です。キットの集合には両機種で入れ替わる番号があります。
- パネル欄に載ったバリエーションのうち、MSB 0 で通常の XG と同じアドレスを持つものも受信します。[PSR-E373](https://data.yamaha.com/files/download/other_assets/3/1334923/psre373_en_om_c0.pdf#page=68) は 11 件、[PSR-E473](https://data.yamaha.com/files/download/other_assets/4/1544204/psre473_en_fr_es_de_ja_dl_b0.pdf#page=3) は 13 件です。両機種とも、大正琴の表記は MSB 0、LSB 96、プログラム 108 です。MIDI で送る PC は 1 を引いて 107 です。SF2 にない場合は GM の琴に戻ります。[独立した楽器を追加する例](Host.md#別の番号に追加する)も参照してください。
- [PSR-E473 のパネル欄](https://data.yamaha.com/files/download/other_assets/4/1544204/psre473_en_fr_es_de_ja_dl_b0.pdf#page=6)の篳篥（0 / 97 / 111、0 始まり）のように、片方だけが受信する番号もあります。パネル専用バンクや番号が記載されていない重ね音色を追加する場合は、個別に割り当てを指定してください。
- バンクやプログラムの欠番には上記の XG と同じ代替規則を使います。一般の SF2 でも各機種の音色番号を照合します。`mappings` の `map` に選択中のプロファイルを指定すると、その割り当てが先になります。アドレスが有効でも実際の音色は手元の SF2 に依存します。
- 受信は両方とも [PSR-E373 MIDI Reference](https://data.yamaha.com/files/download/other_assets/4/1331764/psre373_en_fr_es_de_ja_mr_a0.pdf#page=2)  と [PSR-E473 Data List](https://data.yamaha.com/files/download/other_assets/4/1544204/psre473_en_fr_es_de_ja_dl_b0.pdf#page=36) の受信チャートを基準としています。ポートごとに16チャンネルです。既定で10チャンネルはドラムです。XGlite ではこのパートもバンク選択を受け付けます。
- CC0・1・5〜7・10・11・32・38・64・65・71〜74・82〜84・91・93・96・97・100・101、チャンネルモードを受信します。CC82・83 の発音への影響は SF2 のモジュレーターに依存します。CC126・127 は即時消音です。アフタータッチ、NRPN、CC94、XG 専用のパート編集、Variation 設定は無視します。Local Control に相当する内蔵鍵盤はありません。
- XGlite で GM System On を受けると、調律と音色表を維持して音量・パート・効果を初期化します。XG System On は設定した XGlite の音色表に戻ります。Master Volume は MSB を使います。Yamaha Master Tuning (`F0 43 1n 27 30 00 00 mm ll cc F7`) は [ヤマハの換算式](https://data.yamaha.com/files/download/other_assets/0/318130/QY100E2.pdf#page=49) を使い、`mm` と `ll` の下位4ビットを連結した値128を中心に調律します。
- リバーブとコーラスのタイプはPSR-E373 の3ページと PSR-E473 の35ページの表に従います。該当する LSB がない場合は最寄りの値、同距離なら小さい方を選びます。DSP は NeiroKit の近似です。鍵盤のパネル専用音色、自動伴奏、機種固有の奏法は含みません。

## 割り当てと確認

[設定例](../Examples/Mappings/Custom.json) は `sc55Map` の `8 / 1 / 3` を SF2 の `0:3` に、XG 通常音色の `0 / 64 / 33` を `0:33` に割り当て、XG 効果音の `64 / 0 / 2` を無音にします。**音源が 0:3 と 0:33 を収録している場合の例**です。組み込みの判定を試すときは `--map` を省略します。

```sh
swift run -c release neiro resolve /path/to/bank.sf2 8 1 3 --profile sc88Pro
swift run -c release neiro resolve /path/to/bank.sf2 0 64 33 --profile xg
swift run -c release neiro resolve /path/to/bank.sf2 64 0 33 --profile xg
swift run -c release neiro resolve /path/to/bank.sf2 0 0 25 --channel 10 --profile sc88
swift run -c release neiro resolve /path/to/bank.sf2 0 64 33 --profile xg --map Examples/Mappings/Custom.json
```

`resolve` は起動直後のチャンネルに CC0、CC32、PC を送り、要求と実際の選択結果を表示します。`--channel` は 1〜16、既定は `mt32` が 2、ほかは 1 です。直前の演奏に依存する選択を調べるには、同じシンセへ連続して MIDI を送ります。`probe`、`play`、`render` でも設定を使えます。`--profile` は JSON の初期モードだけを上書きします。

- `profile` の既定は `automatic`。`deviceNumber` は 0〜15 で、GS の DT1 と XG のパラメーター変更では機器 ID `10`〜`1F`、XG の一括転送では `00`〜`0F` に対応します。初期値は 0 です。
- `mappings` 内の各規則は有効な `map`、`kind`、`variation`、`program` の組に一致します。`automatic` は初期化前の自動モード用で、全モードを対象にする指定ではありません。
- `kind` の既定は `melodic`。`variation` の既定は 0、GS は CC0、GM2 通常音色と XG 通常音色・効果音・VL 音色は CC32 です。GM1、MT-32、各キットは 0 固定です。`program` と `variation` の範囲は 0〜127 です。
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

## ノートごとの確認

`SoundFont.hasRegion` は SF2 に書かれた鍵域とベロシティ範囲をそのまま調べます。`Synthesizer.noteTarget` と C の `neiro_synth_note_target` は、現在のパート設定と鍵の変換を適用した検索結果を返します。受信チャンネルを変更した場合は転送先のパートを指定します。

```swift
if let hit = synth.noteTarget(key: 37, velocity: 100, channel: 0) {
    print(hit.preset.bank, hit.preset.program, hit.key, hit.velocity)
}
```

この照会では発音も状態変更もしません。キーは 0〜127、ベロシティは 1〜127 です。該当する領域がなければ Swift は `nil`、C は 0 を返します。返す値は各 SF2 レイヤーでキーやベロシティを固定する前の値です。音量や同時発音数、波形の無音区間までは判定しません。

### 旋律の鍵域を広げる

ピッコロなど、SF2 に低い音や高い音が収録されていない楽器を演奏するための設定です。既定はオフです。NeiroPlayer の「MIDI 音色設定」で「旋律音色の音域を拡張」を選ぶか、Swift の `MIDIConfiguration.extendMelodicRange` を `true` にします。CLI は `--extend-range`、C は `neiro_synth_configure_options` の `NEIRO_EXTEND_MELODIC_RANGE` です。

打鍵したノートが音域全体の外側にある場合、端の鍵のサンプルを本来の音程で鳴らします。`noteTarget` ではサンプルを選ぶ鍵が分かります。例えば上限が 85 でノート 90 を弾くと、鍵 85 のサンプルを 5 半音上で鳴らします。離鍵は 90 のままです。移調が大きいほど本来の楽器とは音質が変わります。

- 通常音色とバンク 0 に割り当てた VL が対象です。通常音色の PC 120〜127、打楽器、効果音、SG、MT-32、SF2 の直接指定には適用しません。
- 対象の端にキー固定や 100 セント以外のスケールチューニングの層がある場合、その側を広げません。単鍵の音色、音域内の欠落、ベロシティの空白は埋めません。パート側の鍵域とベロシティの指定も維持します。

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
| GS | System Mode Set、GS Reset、DT1 の機器 ID・サイズ・チェックサム、マップ選択、入力の変更、受信スイッチ、音量・パン・移調・スケール調律、リズムマップ 1／2、ドラムパラメーター、[6 種のコントローラー](#gs-のパートごとのコントローラー) |
| XG | XG System On、システムとマルチパートの主要な設定、受信スイッチ、鍵域・ベロシティ範囲、CC71〜74、DrumS1〜4 のパラメーターと初期化 |
| イコライザー | GS のパート選択式2バンド EQ、XG のマスター5バンド EQ とパート別・ドラムキー別の2バンド EQ |
| エフェクト | CC91 リバーブ、CC93 コーラス、GS の CC94 ディレイ（Mode 2 と初代 SC-55 は除く）、[GS の残響と送り](#gs-のリバーブとコーラスとディレイ)、[SC-88Pro の挿入 64 種類](#gs-の挿入エフェクト)、[XG の 5 ブロック](#xg-のエフェクト) |

XG の初期ドラムは [MU80 の Multi モード](https://data.yamaha.com/files/download/other_assets/8/320948/MU80E1.pdf#page=64) に合わせ、A10 を DrumS1、B10 を DrumS3 とします。同じセットアップを選ぶパートで音色とキーごとの設定を共有します。プログラムチェンジを受理すると、同じキットを選び直した場合もそのセットアップの編集内容を初期化します。未定義のキットを無視した場合や別のパートを参加させただけの場合は編集内容を保ちます。パートの音量、パン、次の音色選択に使うバンク指定は独立しています。通常の DRUM モードではドラム NRPN を適用しません。

[MU100 のドラム設定](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=50)の `3n rr 60` と `3n rr 61` で、打鍵の強さに応じた音程とローパスのカットオフの変化を設定できます。各値は `30`〜`50`（−16〜+16）、`40` で変化なしです。正の値では強く弾くほど高く、負の値では低くなります。パートのベロシティ補正後、SF2 の固定ベロシティが適用される前の値を使います。変化幅は最大ベロシティ・最大感度で音程を 1 半音、カットオフを 4 オクターブとする線形近似です。初期状態では SF2 の設定をそのまま使います。

GS では [初代 SC-55](https://cdn.roland.com/assets/media/pdf/SC-55_OM.pdf#page=70) と [SC-88Pro の各マップ](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=165)の EXC 表示に従って、同じパートで同時に鳴らさない鍵をまとめます。標準キットのハイハットは 42・44・46、オーケストラでは 27・28・29 です。ギロの 73 と 74 は初代では排他、後期の SC-55 マップでは独立です。特殊キットには[別の組み合わせ](../Sources/NeiroEngine/GSDrumGroups.swift)を使います。

割り当てはドラム設定に保存されます。DT1 `41 m3 rr` で鍵 `rr` のグループを変更し、0 で解除できます。`m` は設定 1・2 に対応する 0・1 です。反対側のポートなら `51` を使います。SF2 の `exclusiveClass` は別途有効です。プリセットを直接選択した場合は GS の初期グループを加えません。

XG モードでは [MU100 のドラム表](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=100)に従い、ハイハット（42・44・46）、トライアングル（80・81）、スルド（13・14）、スクラッチ（17・18）をそれぞれグループ 1〜4 とします。[電子ドラムのスクラッチ](#電子ドラムのスクラッチ)では 78・79 番もグループ 4 に加わります。別の音を鳴らしたときに同じグループの音を止めます。DrumS1〜4 の `3n rr 03` で変更、`00 00 7D` で初期化できます。SF2 自体の排他設定は別に働きます。

認識した XG 通常キットと GS 配列からの代替では、ループのない 13〜84 番の音は短いノートでも最後まで鳴らします。26・28・29・71・72・74 番は Note Off を受け、ブラシやロールを鍵の長さで調節できます。ループを持つ波形も音が残らないように Note Off を受けます。曲中の `3n rr 09`（Rcv NOTE OFF）が優先されます。`n` は 0〜3、`rr` は元のキーです。SF2 の直接選択とユーザーの音色規則、XGlite にはこの自動判定を適用しません。

XG の効果音キット 1・2 は通常ドラムとは離鍵の扱いが異なります。XG Format 1.26 のキット別初期値（49〜50 ページ）と [P-515 の効果音表](https://download.yamaha.com/files/tcm%3A39-1204367#page=9) に合わせ、原則として Note Off を受けます。MU50 は仕様書に例外の記載があります。

### ピッチベンドの幅を指定する

RPN 0, 0 のデータエントリーで上下のピッチベンド幅を設定できます。チャンネル 1 を 12 半音に設定し、ラの音を 1 オクターブ上まで上げる例です。数値は MIDI ステータスを除き 10 進数です。

```swift
synth.send([0xb0, 101, 0, 100, 0, 6, 12, 38, 0])
synth.send([0xb0, 101, 127, 100, 127])  // RPN の選択を解除
synth.send([0x90, 69, 110, 0xe0, 127, 127])
```

| 受信中のモード | CC6 の単位と範囲 | CC38 を 50 にしたとき |
| --- | --- | --- |
| モード未指定・GM1 | 0〜127 半音 | 50 セント加算 |
| SC-55・SC-55 マップ・SC-88・SC-88Pro | 0〜24 半音 | 変化なし |
| XG・XGlite・XGlite 拡張 | 0〜127 半音 | 変化なし |
| MT-32 | 0〜24 半音 | 変化なし |

- [MIDI の RPN 一覧](https://midi.org/midi-1-0-control-change-messages)では、上位が半音、下位がセントです。モード未指定と GM1 では、これまでどおり下位を最大 99 セントとして扱います。初期設定が自動でも、GS Reset や XG System On を受信した後は対応するモードの規則を使います。GS Mode 2 ではポートごとに選びます。
- [SC-55](https://cdn.roland.com/assets/media/pdf/SC-55_OM.pdf#page=75)、[SC-88](https://cdn.roland.com/assets/media/pdf/SC-88_OM.pdf#page=127)、[SC-88Pro](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=192) では半音単位です。GS で RPN 0, 2 の粗調整は 40〜88（−24〜+24 半音）を受け付けます。NeiroKit では範囲外の CC6 は前の設定を保ち、増減は上下限で止めます。実機で範囲外の挙動は確認していません。
- [XG 仕様書 1.35](https://jp.yamaha.com/files/download/other_assets/1/321741/spec.pdf#page=14) に合わせ、CC38 は幅に加算しません。[MU100](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=31) は上限が 24 半音です。NeiroKit の XG モードでは仕様書の広い範囲を使います。XGlite 2 種は受信チャートに RPN の詳細がないため、この設定に XG と同じ規則を適用しています。
- 通常の SF2 のベンド経路を使い、ほかに音程を変える指定がなければ、440 Hz に幅 12 半音、下位 50 で上端までベンドすると、GS・XG では 880 Hz、モード未指定・GM1 では約 905.8 Hz です。VL の下向きの幅を指定したときは[専用の設定](#vl-音色の演奏制御)も有効です。
- CC38 は RPN 0, 1 の微調整や、XG の AC1 など別に割り当てた制御に引き続き使えます。MIDI 2.0 の Registered Controller を変換した後も同じ規則です。旧版で保存した端数のあるベンド幅は復元でき、次の幅の設定から新しい規則になります。

#### 細かく調律するとき

RPN 0, 1 は 14 ビットの値です。中心から 1 ステップで 100 / 8192 セント変わります。例えば CC6 を 96、CC38 を 0 にすると +50 セントです。同じ下位バイトを繰り返しても音程は変わりません。NRPN で別のパラメーターを操作した後は、RPN の MSB と LSB を両方送り直します。

CC121 はベンドを中央に戻し、パラメーターの選択を解除します。設定済みのベンド幅と調律は保ちます。[MU100 の MIDI データ形式](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=32)も参照してください。

### GS と XG の音程を Hz 単位でずらす

同じ音色を複数のパートで重ねるとき、片方だけを少しずらすと、うなりを作れます。GS の [Pitch Offset Fine](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=199) と XG の [Detune](https://data.yamaha.com/files/download/other_assets/9/321739/read_aoyama.pdf#page=167) は 0.1 Hz 単位です。RPN 1 の微調整はセント単位で、別に設定できます。

| 設定 | アドレス（16 進） | 範囲 |
| --- | --- | --- |
| GS | `40 1x 17` | −12.0〜+12.0 Hz |
| XG | [`08 pp 09`](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=45) | −12.8〜+12.7 Hz |

値は上位・下位の順で各 4 ビットを 1 バイトずつ送ります。`08 00` は 0 Hz、`08 0A` は +1 Hz、`07 06` は −1 Hz です。XG の `pp` はパート番号です。受信チャンネルを変更した場合もこの番号を使います。

たとえば XG のパート 1 で 440 Hz の音を 1 オクターブ上げ、そこから 1 Hz 高くするには、XG System On の後に次の 2 通を送ります。

```swift
synth.send([0xF0, 0x43, 0x10, 0x4C, 0x08, 0x00, 0x08, 0x4C, 0xF7])
synth.send([0xF0, 0x43, 0x10, 0x4C, 0x08, 0x00, 0x09, 0x08, 0x0A, 0xF7])
```

NeiroKit では、旋律音の移調、マスターとパートの調律、RPN の粗調整と微調整を含めた鍵の周波数を基準にします。上の例で、基準の正弦波は 881 Hz になります。すでに鳴っている音にも反映します。SF2 自体の調律やビブラート、ピッチベンドによって、最終的に聴こえる周波数は変わります。打楽器は従来のキーを基準にします。

[正弦波を使ったテスト](../Tests/NeiroKitTests/FrequencyOffsetTests.swift)では、打鍵後の再調律、受信先の変更、保存状態からの復元も確認できます。

### ポルタメントとノートの引き継ぎ

CC84 は、次の打鍵に引き継ぐノート番号を指定します。同じパートと音色で該当の打鍵が押鍵中かペダルで保留中で、移動先に発音可能なレイヤーがあれば、直近の打鍵のレイヤーをまとめて新しい鍵に移します。サンプルの再生位置とエンベロープを維持し、以前の鍵の Note Off では新しい音を止めません。

- [GS](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=191) は CC5 で設定した時間で移動します。
- [XG](https://jp.yamaha.com/files/download/other_assets/1/321741/spec.pdf#page=10) と XGlite は、CC84 による移動では CC5 と CC65 にかかわらず時間を 0 として扱います。[MU100](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=30) に合わせて、XG では Rcv PORTAMENTO がオフでも CC84 を受け取り、VL 音色の演奏には適用しません。
- [MU100 のドラムパート](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=28)では CC5 と CC65 を受け取りません。通常音色に戻しても、ドラムのときに送った値は反映されません。
- XG のモノ演奏で CC65 をオンにすると、CC84 を送らずに前の鍵を押したまま弾いた場合も、CC5 の時間でつながります。

[SC-88Pro](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=192) と [MU100](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=32) の CC121 の初期化項目を、ポルタメントのスイッチ（CC65）と解釈しています。GS と XG では CC121 でスイッチを切り、次の打鍵を待っていた CC84 を取り消します。移動時間（CC5）と前の鍵は残すので、CC65 を入れ直すと同じ時間で音程が移ります。

### GS で同じ鍵を弾き直したとき

[SC-88Pro の ASSIGN MODE](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=199) は DT1 の `40 1x 14` で指定します。パート番号の並びは他のパート設定と同じです。

| 値 | 動作 |
| --- | --- |
| 0 | Single。前の打鍵を短く消して新しい音を鳴らす |
| 1 | Limited Multi。直前の打鍵と新しい打鍵を重ねる。古い打鍵は最大約 5 ms で消す |
| 2 | Full Multi。同じ鍵にも通常の同時発音数の上限を適用 |

初期値は 1 です。初代 SC-55 と SC-55 マップでは、各ポートのパート 10 だけが 0 です。説明書では 1 で許される重なりの数を定めていないため、NeiroKit では 2 打鍵を残す近似を使います。SF2 の複数レイヤーは一つの打鍵として扱います。ペダルで保留された音や減衰中の音も数えます。モノ指定、打楽器の排他グループ、SF2 の排他設定は別に処理されます。

### 同時発音数と予約

`polyphony` は SF2 のレイヤー数の上限です。例えば 1 鍵で 2 レイヤー鳴る音色は 2 枠を使います。空きがある間は、他のパートの予約分も使えます。枠を使い切ったときだけ、発音中の数が予約を超えたパートから音を選びます。同じパートでの弾き直しも、予約を維持できれば対象です。

- **XG** は [MU100 の Element Reserve](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=47) を使います。`08 nn 00` は各 0〜64、全 32 パートの合計は 64 までです。A10・B10 は 0、それ以外は 2 から始まります。ほかのパートから移すときは、先にそのパートを減らします。一括設定でも合計が上限を超えると、そのパートのブロック全体を受け付けません。
- **初代 SC-55** は [Partial Reserve](https://cdn.roland.com/assets/media/pdf/SC-55_OM.pdf#page=79) を使います。DT1 `40 01 10` に、10、1〜9、11〜16 の順で 16 バイトをまとめて送ります。別グループは `50 01 10` です。各グループの合計は 24 までで、初期値はパート 1 に 6、2〜10 に各 2、11〜16 に 0 です。自動判定の未確定時もこの DT1 を受け取れます。後期機の `sc55Map` には適用しません。

消音候補では離鍵してリリース中の音から選び、初代 SC-55 では [10、1〜9、11〜16 の優先順](https://cdn.roland.com/assets/media/pdf/SC-55_OM.pdf#page=40)で下位のパートを先に消します。同順位なら古い音からです。ホストが選んだ枠数を、発音中のパートと新たに弾くパートの予約合計が上回る場合は、保護できない分にも同じ選択順を用います。予約を守れる場合に、全枠が保護されていれば新しいレイヤーを見送ります。入力パートの変更や音色に含まれるレイヤー数の違いで、実機と残る音が異なることがあります。

### GS のパートごとのコントローラー

[SC-88Pro の MIDI インプリメンテーション](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=199)に従い、GS モードではパートごとに 6 種類の入力を 11 種類の制御先に送れます。各設定に 1 バイトの DT1 を送ります。受信ポート側は `40 2x`、反対側は `50 2x` で、`x` はパート 10 が 0、1〜9 が 1〜9、11〜16 が A〜F です。

| 第 3 アドレスの上位桁 | 入力 |
| --- | --- |
| `0`、`1` | モジュレーションホイール、ピッチベンド |
| `2`、`3` | チャンネルプレッシャー、キーごとのプレッシャー |
| `4`、`5` | CC1、CC2。`40 1x 1F` と `40 1x 20` でそれぞれコントロール番号 0〜95 を指定。初期値は 16 と 17 |

| 下位桁 | 制御先と範囲 |
| --- | --- |
| `0` | 音程 ±24 半音。ベンドのみ 0〜24 半音で RPN 0 と共有 |
| `1`、`2` | フィルターのカットオフ ±9,600 セント、振幅 ±100% |
| `3`、`7` | LFO 1、2 の速さの変化量 ±10 Hz |
| `4`、`8` | それぞれの音程変化の深さ 0〜600 セント |
| `5`、`9` | それぞれのカットオフ変化の深さ 0〜2,400 セント |
| `6`、`A` | それぞれの振幅変化の深さ 0〜100% |

たとえばパート 1 のチャンネルプレッシャーを最大で 1 オクターブ上げる設定は `F0 41 10 42 12 40 21 20 4C 33 F7` です。`CC1` は割り当て可能な入力名で、MIDI CC 番号 1 のホイールとは独立しています。CC121 は演奏中の値をリセットし、制御先と深さを残します。GS Reset は設定も初期化します。

初代 `sc55` とプロファイル未確定の `automatic` では、[Roland のレイヤー演奏例](https://cdn.roland.com/assets/media/pdf/SoundCanvas_MIDI_Depths.pdf#page=5)のように、同じ入力の連続する制御先を一度に指定できます。例えばパート 2 の `40 22 02` に `7F 40 00` を送ると、ホイールから音量への変化を最大にし、LFO 1 の速度を中央、音程の変化を 0 にします。互換性のため、`40 1x 1F` からの CC 番号 2 バイトにも対応します。未使用アドレスをまたぐ場合や範囲外の値がある場合は、メッセージ全体を無視します。自動判定で GS Reset を受けた後の SC-88Pro などでは、[項目ごとの長さ](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=193)に従って 1 バイトずつ送ります。

初期設定ではホイールのビブラートは最大 10 セント、プレッシャーによる変化は 0 です。SF2 独自のモジュレーターは別途働きます。LFO 1 は SF2 のビブラート用、LFO 2 は変調用の発振器で近似します。中間の変化量、音色ごとの揺れ方やフィルターの応答には実機との差があります。[各経路の検証](../Tests/NeiroKitTests/GSControllerTests.swift)は合成した音で行えます。

### XG のピッチエンベロープ

[MU100 のマルチパート設定](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=47)と [XG の解説](https://data.yamaha.com/files/download/other_assets/9/321739/read_aoyama.pdf#page=156)に合わせて、`08 nn 69` に発音直後の音程、`6A` に元の音程に戻る時間、`6B` に離鍵後の目標音程、`6C` にそこまでの時間を送ります。いずれも初期値は `40` で、プラス方向は音程が高く、時間が長くなります。たとえばパート 1 に `F0 43 10 4C 08 00 69 60 F7`、`F0 43 10 4C 08 00 6A 68 F7` を送ると、次に弾く音が高い音から本来の高さに戻ります。

NeiroKit では音程を 1 段あたり 37.5 セント、時間を中央で 40 ms、10 段で 2 倍と近似しています。機種や音色ごとの換算曲線には差があります。発音時の設定は SF2 の初期遅延が終わる時点から効き、ペダルで保留した離鍵は実際に解放したときの設定を使います。変化の途中で離鍵しても、その時点の音程から移ります。音量のエンベロープが先に終われば、そこで音も止まります。ドラムと XGlite は対象外です。

### XG の一括転送

XG モードで [XG Native Bulk Dump](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=36) を受信します。`F0 43 0n 4C` の後に、データ長 2 バイト、アドレス 3 バイト、データ、チェックサム、`F7` が続きます。データ長からチェックサムまでの和の下位 7 ビットが 0 で、開始位置と長さが一致するブロックだけを処理します。1 通ごとに、次の表のうち個別のパラメーター変更にも対応している設定を反映します。

| [MU100 のアドレス](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=39)（16 進） | データ長（バイト、10 進） | 対象 |
| --- | ---: | --- |
| `00 00 00` | 7 | 調律、音量、減衰、移調 |
| `02 01 00`、`02 01 20`、`02 01 40` | 14、15、33 | リバーブ、コーラス、Variation |
| `02 01 10`、`02 01 30`、`02 01 70` | 各 6 | リバーブ、コーラス、Variation のパラメーター 11〜16 |
| `03 nn 00`、`03 nn 20`、`03 nn 30` | 18、6、20 | 挿入 1・2 の基本設定、追加パラメーター、ディレイ用の 2 バイト単位の設定 |
| `02 40 00` | 21 | 5バンド EQ |
| `08 nn 00`、`08 nn 30` | 41、63 | パート 1〜32 の発音数予約、音色、入力、調律、受信スイッチなど |
| `08 nn 70`、`08 nn 74`、`0A nn 20` | 4、12、2 | パートの 2 バンド EQ、ハイパスと VL のベンド下端、フィルターの深さ |
| `09 pp 00` | 23 | [VL パート 1〜16 の制御元と深さ](#vl-音色の演奏制御) |
| `3n rr 00` | 16 | DrumS1〜4 のキー 13〜91 |
| `3n rr 20`、`3n rr 50`、`3n rr 60` | 14、2、2 | キー別の EQ、ハイパス、音程とカットオフのベロシティ感度 |

XGlite には適用しません。機種固有の波形や物理モデル用データの取り込み、ダンプの送信、要求への応答は行いません。

### イコライザー

- GS の `40 02 00`〜`03` は低域周波数、低域ゲイン、高域周波数、高域ゲインの順です。200／400 Hz と 3／6 kHz のシェルフを ±12 dB で設定できます。パートの直接音は `40 4x 20`、挿入エフェクトの出力は `40 03 1F` で個別に切り替えます。初期値はオンです。初代 SC-55 と Mode 2 では使えません。[SC-88Pro の信号経路](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=47)
- XG の `02 40 00` は5種類のプリセットです。タイプを変更すると5バンドすべてを再設定します。`01`・`05`・`09`・`0D`・`11` が各ゲイン、続く2バイトが周波数と Q、`04`・`14` は両端のシェルフとピーキングの切り替えです。値は各アドレスに1バイトずつ指定します。エフェクトを含む出力全体に適用します。[MU80 のパラメーター表](https://data.yamaha.com/files/download/other_assets/9/320949/MU80E2.pdf#page=15) と [プリセットの周波数](https://data.yamaha.com/files/download/other_assets/8/320948/MU80E1.pdf#page=97) を参照しています。Flat 以外の既定ゲインは NeiroKit の近似値です。
- GS と XG マスターのフィルターは [双一次変換](https://www.w3.org/TR/audio-eq-cookbook/) によるステレオの2次セクションで、サンプルレートに応じて係数を決めます。ゲインがすべて 0 dB のときはフィルターを通しません。

#### XG のパートとドラムの音質調整

[MU100 のパート設定](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=48)と[ドラム設定](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=50)には、低域と高域の EQ とハイパスフィルターがあります。SysEx は 16 進、NRPN は MSB・LSB の順に 10 進で示します。`rr` は元のキー番号です。通常パートの NRPN は MSB が 1、ドラムの NRPN は LSB がキー番号です。

| パラメーター | パート | DrumS1〜4 | NRPN パート／ドラム |
| --- | --- | --- | --- |
| 低域ゲイン | `08 nn 72` | `3n rr 20` | 1・48 ／ 48・rr |
| 高域ゲイン | `08 nn 73` | `3n rr 21` | 1・49 ／ 49・rr |
| 低域周波数 | `08 nn 76` | `3n rr 24` | 1・52 ／ 52・rr |
| 高域周波数 | `08 nn 77` | `3n rr 25` | 1・53 ／ 53・rr |
| ハイパス | `0A nn 20` | `3n rr 50` | 1・36 ／ 36・rr |

ゲインは `40` が 0 dB、両端が ±12 dB です。低域は 32 Hz〜2 kHz、高域は 500 Hz〜16 kHz で、既定は 80 Hz と 10 kHz です。SF2 のレイヤーごとにパンやエフェクトへの送りより前に処理します。ハイパスの基準周波数は SF2 にないため、`40` 以下は素通し、`41`〜`7F` は約 20 Hz〜20 kHz と近似します。設定を共有する場合も、フィルターの履歴は発音ごとに独立しています。[試験例](../Tests/NeiroKitTests/XGVoiceEQTests.swift)

### GS のリバーブとコーラスとディレイ

CC91・93・94 は各パートからの送り量です。GS DT1 `40 01 xx` は各エフェクトの設定で、同じモジュールを使う全パートに働きます。アドレスとデータは 16 進です。値は 1 回につき 1 バイト指定します。

| `xx` | 設定 |
| --- | --- |
| `30`・`31` | リバーブのマクロ・キャラクター。`00`〜`02` はルーム、`03`・`04` はホール、`05` はプレート、`06` はディレイ、`07` は左右交互のディレイ |
| `32`・`39`・`51` | リバーブ・コーラス・ディレイの入力ローパス。`00` は通過、`01`〜`07` は値を上げるほど高域を抑える |
| `33`〜`35` | リバーブの出力レベル・時間・反復量。反復量はキャラクター `06`・`07` に使用 |
| `36` | リバーブからコーラスへの送り。初代 SC-55 と自動モードで受信 |
| `37` | リバーブに入る前の遅延。`00`〜`7F` が 0〜127 ms |
| `38`・`3A`〜`3E` | コーラスのマクロ `00`〜`07` と、レベル・反復量・遅延・変調速度・深さ |
| `3F`・`40` | コーラスからリバーブ・ディレイへの送り |
| `50`・`52`〜`54` | ディレイのマクロ `00`〜`09` と、中央の時間・左と右の時間比 |
| `55`〜`5A` | 中央・左・右・全体のレベル、反復量、リバーブへの送り |

[SC-88Pro](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=54) の `37`、`40` とディレイ専用の `50`〜`5A` は初代 SC-55 とデュアルモードでは使えません。リバーブのディレイはどちらでも CC91 で鳴ります。[初代 SC-55](https://cdn.roland.com/assets/media/pdf/SC-55_OM.pdf#page=79) で `36` と `3F` を併用するときは、循環して音量が増え続けないよう `36` の実効値を制限します。

マクロを送ると同じ系統のパラメーターをまとめて設定します。`31` なら時間やレベルを保ってキャラクターだけを変更できます。たとえば `F0 41 10 42 12 40 01 37 14 74 F7` は SC-88Pro の初期機器 ID で残響を 20 ms 遅らせます。原音の発音時刻は変わりません。

反射音の配置、マクロごとの値、フィルターと反復の特性は独自の近似です。[試験](../Tests/NeiroKitTests/GSSystemTests.swift)では原音の一致、複数の出力レートでの遅延、左右の反復、ポートの独立性などを確認します。

### GS の挿入エフェクト

`automatic` または `sc88Pro` で SC-88Pro の64種類を選べます。1台分の処理を複数パートで共有します。次の表は GS DT1 のアドレスと値で、すべて16進です。[機器の信号経路](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=47) と [受信アドレス表](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=198) を参照してください。

| アドレス | データと効果 |
| --- | --- |
| `40 4x 22` | `01` で対象パートに追加、`00` で解除。x が 0 のときはパート 10 |
| `40 03 00` | タイプを2バイトで指定し、そのタイプのパラメーターと処理履歴を初期化。[設定済みの `40 00`〜`40 3F`](#gs-のユーザー音色とエフェクト) はユーザーエフェクトを呼び出します。`00 00` や未定義のタイプはバイパス |
| `40 03 03`〜`16` | タイプごとのパラメーターを1バイトずつ設定。`16` は出力レベル |
| `40 03 17`〜`19` | リバーブ、コーラス、ディレイへの送り。対象パートの個別の送りを置き換える |
| `40 03 1B`、`1D` | 制御元 1、2。`00` はオフ、`01`〜`5F` は CC1〜95、`60` はチャンネルプレッシャー、`61` はピッチベンド |
| `40 03 1C`、`1E` | 制御の深さ。`40` が中立。対象はタイプごとに決まる |
| `40 03 1F` | 出力の EQ を `01` でオン、`00` でオフ |

パートの割り当て、送り、制御元と深さ、EQ スイッチはタイプ変更をまたいで保持します。Mode 2 ではグループ A のみで使え、ディレイへの送りと EQ は使えません。モノラル入力のタイプでは、各パートの左右の位置を取り除いてから合成します。Lo-Fi 2 はノイズを設定してパートを割り当てると、ノートがない間も音が出ます。

| タイプ | 件数 | 主な処理 |
| --- | ---: | --- |
| `01 00`〜`01 03`、`01 10`〜`01 11` | 6 | EQ、スペクトラム、エンハンサー、母音、歪み |
| `01 20`〜`01 26`、`01 30`〜`01 31` | 9 | フェイザー、ワウ、ロータリー、フランジャー、トレモロ、パン、コンプレッサー、リミッター |
| `01 40`〜`01 44` | 5 | コーラス、Space D |
| `01 50`〜`01 57` | 8 | ディレイ、リバーブ、Gate Reverb |
| `01 60`〜`01 61`、`01 70`〜`01 73` | 6 | ピッチシフター、立体定位、Lo-Fi |
| `02 00`〜`02 0B`、`03 00` | 13 | 直列の複合エフェクト、Rotary Multi |
| `04 00`〜`04 06`、`05 00` | 8 | ギター、ベース、エレクトリックピアノ、鍵盤用の複合エフェクト |
| `11 00`〜`11 08` | 9 | 左右独立の並列エフェクト |

[パラメーター一覧](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=178)、[時間などの換算表](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=184)、[コントローラーの説明](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=95) をもとにしています。`60` と `61` は説明の並びから上記のように解釈しました。Rotary Multi は [本文の `03 00`](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=79) と [一覧の `02 0C`](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=182) の両方を受け付けます。件数には1回だけ含めています。

音響処理は独自の近似です。たとえば `01 56` の Gate Reverb には32本の反射音を、立体定位には左右の時間差やレベル差を使います。機種特有の歪み、スピーカーの指向性、定位、ノイズ成分、初期値や操作の効き方は実機と異なります。[全タイプのテスト](../Tests/NeiroKitTests/GSProgramsTests.swift) では出力、レベル 0 での消音、設定の保存・復元、バッファを分けたときの波形を検査しています。

ディレイ、ピッチシフターで短い周期と大きなフィードバックを組み合わせると、同じ波形が重なって音量が急に上がります。NeiroKit では [フィードバック内の非線形処理](https://dsprelated.com/freebooks/pasp/Stability_Nonlinear_Feedback_Loops.html) を参考に、再び入力へ戻す量がフルスケールを超えた場合に限り、左右共通のゲインで 1.25 に近づくように抑えます。原音や最初の反射音にはこの処理を加えません。最終的な混合音や EQ を通した音は 1 を超える場合があります。アプリでは [出力レベル](Host.md#レベルを決める) を調整してください。

#### Swift でパート 1 にロータリーをかける

```swift
let synth = try Synthesizer(soundFont: font, configuration: .init(profile: .sc88Pro))
func gs(_ addressAndData: [UInt8]) {
    let checksum = (0 &- addressAndData.reduce(0, &+)) & 0x7F
    synth.send([0xF0, 0x41, 0x10, 0x42, 0x12] + addressAndData + [checksum, 0xF7])
}
gs([0x40, 0x41, 0x22, 1])
gs([0x40, 0x03, 0, 0x01, 0x22])
gs([0x40, 0x03, 0x1B, 1])       // CC1 で速度を制御
gs([0x40, 0x03, 0x1C, 0x7F])
synth.send([0xC0, 16, 0xB0, 1, 127, 0x90, 60, 100])
let pcm = synth.render(frames: 48_000)
synth.send([0x80, 60, 0])
```

### XG のエフェクト

[MU100 の一覧](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=4) を基準にしています。表の件数は MSB と LSB の組み合わせで、NO EFFECT と THRU を除きます。[選択テスト](../Tests/NeiroKitTests/XGProgramsTests.swift) では全 182 通りを個別に MIDI で選び、左右の入力レベルが異なる音に作用することを検査します。複数の機能が同じ処理を共有します。実機との音響的な一致は検証していません。

| ブロック | 種類 | タイプのアドレス（16進） | 使い方 |
| --- | ---: | --- | --- |
| Reverb | 12 | `02 01 00` | CC91。ホール、ルーム、ステージ、プレート、White Room、Tunnel、Canyon、Basement |
| Chorus | 14 | `02 01 20` | CC93。コーラス、セレステ、フランジャー、シンフォニック、アンサンブルデチューン、フェイザー |
| Variation | 70 | `02 01 40` | CC94 を使う System 接続か、1 パートの Insertion 接続。初期状態は後者でパート未指定 |
| Insertion 1、2 | 各 43 | `03 00 00`、`03 01 00` | 各ブロックを 1 パートに設定。`03 nn 0C` でパートを選択 |

同じパートに重ねた場合は Insertion 1、Insertion 2、挿入接続の Variation の順で処理します。パート番号 `00`〜`1F` は A1〜B16、`7F` は未指定です。レイヤーを合成してから歪みやコンプレッサーをかけます。処理後の共有信号には、発音中の各レイヤーのゲインで重み付けした送り量を使用します。SF2 側で送りがある場合、CC91 や CC93 が 0 でも残響が生じます。

- `02 01 5A` の `00` が挿入、`01` が System です。挿入では `02 01 5B` でパートを選び、対応するタイプではパラメーター 10 で原音とのバランスを変えます。System では CC94 の信号を処理し、リターン、パン、リバーブとコーラスへの送りを `02 01 56`〜`59` で調整します。Chorus から Reverb へは `02 01 2E` を使います。
- [MU100 の CC94](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=30) は System のときだけ受け取ります。たとえば初期状態でパート 1 に `B0 5E 40` を送り、その後 `F0 43 10 4C 02 01 5A 01 F7` で System に切り替えても、送り量は 0 のままです。順番を逆にすれば 64 になります。同じ時刻でも受信順に処理します。挿入中の CC94 は以前の値を上書きしません。SysEx でパートの送り量（`08 nn 14`）を直接設定することはできます。
- 挿入先を指定する [Variation](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=41) の `02 01 5B` と、[Insertion 1](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=42)・[Insertion 2](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=43) の `03 nn 0C` は、`00`〜`1F` が MIDI パート 1〜32、`40` と `41` が外部入力 AD1 と AD2、`7F` がオフです。外部入力に切り替えると、直前の MIDI パートからエフェクトが外れます。指定先を保存しますが、外部の音声は取り込みません。Variation が System のときは CC94 の送りが引き続き有効です。
- タイプを指定するとパラメーターが初期化されます。未定義の LSB ではそのブロックの LSB 0 に戻ります。Variation で行全体が未定義の場合、MSB `00`〜`3F` は System では無音、挿入では通過です。`40`〜`7F` はどちらでも通過です。[MU100 の選択表](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=7) を参照してください。
- Variation のパラメーター 1〜10 は `02 01 42`〜`54` の偶数アドレスに上位、下位の順で 7 ビットずつ送ります。挿入 1・2 ではディレイ 4 種（MSB `05`〜`08`）に `03 nn 30`〜`42` の偶数アドレスを使い、ほかのタイプには `03 nn 02`〜`0B` に各 1 バイトを送ります。パラメーター 11〜16 は Variation が `02 01 70`〜`75`、挿入が `03 nn 20`〜`25` です。
- 演奏中の操作はモジュレーション、ベンド、チャンネルプレッシャー、AC1、AC2 の順で深さを設定します。Variation は `02 01 5C`〜`60`、挿入は `03 nn 0D`〜`11` です。初期値 `40` は効果なしです。操作対象はタイプごとに異なります。
- パート単位では上の 5 入力とポリフォニックキープレッシャーを、音程、カットオフ、振幅、音程・フィルター・音量の LFO 深さに割り当てられます。`08 nn 1D`〜`28` と `08 nn 4D`〜`66` を使います。AC1 と AC2 の既定は CC16 と CC17 です。XG 初期状態ではチャンネルプレッシャーによるビブラートはオフです。音源のモジュレーターによる制御は独立して働きます。

#### GS と XG のピッチ変換

GS の `01 60`、`01 61`、Keyboard Multi の `05 00`、XG Variation の [Pitch Change](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=18) は、過去の入力を異なる速度で読み出します。2つの読み出し位置を切り替えるときは、[波形の類似度を使う手法](https://audiolabs-erlangen.de/media/pages/resources/MIR/PCD_AudioLabs/3ad3c07ecd-1723702917/2016_DriedgerMueller_TSMOverview_AppliedSciences_ePrint.pdf#page=7) を参考に、重なりの大きい位置を SIMD で探して音の打ち消しを抑えます。

単独で使うときは、新しく鳴ったボイスの立ち上がりを分け、先に鳴っていた音の位相合わせによる遅れを抑えます。先読みはしません。設定したプリディレイや SF2 のアタック時間は残ります。XG の挿入と直列につないだ場合や Ensemble Detune では、この立ち上がりの分離を行いません。打楽器や複雑な和音では音色が変わることがあります。[ピッチとタイミングのテスト](../Tests/NeiroKitTests/PitchShifterTests.swift) も参照してください。

#### Swift でオルガンに回転効果をかける

```swift
let synth = try Synthesizer(soundFont: font, configuration: MIDIConfiguration(profile: .xg))
synth.send([0xF0, 0x43, 0x10, 0x4C, 2, 1, 0x40, 0x56, 0, 0xF7]) // 2Way Rotary
synth.send([0xF0, 0x43, 0x10, 0x4C, 2, 1, 0x5B, 0, 0xF7])       // A1
synth.send([0xF0, 0x43, 0x10, 0x4C, 2, 1, 0x5F, 108, 0xF7])     // AC1 で回転速度を制御
synth.send([0xC0, 16, 0x90, 60, 100])
let slow = synth.render(frames: 24_000)
synth.send([0xB0, 16, 127])
let fast = synth.render(frames: 24_000)
synth.send([0x80, 60, 0])
```

これはオフライン合成の例です。ライブ入力には[時刻付き SysEx](Live.md#ライブ演奏で-sysex-を送る) を使います。

エフェクト名、パラメーターと範囲は [MU100](https://data.yamaha.com/files/download/other_assets/9/318079/MU100E2.pdf#page=10)、[日本語の用語解説](https://jp.yamaha.com/files/download/other_assets/1/316751/MU100BJ.pdf#page=104)、初期値は [XG 1.35 の表](https://data.yamaha.com/files/download/other_assets/7/321747/efctparamdeflt.pdf) も参照しました。残響の反射経路、変調波形、アンプ、歪み、フィルター、制御の深さは独自の近似です。Talking Modulator の共鳴帯域には[日本語母音の計測例](https://www.nict.go.jp/publication/journal/16/083-084/Journal_Vol16_No083-084_pp077-093.pdf#page=9)を参考にしました。

**互換性の範囲**　発音は SF2 の波形、鍵域とプリセットに依存します。音色名による推定と DSP は NeiroKit 独自の近似です。表にない機種固有の一括転送、双方向の問い合わせ、SC-8850 で追加された GS 挿入エフェクト、XG のマイク入力用ハーモニー、MU100 以降の機種で追加された一部のエフェクトには対応していません。機種の ROM やサンプルは含めていません。

### 実装時の参照資料

[音色番号の定義](../Sources/NeiroEngine/Programs.swift) は有効な番号をビットで表現しています。参照した範囲は [SC-55 の音色表](https://cdn.roland.com/assets/media/pdf/SC-55_OM.pdf#page=68)、[SC-88Pro のマップとドラム表](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=156)、[MU80 の音色と効果音表](https://data.yamaha.com/files/download/other_assets/9/320949/MU80E2.pdf#page=25) です。

受信処理では Roland の [MIDI Implementation](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=190) と [DT1 と各アドレス](https://static.roland.com/assets/media/pdf/SC-88PRO_OM.pdf#page=195)、Yamaha の [MIDI Data Format](https://data.yamaha.com/files/download/other_assets/9/320949/MU80E2.pdf#page=10)、[エフェクト](https://data.yamaha.com/files/download/other_assets/9/320949/MU80E2.pdf#page=15)、[マルチパートとドラム設定](https://data.yamaha.com/files/download/other_assets/9/320949/MU80E2.pdf#page=18) を参照しました。
