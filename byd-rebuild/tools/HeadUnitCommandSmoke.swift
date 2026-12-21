import Foundation

let vehicleId = "汉=VIN123"
let cases: [(String, String)] = [
    (AndroidHeadUnitCommand.driverVent, "主驾通风"),
    (AndroidHeadUnitCommand.driverHeat, "主驾加热"),
    (AndroidHeadUnitCommand.passengerVent, "副驾通风"),
    (AndroidHeadUnitCommand.passengerHeat, "副驾加热"),
    (AndroidHeadUnitCommand.seatClose, "关闭座椅"),
    (AndroidHeadUnitCommand.steeringWheelHeatOn, "方向盘加热开"),
    (AndroidHeadUnitCommand.steeringWheelHeatOff, "方向盘加热关")
]
for (command, expected) in cases {
    let data = try LocalHeadUnitTextCommand.command(vehicleId: vehicleId, command: command)
    let decoded = String(decoding: data, as: UTF8.self)
    precondition(decoded == vehicleId + "联动=" + expected)
}
print("BYD head-unit commands: PASS (7 exact command encodings)")
