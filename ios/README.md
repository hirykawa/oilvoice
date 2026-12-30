# OilVoice for iPhone

OilVoice キーボードを使える入力欄で、アプリを移動せずに音声入力できます。
iOS 26 以降で、公式の Haas-ja-v1.5 Core ML 版（int8、約 0.67 GB）だけを使います。音声認識は端末内で完結します。

## 使い方

1. 初回は本体の「使う準備」でモデルを取得し、マイクとキーボードのフルアクセスを許可します。旧版から更新したときも一度本体を開いてください。取得済みの Core ML モデルを本体とキーボードの共有領域に移します。
2. 入力先のアプリで OilVoice キーボードに切り替え、「**話す**」を押します。「話してください」と表示されたら話します。
3. 「**入力**」で文字が入り、✕ で取り消せます。モデルの読み込みに失敗したときも、本体には移動しません。

### キーボード単体での動作（実験中）

本体の起動状態にかかわらず、キーボードで WebKit を通じてマイクを開き、Haas Core ML のストリーミング認識（`stream_fast`）を使います。
160 ms ごとに、その先の 320 ms の音声を使って認識します。最初の推論に必要な音声は 480 ms 分です。実際に文字が出るまでには、モデルの準備や発話内容に応じてさらに時間がかかります。
モデルの準備時に無音で処理時間を測ります。160 ms 分の処理に 2 回続けて 160 ms を超えた場合は、音声が溜まらないようストリーミング用のエンコーダを解放し、同じ Core ML モデルで従来の区間ごとの認識に切り替えます。遅かった時刻だけを記録し、10 分間は再判定を省きます。
話している途中から文字が表示され、薄い色の部分は発話に合わせて更新されます。間が空いたときに文を確定し、「入力」後は残った部分を処理します。
入力や取り消しでマイクを閉じ、続けて話せるようモデルだけを最長 30 秒保持します。キーボードを閉じたときやメモリ警告時は保持していたモデルを解放します。
「設定 › 速さの記録」で、使用した認識方式、モデルの準備と再利用、最初の途中表示と「入力」後の待ち時間を確認できます。話した内容は記録しません。
実機ではマイクを使えない場合や、メモリ制限でキーボードが終了する場合があります。

本体はモデルを取得・変換して共有領域に保存します。本体を開いても音声認識用のモデルをメモリに読み込まず、マイクも開きません。本体の「試す」欄でも、OilVoice キーボードに切り替えて使います。

## Mac と辞書を同期する

1. iCloud Drive に辞書専用のフォルダを作ります。ほかの人と共有していない場所を選んでください。
2. Mac で「設定 › 辞書 › 個別に登録 › iCloud Drive で辞書を同期」を押し、作ったフォルダを選びます。
3. iPhone の OilVoice 本体で「辞書 › iCloud Drive で辞書を同期」を押し、同じフォルダを選びます。

同期は既定でオフです。初回は個別登録した語を両方から取り込み、同じ表記の読みは合わせます。
以後は表記・読み・認識を強める設定の変更と削除が両方に反映されます。同じ語を両方で編集した場合は端末の更新時刻が新しい方を使います。
Mac のライブラリ、音声、入力履歴、認識モデルは同期しません。

編集後や本体アプリを開いたとき、動作中は約 45 秒ごとにフォルダを確認します。すぐに確認するには「今すぐ同期」を押します。
「最終確認」はこの端末がフォルダを確認した時刻です。iCloud Drive を通じてほかの端末に届くまでには時間がかかることがあります。

「同期を停止」はその端末だけに効きます。端末内の辞書とフォルダ内の同期ファイルは残ります。
`OilVoice-Dictionary-*.json` は同期用のファイルで、通常の JSON 書き出しとは形式が異なります。各端末が個別のファイルを更新するので、直接編集しないでください。

## 自分の iPhone に入れる

要るもの：Xcode 26、`gem install xcodeproj`、Apple ID（無料のものでも可。無料だと 7 日ごとに入れ直しが必要）

1. Xcode › Settings › Accounts に Apple ID を追加する
2. `ios/Local.xcconfig` を作る（git には入りません）
   ```
   DEVELOPMENT_TEAM = あなたの Team ID
   OILVOICE_BUNDLE_ID = com.example.oilvoice
   ```
3. `make ios` を実行し、`ios/OilVoice.xcodeproj` を開く
4. iPhone をつなぎ、実行先に選んで ▶。速度を見るときは Scheme › Run を Release にする
5. アプリの「使う準備」に沿って、モデルの取得・マイク・キーボードの追加・フルアクセスを済ませる

フルアクセスは、キーボードと本体の間でモデル、辞書、設定、速度の記録を共有するために使います。録音や認識結果は本体へ渡しません。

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
- 個別登録の辞書は iCloud Drive で同期できる。Mac 版で書き出した JSON を一度だけ読み込むこともできる
- キーボードだけが HaasCoreML で認識する。エンコーダに Neural Engine を利用できる設定で、デコーダなどは CPU で動く

## 中身

| 場所 | 役割 |
|---|---|
| `App/` | 本体アプリ。モデルの取得と変換、初期設定、辞書・iCloud 同期、書き方の設定、速度記録の表示 |
| `Keyboard/` | キーボード拡張。録音・認識・入力を担当する |
| `Shared/Link.swift` | App Group で共有するモデルの場所、設定・辞書、速度の記録 |
| `Keyboard/KeyboardDictation.swift` | 公式の Core ML 版で認識する（`vendor/Haas-ASR` の Swift パッケージを使う） |
| `App/Licenses.swift` | アプリの「設定 › ライセンス」に出す一覧。使うものを変えたら直す |
| `../Sources/` | 辞書・整形・モデル管理は Mac 版と共有（一覧は `project.rb`） |

`make ios-test` は、専用のシミュレータで Safari の入力欄に話して入れるまでを通しで試します（先に `make eval-samples` が必要。Core ML 版は最初の 1 回にアプリからダウンロードする）。
本体がバックグラウンドにある場合と終了した場合の両方で、WebKit に録音済みの音声を流します。実際のマイク動作とメモリ上限は実機で確認してください。
Simulator アプリは閉じておいてください（Mac の入力ソースに合わせてキーボードの一覧が書き換わり、試験の途中でキーボードが切り替わるため）。
画面は `ios/build/shots/` に残ります。
