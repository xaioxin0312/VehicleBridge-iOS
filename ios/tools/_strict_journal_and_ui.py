from pathlib import Path
R=Path(__file__).resolve().parents[1]
def patch(path,pairs):
    p=R/path;t=p.read_text(encoding='utf-8')
    for a,b in pairs:
        assert a in t,(str(path),a[:100]);t=t.replace(a,b)
    p.write_text(t,encoding='utf-8',newline='\n')
patch(Path('VehicleBridge/VehicleCommandJournal.swift'), [
    ('receivedUptime <= reservation.deadline','receivedUptime < reservation.deadline'),
    ('UInt32(operation.counter) < record.nextCounter,','UInt32(operation.counter) + 1 == record.nextCounter,'),
    ('本机明确 counter 已记录；协议发送仍需独立验证，重导入不重置计数。','本机明确 counter 已记录；每条指令先持久消费，重导入不重置计数。')])
patch(Path('VehicleBridge/Key/SKBLEManager.m'), [
    ('NSProcessInfo.processInfo.systemUptime <= _commandDeadline','NSProcessInfo.processInfo.systemUptime < _commandDeadline'),
    ('received <= _commandDeadline','received < _commandDeadline'),
    ('&& [[NSUUID alloc] initWithUUIDString:operationID] && [sessionID isEqualToString:self->_sessionIdentifier];','&& [operationID isKindOfClass:NSString.class] && [[NSUUID alloc] initWithUUIDString:operationID]\n            && [sessionID isKindOfClass:NSString.class] && [sessionID isEqualToString:self->_sessionIdentifier];')])
patch(Path('VehicleBridge/VehicleKeyModel.swift'), [
    ('private let journal = VehicleCommandJournal()','private let journal = VehicleCommandJournal()\n    private var liveReservation: VehicleCommandJournal.Reservation?'),
    ('        self.diagnostics = diagnostics\n        coordinator.onChange', '''        self.diagnostics = diagnostics
        coordinator.link.codec = VehicleVerifiedCodec()
        coordinator.link.reserveCommand = { [weak self] sessionText, command in
            guard let self, Thread.isMainThread, !self.temporarilyPaused,
                  !self.blockedByDiagnostics, UIApplication.shared.applicationState == .active,
                  let sessionID = UUID(uuidString: sessionText) else { return nil }
            do {
                let reservation = try self.journal.reserve(sessionID: sessionID, command: command,
                                                           uptime: ProcessInfo.processInfo.systemUptime)
                self.liveReservation = reservation
                self.objectWillChange.send()
                return ["counter": NSNumber(value: reservation.counter),
                        "deadline": NSNumber(value: reservation.deadline),
                        "operationID": reservation.operationID.uuidString,
                        "sessionID": reservation.sessionID.uuidString]
            } catch {
                self.message = error.localizedDescription
                self.refresh()
                return nil
            }
        }
        coordinator.link.recordProtocolACK = { [weak self] operationText, sessionText, command, counter, uptime in
            guard let self, Thread.isMainThread, !self.temporarilyPaused,
                  !self.blockedByDiagnostics, UIApplication.shared.applicationState == .active,
                  let reservation = self.liveReservation,
                  reservation.operationID == UUID(uuidString: operationText),
                  reservation.sessionID == UUID(uuidString: sessionText),
                  reservation.command == command, reservation.counter == counter else { return false }
            do {
                try self.journal.recordProtocolACK(reservation, receivedUptime: uptime)
                self.objectWillChange.send()
                return true
            } catch {
                self.message = error.localizedDescription
                self.refresh()
                return false
            }
        }
        coordinator.onChange'''),
    ('message = "钥匙已与当前所选设备一同保存；目标协议未验证，认证与控制发送保持关闭。"','message = "钥匙已与当前所选设备一同保存；请配置明确目标规则并显式连接，实车兼容性待验证。"'),
    ('        coordinator.link.connect()','        liveReservation = nil // Persistent pending/recovery metadata is never cleared here.\n        coordinator.link.connect()'),
    ('        coordinator.manualControl(command.rawValue)', '        let commandPeer = selectedIdentifier\n        coordinator.manualControl(command.rawValue)'),
    ('guard let self else { return }\n                self.lastResult', 'guard let self, self.selectedIdentifier == commandPeer else { return }\n                self.lastResult'),
    ('message = "阈值预览与本连接的协议 ACK 记录已清除；实际锁态仍未知。"','message = "阈值预览已关闭；持久事务记录保留，实际锁态仍未知。"'),
    ('message = "仅匹配此 UUID、major、minor 的真实广播。更改条件会关闭预览并清除协议 ACK 记录。"','message = "仅匹配此 UUID、major、minor 的真实广播。更改条件会关闭预览，持久事务记录保留。"')])
p=R/'VehicleBridge/Key/SKCoordinator.m';t=p.read_text(encoding='utf-8')
t=t.replace('_nearRSSI=-60; _farRSSI=-80;', '_nearRSSI=-70; _farRSSI=-82;')
t=t.replace('信号满足靠近 2 秒门槛', '信号满足靠近 1 秒门槛').replace('信号满足远离 4 秒门槛','信号满足远离 5 秒门槛')
start=t.index('- (void)manualControl:');end=t.index('\n- (void)receivedRSSI:',start)
t=t[:start]+'''- (void)manualControl:(uint8_t)command completion:(void (^)(BOOL,NSString *))completion {
    // Transport validates its own fresh session and durable transaction. It closes
    // the connection after one command, so a later auth flag must not erase an ACK.
    __weak typeof(self) w=self;
    [_link sendControl:command completion:^(BOOL ok,NSString *message){
        SKCoordinator *s=w;if(s)[s changed];
        if(completion)completion(ok,message);
    }];
}
''' +t[end:]
start=t.index('- (NSString *)statusDiagnosticText {');end=t.index('\n@end',start)
t=t[:start]+'''- (NSString *)statusDiagnosticText {
    /* No keys, nonces, complete peer identifiers, names, location or raw BLE frames. */
    return [NSString stringWithFormat:@"Vehicle Bridge 0.2.0 (2) TEST\\niOS: %@\\n目标: 宋 PLUS DM-i（未实车验证；无默认GATT）\\n协议: strict Swift DK16/CRC/SHA256/AES-CMAC；手动会话串行，Legacy未实现\\n目标配置: %@\\n连接: %@\\n密钥已配置: %@\\n认证: %@\\nRSSI: %@\\n阈值: %ld / %ld dBm（近1秒/远5秒/样本4秒过期）\\n自动化: %@\\niBeacon: %@\\n说明: 单会话一条命令；counter写前持久消费；匹配ACK不代表车辆执行，物理状态未知。\\n",UIDevice.currentDevice.systemVersion,_link.targetConfigurationStatus,_link.status,_link.hasKey?@"是":@"否",_link.authenticated?@"是":@"否",_link.RSSI?:@"无",(long)_nearRSSI,(long)_farRSSI,_automationStatus,_beaconStatus];
}
''' +t[end:]
p.write_text(t,encoding='utf-8',newline='\n')
patch(Path('VehicleBridge/Key/Core/SKPreviewPolicy.h'), [
    ('now - s->nearSince >= 2.0','now - s->nearSince >= 1.0'),
    ('now - s->farSince >= 4.0','now - s->farSince >= 5.0')])
patch(Path('VehicleBridge/VehicleKeyViews.swift'), [
    ('关闭预览并清除协议记录','关闭阈值预览'),
    ('本版本提供只读发现、绑定与阈值预览。目标协议与生命周期仍待核验，认证和控制发送关闭；Legacy/KA 未实现。','本版本提供明确目标绑定的 DK 单次手动会话与只读发现，自动化仅阈值预览。实车兼容性待验证，Legacy/KA 未实现。'),
    ('配置仅保留本次运行；导入配置不打开认证或控制通道，也不重置已记录 counter 或未知结果。','配置仅保留本次运行；规则需与支持的严格字节格式精确匹配，认证和控制均由您显式发起。导入不重置 counter 或未知结果。'),
    ('每次连接使用新随机数并重新认证；不自动重连。','每次连接使用新随机数并重新认证；会话空闲最多 60 秒，每会话只接受一条手动指令，随后断开。'),
    ('发送已锁定：参考 codec 仅作离线比较；已验证 Swift 核心与计数/回包生命周期尚未接通。','尚未就绪：请补齐明确目标规则、绑定钥匙与计数记录；参考 C codec 仅作离线比较。'),
    ('4 · 显式认证（当前锁定）','4 · 显式认证'),
    ('Text(model.manualACKsConfirmed ? "本连接已收到双向协议 ACK；物理状态仍独立核对" : "尚无双向协议 ACK；ACK 从不作为物理锁态或自动化放行条件")\n                        .font(.footnote).foregroundStyle(model.manualACKsConfirmed ? Color.green : Color.secondary)','Text("每条指令先持久消费 counter，再写入；匹配协议 ACK 仍需现场核对，不作为自动化放行条件。")\n                        .font(.footnote).foregroundStyle(.secondary)'),
    ('5 · 手动控制（当前锁定）','5 · 单次手动控制'),
    ('单次指令串行发送；确认来自匹配的协议回包。超时、断连或负回包均不自动重发。此处不显示推断门锁状态，车辆执行结果请现场确认。','单会话仅一条指令，严格小于 8 秒内的匹配正回包记录为协议 ACK。超时、断连或负回包保留未知结果，不自动重发。下一次需先核对现场并新鲜认证。'),
    ('@State private var near = -60.0','@State private var near = -70.0'),
    ('@State private var far = -80.0','@State private var far = -82.0'),
    ('稳定靠近 2 秒与远离 4 秒','稳定靠近 1 秒与远离 5 秒'),
    ('更改配置会关闭预览并清除本连接协议 ACK 记录。','更改配置会关闭预览；持久事务记录保留。'),
    ('value: "1.0 · 测试集成"','value: "0.2.0 (2) · 测试集成"'),
    ('dkey 协议参考源码已隔离；认证与控制发送锁定，自动化仅阈值预览。Legacy/KA 未实现。Xcode、签名安装、真机 BLE 和实车兼容性待验证。','严格 Swift DK 核心接入单次手动会话，参考 C codec 保留作离线比较；自动化仅阈值预览。Legacy/KA 未实现。Xcode、签名安装、真机 BLE 和实车兼容性待验证。')])
patch(Path('VehicleBridge/Info.plist'), [('<key>CFBundleShortVersionString</key><string>1.0</string>','<key>CFBundleShortVersionString</key><string>0.2.0</string>'), ('<key>CFBundleVersion</key><string>1</string>','<key>CFBundleVersion</key><string>2</string>')])
p=R/'VehicleBridge.xcodeproj/project.pbxproj';t=p.read_text(encoding='utf-8')
assert 'VehicleVerifiedCodec.swift' not in t
t=t.replace('/* End PBXBuildFile section */','\t\tA1000000000000000000000E /* VehicleVerifiedCodec.swift in Sources */ = {isa = PBXBuildFile; fileRef = A2000000000000000000000E; };\n/* End PBXBuildFile section */')
t=t.replace('/* End PBXFileReference section */','\t\tA2000000000000000000000E /* VehicleVerifiedCodec.swift */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.swift; path = VehicleVerifiedCodec.swift; sourceTree = "<group>"; };\n\t\tA2000000000000000000001D /* SKVerifiedCodec.h */ = {isa = PBXFileReference; lastKnownFileType = sourcecode.c.h; path = SKVerifiedCodec.h; sourceTree = "<group>"; };\n/* End PBXFileReference section */')
t=t.replace('A2000000000000000000000D, A2000000000000000000001C,','A2000000000000000000000D, A2000000000000000000000E, A2000000000000000000001C,')
t=t.replace('A20000000000000000000013, A2000000000000000000001A,','A20000000000000000000013, A2000000000000000000001D, A2000000000000000000001A,')
t=t.replace('A1000000000000000000000C, A10000000000000000000010,','A1000000000000000000000C, A1000000000000000000000E, A10000000000000000000010,')
t=t.replace('CURRENT_PROJECT_VERSION = 1;', 'CURRENT_PROJECT_VERSION = 2; MARKETING_VERSION = 0.2.0;')
p.write_text(t,encoding='utf-8',newline='\n')
print('STRICT_MANUAL_JOURNAL_MODEL_UI_PASS sources=15 version=0.2.0(2) preview=-70/-82/1s/5s ACK<8s')
