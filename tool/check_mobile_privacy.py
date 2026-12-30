"""Проверка разрешений после сборки Android release и параметров целей iOS."""

import plistlib
from pathlib import Path
from xml.etree import ElementTree as ET


ROOT = Path(__file__).resolve().parents[1]
ANDROID = "{http://schemas.android.com/apk/res/android}"


def check(condition, message):
    if not condition:
        raise SystemExit(message)


def android():
    manifests = ROOT / "build/app/intermediates/merged_manifests/release"
    files = list(manifests.rglob("AndroidManifest.xml"))
    check(files, "Сначала выполните fvm flutter build apk --release")
    for path in files:
        check_manifest(ET.parse(path).getroot())
    print(f"Android release: проверены разрешения, экспорт компонентов и правила копирования ({len(files)})")


def check_manifest(manifest):
    allowed = {
        "android.permission." + name for name in (
            "INTERNET", "ACCESS_NETWORK_STATE", "ACCESS_WIFI_STATE",
            "CHANGE_WIFI_MULTICAST_STATE", "ACCESS_COARSE_LOCATION",
            "ACCESS_FINE_LOCATION", "CAMERA", "WAKE_LOCK", "POST_NOTIFICATIONS",
            "FOREGROUND_SERVICE", "FOREGROUND_SERVICE_MEDIA_PLAYBACK",
        )
    }
    allowed.add(manifest.attrib["package"] + ".DYNAMIC_RECEIVER_NOT_EXPORTED_PERMISSION")
    requested = {e.attrib[ANDROID + "name"] for e in manifest if e.tag.startswith("uses-permission")}
    check(not requested - allowed, f"Новые разрешения Android: {sorted(requested - allowed)}")
    app = manifest.find("application")
    for key in ("allowBackup", "fullBackupContent"):
        check(app.get(ANDROID + key) == "false", f"Проверьте android:{key}")
    check(app.get(ANDROID + "dataExtractionRules") == "@xml/data_extraction_rules",
          "Не подключены правила переноса данных")
    rules = ET.parse(ROOT / "android/app/src/main/res/xml/data_extraction_rules.xml")
    for section in ("cloud-backup", "device-transfer", "cross-platform-transfer[@platform='ios']"):
        domains = {e.get("domain") for e in rules.findall(section + "/exclude[@path='.']")}
        required = {"root", "file", "database", "sharedpref", "external",
                    "device_root", "device_file", "device_database", "device_sharedpref"}
        check(required <= domains, f"{section}: нет исключений для {sorted(required - domains)}")
    expected_permissions = {
        manifest.attrib["package"] + ".MainActivity": None,
        manifest.attrib["package"] + ".TimerTile": "android.permission.BIND_QUICK_SETTINGS_TILE",
        "com.ryanheise.audioservice.AudioService": "android.permission.MEDIA_CONTENT_CONTROL",
        "com.ryanheise.audioservice.MediaButtonReceiver": "android.permission.MEDIA_CONTENT_CONTROL",
        "androidx.profileinstaller.ProfileInstallReceiver": "android.permission.DUMP",
    }
    for component in app:
        if component.get(ANDROID + "exported") != "true":
            continue
        name = component.attrib[ANDROID + "name"]
        permission = component.get(ANDROID + "permission")
        check(name in expected_permissions and permission == expected_permissions[name],
              f"Проверьте доступ к {name}: {permission}")


def ios():
    for target in ("Runner", "WaloneShare", "WaloneWidgets"):
        folder = ROOT / "ios" / target
        info = plistlib.loads((folder / "Info.plist").read_bytes())
        prompts = {k for k in info if k.endswith("UsageDescription")}
        expected = {"NSLocationWhenInUseUsageDescription", "NSLocalNetworkUsageDescription",
                    "NSCameraUsageDescription"} if target == "Runner" else set()
        check(prompts == expected, f"{target}: проверьте запросы {prompts ^ expected}")
        rights = plistlib.loads((folder / f"{target}.entitlements").read_bytes())
        allowed = {"com.apple.security.application-groups": ["group.dev.soyjanks.walone"]}
        if target == "Runner":
            allowed["com.apple.developer.networking.wifi-info"] = True
            check(info.get("UIBackgroundModes") == ["audio"], "Проверьте фоновые режимы iOS")
        check(rights == allowed, f"Проверьте entitlements цели {target}")
    print("iOS: запросы разрешений и entitlements трёх целей проверены по исходникам")


if __name__ == "__main__":
    android()
    ios()
