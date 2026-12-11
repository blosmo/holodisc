import Foundation
import HoloDiscLiveActivityModel
import SwiftUI
import WidgetKit
#if canImport(ActivityKit) && compiler(>=6.4.2)
import ActivityKit
#endif

@main
struct HoloDiscLiveActivityBundle: WidgetBundle {
    var body: some Widget {
        #if HOLODISC_NATIVE_LIVE_ACTIVITY_EXT
        BurnLiveActivityWidget()
        #elseif canImport(ActivityKit) && compiler(>=6.4.2)
        if #available(macOS 27.3, *) {
            BurnLiveActivityWidget()
        }
        #endif
    }
}

#if HOLODISC_NATIVE_LIVE_ACTIVITY_EXT || (canImport(ActivityKit) && compiler(>=6.4.2))
@available(macOS 27.3, *)
struct BurnLiveActivityWidget: Widget {
    private static let burnMonitorURL = URL(string: "holodisc://burn-monitor")

    var body: some WidgetConfiguration {
        ActivityConfiguration(for: BurnActivityAttributes.self) { context in
            BurnLiveActivityBannerView(context: context)
                .widgetURL(Self.burnMonitorURL)
                .activityBackgroundTint(Color.black.opacity(0.84))
                .activitySystemActionForegroundColor(.cyan)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    HStack(spacing: 8) {
                        Image(systemName: statusSymbol(for: context.state))
                            .font(.system(size: 16, weight: .semibold))
                            .foregroundStyle(statusColor(for: context.state))
                        VStack(alignment: .leading, spacing: 1) {
                            Text(context.attributes.projectTitle)
                                .font(.system(size: 13, weight: .semibold))
                                .lineLimit(1)
                            Text("\(context.state.stageLabel) · \(context.attributes.speedLabel)")
                                .font(.system(size: 11))
                                .foregroundStyle(.secondary)
                                .lineLimit(1)
                        }
                    }
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 1) {
                        Text("\(context.state.percent)%")
                            .font(.system(size: 15, weight: .semibold).monospacedDigit())
                            .foregroundStyle(statusColor(for: context.state))
                            .contentTransition(.numericText())
                        etaText(context: context)
                            .font(.system(size: 11, weight: .medium).monospacedDigit())
                            .foregroundStyle(.secondary)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(spacing: 6) {
                        ProgressView(value: context.state.fraction)
                            .tint(statusColor(for: context.state))
                        HStack {
                            HStack(spacing: 4) {
                                Text("Elapsed")
                                    .foregroundStyle(.secondary)
                                elapsedText(context: context)
                            }
                            Spacer()
                            if context.state.throughputMBs > 0 && !context.state.isTerminal {
                                Text(String(format: "r %.1f mm · %.1f MB/s", context.state.radiusMm, context.state.throughputMBs))
                                    .foregroundStyle(.secondary)
                            } else {
                                Text(context.attributes.driveName)
                                    .foregroundStyle(.secondary)
                                    .lineLimit(1)
                            }
                        }
                        .font(.system(size: 11).monospacedDigit())
                    }
                    .padding(.top, 2)
                }
            } compactLeading: {
                HStack(spacing: 4) {
                    Image(systemName: statusSymbol(for: context.state))
                        .font(.system(size: 12, weight: .semibold))
                        .foregroundStyle(statusColor(for: context.state))
                    Text("\(context.state.percent)%")
                        .font(.system(size: 12, weight: .semibold).monospacedDigit())
                        .contentTransition(.numericText())
                }
            } compactTrailing: {
                compactETAText(context: context)
                    .font(.system(size: 12, weight: .medium).monospacedDigit())
                    .foregroundStyle(.secondary)
            } minimal: {
                Image(systemName: statusSymbol(for: context.state))
                    .foregroundStyle(statusColor(for: context.state))
            }
            .keylineTint(statusColor(for: context.state))
            .widgetURL(Self.burnMonitorURL)
        }
    }

    private func statusSymbol(for state: BurnActivityAttributes.ContentState) -> String {
        if state.isCompleted { return "checkmark.circle.fill" }
        if state.isFailed { return "exclamationmark.triangle.fill" }
        return "opticaldisc.fill"
    }

    private func statusColor(for state: BurnActivityAttributes.ContentState) -> Color {
        if state.isCompleted { return .green }
        if state.isFailed { return .red }
        return .cyan
    }

    @ViewBuilder
    private func elapsedText(context: ActivityViewContext<BurnActivityAttributes>) -> some View {
        if context.state.isTerminal {
            Text(BurnTimeFormatting.formatElapsed(context.state.elapsedSeconds))
        } else {
            Text(context.attributes.startedAt, style: .timer)
        }
    }

    @ViewBuilder
    private func etaText(context: ActivityViewContext<BurnActivityAttributes>) -> some View {
        if context.state.isCompleted {
            Text("Ready")
        } else if context.state.isFailed {
            Text("Failed")
        } else if let endDate = context.state.estimatedEndDate, endDate > Date() {
            Text(timerInterval: context.attributes.startedAt...endDate, countsDown: true)
                .contentTransition(.numericText(countsDown: true))
        } else if let rem = context.state.estimatedRemainingSeconds {
            Text(BurnLiveActivityFormatter.compactRemaining(rem) + " left")
        } else {
            Text("Estimating…")
        }
    }

    @ViewBuilder
    private func compactETAText(context: ActivityViewContext<BurnActivityAttributes>) -> some View {
        if context.state.isCompleted {
            Text("Done")
        } else if context.state.isFailed {
            Text("Err")
        } else if let endDate = context.state.estimatedEndDate, endDate > Date() {
            Text(timerInterval: context.attributes.startedAt...endDate, countsDown: true)
                .contentTransition(.numericText(countsDown: true))
                .monospacedDigit()
        } else if let rem = context.state.estimatedRemainingSeconds {
            Text(BurnLiveActivityFormatter.compactRemaining(rem))
        } else {
            Text(context.attributes.startedAt, style: .timer)
                .contentTransition(.numericText())
                .monospacedDigit()
        }
    }
}

@available(macOS 27.3, *)
private struct BurnLiveActivityBannerView: View {
    let context: ActivityViewContext<BurnActivityAttributes>

    private var accentColor: Color {
        if context.state.isCompleted { return .green }
        if context.state.isFailed { return .red }
        return .cyan
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 10) {
                Image(systemName: context.state.isCompleted ? "checkmark.circle.fill" : (context.state.isFailed ? "exclamationmark.triangle.fill" : "opticaldisc.fill"))
                    .font(.system(size: 20, weight: .semibold))
                    .foregroundStyle(accentColor)

                VStack(alignment: .leading, spacing: 2) {
                    Text(context.attributes.projectTitle)
                        .font(.system(size: 14, weight: .semibold))
                        .foregroundStyle(.primary)
                        .lineLimit(1)
                    Text("\(context.state.stageLabel) · \(context.attributes.driveName) · \(context.attributes.speedLabel)")
                        .font(.system(size: 11.5))
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }

                Spacer(minLength: 8)

                Text("\(context.state.percent)%")
                    .font(.system(size: 18, weight: .bold).monospacedDigit())
                    .foregroundStyle(accentColor)
                    .contentTransition(.numericText())
            }

            ProgressView(value: context.state.fraction)
                .tint(accentColor)

            HStack(spacing: 14) {
                HStack(spacing: 4) {
                    Text("Duration")
                        .foregroundStyle(.secondary)
                    if context.state.isTerminal {
                        Text(BurnTimeFormatting.formatElapsed(context.state.elapsedSeconds))
                            .fontWeight(.medium)
                    } else {
                        Text(context.attributes.startedAt, style: .timer)
                            .fontWeight(.medium)
                    }
                }

                HStack(spacing: 4) {
                    Text("ETA")
                        .foregroundStyle(.secondary)
                    if context.state.isCompleted {
                        Text("Done")
                            .fontWeight(.medium)
                            .foregroundStyle(.green)
                    } else if context.state.isFailed {
                        Text("Failed")
                            .fontWeight(.medium)
                            .foregroundStyle(.red)
                    } else if let endDate = context.state.estimatedEndDate, endDate > Date() {
                        Text(timerInterval: context.attributes.startedAt...endDate, countsDown: true)
                            .fontWeight(.medium)
                            .contentTransition(.numericText(countsDown: true))
                    } else if let rem = context.state.estimatedRemainingSeconds {
                        Text(BurnLiveActivityFormatter.compactRemaining(rem) + " left")
                            .fontWeight(.medium)
                    } else {
                        Text("Calculating…")
                    }
                }

                Spacer()

                if context.state.throughputMBs > 0 && !context.state.isTerminal {
                    Text(String(format: "%.1f MB/s · r %.1f mm", context.state.throughputMBs, context.state.radiusMm))
                        .foregroundStyle(.secondary)
                }
            }
            .font(.system(size: 11.5).monospacedDigit())
        }
        .padding(14)
    }
}
#endif
