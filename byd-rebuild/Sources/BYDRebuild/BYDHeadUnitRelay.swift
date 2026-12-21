import Foundation

@MainActor
enum BYDHeadUnitRelay {
    static let vehicleIDKey = "bydrebuild.headunit.vehicleId"
    static let hostKey = "bydrebuild.headunit.host"

    static func send(command: String, vehicleId: String? = nil, host: String? = nil) async throws {
        let defaults = UserDefaults.standard
        let id = vehicleId ?? defaults.string(forKey: vehicleIDKey) ?? ""
        let address = host ?? defaults.string(forKey: hostKey) ?? ""
        let configuration = try LocalHeadUnitLink.Configuration(vehicleId: id, headUnitHost: address)
        let link = LocalHeadUnitLink(configuration: configuration)
        defer { link.stop() }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var finished = false
            link.onStatus = { status in
                guard !finished else { return }
                if status.udpListening {
                    finished = true
                    continuation.resume()
                } else if !status.running {
                    finished = true
                    continuation.resume(throwing: BYDHeadUnitError.transport(status.code))
                }
            }
            link.start()
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !finished else { return }
                finished = true
                continuation.resume(throwing: BYDHeadUnitError.timeout)
            }
        }

        try await withCheckedThrowingContinuation { (continuation: CheckedContinuation<Void, Error>) in
            var finished = false
            link.onCommandSubmitted = { submitted in
                guard !finished, submitted == command else { return }
                finished = true
                continuation.resume()
            }
            link.onStatus = { status in
                guard !finished else { return }
                if status.code == "LOCAL_COMMAND_SEND_FAILED" || status.code == "LOCAL_COMMAND_INVALID" || status.code == "LOCAL_COMMAND_SUBMITTED_UNCONFIRMED" {
                    finished = true
                    if status.code == "LOCAL_COMMAND_SUBMITTED_UNCONFIRMED" { continuation.resume() }
                    else { continuation.resume(throwing: BYDHeadUnitError.transport(status.code)) }
                }
            }
            link.sendCommand(command)
            Task { @MainActor in
                try? await Task.sleep(nanoseconds: 8_000_000_000)
                guard !finished else { return }
                finished = true
                continuation.resume(throwing: BYDHeadUnitError.timeout)
            }
        }
    }
}

enum BYDHeadUnitError: LocalizedError {
    case timeout
    case transport(String)
    var errorDescription: String? {
        switch self {
        case .timeout: return "车机局域网没有及时响应；请确认手机和车机网络及 IP 配置。"
        case .transport(let code): return "车机局域网命令状态：\(code)。"
        }
    }
}
