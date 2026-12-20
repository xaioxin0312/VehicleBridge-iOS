#!/usr/bin/env python3
"""Linux orchestration contracts, NOT crypto or Keychain validation.
Copies production Types and Authorizer unchanged; preserves production ordered values,
WireAdapter and parser byte-for-byte. Replaces only OfficialCloudCrypto with an explicit
base64 test double and WatchCloudOuterAdapter with a failing default (tests inject codec).
Run from WSL: python3 tools/run_official_cloud_control_contract.py
On macOS, compile original sources with CommonCrypto/native WatchCloud dependencies instead.
"""
from pathlib import Path
import hashlib, json, os, shutil, subprocess, tempfile

repo = Path(__file__).resolve().parents[1]
source = repo / 'ios/VehicleBridge'
swift = os.environ.get('SWIFTC') or shutil.which('swiftc')
if not swift:
    candidate = Path.home() / 'swift-603/swift-6.0.3-RELEASE-ubuntu24.04/usr/bin/swiftc'
    if candidate.is_file():
        swift = str(candidate)
if not swift:
    raise SystemExit('Swift compiler not found: set SWIFTC to an installed swiftc')
test_source = repo / os.environ.get('CLOUD_TEST_FILE', 'tools/OfficialCloudControlContractTest.swift')
inputs = [source/'OfficialCloudTypes.swift', source/'OfficialCloudCrypto.swift', source/'OfficialCloudAuthorizer.swift', test_source]
hashes = {str(p.relative_to(repo)): hashlib.sha256(p.read_bytes()).hexdigest() for p in inputs}
crypto = inputs[1].read_text(encoding='utf-8')
start = crypto.index('public enum OfficialCloudCrypto {')
end = crypto.index('public enum OfficialCloudWireAdapter {')
shim = '''public enum OfficialCloudCrypto {
    public static func randomBytes(count: Int) throws -> Data { Data(repeating: 7, count: count) }
    public static func decodeBase64(_ text: String) throws -> Data {
        guard let data = Data(base64Encoded: text) else { throw OfficialCloudError.invalidBase64 }; return data
    }
    public static func key32(_ text: String) throws -> Data { try decodeBase64(text) }
    public static func encrypt(_ plaintext: String, base64Key: String) throws -> String {
        _ = try key32(base64Key); return "TEST-INNER:" + Data(plaintext.utf8).base64EncodedString()
    }
    public static func decrypt(_ ciphertext: String, base64Key: String) throws -> String {
        _ = try key32(base64Key)
        guard ciphertext.hasPrefix("TEST-INNER:"), let data = Data(base64Encoded: String(ciphertext.dropFirst(11))), let plain = String(data: data, encoding: .utf8) else { throw OfficialCloudError.invalidHex }
        return plain
    }
    public static func sign(_ params: OfficialCloudObject, signKey: String) throws -> String { "TEST-SIGNATURE" }
    public static func obfuscatedMD5(_ data: Data) -> String { "TEST-CHECKCODE" }
}
public struct WatchCloudOuterAdapter: OfficialCloudOuterCodec {
    public init() {}
    public func seal(_ data: Data, mode: OfficialCloudOuterMode) throws -> String { throw OfficialCloudError.outerModeUnsupported }
    public func open(_ encoded: String) throws -> Data { throw OfficialCloudError.outerModeUnsupported }
}

'''
# Only unavailable imports and the crypto implementation are substituted.
prefix = crypto[:start].replace('import Security\n', '').replace('import CryptoKit\n', '')
with tempfile.TemporaryDirectory(prefix='official-cloud-control-') as temp:
    temp = Path(temp)
    generated = temp/'TransparentCryptoFixture.swift'
    generated.write_text(prefix + shim + crypto[end:], encoding='utf-8')
    binary = temp/'contracts'
    command = [swift, '-swift-version', '5', '-gnone', '-parse-as-library', str(inputs[0]), str(generated), str(inputs[2]), str(inputs[3]), '-o', str(binary)]
    print('TRANSPARENT INJECTION: base64 crypto double, injected session loader and outer codec; no Apple crypto/Keychain test', flush=True)
    compiled = subprocess.run(command, text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT)
    print(compiled.stdout, flush=True)
    executed = None
    if compiled.returncode == 0:
        executed = subprocess.run([str(binary)], text=True, stdout=subprocess.PIPE, stderr=subprocess.STDOUT, timeout=60)
        print(executed.stdout, flush=True)
    changed = [str(p.relative_to(repo)) for p in inputs if hashlib.sha256(p.read_bytes()).hexdigest() != hashes[str(p.relative_to(repo))]]
    result = {'scope': 'orchestration transport contracts with transparent crypto/Keychain injection', 'test_source': str(test_source.relative_to(repo)), 'source_sha256': hashes, 'changed_during_run': changed, 'compile_exit_code': compiled.returncode, 'run_exit_code': executed.returncode if executed else None, 'compile_output': compiled.stdout, 'run_output': executed.stdout if executed else None}
    result['overall'] = 'PASS' if compiled.returncode == 0 and executed and executed.returncode == 0 and not changed else 'FAIL'
    output = repo / os.environ.get('CLOUD_TEST_RESULTS', 'tools/official-cloud-control-contract-results.json')
    output.write_text(json.dumps(result, indent=2), encoding='utf-8')
    print(json.dumps({k: result[k] for k in ('overall','compile_exit_code','run_exit_code','changed_during_run')}, indent=2), flush=True)
    raise SystemExit(0 if result['overall'] == 'PASS' else 1)
