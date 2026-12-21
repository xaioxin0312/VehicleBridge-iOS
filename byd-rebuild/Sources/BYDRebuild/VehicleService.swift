import Foundation
import Combine

struct VehicleSnapshot {
    var name: String = "我的车辆"
    var maskedPlate: String = "车辆信息待绑定"
    var rangeKm: Int = 0
    var batteryPercent: Int = 0
    var status: String = "离线 / 未接入"
}

enum VehicleAction: String {
    case unlock, lock, climate, findVehicle, ventilate, windows
}

struct VehicleCommand {
    let action: VehicleAction
    let temperature: Int?
}

protocol VehicleService {
    func refreshSnapshot() async throws -> VehicleSnapshot
    func submit(_ command: VehicleCommand) async throws
}

/// UI-only adapter. Replace with an independently implemented and verified service.
/// It deliberately sends no HTTP, BLE, or vehicle-control traffic.
struct DemoVehicleService: VehicleService {
    func refreshSnapshot() async throws -> VehicleSnapshot { VehicleSnapshot() }
    func submit(_ command: VehicleCommand) async throws {
        throw ServiceUnavailable.demoMode
    }
}

enum ServiceUnavailable: LocalizedError {
    case demoMode
    var errorDescription: String? {
        switch self {
        case .demoMode: return "演示模式未连接车辆服务；未发送任何车辆指令。"
        }
    }
}

@MainActor
final class VehicleViewModel: ObservableObject {
    @Published var vehicle = VehicleSnapshot()
    @Published var message: String?
    private let service: VehicleService

    init(service: VehicleService) { self.service = service }

    func refresh() {
        Task {
            do { vehicle = try await service.refreshSnapshot() }
            catch { message = error.localizedDescription }
        }
    }

    func perform(_ action: VehicleAction, temperature: Int? = nil) {
        Task {
            do {
                try await service.submit(VehicleCommand(action: action, temperature: temperature))
                message = "操作已提交；车辆执行状态需等待车端回执。"
            } catch { message = error.localizedDescription }
        }
    }
}
