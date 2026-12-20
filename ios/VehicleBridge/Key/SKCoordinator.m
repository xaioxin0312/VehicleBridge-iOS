#import "SKCoordinator.h"
#import "Core/SKCoordinatorPolicy.h"
#import "Core/SKPreviewPolicy.h"
#import <UserNotifications/UserNotifications.h>
#import <UIKit/UIKit.h>
#import <CoreMotion/CoreMotion.h>
#include <math.h>
static double SKNow(void) { return NSProcessInfo.processInfo.systemUptime; }
@interface SKCoordinator () {
    SKAutoState _machine;
    SKPreviewState _preview;
    BOOL _unlockProof,_lockProof,_wasReady;
    NSUInteger _epoch;
    NSString *_peer;
    NSTimer *_timer;
    CLLocationManager *_location;
    CLBeaconRegion *_beacon;
    BOOL _beaconInside;
    double _beaconSeen;
    BOOL _askedAlways;
    BOOL _automationBusy;
    SKRSSIFilter _rssiFilter;
    BOOL _hasFilteredRSSI;
    int _filteredRSSI;
    int _rawRSSI;
    NSUInteger _rssiSampleGeneration,_evaluatedRSSIGeneration;
    CMMotionActivityManager *_motionManager;
    SKMotionPowerState _motionPolicy;
    BOOL _motionPowerSavingEnabled,_motionObservationValid,_motionStationary;
    SKMotionPowerMode _motionMode;
    double _lastRSSIRead;
    NSUInteger _motionGeneration;
}
@property(nonatomic,readwrite,strong) SKBLEManager *link;
@property(nonatomic,readwrite) BOOL autoUnlock,autoLock;
@property(nonatomic,readwrite) NSInteger nearRSSI,farRSSI;
@property(nonatomic,readwrite) double rssiSmoothingAlpha;
@property(nonatomic,readwrite) NSInteger lastObservedRSSI;
@property(nonatomic,readwrite) NSTimeInterval lastObservedRSSIAt;
@property(nonatomic,readwrite) NSUInteger rssiObservationGeneration;
@property(nonatomic,readwrite,copy) NSString *automationStatus,*beaconStatus;
@property(nonatomic,readwrite) BOOL beaconRequired;
@property(nonatomic,readwrite) BOOL motionPowerSavingEnabled;
@property(nonatomic,readwrite,copy) NSString *motionPowerStatus;
- (void)startMotionUpdates;
- (void)updateMotionPowerStatus;
- (void)resetRSSIFilter;
@end
@implementation SKCoordinator
- (instancetype)init {
    if (!(self=[super init])) return nil;
    _link=[SKBLEManager new]; _nearRSSI=-70; _farRSSI=-82;
    NSNumber *n=[NSUserDefaults.standardUserDefaults objectForKey:@"vehiclebridge.key.nearRSSI"];
    NSNumber *f=[NSUserDefaults.standardUserDefaults objectForKey:@"vehiclebridge.key.farRSSI"];
    SKAutoConfig c=sk_auto_defaults();
    if ([n isKindOfClass:NSNumber.class] && [f isKindOfClass:NSNumber.class]) {
        c.nearRSSI=n.intValue; c.farRSSI=f.intValue;
        if (sk_auto_config_valid(&c)) { _nearRSSI=c.nearRSSI; _farRSSI=c.farRSSI; }
    }
    c=sk_auto_defaults();c.nearRSSI=(int)_nearRSSI;c.farRSSI=(int)_farRSSI;sk_auto_init(&_machine,&c);
    NSNumber *alpha = [NSUserDefaults.standardUserDefaults objectForKey:@"vehiclebridge.key.rssiSmoothingAlpha"];
    double configuredAlpha = alpha ? alpha.doubleValue : sk_rssi_filter_default_alpha();
    if (!sk_rssi_filter_init(&_rssiFilter, configuredAlpha)) {
        configuredAlpha = sk_rssi_filter_default_alpha();
        [NSUserDefaults.standardUserDefaults setDouble:configuredAlpha forKey:@"vehiclebridge.key.rssiSmoothingAlpha"];
        sk_rssi_filter_init(&_rssiFilter, configuredAlpha);
    }
    _rssiSmoothingAlpha = _rssiFilter.alpha;
    _motionPowerSavingEnabled=[NSUserDefaults.standardUserDefaults boolForKey:@"vehiclebridge.key.motionPowerSavingEnabled"];
    _motionPowerStatus=_motionPowerSavingEnabled?@"等待设备运动状态":@"静止省电未启用";
    _motionMode=SKMotionPowerNormal;sk_motion_power_init(&_motionPolicy);
    if(_motionPowerSavingEnabled)[self startMotionUpdates];
    _automationStatus=@"自动控制默认关闭；开启靠近解锁或离开锁车后按新鲜状态与阈值评估";
    sk_preview_init(&_preview, (int)_nearRSSI, (int)_farRSSI);
    _beaconStatus=@"未配置（不假定车辆自带 iBeacon）";
    __weak __typeof__(self) weakSelf=self;
    _link.onChange=^{ [weakSelf linkChanged]; };
    _link.onRSSI=^(int rssi){ [weakSelf receivedRSSI:rssi]; };
    _link.onVehicleStatus=^(NSDictionary *status){ [weakSelf receivedVehicleStatus:status]; };
    _timer=[NSTimer scheduledTimerWithTimeInterval:1 repeats:YES block:^(__unused NSTimer *t){
        SKCoordinator *s=weakSelf; if (!s) return;
        double now=SKNow();
        if(s.motionPowerSavingEnabled){
            SKMotionPowerMode previous=s->_motionMode;
            s->_motionMode=sk_motion_power_update(&s->_motionPolicy,now,s->_motionObservationValid,
                s->_motionStationary,s.autoUnlock||s.autoLock);
            if(previous!=s->_motionMode){
                [s resetRSSIFilter];
                sk_preview_init(&s->_preview,(int)s.nearRSSI,(int)s.farRSSI);
                [s updateMotionPowerStatus];[s changed];
            }
        }
        NSTimeInterval interval=s->_motionMode==SKMotionPowerLowRate?2.0:1.0;
        if(s->_motionMode!=SKMotionPowerPaused&&s.link.authenticated&&!s.link.busy&&
           UIApplication.sharedApplication.applicationState==UIApplicationStateActive&&
           (s->_lastRSSIRead==0||now-s->_lastRSSIRead>=interval)){
            s->_lastRSSIRead=now;[s.link readRSSI];
        }
        if ((s.autoUnlock || s.autoLock) && !sk_preview_fresh(&s->_preview, now)) {
            sk_preview_init(&s->_preview, (int)s.nearRSSI, (int)s.farRSSI);
            s.automationStatus=@"预览：RSSI 已过期或未采样；等待显式扫描所选设备，不据此发车锁命令";
            [s changed];
        }
    }];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(backgrounded) name:UIApplicationDidEnterBackgroundNotification object:nil];
    [NSNotificationCenter.defaultCenter addObserver:self selector:@selector(foregrounded) name:UIApplicationDidBecomeActiveNotification object:nil];
    return self;
}
- (void)dealloc { [_timer invalidate]; [_motionManager stopActivityUpdates]; [NSNotificationCenter.defaultCenter removeObserver:self]; }
- (void)changed { if (_onChange) _onChange(); }
- (void)updateMotionPowerStatus {
    if(!_motionPowerSavingEnabled){_motionPowerStatus=@"静止省电未启用";return;}
    if(!_motionObservationValid){_motionPowerStatus=@"设备运动状态不可用；保持正常采样";return;}
    switch(_motionMode){
        case SKMotionPowerLowRate:_motionPowerStatus=@"连续静止 2 分钟：RSSI 每 2 秒采样；连接保持";break;
        case SKMotionPowerPaused:_motionPowerStatus=@"静止 10 分钟且自动化关闭：暂停 RSSI 采样；已认证连接保持";break;
        default:_motionPowerStatus=@"静止省电已开启：正常采样";break;
    }
}
- (void)startMotionUpdates {
    if(!_motionPowerSavingEnabled||UIApplication.sharedApplication.applicationState!=UIApplicationStateActive)return;
    if(![CMMotionActivityManager isActivityAvailable]){
        _motionObservationValid=NO;_motionMode=SKMotionPowerNormal;sk_motion_power_init(&_motionPolicy);
        [self updateMotionPowerStatus];[self changed];return;
    }
    if(!_motionManager)_motionManager=[CMMotionActivityManager new];
    NSUInteger generation=++_motionGeneration;
    __weak __typeof__(self) weakSelf=self;
    [_motionManager startActivityUpdatesToQueue:NSOperationQueue.mainQueue withHandler:^(CMMotionActivity *activity,NSError *error){
        SKCoordinator *s=weakSelf;if(!s||!s.motionPowerSavingEnabled||s->_motionGeneration!=generation)return;
        BOOL known=activity&&(activity.stationary||activity.walking||activity.running||activity.automotive||activity.cycling)&&
            activity.confidence>=CMMotionActivityConfidenceMedium;
        s->_motionObservationValid=error==nil&&known;
        s->_motionStationary=s->_motionObservationValid&&activity.stationary;
        SKMotionPowerMode old=s->_motionMode;
        s->_motionMode=sk_motion_power_update(&s->_motionPolicy,SKNow(),s->_motionObservationValid,
            s->_motionStationary,s.autoUnlock||s.autoLock);
        if(old!=s->_motionMode){
            [s resetRSSIFilter];
            sk_preview_init(&s->_preview,(int)s.nearRSSI,(int)s.farRSSI);
            [s updateMotionPowerStatus];[s changed];
        }else if(!s->_motionObservationValid){[s updateMotionPowerStatus];[s changed];}
    }];
    _motionObservationValid=NO;_motionMode=SKMotionPowerNormal;sk_motion_power_init(&_motionPolicy);
    [self updateMotionPowerStatus];
}
- (void)setMotionPowerSavingEnabled:(BOOL)enabled {
    if(_motionPowerSavingEnabled==enabled)return;
    _motionPowerSavingEnabled=enabled;
    [NSUserDefaults.standardUserDefaults setBool:enabled forKey:@"vehiclebridge.key.motionPowerSavingEnabled"];
    _motionObservationValid=NO;_motionStationary=NO;_motionMode=SKMotionPowerNormal;_lastRSSIRead=0;
    sk_motion_power_init(&_motionPolicy);
    if(enabled)[self startMotionUpdates];else{_motionGeneration++;[_motionManager stopActivityUpdates];[self updateMotionPowerStatus];}
    [self changed];
}
- (void)resetRSSIFilter {
    sk_rssi_filter_reset(&_rssiFilter);
    _hasFilteredRSSI=NO;
    _filteredRSSI=0;
    _rssiSampleGeneration=0;
    _evaluatedRSSIGeneration=0;
}
- (BOOL)manualACKsConfirmed { return _unlockProof && _lockProof && _link.authenticated; }
- (BOOL)automationSendEnabled { return _link.authenticated && _link.protocolSendEnabled && (_autoUnlock || _autoLock); }
- (void)linkChanged {
    BOOL ready=_link.authenticated;
    NSString *peer=_link.selectedIdentifier;
    if ((_wasReady && !ready) || !((_peer==peer)||[_peer isEqualToString:peer])) [self invalidateVerification];
    _wasReady=ready; _peer=[peer copy]; [self changed];
}
- (void)invalidateVerification {
    _epoch++;
    [self resetRSSIFilter];
    _unlockProof=NO; _lockProof=NO; _autoUnlock=NO; _autoLock=NO; _automationBusy=NO;
    SKAutoConfig c=sk_auto_defaults();c.nearRSSI=(int)_nearRSSI;c.farRSSI=(int)_farRSSI;sk_auto_init(&_machine,&c);
    sk_preview_init(&_preview, (int)_nearRSSI, (int)_farRSSI);
    _automationStatus=@"自动控制已关闭；协议 ACK 不作为物理锁态或实车验证";[self changed];
}
- (void)backgrounded {
    /* Foreground-only preview; a stale sample never survives backgrounding. */
    _motionGeneration++;[_motionManager stopActivityUpdates];
    _motionObservationValid=NO;_motionStationary=NO;_motionMode=SKMotionPowerNormal;_lastRSSIRead=0;
    sk_motion_power_init(&_motionPolicy);[self updateMotionPowerStatus];
    [self invalidateVerification];
}
- (void)foregrounded {
    if(_motionPowerSavingEnabled)[self startMotionUpdates];
}
- (BOOL)fail:(NSString *)message error:(NSError **)error {
    if(error)*error=[NSError errorWithDomain:@"SongKey16" code:1 userInfo:@{NSLocalizedDescriptionKey:message}];return NO;
}
- (BOOL)setAutomaticUnlock:(BOOL)unlock lock:(BOOL)lock error:(NSError **)error {
    (void)error;
    _autoUnlock=unlock; _autoLock=lock;
    [self resetRSSIFilter];
    _automationBusy=NO;
    SKAutoConfig c=sk_auto_defaults();
    c.nearRSSI=(int)_nearRSSI; c.farRSSI=(int)_farRSSI;
    c.nearHold=2.0; c.farHold=4.0; c.cooldown=30.0; c.staleAfter=4.0;
    c.unlockEnabled=unlock; c.lockEnabled=lock;
    sk_auto_init(&_machine,&c);
    sk_preview_init(&_preview, (int)_nearRSSI, (int)_farRSSI);
    _automationStatus=unlock||lock
        ? @"自动控制已开启：满足靠近/离开阈值、车辆状态与前 iBeacon 条件后触发解锁/锁车"
        : @"自动控制已关闭";
    [self changed]; return YES;
}
- (BOOL)setRSSISmoothingAlpha:(double)alpha error:(NSError **)error {
    if (!isfinite(alpha) || alpha < 0.05 || alpha > 1.0) {
        return [self fail:@"RSSI 平滑系数应在 0.05 至 1.00 之间。" error:error];
    }
    if (_automationBusy) {
        return [self fail:@"自动车辆命令进行中，暂不能改变 RSSI 平滑系数。" error:error];
    }
    if (!sk_rssi_filter_init(&_rssiFilter, alpha)) {
        return [self fail:@"RSSI 平滑系数无效。" error:error];
    }
    _rssiSmoothingAlpha = _rssiFilter.alpha;
    [NSUserDefaults.standardUserDefaults setDouble:_rssiSmoothingAlpha
                                             forKey:@"vehiclebridge.key.rssiSmoothingAlpha"];
    _hasFilteredRSSI = NO;
    _filteredRSSI = 0;
    [self setAutomaticUnlock:_autoUnlock lock:_autoLock error:error];
    _automationStatus = [NSString stringWithFormat:@"RSSI 平滑系数已保存：%.2f；自动判定窗口已重新开始", _rssiSmoothingAlpha];
    [self changed];
    return YES;
}

- (BOOL)setNear:(NSInteger)near far:(NSInteger)far error:(NSError **)error {
    SKAutoConfig c=sk_auto_defaults();c.nearRSSI=(int)near;c.farRSSI=(int)far;
    if (near<INT_MIN||near>INT_MAX||far<INT_MIN||far>INT_MAX||!sk_auto_config_valid(&c)) return [self fail:@"阈值应在 −110 至 −20 dBm，靠近阈值至少比远离强 5 dB。" error:error];
    if(_link.busy)return [self fail:@"操作进行中，暂不能改变阈值。" error:error];
    _nearRSSI=near;_farRSSI=far;_autoUnlock=NO;_autoLock=NO;_automationBusy=NO;
    [self resetRSSIFilter];
    sk_auto_init(&_machine,&c);
    [NSUserDefaults.standardUserDefaults setInteger:near forKey:@"vehiclebridge.key.nearRSSI"];
    [NSUserDefaults.standardUserDefaults setInteger:far forKey:@"vehiclebridge.key.farRSSI"];
    sk_preview_init(&_preview, (int)near, (int)far);
    _automationStatus=@"阈值已更新；自动门禁已关闭";[self changed];return YES;
}
- (void)manualControl:(uint8_t)command completion:(void (^)(BOOL,NSString *))completion {
    // Transport validates its own fresh session and durable transaction. It closes
    // the connection after one command, so a later auth flag must not erase an ACK.
    __weak __typeof__(self) w=self;
    [_link sendControl:command completion:^(BOOL ok,NSString *message){
        SKCoordinator *s=w;if(s)[s changed];
        if(completion)completion(ok,message);
    }];
}

- (BOOL)freshVehicleStatus {
    NSDictionary *s = _link.vehicleStatusObservation;
    if (![s isKindOfClass:NSDictionary.class]) return NO;
    NSTimeInterval age = SKNow() - _link.vehicleStatusObservationAt;
    return age >= 0.0 && age <= 15.0;
}

- (BOOL)vehicleStatusAllowsCommand:(uint8_t)command {
    if (![self freshVehicleStatus]) return NO;
    NSDictionary *s = _link.vehicleStatusObservation;
    NSNumber *closed = s[@"closuresClosed"], *locked = s[@"locksLocked"];
    NSNumber *unlocked = s[@"locksUnlocked"];
    if (![closed isKindOfClass:NSNumber.class] || !closed.boolValue) return NO;
    if (command == SK_UNLOCK) return [locked isKindOfClass:NSNumber.class] && locked.boolValue;
    if (command == SK_LOCK) return [unlocked isKindOfClass:NSNumber.class] && unlocked.boolValue;
    return NO;
}

- (void)receivedVehicleStatus:(NSDictionary *)status {
    (void)status;
    if (!(_autoUnlock || _autoLock)) return;
    [self evaluateAutomation];
    [self changed];
}

- (void)receivedRSSI:(int)rssi {
    BOOL validObservation = rssi <= -1 && rssi >= -110;
    if (validObservation) {
        _lastObservedRSSI = rssi;
        _lastObservedRSSIAt = SKNow();
        _rssiObservationGeneration++;
    }
    if (!(_autoUnlock || _autoLock)) {
        if (validObservation) [self changed];
        return;
    }
    int filtered = 0;
    if (!sk_rssi_filter_sample(&_rssiFilter, rssi, &filtered)) {
        _hasFilteredRSSI=NO;_filteredRSSI=0;
        sk_preview_init(&_preview,(int)_nearRSSI,(int)_farRSSI);
        _automationStatus=@"RSSI 样本无效；平滑窗口已清空，不发送自动指令";
        [self changed];
        return;
    }
    _filteredRSSI=filtered;_rawRSSI=rssi;_hasFilteredRSSI=YES;_rssiSampleGeneration++;
    BOOL beaconOK=!_beaconRequired || (_location.authorizationStatus==kCLAuthorizationStatusAuthorizedAlways&&_beaconInside&&_beaconSeen>0&&SKNow()-_beaconSeen<=10);
    BOOL active=UIApplication.sharedApplication.applicationState==UIApplicationStateActive;
    SKPreviewLabel label=sk_preview_sample(&_preview,SKNow(),filtered,active&&beaconOK);
    if (!active || !beaconOK) {
        _automationStatus=@"等待前台与已配置 iBeacon 的新鲜条件；没有车辆发送";
    } else if(label==SKPreviewNear && _autoUnlock) {
        _automationStatus=@"信号满足靠近门槛；正在检查新鲜 0x3D 状态与自动解锁";
    } else if(label==SKPreviewFar && _autoLock) {
        _automationStatus=@"信号满足离开门槛；正在检查新鲜 0x3D 状态与自动锁车";
    } else {
        _automationStatus=@"正在观察所选设备 RSSI 与持续时间";
    }
    [self evaluateAutomation];
    [self changed];
}

- (void)evaluateAutomation {
    if (!(_autoUnlock || _autoLock)) return;
    if (_automationBusy) return;
    BOOL active = UIApplication.sharedApplication.applicationState == UIApplicationStateActive;
    BOOL beaconOK = !_beaconRequired || (_location.authorizationStatus == kCLAuthorizationStatusAuthorizedAlways
        && _beaconInside && _beaconSeen > 0 && SKNow() - _beaconSeen <= 10);
    if (!active || !beaconOK) { return; }
    if (!_link.authenticated || !_link.protocolSendEnabled || _link.busy) { return; }
    if (!_hasFilteredRSSI || !sk_preview_fresh(&_preview, SKNow()) ||
        _rssiSampleGeneration == _evaluatedRSSIGeneration) return;
    int rssi = _filteredRSSI;
    if (rssi < -110 || rssi > -1) { return; }
    BOOL permitted = [self freshVehicleStatus];
    _evaluatedRSSIGeneration = _rssiSampleGeneration;
    uint8_t command = sk_auto_sample_raw(&_machine, SKNow(), rssi, _rawRSSI,
                                         _link.authenticated, permitted);
    if (command == 0 || command == 0xFF) return;
    if (![self vehicleStatusAllowsCommand:command]) return;
    _automationBusy = YES;
    _automationStatus = command == SK_UNLOCK ? @"正在自动解锁…" : @"正在自动锁车…";
    [self changed];
    __weak __typeof__(self) weakSelf = self;
    [_link sendControl:command completion:^(BOOL ok, NSString *message) {
        SKCoordinator *s = weakSelf;
        if (!s) return;
        s->_automationBusy = NO;
        double now = SKNow();
        sk_auto_result(&s->_machine, command, ok, now);
        if (s.onAutomaticResult) s.onAutomaticResult(command, ok);
        if (ok) {
            s.automationStatus = command == SK_UNLOCK ? @"自动解锁已收到协议回包，等待车辆状态复核" : @"自动锁车已收到协议回包，等待车辆状态复核";
            [s notify:s.automationStatus];
        } else {
            s->_autoUnlock = NO; s->_autoLock = NO;
            s.automationStatus = @"自动控制未确认；已停止自动发送，请重新开启";
            [s notify:s.automationStatus];
        }
        [s changed];
    }];
}
- (void)requestNotifications {
    [UNUserNotificationCenter.currentNotificationCenter requestAuthorizationWithOptions:UNAuthorizationOptionAlert|UNAuthorizationOptionSound completionHandler:^(__unused BOOL granted,__unused NSError *error){}];
}
- (void)notify:(NSString *)message {
    UNMutableNotificationContent *c=[UNMutableNotificationContent new];c.title=@"Vehicle Bridge · 蓝牙结果";c.body=message;
    UNNotificationRequest *r=[UNNotificationRequest requestWithIdentifier:NSUUID.UUID.UUIDString content:c trigger:nil];
    [UNUserNotificationCenter.currentNotificationCenter addNotificationRequest:r withCompletionHandler:nil];
}
- (void)configureBeaconUUID:(NSString *)uuid major:(uint16_t)major minor:(uint16_t)minor {
    NSUUID *u=[[NSUUID alloc]initWithUUIDString:uuid];if(!u){_beaconStatus=@"UUID 无效，未启用";[self changed];return;}
    [self disableBeacon];
    _location=[CLLocationManager new];_location.delegate=self;
    _beacon=[[CLBeaconRegion alloc]initWithUUID:u major:major minor:minor identifier:@"VehicleBridge.CarBeacon"];
    _beacon.notifyEntryStateOnDisplay=YES;_beacon.notifyOnEntry=YES;_beacon.notifyOnExit=YES;
    _beaconRequired=YES;_askedAlways=NO;_beaconStatus=@"等待始终定位授权；没有真实匹配广播则不放行自动化";
    [_location requestAlwaysAuthorization];[self updateBeaconAuthorization];[self changed];
}
- (void)disableBeacon {
    if(_beacon){[_location stopMonitoringForRegion:_beacon];[_location stopRangingBeaconsSatisfyingConstraint:_beacon.beaconIdentityConstraint];}
    _location.delegate=nil;_location=nil;_beacon=nil;_beaconRequired=NO;_beaconInside=NO;_beaconSeen=0;
    /* Changing a safety gate never silently resumes an already armed automatic operation. */
    _autoUnlock=NO;_autoLock=NO;_automationBusy=NO;_unlockProof=NO;_lockProof=NO;
    [self resetRSSIFilter];
    sk_auto_reset(&_machine);sk_preview_init(&_preview,(int)_nearRSSI,(int)_farRSSI);_epoch++;
    _beaconStatus=@"未配置（不假定车辆自带 iBeacon）";[self changed];
}
- (void)updateBeaconAuthorization {
    if(!_beaconRequired||!_location||!_beacon)return;
    CLAuthorizationStatus a=_location.authorizationStatus;
    if(a==kCLAuthorizationStatusAuthorizedAlways){
        if(![CLLocationManager isMonitoringAvailableForClass:CLBeaconRegion.class]){_beaconStatus=@"此设备不能监测 iBeacon；门禁保持关闭";return;}
        [_location startMonitoringForRegion:_beacon];[_location requestStateForRegion:_beacon];
        [_location startRangingBeaconsSatisfyingConstraint:_beacon.beaconIdentityConstraint];_beaconStatus=@"监听已配置的 iBeacon；等待真实广播";
    }else if(a==kCLAuthorizationStatusAuthorizedWhenInUse&&!_askedAlways){_askedAlways=YES;[_location requestAlwaysAuthorization];_beaconStatus=@"需要在系统设置允许始终定位，否则门禁不放行";}
    else if(a==kCLAuthorizationStatusDenied||a==kCLAuthorizationStatusRestricted){_beaconInside=NO;_beaconSeen=0;_beaconStatus=@"定位授权不可用；iBeacon 门禁不放行";}
}
- (void)locationManagerDidChangeAuthorization:(CLLocationManager *)manager {if(manager!=_location)return;[self updateBeaconAuthorization];[self changed];}
- (void)locationManager:(CLLocationManager *)manager didDetermineState:(CLRegionState)state forRegion:(CLRegion *)region {
    if(manager!=_location||![region isEqual:_beacon])return;
    _beaconInside=state==CLRegionStateInside;if(!_beaconInside)_beaconSeen=0;
    _beaconStatus=_beaconInside?@"区域内；仍需新鲜有效测距":@"不在已配置的区域内";[self changed];
}
- (void)locationManager:(CLLocationManager *)manager didEnterRegion:(CLRegion *)region {
    if(manager==_location&&[region isEqual:_beacon])[manager requestStateForRegion:region];
}
- (void)locationManager:(CLLocationManager *)manager didExitRegion:(CLRegion *)region {
    if(manager!=_location||![region isEqual:_beacon])return;
    _beaconInside=NO;_beaconSeen=0;_beaconStatus=@"已离开 iBeacon 区域；不据此发锁车指令";[self changed];
}
- (void)locationManager:(CLLocationManager *)manager didRangeBeacons:(NSArray<CLBeacon *> *)beacons satisfyingConstraint:(CLBeaconIdentityConstraint *)constraint {
    if(manager!=_location||!_beaconRequired||![constraint isEqual:_beacon.beaconIdentityConstraint]||_location.authorizationStatus!=kCLAuthorizationStatusAuthorizedAlways)return;
    for(CLBeacon *b in beacons)if([b.UUID isEqual:_beacon.UUID]&&[b.major isEqual:_beacon.major]&&[b.minor isEqual:_beacon.minor]&&b.proximity!=CLProximityUnknown&&b.rssi<0&&b.rssi>=-127){_beaconInside=YES;_beaconSeen=SKNow();_beaconStatus=@"收到已配置 iBeacon（仅作门禁，不单独触发控车）";[self changed];return;}
    if(SKNow()-_beaconSeen>10){_beaconSeen=0;_beaconStatus=@"iBeacon 测距过期；等待新广播";[self changed];}
}
- (void)locationManager:(CLLocationManager *)manager monitoringDidFailForRegion:(CLRegion *)region withError:(__unused NSError *)error {
    if(manager!=_location||![region isEqual:_beacon])return;
    _beaconInside=NO;_beaconSeen=0;_beaconStatus=@"区域监测失败；门禁不放行";[self changed];
}
- (void)locationManager:(CLLocationManager *)manager didFailWithError:(__unused NSError *)error {
    if(manager!=_location)return;
    _beaconInside=NO;_beaconSeen=0;_beaconStatus=@"定位暂不可用；门禁不放行";[self changed];
}
- (NSString *)gattDiagnosticText {
    NSDictionary *selected=nil;
    for(NSDictionary *d in _link.devices)if([d[@"identifier"] isEqualToString:_link.selectedIdentifier]){selected=d;break;}
    NSArray *services=selected[@"gattServices"];
    if(![services isKindOfClass:NSArray.class]||services.count==0)return @"GATT: 尚无所选设备的实际识别结果（广告 services 不是 GATT 清单）";
    NSMutableString *text=[NSMutableString stringWithFormat:@"GATT: %@ · %@\n仅列协议服务/特征 UUID 与属性；不含设备名、设备ID、广播内容或特征值。\n",[selected[@"gattReadOnlyProbe"]boolValue]?@"只读探测":@"认证连接发现",[selected[@"gattComplete"]boolValue]?@"完整回调":@"部分结果"];
    for(NSDictionary *service in services){
        NSString *uuid=service[@"uuid"];
        if(![uuid isKindOfClass:NSString.class]||uuid.length>40)continue;
        [text appendFormat:@"服务 %@\n",uuid];
        NSArray *chars=service[@"characteristics"];
        if(![chars isKindOfClass:NSArray.class])continue;
        for(NSDictionary *ch in chars){
            NSString *cu=ch[@"uuid"];NSNumber *p=ch[@"properties"];
            if(![cu isKindOfClass:NSString.class]||cu.length>40||![p isKindOfClass:NSNumber.class])continue;
            [text appendFormat:@"  %@ · 属性 0x%lx\n",cu,(unsigned long)p.unsignedIntegerValue];
            if(text.length>12000){[text appendString:@"清单已限长；不要由服务匹配推断车型兼容。\n"];return text;}
        }
    }
    [text appendString:@"GATT 匹配不证明钥匙、认证或车型兼容。\n"];return text;
}
- (NSString *)diagnosticText {
    return [[self statusDiagnosticText] stringByAppendingFormat:@"\n%@\n脱敏事件:\n%@",[self gattDiagnosticText],[_link.events componentsJoinedByString:@"\n"]];
}
- (NSString *)statusDiagnosticText {
    /* No keys, nonces, complete peer identifiers, names, location or raw BLE frames. */
    NSBundle *bundle = NSBundle.mainBundle;
    NSString *version = [bundle objectForInfoDictionaryKey:@"CFBundleShortVersionString"] ?: @"--";
    NSString *build = [bundle objectForInfoDictionaryKey:@"CFBundleVersion"] ?: @"--";
    return [NSString stringWithFormat:@"迪联管家 iOS %@ (%@)\niOS: %@\n目标: 宋 PLUS DM-i（未实车验证；无默认GATT）\n协议: strict Swift DK16/CRC/SHA256/AES-CMAC 与 Legacy/KA 手动会话串行；Legacy仅源码接入、待真机实车验证\n目标配置: %@\n连接: %@\n密钥已配置: %@\n认证: %@\nRSSI: %@\n阈值: %ld / %ld dBm（近1秒/远5秒/样本4秒过期）· 平滑 α=%.2f\n自动化: %@\niBeacon: %@\n说明: 单会话一条命令；counter写前持久消费；匹配ACK不代表车辆执行，物理状态未知。\n",version,build,UIDevice.currentDevice.systemVersion,_link.targetConfigurationStatus,_link.status,_link.hasKey?@"是":@"否",_link.authenticated?@"是":@"否",_link.RSSI?:@"无",(long)_nearRSSI,(long)_farRSSI,_rssiSmoothingAlpha,_automationStatus,_beaconStatus];
}

@end
