import SwiftUI

// MARK: - 报表（1:1 复刻 activity_report.xml：区间/汇总/三段切换/能耗补能趋势/导出）
@MainActor
struct DmReportView: View {
    @Environment(\.dm) private var t
    @Environment(\.dismiss) private var dismiss
    @State private var segment = 0

    private let ranges = ["近 7 天", "近 30 天", "本月", "自定义"]
    private let segments = ["能耗明细", "补能明细", "趋势"]

    var body: some View {
        VStack(spacing: 0) {
            DmTopBar(title: "报表", titleFont: DmFont.h2(.bold), onBack: { dismiss() }) {
                Text("历史数据待接入")
                    .font(.system(size: 12, weight: .bold))
                    .foregroundColor(t.textTertiary)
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
        }
        .background(t.bg).navigationBarHidden(true)
    }

    private var rangeCard: some View {
        DmCardBox(padding: 14) {
            VStack(alignment: .leading, spacing: 10) {
                Text("统计区间 · 历史接口待接入")
                    .font(DmFont.caption(.bold)).foregroundColor(t.textSecondary)
                HStack(spacing: 6) {
                    ForEach(ranges, id: \.self) { name in
                        Text(name)
                            .font(.system(size: 12))
                            .foregroundColor(t.textTertiary)
                            .frame(maxWidth: .infinity).frame(height: 32)
                            .background(t.surfaceSunken)
                            .clipShape(RoundedRectangle(cornerRadius: DmRadius.sm))
                    }
                }
                Text("日期选择与区间查询将在可信的历史报表数据源接入后启用。")
                    .font(DmFont.micro()).foregroundColor(t.textTertiary)
            }.frame(maxWidth: .infinity)
        }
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
                Text("历史报表数据源尚未接入；当前车辆卡显示的是单次云车况快照，不用于推算历史区间。")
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
            emptyPane("历史能耗接口未接入")
        case 1:
            emptyPane("历史补能接口未接入")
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
                    Text("历史数据未接入").font(DmFont.micro()).foregroundColor(t.textTertiary)
                }
                Text("连接可信的车辆历史报表接口后，才会显示按区间汇总的能耗与补能趋势。")
                    .font(DmFont.caption()).foregroundColor(t.textSecondary)
                    .frame(maxWidth: .infinity, minHeight: 90, alignment: .center)
                Text("EV 与 HEV 里程按车机上报拆分；本页不从当前快照合成历史值。")
                    .font(DmFont.micro()).foregroundColor(t.textTertiary)
            }
        }
    }

    private var noteCard: some View {
        Text("EV 与 HEV 里程按车机上报拆分；历史报表数据源未接入，区间累计、补能记录和 CSV 导出暂不可用。")
            .font(DmFont.micro()).foregroundColor(t.textTertiary)
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(12).dmCard(padding: 0)
    }
}
