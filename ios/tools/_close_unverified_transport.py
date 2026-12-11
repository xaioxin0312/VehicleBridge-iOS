from pathlib import Path

ROOT = Path(__file__).resolve().parents[1]
changes = {}
def patch(relative, old, new, count=1):
    path = ROOT / relative
    text = changes.get(path, path.read_text(encoding='utf-8'))
    actual = text.count(old)
    if actual != count:
        raise AssertionError(f'{relative}: expected {count} matches, got {actual}: {old[:100]!r}')
    changes[path] = text.replace(old, new)

h = 'VehicleBridge/Key/SKBLEManager.h'
patch(h, '@property(nonatomic,readonly) BOOL bindingMatchesSelection;', '''@property(nonatomic,readonly) BOOL bindingMatchesSelection;
@property(nonatomic,readonly) BOOL targetConfigurationComplete;
@property(nonatomic,readonly) BOOL protocolSendEnabled; /* NO: reference codec is not validated for this target. */
@property(nonatomic,readonly,copy) NSString *targetConfigurationStatus;''')
patch(h, '- (void)removeKey; /* Disconnect and delete this app\'s single key only. */', '''- (void)removeKey; /* Disconnect and delete this app's single key only. */
- (BOOL)importTargetJSON:(NSData *)data error:(NSError **)error NS_SWIFT_NAME(importTarget(json:));
- (void)clearTargetConfiguration; /* In-memory only; never inferred from advertisements. */''')

m = 'VehicleBridge/Key/SKBLEManager.m'
patch(m, 'NSString *_boundIdentifier, *_keychainService;', '''NSString *_boundIdentifier, *_keychainService;
    NSString *_targetIdentifier;
    CBUUID *_targetServiceUUID, *_targetWriteUUID, *_targetNotifyUUID;
    NSNumber *_nextCounter;
    BOOL _targetRulesComplete;''')
patch(m, '- (NSNumber *)signalRSSI { return self.RSSI; }', '''- (NSNumber *)signalRSSI { return self.RSSI; }
- (BOOL)targetMatchesSelection { return _targetIdentifier && [_targetIdentifier isEqualToString:self.selectedIdentifier]; }
- (BOOL)targetConfigurationComplete {
    return [self targetMatchesSelection] && _targetServiceUUID && _targetWriteUUID && _targetNotifyUUID
        && _nextCounter && _targetRulesComplete;
}
- (BOOL)protocolSendEnabled {
    // A user-supplied profile is not proof of codec compatibility. There is no runtime override.
    // The retained reference codec differs from protocol-lab; no authentication/control may leave it.
    return NO;
}
- (NSString *)targetConfigurationStatus {
    if (![self targetMatchesSelection]) return @"未验证：请为当前所选设备显式导入目标配置；无默认车型 GATT";
    if (!self.targetConfigurationComplete) return @"未验证：目标配置缺少 GATT、nextCounter 或协议规则；仅扫描与只读识别";
    return @"目标参数已显式绑定，但参考 codec 尚未与目标协议核对；认证与控制发送关闭";
}''')
patch(m, '#pragma mark - Public foreground discovery and import', '''#pragma mark - Explicit target profile; declarations never enable transport

- (BOOL)importTargetJSON:(NSData *)data error:(NSError **)error {
    __block BOOL ok = NO; __block NSError *failure = nil;
    SKMain(^{
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive || self.hasOutstandingOperations) {
            SKError(&failure, 20, @"请回到前台、停止扫描并等待所有旧连接结束后导入目标配置"); return;
        }
        if (!self.selectedIdentifier || ![data isKindOfClass:NSData.class] || data.length == 0 || data.length > 4096) {
            SKError(&failure, 21, @"请先选择设备；目标 JSON 需为 1 至 4096 字节"); return;
        }
        id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        NSSet *allowed = [NSSet setWithArray:@[@"peripheralIdentifier", @"serviceUUID", @"writeUUID", @"notifyUUID",
            @"nextCounter", @"protocolFamily", @"crcRule", @"derivationRule", @"txFraming", @"rxFraming"]];
        if (![json isKindOfClass:NSDictionary.class] || ![[NSSet setWithArray:[json allKeys]] isSubsetOfSet:allowed]) {
            SKError(&failure, 22, @"目标 JSON 含未知字段；此文件不接受钥匙材料或验证开关"); return;
        }
        id identifier = json[@"peripheralIdentifier"];
        NSUUID *peer = [identifier isKindOfClass:NSString.class] ? [[NSUUID alloc] initWithUUIDString:identifier] : nil;
        if (!peer || ![peer.UUIDString isEqualToString:self.selectedIdentifier]) {
            SKError(&failure, 23, @"peripheralIdentifier 必须精确匹配当前明确选择的 CoreBluetooth UUID"); return;
        }
        NSMutableArray *uuids = [NSMutableArray array];
        for (NSString *name in @[@"serviceUUID", @"writeUUID", @"notifyUUID"]) {
            id value = json[name]; NSUUID *uuid = [value isKindOfClass:NSString.class] ? [[NSUUID alloc] initWithUUIDString:value] : nil;
            if (value && !uuid) { SKError(&failure, 24, @"GATT 参数必须为完整 128 位 UUID；缺失参数可省略，保持未验证"); return; }
            [uuids addObject:uuid ? [CBUUID UUIDWithString:uuid.UUIDString] : NSNull.null];
        }
        if (uuids[1] != NSNull.null && [uuids[1] isEqual:uuids[2]]) {
            SKError(&failure, 25, @"writeUUID 与 notifyUUID 必须分别配置"); return;
        }
        id counter = json[@"nextCounter"];
        BOOL integer = [counter isKindOfClass:NSNumber.class]
            && CFGetTypeID((__bridge CFTypeRef)counter) != CFBooleanGetTypeID()
            && !CFNumberIsFloatType((__bridge CFNumberRef)counter);
        if (counter && (!integer || [counter compare:@0] == NSOrderedAscending || [counter compare:@65535] == NSOrderedDescending)) {
            SKError(&failure, 26, @"nextCounter 必须为明确的 0 至 65535 整数；不猜测、不自动递增或补值"); return;
        }
        BOOL rulesComplete = YES;
        for (NSString *name in @[@"protocolFamily", @"crcRule", @"derivationRule", @"txFraming", @"rxFraming"]) {
            id value = json[name];
            if (!value) { rulesComplete = NO; continue; }
            if (![value isKindOfClass:NSString.class] || [value length] == 0 || [value length] > 120) {
                SKError(&failure, 27, @"协议规则必须为 1 至 120 字符的说明；规则声明不代表验证通过"); return;
            }
        }
        if (json[@"protocolFamily"] && ![json[@"protocolFamily"] isEqual:@"dkey"]) rulesComplete = NO;
        self->_targetIdentifier = peer.UUIDString;
        self->_targetServiceUUID = uuids[0] == NSNull.null ? nil : uuids[0];
        self->_targetWriteUUID = uuids[1] == NSNull.null ? nil : uuids[1];
        self->_targetNotifyUUID = uuids[2] == NSNull.null ? nil : uuids[2];
        self->_nextCounter = counter; self->_targetRulesComplete = rulesComplete;
        self.status = self.targetConfigurationStatus;
        [self note:@"TARGET_PROFILE_DECLARED_UNVERIFIED"]; ok = YES;
    });
    if (!ok && error) *error = failure;
    return ok;
}
- (void)clearTargetConfiguration {
    SKMain(^{
        [self stopScanInternal];
        [self endLink:@"目标配置已清除；车辆状态未知" code:@"TARGET_PROFILE_CLEARED" cancel:YES];
        self->_targetIdentifier = nil; self->_targetServiceUUID = nil;
        self->_targetWriteUUID = nil; self->_targetNotifyUUID = nil;
        self->_nextCounter = nil; self->_targetRulesComplete = NO;
        self.status = self.targetConfigurationStatus; [self changed];
    });
}

#pragma mark - Public foreground discovery and import''')
patch(m, '(p[20] == 16 || p[20] == 32)', 'p[20] == 16')
patch(m, '(length != 16 && length != 32)', 'length != 16')
patch(m, '(ascii.length != 32 && ascii.length != 64)', 'ascii.length != 32')
patch(m, '(length == 16 || length == 32)', 'length == 16')
patch(m, 'dkey 必须恰好为 16 或 32 字节的十六进制，无空白或前缀', 'dkey 必须恰好为 16 字节的十六进制，无空白或前缀')
patch(m, '        && (_probe || [_boundIdentifier isEqualToString:self.selectedIdentifier]);', '        && (_probe || ([self targetMatchesSelection] && [_boundIdentifier isEqualToString:self.selectedIdentifier]));')
patch(m, '''- (void)connect {
    SKMain(^{''', '''- (void)connect {
    SKMain(^{
        if (!self.protocolSendEnabled) {
            self.status = self.targetConfigurationStatus;
            [self note:@"UNVERIFIED_CODEC_TRANSPORT_CLOSED"]; return;
        }''')
patch(m, 'if ([uuid isEqual:[CBUUID UUIDWithString:@SK_SERVICE_UUID]]) return [@"DKEY · " stringByAppendingString:uuid.UUIDString];', 'if ([self targetMatchesSelection] && [uuid isEqual:_targetServiceUUID]) return [@"已配置目标服务（未验证） · " stringByAppendingString:uuid.UUIDString];')
patch(m, '@"dkeyAdvertised":@([uuids containsObject:[CBUUID UUIDWithString:@SK_SERVICE_UUID]])', '@"configuredServiceAdvertised":@([identifier isEqualToString:_targetIdentifier] && _targetServiceUUID && [uuids containsObject:_targetServiceUUID])')
patch(m, '''    if ([identifier isEqualToString:self.selectedIdentifier]) self.RSSI = RSSI;
    [self publishDevices];''', '''    if ([identifier isEqualToString:self.selectedIdentifier]) {
        self.RSSI = RSSI;
        // Observation-only callback; the coordinator has no automatic-send path.
        if (self.onRSSI) self.onRSSI(RSSI.intValue);
    }
    [self publishDevices];''')
patch(m, 'if ([service.UUID isEqual:[CBUUID UUIDWithString:@SK_SERVICE_UUID]]) {', 'if ([self targetMatchesSelection] && [service.UUID isEqual:_targetServiceUUID]) {', 2)
patch(m, '[CBUUID UUIDWithString:@SK_WRITE_UUID]', '_targetWriteUUID', 2)
patch(m, '[CBUUID UUIDWithString:@SK_NOTIFY_UUID]', '_targetNotifyUUID', 2)
patch(m, '    if (_probe || ![self activePeer:_peer] || _peer.state != CBPeripheralStateConnected || ![self foreground]', '    if (!self.protocolSendEnabled || _probe || ![self activePeer:_peer] || _peer.state != CBPeripheralStateConnected || ![self foreground]')
patch(m, 'BOOL initialized = accepted && (_dkeyLength == 16 || _dkeyLength == 32)', 'BOOL initialized = accepted && _dkeyLength == 16')
patch(m, 'if (control != SK_LOCK && control != SK_UNLOCK) rejection =', 'if (!self.protocolSendEnabled) rejection = @"目标协议尚未验证；本构建的认证与控制发送通道关闭，未发送";\n        else if (control != SK_LOCK && control != SK_UNLOCK) rejection =')

c = 'VehicleBridge/Key/SKCoordinator.h'
patch(c, '@property(nonatomic,readonly) BOOL manualVerified;', '@property(nonatomic,readonly) BOOL manualACKsConfirmed; /* Protocol ACKs only; never physical state. */\n@property(nonatomic,readonly) BOOL automationSendEnabled; /* Always NO until all real-vehicle gates exist. */')

c = 'VehicleBridge/Key/SKCoordinator.m'
patch(c, '#import "Core/SKCoordinatorPolicy.h"', '#import "Core/SKCoordinatorPolicy.h"\n#import "Core/SKPreviewPolicy.h"')
patch(c, '    SKAutoState _machine;', '    SKAutoState _machine; /* Offline reference state; never drives a BLE command. */\n    SKPreviewState _preview;')
patch(c, '_automationStatus=@"自动化关闭；每次连接需先完成手动解锁和上锁验证";', '_automationStatus=@"阈值预览默认关闭；静止、六门盖、真实锁态与命令关联尚未验证，自动发送关闭";\n    sk_preview_init(&_preview, (int)_nearRSSI, (int)_farRSSI);')
patch(c, '        SKCoordinator *s=weakSelf; if (s.link.authenticated && !s.link.busy) [s.link readRSSI];', '''        SKCoordinator *s=weakSelf; if (!s) return;
        if (s.link.authenticated && !s.link.busy) [s.link readRSSI];
        if ((s.autoUnlock || s.autoLock) && !sk_preview_fresh(&s->_preview, SKNow())) {
            sk_preview_init(&s->_preview, (int)s.nearRSSI, (int)s.farRSSI);
            s.automationStatus=@"预览：RSSI 已过期或未采样；等待显式扫描所选设备，不据此发车锁命令";
            [s changed];
        }''')
patch(c, '- (BOOL)manualVerified { return _unlockProof && _lockProof && _link.authenticated; }', '- (BOOL)manualACKsConfirmed { return _unlockProof && _lockProof && _link.authenticated; }\n- (BOOL)automationSendEnabled { return NO; }')
patch(c, '    _automationStatus=@"已停止：新连接或钥匙变化后须重新手动验证";[self changed];', '    sk_preview_init(&_preview, (int)_nearRSSI, (int)_farRSSI);\n    _automationStatus=@"预览已关闭；协议 ACK 不作为物理锁态或实车验证";[self changed];')
patch(c, '''    /* No last RSSI / timer assumptions across suspension. New observations are mandatory. */
    (void)sk_auto_sample(&_machine,SKNow(),127,NO,NO);
    [self changed];''', '''    /* Foreground-only preview; a stale sample never survives backgrounding. */
    [self invalidateVerification];''')
start = '''- (BOOL)setAutomaticUnlock:(BOOL)unlock lock:(BOOL)lock error:(NSError **)error {'''
end = '''- (BOOL)setNear:(NSInteger)near far:(NSInteger)far error:(NSError **)error {'''
text = changes.get(ROOT/c, (ROOT/c).read_text(encoding='utf-8'))
block = text[text.index(start):text.index(end)]
patch(c, block, '''- (BOOL)setAutomaticUnlock:(BOOL)unlock lock:(BOOL)lock error:(NSError **)error {
    (void)error;
    _autoUnlock=unlock; _autoLock=lock;
    sk_preview_init(&_preview, (int)_nearRSSI, (int)_farRSSI);
    _automationStatus=unlock||lock
        ? @"仅阈值预览：等待所选设备的新鲜扫描信号；不认证、不发命令、不推断车辆锁态"
        : @"阈值预览关闭；自动发送始终关闭";
    [self changed]; return YES;
}
''')
patch(c, '    _automationStatus=@"阈值已更新；自动化已关闭，请重新启用";[self changed];return YES;', '    sk_preview_init(&_preview, (int)near, (int)far);\n    _automationStatus=@"阈值已更新；预览已关闭，自动发送保持关闭";[self changed];return YES;')
patch(c, 'if(same){sk_auto_manual(&s->_machine,command,ok,SKNow());if(ok){if(command==SK_UNLOCK)s->_unlockProof=YES;if(command==SK_LOCK)s->_lockProof=YES;}}', 'if(same && ok){if(command==SK_UNLOCK)s->_unlockProof=YES;if(command==SK_LOCK)s->_lockProof=YES;} /* ACK record only. No physical state/visit proof. */')
patch(c, 's.automationStatus=@"结果不确定或连接变化：自动化已关闭，须重新手动验证";', 's.automationStatus=@"协议结果未确认或连接变化：预览关闭；实际锁态未知";')
text = changes.get(ROOT/c, (ROOT/c).read_text(encoding='utf-8'))
block = text[text.index('- (void)receivedRSSI:(int)rssi {'):text.index('- (void)requestNotifications {')]
patch(c, block, '''- (void)receivedRSSI:(int)rssi {
    if (!(_autoUnlock || _autoLock)) return;
    BOOL beaconOK=!_beaconRequired || (_location.authorizationStatus==kCLAuthorizationStatusAuthorizedAlways&&_beaconInside&&_beaconSeen>0&&SKNow()-_beaconSeen<=10);
    BOOL active=UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
    SKPreviewLabel label=sk_preview_sample(&_preview,SKNow(),rssi,active&&beaconOK);
    if (!active || !beaconOK) _automationStatus=@"预览：等待前台与已配置 iBeacon 的新鲜条件；没有车辆发送";
    else if(label==SKPreviewNear && _autoUnlock) _automationStatus=@"预览：信号满足靠近 2 秒门槛；实车静止/门盖/锁态/命令关联未验证，未发送";
    else if(label==SKPreviewFar && _autoLock) _automationStatus=@"预览：信号满足远离 4 秒门槛；实车静止/门盖/锁态/命令关联未验证，未发送";
    else _automationStatus=@"预览：观察所选设备 RSSI 与持续时间；信号不是距离或锁态，没有车辆发送";
    [self changed];
}
''')
patch(c, '    sk_auto_reset(&_machine);_epoch++;', '    sk_auto_reset(&_machine);sk_preview_init(&_preview,(int)_nearRSSI,(int)_farRSSI);_epoch++;')
patch(c, '''    return [[self statusDiagnosticText] stringByAppendingFormat:@"\\n%@",[self gattDiagnosticText]];''', '''    return [[self statusDiagnosticText] stringByAppendingFormat:@"\\n%@\\n脱敏事件:\\n%@",[self gattDiagnosticText],[_link.events componentsJoinedByString:@"\\n"]];''')
patch(c, '本连接手动双向验证: %@', '本连接双向协议ACK（非物理验证）: %@')
patch(c, '协议实现: dkey；Legacy 未实现', '参考codec: 未与目标验证；认证/控制发送关闭；Legacy未实现')
patch(c, 'self.manualVerified?', 'self.manualACKsConfirmed?')
patch(c, '目标: 2021 宋 PLUS DM-i（未实车验证）', '目标: 宋 PLUS DM-i（未实车验证；无默认GATT）')

s = 'VehicleBridge/VehicleKeyModel.swift'
patch(s, 'dkeyAdvertised', 'configuredServiceAdvertised', 3)
patch(s, 'var canAuthenticate: Bool { bindingMatchesSelection && selectedDevice != nil && !hasOutstandingOperations && !blockedByDiagnostics }', 'var canAuthenticate: Bool { protocolSendEnabled && targetConfigurationComplete && bindingMatchesSelection && selectedDevice != nil && !hasOutstandingOperations && !blockedByDiagnostics }')
patch(s, 'var canControl: Bool { authenticated && !busy && !blockedByDiagnostics }', 'var canControl: Bool { protocolSendEnabled && authenticated && !busy && !blockedByDiagnostics }')
patch(s, 'var manualVerified: Bool { coordinator.manualVerified }', '''var manualACKsConfirmed: Bool { coordinator.manualACKsConfirmed }
    var protocolSendEnabled: Bool { coordinator.link.protocolSendEnabled }
    var targetConfigurationComplete: Bool { coordinator.link.targetConfigurationComplete }
    var targetConfigurationStatus: String { coordinator.link.targetConfigurationStatus }
    var automationSendEnabled: Bool { coordinator.automationSendEnabled }''')
patch(s, '    func importKey(from url: URL) {', '''    func importTarget(from url: URL) {
        guard permitNewOperation(), canImport else { return }
        let scoped = url.startAccessingSecurityScopedResource()
        defer { if scoped { url.stopAccessingSecurityScopedResource() } }
        do {
            let handle = try FileHandle(forReadingFrom: url)
            defer { try? handle.close() }
            var data = try handle.read(upToCount: 4097) ?? Data()
            defer { data.resetBytes(in: 0..<data.count) }
            guard !data.isEmpty, data.count <= 4096 else { message = "目标 JSON 需为 1 至 4096 字节。"; return }
            try coordinator.link.importTarget(json: data)
            coordinator.invalidateVerification()
            lastResult = nil
            message = targetConfigurationStatus
        } catch {
            let nsError = error as NSError
            message = nsError.domain == "SongKey16.BLE" ? nsError.localizedDescription : "读取目标文件失败，请重新选择本地 JSON。"
        }
        refresh()
    }

    func clearTargetConfiguration() {
        coordinator.invalidateVerification(); coordinator.link.clearTargetConfiguration(); lastResult = nil; refresh()
    }

    func importKey(from url: URL) {''')
patch(s, '钥匙已与当前所选设备一同保存。下一步请显式连接并认证。', '钥匙已与当前所选设备一同保存；目标协议未验证，认证与控制发送保持关闭。')
patch(s, '自动化与本连接的手动验证已撤销。已发出的指令仍需现场核实结果。', '阈值预览与本连接的协议 ACK 记录已清除；实际锁态仍未知。')
patch(s, '阈值已保存；自动化保持关闭。', '阈值已保存；预览已关闭，自动发送保持关闭。')
patch(s, '更改门禁会撤销自动化与手动验证。', '更改条件会关闭预览并清除协议 ACK 记录。')

for path, text in changes.items():
    path.write_text(text, encoding='utf-8', newline='\n')
print('TARGET_BINDING_AND_PREVIEW_PATCH_PASS', len(changes))
