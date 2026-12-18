// SongKey16: foreground, explicitly selected and key-bound BLE transport.
// Wire matching follows zyzo/byd-ios-app (MIT), BleCarLink.swift/BleCodec.swift.
#import "SKBLEManager.h"
#import <CoreBluetooth/CoreBluetooth.h>
#import <Security/Security.h>
#import <UIKit/UIKit.h>
#include <string.h>
#include <stdint.h>
#include <math.h>

static void SKZero(void *p, size_t n) {
    volatile uint8_t *b = p;
    while (n--) *b++ = 0;
}
static void SKMain(dispatch_block_t block) {
    if ([NSThread isMainThread]) block();
    else dispatch_sync(dispatch_get_main_queue(), block);
}
static BOOL SKError(NSError **error, NSInteger code, NSString *message) {
    if (error) *error = [NSError errorWithDomain:@"SongKey16.BLE" code:code
                                      userInfo:@{NSLocalizedDescriptionKey:message}];
    return NO;
}
static NSString *const SKCentralStartedKey = @"vehiclebridge.ble.centralStarted";
static NSString *const SKCentralRestoreIdentifier = @"com.example.VehicleBridge.blekey.central";
static uint64_t legacyOperationID(NSString *text) {
    // Use the leading 64 bits of the UUID (hex digits only) so the C core gets
    // a stable, unique local correlation id; the manager keeps the full UUID.
    if (![text isKindOfClass:NSString.class] || text.length < 4) return 0;
    uint64_t value = 0;
    NSUInteger digits = 0;
    for (NSUInteger i = 0; i < text.length && digits < 16; i++) {
        unichar c = [text characterAtIndex:i];
        if (c == '-') continue;
        uint64_t nibble = 0;
        if (c >= '0' && c <= '9') nibble = c - '0';
        else if (c >= 'a' && c <= 'f') nibble = c - 'a' + 10;
        else if (c >= 'A' && c <= 'F') nibble = c - 'A' + 10;
        else return 0;
        value = (value << 4) | nibble;
        digits++;
    }
    return value == 0 ? 1 : value;
}

typedef NS_ENUM(NSUInteger, SKPhase) {
    SKIdle, SKConnecting, SKServices, SKCharacteristics, SKNotify,
    SKWakeWrite, SKWakeDelay, SKRandomWrite, SKRandomReply, SKAuthDelay,
    SKAuthWrite, SKAuthReply, SKReady, SKCommandWrite, SKCommandReply,
    SKLegacyWrite, SKLegacyWait, SKDraining
};

@interface SKBLEManager () <CBCentralManagerDelegate, CBPeripheralDelegate> {
    CBCentralManager *_central;
    CBPeripheral *_peer;
    CBCharacteristic *_writeChar, *_notifyChar;
    CBService *_keyService;
    NSMutableDictionary<NSString *, CBPeripheral *> *_seen;
    NSMutableDictionary<NSString *, NSDictionary *> *_records;
    NSMutableArray<NSString *> *_order;
    NSMutableDictionary<NSString *, CBPeripheral *> *_retiring;
    NSArray<CBService *> *_inventory;
    NSMutableSet<CBService *> *_pendingServices;
    NSMutableArray<NSString *> *_eventBuffer;
    NSString *_boundIdentifier, *_keychainService;
    NSString *_targetIdentifier;
    CBUUID *_targetServiceUUID, *_targetWriteUUID, *_targetNotifyUUID;
    NSNumber *_nextCounter;
    BOOL _targetRulesComplete;
    SKPhase _phase;
    NSUInteger _generation, _peerGeneration, _timerSerial, _rssiSerial;
    NSTimer *_phaseTimer, *_scanTimer, *_rssiTimer;
    BOOL _changeQueued, _writeCompleted, _replyReceived, _rssiPending;
    BOOL _inventoryFailed, _probe, _scanRequested;
    uint8_t _dkey[32], _appRandom[8], _keyNumber, _pendingControl;
    size_t _dkeyLength;
    NSDictionary *_reply;
    NSString *_sessionIdentifier, *_operationIdentifier;
    uint16_t _pendingCounter;
    NSTimeInterval _commandDeadline;
    BOOL _sessionCommandUsed;
    BOOL _legacyMode, _targetLegacy, _backgroundReady;
    NSTimer *_legacyTimer;
    uint32_t _legacySequence;
    uint8_t _legacyUID[11], _legacyPwd[14];
    void (^_commandCompletion)(BOOL, NSString *);
}
@property(nonatomic,readwrite,copy) NSArray<NSDictionary *> *devices;
@property(nonatomic,readwrite,copy) NSArray<NSString *> *events;
@property(nonatomic,readwrite,copy) NSString *status;
@property(nonatomic,readwrite,copy,nullable) NSString *selectedIdentifier;
@property(nonatomic,readwrite,nullable) NSNumber *RSSI;
@property(nonatomic,readwrite,copy,nullable) NSString *credentialFamily;
@property(nonatomic,readonly,nullable) NSNumber *signalRSSI;
@property(nonatomic,readwrite,copy,nullable) NSDictionary *vehicleStatusObservation;
@property(nonatomic,readwrite) NSTimeInterval vehicleStatusObservationAt;
@property(nonatomic,readwrite) BOOL authenticated;
@property(nonatomic,readwrite) BOOL hasKey;
@property(nonatomic,readwrite) BOOL scanning;
@property(nonatomic,readwrite) BOOL busy;
@end

@implementation SKBLEManager

- (instancetype)init {
    self = [super init];
    if (!self) return nil;
    SKMain(^{
        self->_seen = [NSMutableDictionary dictionary];
        self->_records = [NSMutableDictionary dictionary];
        self->_order = [NSMutableArray array];
        self->_retiring = [NSMutableDictionary dictionary];
        self->_eventBuffer = [NSMutableArray array];
        self.devices = @[];
        self.events = @[];
        self.status = @"未连接；车辆状态未知";
        NSString *bundle = NSBundle.mainBundle.bundleIdentifier;
        if (bundle.length) self->_keychainService = [bundle stringByAppendingString:@".blekey"];
        [self refreshKeyMetadata];
        // The central is created on first explicit scan/connect. If Bluetooth
        // was already used in an earlier run, create it at launch with a restore
        // identifier so CoreBluetooth can deliver background state restoration.
        if ([NSUserDefaults.standardUserDefaults boolForKey:SKCentralStartedKey]) [self createCentral];
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(enteredBackground:) name:UIApplicationDidEnterBackgroundNotification object:nil];
        [[NSNotificationCenter defaultCenter] addObserver:self
            selector:@selector(enteredForeground:) name:UIApplicationDidBecomeActiveNotification object:nil];
    });
    return self;
}

- (void)createCentral {
    if (_central) return;
    _central = [[CBCentralManager alloc] initWithDelegate:self queue:dispatch_get_main_queue()
        options:@{CBCentralManagerOptionShowPowerAlertKey:@NO,
                  CBCentralManagerOptionRestoreIdentifierKey:SKCentralRestoreIdentifier}];
    [NSUserDefaults.standardUserDefaults setBool:YES forKey:SKCentralStartedKey];
}

- (void)dealloc {
    [[NSNotificationCenter defaultCenter] removeObserver:self];
    [_phaseTimer invalidate]; [_scanTimer invalidate]; [_rssiTimer invalidate]; [_legacyTimer invalidate];
    _peer.delegate = nil;
    _central.delegate = nil;
    [_codec clearSession];
    SKZero(_dkey, sizeof _dkey); SKZero(_appRandom, sizeof _appRandom);
    SKZero(_legacyUID, sizeof _legacyUID); SKZero(_legacyPwd, sizeof _legacyPwd);
    _reply = nil;
}

- (BOOL)foreground { return UIApplication.sharedApplication.applicationState == UIApplicationStateActive; }
- (BOOL)transportActive { return [self foreground] || (_backgroundReady && _phase == SKReady && _pendingControl == 0); }

- (BOOL)scanRequested { return _scanRequested; }
- (BOOL)hasOutstandingOperations { return self.scanning || _scanRequested || _peer != nil || _retiring.count != 0 || _phase != SKIdle; }
- (BOOL)bindingMatchesSelection { return self.hasKey && self.selectedIdentifier && [_boundIdentifier isEqualToString:self.selectedIdentifier]; }
- (NSNumber *)signalRSSI { return self.RSSI; }
- (BOOL)targetMatchesSelection { return _targetIdentifier && [_targetIdentifier isEqualToString:self.selectedIdentifier]; }
- (BOOL)targetConfigurationComplete {
    return [self targetMatchesSelection] && _targetServiceUUID && _targetWriteUUID && _targetNotifyUUID
        && (_targetLegacy || (_nextCounter && _targetRulesComplete));
}
- (NSNumber *)configuredNextCounter { return self.targetConfigurationComplete ? _nextCounter : nil; }
- (BOOL)protocolSendEnabled {
    // Capability is tied to an explicit matching peer/profile AND installed strict
    // Swift codec/journal hooks. No runtime switch can enable the reference C codec.
    if (!self.targetConfigurationComplete || !self.codec || !self.reserveCommand || !self.recordProtocolACK) return NO;
    return !_targetLegacy || [self.codec conformsToProtocol:@protocol(SKLegacyCodec)];
}
- (NSString *)targetConfigurationStatus {
    if (![self targetMatchesSelection]) return @"未配置：请为当前所选设备导入明确目标参数；无默认车型 GATT";
    if (!self.targetConfigurationComplete) return @"未就绪：GATT、nextCounter 或协议规则缺失/不匹配；仅扫描与只读识别";
    return _targetLegacy
        ? @"已绑定明确目标与 Legacy/KA 握手规则；可显式认证并发送单次手动指令，实车兼容性待验证"
        : @"已绑定明确目标与严格 DK 字节规则；可显式认证并发送单次手动指令，实车兼容性待验证";
}

- (void)changed {
    self.busy = self.scanning || _scanRequested || _rssiPending || _retiring.count != 0 || (_phase != SKIdle && _phase != SKReady);
    if (_changeQueued) return;
    _changeQueued = YES;
    __weak __typeof__(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        SKBLEManager *s = weakSelf;
        if (!s) return;
        s->_changeQueued = NO;
        void (^callback)(void) = s.onChange;
        if (callback) callback(); // Deferred until the state transition has committed.
    });
}

- (void)note:(NSString *)code {
    // Call sites supply only fixed redacted event codes, never user/system error strings.
    [_eventBuffer addObject:code];
    if (_eventBuffer.count > 100) [_eventBuffer removeObjectAtIndex:0];
    self.events = [_eventBuffer copy];
    [self changed];
}

- (void)setPhase:(SKPhase)phase timeout:(NSTimeInterval)seconds {
    [_phaseTimer invalidate]; _phaseTimer = nil;
    _timerSerial++;
    _phase = phase;
    if (seconds > 0) {
        NSUInteger generation = _generation, serial = _timerSerial;
        __weak __typeof__(self) weakSelf = self;
        _phaseTimer = [NSTimer timerWithTimeInterval:seconds repeats:NO block:^(NSTimer *timer) {
            (void)timer;
            SKBLEManager *s = weakSelf;
            if (!s || s->_generation != generation || s->_timerSerial != serial || s->_phase != phase) return;
            [s phaseExpired];
        }];
        [NSRunLoop.mainRunLoop addTimer:_phaseTimer forMode:NSRunLoopCommonModes];
    }
    [self changed];
}

- (void)phaseExpired {
    if (_phase == SKWakeDelay) { [self beginRandom]; return; }
    if (_phase == SKAuthDelay) { [self beginAuthentication]; return; }
    if (_phase == SKLegacyWrite) {
        id<SKLegacyCodec> legacy = (id<SKLegacyCodec>)self.codec;
        (void)[legacy legacyWriteCompletedSequence:_legacySequence success:NO
                                             nowMs:(uint64_t)(NSProcessInfo.processInfo.systemUptime * 1000)];
        [self endLink:@"Legacy 写入超时；车辆状态未知" code:@"LEGACY_WRITE_TIMEOUT" cancel:YES];
        return;
    }
    if (_phase == SKLegacyWait) {
        // Let the C core's own deadline report; if it has expired, fail
        // closed instead of leaving an ambiguous handshake running.
        id<SKLegacyCodec> legacy = (id<SKLegacyCodec>)self.codec;
        if (![legacy legacyTickAtNowMs:[self legacyNowMs]]) {
            [self endLink:@"Legacy 握手超时；车辆状态未知" code:@"LEGACY_STATE_FAILED" cancel:YES];
        } else {
            [self scheduleLegacy];
        }
        return;
    }
    if (_phase == SKDraining) {
        // Keep the retirement barrier: never recycle a peer without its terminal callback.
        [self setPhase:SKIdle timeout:0];
        self.status = @"断开等待超时；车辆状态未知。系统断开完成前禁止新连接";
        [self note:@"DISCONNECT_TIMEOUT_BARRIER_RETAINED"];
        return;
    }
    BOOL command = _pendingControl != 0;
    [self endLink:command ? @"命令结果未知：超时；不会自动重发，请现场确认" : @"连接或认证超时；车辆状态未知"
             code:command ? @"COMMAND_RESULT_UNKNOWN_TIMEOUT" : @"PHASE_TIMEOUT"
           cancel:YES];
}

- (void)publishDevices {
    NSMutableArray *list = [NSMutableArray arrayWithCapacity:_order.count];
    for (NSString *identifier in _order) if (_records[identifier]) [list addObject:_records[identifier]];
    self.devices = [list copy];
    [self changed];
}

#pragma mark - Exact own-app, single-item Keychain record

- (NSMutableDictionary *)keyQuery {
    if (!_keychainService) return nil;
    return [@{(__bridge id)kSecClass:(__bridge id)kSecClassGenericPassword,
              (__bridge id)kSecAttrService:_keychainService,
              (__bridge id)kSecAttrAccount:@"owner-bound-v1",
              (__bridge id)kSecAttrSynchronizable:@NO,
              (__bridge id)kSecUseDataProtectionKeychain:@YES} mutableCopy];
}

// Record: "SKB1" + NSUUID bytes[16] + dkeyLength[1] + keyNumber[1] + dkey[32].
// Record: "SKL1" + NSUUID bytes[16] + uid[11] + derivedLegacyPassword[14].
// Key and peer are replaced atomically together; authentication is NEVER persisted.
- (OSStatus)copyStoredKey:(uint8_t *)key length:(size_t *)length
                  number:(uint8_t *)number bound:(NSString **)bound {
    return [self copyStoredDKKey:key length:length number:number bound:bound legacy:NULL];
}
- (OSStatus)copyStoredDKKey:(uint8_t *)key length:(size_t *)length
                     number:(uint8_t *)number bound:(NSString **)bound
                     legacy:(BOOL *)legacy {
    if (key) SKZero(key, 32);
    if (length) *length = 0;
    if (bound) *bound = nil;
    if (legacy) *legacy = NO;
    NSMutableDictionary *query = [self keyQuery];
    if (!query) return errSecParam;
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus resultCode = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (resultCode != errSecSuccess) { if (result) CFRelease(result); return resultCode; }
    id object = CFBridgingRelease(result);
    if (![object isKindOfClass:NSData.class]) return errSecDecode;
    NSMutableData *record = [object mutableCopy];
    const uint8_t *p = record.bytes;
    if (record.length == 54 && memcmp(p, "SKB1", 4) == 0 && p[20] == 16) {
        NSUUID *uuid = [[NSUUID alloc] initWithUUIDBytes:p + 4];
        if (bound) *bound = uuid.UUIDString;
        if (key) memcpy(key, p + 22, p[20]);
        if (length) *length = p[20];
        if (number) *number = p[21];
        SKZero(record.mutableBytes, record.length);
        return errSecSuccess;
    }
    SKZero(record.mutableBytes, record.length);
    return errSecDecode;
}

// Legacy credentials use the same one-item slot but a distinct record tag.
- (OSStatus)copyStoredLegacyUID:(uint8_t *)uid password:(uint8_t *)password bound:(NSString **)bound {
    if (uid) SKZero(uid, 11);
    if (password) SKZero(password, 14);
    if (bound) *bound = nil;
    NSMutableDictionary *query = [self keyQuery];
    if (!query) return errSecParam;
    query[(__bridge id)kSecReturnData] = @YES;
    query[(__bridge id)kSecMatchLimit] = (__bridge id)kSecMatchLimitOne;
    CFTypeRef result = NULL;
    OSStatus resultCode = SecItemCopyMatching((__bridge CFDictionaryRef)query, &result);
    if (resultCode != errSecSuccess) { if (result) CFRelease(result); return resultCode; }
    id object = CFBridgingRelease(result);
    if (![object isKindOfClass:NSData.class]) return errSecDecode;
    NSMutableData *record = [object mutableCopy];
    const uint8_t *p = record.bytes;
    BOOL valid = record.length == 45 && memcmp(p, "SKL1", 4) == 0;
    if (valid) {
        NSUUID *uuid = [[NSUUID alloc] initWithUUIDBytes:p + 4];
        if (bound) *bound = uuid.UUIDString;
        if (uid) memcpy(uid, p + 20, 11);
        if (password) memcpy(password, p + 31, 14);
    }
    SKZero(record.mutableBytes, record.length);
    return valid ? errSecSuccess : errSecDecode;
}

- (void)refreshKeyMetadata {
    NSString *bound = nil, *family = nil;
    OSStatus dk = [self copyStoredDKKey:NULL length:NULL number:NULL bound:&bound legacy:NULL];
    if (dk == errSecSuccess) family = @"dk";
    else {
        OSStatus legacy = [self copyStoredLegacyUID:NULL password:NULL bound:&bound];
        if (legacy == errSecSuccess) family = @"legacy";
        else if (dk != errSecItemNotFound || legacy != errSecItemNotFound) {
            self.status = @"本应用钥匙当前不可读取；尚未认证，车辆状态未知";
            [self note:@"KEYCHAIN_UNAVAILABLE"];
        }
    }
    self.hasKey = family != nil;
    self.credentialFamily = family;
    _boundIdentifier = bound;
}

- (BOOL)storeLegacyUID:(const uint8_t *)uid password:(const uint8_t *)password {
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:self.selectedIdentifier];
    NSMutableDictionary *query = [self keyQuery];
    if (!uuid || !query) return NO;
    NSMutableData *record = [NSMutableData dataWithLength:45];
    uint8_t *p = record.mutableBytes;
    memcpy(p, "SKL1", 4); [uuid getUUIDBytes:p + 4];
    memcpy(p + 20, uid, 11); memcpy(p + 31, password, 14);
    NSDictionary *attributes = @{(__bridge id)kSecValueData:record,
        (__bridge id)kSecAttrAccessible:(__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly};
    OSStatus code = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)attributes);
    if (code == errSecItemNotFound) {
        [query addEntriesFromDictionary:attributes];
        code = SecItemAdd((__bridge CFDictionaryRef)query, NULL);
    }
    SKZero(record.mutableBytes, record.length);
    return code == errSecSuccess;
}

- (BOOL)storeKey:(const uint8_t *)key length:(size_t)length number:(uint8_t)number {
    NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:self.selectedIdentifier];
    NSMutableDictionary *query = [self keyQuery];
    if (!uuid || !query || length != 16) return NO;
    NSMutableData *record = [NSMutableData dataWithLength:54];
    uint8_t *p = record.mutableBytes;
    memcpy(p, "SKB1", 4); [uuid getUUIDBytes:p + 4];
    p[20] = (uint8_t)length; p[21] = number; memcpy(p + 22, key, length);
    NSDictionary *attributes = @{(__bridge id)kSecValueData:record,
        (__bridge id)kSecAttrAccessible:(__bridge id)kSecAttrAccessibleAfterFirstUnlockThisDeviceOnly};
    OSStatus code = SecItemUpdate((__bridge CFDictionaryRef)query, (__bridge CFDictionaryRef)attributes);
    if (code == errSecItemNotFound) {
        [query addEntriesFromDictionary:attributes];
        code = SecItemAdd((__bridge CFDictionaryRef)query, NULL);
    }
    SKZero(record.mutableBytes, record.length);
    return code == errSecSuccess;
}

#pragma mark - Explicit target profile; no GATT or counter defaults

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
            SKError(&failure, 26, @"nextCounter 必须为明确的 0 至 65535 整数；首次建档后由本机记录消费，不猜测或补值"); return;
        }
        NSDictionary *supported = @{
            @"protocolFamily":@"dkey",
            @"crcRule":@"crc8-poly07-init00-noreflect-xor00-range0to16",
            @"derivationRule":@"sha256-dk16-car8-app8-split16-16",
            @"txFraming":@"tx-5bb5-aes128ecb-cmac4-xor-car-app-f5fa",
            @"rxFraming":@"rx-a55a-or-b55b-20-crc17-f5fa"
        };
        NSDictionary *legacySupported = @{
            @"protocolFamily":@"legacy",
            @"crcRule":@"crc8-poly07-init00-noreflect-xor00-range0to16",
            @"derivationRule":@"legacy-tea4-ka-modpow-crc32",
            @"txFraming":@"tx-5bb5-tea128-20-crc17-f5fa",
            @"rxFraming":@"rx-a55a-or-b55b-20-crc17-f5fa"
        };
        BOOL rulesComplete = YES, targetLegacy = NO;
        id familyValue = json[@"protocolFamily"];
        if ([familyValue isKindOfClass:NSString.class] && [familyValue isEqualToString:@"legacy"]) {
            supported = legacySupported;
            targetLegacy = YES;
        }
        for (NSString *name in @[@"protocolFamily", @"crcRule", @"derivationRule", @"txFraming", @"rxFraming"]) {
            id value = json[name];
            if (!value) { rulesComplete = NO; continue; }
            if (![value isKindOfClass:NSString.class] || [value length] == 0 || [value length] > 120) {
                SKError(&failure, 27, @"协议规则必须为 1 至 120 字符的说明；规则声明不代表实车验证"); return;
            }
            if (![value isEqual:supported[name]]) rulesComplete = NO;
        }
        if (targetLegacy && counter) {
            SKError(&failure, 28, @"Legacy 目标不接受 nextCounter；控制序号由本地事务记录"); return;
        }
        if (!targetLegacy && !counter) rulesComplete = NO;
        self->_targetIdentifier = peer.UUIDString;
        self->_targetServiceUUID = uuids[0] == NSNull.null ? nil : uuids[0];
        self->_targetWriteUUID = uuids[1] == NSNull.null ? nil : uuids[1];
        self->_targetNotifyUUID = uuids[2] == NSNull.null ? nil : uuids[2];
        self->_nextCounter = counter; self->_targetRulesComplete = rulesComplete;
        self->_targetLegacy = targetLegacy;
        self->_legacyMode = NO;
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
        self->_targetLegacy = NO; self->_legacyMode = NO;
        self.status = self.targetConfigurationStatus; [self changed];
    });
}

#pragma mark - Public foreground discovery and import

- (void)startScan {
    SKMain(^{
        if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
            self.status = @"请回到前台后点击扫描";
            [self note:@"SCAN_UNAVAILABLE"]; return;
        }
        if (self->_peer || self->_retiring.count || self->_phase != SKIdle) {
            self.status = @"请先完成断开，再进行只读扫描";
            [self note:@"SCAN_REFUSED_LINK_ACTIVE"]; return;
        }
        if (!self->_central) {
            self->_scanRequested = YES;
            self.status = @"等待系统蓝牙权限和可用状态；就绪后自动开始扫描";
            [self createCentral];
            __weak __typeof__(self) weakSelf = self;
            // 权限/电源就绪后由 centralManagerDidUpdateState 自动续扫。
            // 此计时只作为权限弹窗长时间无响应的兜底，不主动清掉 _scanRequested。
            self->_scanTimer = [NSTimer scheduledTimerWithTimeInterval:30 repeats:NO block:^(__unused NSTimer *timer) {
                __typeof__(self) strongSelf = weakSelf;
                if (!strongSelf) return;
                if (strongSelf->_scanRequested && !strongSelf.scanning) {
                    strongSelf.status = @"蓝牙权限或电源未就绪；请检查系统设置中的蓝牙权限并重试";
                    [strongSelf note:@"SCAN_TIMEOUT_UNAVAILABLE"];
                }
            }];
            [NSRunLoop.mainRunLoop addTimer:self->_scanTimer forMode:NSRunLoopCommonModes];
            [self note:@"SCAN_PREPARING"]; return;
        }
        if (self->_central.state != CBManagerStatePoweredOn) {
            self.status = @"蓝牙尚未就绪；请开启蓝牙与权限后重新点击扫描";
            [self note:@"SCAN_UNAVAILABLE"]; return;
        }
        [self stopScanInternal];
        [self->_seen removeAllObjects]; [self->_records removeAllObjects]; [self->_order removeAllObjects];
        [self publishDevices];
        self.scanning = YES;
        self.status = @"前台只读扫描中：不会连接或发送控制";
        [self->_central scanForPeripheralsWithServices:nil
            options:@{CBCentralManagerScanOptionAllowDuplicatesKey:@YES}];
        __weak __typeof__(self) weakSelf = self;
        self->_scanTimer = [NSTimer timerWithTimeInterval:15 repeats:NO block:^(NSTimer *timer) {
            (void)timer;
            [weakSelf stopScan];
        }];
        [NSRunLoop.mainRunLoop addTimer:self->_scanTimer forMode:NSRunLoopCommonModes];
        [self note:@"SCAN_STARTED"];
    });
}

- (void)stopScanInternal {
    [_scanTimer invalidate]; _scanTimer = nil;
    if (self.scanning && _central.state == CBManagerStatePoweredOn) [_central stopScan];
    _scanRequested = NO;
    self.scanning = NO;
    [self changed];
}

- (void)stopScan {
    SKMain(^{
        BOOL wasScanning = self.scanning || self->_scanRequested;
        [self stopScanInternal];
        if (wasScanning) {
            self.status = @"只读扫描已停止；请选择已发现设备";
            [self note:@"SCAN_STOPPED"];
        }
    });
}

- (BOOL)importLegacyCredentialWithUID:(NSData *)uid11 password14:(NSData *)password14 error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *failure = nil;
    SKMain(^{
        if (!self.selectedIdentifier) { SKError(&failure, 2, @"请先从扫描列表选择设备"); return; }
        if (![uid11 isKindOfClass:NSData.class] || ![password14 isKindOfClass:NSData.class]
            || uid11.length != 11 || password14.length != 14) {
            SKError(&failure, 3, @"Legacy 凭据长度无效"); return;
        }
        if (self.hasOutstandingOperations) { SKError(&failure, 5, @"请先断开并等待旧连接清理"); return; }
        [self stopScanInternal];
        [self endLink:@"重新导入：旧认证已撤销；车辆状态未知" code:@"KEY_IMPORT_INVALIDATED_SESSION" cancel:YES];
        BOOL saved = [self storeLegacyUID:uid11.bytes password:password14.bytes];
        [self refreshKeyMetadata];
        if (!saved) { SKError(&failure, 4, @"无法写入本应用钥匙串；未建立认证"); return; }
        self.status = @"Legacy 凭据与所选设备已一同保存；请显式连接并重新认证";
        [self note:@"LEGACY_CREDENTIAL_IMPORTED_BOUND"];
        ok = YES;
    });
    if (!ok && error) *error = failure;
    return ok;
}

- (BOOL)selectIdentifier:(NSString *)identifier error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *failure = nil;
    SKMain(^{
        NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:identifier];
        NSString *canonical = uuid.UUIDString;
        if (!canonical || !self->_seen[canonical] || !self->_records[canonical]) {
            SKError(&failure, 1, @"只能选择本次只读扫描列表中已发现的设备"); return;
        }
        [self stopScanInternal];
        if (![self.selectedIdentifier isEqualToString:canonical]) {
            [self endLink:@"设备选择已变更；旧认证失效，车辆状态未知" code:@"PEER_SELECTION_CHANGED" cancel:YES];
            self.selectedIdentifier = canonical;
            self.RSSI = self->_records[canonical][@"rssi"];
        }
        if (!self->_peer) self.status = [self->_boundIdentifier isEqualToString:canonical]
            ? @"已选择绑定设备；尚未连接或认证" : @"已选择设备；请为此设备导入自己的钥匙";
        [self note:@"PEER_SELECTED"];
        ok = YES;
    });
    if (!ok && error) *error = failure;
    return ok;
}

- (BOOL)importKeyJSON:(NSData *)data error:(NSError **)error {
    __block BOOL ok = NO;
    __block NSError *failure = nil;
    SKMain(^{
        if (!self.selectedIdentifier) { SKError(&failure, 2, @"请先从扫描列表选择设备"); return; }
        if (![data isKindOfClass:NSData.class] || data.length == 0 || data.length > 4096) {
            SKError(&failure, 3, @"钥匙 JSON 格式或大小无效"); return;
        }
        id json = [NSJSONSerialization JSONObjectWithData:data options:0 error:NULL];
        if (![json isKindOfClass:NSDictionary.class] || [json count] != 2) {
            SKError(&failure, 3, @"JSON 必须只包含 dkey 与 keyNumber"); return;
        }
        id hex = json[@"dkey"], number = json[@"keyNumber"];
        BOOL integer = [number isKindOfClass:NSNumber.class]
            && CFGetTypeID((__bridge CFTypeRef)number) != CFBooleanGetTypeID()
            && !CFNumberIsFloatType((__bridge CFNumberRef)number);
        if (![hex isKindOfClass:NSString.class] || !integer || [number compare:@0] == NSOrderedAscending || [number compare:@255] == NSOrderedDescending) {
            SKError(&failure, 3, @"dkey 必须是十六进制字符串，keyNumber 必须是 0 至 255 的整数"); return;
        }
        NSData *ascii = [hex dataUsingEncoding:NSASCIIStringEncoding allowLossyConversion:NO];
        if (!ascii || ascii.length != 32) {
            SKError(&failure, 3, @"dkey 必须恰好为 16 字节的十六进制，无空白或前缀"); return;
        }
        char text[65] = {0}; uint8_t key[32] = {0}; size_t length = 0;
        memcpy(text, ascii.bytes, ascii.length);
        BOOL asciiHex = YES;
        for (NSUInteger i = 0; i < ascii.length; i++) {
            unsigned char c = (unsigned char)text[i];
            if (!((c >= '0' && c <= '9') || (c >= 'A' && c <= 'F') || (c >= 'a' && c <= 'f'))) asciiHex = NO;
        }
        BOOL valid = asciiHex && strlen(text) == ascii.length;
        if (valid) {
            for (NSUInteger i = 0; i < 16; i++) {
                unsigned char hi = text[2*i], lo = text[2*i+1];
                hi = hi <= '9' ? hi-'0' : (hi <= 'F' ? hi-'A'+10 : hi-'a'+10);
                lo = lo <= '9' ? lo-'0' : (lo <= 'F' ? lo-'A'+10 : lo-'a'+10);
                key[i] = (uint8_t)((hi << 4) | lo);
            }
            length = 16;
        }
        SKZero(text, sizeof text);
        if (!valid) {
            SKZero(key, sizeof key); SKError(&failure, 3, @"dkey 含无效十六进制字符"); return;
        }
        [self stopScanInternal];
        // Re-import, even of identical material, revokes every previous session first.
        [self endLink:@"重新导入：旧认证已撤销；车辆状态未知" code:@"KEY_IMPORT_INVALIDATED_SESSION" cancel:YES];
        BOOL saved = [self storeKey:key length:length number:[number unsignedCharValue]];
        SKZero(key, sizeof key);
        [self refreshKeyMetadata];
        if (!saved) { SKError(&failure, 4, @"无法写入本应用钥匙串；未建立认证"); return; }
        self.status = @"钥匙与所选设备已一同安全保存；请显式连接并重新认证";
        [self note:@"KEY_IMPORTED_BOUND"];
        ok = YES;
    });
    if (!ok && error) *error = failure;
    return ok;
}

- (void)removeKey {
    SKMain(^{
        [self stopScanInternal];
        [self endLink:@"钥匙移除：认证失效；车辆状态未知" code:@"KEY_REMOVE_INVALIDATED_SESSION" cancel:YES];
        NSMutableDictionary *query = [self keyQuery];
        OSStatus result = query ? SecItemDelete((__bridge CFDictionaryRef)query) : errSecParam;
        [self refreshKeyMetadata];
        self.status = (result == errSecSuccess || result == errSecItemNotFound)
            ? @"仅本应用绑定钥匙已移除；车辆状态未知" : @"本应用钥匙删除失败；连接已断开，认证已撤销";
        [self note:(result == errSecSuccess || result == errSecItemNotFound) ? @"KEY_REMOVED" : @"KEY_DELETE_FAILED"];
    });
}

#pragma mark - Explicit connection, cancellation and generation barriers

- (BOOL)activePeer:(CBPeripheral *)peer {
    return peer && peer == _peer && _peerGeneration == _generation
        && [self.selectedIdentifier isEqualToString:peer.identifier.UUIDString]
        && (_probe || ([self targetMatchesSelection] && [_boundIdentifier isEqualToString:self.selectedIdentifier]));
}

- (void)finishCommand:(BOOL)confirmed message:(NSString *)message {
    void (^completion)(BOOL, NSString *) = _commandCompletion;
    _commandCompletion = nil;
    _pendingControl = 0;
    if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(confirmed, message); });
}

- (void)endLink:(NSString *)message code:(NSString *)code cancel:(BOOL)cancel {
    BOOL commandUnknown = _pendingControl != 0;
    CBPeripheral *old = _peer;
    _generation++;
    [_phaseTimer invalidate]; _phaseTimer = nil; _timerSerial++;
    [_legacyTimer invalidate]; _legacyTimer = nil;
    [_rssiTimer invalidate]; _rssiTimer = nil; _rssiPending = NO; _rssiSerial++;
    _peer = nil; _peerGeneration = 0;
    _writeChar = nil; _notifyChar = nil; _keyService = nil;
    _inventory = nil; _pendingServices = nil; _inventoryFailed = NO; _probe = NO;
    _writeCompleted = NO; _replyReceived = NO;
    self.authenticated = NO; self.RSSI = nil;
    self.vehicleStatusObservation = nil; self.vehicleStatusObservationAt = 0;
    [self.codec clearSession];
    _sessionIdentifier = nil; _operationIdentifier = nil;
    _pendingCounter = 0; _commandDeadline = 0; _sessionCommandUsed = NO; _legacySequence = 0;
    _legacyMode = NO; _backgroundReady = NO;
    SKZero(_dkey, sizeof _dkey); _dkeyLength = 0; _keyNumber = 0;
    SKZero(_legacyUID, sizeof _legacyUID); SKZero(_legacyPwd, sizeof _legacyPwd);
    SKZero(_appRandom, sizeof _appRandom); _reply = nil;
    if (old && cancel && old.state != CBPeripheralStateDisconnected) {
        // Do not permit another connection until this attempt's terminal callback arrives.
        _retiring[old.identifier.UUIDString] = old;
        if (_central.state == CBManagerStatePoweredOn) [_central cancelPeripheralConnection:old];
    } else if (old) old.delegate = nil;
    [self setPhase:_retiring.count ? SKDraining : SKIdle timeout:_retiring.count ? 8 : 0];
    self.status = commandUnknown ? @"命令结果未知：连接已结束；不会自动重发，请现场确认" : message;
    if (commandUnknown) [self finishCommand:NO message:self.status];
    [self note:code];
}

- (BOOL)consumeRetired:(CBPeripheral *)peer {
    NSString *identifier = peer.identifier.UUIDString;
    if (_retiring[identifier] != peer) return NO;
    [_retiring removeObjectForKey:identifier];
    peer.delegate = nil;
    if (!_retiring.count && !_peer) {
        [self setPhase:SKIdle timeout:0];
        // Preserve a possible unknown command result in status.
        [self note:@"DISCONNECT_BARRIER_CLEARED"];
    }
    return YES;
}

- (void)connect {
    SKMain(^{
        if (!self.protocolSendEnabled) {
            self.status = self.targetConfigurationStatus;
            [self note:@"STRICT_PROFILE_OR_CODEC_UNAVAILABLE"]; return;
        }
        if (![self foreground] || self->_central.state != CBManagerStatePoweredOn) {
            self.status = @"显式连接需要应用在前台且蓝牙已开启";
            [self note:@"CONNECT_UNAVAILABLE"]; return;
        }
        if (self->_peer || self->_retiring.count || self->_phase != SKIdle) {
            [self note:@"CONNECT_REFUSED_BUSY"]; return;
        }
        if (!self.selectedIdentifier) {
            self.status = @"请先扫描并明确选择设备"; [self note:@"CONNECT_REQUIRES_SELECTION"]; return;
        }
        SKZero(self->_dkey, sizeof self->_dkey);
        SKZero(self->_legacyUID, sizeof self->_legacyUID); SKZero(self->_legacyPwd, sizeof self->_legacyPwd);
        NSString *bound = nil, *family = nil;
        BOOL legacy = NO;
        OSStatus code = [self copyStoredDKKey:self->_dkey length:&self->_dkeyLength
                                        number:&self->_keyNumber bound:&bound legacy:NULL];
        if (code == errSecSuccess) family = @"dk";
        else {
            code = [self copyStoredLegacyUID:self->_legacyUID password:self->_legacyPwd bound:&bound];
            if (code == errSecSuccess) { family = @"legacy"; legacy = YES; }
        }
        self.hasKey = family != nil;
        self.credentialFamily = family;
        self->_boundIdentifier = bound;
        self->_legacyMode = family != nil ? legacy : NO;
        if (code != errSecSuccess || ![bound isEqualToString:self.selectedIdentifier]) {
            SKZero(self->_dkey, sizeof self->_dkey); self->_dkeyLength = 0;
            SKZero(self->_legacyUID, sizeof self->_legacyUID); SKZero(self->_legacyPwd, sizeof self->_legacyPwd);
            self->_legacyMode = NO;
            self.status = @"所选设备与安全保存的钥匙绑定不匹配，或钥匙不可读取；禁止连接";
            [self note:@"CONNECT_KEY_BINDING_REJECTED"]; return;
        }
        if (self->_targetLegacy != self->_legacyMode) {
            SKZero(self->_dkey, sizeof self->_dkey); self->_dkeyLength = 0;
            SKZero(self->_legacyUID, sizeof self->_legacyUID); SKZero(self->_legacyPwd, sizeof self->_legacyPwd);
            self->_legacyMode = NO;
            self.status = @"钥匙族与目标协议声明不一致；禁止连接";
            [self note:@"CONNECT_FAMILY_MISMATCH"]; return;
        }
        NSUUID *uuid = [[NSUUID alloc] initWithUUIDString:self.selectedIdentifier];
        CBPeripheral *target = nil;
        for (CBPeripheral *candidate in [self->_central retrievePeripheralsWithIdentifiers:@[uuid]]) {
            if ([candidate.identifier.UUIDString isEqualToString:bound]) { target = candidate; break; }
        }
        if (!target) target = self->_seen[bound];
        if (!target || ![target.identifier.UUIDString isEqualToString:bound]
            || target.state == CBPeripheralStateConnecting || target.state == CBPeripheralStateDisconnecting) {
            SKZero(self->_dkey, sizeof self->_dkey); self->_dkeyLength = 0;
            self.status = @"绑定设备当前不可连接；请重新进行只读扫描，不会尝试其他设备";
            [self note:@"BOUND_PEER_UNAVAILABLE"]; return;
        }
        [self stopScanInternal];
        self->_generation++;
        self->_peerGeneration = self->_generation;
        self->_probe = NO;
        self->_peer = target; target.delegate = self;
        self.authenticated = NO;
        [self.codec clearSession]; self->_reply = nil;
        self->_sessionIdentifier = NSUUID.UUID.UUIDString;
        self->_operationIdentifier = nil; self->_sessionCommandUsed = NO; self->_commandDeadline = 0;
        self.status = @"正在显式连接绑定设备；车辆状态未知";
        [self setPhase:SKConnecting timeout:15];
        [self note:@"CONNECT_STARTED"];
        if (target.state == CBPeripheralStateConnected) [self startServiceDiscovery];
        else [self->_central connectPeripheral:target options:nil];
    });
}

- (void)disconnect {
    SKMain(^{
        [self stopScanInternal];
        [self endLink:@"已显式断开；认证已撤销，车辆状态未知" code:@"EXPLICIT_DISCONNECT" cancel:YES];
    });
}

- (void)enteredBackground:(NSNotification *)notification {
    (void)notification;
    // Keep an already-authenticated, idle link alive for CoreBluetooth
    // background delivery; never start authentication, scanning or a command
    // from the background. In-flight commands still fail closed.
    if (_peer && _phase == SKReady && self.authenticated && _pendingControl == 0 && !_probe) {
        _backgroundReady = YES;
        self.status = @"后台保活：仅接收已认证会话的状态通知，不主动发送指令";
        [self note:@"BACKGROUND_LINK_RETAINED"];
        return;
    }
    [self disconnect];
}

- (void)enteredForeground:(NSNotification *)notification {
    (void)notification;
    if (_backgroundReady) {
        _backgroundReady = NO;
        [self note:@"FOREGROUND_LINK_RESUMED"];
    }
}

- (void)centralManagerDidUpdateState:(CBCentralManager *)central {
    if (central != _central) return;
    if (central.state == CBManagerStatePoweredOn) {
        for (CBPeripheral *old in _retiring.allValues) [central cancelPeripheralConnection:old];
        // 完成仍挂起的显式扫描请求：只要应用在前台就立即继续，不要求用户二次点击。
        if (_scanRequested) {
            if (UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
                [self startScan]; return;
            }
            self.status = @"蓝牙已就绪；请回到前台点击扫描";
            [self note:@"SCAN_WAITING_FOREGROUND"];
            return;
        }
        if (_phase == SKIdle && !self.scanning) self.status = @"蓝牙可用；等待显式扫描或连接，车辆状态未知";
        [self note:@"BLUETOOTH_POWERED_ON"]; // Intentionally no connect() here.
        return;
    }
    // Initial unknown is preparation. A running unknown state retires its peer;
    // resetting/off/denied/unsupported invalidate connections and release barriers.
    if (central.state == CBManagerStateUnknown && _scanRequested && !_peer && !self.scanning) return;
    [self stopScanInternal];
    BOOL terminal = central.state != CBManagerStateUnknown;
    [self endLink:central.state == CBManagerStateUnauthorized ? @"蓝牙权限未开启；车辆状态未知"
                                                              : @"蓝牙不可用；认证已撤销，车辆状态未知"
             code:@"BLUETOOTH_UNAVAILABLE" cancel:!terminal];
    if (terminal) {
        for (CBPeripheral *old in _retiring.allValues) old.delegate = nil;
        [_retiring removeAllObjects];
        [self setPhase:SKIdle timeout:0];
    }
}

- (void)centralManager:(CBCentralManager *)central didConnectPeripheral:(CBPeripheral *)peripheral {
    if (central != _central) return;
    if (_retiring[peripheral.identifier.UUIDString] == peripheral) {
        if (central.state == CBManagerStatePoweredOn) [central cancelPeripheralConnection:peripheral];
        return;
    }
    if (![self activePeer:peripheral] || _phase != SKConnecting) return;
    if (![self foreground]) { [self disconnect]; return; }
    [self startServiceDiscovery];
}

- (void)centralManager:(CBCentralManager *)central willRestoreState:(NSDictionary<NSString *, id> *)dict {
    if (central != _central) return;
    NSArray<CBPeripheral *> *restored = dict[CBCentralManagerRestoredStatePeripheralsKey];
    if (![restored isKindOfClass:NSArray.class]) return;
    // Restoration must never infer target rules, credentials, an authenticated
    // session or permission to command. Retain nothing and cancel restored peers.
    for (id item in restored) {
        if (![item isKindOfClass:CBPeripheral.class]) continue;
        CBPeripheral *peripheral = (CBPeripheral *)item;
        peripheral.delegate = nil;
        [central cancelPeripheralConnection:peripheral];
    }
    [self note:@"RESTORED_PEERS_CANCELLED_NO_AUTH"];
    self.status = @"系统恢复了旧蓝牙连接；未沿用任何认证或目标，请回前台重新识别和认证";
}

- (void)centralManager:(CBCentralManager *)central didFailToConnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    (void)error;
    if (central != _central || [self consumeRetired:peripheral]) return;
    if (![self activePeer:peripheral] || _phase != SKConnecting) return;
    [self endLink:@"连接失败；未认证，车辆状态未知" code:@"CONNECT_FAILED" cancel:NO];
}

- (void)centralManager:(CBCentralManager *)central didDisconnectPeripheral:(CBPeripheral *)peripheral error:(NSError *)error {
    (void)error;
    if (central != _central || [self consumeRetired:peripheral]) return;
    if (![self activePeer:peripheral]) return;
    [self endLink:@"连接已丢失；认证已撤销，车辆状态未知" code:@"LINK_LOST" cancel:NO];
    // No reconnection and no command retry, even when the last result was unknown.
}

- (void)inspectSelected {
    SKMain(^{
        if (![self foreground] || self->_central.state != CBManagerStatePoweredOn) {
            self.status = @"只读识别需要应用在前台且蓝牙已开启";
            [self note:@"PROBE_UNAVAILABLE"]; return;
        }
        if (self->_peer || self->_retiring.count || self->_phase != SKIdle) {
            [self note:@"PROBE_REFUSED_BUSY"]; return;
        }
        CBPeripheral *target = self->_seen[self.selectedIdentifier ?: @""];
        if (!target || !self->_records[self.selectedIdentifier ?: @""]
            || ![target.identifier.UUIDString isEqualToString:self.selectedIdentifier]
            || target.state == CBPeripheralStateConnecting || target.state == CBPeripheralStateDisconnecting) {
            self.status = @"只读识别必须明确选择本次扫描列表中的设备";
            [self note:@"PROBE_REQUIRES_DISCOVERED_SELECTION"]; return;
        }
        [self stopScanInternal];
        self->_generation++; self->_peerGeneration = self->_generation;
        self->_probe = YES; self->_peer = target; target.delegate = self;
        self.authenticated = NO;
        [self.codec clearSession]; self->_reply = nil;
        self->_sessionIdentifier = NSUUID.UUID.UUIDString;
        self->_operationIdentifier = nil; self->_sessionCommandUsed = NO; self->_commandDeadline = 0;
        SKZero(self->_dkey, sizeof self->_dkey); self->_dkeyLength = 0;
        self.status = @"只读 GATT 识别中：无钥匙读取、订阅、认证或写入";
        [self setPhase:SKConnecting timeout:15];
        [self note:@"PROBE_STARTED"];
        if (target.state == CBPeripheralStateConnected) [self startServiceDiscovery];
        else [self->_central connectPeripheral:target options:nil];
    });
}

#pragma mark - All-services advertising and diagnostic GATT inventory

- (NSString *)serviceLabel:(CBUUID *)uuid {
    if ([self targetMatchesSelection] && [uuid isEqual:_targetServiceUUID]) return [@"已配置目标服务（未验证） · " stringByAppendingString:uuid.UUIDString];
    NSDictionary *standard = @{@"1800":@"Generic Access", @"1801":@"Generic Attribute",
        @"180A":@"Device Information", @"180F":@"Battery"};
    NSString *label = standard[uuid.UUIDString.uppercaseString];
    return label ? [NSString stringWithFormat:@"%@ · %@", label, uuid.UUIDString] : uuid.UUIDString;
}

- (void)centralManager:(CBCentralManager *)central didDiscoverPeripheral:(CBPeripheral *)peripheral
    advertisementData:(NSDictionary<NSString *, id> *)advertisementData RSSI:(NSNumber *)RSSI {
    if (central != _central || !self.scanning || ![self foreground] || _peer || _retiring.count || _phase != SKIdle) return;
    NSString *identifier = peripheral.identifier.UUIDString;
    if (!_records[identifier] && _order.count >= 80) return;
    NSMutableOrderedSet<CBUUID *> *uuids = [NSMutableOrderedSet orderedSet];
    for (NSString *key in @[CBAdvertisementDataServiceUUIDsKey, CBAdvertisementDataOverflowServiceUUIDsKey,
                            CBAdvertisementDataSolicitedServiceUUIDsKey]) {
        id values = advertisementData[key];
        if ([values isKindOfClass:NSArray.class]) for (id uuid in values)
            if ([uuid isKindOfClass:CBUUID.class]) [uuids addObject:uuid];
    }
    id serviceData = advertisementData[CBAdvertisementDataServiceDataKey];
    if ([serviceData isKindOfClass:NSDictionary.class]) for (id uuid in serviceData)
        if ([uuid isKindOfClass:CBUUID.class]) [uuids addObject:uuid];
    NSMutableArray<NSString *> *labels = [NSMutableArray array];
    for (CBUUID *uuid in uuids) [labels addObject:[self serviceLabel:uuid]];
    id localName = advertisementData[CBAdvertisementDataLocalNameKey];
    NSString *name = [localName isKindOfClass:NSString.class] ? localName : peripheral.name;
    NSDictionary *record = @{ @"identifier":identifier, @"name":name.length ? name : @"未命名设备",
        @"rssi":RSSI, @"services":[labels copy],
        @"configuredServiceAdvertised":@([identifier isEqualToString:_targetIdentifier] && _targetServiceUUID && [uuids containsObject:_targetServiceUUID]) };
    if (!_records[identifier]) [_order addObject:identifier];
    _seen[identifier] = peripheral; _records[identifier] = record;
    if ([identifier isEqualToString:self.selectedIdentifier]) {
        self.RSSI = RSSI;
        // Observation-only callback; the coordinator has no automatic-send path.
        if (self.onRSSI) self.onRSSI(RSSI.intValue);
    }
    [self publishDevices]; // Discovery NEVER selects, connects or writes.
}

- (void)startServiceDiscovery {
    if (![self activePeer:_peer] || _phase != SKConnecting || ![self foreground]) return;
    [self setPhase:SKServices timeout:8];
    [self note:_probe ? @"PROBE_SERVICES_STARTED" : @"GATT_SERVICES_STARTED"];
    [_peer discoverServices:nil]; // Explicitly requested link/probe, not discovery scan.
}

- (void)publishInventory {
    NSMutableArray *services = [NSMutableArray array];
    for (CBService *service in _inventory) {
        NSMutableArray *characteristics = [NSMutableArray array];
        NSUInteger count = 0;
        for (CBCharacteristic *characteristic in service.characteristics) {
            if (count++ >= 128) break;
            NSString *role = @"other";
            if ([self targetMatchesSelection] && [service.UUID isEqual:_targetServiceUUID]) {
                if ([characteristic.UUID isEqual:_targetWriteUUID]) role = @"write";
                if ([characteristic.UUID isEqual:_targetNotifyUUID]) role = @"notify";
            }
            [characteristics addObject:@{@"uuid":characteristic.UUID.UUIDString,
                @"properties":@(characteristic.properties), @"role":role}];
        }
        [services addObject:@{@"uuid":service.UUID.UUIDString, @"label":[self serviceLabel:service.UUID],
            @"characteristics":[characteristics copy]}];
    }
    NSMutableDictionary *record = [_records[self.selectedIdentifier] mutableCopy];
    if (record) {
        record[@"gattServices"] = [services copy];
        record[@"gattReadOnlyProbe"] = @(_probe);
        record[@"gattComplete"] = @(_pendingServices.count == 0 && !_inventoryFailed);
        _records[self.selectedIdentifier] = [record copy]; [self publishDevices];
    }
    [self note:@"GATT_INVENTORY_UPDATED"]; // UUIDs are UI diagnostics, not event identifiers.
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverServices:(NSError *)error {
    if (![self activePeer:peripheral] || _phase != SKServices) return;
    if (![self foreground]) { [self disconnect]; return; }
    if (error || !peripheral.services.count || peripheral.services.count > 64) {
        [self endLink:@"服务发现失败或服务数超限；未认证，车辆状态未知" code:@"GATT_SERVICES_FAILED" cancel:YES]; return;
    }
    _inventory = [peripheral.services copy];
    _pendingServices = [NSMutableSet setWithArray:_inventory];
    _keyService = nil; _inventoryFailed = NO;
    NSUInteger matching = 0;
    for (CBService *service in _inventory) {
        if ([self targetMatchesSelection] && [service.UUID isEqual:_targetServiceUUID]) { _keyService = service; matching++; }
    }
    if (matching != 1) _keyService = nil;
    [self setPhase:SKCharacteristics timeout:12];
    [self publishInventory];
    for (CBService *service in _inventory) [peripheral discoverCharacteristics:nil forService:service];
}

- (void)peripheral:(CBPeripheral *)peripheral didDiscoverCharacteristicsForService:(CBService *)service error:(NSError *)error {
    if (![self activePeer:peripheral] || _phase != SKCharacteristics || ![_pendingServices containsObject:service]) return;
    if (![self foreground]) { [self disconnect]; return; }
    [_pendingServices removeObject:service];
    if (error || service.characteristics.count > 128) _inventoryFailed = YES;
    [self publishInventory];
    if (_pendingServices.count) return;
    // Critical separation: a probe exits BEFORE any subscription, nonce or auth path.
    if (_probe) {
        [self endLink:_inventoryFailed ? @"只读 GATT 识别部分完成；已请求断开，无认证或写入"
                                      : @"只读 GATT 识别完成；已请求断开，无认证或写入"
                 code:_inventoryFailed ? @"PROBE_PARTIAL_FINISHED" : @"PROBE_FINISHED" cancel:YES];
        return;
    }
    if (!_keyService || _inventoryFailed) {
        [self endLink:@"GATT 与预期协议不匹配；仅保留诊断清单，禁止写入"
                 code:@"GATT_PROTOCOL_MISMATCH" cancel:YES]; return;
    }
    NSUInteger writes = 0, notifies = 0;
    for (CBCharacteristic *characteristic in _keyService.characteristics) {
        if ([characteristic.UUID isEqual:_targetWriteUUID]) { _writeChar = characteristic; writes++; }
        if ([characteristic.UUID isEqual:_targetNotifyUUID]) { _notifyChar = characteristic; notifies++; }
    }
    if (writes != 1 || notifies != 1 || !(_writeChar.properties & CBCharacteristicPropertyWrite)
        || !(_notifyChar.properties & (CBCharacteristicPropertyNotify | CBCharacteristicPropertyIndicate))
        || [peripheral maximumWriteValueLengthForType:CBCharacteristicWriteWithResponse] < 20) {
        [self endLink:@"协议特征或确认写入能力不匹配；禁止认证与控制"
                 code:@"GATT_CHARACTERISTICS_MISMATCH" cancel:YES]; return;
    }
    [self setPhase:SKNotify timeout:8];
    [self note:@"NOTIFICATION_ENABLE_STARTED"];
    [peripheral setNotifyValue:YES forCharacteristic:_notifyChar];
}

- (void)peripheral:(CBPeripheral *)peripheral didUpdateNotificationStateForCharacteristic:(CBCharacteristic *)characteristic error:(NSError *)error {
    if (_probe || ![self activePeer:peripheral] || characteristic != _notifyChar) return;
    if (error || !characteristic.isNotifying) {
        [self endLink:@"通知订阅失败或丢失；认证失效，车辆状态未知" code:@"NOTIFICATION_FAILED" cancel:YES]; return;
    }
    if (_phase != SKNotify) return;
    if (![self foreground]) { [self disconnect]; return; }
    if (_legacyMode && _targetLegacy) { [self beginLegacy]; return; }
    NSData *frame = [self.codec wakeFrame];
    if (frame.length != 7) {
        [self endLink:@"唤醒帧生成失败；车辆状态未知" code:@"CODEC_WAKE_FAILED" cancel:YES]; return;
    }
    [self writeFrame:frame phase:SKWakeWrite];
}

#pragma mark - Strict Swift codec, acknowledged writes and one command per session

- (uint64_t)legacyNowMs {
    return (uint64_t)(NSProcessInfo.processInfo.systemUptime * 1000.0);
}

- (void)beginLegacy {
    id<SKLegacyCodec> legacy = (id<SKLegacyCodec>)self.codec;
    if (![legacy beginLegacySessionWithUID:[NSData dataWithBytes:_legacyUID length:11]
                                  password14:[NSData dataWithBytes:_legacyPwd length:14]
                                       nowMs:[self legacyNowMs]]) {
        [self endLink:@"Legacy 会话初始化失败；车辆状态未知" code:@"LEGACY_SESSION_FAILED" cancel:YES]; return;
    }
    [self note:@"LEGACY_AUTHENTICATION_STARTED"];
    [self scheduleLegacy];
}

- (void)scheduleLegacy {
    [_legacyTimer invalidate]; _legacyTimer = nil;
    if (!_legacyMode || _probe || ![self foreground] || !_peer || _peer.state != CBPeripheralStateConnected) return;
    id<SKLegacyCodec> legacy = (id<SKLegacyCodec>)self.codec;
    if (![legacy legacyTickAtNowMs:[self legacyNowMs]]) {
        [self endLink:@"Legacy 握手超时或状态异常；车辆状态未知" code:@"LEGACY_STATE_FAILED" cancel:YES]; return;
    }
    if (_phase == SKLegacyWrite) return;
    if (_phase == SKReady && _pendingControl == 0) return;
    NSDictionary *entry = [legacy pollLegacyFrameAtNowMs:[self legacyNowMs]];
    if (!entry) {
        __weak __typeof__(self) weakSelf = self;
        _legacyTimer = [NSTimer timerWithTimeInterval:0.05 repeats:NO block:^(NSTimer *timer) {
            (void)timer; [weakSelf scheduleLegacy];
        }];
        [NSRunLoop.mainRunLoop addTimer:_legacyTimer forMode:NSRunLoopCommonModes];
        return;
    }
    NSData *frame = entry[@"data"];
    if (![frame isKindOfClass:NSData.class] || frame.length != 20) {
        [self endLink:@"Legacy 帧生成失败；车辆状态未知" code:@"LEGACY_FRAME_FAILED" cancel:YES]; return;
    }
    _legacySequence = [entry[@"sequence"] unsignedIntValue];
    [self writeFrame:frame phase:SKLegacyWrite];
}

- (void)legacyWriteFinished:(BOOL)success {
    id<SKLegacyCodec> legacy = (id<SKLegacyCodec>)self.codec;
    BOOL accepted = [legacy legacyWriteCompletedSequence:_legacySequence success:success nowMs:[self legacyNowMs]];
    if (!success) {
        [self endLink:@"Legacy 写入失败；车辆状态未知" code:@"LEGACY_WRITE_FAILED" cancel:YES]; return;
    }
    if (!accepted) return;
    NSTimeInterval timeout = 2.0;
    if (_pendingControl != 0) {
        timeout = _commandDeadline - NSProcessInfo.processInfo.systemUptime;
        if (timeout <= 0) { [self phaseExpired]; return; }
    }
    // Keep the CoreBluetooth write timeout from firing on an already accepted
    // frame. The core owns the response deadline; this is only a fail-safe.
    [self setPhase:SKLegacyWait timeout:timeout];
    [self scheduleLegacy];
}

- (void)writeFrame:(NSData *)frame phase:(SKPhase)phase {
    BOOL legacyWrite = (phase == SKLegacyWrite);
    if (!self.protocolSendEnabled || _probe || ![self activePeer:_peer] || _peer.state != CBPeripheralStateConnected || ![self foreground]
        || !_writeChar || !_notifyChar.isNotifying || (frame.length != 7 && frame.length != 20)
        || (legacyWrite && (!_legacyMode || (_phase == SKReady && _pendingControl == 0)))
        || (phase == SKCommandWrite && (!_operationIdentifier || !_sessionCommandUsed || NSProcessInfo.processInfo.systemUptime >= _commandDeadline))) {
        [self endLink:@"写入前连接条件失效；车辆状态未知" code:@"WRITE_PRECONDITION_FAILED" cancel:YES]; return;
    }
    _writeCompleted = NO; _replyReceived = NO; _reply = nil;
    if (!legacyWrite) [self.codec resetNotificationStream];
    NSTimeInterval timeout = phase == SKCommandWrite ? _commandDeadline-NSProcessInfo.processInfo.systemUptime : 3;
    if (legacyWrite) timeout = 2.0;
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
    if (_phase == SKLegacyWrite) {
        if (![self foreground]) { [self disconnect]; return; }
        [self legacyWriteFinished:error == nil];
        return;
    }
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
    if (![self foreground] && !(_backgroundReady && _phase == SKReady && _pendingControl == 0)) {
        [self disconnect]; return;
    }
    NSData *data = characteristic.value;
    if (!data.length || data.length > 4096) { [self note:@"NOTIFICATION_LENGTH_IGNORED"]; return; }
    NSArray<NSDictionary *> *records = [self.codec consumeNotification:data];
    if (!records) { [self endLink:@"通知处理失败；车辆状态未知" code:@"STRICT_NOTIFICATION_FAILED" cancel:YES]; return; }
    NSUInteger generation = _generation;
    for (NSDictionary *record in records) {
        [self receiveRecord:record];
        if (_generation != generation || ![self activePeer:peripheral]) break;
    }
    if (_legacyMode && _generation == generation && [self activePeer:peripheral]) [self scheduleLegacy];
}

- (void)receiveRecord:(NSDictionary *)record {
    if (_probe) return;
    NSString *kind = record[@"kind"];
    if (_legacyMode && [kind hasPrefix:@"legacy"]) {
        if ([kind isEqual:@"legacyVersion"]) {
            if ([record[@"version"] unsignedCharValue] != 1) {
                [self endLink:@"Legacy 版本协商失败；车辆状态未知" code:@"LEGACY_VERSION_REJECTED" cancel:YES];
            } else {
                [self note:@"LEGACY_VERSION_ACCEPTED"];
                [self setPhase:SKIdle timeout:0];
                [self scheduleLegacy];
            }
            return;
        }
        if ([kind isEqual:@"legacyKA"]) {
            if (![record[@"verifyMatches"] boolValue]) {
                [self endLink:@"Legacy KA 验证值不匹配；车辆状态未知" code:@"LEGACY_KA_VERIFY_MISMATCH" cancel:YES];
            } else {
                [self note:@"LEGACY_KA_ACCEPTED"];
                [self setPhase:SKIdle timeout:0];
                [self scheduleLegacy];
            }
            return;
        }
        if ([kind isEqual:@"legacyAuth"]) {
            if ([record[@"result"] unsignedCharValue] == 1) {
                self.authenticated = YES;
                [self setPhase:SKReady timeout:60];
                [self note:@"LEGACY_AUTHENTICATION_CONFIRMED"];
            } else {
                [self endLink:@"Legacy 凭据认证被拒绝；车辆状态未知" code:@"AUTHENTICATION_REJECTED" cancel:YES];
            }
            return;
        }
    }
    if (_legacyMode && _pendingControl != 0 && [kind isEqual:@"control"]) {
        NSTimeInterval received = NSProcessInfo.processInfo.systemUptime;
        BOOL acknowledged = [record[@"command"] unsignedCharValue] == _pendingControl
            && [record[@"result"] unsignedCharValue] == 1
            && received < _commandDeadline && _operationIdentifier && _sessionIdentifier && self.recordProtocolACK;
        if (acknowledged) acknowledged = self.recordProtocolACK(_operationIdentifier, _sessionIdentifier,
                                                                 _pendingControl, _pendingCounter, received);
        NSString *message = acknowledged ? @"收到本次会话匹配协议正回包；序号已消费，仍需现场核对物理门锁"
            : @"协议负回包、确认超时或记录失败；结果未知，序号已消费，不重发";
        [self finishCommand:acknowledged message:message];
        [self endLink:message code:acknowledged ? @"COMMAND_PROTOCOL_ACK_RECORDED_SESSION_CLOSED" : @"COMMAND_UNKNOWN_SESSION_CLOSED" cancel:YES];
        return;
    }
    if ([kind isEqual:@"status"]) {
        // 0x3D is a fresh observation supplied by the vehicle. It is never
        // inferred from an E5 control ACK or from RSSI.
        NSDictionary *copy = [record copy];
        self.vehicleStatusObservation = copy;
        self.vehicleStatusObservationAt = NSProcessInfo.processInfo.systemUptime;
        [self note:@"VEHICLE_STATUS_OBSERVED"];
        void (^callback)(NSDictionary *) = self.onVehicleStatus;
        if (callback) callback(copy);
        [self changed];
        return;
    }
    if (_replyReceived) return;
    BOOL match = NO;
    if (_phase == SKRandomWrite || _phase == SKRandomReply) match = [kind isEqual:@"random"];
    else if (_phase == SKAuthWrite || _phase == SKAuthReply) match = [kind isEqual:@"auth"];
    else if (_phase == SKCommandWrite || _phase == SKCommandReply)
        match = [kind isEqual:@"control"] && [record[@"command"] unsignedCharValue] == _pendingControl
            && NSProcessInfo.processInfo.systemUptime < _commandDeadline;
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
            && received < _commandDeadline && _operationIdentifier && _sessionIdentifier && self.recordProtocolACK;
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
        else if (![@[@(0x05),@(0x07),@(0x06),@(0x1A),@(0x18),@(0x0C),@(0x03),@(0x08),@(0x02),@(0x09),@(0x16),@(0x0A)]
                   containsObject:@(control)]) rejection = @"未验证的控制动作；未发送";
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
            && [operationID isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:operationID]
            && [sessionID isKindOfClass:NSString.class] && [sessionID isEqualToString:self->_sessionIdentifier];
        if (!reservationOK) {
            [self endLink:@"写前计数记录未就绪；本次未写入，可能的持久 pending 仍需核对" code:@"COMMAND_RESERVATION_FAILED" cancel:YES];
            if (completion) dispatch_async(dispatch_get_main_queue(), ^{ completion(NO, @"写前计数记录失败；未写入，不自动重试"); });
            return;
        }
        self->_sessionCommandUsed = YES; self->_pendingControl = control; self->_pendingCounter = counter.unsignedShortValue;
        self->_operationIdentifier = operationID; self->_commandDeadline = deadline.doubleValue; self->_commandCompletion = [completion copy];
        NSData *frame = nil;
        if (self->_legacyMode) {
            id<SKLegacyCodec> legacy = (id<SKLegacyCodec>)self.codec;
            uint64_t operation = legacyOperationID(operationID);
            if (operation == 0 || ![legacy queueLegacyControlCommand:control serial:counter.unsignedShortValue
                                                             operationID:operation timeoutMs:8000 nowMs:[self legacyNowMs]]) {
                [self endLink:@"Legacy 控制帧排队失败；本次未写入，可能的持久 pending 仍需核对" code:@"LEGACY_CONTROL_QUEUE_FAILED" cancel:YES]; return;
            }
            [self scheduleLegacy];
            return;
        }
        frame = [self.codec controlFrameWithCommand:control counter:self->_pendingCounter];
        if (frame.length != 20) {
            [self endLink:@"控制帧生成失败；counter 已消费，保留未知结果并等待核对" code:@"CODEC_CONTROL_FAILED_AFTER_RESERVATION" cancel:YES]; return;
        }
        self.status = @"等待本次指令协议确认；8 秒时限，不自动重试，物理锁态未知";
        [self note:[NSString stringWithFormat:@"COMMAND_RESERVED_BEFORE_WRITE_%02X", control]];
        [self writeFrame:frame phase:SKCommandWrite];
    });
}

- (void)readRSSI {
    SKMain(^{
        if (self->_probe || self->_phase != SKReady || self.busy || !self.authenticated
            || ![self activePeer:self->_peer] || ![self foreground]) return;
        self->_rssiPending = YES;
        NSUInteger generation = self->_generation, serial = ++self->_rssiSerial;
        __weak __typeof__(self) weakSelf = self;
        self->_rssiTimer = [NSTimer timerWithTimeInterval:2 repeats:NO block:^(NSTimer *timer) {
            (void)timer;
            SKBLEManager *s = weakSelf;
            if (!s || s->_generation != generation || s->_rssiSerial != serial || !s->_rssiPending) return;
            s->_rssiPending = NO; s.RSSI = nil;
            [s note:@"RSSI_TIMEOUT"];
        }];
        [NSRunLoop.mainRunLoop addTimer:self->_rssiTimer forMode:NSRunLoopCommonModes];
        [self changed];
        [self->_peer readRSSI];
    });
}

- (void)peripheral:(CBPeripheral *)peripheral didReadRSSI:(NSNumber *)RSSI error:(NSError *)error {
    if (_probe || ![self activePeer:peripheral] || _phase != SKReady || !_rssiPending) return;
    [_rssiTimer invalidate]; _rssiTimer = nil; _rssiPending = NO; _rssiSerial++;
    if (error || RSSI.intValue == 127 || RSSI.intValue > 20 || RSSI.intValue < -127) {
        self.RSSI = nil; [self note:@"RSSI_UNAVAILABLE"]; return;
    }
    self.RSSI = RSSI; [self changed];
    NSUInteger generation = _generation;
    __weak __typeof__(self) weakSelf = self;
    dispatch_async(dispatch_get_main_queue(), ^{
        SKBLEManager *s = weakSelf;
        if (!s || s->_generation != generation || ![s activePeer:peripheral] || !s.authenticated) return;
        void (^callback)(int) = s.onRSSI;
        if (callback) callback(RSSI.intValue);
    });
}

- (void)peripheral:(CBPeripheral *)peripheral didModifyServices:(NSArray<CBService *> *)invalidatedServices {
    if (![self activePeer:peripheral] || !invalidatedServices.count) return;
    [self endLink:@"GATT 服务已失效；已撤销认证，请显式重新识别或连接，车辆状态未知"
             code:@"GATT_SERVICES_INVALIDATED" cancel:YES];
}
@end
