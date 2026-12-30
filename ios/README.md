# OilVoice for iPhone

どのアプリの入力欄でも、OilVoice キーボードの「話す」を押して話すと文字が入ります。
認識は Mac 版と同じ Haas-ja-v1.5 の公式 Core ML 版を、iPhone の Neural Engine で動かします。音声も文字も外に送りません。iOS 26 以降で動きます。

## 使い方

1. OilVoice キーボードに切り替えて「**話す**」を押す
2. 初回や待機が切れたあとは OilVoice が開いて録音が始まる。左上の「◀」か、画面の下端を右へスワイプして元のアプリに戻る（話しながら戻ってよい）
3. 「**入力**」を押すと文字が入る。✕ で取り消し
4. そのあと待機している間（既定 5 分、設定で 1〜60 分）は、アプリを切り替えずに「話す」だけで話せる

### なぜ一度アプリが開くのか

iOS のキーボードはマイクを使えず、メモリも少ないので認識モデルを載せられません。録音と認識は OilVoice アプリがバックグラウンドで行い、
キーボードは操作と入力だけを受け持ちます。バックグラウンドのアプリは新しくマイクを開けないので、最初の 1 回だけアプリを前面に出し、
待機中はマイクを開いたままにします（オレンジの点が出ます。話していない間の音は溜めずに捨てます）。
元のアプリへ自動で戻る公開 API はないので、戻る操作は手で行います。

## 自分の iPhone に入れる

要るもの：Xcode 26、CMake、`gem install xcodeproj`、Apple ID（無料のものでも可。無料だと 7 日ごとに入れ直しが必要）

1. Xcode › Settings › Accounts に Apple ID を追加する
2. `ios/Local.xcconfig` を作る（git には入りません）
   ```
   DEVELOPMENT_TEAM = あなたの Team ID
   OILVOICE_BUNDLE_ID = com.example.oilvoice
   ```
3. `make ios` を実行し、`ios/OilVoice.xcodeproj` を開く
4. iPhone をつなぎ、実行先に選んで ▶。速度を見るときは Scheme › Run を Release にする
5. アプリの「使う準備」に沿って、モデルの取得・マイク・キーボードの追加・フルアクセスを済ませる

フルアクセスは、キーボードとアプリの間で操作と文字を受け渡すのに使います。

## TestFlight に上げる

有料の Apple Developer Program のチームを `ios/Local.xcconfig` に書いておきます。同じ版は 2 度上げられないので、
`Resources/Info.plist` の `CFBundleVersion` を上げて `make ios-project` を実行してから、次を行います。

```sh
xcodebuild archive -project ios/OilVoice.xcodeproj -scheme OilVoice -destination 'generic/platform=iOS' \
  -archivePath ios/build/OilVoice.xcarchive -allowProvisioningUpdates
xcodebuild -exportArchive -archivePath ios/build/OilVoice.xcarchive -exportPath ios/build/export \
  -exportOptionsPlist ios/ExportOptions.plist -allowProvisioningUpdates
```

`ExportOptions.plist` は内部テスト専用で上げる設定です。外部の人に配るときは `testFlightInternalTestingOnly` を外します。

## Mac 版との違い

- まだないもの：画面の文字を手がかりにする機能、AI 整形、フォーカスモード、ファイルの文字起こし、「送信して」（キーボードからは送信ボタンを押せない）
- 辞書は別に持つ。Mac 版で書き出した JSON を読み込める
- 認識の動かし方。iOS はバックグラウンドで GPU を使わせないので、次の 2 つから選ぶ（設定 › 認識の方式）

| 方式 | モデル | 使いどころ |
|---|---|---|
| Neural Engine（既定） | 公式の Core ML 版 int8（約 0.67 GB） | 速い。最初の 1 回は、iPhone 向けの変換に 1〜2 分かかる |
| CPU（予備） | Mac 版と同じ GGUF Q4_K（約 0.38 GB） | キーボードから使うと認識に失敗するとき |

バックグラウンドで Neural Engine を使えるかは、Apple の文書に書かれておらず、iOS の版で変わる可能性があります。
「設定 › 速さの記録」に、話した長さ・待ち時間・キーボードからの認識かどうか・失敗の理由が残るので、実機で確かめられます（話した内容は残しません）。

## 中身

| 場所 | 役割 |
|---|---|
| `App/` | 本体アプリ。`DictationSession` が待機・録音・認識を受け持つ |
| `Keyboard/` | キーボード拡張 |
| `Shared/Link.swift` | 両者の受け渡し（App Group の `state.json` と Darwin 通知） |
| `App/HaasRecognizer.swift` | 公式の Core ML 版で認識する（`vendor/Haas-ASR` の Swift パッケージを使う） |
| `App/Licenses.swift` | アプリの「設定 › ライセンス」に出す一覧。使うものを変えたら直す |
| `../Sources/` | 認識・辞書・整形・モデル管理は Mac 版と共有（一覧は `project.rb` の `SHARED`） |

`make ios-test` は、専用のシミュレータで Safari の入力欄に話して入れるまでを通しで試します（先に `make eval-samples` と、Mac 版でのモデルのダウンロードが必要。Core ML 版は最初の 1 回にアプリからダウンロードする）。
`ENGINE=cpu make ios-test` で CPU の方式を試します。Simulator アプリは閉じておいてください（Mac の入力ソースに合わせてキーボードの一覧が書き換わり、試験の途中でキーボードが切り替わるため）。
画面は `ios/build/shots/` に残ります。
