from pathlib import Path
R=Path(__file__).resolve().parents[1]
def patch(path, pairs):
    p=R/path;t=p.read_text(encoding='utf-8')
    for old,new in pairs:
        assert old in t,(str(path),old[:100])
        t=t.replace(old,new)
    p.write_text(t,encoding='utf-8',newline='\n')
p=R/'VehicleBridge/Key/SKBLEManager.m';t=p.read_text(encoding='utf-8')
t=t.replace('#import "Core/SKProtocol.h"\n','')
t=t.replace('uint8_t _dkey[32], _appRandom[8], _reply[16], _keyNumber, _pendingControl;', 'uint8_t _dkey[32], _appRandom[8], _keyNumber, _pendingControl;')
t=t.replace('    SKSession _session;\n    SKAssembler _assembler;', '    NSDictionary *_reply;\n    NSString *_sessionIdentifier, *_operationIdentifier;\n    uint16_t _pendingCounter;\n    NSTimeInterval _commandDeadline;\n    BOOL _sessionCommandUsed;')
t=t.replace('    sk_session_clear(&_session);\n    sk_assembler_clear(&_assembler);', '    [_codec clearSession];')
t=t.replace('    SKZero(_reply, sizeof _reply);', '    _reply = nil;')
t=t.replace('- (BOOL)foreground { return UIApplication.sharedApplication.applicationState != UIApplicationStateBackground; }', '- (BOOL)foreground { return UIApplication.sharedApplication.applicationState == UIApplicationStateActive; }')
start=t.index('- (BOOL)protocolSendEnabled {')
end=t.index('\n- (void)changed {',start)
t=t[:start]+'''- (BOOL)protocolSendEnabled {
    // Capability is tied to an explicit matching peer/profile AND installed strict
    // Swift codec/journal hooks. No runtime switch can enable the reference C codec.
    return self.targetConfigurationComplete && self.codec && self.reserveCommand && self.recordProtocolACK;
}
- (NSString *)targetConfigurationStatus {
    if (![self targetMatchesSelection]) return @"未配置：请为当前所选设备导入明确目标参数；无默认车型 GATT";
    if (!self.targetConfigurationComplete) return @"未就绪：GATT、nextCounter 或协议规则缺失/不匹配；仅扫描与只读识别";
    return @"已绑定明确目标与严格 DK 字节规则；可显式认证并发送单次手动指令，实车兼容性待验证";
}
''' +t[end:]
t=t.replace('''        BOOL rulesComplete = YES;
        for (NSString *name in @[@"protocolFamily", @"crcRule", @"derivationRule", @"txFraming", @"rxFraming"]) {''','''        NSDictionary *supported = @{
            @"protocolFamily":@"dkey",
            @"crcRule":@"crc8-poly07-init00-noreflect-xor00-range0to16",
            @"derivationRule":@"sha256-dk16-car8-app8-split16-16",
            @"txFraming":@"tx-5bb5-aes128ecb-cmac4-xor-car-app-f5fa",
            @"rxFraming":@"rx-a55a-or-b55b-20-crc17-f5fa"
        };
        BOOL rulesComplete = YES;
        for (NSString *name in @[@"protocolFamily", @"crcRule", @"derivationRule", @"txFraming", @"rxFraming"]) {''')
t=t.replace('''                SKError(&failure, 27, @"协议规则必须为 1 至 120 字符的说明；规则声明不代表验证通过"); return;
            }
        }
        if (json[@"protocolFamily"] && ![json[@"protocolFamily"] isEqual:@"dkey"]) rulesComplete = NO;''','''                SKError(&failure, 27, @"协议规则必须为 1 至 120 字符的说明；规则声明不代表实车验证"); return;
            }
            if (![value isEqual:supported[name]]) rulesComplete = NO;
        }''')
t=t.replace('@"nextCounter 必须为明确的 0 至 65535 整数；不猜测、不自动递增或补值"', '@"nextCounter 必须为明确的 0 至 65535 整数；首次建档后由本机记录消费，不猜测或补值"')
t=t.replace('#pragma mark - Explicit target profile; declarations never enable transport','#pragma mark - Explicit target profile; no GATT or counter defaults')
t=t.replace('''        BOOL valid = asciiHex && strlen(text) == ascii.length && sk_hex_decode(text, key, sizeof key, &length)
            && length == 16;''','''        BOOL valid = asciiHex && strlen(text) == ascii.length;
        if (valid) {
            for (NSUInteger i = 0; i < 16; i++) {
                unsigned char hi = text[2*i], lo = text[2*i+1];
                hi = hi <= '9' ? hi-'0' : (hi <= 'F' ? hi-'A'+10 : hi-'a'+10);
                lo = lo <= '9' ? lo-'0' : (lo <= 'F' ? lo-'A'+10 : lo-'a'+10);
                key[i] = (uint8_t)((hi << 4) | lo);
            }
            length = 16;
        }''')
t=t.replace('''    sk_session_clear(&_session); sk_assembler_clear(&_assembler);''','''    [self.codec clearSession];
    _sessionIdentifier = nil; _operationIdentifier = nil;
    _pendingCounter = 0; _commandDeadline = 0; _sessionCommandUsed = NO;''')
t=t.replace('''    SKZero(_appRandom, sizeof _appRandom); SKZero(_reply, sizeof _reply);''','''    SKZero(_appRandom, sizeof _appRandom); _reply = nil;''')
t=t.replace('''            [self note:@"UNVERIFIED_CODEC_TRANSPORT_CLOSED"]; return;''','''            [self note:@"STRICT_PROFILE_OR_CODEC_UNAVAILABLE"]; return;''')
t=t.replace('''        sk_session_clear(&self->_session); sk_assembler_clear(&self->_assembler);''','''        [self.codec clearSession]; self->_reply = nil;
        self->_sessionIdentifier = NSUUID.UUID.UUIDString;
        self->_operationIdentifier = nil; self->_sessionCommandUsed = NO; self->_commandDeadline = 0;''')
start=t.index('    uint8_t frame[7] = {0};', t.index('didUpdateNotificationStateForCharacteristic'))
end=t.index('\n- (void)readRSSI {',start)
t=t[:start]+'''    NSData *frame = [self.codec wakeFrame];
    if (frame.length != 7) {
        [self endLink:@"唤醒帧生成失败；车辆状态未知" code:@"CODEC_WAKE_FAILED" cancel:YES]; return;
    }
    [self writeFrame:frame phase:SKWakeWrite];
}

#pragma mark - Strict Swift codec, acknowledged writes and one command per session

- (void)writeFrame:(NSData *)frame phase:(SKPhase)phase {
    if (!self.protocolSendEnabled || _probe || ![self activePeer:_peer] || _peer.state != CBPeripheralStateConnected || ![self foreground]
        || !_writeChar || !_notifyChar.isNotifying || (frame.length != 7 && frame.length != 20)
        || (phase == SKCommandWrite && (!_operationIdentifier || !_sessionCommandUsed || NSProcessInfo.processInfo.systemUptime >= _commandDeadline))) {
        [self endLink:@"写入前连接条件失效；车辆状态未知" code:@"WRITE_PRECONDITION_FAILED" cancel:YES]; return;
    }
    _writeCompleted = NO; _replyReceived = NO; _reply = nil;
    [self.codec resetNotificationStream];
    NSTimeInterval timeout = phase == SKCommandWrite ? _commandDeadline-NSProcessInfo.processInfo.systemUptime : 3;
    if (timeout <= 0) { [self phaseExpired]; return; }
    [self setPhase:phase timeout:timeout];
    [_peer writeValue:frame forCharacteristic:_writeChar type:CBCharacteristicWriteWithResponse];
    // Completion proves only CoreBluetooth write acknowledgement, never vehicle action.
}

- (void)beginRandom {
    if (_probe || _phase != SKWakeDelay || ![self activePeer:_peer] || ![self foreground]) {
        [self disconnect]; return;
    }
    if (SecRandomCopyBytes(kSecRandomDefault, sizeof _appRandom, _appRandom) != errSecSuccess) {
        [self endLink:@"安全随机数生成失败；禁止认证" code:@"SECURE_RANDOM_FAILED" cancel:YES]; return;
    }
    NSData *frame = [self.codec randomFrameWithRandom:[NSData dataWithBytes:_appRandom length:sizeof _appRandom] keyNumber:_keyNumber];
    if (frame.length != 20) {
        [self endLink:@"随机交换帧生成失败；禁止认证" code:@"CODEC_RANDOM_FAILED" cancel:YES]; return;
    }
    [self note:@"RANDOM_EXCHANGE_STARTED"]; [self writeFrame:frame phase:SKRandomWrite];
}

- (void)beginAuthentication {
    if (_probe || _phase != SKAuthDelay || !self.codec.sessionValid || ![self activePeer:_peer] || ![self foreground]) {
        [self disconnect]; return;
    }
    NSData *frame = [self.codec authenticationFrame];
    if (frame.length != 20) {
        [self endLink:@"认证帧生成失败；车辆状态未知" code:@"CODEC_AUTH_FAILED" cancel:YES]; return;
    }
    [self note:@"AUTHENTICATION_STARTED"]; [self writeFrame:frame phase:SKAuthWrite];
}

- (void)peripheral:(CBPeripheral *)peripheral didWriteValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (_probe || ![self activePeer:peripheral] || characteristic != _writeChar) return;
    if (_phase != SKWakeWrite && _phase != SKRandomWrite && _phase != SKAuthWrite && _phase != SKCommandWrite) return;
    if (error) {
        [self endLink:@"确认写入失败；车辆状态未知" code:_pendingControl ? @"COMMAND_RESULT_UNKNOWN_WRITE_FAILED" : @"WRITE_FAILED" cancel:YES]; return;
    }
    if (![self foreground]) { [self disconnect]; return; }
    _writeCompleted = YES;
    switch (_phase) {
        case SKWakeWrite: [self setPhase:SKWakeDelay timeout:0.200]; break;
        case SKRandomWrite: [self setPhase:SKRandomReply timeout:5]; [self processReply]; break;
        case SKAuthWrite: [self setPhase:SKAuthReply timeout:5]; [self processReply]; break;
        case SKCommandWrite: {
            NSTimeInterval remaining = _commandDeadline-NSProcessInfo.processInfo.systemUptime;
            if (remaining <= 0) { [self phaseExpired]; return; }
            [self setPhase:SKCommandReply timeout:remaining]; [self processReply]; break;
        }
        default: break;
    }
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateValueForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (_probe || ![self activePeer:peripheral] || characteristic != _notifyChar) return;
    if (error) {
        [self endLink:@"通知接收失败；认证失效，车辆状态未知" code:@"NOTIFICATION_RECEIVE_FAILED" cancel:YES]; return;
    }
    if (![self foreground]) { [self disconnect]; return; }
    NSData *data = characteristic.value;
    if (!data.length || data.length > 4096) { [self note:@"NOTIFICATION_LENGTH_IGNORED"]; return; }
    NSArray<NSDictionary *> *records = [self.codec consumeNotification:data];
    if (!records) { [self endLink:@"通知处理失败；车辆状态未知" code:@"STRICT_NOTIFICATION_FAILED" cancel:YES]; return; }
    NSUInteger generation = _generation;
    for (NSDictionary *record in records) {
        [self receiveRecord:record];
        if (_generation != generation || ![self activePeer:peripheral]) break;
    }
}

- (void)receiveRecord:(NSDictionary *)record {
    if (_probe) return;
    NSString *kind = record[@"kind"];
    if ([kind isEqual:@"status"]) {
        // 0x3D status is an observation only. No stationary interpretation, command
        // association, execution proof, or automation gate is derived from it.
        [self note:@"VEHICLE_STATUS_OBSERVED_NOT_COMMAND_PROOF"]; return;
    }
    if (_replyReceived) return;
    BOOL match = NO;
    if (_phase == SKRandomWrite || _phase == SKRandomReply) match = [kind isEqual:@"random"];
    else if (_phase == SKAuthWrite || _phase == SKAuthReply) match = [kind isEqual:@"auth"];
    else if (_phase == SKCommandWrite || _phase == SKCommandReply)
        match = [kind isEqual:@"control"] && [record[@"command"] unsignedCharValue] == _pendingControl
            && NSProcessInfo.processInfo.systemUptime <= _commandDeadline;
    if (!match) return;
    _reply = [record copy]; _replyReceived = YES;
    [self processReply]; // Early notification waits for acknowledged write completion.
}

- (void)processReply {
    if (_probe || !_writeCompleted || !_replyReceived || ![self activePeer:_peer] || ![self foreground]) return;
    if (_phase != SKRandomReply && _phase != SKAuthReply && _phase != SKCommandReply) return;
    NSDictionary *reply = _reply; _reply = nil; _replyReceived = NO; _writeCompleted = NO;
    if (_phase == SKRandomReply) {
        NSData *carRandom = reply[@"carRandom"];
        BOOL accepted = [reply[@"accepted"] boolValue] && [carRandom isKindOfClass:NSData.class] && carRandom.length == 8;
        NSMutableData *ownedKey = [NSMutableData dataWithBytes:_dkey length:_dkeyLength];
        BOOL initialized = accepted && _dkeyLength == 16 && [self.codec beginSessionWithDkey:ownedKey
            carRandom:carRandom appRandom:[NSData dataWithBytes:_appRandom length:sizeof _appRandom]];
        SKZero(ownedKey.mutableBytes, ownedKey.length);
        SKZero(_dkey, sizeof _dkey); _dkeyLength = 0; _keyNumber = 0; SKZero(_appRandom, sizeof _appRandom);
        if (!initialized || !self.codec.sessionValid) {
            [self endLink:@"随机交换被拒绝或钥匙未激活；未认证，车辆状态未知" code:@"RANDOM_EXCHANGE_REJECTED" cancel:YES];
        } else { [self setPhase:SKAuthDelay timeout:0.180]; [self note:@"RANDOM_EXCHANGE_ACCEPTED"]; }
    } else if (_phase == SKAuthReply) {
        if ([reply[@"result"] unsignedCharValue] != 1 || !self.codec.sessionValid || !_notifyChar.isNotifying || _peer.state != CBPeripheralStateConnected) {
            [self endLink:@"设备拒绝认证；车辆状态未知" code:@"AUTHENTICATION_REJECTED" cancel:YES];
        } else {
            self.authenticated = YES; self.status = @"绑定设备已新鲜认证；本会话最多一条手动指令，物理锁态未知";
            [self setPhase:SKReady timeout:60]; [self note:@"AUTHENTICATION_CONFIRMED"]; // Bounded idle credential lifetime.
        }
    } else {
        NSTimeInterval received = NSProcessInfo.processInfo.systemUptime;
        BOOL acknowledged = [reply[@"command"] unsignedCharValue] == _pendingControl && [reply[@"result"] unsignedCharValue] == 1
            && received <= _commandDeadline && _operationIdentifier && _sessionIdentifier && self.recordProtocolACK;
        if (acknowledged) acknowledged = self.recordProtocolACK(_operationIdentifier, _sessionIdentifier, _pendingControl, _pendingCounter, received);
        NSString *message = acknowledged ? @"收到本次会话匹配协议正回包；counter 已消费，仍需现场核对物理门锁"
            : @"协议负回包、确认超时或记录失败；结果未知，counter 已消费，不重发";
        [self finishCommand:acknowledged message:message];
        [self endLink:message code:acknowledged ? @"COMMAND_PROTOCOL_ACK_RECORDED_SESSION_CLOSED" : @"COMMAND_UNKNOWN_SESSION_CLOSED" cancel:YES];
    }
}

- (void)sendControl:(uint8_t)control completion:(void (^)(BOOL, NSString *))completion {
    SKMain(^{
        NSString *rejection = nil;
        if (!self.protocolSendEnabled) rejection = @"目标配置、严格 codec 或计数记录钩子未就绪；未发送";
        else if (control != 0x07 && control != 0x05) rejection = @"只允许闭锁 0x07 或解锁 0x05；未发送";
        else if (self->_probe || self->_phase != SKReady || self.busy || !self.authenticated || self->_sessionCommandUsed
                 || !self.codec.sessionValid || ![self activePeer:self->_peer] || ![self foreground]
                 || self->_peer.state != CBPeripheralStateConnected || !self->_sessionIdentifier) rejection = @"当前没有可用且空闲的新鲜认证会话；未发送";
        if (rejection) {
            if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, rejection); });
            [self note:@"COMMAND_REFUSED"]; return;
        }
        // Main-queue hook returns only after Keychain consumed nextCounter and
        // committed pending/recoveryRequired. Failure never reaches writeFrame.
        NSDictionary *reserved = self.reserveCommand(self->_sessionIdentifier, control);
        NSNumber *counter = reserved[@"counter"], *deadline = reserved[@"deadline"];
        NSString *operationID = reserved[@"operationID"], *sessionID = reserved[@"sessionID"];
        BOOL counterInteger = [counter isKindOfClass:NSNumber.class] && CFGetTypeID((__bridge CFTypeRef)counter) != CFBooleanGetTypeID()
            && !CFNumberIsFloatType((__bridge CFNumberRef)counter);
        NSTimeInterval now = NSProcessInfo.processInfo.systemUptime;
        BOOL reservationOK = [reserved isKindOfClass:NSDictionary.class] && counterInteger && [counter compare:@0] != NSOrderedAscending
            && [counter compare:@65535] != NSOrderedDescending && [deadline isKindOfClass:NSNumber.class] && isfinite(deadline.doubleValue)
            && deadline.doubleValue > now && deadline.doubleValue <= now+8
            && [[NSUUID alloc] initWithUUIDString:operationID] && [sessionID isEqualToString:self->_sessionIdentifier];
        if (!reservationOK) {
            [self endLink:@"写前计数记录未就绪；本次未写入，可能的持久 pending 仍需核对" code:@"COMMAND_RESERVATION_FAILED" cancel:YES];
            if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, @"写前计数记录失败；未写入，不自动重试"); });
            return;
        }
        self->_sessionCommandUsed = YES; self->_pendingControl = control; self->_pendingCounter = counter.unsignedShortValue;
        self->_operationIdentifier = operationID; self->_commandDeadline = deadline.doubleValue; self->_commandCompletion = [completion copy];
        NSData *frame = [self.codec controlFrameWithCommand:control counter:self->_pendingCounter];
        if (frame.length != 20) {
            [self endLink:@"控制帧生成失败；counter 已消费，保留未知结果并等待核对" code:@"CODEC_CONTROL_FAILED_AFTER_RESERVATION" cancel:YES]; return;
        }
        self.status = @"等待本次指令协议确认；8 秒时限，不自动重试，物理锁态未知";
        [self note:control == 0x07 ? @"COMMAND_LOCK_RESERVED_BEFORE_WRITE" : @"COMMAND_UNLOCK_RESERVED_BEFORE_WRITE"];
        [self writeFrame:frame phase:SKCommandWrite];
    });
}
''' +t[end:]
t=t.replace('#include <stdint.h>', '#include <stdint.h>\n#include <math.h>')
assert not any(s in t for s in ['sk_session_', 'sk_assembler_', 'sk_auth_frame', 'sk_control_frame', 'sk_random_frame', 'sk_hex_decode', 'SK_LOCK', 'SK_UNLOCK', '_session.valid', '_session.sequence'])
p.write_text(t,encoding='utf-8',newline='\n')
patch(Path('VehicleBridge/Key/SKBLEManager.h'), [('BOOL protocolSendEnabled; /* NO: reference codec is not validated for this target. */','BOOL protocolSendEnabled; /* Strict Swift codec + explicit target rules + durable journal hooks only. */')])
print('STRICT_SWIFT_TRANSPORT_PATCH_PASS no_live_reference_codec')
