import SwiftUI

// MARK: - 报表（1:1 复刻 activity_report.xml：区间/汇总/三段切换/能耗补能趋势/导出）
@MainActor
struct DmReportView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @State private var range = 1
    @State private var segment = 0
    @State private var exported = false

    private let ranges = ["近 7 天", "近 30 天", "本月", "自定义"]
    private let segments = ["能耗明细", "补能明细", "趋势"]

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "报表", titleFont: DmFont.h2(.bold), onBack: { dismiss() }) {
                Button("导出") { exported = true }
                    .font(.system(size: 14, weight: .bold))
                    .foregroundColor(t.warning)
                    .padding(.horizontal, 8)
            }

            ScrollView {
                VStack(spacing: 12) {
                    rangeCard
                    summaryCard
                    segmented
                    contentPane
                    noteCard
                }
                .padding(.horizontal, 12).padding(.top, 4).padding(.bottom, 16)
            }

            if exported {
                HStack {
                    Text("已导出到 文件/dmqtt_报表.csv")
                        .font(DmFont.micro()).foregroundColor(t.textPrimary)
                    Spacer()
                    Text("打开").font(.system(size: 13, weight: .bold)).foregroundColor(t.accentText)
                }
                .padding(.horizontal, 16).padding(.vertical, 10)
                .background(t.surfaceSunken)
            }
        }
        .background(t.bg).navigationBarHidden(true)
    }

    private var rangeCard: some View {
        DmCardBox(padding: 14) {
            VStack(spacing: 12) {
                HStack(spacing: 6) {
                    ForEach(Array(ranges.enumerated()), id: \.offset) { idx, name in
                        Button(name) { range = idx }
                            .font(.system(size: 12))
                            .foregroundColor(range == idx ? t.accentText : t.textSecondary)
                            .frame(maxWidth: .infinity).frame(height: 32)
                            .background(range == idx ? t.accentSoft : Color.clear)
                            .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                    }
                }
                HStack {
                    Text("自定义").font(DmFont.micro()).foregroundColor(t.textTertiary)
                    Spacer()
                    Text(customRangeText).font(DmFont.caption()).foregroundColor(t.textPrimary)
                    Text("›").font(.system(size: 18)).foregroundColor(t.textTertiary)
                }
                if range == 3 {
                    Text("区间较长，趋势按月聚合")
                        .font(DmFont.micro()).foregroundColor(t.warning)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }.frame(maxWidth: .infinity)
        }
    }

    private var customRangeText: String {
        let end = Date()
        let start = Calendar.current.date(byAdding: .day, value: -29, to: end) ?? end
        let f = DateFormatter(); f.dateFormat = "yyyy-MM-dd"
        return "\(f.string(from: start)) – \(f.string(from: end))"
    }

    private var summaryCard: some View {
        DmCardBox(padding: 14) {
            VStack(spacing: 12) {
                HStack(spacing: 0) {
                    summaryItem("总里程", "-- km")
                    summaryItem("EV 里程", "-- km")
                    summaryItem("平均能耗", "--")
                }
                HStack(spacing: 0) {
                    summaryItem("总电耗", "-- kWh")
                    summaryItem("总油耗", "-- L")
                    summaryItem("行程数", "--")
                }
                Text("HEV 里程数据未上报")
                    .font(DmFont.micro()).foregroundColor(t.warning)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        }
    }
    private func summaryItem(_ title: String, _ value: String) -> some View {
        VStack(spacing: 4) {
            Text(title).font(DmFont.micro()).foregroundColor(t.textTertiary)
            Text(value).font(.system(size: 15, weight: .bold)).foregroundColor(t.textPrimary)
        }.frame(maxWidth: .infinity)
    }

    private var segmented: some View {
        HStack(spacing: 4) {
            ForEach(Array(segments.enumerated()), id: \.offset) { idx, name in
                Button(name) { segment = idx }
                    .font(.system(size: 14))
                    .foregroundColor(segment == idx ? t.textPrimary : t.textSecondary)
                    .frame(maxWidth: .infinity).frame(height: 36)
                    .background(segment == idx ? t.surface : Color.clear)
                    .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
            }
        }
        .padding(4).frame(height: 44)
        .background(t.surfaceSunken)
        .clipShape(RoundedRectangle(cornerRadius: DmRadius.md))
    }

    @ViewBuilder
    private var contentPane: some View {
        switch segment {
        case 0:
            emptyPane("开始一段行程后查看能耗")
        case 1:
            emptyPane("暂无补能记录")
        default:
            trendPane
        }
    }

    private func emptyPane(_ text: String) -> some View {
        Text(text)
            .font(DmFont.caption()).foregroundColor(t.textTertiary)
            .frame(maxWidth: .infinity).padding(.vertical, 40)
    }

    private var trendPane: some View {
        DmCardBox(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                HStack {
                    Text("趋势").font(.system(size: 15, weight: .bold)).foregroundColor(t.textPrimary)
                    Spacer()
                    Text("近 30 天").font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
                // 简易柱状占位图
                HStack(alignment: .bottom, spacing: 4) {
                    ForEach(0..<14, id: \.self) { i in
                        RoundedRectangle(cornerRadius: 2)
                            .fill(i % 3 == 0 ? t.accent.opacity(0.35) : t.surfaceSunken)
                            .frame(maxWidth: .infinity)
                            .frame(height: CGFloat(20 + (i * 7) % 50))
                    }
                }
                .frame(height: 70)
                Text("EV 与 HEV 里程按车机上报拆分，缺失时为 0")
                    .font(DmFont.micro()).foregroundColor(t.textTertiary)
            }
        }
    }

    private var noteCard: some View {
        Text("EV 与 HEV 里程按车机上报拆分，缺失时为 0")
            .font(DmFont.micro()).foregroundColor(t.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).dmCard(padding: 0)
    }
}
