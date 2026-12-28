"""Локальный архив Walone без тестового плагина. Ничего не загружает."""

import argparse
import plistlib
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
BUNDLE = "dev.soyjanks.walone"


def stage_sources(stage):
    paths = subprocess.check_output([
        "git", "ls-files", "-z", "--cached", "--others", "--exclude-standard",
        "--", ".fvmrc", ".metadata", "pubspec.yaml", "pubspec.lock", "ios", "lib", "assets",
        "native/vk_route.cpp", "native/vk_route.h",
    ], cwd=ROOT).decode().split("\0")
    for path in filter(None, paths):
        source = ROOT / path
        if source.is_file():
            (stage / path).parent.mkdir(parents=True, exist_ok=True)
            shutil.copyfile(source, stage / path)
    # Flutter 3.47 регистрирует нативные dev-плагины на iOS даже в release.
    spec = stage / "pubspec.yaml"
    text = spec.read_text()
    pattern = "  integration_test:\n    sdk: flutter\n"
    if text.count(pattern) != 1:
        raise RuntimeError("Проверьте объявление integration_test в pubspec.yaml")
    spec.write_text(text.replace(pattern, ""))
    return re.search(r"^version: (\S+)\+(\d+)$", text, re.M).groups()


def verify(archive, version, team):
    app = archive / "Products/Applications/Runner.app"
    verify_app(app, version, team)


def verify_app(app, version, team, distribution=False):
    if b"IntegrationTestPlugin" in (app / "Runner").read_bytes():
        raise RuntimeError("В архив попал integration_test")
    if not (app / "PrivacyInfo.xcprivacy").is_file():
        raise RuntimeError("Нет манифеста конфиденциальности")
    for bundle, suffix in [(app, ""), (app / "PlugIns/WaloneWidgets.appex", ".widgets"),
                           (app / "PlugIns/WaloneShare.appex", ".share")]:
        info = plistlib.loads((bundle / "Info.plist").read_bytes())
        if (info["CFBundleIdentifier"] != BUNDLE + suffix or
                (info["CFBundleShortVersionString"], info["CFBundleVersion"]) != version):
            raise RuntimeError(f"Проверьте версию и идентификатор {bundle.name}")
        if team:
            subprocess.run(["codesign", "--verify", "--strict", bundle], check=True)
            rights = plistlib.loads(subprocess.check_output(
                ["codesign", "-d", "--xml", "--entitlements", "-", bundle]))
            if (rights.get("application-identifier") != team + "." + BUNDLE + suffix or
                    "group." + BUNDLE not in rights.get("com.apple.security.application-groups", [])
                    or not suffix and not rights.get("com.apple.developer.networking.wifi-info")):
                raise RuntimeError(f"Проверьте права подписи {bundle.name}")
            if distribution and (rights.get("get-task-allow") or not rights.get("beta-reports-active")):
                raise RuntimeError(f"Проверьте профиль App Store Connect у {bundle.name}")


def export_ipa(archive, version, team, allow_updates):
    verify(archive, version, team)
    options = {
        "method": "app-store-connect",
        "destination": "export",
        "signingStyle": "automatic",
        "teamID": team,
        "manageAppVersionAndBuildNumber": False,
    }
    target = archive.parent / f"Walone-{'+'.join(version)}.ipa"
    if target.exists():
        raise FileExistsError(target)
    with tempfile.TemporaryDirectory(dir=archive.parent) as temp:
        work = Path(temp)
        config = work / "ExportOptions.plist"
        config.write_bytes(plistlib.dumps(options))
        cmd = ["xcodebuild", "-exportArchive", "-archivePath", archive,
               "-exportOptionsPlist", config, "-exportPath", work / "export"]
        if allow_updates:
            cmd.append("-allowProvisioningUpdates")
        subprocess.run(cmd, check=True)
        ipa, = (work / "export").glob("*.ipa")
        subprocess.run(["ditto", "-x", "-k", ipa, work / "unpacked"], check=True)
        app, = (work / "unpacked/Payload").glob("*.app")
        verify_app(app, version, team, distribution=True)
        ipa.rename(target)
        print(target)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    mode = parser.add_mutually_exclusive_group(required=True)
    mode.add_argument("--unsigned", action="store_true")
    mode.add_argument("--team", help="Team ID для автоматической подписи")
    parser.add_argument("--export-archive", type=Path,
                        help="Экспортировать существующий архив в локальный IPA для TestFlight")
    parser.add_argument("--allow-provisioning-updates", action="store_true",
                        help="Разрешить Xcode обновлять профили в Apple Developer")
    args = parser.parse_args()
    if args.allow_provisioning_updates and not args.team:
        parser.error("Обновление профилей требует --team")
    if args.team is not None and not re.fullmatch("[A-Z0-9]{10}", args.team):
        parser.error("Некорректный Team ID")
    if args.export_archive:
        if not args.team:
            parser.error("Экспорт требует --team")
        archive = args.export_archive.resolve(strict=True)
        info = plistlib.loads((archive / "Info.plist").read_bytes())["ApplicationProperties"]
        version = info["CFBundleShortVersionString"], info["CFBundleVersion"]
        if not re.fullmatch(r"[\w.-]+\+\d+", "+".join(version)):
            parser.error("Некорректная версия архива")
        export_ipa(archive, version, args.team, args.allow_provisioning_updates)
        return
    output = ROOT / "dist/ios"
    output.mkdir(parents=True, exist_ok=True)
    with tempfile.TemporaryDirectory(prefix="walone-ios-") as temp:
        stage = Path(temp)
        version = stage_sources(stage)
        archive = stage / "Walone.xcarchive"
        subprocess.run(["fvm", "flutter", "build", "ios", "--release", "--config-only",
                        "--no-codesign"], cwd=stage, check=True)
        cmd = ["xcodebuild", "archive", "-quiet", "-workspace", "ios/Runner.xcworkspace",
               "-scheme", "Runner", "-configuration", "Release", "-destination", "generic/platform=iOS",
               "-archivePath", archive]
        if args.team:
            cmd.extend(["CODE_SIGN_STYLE=Automatic", f"DEVELOPMENT_TEAM={args.team}"])
            if args.allow_provisioning_updates:
                cmd.append("-allowProvisioningUpdates")
        else:
            cmd.append("CODE_SIGNING_ALLOWED=NO")
        subprocess.run(cmd, cwd=stage, check=True)
        verify(archive, version, args.team)
        folder = tempfile.mkdtemp(prefix=f"Walone-{'+'.join(version)}-{args.team or 'unsigned'}-",
                                  dir=output)
        print(shutil.move(archive, folder))


if __name__ == "__main__":
    main()
