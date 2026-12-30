# OilVoice — Haas-ja-v1.5 (speech.cpp) を使った macOS 音声入力アプリ
#
#   make            開発版 build/OilVoice Dev.app を作る（製品版と並べて使える）
#   make run        開発版をビルドして起動
#   make release    製品版 build/OilVoice.app を作る
#   make install    製品版を /Applications にコピー
#   make dist       製品版を Developer ID で署名して Apple に公証を申請し、dist/<版>/ に梱包する
#   make eval       精度を測る（eval/data/ の音声を認識して CER を出す。eval/README.md）
#   make eval-samples  評価用の読み上げ音声を eval/data/ に作る
#   make stats      版ごとのダウンロード数を出す（GitHub Releases。gh が必要）
#   make ios        iPhone 版の Xcode プロジェクトを用意する（ios/README.md）
#   make ios-test   iPhone 版をシミュレータで通しで試す
#   make mac-cloud  Apple Development 署名で iCloud 対応の Mac 版を作る（RELEASE=1 で製品版の ID）
#   make clean      アプリのビルド成果物を消す（speech.cpp のビルドは残す）

# 開発版はバンドル ID と名前を変え、設定・キーチェーン・ログ・許可を製品版と分ける
ifeq ($(RELEASE),1)
APP_NAME    := OilVoice
BUNDLE_ID   := io.github.hirykawa.oilvoice
else
APP_NAME    := OilVoice Dev
BUNDLE_ID   := io.github.hirykawa.oilvoice.dev
endif
VERSION     := $(shell /usr/libexec/PlistBuddy -c 'Print CFBundleShortVersionString' Resources/Info.plist)
SPEECH_DIR  := vendor/speech.cpp
SPEECH_BLD  := $(SPEECH_DIR)/build
BUILD       := build
APP         := $(BUILD)/$(APP_NAME).app
EXE         := OilVoice
MIN_MACOS   := 14.0
SOURCES     := $(wildcard Sources/*.swift)
SPEECH_LIB  := $(SPEECH_BLD)/libspeech-static.a

.PHONY: all speech app run release install dist clean distclean eval eval-samples stats ios ios-project ios-test

all: app

# speech.cpp: Metal を埋め込んだ静的ライブラリ。CLI・サーバーは作らない。
# __FILE__ からビルドした Mac のホームディレクトリが配布物に残らないようにする。
$(SPEECH_LIB): Makefile
	cmake -S $(SPEECH_DIR) -B $(SPEECH_BLD) \
	  -DCMAKE_BUILD_TYPE=Release \
	  "-DCMAKE_C_FLAGS=-ffile-prefix-map=\"$(CURDIR)\"=." \
	  "-DCMAKE_CXX_FLAGS=-ffile-prefix-map=\"$(CURDIR)\"=." \
	  -DBUILD_SHARED_LIBS=OFF \
	  -DGGML_NATIVE=OFF \
	  -DGGML_METAL=ON \
	  -DGGML_METAL_EMBED_LIBRARY=ON \
	  -DCMAKE_OSX_ARCHITECTURES=arm64 \
	  -DCMAKE_OSX_DEPLOYMENT_TARGET=$(MIN_MACOS)
	cmake --build $(SPEECH_BLD) --config Release --target speech-static -j

speech: $(SPEECH_LIB)

app: $(SPEECH_LIB) $(SOURCES) Resources/Info.plist
	@mkdir -p "$(APP)/Contents/MacOS" "$(APP)/Contents/Resources"
	swiftc -O -wmo -swift-version 5 \
	  -target arm64-apple-macos$(MIN_MACOS) \
	  -import-objc-header Sources/Bridge.h \
	  -I $(SPEECH_DIR)/include \
	  $(SOURCES) \
	  $$(find $(SPEECH_BLD) -name '*.a' | sort) \
	  -lc++ -lsqlite3 \
	  -framework Accelerate -framework Metal -framework Foundation \
	  -framework AppKit -framework SwiftUI -framework AVFoundation \
	  -framework ApplicationServices -framework Carbon -framework Security \
	  -framework Network -framework CryptoKit -framework ServiceManagement \
	  -framework ScreenCaptureKit -framework Vision -framework ImageIO \
	  -Xlinker -dead_strip \
	  -o "$(APP)/Contents/MacOS/$(EXE)"
	strip -x "$(APP)/Contents/MacOS/$(EXE)"
	cp Resources/Info.plist "$(APP)/Contents/Info.plist"
	plutil -replace CFBundleIdentifier -string "$(BUNDLE_ID)" "$(APP)/Contents/Info.plist"
	plutil -replace CFBundleName -string "$(APP_NAME)" "$(APP)/Contents/Info.plist"
	plutil -replace CFBundleDisplayName -string "$(APP_NAME)" "$(APP)/Contents/Info.plist"
	cp Resources/AppIcon.icns "$(APP)/Contents/Resources/" 2>/dev/null || true
	cp THIRD_PARTY_NOTICES.md "$(APP)/Contents/Resources/"
	@mkdir -p "$(APP)/Contents/Resources/Licenses"
	cp LICENSES/* "$(APP)/Contents/Resources/Licenses/"
	@# 署名付きローカル版と出力先を再利用しても、開発端末の情報を配布物に残さない
	rm -f "$(APP)/Contents/embedded.provisionprofile"
	@# 指定要件をバンドル ID にして、ビルドし直してもアクセシビリティの許可とキーチェーンが残るようにする
	printf 'designated => identifier "%s"\n' "$(BUNDLE_ID)" > $(BUILD)/designated.req
	codesign --force --sign "$${CODESIGN_IDENTITY:--}" \
	  --entitlements Resources/OilVoice.entitlements \
	  $$( [ -z "$$CODESIGN_IDENTITY" ] && echo "-r $(BUILD)/designated.req" ) \
	  --options runtime "$(APP)"
	@echo
	@du -sh "$(APP)"
	@echo "→ $(APP)"

run: app
	open "$(APP)"

release:
	$(MAKE) app RELEASE=1

install: release
	rm -rf /Applications/OilVoice.app
	cp -R $(BUILD)/OilVoice.app /Applications/
	@echo "→ /Applications/OilVoice.app"

# 公証に失敗した場合は配布物を作らない。ローカルの開発用アプリには触れない。
dist: $(SPEECH_LIB)
	ruby mac/cloud-project.rb
	python3 mac/distribute.py

# 精度の評価。設定を変えて比べるときは ALPHA= GUARD=0 NO_DICT=1 SPEED= FOCUS=1 を付ける
EVAL_DIR ?= eval/data
eval: app
	OILVOICE_EVAL="$(EVAL_DIR)" \
	  $(if $(ALPHA),OILVOICE_ALPHA=$(ALPHA)) $(if $(GUARD),OILVOICE_GUARD=$(GUARD)) \
	  $(if $(NO_DICT),OILVOICE_NO_DICT=1) $(if $(SPEED),OILVOICE_FEED_SPEED=$(SPEED)) \
	  $(if $(FOCUS),OILVOICE_FOCUS=1) \
	  "$(APP)/Contents/MacOS/$(EXE)"

eval-samples:
	@mkdir -p $(EVAL_DIR)
	@grep -v '^#' eval/sentences.tsv | while IFS="$$(printf '\t')" read -r id text; do \
	  [ -n "$$id" ] || continue; \
	  say -v Kyoko -o "$(EVAL_DIR)/say-$$id.wav" --file-format=WAVE --data-format=LEI16@16000 "$$text"; \
	  printf '%s\n' "$$text" > "$(EVAL_DIR)/say-$$id.txt"; \
	  echo "$(EVAL_DIR)/say-$$id.wav"; \
	done

# 版ごとのダウンロード数。dmg は新しく入れた回数、zip はアプリ内のアップデートで入れた回数の目安
# （手で落とした回数も混ざる。更新せずに使い続けている人は数えられない）
REPO := hirykawa/oilvoice
stats:
	@gh api 'repos/$(REPO)/releases?per_page=100' --jq '.[] | [.tag_name, .published_at[:10], ([.assets[] | select(.name | endswith(".dmg")) | .download_count] | add // 0), ([.assets[] | select(.name | endswith(".zip")) | .download_count] | add // 0)] | @tsv' \
	  | awk -F'\t' 'BEGIN { printf "%-10s %-12s %10s %16s\n", "版", "公開日", "dmg(新規)", "zip(アップデート)" } \
	      { printf "%-10s %-12s %8d %14d\n", $$1, $$2, $$3, $$4; d += $$3; z += $$4 } \
	      END { printf "%-10s %-12s %8d %14d\n", "合計", "", d, z }'

# iPhone 版。ios-project は、ios/ にファイルを足したときと版を上げたときに実行する（gem install xcodeproj が必要）
ios: ios-project

ios-project:
	ruby ios/project.rb

ios-test: ios
	ios/test.sh

.PHONY: mac-cloud
mac-cloud: $(SPEECH_LIB)
	ruby mac/cloud-project.rb
	xcodebuild -project build/cloud/OilVoiceMac.xcodeproj -scheme "$(APP_NAME)" \
	  -configuration Release -destination 'platform=macOS,arch=arm64' \
	  -derivedDataPath build/cloud/$(if $(filter 1,$(RELEASE)),prod,dev) \
	  -allowProvisioningUpdates build

clean:
	rm -rf $(BUILD)

distclean: clean
	rm -rf $(SPEECH_BLD)

.PHONY: test-dictionary-sync
test-dictionary-sync:
	@mkdir -p $(BUILD)
	swiftc -swift-version 5 Sources/Common.swift Sources/Dictionary.swift Sources/DictionaryTransfer.swift \
	  Sources/DictionarySync.swift Tests/DictionarySyncTests.swift -o $(BUILD)/test-dictionary-sync
	$(BUILD)/test-dictionary-sync
