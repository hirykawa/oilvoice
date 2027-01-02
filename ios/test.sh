#!/bin/sh
# シミュレータで、キーボードから話して文字が入るまでを通しで確かめる（make ios-test）。
# 専用のシミュレータ「OilVoice Test」を作り、画面は出さずに動かす。声は読み上げ音声（make eval-samples）で代える。
set -eu
cd "$(dirname "$0")"
ID=io.github.hirykawa.oilvoice.ios
FEED="$(cd .. && pwd)/eval/data/say-long.wav"
[ -f "$FEED" ] || { echo "先に make eval-samples を実行してください"; exit 1; }

xcodebuild build-for-testing -quiet -project OilVoice.xcodeproj -scheme OilVoice \
  -destination 'generic/platform=iOS Simulator' -derivedDataPath build/dd OTHER_SWIFT_FLAGS='$(inherited) -suppress-warnings'

SIM=$(xcrun simctl list devices available | sed -n 's/^ *OilVoice Test (\([0-9A-F-]*\)).*/\1/p' | head -1)
[ -n "$SIM" ] || SIM=$(xcrun simctl create "OilVoice Test" "iPhone 17")
xcrun simctl boot "$SIM" 2>/dev/null || true
xcrun simctl bootstatus "$SIM" >/dev/null
xcrun simctl install "$SIM" build/dd/Build/Products/Debug-iphonesimulator/OilVoice.app
xcrun simctl privacy "$SIM" grant microphone "$ID"

# キーボードを追加し、フルアクセスを許可する（このシミュレータの中だけ）。効かせるのに再起動が要るので、最初の 1 回だけ行う
if ! xcrun simctl spawn "$SIM" defaults read .GlobalPreferences AppleKeyboards 2>/dev/null | grep -q "$ID.keyboard"; then
  xcrun simctl spawn "$SIM" defaults write .GlobalPreferences AppleKeyboards -array "ja_JP-Kana@sw=Kana;hw=Automatic" "$ID.keyboard"
  xcrun simctl spawn "$SIM" defaults write .GlobalPreferences AppleKeyboardsExpanded -int 1   # ないと一覧が使われない
  xcrun simctl spawn "$SIM" defaults write .GlobalPreferences AppleLanguages -array ja-JP
  xcrun simctl spawn "$SIM" defaults write .GlobalPreferences AppleLocale ja_JP
  xcrun simctl shutdown "$SIM"
  sqlite3 "$HOME/Library/Developer/CoreSimulator/Devices/$SIM/data/Library/TCC/TCC.db" \
    "INSERT OR REPLACE INTO access (service, client, client_type, auth_value, auth_reason, auth_version, flags) VALUES ('kTCCServiceKeyboardNetwork', '$ID', 0, 2, 2, 1, 0);"
  xcrun simctl boot "$SIM"
  xcrun simctl bootstatus "$SIM" >/dev/null
fi

# ボイスメモと同じ M4A ファイルを共有する、シミュレータ専用の小さなアプリ。
FIXTURE=build/ShareFixture.app
SHARE_ID=io.github.hirykawa.oilvoiceShareFixture
mkdir -p "$FIXTURE"
afconvert -f m4af -d 'aac @48000' -c 2 "$FEED" "$FIXTURE/Memo.m4a"
python3 - "$FIXTURE/Info.plist" "$SHARE_ID" <<'PY'
import plistlib, sys
with open(sys.argv[1], "wb") as f:
    plistlib.dump(dict(CFBundleName="ShareFixture", CFBundleIdentifier=sys.argv[2],
                       CFBundleExecutable="ShareFixture", CFBundleShortVersionString="1.0",
                       CFBundleVersion="1", CFBundlePackageType="APPL", MinimumOSVersion="26.0",
                       CFBundleSupportedPlatforms=["iPhoneSimulator"], UILaunchScreen={}), f)
PY
xcrun --sdk iphonesimulator swiftc -parse-as-library -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -target arm64-apple-ios26.0-simulator UITests/ShareFixture/Fixture.swift -o "$FIXTURE/ShareFixture"
codesign --sign - --force "$FIXTURE"
xcrun simctl install "$SIM" "$FIXTURE"

# 話した文字が外に出ないように、入力欄だけのページを手元で開く
python3 -m http.server 8765 --bind 127.0.0.1 --directory UITests/page >/dev/null 2>&1 &
PAGE=$!
trap 'kill $PAGE 2>/dev/null' EXIT

rm -rf build/test.xcresult
rc=0
TEST_RUNNER_OILVOICE_SHARE_HOST="$SHARE_ID" TEST_RUNNER_OILVOICE_FEED="$FEED" \
  xcodebuild test-without-building -project OilVoice.xcodeproj -scheme OilVoice \
  -destination "id=$SIM" -derivedDataPath build/dd -resultBundlePath build/test.xcresult "$@" > build/test.log 2>&1 || rc=$?
grep -E "Test Case|error:|INSERTED|TEST " build/test.log || true
rm -rf build/shots && xcrun xcresulttool export attachments --path build/test.xcresult --output-path build/shots >/dev/null
[ -n "${KEEP:-}" ] || xcrun simctl shutdown "$SIM"
exit $rc
