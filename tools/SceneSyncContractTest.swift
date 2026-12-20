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
                                 runDelayTime: 1234, runTask: "空调 24", runNotTask: "空调关",
                                 conditions: [condition])
        scene.conditions.append(AndroidSceneCondition(taskType: 18, compareType: 4, expect: 0))
        scene.conditions.append(AndroidSceneCondition(taskType: AndroidSceneTaskType.position.rawValue,
                                                      compareType: AndroidSceneCompare.equal.rawValue,
                                                      expect: 0, latitude: 37.7749, longitude: -122.4194))
        scene.conditions.append(AndroidSceneCondition(taskType: AndroidSceneTaskType.position.rawValue,
                                                      compareType: AndroidSceneCompare.equal.rawValue,
                                                      expect: 0, latitude: 91, longitude: 181))
        let json = try scene.androidJSON()
        let objects = try JSONSerialization.jsonObject(with: json) as? [[String: Any]]
        expect(objects?.first?["name"] as? String == "回家", "Android scene name")
        expect(objects?.first?["state"] as? Int == 1, "Android scene state")
        let conditions = objects?.first?["conditions"] as? [[String: Any]] ?? []
        expect(conditions.count == 4, "condition count")
        expect(conditions[2]["lat"] as? Double == 37.7749
               && conditions[2]["lng"] as? Double == -122.4194, "position coordinates encoded")
        expect(conditions[3]["lat"] == nil && conditions[3]["lng"] == nil, "out-of-range coordinates omitted")
        expect((objects?.first?["runDelayTime"] as? NSNumber)?.int64Value == 1234,
               "raw runDelayTime Int64 preserved in JSON")
        pass("Android scene JSON shape, coordinates and raw delay")

        let encrypted = try AndroidSceneSync.encrypted([scene])
        expect(!encrypted.isEmpty && encrypted.count % 4 == 0, "base64 scene payload")
        let plain = BydAES.ecbDecrypt(data: Data(base64Encoded: encrypted)!, key: Array(AndroidSceneSync.key))
        expect(plain != nil, "AES ECB decrypts")
        let decoded = try JSONSerialization.jsonObject(with: plain!) as? [[String: Any]]
        expect(decoded?.first?["name"] as? String == "回家", "roundtrip scene")
        expect((decoded?.first?["runDelayTime"] as? NSNumber)?.int64Value == 1234,
               "raw runDelayTime survives encrypted sync roundtrip")
        let roundtripConditions = decoded?.first?["conditions"] as? [[String: Any]] ?? []
        expect(roundtripConditions.count == 4
               && roundtripConditions[2]["lat"] as? Double == 37.7749
               && roundtripConditions[2]["lng"] as? Double == -122.4194,
               "position coordinates survive encrypted sync roundtrip")
        pass("AES-ECB scene and coordinate roundtrip")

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
