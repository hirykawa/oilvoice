# OilVoice

Haas-ja-v1.0（日本語音声認識）を Mac の中で動かす、メニューバー常駐の音声入力アプリです。

**[ダウンロード（最新版）](https://github.com/hirykawa/oilvoice/releases/latest)** ・ Apple シリコンの Mac / macOS 14 以降

- **Space を2回**押すと、入力欄の近くにパネルが出て、話した内容がリアルタイムに表示されます
- **Return** で確定して入力欄に入力、**Esc** で取り消し
- 話している間は、約 3 秒ごとに「文の頭からそこまで」をまとめて認識して表示を固定し、末尾だけを 0.2 秒ごとに更新します。文が終わる（息継ぎ）と、その文全体を認識し直して確定します
- 最後に **「送信して」** と言うと、話し終えた時点で入力して Return まで押します
- 辞書（固有名詞の表記と読み）を Haas のカスタム語彙として使い、認識を強めます
- 話し始めに、入力中のウインドウと各ディスプレイでいちばん上に出ているウインドウの文字を Mac の中で読み取り（OCR）、そこにある固有名詞などを認識で出やすくします。入力中のウインドウの語ほど多く使います（画像も文字も保存・送信しません。設定でオフにできます）
- 入力はキー入力で打ち込みます（クリップボードを使わない）。設定で貼り付け（⌘V）にも切り替えられます
- 音声・動画ファイルを入れると文字起こし（テキスト / 時刻付き / SRT）。メニューバーのアイコンにドロップしても、ボイスメモの録音から選んでもよい
- AI 整形（任意）：ChatGPT でログインしてサブスク枠を使う

## インストール（ダウンロードするだけ）

Apple シリコン（M1 以降）の Mac、macOS 14 以降で動きます。開発ツールは要りません。

1. [Releases](https://github.com/hirykawa/oilvoice/releases/latest) から `OilVoice-<版>-macos-arm64.dmg` をダウンロードして開く
2. `OilVoice` を `Applications` フォルダにドラッグする
3. アプリケーションフォルダの OilVoice を開く

### 初回だけ：「開けません」と出たとき

OilVoice は Apple の開発者署名・公証をしていないため、初めて開くと
「“OilVoice”は開いていません」「Apple は検証できません」と表示されます。次のどちらかで開けます。

- **システム設定から**：表示を閉じてから「システム設定 › プライバシーとセキュリティ」を開き、
  下のほうにある「“OilVoice”は使用をブロックされました」の **「このまま開く」** を押す（パスワードを求められます）
- **ターミナルから**：
  ```sh
  xattr -dr com.apple.quarantine /Applications/OilVoice.app
  ```

一度開けば、次からは普通に起動できます。

### 起動したら

1. **アクセシビリティを許可**：設定画面が開くので「許可する…」→「システム設定 › プライバシーとセキュリティ › アクセシビリティ」で OilVoice をオン
2. **マイクを許可**：確認が出たら「許可」
   - **画面収録を許可**（任意）：確認が出たら許可し、メニューバーの波形アイコン ›「OilVoice を再起動」で起動し直す。画面の文字を手がかりにするのに使います
3. **モデルのダウンロードを待つ**（約 0.35 GB、初回だけ）。メニューバーの波形アイコンに「準備完了」と出れば使えます
4. 入力欄で **Space を 2 回** → 話す → **Return** で入力

新しい版が出ると、アプリが知らせます（1 日 1 回 GitHub のリリースを確認）。「今すぐ更新」を押すと、ダウンロードして入れ替え、起動し直します。メニューバーの「アップデートを確認…」からも確かめられます。設定・辞書・モデル・許可はそのまま引き継がれます。
ダウンロードしたものは、SHA-256 とアプリの署名（バンドル ID）を確かめてから入れ替えます。自動の確認は「設定 › 一般 › アップデート」で止められます。

> 0.2.0 以前の版には更新機能がないので、0.3.0 へは DMG から上書きしてください。
> 0.3.x から次の版へは、バンドル ID が変わった（`io.github.hirykawa.oilvoice`）ため自動更新できません。DMG から上書きしてください。設定は引き継がれないので、辞書は入れ替える前に「設定 › 辞書 › ファイルに書き出す」で保存し、新しい版で読み込んでください。アクセシビリティ・マイクの許可と ChatGPT のログインもやり直しが必要です（システム設定に古い「OilVoice」が残っていたら削除してかまいません）。リリースには `OilVoice-<版>-macos-arm64.zip` と `SHA256SUMS.txt` を必ず載せます（アプリはこの 2 つを使って更新します）。

## 構成

| 部分 | 中身 |
|---|---|
| UI | Swift + AppKit / SwiftUI。Electron などは使わず、アプリ本体は数 MB |
| 音声認識 | [speech.cpp](https://github.com/nyosegawa/speech.cpp)（MIT）を静的リンク、Metal（GPU）で実行 |
| モデル | Haas-ja-v1.0 GGUF Q4_K（0.35 GB、既定）と Silero VAD（1.2 MB）を初回起動時にダウンロード |
| リアルタイム表示 | 約 3 秒ごとに静かな瞬間で区切り、文の頭からそこまでを認識して固定。区切りより後ろ（末尾）だけを 0.2 秒ごとに認識し直して薄い文字で表示。Silero VAD が息継ぎを見つけたら（または 25 秒を超えたら）その文全体を認識し直して確定 |
| 小さいマイク対策 | 自動ゲイン（最大 80 倍）。覚えた声の大きさで、録音開始の瞬間から適切な増幅率にする。大きすぎる音は切り捨てずに tanh でなめらかに収める |
| マイク | 入力している間だけ開き、終わったら閉じる。起動音はマイクが実際に開いてから鳴らす。雑音・エコー除去（Apple の音声処理）は任意 |
| 入力 | 文字を載せたキーイベントで打ち込む（日本語入力がオンなら、その間だけ英字の入力ソースに切り替える）。設定で、クリップボード経由の ⌘V（入ったかを確かめ、だめならアクセシビリティで書き込む）にも切り替えられる |
| 画面の手がかり | ScreenCaptureKit で、入力中のウインドウと各ディスプレイでいちばん上に出ているウインドウを撮り、Vision で OCR。カタカナ語・英数字の語・漢字の語（macOS の辞書で読みを付ける）を、入力中のウインドウ 3・同じ画面 2・ほかの画面 1 の割合で最大 100 語（設定で 10〜200 語）、その入力の間だけ語彙に足す |

M5 で 10 秒前後の発話が 0.04 秒ほどで認識できるモデルなので、確定してから入力までほぼ待ちません。

## ソースからビルドして起動する

### 必要なもの

- Apple シリコン（M1 以降）の Mac、macOS 14 以降
- Xcode Command Line Tools（`swiftc` と macOS SDK）
- CMake と Git（Homebrew で入れる）
- 空き容量 約 1 GB（モデル 0.35 GB とビルド成果物）

```sh
xcode-select --install        # 入っていなければ
brew install cmake git
```

### 1. 取得してビルドする

```sh
git clone --recurse-submodules https://github.com/hirykawa/oilvoice.git
cd oilvoice
make release
```

- `--recurse-submodules` を付けると、speech.cpp と ggml も一緒に取得します。付け忘れたら `git submodule update --init --recursive` を実行してください。
- 初回のビルドは speech.cpp のビルドを含むので数分かかります。2 回目以降はアプリ部分だけで数十秒です。
- できあがるのは `build/OilVoice.app`（約 9 MB）です。
- `make`（`release` なし）は開発版の `build/OilVoice Dev.app` を作ります。下の「開発版と製品版」を見てください。

### 2. 起動する

```sh
make install                  # 製品版をビルドして /Applications/OilVoice.app にコピー
open /Applications/OilVoice.app
```

ウィンドウは開かず、**メニューバーに波形のアイコン**が出ます。ここから設定や状態を確認できます。

### 3. 初回だけ必要な設定

1. **アクセシビリティを許可する**
   起動すると許可を求められ、設定画面が開きます。
   「システム設定 › プライバシーとセキュリティ › アクセシビリティ」で **OilVoice をオン**にしてください。
   キーの監視（Space 2 回・Return・Esc）と、入力欄への入力に使います。
2. **マイクを許可する**
   確認ダイアログが出たら「許可」を押します。
3. **モデルのダウンロードを待つ**
   初回起動時に Haas-ja-v1.0（約 0.35 GB）と Silero VAD を Hugging Face から取得し、SHA-256 を確認して
   `~/Library/Application Support/OilVoice/Models/` に置きます。
   メニューバーのアイコンを押して「準備完了」と出れば使えます。

### 4. 使う

1. 文字を入れたい入力欄（Slack、メール、ブラウザなど）にカーソルを置く
2. **Space を素早く 2 回**押す → 入力欄の近くにパネルが出る（1 回目に入った空白は自動で消えます）
3. 話す → 話している途中から文字が表示される
4. **Return** で入力欄に入力。**Esc** で取り消し
5. 最後に「**送信して**」と言うと、話し終えた時点で入力して Return まで押します

音声ファイルの文字起こしは、メニューバーのアイコン › 「音声ファイルを文字起こし…」から。ファイルをアイコンに直接ドロップしても始まります。
ボイスメモの録音は、メニューバーのアイコン › 「ボイスメモを文字起こし」から選べます（録音の一覧を読むのにフルディスクアクセスの許可が要ります。ボイスメモのアプリから録音をドラッグするだけなら許可は要りません）。

### 終了・更新・削除

```sh
# 終了：メニューバーのアイコン › OilVoice を終了（または）
pkill -x OilVoice

# 更新
git pull --recurse-submodules
make install

# speech.cpp ごと作り直す
make distclean && make

# 削除
rm -rf /Applications/OilVoice.app build
rm -rf ~/Library/Application\ Support/OilVoice   # モデル
defaults delete io.github.hirykawa.oilvoice               # 設定（開発版は io.github.hirykawa.oilvoice.dev）
```

### うまく動かないとき

| 症状 | 確認すること |
|---|---|
| Space 2 回でパネルが出ない | アクセシビリティで OilVoice がオンか。オンなのに反応しなければ、一度オフ→オンにするか `tccutil reset Accessibility io.github.hirykawa.oilvoice` で許可をやり直す |
| パネルは出るが文字が出ない | 「システム設定 › プライバシーとセキュリティ › マイク」で OilVoice がオンか。ログ（下記）の `peakRMS` が 0 のままならマイクに音が届いていない |
| 「モデルを準備中です」と出る | ダウンロード中か失敗。設定 › モデル で状態を確認し、失敗なら「再試行」 |
| パネルが入力欄から離れた場所に出る | アプリがカーソル位置を公開していない（ターミナルや一部の Electron アプリ）。その場合はマウスのある画面の下部に出る |
| 話し始めが欠ける | Bluetooth ヘッドセットはマイクを開いた瞬間に通話モードへ切り替わり、最初の 0.3〜0.5 秒が無音になる。パネルが出てから話し始めるか、Mac 本体や有線のマイクを使う |
| 認識が不正確 | Bluetooth ヘッドセットは通話用の音質になる。Mac 本体や有線のマイクのほうが精度が出る。固有名詞は辞書に登録 |

動作の詳細は `~/Library/Logs/OilVoice.log` に出ます（`tail -f ~/Library/Logs/OilVoice.log` で見ながら試せます）。

> 署名は ad-hoc ですが、指定要件をバンドル ID（`io.github.hirykawa.oilvoice`）にしているので、ビルドし直してもアクセシビリティの許可は残ります。
> 開発者証明書があれば `CODESIGN_IDENTITY="Developer ID Application: ..." make release` で署名できます。

### 開発版と製品版

開発中は `make` / `make run` で **開発版（OilVoice Dev）** を作ります。製品版と同じ Mac に並べて入れられます。

| | 製品版 | 開発版 |
|---|---|---|
| 作り方 | `make release`（`make install` で /Applications へ） | `make` / `make run` |
| アプリ | `build/OilVoice.app` | `build/OilVoice Dev.app`（メニューバーに「Dev」と出る） |
| バンドル ID | `io.github.hirykawa.oilvoice` | `io.github.hirykawa.oilvoice.dev` |
| 設定・キーチェーン・許可 | 製品版のもの | 開発版だけのもの（初回にアクセシビリティとマイクの許可が要る） |
| ログ | `~/Library/Logs/OilVoice.log` | `~/Library/Logs/OilVoice-Dev.log` |
| 自動アップデート | する | しない |

モデル（`~/Library/Application Support/OilVoice/Models/`）は共通なので、ダウンロードは 1 回で済みます。
両方を同時に動かすときは、開発版のショートカットを製品版と別のキーにしてください（同じだと両方が反応します）。
製品版の設定を開発版にコピーするには `defaults export io.github.hirykawa.oilvoice - | defaults import io.github.hirykawa.oilvoice.dev -` を実行します。

### リリースを作る

`Resources/Info.plist` の `CFBundleShortVersionString` を上げてから `make dist` を実行すると、`dist/` に DMG・ZIP・`SHA256SUMS.txt` ができます。
この 3 つを GitHub のリリースに載せてください（アプリの自動アップデートは ZIP と `SHA256SUMS.txt` を使います）。

### 開発用：マイクなしで試す

録音済みの音声ファイルをマイクの代わりに実時間で流し、起動と同時に入力を始められます。

```sh
open --env OILVOICE_FEED="$PWD/sample.wav" --env OILVOICE_AUTOSTART=1 "build/OilVoice Dev.app"
tail -f ~/Library/Logs/OilVoice-Dev.log
```

`OILVOICE_OPEN_SETTINGS=1`（タブ番号）を付けると、起動時に設定画面を開きます。

### 開発用：精度を測る

`make eval` で、`eval/data/` の音声を実際の入力と同じ流れで認識し、CER（文字誤り率）を出します。
読み上げ音声は `make eval-samples` で作れます。自分の声の足し方や、辞書の強さを変えて比べる方法は [eval/README.md](eval/README.md) にあります。

## 設定

メニューバーの波形アイコン › 設定…

- **ショートカット**：「同じキーを2回」（既定は Space。右⌘・fn なども可。⌘⌥⌃⇧ は左右を区別しない設定もできる）か「キーの組み合わせ」（⌥Space など）
- **辞書**：表記と読み。Haas の `keywords` に渡し、認識後にも読み→表記の置換をかけます（語の切れ目に当たるときだけ。2 文字以下のひらがなの読みは置換しません）
- **一般 › 画面の文字を手がかりにする**：オン・オフと、足す語の上限（既定 100 語、10〜200 語）
- **一般 › マイク**：雑音とエコーを抑える（既定はオフ）
- **AI 整形**：ChatGPT（ログイン）、モデル、指示文、タイムアウト。入力先のアプリ名と辞書の読みを参考として渡します。入力欄のカーソルの前の文（最大 300 文字）も渡すかを選べます（既定はオフ）
- **モデル**：Q4_K / Q5_K / Q6_K / Q8_0 の切り替え

トークンと API キーはログインキーチェーンに保存します。

## ログ

動作ログを `~/Library/Logs/OilVoice.log` に書きます（認識したテキストを含みます。音声は残しません）。

## ライセンス

OilVoice のコードは [MIT License](LICENSE) です。組み込んでいる OSS とモデルのライセンスは
[THIRD_PARTY_NOTICES.md](THIRD_PARTY_NOTICES.md) と `LICENSES/` を参照してください（アプリ内の「設定 › ライセンス」でも表示）。
