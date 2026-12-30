"""Подписать локальный release APK Walone и проверить сертификат. Без публикации."""

import argparse
import hashlib
import os
from pathlib import Path
import re
import shutil
import subprocess
import tempfile


ROOT = Path(__file__).resolve().parents[1]
APK_DIR = ROOT / "build/app/outputs/apk/release"
ABIS = ("armeabi-v7a", "arm64-v8a", "x86_64")
APP = "dev.soyjanks.walone"


def check_certificate(report, fingerprint):
    digests = re.findall(r"^Signer #\d+ certificate SHA-256 digest: (\w+)$", report, re.M)
    if digests != [fingerprint] or "CN=Android Debug" in report:
        raise RuntimeError("APK подписан неожиданным сертификатом")


def sign(tools, store, alias, fingerprint, destination, password=None, *, abi=None):
    suffix = f"-{abi}" if abi else ""
    apk = APK_DIR / f"app{suffix}-release-unsigned.apk"
    badging = subprocess.check_output([tools / "aapt", "dump", "badging", apk], text=True)
    version = re.search(r"^version: ([\w.-]+)\+(\d+)$", (ROOT / "pubspec.yaml").read_text(), re.M)
    name, code = version.groups()
    if not badging.startswith(f"package: name='{APP}' versionCode='{code}' versionName='{name}'") or (
            "application-debuggable" in badging):
        raise RuntimeError("Нужна актуальная release-сборка Walone")
    if abi:
        native = re.search(r"^native-code:(.*)$", badging, re.M)
        actual = set(re.findall(r"'([^']+)'", native[1])) if native else set()
        expected = set(ABIS) if abi == "universal" else {abi}
        if actual != expected:
            raise RuntimeError(f"Неверные архитектуры в {apk.name}: {sorted(actual)}")
    destination.mkdir(parents=True, exist_ok=True)
    target = destination / f"Walone-{name}+{code}.apk"
    checksum = target.with_suffix(".apk.sha256")
    if target.exists() or checksum.exists():
        raise FileExistsError(f"Выпуск {name}+{code} уже существует")
    signer = tools / "apksigner"
    with tempfile.TemporaryDirectory(dir=destination) as folder:
        output = Path(folder) / target.name
        cmd = [signer, "sign", "--ks", store, "--ks-key-alias", alias,
               "--v4-signing-enabled", "false", "--out", output, apk]
        subprocess.run(cmd, check=True, input=password)
        subprocess.run([tools / "zipalign", "-c", "-P", "16", "4", output], check=True)
        report = subprocess.check_output(
            [signer, "verify", "--verbose", "--print-certs", output], text=True)
        check_certificate(report, fingerprint)
        with output.open("rb") as stream:
            digest = hashlib.file_digest(stream, "sha256").hexdigest()
        os.link(output, target)
        with checksum.open("x") as stream:
            stream.write(f"{digest}  {target.name}\n")
        print(target, digest, sep="\n")
    return target


def sign_release(store, alias, fingerprint, destination, *, tools=None, keychain=False, abi=None):
    if tools is None:
        sdk = Path(os.environ.get("ANDROID_HOME", Path.home() / "Library/Android/sdk"))
        tools = sdk / "build-tools/36.0.0"
    store = store.expanduser().resolve(strict=True)
    if store.is_relative_to(ROOT) or store.name == "debug.keystore":
        raise RuntimeError("Храните отдельный ключ выпуска вне проекта")
    if not shutil.which("java") and not os.getenv("JAVA_HOME"):
        raise RuntimeError("Укажите JAVA_HOME")
    password = None
    if keychain:
        password = subprocess.check_output([
            "security", "find-generic-password", "-s", APP + ".android.signing",
            "-a", alias, "-w",
        ])
    return sign(tools, store, alias, fingerprint, destination, password, abi=abi)


def main():
    parser = argparse.ArgumentParser(description=__doc__)
    parser.add_argument("--keystore", type=Path, required=True)
    parser.add_argument("--alias", required=True)
    parser.add_argument("--cert-sha256", required=True)
    parser.add_argument("--keychain", action="store_true", help="Пароль из Связки ключей macOS")
    parser.add_argument("--tools", type=Path)
    args = parser.parse_args()
    fingerprint = args.cert_sha256.lower().replace(":", "")
    if not re.fullmatch("[0-9a-f]{64}", fingerprint):
        parser.error("Нужен SHA-256 сертификата подписи")
    sign_release(args.keystore, args.alias, fingerprint, ROOT / "dist/android",
                 tools=args.tools, keychain=args.keychain)


if __name__ == "__main__":
    main()
