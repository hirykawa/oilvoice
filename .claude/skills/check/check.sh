#!/bin/bash
# OilVoice のセキュリティ・品質の機械的なチェック。
# 結果は 1 行ずつ「PASS / WARN / FAIL  項目  詳細」で出す。最後に件数をまとめる。
#   check.sh            ビルド・署名・秘密情報・通信先・ログ・権限・依存などを確かめる
#   check.sh --eval     加えて精度の評価（make eval）を走らせ、前回の CER と比べる
#   check.sh --no-build ビルドを飛ばす（直前にビルドしたとき）
set -u
cd "$(git rev-parse --show-toplevel)" || exit 2

RUN_EVAL=0; BUILD=1
for a in "$@"; do
  case "$a" in
    --eval) RUN_EVAL=1 ;;
    --no-build) BUILD=0 ;;
  esac
done

APP="build/OilVoice Dev.app"
OUT=$(mktemp -d "${TMPDIR:-/tmp}/oilvoice-check.XXXXXX")
pass=0; warn=0; fail=0
PASS() { printf 'PASS  %-22s %s\n' "$1" "${2:-}"; pass=$((pass+1)); }
WARN() { printf 'WARN  %-22s %s\n' "$1" "${2:-}"; warn=$((warn+1)); }
FAIL() { printf 'FAIL  %-22s %s\n' "$1" "${2:-}"; fail=$((fail+1)); }
detail() { sed 's/^/      /' "$1" | head -${2:-20}; }

echo "== OilVoice check  $(git rev-parse --short HEAD)  $(date '+%Y-%m-%d %H:%M')"
echo "   詳細なログ: $OUT"
echo

# ---------- 1. ビルド ----------
if [ $BUILD = 1 ]; then
  # 変更がなくても警告を見るため、Swift だけは必ずコンパイルし直す
  touch Sources/App.swift
  if make app >"$OUT/build.log" 2>&1; then
    grep -E "^Sources/.*: warning:" "$OUT/build.log" | sort -u >"$OUT/warnings.txt"
    n=$(wc -l <"$OUT/warnings.txt" | tr -d ' ')
    if [ "$n" = 0 ]; then PASS "build" "警告なし"; else WARN "build" "警告 $n 件"; detail "$OUT/warnings.txt"; fi
  else
    FAIL "build" "ビルド失敗（$OUT/build.log）"
    grep -E "error:" "$OUT/build.log" | head -10 | sed 's/^/      /'
  fi
fi

# ---------- 2. 署名・権限 ----------
if [ -d "$APP" ]; then
  if codesign --verify --strict --deep "$APP" 2>"$OUT/codesign.txt"; then PASS "codesign" "署名は有効"
  else FAIL "codesign" "署名の検証に失敗"; detail "$OUT/codesign.txt"; fi

  flags=$(codesign -dv "$APP" 2>&1 | grep -o 'flags=[^ ]*')
  if echo "$flags" | grep -q runtime; then PASS "hardened-runtime" "$flags"; else FAIL "hardened-runtime" "runtime が付いていない（$flags）"; fi

  codesign -d --entitlements - --xml "$APP" 2>/dev/null | plutil -convert json -o - - 2>/dev/null >"$OUT/ent.json"
  ents=$(python3 -c 'import json,sys; print(" ".join(sorted(json.load(open(sys.argv[1])).keys())))' "$OUT/ent.json" 2>/dev/null)
  if [ "$ents" = "com.apple.security.device.audio-input" ]; then PASS "entitlements" "$ents のみ"
  else WARN "entitlements" "想定外の権限: ${ents:-（読めない）}"; fi

  # 開発版は ad-hoc 署名で、指定要件がバンドル ID だけ（同じ ID の別の実行ファイルにも許可が引き継がれる）
  req=$(codesign -d -r- "$APP" 2>&1 | grep designated)
  if echo "$req" | grep -q "anchor"; then PASS "designated-req" "$req"
  else WARN "designated-req" "証明書の条件がない（開発版の ad-hoc 署名なら想定どおり。製品版では Developer ID で署名すること）"; fi
else
  WARN "codesign" "$APP がない（--no-build で、まだビルドしていない）"
fi

# ---------- 3. Info.plist ----------
plist=Resources/Info.plist
if plutil -lint "$plist" >/dev/null; then PASS "info-plist" "形式は正しい"; else FAIL "info-plist" "plutil -lint に失敗"; fi
if grep -q NSAllowsArbitraryLoads "$plist"; then FAIL "ats" "NSAllowsArbitraryLoads がある"; else PASS "ats" "ATS の例外なし"; fi
for k in NSMicrophoneUsageDescription NSAppleEventsUsageDescription; do
  grep -q "$k" "$plist" || FAIL "usage-description" "$k がない"
done

# ---------- 4. 秘密情報 ----------
if command -v gitleaks >/dev/null; then
  if gitleaks detect --no-banner --redact -v --log-opts="HEAD" >"$OUT/gitleaks.txt" 2>&1; then PASS "secrets" "gitleaks: 検出なし"
  else FAIL "secrets" "gitleaks が検出（$OUT/gitleaks.txt）"; fi
else
  git ls-files -z -- . ':!vendor' ':!LICENSES' ':!*.icns' ':!*.png' | xargs -0 grep -nIE \
    'sk-[A-Za-z0-9_-]{20,}|ghp_[A-Za-z0-9]{30,}|github_pat_[A-Za-z0-9_]{30,}|AKIA[0-9A-Z]{16}|AIza[0-9A-Za-z_-]{35}|xox[abprs]-[A-Za-z0-9-]{10,}|-----BEGIN [A-Z ]*PRIVATE KEY-----|(api[_-]?key|secret|password|token)["'"'"' ]*[:=] *["'"'"'][A-Za-z0-9_\-]{16,}["'"'"']' \
    >"$OUT/secrets.txt" 2>/dev/null
  if [ -s "$OUT/secrets.txt" ]; then FAIL "secrets" "秘密情報らしい文字列"; detail "$OUT/secrets.txt"
  else PASS "secrets" "検出なし（簡易。gitleaks を入れるとより確実）"; fi
fi
git ls-files | grep -iE '(^|/)(\.env|credentials|.*\.p12|.*\.pem|.*\.key)$' >"$OUT/secretfiles.txt"
if [ -s "$OUT/secretfiles.txt" ]; then FAIL "secret-files" "鍵らしいファイルが追跡されている"; detail "$OUT/secretfiles.txt"; else PASS "secret-files" "なし"; fi

# ---------- 5. 通信先 ----------
grep -rnoE 'https?://[^"\\ )]+' Sources | grep -v 'apple.com/DTDs' | sort -u >"$OUT/urls.txt"
grep -E 'http://' "$OUT/urls.txt" | grep -vE 'http://(127\.0\.0\.1|localhost)' >"$OUT/http.txt"
if [ -s "$OUT/http.txt" ]; then FAIL "http" "暗号化されていない通信先"; detail "$OUT/http.txt"
else PASS "http" "外部への通信はすべて https（localhost のみ http）"; fi
hosts=$(grep -oE 'https://[^/"]+' "$OUT/urls.txt" | sed 's#.*//##' | sort -u | tr '\n' ' ')
known="api.github.com auth.openai.com chatgpt.com huggingface.co api.openai.com nom.telemetrydeck.com"
unknown=""; for h in $hosts; do case " $known " in *" $h "*) ;; *) unknown="$unknown $h";; esac; done
if [ -n "$unknown" ]; then WARN "endpoints" "新しい通信先:$unknown（README・プライバシーの説明と合っているか確かめる）"
else PASS "endpoints" "$hosts"; fi

# ---------- 6. ログに残る内容 ----------
# 話した文字・入力欄の文字・画面の語・トークンを、製品版のログ（~/Library/Logs/OilVoice.log）に書いていないか
# （print は OILVOICE_SCREEN_DUMP などの開発用コマンドの出力なので見ない）
grep -nE 'DebugLog\.log|NSLog' Sources/*.swift \
  | grep -E '\\\((text|raw|source|formatted|out|c|fixedText|tailText|committed[A-Za-z]*|partial[A-Za-z]*|hypothesis|terms[^)]*|before|value|token[A-Za-z]*|[a-z]*Token|code|secret)\)|\) \+ (c|text|fixedText)\b|: " \+ (c|text)\b' \
  | grep -vE 'AppInfo.isDev|DebugLog.userText' >"$OUT/logs.txt"
if [ -s "$OUT/logs.txt" ]; then WARN "log-privacy" "文字や資格情報をログに書いているかもしれない行 $(wc -l <"$OUT/logs.txt" | tr -d ' ') 件（AppInfo.isDev で囲うか確認）"; detail "$OUT/logs.txt" 30
else PASS "log-privacy" "なし"; fi

# ---------- 7. 資格情報・入力の安全 ----------
if grep -q 'kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly\|kSecAttrAccessibleWhenUnlockedThisDeviceOnly' Sources/Keychain.swift; then
  PASS "keychain" "ThisDeviceOnly（バックアップで他の Mac に移らない）"
else WARN "keychain" "キーチェーンの保護クラスが ThisDeviceOnly でない"; fi
if grep -q 'kAXSecureTextFieldSubrole' Sources/Accessibility.swift && grep -q 'AX.isSecureField' Sources/InputContext.swift; then PASS "secure-field" "パスワード欄の文字は読まない"
else FAIL "secure-field" "InputContext がパスワード欄を避けていない"; fi
if grep -q 'org.nspasteboard.TransientType' Sources/TextInserter.swift; then PASS "clipboard" "クリップボード履歴に残さない印あり"
else WARN "clipboard" "TransientType の印がない"; fi
if grep -q 'verifyChecksum' Sources/Updater.swift && grep -q 'SecStaticCodeCheckValidity' Sources/Updater.swift; then
  PASS "updater" "SHA256 と署名を確かめてから入れ替える"
else FAIL "updater" "アップデートの検証（SHA256・署名）が見当たらない"; fi

# ---------- 8. 依存・ライセンス ----------
sub=$(git submodule status)
if echo "$sub" | grep -qE '^[+-U]'; then WARN "submodule" "固定した版と違う / 未取得: $sub"; else PASS "submodule" "$sub"; fi
missing=""
for f in LICENSES/*; do
  # 「Haas-ja-v1.0-Apache-2.0.txt」→「Haas-ja-v1.0」。ハイフンと空白は同じとみなす（silero-vad ↔ Silero VAD）
  name=$(basename "$f" .txt | sed -E 's/-(MIT|Apache-2\.0|BSD[^-]*|GPL[^-]*|LGPL[^-]*|MPL[^-]*)$//')
  pat=$(printf '%s' "$name" | sed -E 's/[.]/[.]/g; s/[- ]/[- ]/g')
  grep -qiE "$pat" THIRD_PARTY_NOTICES.md || missing="$missing $(basename "$f")"
done
if [ -n "$missing" ]; then WARN "licenses" "THIRD_PARTY_NOTICES.md に載っていない:$missing"; else PASS "licenses" "LICENSES/ はすべて記載あり"; fi

# ---------- 9. リポジトリの状態 ----------
if [ -n "$(git status --porcelain)" ]; then WARN "git" "コミットしていない変更あり（$(git status --porcelain | wc -l | tr -d ' ') ファイル）"
else PASS "git" "作業ツリーはきれい"; fi
grep -rnE 'TODO|FIXME|XXX' Sources >"$OUT/todo.txt"
[ -s "$OUT/todo.txt" ] && WARN "todo" "TODO/FIXME $(wc -l <"$OUT/todo.txt" | tr -d ' ') 件" && detail "$OUT/todo.txt" 10

# ---------- 10. 精度（任意） ----------
if [ $RUN_EVAL = 1 ]; then
  prev=$(ls -t eval/data/results/*.tsv 2>/dev/null | head -1)
  prev_cer=$( [ -n "$prev" ] && sed -n 's/^# 全体 CER \([0-9.]*\)%.*/\1/p' "$prev")
  if [ ! -d eval/data ] || [ -z "$(ls eval/data 2>/dev/null | grep -v results)" ]; then
    make eval-samples >/dev/null 2>&1
  fi
  if make eval >"$OUT/eval.txt" 2>&1; then
    cer=$(sed -n 's/^全体 CER \([0-9.]*\)%.*/\1/p' "$OUT/eval.txt")
    if [ -z "$cer" ]; then FAIL "eval" "CER が出ない（$OUT/eval.txt）"
    elif [ -n "$prev_cer" ] && python3 -c "import sys; sys.exit(0 if $cer > $prev_cer + 1.0 else 1)"; then
      FAIL "eval" "CER ${cer}%（前回 ${prev_cer}% から 1 ポイント以上悪化）"
    else PASS "eval" "CER ${cer}%（前回 ${prev_cer:-なし}%）"; fi
  else FAIL "eval" "評価が失敗（$OUT/eval.txt）"; fi
fi

echo
echo "== PASS $pass  WARN $warn  FAIL $fail"
[ $fail = 0 ]
