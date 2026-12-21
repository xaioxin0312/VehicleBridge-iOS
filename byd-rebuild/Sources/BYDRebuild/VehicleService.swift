import Foundation
import Combine

struct VehicleSnapshot {
    var name: String = "汉 DM-i"
    var maskedPlate: String = "车辆信息待绑定"
    var vin: String = ""
    var rangeKm: Int = 892
    var batteryPercent: Int = 88
    var fuelPercent: Int = 46
    var temperature: Int = 22
    var status: String = "已落锁"
    var doorsClosed = true
    var windowsClosed = true
    var tirePressure = TirePressure()
}

struct TirePressure {
    var frontLeft = 2.50
    var frontRight = 2.50
    var rearLeft = 2.40
    var rearRight = 2.40
}

enum SeatPosition: String, Codable {
    case driver
    case passenger
    case rear
}

enum VehicleAction: String, Codable {
    case lockDoors
    case unlockDoors
    case openTrunk
    case closeTrunk
    case flashLights
    case honk
    case startClimate
    case stopClimate
    case setClimateTemperature
    case windowsOpen
    case windowsClose
    case seatVentilation
    case seatHeating
    case steeringWheelHeating
    case refreshVehicleStatus
    case refreshTirePressure
}

struct VehicleCommand: Codable {
    let action: VehicleAction
    let vin: String
    let temperature: Int?
    let seat: SeatPosition?

    init(action: VehicleAction, vin: String = "", temperature: Int? = nil, seat: SeatPosition? = nil) {
        self.action = action
        self.vin = vin
        self.temperature = temperature
        self.seat = seat
    }
}

protocol VehicleService {
    func refreshSnapshot() async throws -> VehicleSnapshot
    func submit(_ command: VehicleCommand) async throws
}

/// UI-only adapter. Replace this with a real BYD session adapter when the
/// account/session protocol and vehicle command endpoints are available.
/// It deliberately sends no HTTP, BLE, or vehicle-control traffic.
struct DemoVehicleService: VehicleService {
    func refreshSnapshot() async throws -> VehicleSnapshot { VehicleSnapshot() }
    func submit(_ command: VehicleCommand) async throws {
        throw ServiceUnavailable.demoMode
    }
}

enum ServiceUnavailable: LocalizedError {
    case demoMode
    case missingSession
    var errorDescription: String? {
        switch self {
        case .demoMode:
            return "演示模式未连接车辆服务；未发送任何车辆指令。"
        case .missingSession:
            return "尚未配置 BYD 账号会话、车辆 VIN 或控车服务。"
        }
    }
}

@MainActor
final class VehicleViewModel: ObservableObject {
    @Published var vehicle = VehicleSnapshot()
    @Published var message: String?
    @Published var lastCommand: VehicleCommand?
    private let service: VehicleService

    init(service: VehicleService) { self.service = service }

    func refresh() {
        Task {
            do { vehicle = try await service.refreshSnapshot() }
            catch { message = error.localizedDescription }
        }
    }

    func perform(_ action: VehicleAction, temperature: Int? = nil, seat: SeatPosition? = nil) {
        let command = VehicleCommand(action: action, vin: vehicle.vin, temperature: temperature, seat: seat)
        lastCommand = command
        Task {
            do {
                try await service.submit(command)
                message = "操作已提交；车辆执行状态需等待车端回执。"
            } catch { message = error.localizedDescription }
        }
    }
}
