# ローカルでも iCloud Documents を使えるように、Xcode の自動署名でビルドする。
require "xcodeproj"
require "fileutils"
Dir.chdir(File.expand_path("..", __dir__))
out = "build/cloud"
FileUtils.mkdir_p("#{out}/Licenses")
FileUtils.cp(Dir["LICENSES/*"], "#{out}/Licenses")
project = Xcodeproj::Project.new("#{out}/OilVoiceMac.xcodeproj")
config = project.new_file("../../ios/Config.xcconfig")
sources = Dir["Sources/*.swift"].sort.map { |file| project.new_file("../../#{file}") }
assets = %w[Resources/AppIcon.icns THIRD_PARTY_NOTICES.md].map { |file| project.new_file("../../#{file}") }
assets << project.new_file("Licenses").tap { |ref| ref.last_known_file_type = "folder" }
libraries = Dir["vendor/speech.cpp/build/**/*.a"].sort.map { |file| %Q{"$(SRCROOT)/../../#{file}"} }
frameworks = %w[Accelerate Metal Foundation AppKit SwiftUI AVFoundation ApplicationServices Carbon
                Security Network CryptoKit ServiceManagement ScreenCaptureKit Vision ImageIO]
info = Xcodeproj::Plist.read_from_path("Resources/Info.plist")
["OilVoice", "OilVoice Dev"].each do |name|
  target = project.new_target(:application, name, :osx, "14.0")
  target.frameworks_build_phase.clear
  target.add_file_references(sources)
  target.add_resources(assets)
  identifier = info["CFBundleIdentifier"] + (name == "OilVoice" ? "" : ".dev")
  plist = info.merge("CFBundleIdentifier" => identifier, "CFBundleName" => name, "CFBundleDisplayName" => name)
  file = "#{identifier}.plist"
  Xcodeproj::Plist.write_to_path(plist, "#{out}/#{file}")
  target.build_configurations.each do |c|
    c.base_configuration_reference = config
    c.build_settings.delete("CODE_SIGN_IDENTITY[sdk=macosx*]")
    c.build_settings.merge!(
      "CODE_SIGN_STYLE" => "Automatic", "CODE_SIGN_ENTITLEMENTS" => "../../Resources/OilVoiceCloud.entitlements",
      "CODE_SIGN_IDENTITY" => "Apple Development", "ENABLE_HARDENED_RUNTIME" => "YES",
      "PRODUCT_NAME" => name, "EXECUTABLE_NAME" => "OilVoice", "PRODUCT_MODULE_NAME" => "OilVoice",
      "PRODUCT_BUNDLE_IDENTIFIER" => identifier, "INFOPLIST_FILE" => file,
      "SWIFT_VERSION" => "5.0", "SWIFT_OBJC_BRIDGING_HEADER" => "../../Sources/Bridge.h",
      "HEADER_SEARCH_PATHS" => ['"$(SRCROOT)/../../vendor/speech.cpp/include"'],
      "OTHER_LDFLAGS" => libraries + %w[-lc++ -lsqlite3] + frameworks.flat_map { |f| ["-framework", f] },
      "ARCHS" => "arm64", "MACOSX_DEPLOYMENT_TARGET" => "14.0"
    )
  end
  scheme = Xcodeproj::XCScheme.new
  scheme.configure_with_targets(target, nil, launch_target: true)
  scheme.save_as(project.path, name, true)
end
project.save
