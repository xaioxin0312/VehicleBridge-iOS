import SwiftUI

// MARK: - 场景存储（Android dmqtt_scenes/items）
@MainActor
final class DmSceneStore: ObservableObject {
    @Published var scenes: [AndroidScene] = []
    private let defaults = UserDefaults.standard
    private let key = "dmqtt_scenes.items"

    init() { load() }

    func load() {
        if let data = defaults.data(forKey: key),
           let saved = try? JSONDecoder().decode([AndroidScene].self, from: data) {
            scenes = saved
        } else {
            scenes = []
        }
    }

    func save() {
        if let data = try? JSONEncoder().encode(scenes) {
            defaults.set(data, forKey: key)
        }
    }

    func add() {
        scenes.append(AndroidScene(name: "新场景 \(scenes.count + 1)"))
        save()
    }

    func remove(_ scene: AndroidScene) {
        scenes.removeAll { $0.id == scene.id }
        save()
    }
}

// MARK: - 场景列表（SceneListActivity）
@MainActor
struct DmSceneListView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @ObservedObject var mqtt: VehicleViewModel
    @ObservedObject var local: LocalVehicleModel
    @StateObject private var store = DmSceneStore()
    @StateObject private var cloud = DmCloudSessionModel()
    @State private var syncText = ""

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "智能场景", onBack: { dismiss() }) {
                Button("新建") { store.add() }
                    .font(DmFont.caption(.bold)).foregroundColor(t.accentText)
                    .padding(.horizontal, 8)
            }
            ScrollView {
                VStack(spacing: 10) {
                    Text("场景在车机端执行，手机只负责编辑。改完必须点「同步全部到车机」，车机收到后按间隔判断条件。间隔 <300 秒要条件重新满足才再执行；999 只执行一次。")
                        .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        .frame(maxWidth: .infinity, alignment: .leading)
                    Button {
                        syncAll()
                    } label: {
                        HStack {
                            Image(systemName: "arrow.triangle.2.circlepath")
                            Text("同步全部到车机").font(DmFont.body(.bold))
                            Spacer()
                            Text("\(store.scenes.count) 个").font(DmFont.caption())
                        }
                        .foregroundColor(t.accentText)
                        .padding(.horizontal, 14).frame(height: 48)
                        .background(t.accentSoft).clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
                    }.buttonStyle(.plain)
                    if !syncText.isEmpty {
                        Text(syncText).font(DmFont.micro()).foregroundColor(t.textSecondary)
                            .frame(maxWidth: .infinity, alignment: .leading)
                    }
                    if store.scenes.isEmpty {
                        Text("还没有场景。智能场景由车机端执行：这里编辑规则并「同步到车机」后，车机按设定的间隔判断条件，满足即执行小迪指令。")
                            .font(DmFont.caption()).foregroundColor(t.textTertiary)
                            .frame(maxWidth: .infinity).padding(.vertical, 40)
                    } else {
                        ForEach($store.scenes) { $scene in
                            NavigationLink { DmSceneEditView(scene: $scene, store: store) } label: {
                                HStack {
                                    Image(systemName: "sparkles").foregroundColor(t.accent)
                                        .frame(width: 24)
                                    VStack(alignment: .leading, spacing: 2) {
                                        Text(scene.name).font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                                        Text(scene.state == 1 ? "已启用" : "已停用")
                                            .font(DmFont.micro()).foregroundColor(t.textTertiary)
                                        Text(scene.conditions.isEmpty ? "无条件"
                                             : scene.conditions.map { "\($0.typeTitle) \($0.compareTitle)" }.joined(separator: " 且 "))
                                            .font(DmFont.micro()).foregroundColor(t.textTertiary).lineLimit(1)
                                    }
                                    Spacer()
                                    Image(systemName: "chevron.right")
                                        .font(.system(size: 13, weight: .semibold)).foregroundColor(t.textTertiary)
                                }
                                .padding(14).frame(maxWidth: .infinity, alignment: .leading)
                                .background(LinearGradient(colors: [t.cardTop, t.cardBottom], startPoint: .top, endPoint: .bottom))
                                .clipShape(RoundedRectangle(cornerRadius: DmRadius.lg))
                                .overlay(RoundedRectangle(cornerRadius: DmRadius.lg).strokeBorder(t.border, lineWidth: 0.75))
                            }.buttonStyle(.plain)
                        }
                    }
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
        }
        .background(t.bg).navigationBarHidden(true)
        .modifier(DmCloudSessionRefresh(model: cloud))
        .onAppear { store.load() }
    }

    private func syncAll() {
        guard !store.scenes.isEmpty else { syncText = "没有可同步的场景"; return }
        guard let vehicleId = currentCarIdentity else { syncText = "该场景需要车机的“车型=VIN”标识，请先在车辆管理完成扫码授权"; return }
        do {
            let command = try AndroidSceneSync.command(vehicleId: vehicleId, scenes: store.scenes)
            if local.sendCommand(command) {
                syncText = "已提交同步场景（\(store.scenes.count) 个）"
            } else {
                syncText = "同步失败：\(local.error)"
            }
        } catch {
            syncText = "场景加密失败"
        }
    }

    private var currentCarIdentity: String? {
        if let summary = cloud.summary, summary.hasToken,
           let vin = summary.association?.vin, !vin.isEmpty {
            let model = summary.model.isEmpty ? summary.alias : summary.model
            if !model.isEmpty { return model + "=" + vin }
            return vin
        }
        if let pairing = mqtt.pairing { return pairing.vehicleId }
        return local.vehicleId.isEmpty ? nil : local.vehicleId
    }
}

// MARK: - 场景编辑（SceneEditActivity）
@MainActor
struct DmSceneEditView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @Binding var scene: AndroidScene
    @ObservedObject var store: DmSceneStore

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "编辑场景", onBack: { dismiss() }) {
                Button("保存") { store.save(); dismiss() }
                    .font(DmFont.caption(.bold)).foregroundColor(t.accentText)
                    .padding(.horizontal, 8)
            }
            ScrollView {
                VStack(spacing: 12) {
                    DmCardBox(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("场景名称").font(DmFont.micro()).foregroundColor(t.textTertiary)
                            TextField("请输入场景名称", text: $scene.name)
                                .font(DmFont.body()).foregroundColor(t.textPrimary)
                                .padding(.horizontal, 12).frame(height: 44)
                                .background(t.surfaceSunken)
                                .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                            Text("分组").font(DmFont.micro()).foregroundColor(t.textTertiary)
                            TextField("未分组", text: $scene.group)
                                .font(DmFont.body()).foregroundColor(t.textPrimary)
                                .padding(.horizontal, 12).frame(height: 44)
                                .background(t.surfaceSunken)
                                .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                        }.frame(maxWidth: .infinity, alignment: .leading)
                    }
                    DmCardBox(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("启用该场景").font(DmFont.body()).foregroundColor(t.textPrimary)
                                Spacer()
                                Toggle("", isOn: Binding(get: { scene.state == 1 }, set: { scene.state = $0 ? 1 : 0 }))
                                    .labelsHidden().tint(t.accent)
                            }
                            Text("运行间隔（秒）").font(DmFont.micro()).foregroundColor(t.textTertiary)
                            TextField("默认 10", value: Binding(get: { Int(scene.delayTime) }, set: { scene.delayTime = Int64($0) }), format: .number)
                                .keyboardType(.numberPad).textFieldStyle(.roundedBorder)
                            Text("间隔 <300 秒 = 条件重新满足才再执行；≥300 秒 = 每到间隔重复；999 = 只执行一次。")
                                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                            Text("车机原始字段 runDelayTime")
                                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                            TextField("原始整数值", value: $scene.runDelayTime, format: .number)
                                .keyboardType(.numbersAndPunctuation).textFieldStyle(.roundedBorder)
                            Text("按 Android Long 原值同步；单位和触发语义未确认，不自动换算。")
                                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        }
                    }
                    DmCardBox(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            HStack {
                                Text("条件（全部满足才触发）").font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                                Spacer()
                                Button("＋ 条件") {
                                    scene.conditions.append(AndroidSceneCondition(taskType: 11, compareType: 0, expect: 0))
                                    store.save()
                                }.font(DmFont.caption(.bold)).foregroundColor(t.accentText)
                            }
                            if scene.conditions.isEmpty {
                                Text("无条件").font(DmFont.micro()).foregroundColor(t.textTertiary)
                            } else {
                                ForEach(Array(scene.conditions.enumerated()), id: \.element.id) { idx, condition in
                                    conditionEditor(condition, at: idx)
                                    Divider().overlay(t.divider)
                                }
                            }
                            Text("条件值按车机原始数值填写；\"=\" / \"≠\" 适用于枚举状态，窗口、车门、天气等仅支持等于。")
                                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        }
                    }
                    DmCardBox(padding: 14) {
                        VStack(alignment: .leading, spacing: 10) {
                            Text("执行动作").font(DmFont.body(.bold)).foregroundColor(t.textPrimary)
                            Text("条件满足时").font(DmFont.micro()).foregroundColor(t.textTertiary)
                            TextField("留空 = 不执行；如：空调 24 / 打开天窗", text: $scene.runTask, axis: .vertical)
                                .textFieldStyle(.roundedBorder).lineLimit(2...4)
                            Text("条件不满足时").font(DmFont.micro()).foregroundColor(t.textTertiary)
                            TextField("可选；留空 = 不执行", text: $scene.runNotTask, axis: .vertical)
                                .textFieldStyle(.roundedBorder).lineLimit(2...4)
                            Text("指令由车机端执行，需与车机已同步的指令集一致。")
                                .font(DmFont.micro()).foregroundColor(t.textTertiary)
                        }
                    }
                    Button("保存场景") { store.save(); dismiss() }
                        .buttonStyle(DmPrimaryButtonStyle(height: 46))
                    Button("删除场景", role: .destructive) { store.remove(scene); dismiss() }
                        .font(DmFont.caption()).foregroundColor(t.danger)
                        .frame(maxWidth: .infinity).frame(height: 44)
                }
                .padding(.horizontal, 16).padding(.bottom, 24)
            }
        }
        .background(t.bg).navigationBarHidden(true)
    }
    private func conditionEditor(_ condition: AndroidSceneCondition, at index: Int) -> some View {
        VStack(alignment: .leading, spacing: 6) {
            Picker("条件类型", selection: Binding(
                get: { condition.taskType },
                set: { value in
                    guard scene.conditions.indices.contains(index) else { return }
                    scene.conditions[index].taskType = value
                    if AndroidSceneTaskType(rawValue: value)?.equalityOnly == true {
                        scene.conditions[index].compareType = AndroidSceneCompare.equal.rawValue
                    }
                    store.save()
                }
            )) {
                ForEach(AndroidSceneTaskType.allCases) { type in
                    Text(type.title).tag(type.rawValue)
                }
            }
            Picker("比较", selection: Binding(
                get: { condition.compareType },
                set: { value in
                    guard scene.conditions.indices.contains(index) else { return }
                    scene.conditions[index].compareType = value
                    store.save()
                }
            )) {
                ForEach(AndroidSceneCompare.allCases) { compare in
                    Text(compare.title).tag(compare.rawValue)
                }
            }
            .disabled(AndroidSceneTaskType(rawValue: condition.taskType)?.equalityOnly == true)
            TextField("期望值（数字）", value: Binding(
                get: { condition.expect },
                set: { value in
                    guard scene.conditions.indices.contains(index) else { return }
                    scene.conditions[index].expect = value
                    store.save()
                }
            ), format: .number)
            .keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
            TextField("文本值：晴 / 粤B12345 / com.example.app", text: Binding(
                get: { condition.expectText ?? "" },
                set: { value in
                    guard scene.conditions.indices.contains(index) else { return }
                    scene.conditions[index].expectText = value.isEmpty ? nil : value
                    store.save()
                }
            ))
            .textFieldStyle(.roundedBorder)
            if condition.taskType == AndroidSceneTaskType.position.rawValue {
                VStack(alignment: .leading, spacing: 8) {
                    Text(condition.latitude == nil || condition.longitude == nil ? "位置坐标尚未设置" : "位置条件（十进制度）")
                        .font(DmFont.micro()).foregroundColor(t.textSecondary)
                    HStack(spacing: 8) {
                        TextField("纬度 −90…90", value: Binding(
                            get: { condition.latitude ?? 0 },
                            set: { value in
                                guard scene.conditions.indices.contains(index), value.isFinite,
                                      (-90.0 ... 90.0).contains(value) else { return }
                                scene.conditions[index].latitude = value
                                store.save()
                            }
                        ), format: .number)
                        .keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                        TextField("经度 −180…180", value: Binding(
                            get: { condition.longitude ?? 0 },
                            set: { value in
                                guard scene.conditions.indices.contains(index), value.isFinite,
                                      (-180.0 ... 180.0).contains(value) else { return }
                                scene.conditions[index].longitude = value
                                store.save()
                            }
                        ), format: .number)
                        .keyboardType(.decimalPad).textFieldStyle(.roundedBorder)
                    }
                    Button("清除经纬度") {
                        guard scene.conditions.indices.contains(index) else { return }
                        scene.conditions[index].latitude = nil
                        scene.conditions[index].longitude = nil
                        store.save()
                    }.font(DmFont.micro()).foregroundColor(t.textSecondary)
                }
            }
            Text("时间填 HHmm，日期填 MMDD；文本条件使用上方文本值。")
                .font(DmFont.micro()).foregroundColor(t.textTertiary)
            Button("删除条件") {
                guard scene.conditions.indices.contains(index) else { return }
                scene.conditions.remove(at: index)
                store.save()
            }
            .font(DmFont.micro()).foregroundColor(t.danger)
        }
    }
}

// MARK: - 消息分类详情（MsgCategoryActivity）
@MainActor
struct DmMsgCategoryView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    let title: String
    var items: [String] = []

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: title, onBack: { dismiss() })
            ScrollView {
                VStack(spacing: 8) {
                    if items.isEmpty {
                        Text("暂无记录")
                            .font(DmFont.caption()).foregroundColor(t.textTertiary)
                            .frame(maxWidth: .infinity).padding(.vertical, 60)
                    } else {
                        ForEach(items, id: \.self) { item in
                            Text(item).font(DmFont.micro()).foregroundColor(t.textSecondary)
                                .frame(maxWidth: .infinity, alignment: .leading)
                                .padding(12).dmCard(padding: 0)
                        }
                    }
                }.padding(16)
            }
        }.background(t.bg).navigationBarHidden(true)
    }
}

// 通知托管、蓝牙调参和扫码页面保留在 DmSceneAndTools.swift。
