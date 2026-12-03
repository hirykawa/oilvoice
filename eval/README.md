# 精度の評価

実際の音声入力と同じ流れ（マイクの代わりに音声ファイルを流す → 区切りながら認識 → 確定）で認識し、
CER（文字誤り率：正解の文字数に対する、置換・脱落・挿入の数）を出します。
句読点・記号・空白・全角半角・大文字小文字の違いは数えません。AI 整形はかけません。

## 使い方

```sh
make eval-samples      # eval/sentences.tsv から、読み上げ音声を eval/data/ に作る（初回だけ）
make eval              # eval/data/ を評価する
```

結果は画面と `eval/data/results/<日時>.tsv` に出ます。

設定を変えて比べるとき：

```sh
make eval ALPHA=3            # 辞書の強さを変える
make eval GUARD=0            # 語彙ブーストのガードを切る
make eval NO_DICT=1          # 辞書の語彙ブーストを使わない（認識後の置換は残る）
make eval SPEED=1            # 実時間で流す（既定は 4 倍。区切り方がわずかに変わることがある）
make eval EVAL_DIR=~/oilvoice-eval   # 別のフォルダを評価する
```

辞書・量子化・フィラー除去・雑音除去以外の設定は、開発版（OilVoice Dev）の設定をそのまま使います。

## 自分の声を足す

読み上げ音声は機械の声なので、実際の精度はわかりません。自分の声を足すのがおすすめです。
`eval/data/` に、音声ファイル（wav / m4a / aiff / mp3 / flac）と、同じ名前の `.txt`（正解の文）を置くだけです。

```
eval/data/
  slack-01.m4a
  slack-01.txt   ← 「明日の打ち合わせ、15時からでも大丈夫です」
```

QuickTime Player の「新規オーディオ収録」や、ボイスメモで録れます。ふだん使うマイク（AirPods など）で、
ふだん話す内容を録ると、改善の効果が測りやすくなります。`eval/data/` は git に入りません。
