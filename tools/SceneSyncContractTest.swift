import Foundation

@main
struct SceneSyncContractTest {
    static func main() throws {
        var checks = 0
        func pass(_ label: String) { checks += 1; print("PASS \(label)") }
        func expect(_ condition: Bool, _ label: String) {
            if !condition { fatalError("\(label): check failed") }
        }

        let condition = AndroidSceneCondition(taskType: 11, compareType: 0, expect: 120)
        var scene = AndroidScene(name: "回家", group: "常用", state: 1, delayTime: 10,
                                 runDelayTime: 0, runTask: "空调 24", runNotTask: "空调关",
                                 conditions: [condition])
        scene.conditions.append(AndroidSceneCondition(taskType: 18, compareType: 4, expect: 0))
        let json = try scene.androidJSON()
        let objects = try JSONSerialization.jsonObject(with: json) as? [[String: Any]]
        expect(objects?.first?["name"] as? String == "回家", "Android scene name")
        expect(objects?.first?["state"] as? Int == 1, "Android scene state")
        expect((objects?.first?["conditions"] as? [[String: Any]])?.count == 2, "condition count")
        pass("Android scene JSON shape")

        let encrypted = try AndroidSceneSync.encrypted([scene])
        expect(!encrypted.isEmpty && encrypted.count % 4 == 0, "base64 scene payload")
        let plain = BydAES.ecbDecrypt(data: Data(base64Encoded: encrypted)!, key: Array(AndroidSceneSync.key))
        expect(plain != nil, "AES ECB decrypts")
        let decoded = try JSONSerialization.jsonObject(with: plain!) as? [[String: Any]]
        expect(decoded?.first?["name"] as? String == "回家", "roundtrip scene")
        pass("AES-ECB scene roundtrip")

        let command = try AndroidSceneSync.command(vehicleId: "宋PLUS DM-i=LGXC74C46P0018711", scenes: [scene])
        expect(command.hasPrefix("宋PLUS DM-i=LGXC74C46P0018711同步="), "Android sync prefix")
        expect(command.hasPrefix("宋PLUS DM-i=LGXC74C46P0018711同步=") && command.utf8.count > 20, "sync command")
        pass("Android sync command")

        expect(AndroidSceneTaskType.carSpeed.rawValue == 11, "taskType ordinal")
        expect(AndroidSceneCompare.notEqual.rawValue == 5, "compare ordinal")
        expect(AndroidSceneTaskType(rawValue: 78)?.rawValue == 78, "tyre RR ordinal")
        pass("Android enum ordinals")

        print("SCENE_SYNC_CONTRACT_PASS checks=\(checks)")
    }
}
