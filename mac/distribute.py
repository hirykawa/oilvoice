"""Developer ID で署名・公証された OilVoice.app を DMG と更新用 ZIP に収める。"""
import argparse
import os
from pathlib import Path
import plistlib
import re
import subprocess
import tempfile
import time

ROOT = Path(__file__).resolve().parents[1]
BUILD = ROOT / "build/notary"
INFO = plistlib.loads((ROOT / "Resources/Info.plist").read_bytes())
VERSION = INFO["CFBundleShortVersionString"]
BUNDLE = INFO["CFBundleIdentifier"]
DEST = ROOT / "dist" / VERSION


def run(*args, **kwargs):
    subprocess.run(args, check=True, **kwargs)


def require(condition, message):
    if not condition:
        raise SystemExit(message)


def submit(work):
    archive = work / "OilVoice.xcarchive"
    run("xcodebuild", "-project", "build/cloud/OilVoiceMac.xcodeproj",
        "-scheme", "OilVoice", "-configuration", "Release",
        "-destination", "generic/platform=macOS", "-derivedDataPath", BUILD / "DerivedData",
        "-archivePath", archive, "-allowProvisioningUpdates", "archive")
    check_paths(archive / "Products/Applications/OilVoice.app")
    run("xcodebuild", "-exportArchive", "-archivePath", archive,
        "-exportOptionsPlist", "mac/ExportOptions.plist", "-exportPath", work / "upload",
        "-allowProvisioningUpdates")


def export_notarized(archive, temp):
    for attempt in range(61):
        dest = temp / f"result-{attempt}"
        result = subprocess.run(["xcodebuild", "-exportNotarizedApp", "-archivePath", archive,
                                 "-exportPath", dest], text=True, stdout=subprocess.PIPE,
                                stderr=subprocess.STDOUT)
        if result.returncode == 0:
            return dest / "OilVoice.app"
        if "is processing and not ready for distribution" not in result.stdout:
            raise SystemExit(result.stdout)
        if attempt == 60:
            raise SystemExit("Apple が公証処理中です。後で --resume で再開してください。")
        print("Apple の公証待ち…", flush=True)
        time.sleep(20)


def check_paths(app):
    binary = (app / "Contents/MacOS/OilVoice").read_bytes()
    require(os.fsencode(Path.home()) + b"/" not in binary and os.fsencode(ROOT) + b"/" not in binary,
            "実行ファイルにローカルのパスが含まれます。音声ライブラリのビルド設定を確認してください。")


def verify(app, team):
    check_paths(app)
    info = plistlib.loads((app / "Contents/Info.plist").read_bytes())
    for key in ("CFBundleIdentifier", "CFBundleShortVersionString", "CFBundleVersion"):
        require(info[key] == INFO[key], f"{key} が製品版と一致しません")
    requirement = (f'identifier "{BUNDLE}" and anchor apple generic and '
                   'certificate 1[field.1.2.840.113635.100.6.2.6] exists and '
                   'certificate leaf[field.1.2.840.113635.100.6.1.13] exists and '
                   f'certificate leaf[subject.OU] = "{team}" and notarized')
    run("codesign", "--verify", "--deep", "--strict", "-R=" + requirement, app)
    run("xcrun", "stapler", "validate", app)
    run("spctl", "--assess", "--type", "execute", app)
    profile = plistlib.loads(subprocess.check_output([
        "security", "cms", "-D", "-i", app / "Contents/embedded.provisionprofile"]))
    require(profile.get("ProvisionsAllDevices") is True and not profile.get("ProvisionedDevices"),
            "配布用プロファイルが全端末を対象にしていません")
    ent = plistlib.loads(subprocess.check_output(["codesign", "-d", "--entitlements", "-", "--xml", app]))
    require(not ent.get("com.apple.security.get-task-allow") and
            ent.get("com.apple.security.device.audio-input") and
            ent.get("com.apple.developer.team-identifier") == team and
            ent.get("com.apple.developer.icloud-container-environment") == "Production" and
            "CloudDocuments" in ent.get("com.apple.developer.icloud-services", []),
            "署名の権限が製品版と一致しません")
    containers = list(INFO["NSUbiquitousContainers"])
    for key in ("com.apple.developer.icloud-container-identifiers",
                "com.apple.developer.ubiquity-container-identifiers"):
        require(ent.get(key) == containers and profile["Entitlements"].get(key) == containers,
                f"{key} が配布用プロファイルまたはアプリと一致しません")


def package(app, team, temp):
    # 配布物を実際に展開し、署名と公証チケットが両方に残ってからまとめて移動する。
    stage = temp / "image"
    stage.mkdir()
    run("ditto", app, stage / "OilVoice.app")
    (stage / "Applications").symlink_to("/Applications")
    out = temp / "output"
    out.mkdir()
    base = f"OilVoice-{VERSION}-macos-arm64"
    dmg, zipfile = out / (base + ".dmg"), out / (base + ".zip")
    run("hdiutil", "create", "-quiet", "-volname", "OilVoice", "-srcfolder", stage,
        "-format", "UDZO", dmg)
    run("ditto", "-c", "-k", "--keepParent", app, zipfile)
    run("ditto", "-x", "-k", zipfile, temp / "zip")
    verify(temp / "zip/OilVoice.app", team)
    mount = temp / "mount"
    mount.mkdir()
    run("hdiutil", "attach", "-quiet", "-readonly", "-nobrowse", "-mountpoint", mount, dmg)
    try:
        verify(mount / "OilVoice.app", team)
    finally:
        run("hdiutil", "detach", "-quiet", mount)
    with (out / "SHA256SUMS.txt").open("wb") as sums:
        run("shasum", "-a", "256", dmg.name, zipfile.name, cwd=out, stdout=sums)
    run("shasum", "-a", "256", "-c", "SHA256SUMS.txt", cwd=out)
    out.rename(DEST)
    print(f"配布物の検証完了: {DEST}")


def main():
    os.chdir(ROOT)
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--resume", type=Path, help="公証に提出した作業ディレクトリ")
    args = parser.parse_args()
    require(re.fullmatch(r"\d+\.\d+\.\d+", VERSION), "版番号を確認してください")
    require(not DEST.exists(), f"{DEST} は作成済みです。版番号を確認してください")
    BUILD.mkdir(parents=True, exist_ok=True)
    work = args.resume or Path(tempfile.mkdtemp(prefix=VERSION + "-", dir=BUILD))
    if not args.resume:
        submit(work)
    archive = work / "OilVoice.xcarchive"
    props = plistlib.loads((archive / "Info.plist").read_bytes())["ApplicationProperties"]
    team = props["Team"]
    require(re.fullmatch(r"[A-Z0-9]{10}", team), "署名チームを確認できません")
    DEST.parent.mkdir(exist_ok=True)
    with tempfile.TemporaryDirectory(dir=BUILD) as tmp:
        temp = Path(tmp)
        print(f"公証結果の再取得: python3 mac/distribute.py --resume {work}", flush=True)
        app = export_notarized(archive, temp)
        verify(app, team)
        package(app, team, temp)


if __name__ == "__main__":
    main()
