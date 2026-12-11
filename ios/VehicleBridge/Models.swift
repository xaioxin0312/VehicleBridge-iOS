import Foundation

public enum JSONValue: Codable, Equatable, Sendable {
    case string(String)
    case integer(Int64)
    case number(Double)
    case bool(Bool)
    case object([String: JSONValue])
    case array([JSONValue])
    case null

    public init(from decoder: Decoder) throws {
        let c = try decoder.singleValueContainer()
        if c.decodeNil() { self = .null; return }
        if let b = try? c.decode(Bool.self) { self = .bool(b); return }
        // Preserve a v1 long sequence without a lossy round-trip through Double.
        if let n = try? c.decode(Int64.self) { self = .integer(n); return }
        if let n = try? c.decode(Double.self), n.isFinite { self = .number(n); return }
        if let s = try? c.decode(String.self) { self = .string(s); return }
        if let o = try? c.decode([String: JSONValue].self) { self = .object(o); return }
        if let a = try? c.decode([JSONValue].self) { self = .array(a); return }
        throw DecodingError.dataCorruptedError(in: c, debugDescription: "Unsupported JSON value")
    }

    public func encode(to encoder: Encoder) throws {
        var c = encoder.singleValueContainer()
        switch self {
        case .string(let v): try c.encode(v)
        case .integer(let v): try c.encode(v)
        case .number(let v): try c.encode(v)
        case .bool(let v): try c.encode(v)
        case .object(let v): try c.encode(v)
        case .array(let v): try c.encode(v)
        case .null: try c.encodeNil()
        }
    }

    /// Numeric strings are accepted only by the legacy adapter and metric display.
    public var number: Double? {
        if case .integer(let n) = self { return Double(n) }
        if case .number(let n) = self { return n }
        if case .string(let s) = self, let n = Double(s), n.isFinite { return n }
        return nil
    }
    public var integer: Int64? {
        if case .integer(let n) = self { return n }
        if case .number(let n) = self { return Int64(exactly: n) }
        return nil
    }
    public var string: String? { if case .string(let s) = self { return s }; return nil }
    public var display: String {
        switch self {
        case .string(let s): return s
        case .integer(let n): return String(n)
        case .number(let n): return n.rounded() == n ? String(format: "%.0f", n) : String(n)
        case .bool(let b): return b ? "true" : "false"
        case .null: return "null"
        default: return (try? String(data: JSONEncoder().encode(self), encoding: .utf8)) ?? "—"
        }
    }
}

public enum LegacyVehicleCategory: String, Codable, CaseIterable, Hashable, Sendable {
    case energy, vehicle, speed, ac

    /// Exact titles from the original 1111 Li4/b a/b/c/d message builders.
    public var title: String {
        switch self {
        case .energy: return "★★★能量更新★★★"
        case .vehicle: return "★★★车辆状态★★★"
        case .speed: return "★★★车速相关★★★"
        case .ac: return "★★★空调状态★★★"
        }
    }

    var fields: [String] {
        switch self {
        case .energy:
            return ["carType", "bP", "bR", "bE", "fP", "fR", "fE", "tM", "hevM"]
        case .vehicle:
            return ["windowLf", "windowRf", "windowLr", "windowRr", "windowMoon", "windowSun", "lfTyreP", "rfTyreP", "lbTyreP", "rbTyreP", "lfTyreT", "rfTyreT", "lbTyreT", "rbTyreT", "doorLock", "mainBelt", "tempInBt", "inHumidity", "tempIn", "tempOut"]
        case .speed:
            return ["carType", "speed", "motoSpeed", "enginSpeed", "wheelAngle", "breakDeep", "accelerate"]
        case .ac:
            return ["power", "compress", "temp", "wind", "ventilation", "cycleMode", "airClean", "rearDefrost", "frontDefrost", "isAcAuto", "isFenKong", "tempOut", "tempInBt", "inHumidity", "tempIn"]
        }
    }
}

public struct LegacyCategorySnapshot: Codable, Equatable, Sendable {
    public let category: LegacyVehicleCategory
    public let metrics: [String: JSONValue]
    public let raw: [String: JSONValue]
    /// Local receipt time, kept separate from producer and vehicle times.
    public let receivedAt: Date
    /// DiFans is sender wall-clock time, present only when mqttName was empty.
    public let messageGeneratedAt: Double?
    public let diagnostics: [JSONValue]
}

public struct VehicleState: Codable, Equatable, Sendable {
    public let schema: String
    public let vehicleId: String
    /// Required in custom v1; absent from original 1111 category frames.
    public let timestamp: Double?
    public let sequence: Int64?
    public let source: String
    public let metrics: [String: JSONValue]
    public let raw: [String: JSONValue]
    public let diagnostics: [JSONValue]
    public let legacy: Bool
    public let legacyCategory: LegacyVehicleCategory?
    public let legacyVehicleName: String?
    public let messageGeneratedAt: Double?
    /// Arrival-ordered category snapshots; a new frame replaces its own category only.
    public let legacyCategories: [LegacyCategorySnapshot]

    public init(schema: String, vehicleId: String, timestamp: Double?, sequence: Int64?, source: String, metrics: [String: JSONValue], raw: [String: JSONValue], diagnostics: [JSONValue], legacy: Bool, legacyCategory: LegacyVehicleCategory? = nil, legacyVehicleName: String? = nil, messageGeneratedAt: Double? = nil, legacyCategories: [LegacyCategorySnapshot] = []) {
        self.schema = schema; self.vehicleId = vehicleId; self.timestamp = timestamp; self.sequence = sequence
        self.source = source; self.metrics = metrics; self.raw = raw; self.diagnostics = diagnostics; self.legacy = legacy
        self.legacyCategory = legacyCategory; self.legacyVehicleName = legacyVehicleName
        self.messageGeneratedAt = messageGeneratedAt; self.legacyCategories = legacyCategories
    }
}

enum VehicleParseError: LocalizedError {
    case empty, notObject, noObject, invalidObject(String), unsupportedSchema(String), invalidField(String)
    var errorDescription: String? {
        switch self {
        case .empty: return "空状态消息或非 UTF-8 文本"
        case .notObject: return "状态消息须为 JSON 对象，数组没有字段映射"
        case .noObject: return "未找到 JSON 对象"
        case .invalidObject(let s): return "JSON 解析失败：\(s)"
        case .unsupportedSchema(let s): return "未识别的 schema：\(s)"
        case .invalidField(let s): return "状态字段错误：\(s)"
        }
    }
}

enum LegacyParser {
    private static let aliases: [String: String] = ["speed":"speedKph", "bP":"socPct", "bR":"batteryRangeKm", "fP":"fuelPct", "fR":"fuelRangeKm", "tM":"totalMileageKm", "hevM":"hevMileageKm", "carType":"carType", "bE":"batteryEnergy", "fE":"fuelEnergy"]
    private static let maximumTimestamp = 253402300799999.0 // Last millisecond of year 9999.

    private struct Envelope {
        let body: String
        let category: LegacyVehicleCategory?
        let name: String?
        let generatedAt: Double?
        let hasPrefix: Bool
    }

    static func parse(_ data: Data, fallbackVehicleId: String) throws -> VehicleState {
        guard let text = String(data: data, encoding: .utf8)?.trimmingCharacters(in: .whitespacesAndNewlines), !text.isEmpty else { throw VehicleParseError.empty }
        let envelope = try splitEnvelope(text)
        let object = try decodeObject(envelope.body)
        return try normalize(object, fallbackVehicleId: fallbackVehicleId, envelope: envelope)
    }

    private static func splitEnvelope(_ text: String) throws -> Envelope {
        if text.hasPrefix("★★★") {
            guard let newline = text.firstIndex(where: { $0.isNewline }) else { throw VehicleParseError.invalidField("1111 类别标题后须换行接 JSON") }
            let header = String(text[..<newline])
            guard let category = LegacyVehicleCategory.allCases.first(where: { header.hasPrefix($0.title) }) else { throw VehicleParseError.invalidField("未知 1111 类别标题") }
            let suffix = String(header.dropFirst(category.title.count)).trimmingCharacters(in: .whitespacesAndNewlines)
            guard !suffix.isEmpty else { throw VehicleParseError.invalidField("1111 标题后缺少 mqttName 或 DiFans 时间") }
            let identity = try metadataOrName(suffix)
            let body = String(text[text.index(after: newline)...]).trimmingCharacters(in: .whitespacesAndNewlines)
            guard body.first == "{" else { throw body.first == "[" ? VehicleParseError.notObject : VehicleParseError.noObject }
            return Envelope(body: body, category: category, name: identity.name, generatedAt: identity.generatedAt, hasPrefix: true)
        }

        guard let start = text.firstIndex(where: { $0 == "{" || $0 == "[" }) else { throw VehicleParseError.noObject }
        guard text[start] == "{" else { throw VehicleParseError.notObject }
        let prefix = text[..<start].trimmingCharacters(in: .whitespacesAndNewlines)
        guard !prefix.contains("★") else { throw VehicleParseError.invalidField("1111 类别标题格式错误") }
        var generatedAt: Double?
        var name: String?
        for line in prefix.components(separatedBy: .newlines).map({ $0.trimmingCharacters(in: .whitespacesAndNewlines) }) where !line.isEmpty {
            let identity = try metadataOrName(line)
            if let timestamp = identity.generatedAt { generatedAt = timestamp }
            else { name = identity.name }
        }
        return Envelope(body: String(text[start...]), category: nil, name: name, generatedAt: generatedAt, hasPrefix: !prefix.isEmpty)
    }

    private static func metadataOrName(_ text: String) throws -> (name: String?, generatedAt: Double?) {
        guard text.range(of: "^DiFans\\s*=", options: [.regularExpression, .caseInsensitive]) != nil else { return (text, nil) }
        let value = text.split(separator: "=", maxSplits: 1).dropFirst().joined(separator: "=").trimmingCharacters(in: .whitespacesAndNewlines)
        guard value.range(of: "^[0-9]+$", options: .regularExpression) != nil, let timestamp = validTimestamp(Double(value)) else { throw VehicleParseError.invalidField("DiFans 须为有效 epoch 毫秒整数") }
        return (nil, timestamp)
    }

    private static func decodeObject(_ text: String) throws -> [String: JSONValue] {
        do { return try JSONDecoder().decode([String: JSONValue].self, from: Data(text.utf8)) }
        catch { throw VehicleParseError.invalidObject(error.localizedDescription) }
    }

    private static func validTimestamp(_ value: Double?) -> Double? {
        guard let value, value.isFinite, value >= 0, value <= maximumTimestamp, value.rounded() == value else { return nil }
        return value
    }

    private static func normalize(_ object: [String: JSONValue], fallbackVehicleId: String, envelope: Envelope) throws -> VehicleState {
        // A present schema is a protocol declaration, never a request for legacy fallback.
        // Even a text-wrapped custom v1 stays outside original-frame aggregation.
        if let declaredSchema = object["schema"] {
            guard declaredSchema.string == "vehiclebridge/1" else { throw VehicleParseError.unsupportedSchema(declaredSchema.display) }
            guard let vehicleId = object["vehicleId"]?.string, !vehicleId.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { throw VehicleParseError.invalidField("vehicleId 须为非空字符串") }
            guard case .integer(let stamp)? = object["timestamp"], let timestamp = validTimestamp(Double(stamp)) else { throw VehicleParseError.invalidField("timestamp 须为有效 epoch 毫秒整数") }
            guard case .integer(let sequence)? = object["sequence"], sequence >= 0 else { throw VehicleParseError.invalidField("sequence 须为非负 Int64") }
            guard let source = object["source"]?.string, source == "byd" || source == "demo" else { throw VehicleParseError.invalidField("source 须为 byd 或 demo") }
            guard case .object(let metrics)? = object["metrics"] else { throw VehicleParseError.invalidField("metrics 须为对象") }
            guard case .object(let raw)? = object["raw"] else { throw VehicleParseError.invalidField("raw 须为对象") }
            guard case .array(var diagnostics)? = object["diagnostics"] else { throw VehicleParseError.invalidField("diagnostics 须为数组") }
            if envelope.hasPrefix { diagnostics.append(.string("v1 JSON 使用旧文本前缀包装")) }
            return VehicleState(schema: "vehiclebridge/1", vehicleId: vehicleId, timestamp: timestamp, sequence: sequence, source: source, metrics: metrics, raw: raw, diagnostics: diagnostics, legacy: false)
        }

        var diagnostics: [JSONValue] = []
        if case .array(let supplied)? = object["diagnostics"] { diagnostics = supplied }
        var metrics: [String: JSONValue] = [:]
        let fields = envelope.category?.fields ?? LegacyVehicleCategory.allCases.flatMap { $0.fields }
        for old in fields {
            guard let value = object[old] else { continue }
            let key = aliases[old] ?? old
            // The energy builder explicitly emits -1 when fuel capacity is unavailable.
            // Other negative values/enums retain their raw meaning; no blanket sentinel rule.
            if old == "fE", value.number == -1 {
                metrics[key] = .null
                diagnostics.append(.string("legacy fE=-1：发送端燃油能量缺失，原值保留于 raw"))
            } else { metrics[key] = value }
        }
        if envelope.category == nil, case .object(let supplied)? = object["metrics"] { metrics.merge(supplied) { _, new in new } }
        diagnostics.append(.string("legacy 字段已显式映射；原始对象保留在 raw；状态枚举和未证实单位保持原值"))

        // Original 1111 JSON has neither sequence nor vehicle sample timestamp.
        // DiFans is generated only as an empty-name substitute, not a vehicle identity.
        let timestamp = envelope.category == nil ? validTimestamp(object["timestamp"]?.number) : nil
        let suppliedSequence = object["sequence"]?.integer ?? (object["sequence"]?.string).flatMap { Int64($0) }
        let sequence = envelope.category == nil ? suppliedSequence.flatMap { $0 >= 0 ? $0 : nil } : nil
        if timestamp == nil { diagnostics.append(.string("legacy 未提供车辆采样 timestamp；本机接收时间独立记录")) }
        if sequence == nil { diagnostics.append(.string("legacy 未提供 sequence；不推断采集顺序")) }
        if envelope.generatedAt != nil { diagnostics.append(.string("DiFans 仅表示发送端生成时间，不证明车辆采样时间")) }
        let suppliedId = object["vehicleId"]?.string?.trimmingCharacters(in: .whitespacesAndNewlines)
        let explicitId = envelope.category == nil ? suppliedId.flatMap { $0.isEmpty ? nil : $0 } : nil
        let name = explicitId ?? envelope.name
        let fallback = fallbackVehicleId.trimmingCharacters(in: .whitespacesAndNewlines)
        let vehicleId = name ?? (fallback.isEmpty ? "UNKNOWN" : fallback)
        let source = object["source"]?.string ?? "byd"
        guard source == "byd" || source == "demo" else { throw VehicleParseError.invalidField("legacy source 须为 byd 或 demo") }
        if object["source"]?.string == nil { diagnostics.append(.string("legacy source default: byd；来源标签未经车辆验证")) }
        return VehicleState(schema: "vehiclebridge/1", vehicleId: vehicleId, timestamp: timestamp, sequence: sequence, source: source, metrics: metrics, raw: object, diagnostics: diagnostics, legacy: true, legacyCategory: envelope.category, legacyVehicleName: name, messageGeneratedAt: envelope.generatedAt)
    }
}

/// Only evidenced original-category frames are merged. Custom v1 and untitled
/// compatibility JSON are complete standalone snapshots, in separate protocol domains.
struct VehicleStateAggregator {
    private enum Identity: Hashable {
        case named(String)
        case anonymous(configuredVehicleId: String, topic: String)
    }
    private struct Key: Hashable {
        let identity: Identity
        let source: String
        let topic: String
    }
    private var snapshots: [Key: [LegacyCategorySnapshot]] = [:]

    mutating func reset() { snapshots.removeAll() }

    mutating func ingest(_ data: Data, fallbackVehicleId: String, topic: String, receivedAt: Date = Date()) throws -> VehicleState {
        let frame = try LegacyParser.parse(data, fallbackVehicleId: fallbackVehicleId)
        guard frame.legacy, let category = frame.legacyCategory else { return frame }
        let identity: Identity
        if let name = frame.legacyVehicleName { identity = .named(name) }
        else {
            let configuredId = fallbackVehicleId.trimmingCharacters(in: .whitespacesAndNewlines)
            guard !configuredId.isEmpty || !topic.isEmpty else { throw VehicleParseError.invalidField("无名 1111 帧缺少车辆或实际 Topic 上下文") }
            identity = .anonymous(configuredVehicleId: configuredId, topic: topic)
        }
        let key = Key(identity: identity, source: frame.source, topic: topic)
        var categories = snapshots[key] ?? []
        categories.removeAll { $0.category == category }
        categories.append(LegacyCategorySnapshot(category: category, metrics: frame.metrics, raw: frame.raw, receivedAt: receivedAt, messageGeneratedAt: frame.messageGeneratedAt, diagnostics: frame.diagnostics))
        snapshots[key] = categories
        var metrics: [String: JSONValue] = [:]
        var raw: [String: JSONValue] = [:]
        var diagnostics: [JSONValue] = []
        for snapshot in categories {
            metrics.merge(snapshot.metrics) { _, new in new }
            raw[snapshot.category.rawValue] = .object(snapshot.raw)
            diagnostics.append(contentsOf: snapshot.diagnostics.map { .string("[\(snapshot.category.title)] \($0.display)") })
        }
        return VehicleState(schema: frame.schema, vehicleId: frame.vehicleId, timestamp: nil, sequence: nil, source: frame.source, metrics: metrics, raw: raw, diagnostics: diagnostics, legacy: true, legacyCategory: category, legacyVehicleName: frame.legacyVehicleName, messageGeneratedAt: frame.messageGeneratedAt, legacyCategories: categories)
    }
}

extension VehicleState {
    static func demo(vehicleId: String) -> VehicleState {
        VehicleState(schema: "vehiclebridge/1", vehicleId: vehicleId.isEmpty ? "DEMO-001" : vehicleId, timestamp: Date().timeIntervalSince1970 * 1000, sequence: 1, source: "demo", metrics: ["speedKph": .number(42), "socPct": .number(78.5), "batteryRangeKm": .number(356), "totalMileageKm": .number(12840.6)], raw: ["demo": .bool(true), "note": .string("local only")], diagnostics: [.string("本地演示数据：未连接 broker")], legacy: false)
    }
}
