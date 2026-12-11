from pathlib import Path
root=Path(r'D:\RJ\AI\AIII\vehicle-bridge\ios\VehicleBridge\Key')
def change(name, pairs):
    p=root/name
    text=p.read_text(encoding='utf-8')
    for old,new in pairs:
        assert text.count(old)==1, (name,old[:100],text.count(old))
        text=text.replace(old,new,1)
    p.write_text(text,encoding='utf-8',newline='\n')
change('SKBLEManager.h', [
('@property(nonatomic,readonly,nullable) NSNumber *RSSI;', '@property(nonatomic,readonly,nullable) NSNumber *RSSI;\n@property(nonatomic,readonly,nullable) NSNumber *signalRSSI;')])
change('SKBLEManager.m', [
('''        // No restoration identifier: powering on / relaunch never connects or commands.
        self->_central = [[CBCentralManager alloc] initWithDelegate:self
            queue:dispatch_get_main_queue()
            options:@{CBCentralManagerOptionShowPowerAlertKey:@NO}];''', '''        // The central is created only by an explicit scan. Opening the app does
        // not request Bluetooth access. No restoration or automatic connection.'''),
('''- (void)changed {
    self.busy = self.scanning || _rssiPending || (_phase != SKIdle && _phase != SKReady);''', '''- (BOOL)scanRequested { return _scanRequested; }
- (BOOL)hasOutstandingOperations { return self.scanning || _scanRequested || _peer != nil || _retiring.count != 0 || _phase != SKIdle; }
- (BOOL)bindingMatchesSelection { return self.hasKey && self.selectedIdentifier && [_boundIdentifier isEqualToString:self.selectedIdentifier]; }
- (NSNumber *)signalRSSI { return self.RSSI; }

- (void)changed {
    self.busy = self.scanning || _scanRequested || _rssiPending || _retiring.count != 0 || (_phase != SKIdle && _phase != SKReady);'''),
('''        if (![self foreground] || self->_central.state != CBManagerStatePoweredOn) {
            self.status = @"扫描需要应用在前台且蓝牙已开启";
            [self note:@"SCAN_UNAVAILABLE"]; return;
        }
        if (self->_peer || self->_retiring.count || self->_phase != SKIdle) {''', '''        if (UIApplication.sharedApplication.applicationState != UIApplicationStateActive) {
            self.status = @"请回到前台后点击扫描";
            [self note:@"SCAN_UNAVAILABLE"]; return;
        }
        if (self->_peer || self->_retiring.count || self->_phase != SKIdle) {'''),
('''        [self stopScanInternal];
        [self->_seen removeAllObjects]; [self->_records removeAllObjects]; [self->_order removeAllObjects];''', '''        if (!self->_central) {
            self->_scanRequested = YES;
            self.status = @"等待系统蓝牙权限和可用状态；就绪后扫描 15 秒";
            self->_central = [[CBCentralManager alloc] initWithDelegate:self queue:dispatch_get_main_queue()
                options:@{CBCentralManagerOptionShowPowerAlertKey:@NO}];
            __weak typeof(self) weakSelf = self;
            self->_scanTimer = [NSTimer scheduledTimerWithTimeInterval:20 repeats:NO block:^(__unused NSTimer *timer) { [weakSelf stopScan]; }];
            [self note:@"SCAN_PREPARING"]; return;
        }
        if (self->_central.state != CBManagerStatePoweredOn) {
            self.status = @"蓝牙尚未就绪；请开启蓝牙与权限后重新点击扫描";
            [self note:@"SCAN_UNAVAILABLE"]; return;
        }
        [self stopScanInternal];
        [self->_seen removeAllObjects]; [self->_records removeAllObjects]; [self->_order removeAllObjects];'''),
('[NSTimer timerWithTimeInterval:30 repeats:NO block:', '[NSTimer timerWithTimeInterval:15 repeats:NO block:'),
('''    if (self.scanning) [_central stopScan];
    self.scanning = NO;''', '''    if (self.scanning && _central.state == CBManagerStatePoweredOn) [_central stopScan];
    _scanRequested = NO;
    self.scanning = NO;'''),
('BOOL wasScanning = self.scanning;', 'BOOL wasScanning = self.scanning || self->_scanRequested;'),
('''        [_central cancelPeripheralConnection:old];''', '''        if (_central.state == CBManagerStatePoweredOn) [_central cancelPeripheralConnection:old];'''),
('''    if (central.state == CBManagerStatePoweredOn) {
        if (_phase == SKIdle && !self.scanning) self.status = @"蓝牙可用；等待显式扫描或连接，车辆状态未知";
        [self note:@"BLUETOOTH_POWERED_ON"]; // Intentionally no connect() here.
        return;
    }
    [self stopScanInternal];
    [self endLink:central.state == CBManagerStateUnauthorized ? @"蓝牙权限未授权；车辆状态未知"
                                                              : @"蓝牙不可用；认证已撤销，车辆状态未知"
             code:@"BLUETOOTH_UNAVAILABLE" cancel:NO];
    for (CBPeripheral *old in _retiring.allValues) old.delegate = nil;
    [_retiring removeAllObjects];
    [self setPhase:SKIdle timeout:0];''', '''    if (central.state == CBManagerStatePoweredOn) {
        for (CBPeripheral *old in _retiring.allValues) [central cancelPeripheralConnection:old];
        if (_scanRequested && UIApplication.sharedApplication.applicationState == UIApplicationStateActive) {
            [self startScan]; return; // Only completes a still-pending explicit scan request.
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
    }'''),
('''        [central cancelPeripheralConnection:peripheral]; return;''', '''        if (central.state == CBManagerStatePoweredOn) [central cancelPeripheralConnection:peripheral];
        return;'''),
('_order.count >= 256', '_order.count >= 80')])
# Namespaced persisted thresholds; session and automation flags remain transient.
p=root/'SKCoordinator.m'
t=p.read_text(encoding='utf-8')
for a,b in [('@"SongKey16.CarBeacon"','@"VehicleBridge.CarBeacon"'),('c.title=@"宋钥匙 · 本地蓝牙结果"','c.title=@"Vehicle Bridge · 蓝牙结果"'),('SongKey16 0.2.0 TEST\\niOS:','Vehicle Bridge 1.0 TEST\\niOS:'),('@"nearRSSI"','@"vehiclebridge.key.nearRSSI"'),('@"farRSSI"','@"vehiclebridge.key.farRSSI"')]:
    assert a in t
    t=t.replace(a,b)
p.write_text(t,encoding='utf-8',newline='\n')
print('REFERENCE_INTEGRATION_PATCH_PASS')
