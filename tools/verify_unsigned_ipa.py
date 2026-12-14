"""Verify an unsigned device IPA against the packaged app; no signing/install claim."""
import hashlib
import json
from pathlib import Path
import plistlib
import stat
import struct
import sys
import zipfile


def verify(ipa, app, source_plist):
    ipa, app = Path(ipa), Path(app)
    info = plistlib.loads((app / 'Info.plist').read_bytes())
    expected = plistlib.loads(Path(source_plist).read_bytes())
    for key in ('CFBundleDisplayName', 'CFBundleShortVersionString', 'CFBundleVersion'):
        if info.get(key) != expected.get(key):
            raise ValueError(f'Bundle/source mismatch: {key}')
    for key in ('CFBundleIdentifier', 'CFBundleExecutable'):
        value = info.get(key)
        if not isinstance(value, str) or not value or '$' in value:
            raise ValueError(f'Unresolved bundle field: {key}')
    executable = info['CFBundleExecutable']
    if '/' in executable or '\\' in executable or executable in ('.', '..'):
        raise ValueError('Invalid executable name')
    if info.get('CFBundlePackageType') != 'APPL' or info.get('CFBundleSupportedPlatforms') != ['iPhoneOS']:
        raise ValueError('Expected an iPhoneOS application')
    binary = app / executable
    if binary.is_symlink() or not binary.is_file() or not binary.stat().st_mode & 0o111:
        raise ValueError('Missing executable file or executable permission')
    data = binary.read_bytes()
    # Validate the complete mach_header_64 and bounded load-command table.
    if len(data) < 32:
        raise ValueError('Truncated Mach-O header')
    magic, cpu, subtype, kind, count, size, flags, reserved = struct.unpack_from('<8I', data)
    if (magic, cpu, subtype, kind) != (0xfeedfacf, 0x100000c, 0, 2):
        raise ValueError('Expected thin arm64 Mach-O executable')
    end = 32 + size
    if end > len(data) or count > size // 8:
        raise ValueError('Truncated Mach-O load commands')
    offset = 32
    platforms = []
    for _ in range(count):
        if offset + 8 > end:
            raise ValueError('Missing Mach-O load command')
        command, length = struct.unpack_from('<2I', data, offset)
        if length < 8 or length % 8 or offset + length > end:
            raise ValueError('Invalid Mach-O load command size')
        if command == 0x32:  # LC_BUILD_VERSION
            if length < 24:
                raise ValueError('Truncated LC_BUILD_VERSION')
            platform, minimum, sdk, tools = struct.unpack_from('<4I', data, offset + 8)
            if length != 24 + tools * 8:
                raise ValueError('Invalid build-tool table')
            platforms.append(platform)
        offset += length
    if offset != end or platforms != [2]:  # PLATFORM_IOS, not IOSSIMULATOR (7).
        raise ValueError('Expected one iOS device build-version command')
    prefix = f'Payload/{app.name}/'
    files = {}
    for path in app.rglob('*'):
        name = prefix + path.relative_to(app).as_posix()
        if path.is_symlink():
            import os
            files[name] = os.readlink(path).encode()
        elif path.is_file():
            files[name] = path.read_bytes()
    with zipfile.ZipFile(ipa) as archive:
        names = archive.namelist()
        if len(names) != len(set(names)):
            raise ValueError('Duplicate ZIP entries')
        if any(name.startswith('/') or '\\' in name or '..' in name.split('/') for name in names):
            raise ValueError('Invalid ZIP path')
        if archive.testzip() is not None:
            raise ValueError('ZIP CRC mismatch')
        entries = {entry.filename: entry for entry in archive.infolist() if not entry.is_dir()}
        if set(entries) != set(files):
            raise ValueError('ZIP/app file set mismatch')
        for name, data in files.items():
            path = app / name[len(prefix):]
            if stat.S_ISLNK(entries[name].external_attr >> 16) != path.is_symlink():
                raise ValueError(f'ZIP/app symlink type mismatch: {name}')
            if archive.read(name) != data:
                raise ValueError(f'ZIP/app bytes mismatch: {name}')
        mode = entries[prefix + executable].external_attr >> 16
        if not stat.S_ISREG(mode) or not mode & 0o111:
            raise ValueError('ZIP executable permission missing')
    return {'ipa_structure': 'PASS', 'packaged_file_count': len(files),
            'bundle_identifier': info['CFBundleIdentifier'],
            'bundle_version': info['CFBundleShortVersionString'],
            'bundle_build': info['CFBundleVersion'],
            'ipa_sha256': hashlib.sha256(ipa.read_bytes()).hexdigest()}


if __name__ == '__main__':
    print(json.dumps(verify(*sys.argv[1:]), indent=2))
