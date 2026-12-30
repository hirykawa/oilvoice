# ios/OilVoice.xcodeproj を作る（make ios-project）。ファイルを足したら実行し直す。
# 要るもの: gem install xcodeproj
require "fileutils"
require "xcodeproj"
Dir.chdir(__dir__)

# Mac 版と共有する認識まわりのコード
SHARED = %w[AutoGain Common DebugLog Dictionary DictionaryMatcher DictionaryTransfer LiveTranscriber
            ModelManager RecognitionModel SpeechEngine TextFormatter].map { |f| "../Sources/#{f}.swift" }

mac = Xcodeproj::Plist.read_from_path("../Resources/Info.plist")

FileUtils.rm_rf("OilVoice.xcodeproj")
proj = Xcodeproj::Project.new("OilVoice.xcodeproj")
config = proj.new_file("Config.xcconfig")
proj.build_configurations.each do |c|
  c.base_configuration_reference = config
  c.build_settings.merge!(
    "SWIFT_VERSION" => "5.0", "IPHONEOS_DEPLOYMENT_TARGET" => "26.0", "TARGETED_DEVICE_FAMILY" => "1",
    "MARKETING_VERSION" => mac["CFBundleShortVersionString"], "CURRENT_PROJECT_VERSION" => mac["CFBundleVersion"],
    "CODE_SIGN_STYLE" => "Automatic", "ENABLE_USER_SCRIPT_SANDBOXING" => "YES", "ARCHS" => "arm64",
    "DEVELOPMENT_LANGUAGE" => "ja"
  )
end
proj.root_object.development_region = "ja"
proj.root_object.known_regions = %w[ja Base]

app = proj.new_target(:application, "OilVoice", :ios, "26.0")
kbd = proj.new_target(:app_extension, "OilVoiceKeyboard", :ios, "26.0")
ui = proj.new_target(:ui_test_bundle, "OilVoiceUITests", :ios, "26.0")
[app, kbd, ui].each { |t| t.frameworks_build_phase.clear }

groups = {}
add = lambda do |target, dir, pattern|
  g = groups[dir] ||= proj.new_group(File.basename(dir), dir)
  Dir["#{dir}/#{pattern}"].sort.each { |f| target.add_file_references([g.files.find { |x| x.path == File.basename(f) } || g.new_file(File.basename(f))]) }
end
add.(app, "App", "*.swift"); add.(app, "Shared", "*.swift")
add.(kbd, "Keyboard", "*.swift"); add.(kbd, "Shared", "*.swift")
add.(ui, "UITests", "*.swift")
core = proj.new_group("Core（Mac 版と共有）", "../Sources")
app.add_file_references(SHARED.map { |f| core.new_file(File.basename(f)) })

privacy = groups["Shared"].new_file("PrivacyInfo.xcprivacy")
app.add_resources([privacy, groups["App"].new_file("Assets.xcassets"), proj.main_group.new_reference("../LICENSES").tap { |r| r.last_known_file_type = "folder" }])
kbd.add_resources([privacy])

# 公式の Core ML 版を動かす Swift パッケージ（vendor/Haas-ASR）
package = proj.new(Xcodeproj::Project::Object::XCLocalSwiftPackageReference)
package.relative_path = "../vendor/Haas-ASR/ondevice/coreml/swift"
proj.root_object.package_references << package
product = proj.new(Xcodeproj::Project::Object::XCSwiftPackageProductDependency)
product.product_name = "HaasCoreML"
app.package_product_dependencies << product
link = proj.new(Xcodeproj::Project::Object::PBXBuildFile)
link.product_ref = product
app.frameworks_build_phase.files << link

app.add_dependency(kbd)
embed = app.new_copy_files_build_phase("Embed App Extensions")
embed.symbol_dst_subfolder_spec = :plug_ins
embed.add_file_reference(kbd.product_reference).settings = { "ATTRIBUTES" => ["RemoveHeadersOnCopy"] }
ui.add_dependency(app)

# ターゲットごとの既定値（iPad も含む "1,2" など）がプロジェクトの設定に勝たないように消す
set = ->(t, h) { t.build_configurations.each { |c| ["CODE_SIGN_IDENTITY[sdk=iphoneos*]", "TARGETED_DEVICE_FAMILY", "IPHONEOS_DEPLOYMENT_TARGET"].each { |k| c.build_settings.delete(k) }; c.build_settings.merge!(h) } }
set.(app, "PRODUCT_BUNDLE_IDENTIFIER" => "$(OILVOICE_BUNDLE_ID)", "PRODUCT_NAME" => "OilVoice",
          "INFOPLIST_FILE" => "App/Info.plist", "GENERATE_INFOPLIST_FILE" => "YES",
          "INFOPLIST_KEY_CFBundleDisplayName" => "OilVoice",
          "INFOPLIST_KEY_UISupportedInterfaceOrientations" => "UIInterfaceOrientationPortrait",
          "CODE_SIGN_ENTITLEMENTS" => "OilVoice.entitlements",
          "ASSETCATALOG_COMPILER_APPICON_NAME" => "AppIcon", "ASSETCATALOG_COMPILER_GLOBAL_ACCENT_COLOR_NAME" => "",
          "SWIFT_OBJC_BRIDGING_HEADER" => "../Sources/Bridge.h",
          "HEADER_SEARCH_PATHS" => ["$(SRCROOT)/../vendor/speech.cpp/include"],
          "LIBRARY_SEARCH_PATHS" => ["$(SRCROOT)/build/lib/$(PLATFORM_NAME)"],
          "OTHER_LDFLAGS" => %w[-lspeech -lc++ -framework Accelerate],
          "LD_RUNPATH_SEARCH_PATHS" => ["$(inherited)", "@executable_path/Frameworks"])
set.(kbd, "PRODUCT_BUNDLE_IDENTIFIER" => "$(OILVOICE_BUNDLE_ID).keyboard", "PRODUCT_NAME" => "OilVoiceKeyboard",
          "INFOPLIST_FILE" => "Keyboard/Info.plist", "GENERATE_INFOPLIST_FILE" => "YES",
          "INFOPLIST_KEY_CFBundleDisplayName" => "OilVoice", "CODE_SIGN_ENTITLEMENTS" => "OilVoice.entitlements",
          "APPLICATION_EXTENSION_API_ONLY" => "YES", "SKIP_INSTALL" => "YES",
          "LD_RUNPATH_SEARCH_PATHS" => ["$(inherited)", "@executable_path/Frameworks", "@executable_path/../../Frameworks"])
set.(ui, "PRODUCT_BUNDLE_IDENTIFIER" => "$(OILVOICE_BUNDLE_ID).uitests", "GENERATE_INFOPLIST_FILE" => "YES",
         "TEST_TARGET_NAME" => "OilVoice")
proj.root_object.attributes["TargetAttributes"] = { ui.uuid => { "TestTargetID" => app.uuid } }
proj.save

s = Xcodeproj::XCScheme.new
s.configure_with_targets(app, ui, launch_target: true)
s.save_as(proj.path, "OilVoice", true)
