import Foundation

/// Adapter over the existing OfficialCloudAuthorizer implementation from VehicleBridge.
/// It uses the stored BYD cloud session and sends one real cloud command per tap.
final class BYDCloudVehicleService: VehicleService, @unchecked Sendable {
    private let authorizer: OfficialCloudAuthorizer

    init(session: URLSession = .shared) {
        self.authorizer = OfficialCloudAuthorizer(
            transport: OfficialURLSessionTransport(session: session)
        )
    }

    func refreshSnapshot() async throws -> VehicleSnapshot {
        guard let summary = try await authorizer.storedSessionSummary(),
              let association = summary.association else {
            throw ServiceUnavailable.missingSession
        }
        let telemetry = try await authorizer.fetchVehicleStatus(
            authorizationID: summary.authorizationID,
            includeStatusNow: true
        )
        let pressure = TirePressure(
            frontLeft: Self.bar(telemetry.tyreLf),
            frontRight: Self.bar(telemetry.tyreRf),
            rearLeft: Self.bar(telemetry.tyreLb),
            rearRight: Self.bar(telemetry.tyreRb)
        )
        return VehicleSnapshot(
            name: summary.alias.isEmpty ? (summary.model.isEmpty ? "汉 DM-i" : summary.model) : summary.alias,
            maskedPlate: summary.plate,
            vin: association.vin,
            rangeKm: Int(telemetry.evEnduranceKm ?? 0),
            batteryPercent: Int(telemetry.elecPercent ?? 0),
            fuelPercent: Int(telemetry.oilPercent ?? 0),
            temperature: Int(telemetry.insideTempC ?? 22),
            status: telemetry.locked == true ? "已落锁" : "未落锁",
            doorsClosed: telemetry.doorOpen == 0,
            windowsClosed: telemetry.windowsOpen == 0,
            tirePressure: pressure
        )
    }

    func submit(_ command: VehicleCommand) async throws {
        if command.action == .seatVentilation || command.action == .seatHeating || command.action == .seatClose || command.action == .steeringWheelHeating || command.action == .steeringWheelHeatOff {
            let local: String
            switch command.action {
            case .seatVentilation:
                switch command.seat ?? .driver {
                case .driver: local = AndroidHeadUnitCommand.driverVent
                case .passenger: local = AndroidHeadUnitCommand.passengerVent
                case .rear: throw ServiceUnavailable.unsupported("rearSeatVentilation")
                }
            case .seatHeating:
                switch command.seat ?? .driver {
                case .driver: local = AndroidHeadUnitCommand.driverHeat
                case .passenger: local = AndroidHeadUnitCommand.passengerHeat
                case .rear: throw ServiceUnavailable.unsupported("rearSeatHeating")
                }
            case .seatClose:
                local = AndroidHeadUnitCommand.seatClose
            case .steeringWheelHeating:
                local = AndroidHeadUnitCommand.steeringWheelHeatOn
            case .steeringWheelHeatOff:
                local = AndroidHeadUnitCommand.steeringWheelHeatOff
            default:
                throw ServiceUnavailable.unsupported(command.action.rawValue)
            }
            try await BYDHeadUnitRelay.send(command: local)
            return
        }
        guard let summary = try await authorizer.storedSessionSummary(),
              let association = summary.association else {
            throw ServiceUnavailable.missingSession
        }
        guard let action = Self.map(command.action) else {
            throw ServiceUnavailable.unsupported(command.action.rawValue)
        }
        let result = try await authorizer.submitControl(
            action: action,
            temperature: command.temperature,
            authorizationID: summary.authorizationID,
            association: association
        )
        switch result.protocolState {
        case .failedByProtocol:
            throw ServiceUnavailable.commandFailed(action.rawValue)
        case .deliveryUnknown, .pollingInterrupted, .cancelled:
            throw ServiceUnavailable.commandUncertain(action.rawValue)
        case .acceptedWithoutReceipt, .confirmedByProtocol, .pollingExhausted:
            return
        }
    }

    private static func map(_ action: VehicleAction) -> OfficialCloudAction? {
        switch action {
        case .lockDoors: return .lock
        case .unlockDoors: return .unlock
        case .openTrunk: return .trunkOpen
        case .closeTrunk: return .trunkClose
        case .flashLights: return .flash
        case .honk: return .flash
        case .startClimate, .setClimateTemperature: return .acOn
        case .stopClimate: return .acOff
        case .windowsOpen: return .airVent
        case .windowsClose: return .windows
        case .refreshVehicleStatus, .refreshTirePressure: return nil
        case .seatVentilation, .seatHeating, .seatClose, .steeringWheelHeating, .steeringWheelHeatOff: return nil
        }
    }

    private static func bar(_ value: Double?) -> Double {
        guard let value, value > 0 else { return 0 }
        return value > 10 ? value / 100 : value
    }
}
