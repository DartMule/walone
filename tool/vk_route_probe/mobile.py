"""Локальная HTTPS-проверка WebView. Запускать через общую очередь Flutter."""
import base64
import json
import os
import plistlib
from pathlib import Path
import subprocess
import sys
import tempfile


def main():
    if len(sys.argv) < 2:
        raise SystemExit("mobile.py <device-id> [flutter test options]")
    root = Path(__file__).resolve().parents[2]
    with tempfile.TemporaryDirectory(prefix="walone-test-") as directory:
        folder = Path(directory)
        raw = folder / "res/raw"
        raw.mkdir(parents=True)
        xml = folder / "res/xml"
        xml.mkdir()

        def openssl(*args):
            subprocess.run(["openssl", *args], cwd=folder, check=True)

        openssl("req", "-x509", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
                "-nodes", "-days", "1", "-subj", "/CN=Walone ephemeral test CA",
                "-addext", "basicConstraints=critical,CA:TRUE", "-keyout", "ca.key", "-out", "ca.pem")
        openssl("x509", "-in", "ca.pem", "-outform", "DER", "-out", "res/raw/walone_test_ca.der")
        openssl("req", "-newkey", "ec", "-pkeyopt", "ec_paramgen_curve:prime256v1",
                "-nodes", "-subj", "/CN=*.route-test.invalid", "-keyout", "server.key", "-out", "server.csr")
        (folder / "extensions").write_text(
            "basicConstraints=critical,CA:FALSE\nsubjectAltName=DNS:*.route-test.invalid\n"
            "extendedKeyUsage=serverAuth\nkeyUsage=digitalSignature\n")
        openssl("x509", "-req", "-in", "server.csr", "-CA", "ca.pem", "-CAkey", "ca.key",
                "-CAcreateserial", "-days", "1", "-extfile", "extensions", "-out", "server.pem")

        (xml / "walone_test.xml").write_text("""<network-security-config>
    <domain-config>
        <domain includeSubdomains="true">route-test.invalid</domain>
        <trust-anchors><certificates src="@raw/walone_test_ca"/></trust-anchors>
    </domain-config>
</network-security-config>""")
        manifest = (root / "android/app/src/debug/AndroidManifest.xml").read_text()
        (folder / "AndroidManifest.xml").write_text(manifest.replace("</manifest>",
            '<application android:networkSecurityConfig="@xml/walone_test" /></manifest>'))
        config = folder / "test.json"
        config.write_text(json.dumps({
            "WALONE_TEST_" + name: base64.b64encode((folder / path).read_bytes()).decode()
            for name, path in [("CA", "res/raw/walone_test_ca.der"), ("CERT", "server.pem"),
                               ("KEY", "server.key")]
        }))
        cmd = ["fvm", "flutter", "test", "--no-pub", "--concurrency=1", "-d", sys.argv[1],
               "--reporter=expanded", "--dart-define-from-file=" + str(config),
               *sys.argv[2:], "integration_test/mobile_vk_route_test.dart"]
        env = {**os.environ, "WALONE_TEST_TRUST": directory}
        if sys.platform == "darwin" and not sys.argv[1].startswith("emulator-"):
            # ATS проверяет цепочку повторно после WKNavigationDelegate.
            # Только Debug в симуляторе использует этот временный plist.
            info = plistlib.loads((root / "ios/Runner/Info.plist").read_bytes())
            ats = info.setdefault("NSAppTransportSecurity", {})
            ats.setdefault("NSExceptionDomains", {})["route-test.invalid"] = {
                "NSIncludesSubdomains": True, "NSExceptionAllowsInsecureHTTPLoads": True,
            }
            plist = folder / "Info.plist"
            plist.write_bytes(plistlib.dumps(info))
            settings = folder / "RouteTest.xcconfig"
            settings.write_text(f"WALONE_SIMULATOR_PLIST = {plist}\n")
            env["XCODE_XCCONFIG_FILE"] = str(settings)
        raise SystemExit(subprocess.call(cmd, cwd=root, env=env))


if __name__ == "__main__":
    main()
