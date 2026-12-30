import base64
import hashlib
from pathlib import Path
import plistlib
import tempfile
import unittest
from unittest.mock import patch
import xml.etree.ElementTree as ET

from tool import publish_macos as release


class PublicationTest(unittest.TestCase):
    def test_signed_apk_and_dmg_share_release_and_checksums(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            archive = directory / 'Walone-0.1.15-20-macos.dmg'
            archive.write_bytes(b'dmg')
            def sign_apk(store, alias, fingerprint, destination, *, keychain, abi):
                self.assertEqual((store, alias, fingerprint, keychain),
                                 ('store', 'walone-release', release.ANDROID_CERT, True))
                destination.mkdir(parents=True)
                signed = destination / 'Walone-0.1.15+20.apk'
                signed.write_bytes(abi.encode())
                return signed

            with patch.object(release, 'run') as run, patch.object(
                    release, 'sign_release', side_effect=sign_apk):
                result = release.prepare_android('flutter', 'store', directory, '0.1.15', 20,
                                                 skip_build=False)
                self.assertEqual(run.call_args_list[0].args,
                                 ('flutter', 'build', 'apk', '--release', '--split-per-abi'))
            assets = release.release_assets(archive, result, '0.1.15', 20)
            expected = {archive.name: b'dmg', 'Walone-0.1.15-20-android.apk': b'universal'}
            for abi in ('armeabi-v7a', 'arm64-v8a', 'x86_64'):
                expected[f'Walone-0.1.15-20-android-{abi}.apk'] = abi.encode()
            self.assertCountEqual(assets, [*expected, 'appcast.xml', 'SHA256SUMS'])
            for name, data in expected.items():
                self.assertEqual((directory / name).read_bytes(), data)
            self.assertCountEqual((directory / 'SHA256SUMS').read_text().splitlines(), [
                f'{hashlib.sha256(data).hexdigest()}  {name}' for name, data in expected.items()
            ])

    def test_skip_build_still_rejects_mismatched_android_version(self):
        with patch.object(release, 'run') as run, patch.object(
                release, 'sign_release', return_value=Path('Walone-0.1.15+19.apk')):
            with self.assertRaisesRegex(RuntimeError, 'Версии APK'):
                release.prepare_android('flutter', 'store', Path('.'), '0.1.15', 20,
                                        skip_build=True)
            run.assert_called_once_with(release.sys.executable, '-m', 'tool.check_mobile_privacy')

    def test_metadata_rejects_wrong_feed_key_and_build(self):
        with tempfile.TemporaryDirectory() as temporary:
            app = Path(temporary) / 'Walone.app'
            (app / 'Contents').mkdir(parents=True)
            metadata = {
                'CFBundleIdentifier': release.BUNDLE_ID,
                'CFBundleShortVersionString': '0.1.0',
                'CFBundleVersion': '1',
                'SUFeedURL': release.FEED_URL,
                'SUPublicEDKey': base64.b64encode(bytes(32)).decode(),
            }
            for changed in [{}, {'SUFeedURL': 'https://example.com/appcast.xml'},
                            {'SUPublicEDKey': 'placeholder'}, {'CFBundleVersion': '0'},
                            {'CFBundleShortVersionString': '../1'}]:
                with self.subTest(changed=changed):
                    (app / 'Contents/Info.plist').write_bytes(plistlib.dumps(metadata | changed))
                    if changed:
                        with self.assertRaises(RuntimeError):
                            release.read_metadata(app)
                    else:
                        self.assertEqual(release.read_metadata(app)[1:], ('0.1.0', 1))

    def test_appcast_requires_matching_build_url_length_and_signature(self):
        with tempfile.TemporaryDirectory() as temporary:
            directory = Path(temporary)
            archive = directory / 'Walone-0.1.0-1-macos.dmg'
            archive.write_bytes(b'archive')
            feed = directory / 'appcast.xml'
            root = ET.Element('rss')
            item = ET.SubElement(ET.SubElement(root, 'channel'), 'item')
            version = ET.SubElement(item, f'{{{release.SPARKLE_NAMESPACE}}}version')
            version.text = '1'
            attributes = {
                'url': f'https://github.com/{release.REPOSITORY}/releases/download/v0.1.0/{archive.name}',
                'length': str(archive.stat().st_size),
                f'{{{release.SPARKLE_NAMESPACE}}}edSignature': 'signature',
            }
            enclosure = ET.SubElement(item, 'enclosure', attributes)
            ET.ElementTree(root).write(feed)
            release.validate_feed(feed, '0.1.0', 1, archive)
            for key, value in [('url', 'https://example.com/app.dmg'), ('length', '0'),
                               (f'{{{release.SPARKLE_NAMESPACE}}}edSignature', '')]:
                enclosure.attrib = attributes | {key: value}
                ET.ElementTree(root).write(feed)
                with self.subTest(key=key), self.assertRaises(RuntimeError):
                    release.validate_feed(feed, '0.1.0', 1, archive)
            enclosure.attrib = attributes
            version.text = '2'
            ET.ElementTree(root).write(feed)
            with self.assertRaises(RuntimeError):
                release.validate_feed(feed, '0.1.0', 1, archive)


if __name__ == '__main__':
    unittest.main()
