@main
struct LocalHeadUnitCommandContractTest {
    @MainActor
    static func main() throws {
        var checks = 0
        func pass(_ label: String) { checks += 1; print("PASS \(label)") }
        func expect(_ value: Bool, _ label: String) {
            if !value { fatalError("\(label): check failed") }
        }

        let query = try LocalHeadUnitTextCommand.query(vehicleId: "宋PLUS DM-i=LGXC74C46P0018711")
        expect(String(data: query, encoding: .utf8) == "宋PLUS DM-i=LGXC74C46P0018711联动=车辆状态",
               "exact Android query bytes")
        pass("exact Android query bytes")

        let command = try LocalHeadUnitTextCommand.command(
            vehicleId: "宋PLUS DM-i=LGXC74C46P0018711", command: " 温度:24▶风量:4▶制冷开 ")
        expect(String(data: command, encoding: .utf8) ==
               "宋PLUS DM-i=LGXC74C46P0018711联动=温度:24▶风量:4▶制冷开",
               "exact Android command bytes and trimming")
        pass("exact Android command bytes and trimming")

        for invalid in ["", "  ", "温度:24\r\n", "温度:24\n风量:4"] {
            do {
                _ = try LocalHeadUnitTextCommand.command(vehicleId: "CAR", command: invalid)
                fatalError("invalid command admitted")
            } catch {
                checks += 1
            }
        }
        pass("empty and multiline commands rejected")

        do {
            _ = try LocalHeadUnitTextCommand.command(vehicleId: "CAR", command: String(repeating: "风", count: 20_001))
            fatalError("oversized command admitted")
        } catch {
            checks += 1
        }
        pass("60000-byte wire limit enforced")

        do {
            _ = try LocalHeadUnitTextCommand.query(vehicleId: "CAR/BAD")
            fatalError("invalid vehicle identity admitted")
        } catch {
            checks += 1
        }
        pass("invalid vehicle identity rejected")

        expect(AndroidHeadUnitCommand.acSummary(temperature: 24.0, wind: 4, mode: 0) ==
               "温度:24▶风量:4▶制冷开", "Android AC summary integer temperature")
        pass("Android AC summary integer temperature")
        expect(AndroidHeadUnitCommand.acSummary(temperature: 24.5, wind: 99, mode: 1) ==
               "温度:24.5▶风量:7▶制冷关", "Android AC summary half-degree and wind clamp")
        pass("Android AC summary half-degree and wind clamp")
        expect(AndroidHeadUnitCommand.acSummary(temperature: 30, wind: 0, mode: 2) ==
               "温度:30▶风量:1▶通风", "Android AC summary ventilation mode")
        pass("Android AC summary ventilation mode")
        expect(AndroidHeadUnitCommand.window("左前", "开") == "左前开" &&
               AndroidHeadUnitCommand.window("右后", "半开") == "右后半开" &&
               AndroidHeadUnitCommand.window("左后", "关") == "左后关",
               "Android per-window commands")
        pass("Android per-window commands")
        expect(AndroidHeadUnitCommand.volume(30) == "音量 30" &&
               AndroidHeadUnitCommand.volume(99) == "音量 30" &&
               AndroidHeadUnitCommand.volume(-1) == "音量 0",
               "Android volume command bounds")
        pass("Android volume command bounds")
        expect(AndroidHeadUnitCommand.mediaToggle == "暂停播放" &&
               AndroidHeadUnitCommand.driverVent == "主驾通风" &&
               AndroidHeadUnitCommand.windowsOpenAll == "一键开窗",
               "Android media, seat and window-all labels")
        pass("Android media, seat and window-all labels")
        let label = try LocalHeadUnitTextCommand.command(vehicleId: "CAR",
            command: AndroidHeadUnitCommand.acSummary(temperature: 24.0, wind: 4, mode: 0))
        expect(String(data: label, encoding: .utf8) == "CAR联动=温度:24▶风量:4▶制冷开",
               "composed wire command")
        pass("composed wire command")

        print("LOCAL_HEADUNIT_COMMAND_CONTRACT_PASS checks=\(checks)")
    }
}
