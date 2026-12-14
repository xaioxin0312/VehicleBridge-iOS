"""Synthetic archive checks only; fixtures are not runnable Apple binaries."""
import copy
from pathlib import Path
import plistlib
import struct
import tempfile
import unittest
import zipfile
from verify_unsigned_ipa import verify


class ArchiveChecks(unittest.TestCase):
    def setUp(self):
        self.temp = tempfile.TemporaryDirectory()
        self.addCleanup(self.temp.cleanup)
        self.root = Path(self.temp.name)
        self.app = self.root / 'VehicleBridge.app'
        self.app.mkdir()
        self.info = dict(CFBundleDisplayName='迪联管家', CFBundleShortVersionString='0.3.0',
                         CFBundleVersion='3', CFBundleIdentifier='test.vehicle',
                         CFBundleExecutable='VehicleBridge', CFBundlePackageType='APPL',
                         CFBundleSupportedPlatforms=['iPhoneOS'])
        self.source = self.root / 'source.plist'
        self.source.write_bytes(plistlib.dumps(self.info))
        self.binary = self.app / 'VehicleBridge'
        self.binary.write_bytes(struct.pack('<8I', 0xfeedfacf, 0x100000c, 0, 2, 1, 24, 0, 0)
                                + struct.pack('<6I', 0x32, 24, 2, 0x100000, 0x100000, 0))
        self.binary.chmod(0o755)
        self.ipa = self.root / 'test.ipa'

    def pack(self, info=None, replacement=None, extra=None, mode=None):
        (self.app / 'Info.plist').write_bytes(plistlib.dumps(info or self.info))
        with zipfile.ZipFile(self.ipa, 'w') as archive:
            for file in self.app.iterdir():
                entry = zipfile.ZipInfo.from_file(file, 'Payload/VehicleBridge.app/' + file.name)
                if mode is not None and file == self.binary:
                    entry.external_attr = mode << 16
                archive.writestr(entry, replacement if replacement is not None and file == self.binary else file.read_bytes())
            if extra:
                archive.writestr(extra, b'x')

    def check_bad(self):
        with self.assertRaises(ValueError):
            verify(self.ipa, self.app, self.source)

    def test_valid(self):
        self.pack()
        self.assertEqual(verify(self.ipa, self.app, self.source)['ipa_structure'], 'PASS')

    def test_version_mismatch(self):
        info = copy.deepcopy(self.info); info['CFBundleVersion'] = '2'
        self.pack(info); self.check_bad()

    def test_unresolved_identifier(self):
        info = copy.deepcopy(self.info); info['CFBundleIdentifier'] = '$(ID)'
        self.pack(info); self.check_bad()

    def test_simulator(self):
        info = copy.deepcopy(self.info); info['CFBundleSupportedPlatforms'] = ['iPhoneSimulator']
        self.pack(info); self.check_bad()

    def test_executable_traversal(self):
        info = copy.deepcopy(self.info); info['CFBundleExecutable'] = '../other'
        self.pack(info); self.check_bad()

    def test_invalid_binary(self):
        self.binary.write_bytes(b'not Mach-O'); self.pack(); self.check_bad()

    def test_wrong_architecture(self):
        self.binary.write_bytes(struct.pack('<IIII', 0xfeedfacf, 0x1000007, 3, 2))
        self.pack(); self.check_bad()

    def test_zip_bytes_changed(self):
        self.pack(replacement=b'changed'); self.check_bad()

    def test_unexpected_file(self):
        self.pack(extra='Other.app/file'); self.check_bad()

    def test_zip_traversal(self):
        self.pack(extra='../file'); self.check_bad()

    def test_missing_zip_executable_permission(self):
        self.pack(mode=0o100644); self.check_bad()

    def test_truncated_header(self):
        self.binary.write_bytes(self.binary.read_bytes()[:16]); self.pack(); self.check_bad()

    def test_truncated_commands(self):
        self.binary.write_bytes(self.binary.read_bytes()[:-1]); self.pack(); self.check_bad()

    def test_simulator_command(self):
        data = bytearray(self.binary.read_bytes()); struct.pack_into('<I', data, 40, 7)
        self.binary.write_bytes(data); self.pack(); self.check_bad()

    def test_invalid_command_size(self):
        data = bytearray(self.binary.read_bytes()); struct.pack_into('<I', data, 36, 7)
        self.binary.write_bytes(data); self.pack(); self.check_bad()

    def test_missing_platform_command(self):
        data = bytearray(self.binary.read_bytes()); struct.pack_into('<I', data, 32, 1)
        self.binary.write_bytes(data); self.pack(); self.check_bad()

    def test_invalid_tools_count(self):
        data = bytearray(self.binary.read_bytes()); struct.pack_into('<I', data, 52, 1)
        self.binary.write_bytes(data); self.pack(); self.check_bad()

    def test_preserved_symlink(self):
        import os
        import stat
        self.pack()
        link = self.app / 'binary-link'
        link.symlink_to('VehicleBridge')
        with zipfile.ZipFile(self.ipa, 'a') as archive:
            entry = zipfile.ZipInfo('Payload/VehicleBridge.app/binary-link')
            entry.create_system = 3
            entry.external_attr = (stat.S_IFLNK | 0o777) << 16
            archive.writestr(entry, os.readlink(link).encode())
        self.assertEqual(verify(self.ipa, self.app, self.source)['ipa_structure'], 'PASS')

    def test_duplicate_entry(self):
        self.pack()
        import warnings
        with warnings.catch_warnings():
            warnings.simplefilter('ignore', UserWarning)
            with zipfile.ZipFile(self.ipa, 'a') as archive:
                archive.writestr('Payload/VehicleBridge.app/Info.plist', b'duplicate')
        self.check_bad()


if __name__ == '__main__':
    unittest.main()
