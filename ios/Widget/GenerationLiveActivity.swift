import ActivityKit
import AppIntents
import SwiftUI
import UIKit
import WidgetKit

@main
struct PocketRisuWidgetBundle: WidgetBundle {
    var body: some Widget {
        GenerationLiveActivity()
        RecentChatsWidget()
    }
}

struct GenerationLiveActivity: Widget {
    var body: some WidgetConfiguration {
        ActivityConfiguration(for: GenerationAttributes.self) { context in
            LockScreenView(context: context)
                .activityBackgroundTint(Color.black.opacity(0.86))
                .activitySystemActionForegroundColor(.white)
                .widgetURL(context.attributes.deepLinkURL)
        } dynamicIsland: { context in
            DynamicIsland {
                DynamicIslandExpandedRegion(.leading) {
                    AvatarBadge(
                        avatarData: context.attributes.avatarData,
                        phase: context.state.phase,
                        size: 34,
                        ringWidth: 2.2,
                        showPhaseIndicator: true
                    )
                    .padding(.leading, 4)
                }
                DynamicIslandExpandedRegion(.trailing) {
                    VStack(alignment: .trailing, spacing: 2) {
                        ElapsedText(context: context)
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white)
                        ExpandedTrailingMetric(state: context.state)
                    }
                    .padding(.trailing, 4)
                }
                DynamicIslandExpandedRegion(.center) {
                    let model = context.attributes.displayModel(liveModel: context.state.liveModel)
                    VStack(spacing: 2) {
                        Text(context.attributes.primaryHeading(liveModel: context.state.liveModel))
                            .font(.subheadline.weight(.semibold))
                            .foregroundStyle(.white)
                            .lineLimit(1)
                        Text(expandedSubtitle(state: context.state, model: model))
                            .font(.caption2.weight(.medium))
                            .foregroundStyle(context.state.phase.tint)
                            .lineLimit(1)
                    }
                }
                DynamicIslandExpandedRegion(.bottom) {
                    VStack(alignment: .leading, spacing: 8) {
                        PipelineProgressBar(phase: context.state.phase, showLabels: false)
                        HStack(alignment: .bottom, spacing: 8) {
                            ExpandedBottomContent(
                                startedAt: context.attributes.startedAt,
                                state: context.state
                            )
                            ActionControl(
                                phase: context.state.phase,
                                jobId: context.attributes.jobId,
                                compact: true
                            )
                        }
                    }
                    .padding(.horizontal, 4)
                    .padding(.top, 2)
                }
            } compactLeading: {
                CompactLeadingView(
                    avatarData: context.attributes.avatarData,
                    phase: context.state.phase
                )
            } compactTrailing: {
                CompactTrailingView(context: context)
            } minimal: {
                CompactLeadingView(
                    avatarData: context.attributes.avatarData,
                    phase: context.state.phase
                )
            }
            .widgetURL(context.attributes.deepLinkURL)
            .keylineTint(context.state.phase.tint)
        }
    }

    private func expandedSubtitle(state: GenerationAttributes.ContentState, model: String) -> String {
        if state.phase == .reconnecting, !state.retryInfo.isEmpty {
            return "재시도 (\(state.retryInfo))" + (model.isEmpty ? "" : " · \(model)")
        }
        if state.phase == .tool, !state.toolName.isEmpty {
            return "도구: \(state.toolName)"
        }
        return state.phase.title + (model.isEmpty ? "" : " · \(model)")
    }
}

// MARK: - Lock Screen View

private struct LockScreenView: View {
    let context: ActivityViewContext<GenerationAttributes>

    var body: some View {
        let state = context.state
        let model = context.attributes.displayModel(liveModel: state.liveModel)

        ZStack(alignment: .top) {
            LinearGradient(
                colors: [state.phase.tint.opacity(0.24), state.phase.tint.opacity(0.04), Color.clear],
                startPoint: .topLeading,
                endPoint: .bottomTrailing
            )
            VStack(alignment: .leading, spacing: 10) {
                // Header: Avatar + Title/Model + Stage Badge + Timer + Action
                HStack(alignment: .center, spacing: 10) {
                    AvatarBadge(
                        avatarData: context.attributes.avatarData,
                        phase: state.phase,
                        size: 38,
                        ringWidth: 2.2,
                        showPhaseIndicator: true
                    )

                    VStack(alignment: .leading, spacing: 3) {
                        HStack(alignment: .center, spacing: 6) {
                            Text(context.attributes.primaryHeading(liveModel: state.liveModel))
                                .font(.headline)
                                .foregroundStyle(.white)
                                .lineLimit(1)
                            StageBadge(phase: state.phase)
                        }
                        if !model.isEmpty && !context.attributes.title.isEmpty {
                            Text(model)
                                .font(.caption)
                                .foregroundStyle(.white.opacity(0.62))
                                .lineLimit(1)
                        }
                    }

                    Spacer(minLength: 4)

                    VStack(alignment: .trailing, spacing: 4) {
                        ElapsedText(context: context)
                            .font(.subheadline.weight(.semibold).monospacedDigit())
                            .foregroundStyle(.white.opacity(0.92))
                    }

                    ActionControl(
                        phase: state.phase,
                        jobId: context.attributes.jobId,
                        compact: false
                    )
                }

                // 4-Stage Pipeline Bar
                PipelineProgressBar(phase: state.phase, showLabels: true)

                // Phase-specific status pill or live preview text
                LockScreenBodyContent(startedAt: context.attributes.startedAt, state: state)

                // Footer Metrics (done phase uses CompletionSummaryRow instead)
                if shouldShowFooter(state: state) {
                    LockScreenMetricsRow(state: state)
                }
            }
            .foregroundStyle(.white)
            .padding(16)
        }
    }

    private func shouldShowFooter(state: GenerationAttributes.ContentState) -> Bool {
        if state.phase == .done {
            return false
        }
        if state.phase == .thinking {
            return state.thoughtChars > 0 || state.effectiveSpeed != nil
        }
        return state.chars > 0 || state.thoughtChars > 0
    }
}

private struct LockScreenBodyContent: View {
    let startedAt: Date
    let state: GenerationAttributes.ContentState

    var body: some View {
        switch state.phase {
        case .thinking:
            VStack(alignment: .leading, spacing: 5) {
                ThinkingStatusPill(state: state)
                if state.showThoughtPreview && !state.thoughtPreview.isEmpty {
                    ThoughtPreviewLine(text: state.thoughtPreview, maxChars: 96)
                } else {
                    Text(state.phase.placeholderMessage)
                        .font(.subheadline)
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(2)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            }
        case .tool:
            VStack(alignment: .leading, spacing: 5) {
                if !state.toolName.isEmpty {
                    ToolStatusPill(toolName: state.toolName)
                }
                Text(state.phase.placeholderMessage)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .reconnecting:
            VStack(alignment: .leading, spacing: 5) {
                if !state.retryInfo.isEmpty {
                    RetryStatusPill(retryInfo: state.retryInfo)
                }
                Text(state.phase.placeholderMessage)
                    .font(.subheadline)
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(2)
                    .frame(maxWidth: .infinity, alignment: .leading)
            }
        case .done:
            VStack(alignment: .leading, spacing: 7) {
                CompletionSummaryRow(startedAt: startedAt, state: state, compact: false)
                PreviewText(state: state, lines: 3)
            }
        default:
            PreviewText(state: state, lines: 3)
        }
    }
}

private struct LockScreenMetricsRow: View {
    let state: GenerationAttributes.ContentState

    var body: some View {
        HStack(spacing: 8) {
            if state.thoughtChars > 0 && state.phase != .thinking {
                HStack(spacing: 4) {
                    Image(systemName: "brain")
                        .font(.system(size: 10, weight: .semibold))
                    Text("추론 \(state.thoughtChars.formatted())\(state.unitSuffix)")
                        .font(.caption2.weight(.medium).monospacedDigit())
                }
                .foregroundStyle(Color.pocketRisuAmber)
                .padding(.horizontal, 7)
                .padding(.vertical, 2.5)
                .background(Color.pocketRisuAmber.opacity(0.16), in: Capsule())
            }

            Spacer(minLength: 4)

            if state.phase == .thinking {
                let parts = thinkingMetricParts(state: state)
                if !parts.isEmpty {
                    Text(parts)
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .foregroundStyle(Color.pocketRisuAmber.opacity(0.95))
                }
            } else if state.chars > 0 {
                let speedText: String = {
                    guard state.phase == .writing || state.speed != nil,
                          let spd = state.effectiveSpeed else { return "" }
                    return " · \(spd.formatted())\(state.speedSuffix)"
                }()
                Text("\(state.chars.formatted())\(state.unitSuffix)\(speedText)")
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.72))
            }
        }
    }

    private func thinkingMetricParts(state: GenerationAttributes.ContentState) -> String {
        var parts: [String] = []
        if state.thoughtChars > 0 {
            parts.append("\(state.thoughtChars.formatted())\(state.unitSuffix)")
        }
        if let spd = state.effectiveSpeed {
            parts.append("\(spd.formatted())\(state.speedSuffix)")
        }
        return parts.joined(separator: " · ")
    }
}

// MARK: - Dynamic Island Components

private struct CompactLeadingView: View {
    let avatarData: Data?
    let phase: GenerationAttributes.ContentState.Phase

    var body: some View {
        if let data = avatarData, let uiImage = UIImage(data: data) {
            Image(uiImage: uiImage)
                .resizable()
                .scaledToFill()
                .frame(width: 20, height: 20)
                .clipShape(Circle())
                .overlay(
                    Circle()
                        .stroke(phase.tint, lineWidth: 1.5)
                )
        } else {
            PhaseIcon(phase: phase)
        }
    }
}

private struct CompactTrailingView: View {
    let context: ActivityViewContext<GenerationAttributes>

    var body: some View {
        let state = context.state
        if state.isFinished {
            Text(state.phase.short)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(state.phase.tint)
        } else if state.phase == .thinking && state.thoughtChars > 0 {
            Text("\(CompactFormatter.count(state.thoughtChars))\(state.unitSuffix)")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color.pocketRisuAmber)
                .contentTransition(.numericText())
                .lineLimit(1)
        } else if state.phase == .tool {
            Text(state.phase.short)
                .font(.caption2.weight(.semibold))
                .foregroundStyle(Color.pocketRisuViolet)
                .lineLimit(1)
        } else if state.phase == .writing && state.chars > 0 {
            Text("\(CompactFormatter.count(state.chars))\(state.unitSuffix)")
                .font(.caption2.weight(.semibold).monospacedDigit())
                .foregroundStyle(Color.pocketRisuEmerald)
                .contentTransition(.numericText())
                .lineLimit(1)
        } else {
            ElapsedText(context: context)
                .font(.caption2.monospacedDigit())
                .frame(maxWidth: 44)
        }
    }
}

private struct ExpandedTrailingMetric: View {
    let state: GenerationAttributes.ContentState

    var body: some View {
        if state.phase == .thinking && state.thoughtChars > 0 {
            Text("\(state.thoughtChars.formatted())\(state.unitSuffix)")
                .font(.caption2.weight(.medium).monospacedDigit())
                .foregroundStyle(Color.pocketRisuAmber)
                .contentTransition(.numericText())
                .lineLimit(1)
        } else if state.chars > 0 {
            Text("\(state.chars.formatted())\(state.unitSuffix)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(.secondary)
                .contentTransition(.numericText())
                .lineLimit(1)
        } else if let spd = state.effectiveSpeed, !state.isFinished {
            Text("\(spd)\(state.speedSuffix)")
                .font(.caption2.monospacedDigit())
                .foregroundStyle(state.phase.tint)
                .lineLimit(1)
        }
    }
}

private struct ExpandedBottomContent: View {
    let startedAt: Date
    let state: GenerationAttributes.ContentState

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            switch state.phase {
            case .thinking:
                ThinkingStatusPill(state: state)
                if state.showThoughtPreview && !state.thoughtPreview.isEmpty {
                    ThoughtPreviewLine(text: state.thoughtPreview, maxChars: 72)
                } else {
                    Text(state.phase.placeholderMessage)
                        .font(.caption)
                        .foregroundStyle(.white.opacity(0.68))
                        .lineLimit(1)
                        .frame(maxWidth: .infinity, alignment: .leading)
                }
            case .tool:
                if !state.toolName.isEmpty {
                    ToolStatusPill(toolName: state.toolName)
                }
                Text(state.phase.placeholderMessage)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .reconnecting:
                if !state.retryInfo.isEmpty {
                    RetryStatusPill(retryInfo: state.retryInfo)
                }
                Text(state.phase.placeholderMessage)
                    .font(.caption)
                    .foregroundStyle(.white.opacity(0.68))
                    .lineLimit(1)
                    .frame(maxWidth: .infinity, alignment: .leading)
            case .done:
                PreviewText(state: state, lines: 2)
                CompletionSummaryRow(startedAt: startedAt, state: state, compact: true)
            default:
                PreviewText(state: state, lines: 2)
                if state.chars > 0, (state.effectiveSpeed != nil || state.thoughtChars > 0) {
                    HStack(spacing: 6) {
                        if state.thoughtChars > 0 {
                            Text("추론 \(state.thoughtChars.formatted())\(state.unitSuffix)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(Color.pocketRisuAmber.opacity(0.9))
                        }
                        if let spd = state.effectiveSpeed, state.phase == .writing || state.speed != nil {
                            Text("\(spd.formatted())\(state.speedSuffix)")
                                .font(.caption2.monospacedDigit())
                                .foregroundStyle(state.phase.tint.opacity(0.9))
                        }
                    }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct ThoughtPreviewLine: View {
    let text: String
    let maxChars: Int

    var body: some View {
        let collapsed = text
            .replacingOccurrences(of: "\\s*\\n\\s*", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        let clipped = collapsed.count > maxChars
            ? "…" + String(collapsed.suffix(maxChars - 1))
            : collapsed
        HStack(spacing: 6) {
            Capsule()
                .fill(Color.pocketRisuAmber.opacity(0.65))
                .frame(width: 2.5, height: 13)
            Text(clipped)
                .font(.caption.italic())
                .foregroundStyle(Color.pocketRisuAmber.opacity(0.90))
                .lineLimit(1)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }
}

private struct CompletionSummaryRow: View {
    let startedAt: Date
    let state: GenerationAttributes.ContentState
    let compact: Bool

    private var elapsedSeconds: TimeInterval {
        let end = state.endedAt ?? Date()
        return max(0, end.timeIntervalSince(startedAt))
    }

    var body: some View {
        HStack(spacing: compact ? 6 : 7) {
            // Total elapsed duration badge
            HStack(spacing: 3) {
                Image(systemName: "clock")
                    .font(.system(size: compact ? 8.5 : 9.5, weight: .semibold))
                Text(CompactFormatter.duration(elapsedSeconds))
                    .font(.caption2.weight(.semibold).monospacedDigit())
                    .lineLimit(1)
            }
            .foregroundStyle(Color.pocketRisuDone)
            .padding(.horizontal, compact ? 6 : 7)
            .padding(.vertical, 2.5)
            .background(Color.pocketRisuDone.opacity(0.16), in: Capsule())

            // Thinking count badge (when reasoning occurred)
            if state.thoughtChars > 0 {
                HStack(spacing: 3) {
                    Image(systemName: "brain")
                        .font(.system(size: compact ? 8.5 : 9.5, weight: .semibold))
                    Text("추론 \(CompactFormatter.count(state.thoughtChars))\(state.unitSuffix)")
                        .font(.caption2.weight(.medium).monospacedDigit())
                        .lineLimit(1)
                }
                .foregroundStyle(Color.pocketRisuAmber)
                .padding(.horizontal, compact ? 6 : 7)
                .padding(.vertical, 2.5)
                .background(Color.pocketRisuAmber.opacity(0.16), in: Capsule())
            }

            if !compact {
                Spacer(minLength: 2)
            }

            // Output count + average speed
            if state.chars > 0 {
                let speedText: String = {
                    guard let spd = state.effectiveSpeed else { return "" }
                    return " · \(spd.formatted())\(state.speedSuffix)"
                }()
                Text("\(CompactFormatter.count(state.chars))\(state.unitSuffix)\(speedText)")
                    .font(.caption2.weight(.medium).monospacedDigit())
                    .foregroundStyle(.white.opacity(0.80))
                    .lineLimit(1)
            }
        }
    }
}

// MARK: - Shared UI Components

private struct AvatarBadge: View {
    let avatarData: Data?
    let phase: GenerationAttributes.ContentState.Phase
    let size: CGFloat
    let ringWidth: CGFloat
    var showPhaseIndicator: Bool = false

    var body: some View {
        ZStack(alignment: .bottomTrailing) {
            ZStack {
                if !phase.isTerminal {
                    Circle()
                        .stroke(phase.tint.opacity(0.28), lineWidth: ringWidth + 2.5)
                        .frame(width: size + 2, height: size + 2)
                }
                if let data = avatarData, let uiImage = UIImage(data: data) {
                    Image(uiImage: uiImage)
                        .resizable()
                        .scaledToFill()
                        .frame(width: size, height: size)
                        .clipShape(Circle())
                        .overlay(
                            Circle()
                                .stroke(phase.tint, lineWidth: ringWidth)
                        )
                } else {
                    Circle()
                        .fill(phase.tint.opacity(0.18))
                        .frame(width: size, height: size)
                        .overlay(
                            Circle()
                                .stroke(phase.tint.opacity(0.8), lineWidth: ringWidth)
                        )
                        .overlay(
                            PhaseIcon(phase: phase)
                                .font(.system(size: size * 0.44, weight: .semibold))
                        )
                }
            }

            if showPhaseIndicator && avatarData != nil {
                ZStack {
                    Circle()
                        .fill(Color.black)
                        .frame(width: 15, height: 15)
                    PhaseIcon(phase: phase)
                        .font(.system(size: 8.5, weight: .bold))
                }
                .offset(x: 2, y: 2)
            }
        }
        .frame(width: size + 4, height: size + 4)
    }
}

private struct PipelineProgressBar: View {
    let phase: GenerationAttributes.ContentState.Phase
    let showLabels: Bool

    private var stage3Label: String {
        switch phase {
        case .thinking: return "추론"
        case .tool: return "도구"
        default: return "생성"
        }
    }

    private var stageLabels: [String] {
        ["준비", "메모리", stage3Label, "후처리"]
    }

    var body: some View {
        let activeIdx = phase.pipelineIndex
        VStack(alignment: .leading, spacing: 4) {
            HStack(spacing: 5) {
                ForEach(0..<4, id: \.self) { idx in
                    let active = isActiveSegment(index: idx, activeIndex: activeIdx)
                    Capsule()
                        .fill(segmentFill(index: idx, activeIndex: activeIdx))
                        .frame(height: active ? 5 : 4)
                        .shadow(
                            color: active ? phase.tint.opacity(0.80) : .clear,
                            radius: active ? 5 : 0,
                            x: 0,
                            y: 0
                        )
                }
            }
            .animation(.easeInOut(duration: 0.35), value: phase)

            if showLabels {
                HStack(spacing: 5) {
                    ForEach(0..<4, id: \.self) { idx in
                        let active = isActiveSegment(index: idx, activeIndex: activeIdx)
                        HStack(spacing: 3) {
                            if active {
                                Image(systemName: "circle.fill")
                                    .font(.system(size: 4.5))
                                    .foregroundStyle(phase.tint)
                                    .symbolEffect(.pulse, isActive: true)
                            }
                            Text(stageLabels[idx])
                                .font(.system(size: 9.5, weight: active ? .semibold : .regular))
                                .foregroundStyle(labelColor(index: idx, activeIndex: activeIdx))
                                .lineLimit(1)
                        }
                        .frame(maxWidth: .infinity, alignment: .center)
                    }
                }
                .animation(.easeInOut(duration: 0.30), value: phase)
            }
        }
    }

    private func isActiveSegment(index: Int, activeIndex: Int) -> Bool {
        !phase.isTerminal && index == activeIndex
    }

    private func segmentFill(index: Int, activeIndex: Int) -> AnyShapeStyle {
        if isActiveSegment(index: index, activeIndex: activeIndex) {
            return AnyShapeStyle(
                LinearGradient(
                    colors: [phase.tint.opacity(0.78), phase.tint, Color.white.opacity(0.85)],
                    startPoint: .leading,
                    endPoint: .trailing
                )
            )
        }
        return AnyShapeStyle(segmentColor(index: index, activeIndex: activeIndex))
    }

    private func segmentColor(index: Int, activeIndex: Int) -> Color {
        switch phase {
        case .done:
            return Color.pocketRisuDone.opacity(0.85)
        case .failed:
            return index <= activeIndex ? Color.pocketRisuFail.opacity(index == activeIndex ? 0.95 : 0.35) : Color.white.opacity(0.14)
        case .stopped:
            return index <= activeIndex ? Color.gray.opacity(0.55) : Color.white.opacity(0.14)
        default:
            if index < activeIndex {
                return phase.tint.opacity(0.40)
            } else if index == activeIndex {
                return phase.tint
            } else {
                return Color.white.opacity(0.14)
            }
        }
    }

    private func labelColor(index: Int, activeIndex: Int) -> Color {
        switch phase {
        case .done:
            return Color.pocketRisuDone.opacity(0.85)
        case .failed:
            return index == activeIndex ? Color.pocketRisuFail : Color.white.opacity(0.38)
        case .stopped:
            return Color.white.opacity(0.42)
        default:
            if index == activeIndex {
                return phase.tint
            } else if index < activeIndex {
                return Color.white.opacity(0.58)
            } else {
                return Color.white.opacity(0.32)
            }
        }
    }
}

private struct ActionControl: View {
    let phase: GenerationAttributes.ContentState.Phase
    let jobId: String
    let compact: Bool

    var body: some View {
        if !phase.isTerminal {
            Button(intent: StopGenerationIntent(jobId: jobId)) {
                Image(systemName: "stop.fill")
                    .font(compact ? .caption.weight(.semibold) : .caption2.weight(.bold))
                    .foregroundStyle(.white)
                    .padding(compact ? 8 : 7)
                    .background(Color.white.opacity(0.16), in: Circle())
            }
            .buttonStyle(.plain)
        } else if phase == .done {
            Button(intent: RerollGenerationIntent(jobId: jobId)) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2.weight(.bold))
                    Text("리롤")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.pocketRisuDone.opacity(0.28), in: Capsule())
                .overlay(
                    Capsule().stroke(Color.pocketRisuDone.opacity(0.55), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
        } else if phase == .failed {
            Button(intent: RerollGenerationIntent(jobId: jobId)) {
                HStack(spacing: 4) {
                    Image(systemName: "arrow.clockwise")
                        .font(.caption2.weight(.bold))
                    Text("재시도")
                        .font(.caption2.weight(.semibold))
                }
                .foregroundStyle(.white)
                .padding(.horizontal, 9)
                .padding(.vertical, 6)
                .background(Color.pocketRisuFail.opacity(0.30), in: Capsule())
                .overlay(
                    Capsule().stroke(Color.pocketRisuFail.opacity(0.60), lineWidth: 1)
                )
            }
            .buttonStyle(.plain)
        }
    }
}

private struct ThinkingStatusPill: View {
    let state: GenerationAttributes.ContentState

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "brain")
                .font(.caption2.weight(.semibold))
                .symbolEffect(.pulse, isActive: true)
            Text(labelText)
                .font(.caption.weight(.semibold).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(Color.pocketRisuAmber)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(Color.pocketRisuAmber.opacity(0.16), in: Capsule())
    }

    private var labelText: String {
        var parts = ["추론중"]
        if state.thoughtChars > 0 {
            parts.append("\(state.thoughtChars.formatted())\(state.unitSuffix)")
        }
        if let spd = state.effectiveSpeed {
            parts.append("\(spd.formatted())\(state.speedSuffix)")
        }
        return parts.joined(separator: " · ")
    }
}

private struct ToolStatusPill: View {
    let toolName: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "wrench.and.screwdriver.fill")
                .font(.caption2.weight(.semibold))
                .symbolEffect(.pulse, isActive: true)
            Text("도구: \(toolName)")
                .font(.caption.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(Color.pocketRisuViolet)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(Color.pocketRisuViolet.opacity(0.18), in: Capsule())
    }
}

private struct RetryStatusPill: View {
    let retryInfo: String

    var body: some View {
        HStack(spacing: 5) {
            Image(systemName: "arrow.triangle.2.circlepath")
                .font(.caption2.weight(.semibold))
                .symbolEffect(.pulse, isActive: true)
            Text("재시도 (\(retryInfo))")
                .font(.caption.weight(.semibold).monospacedDigit())
                .lineLimit(1)
        }
        .foregroundStyle(Color.pocketRisuBlue)
        .padding(.horizontal, 8)
        .padding(.vertical, 3.5)
        .background(Color.pocketRisuBlue.opacity(0.18), in: Capsule())
    }
}

private struct StageBadge: View {
    let phase: GenerationAttributes.ContentState.Phase

    var body: some View {
        HStack(spacing: 4) {
            PhaseIcon(phase: phase)
                .font(.system(size: 10, weight: .semibold))
            Text(phase.title)
                .font(.caption2.weight(.semibold))
                .lineLimit(1)
        }
        .foregroundStyle(phase.tint)
        .padding(.horizontal, 7)
        .padding(.vertical, 3)
        .background(phase.tint.opacity(0.18), in: Capsule())
    }
}

private struct PhaseIcon: View {
    let phase: GenerationAttributes.ContentState.Phase

    var body: some View {
        Group {
            switch phase {
            case .preparing: Image(systemName: "doc.text.magnifyingglass")
            case .memory: Image(systemName: "square.stack.3d.up")
            case .waiting: Image(systemName: "ellipsis.bubble")
            case .thinking: Image(systemName: "brain")
            case .tool: Image(systemName: "wrench.and.screwdriver.fill")
            case .writing: Image(systemName: "text.bubble")
            case .extras: Image(systemName: "wand.and.stars")
            case .reconnecting: Image(systemName: "arrow.clockwise")
            case .done: Image(systemName: "checkmark.circle.fill")
            case .failed: Image(systemName: "exclamationmark.triangle.fill")
            case .stopped: Image(systemName: "stop.circle.fill")
            }
        }
        .foregroundStyle(phase.tint)
        .symbolEffect(.pulse, isActive: !phase.isTerminal)
    }
}

/// Counts up by itself on the device: it keeps moving even when the app is
/// frozen and cannot send updates.
private struct ElapsedText: View {
    let context: ActivityViewContext<GenerationAttributes>

    var body: some View {
        if let end = context.state.endedAt {
            Text(Duration.seconds(max(0, end.timeIntervalSince(context.attributes.startedAt)))
                .formatted(.time(pattern: .minuteSecond)))
        } else {
            Text(timerInterval: context.attributes.startedAt...Date.distantFuture, countsDown: false)
                .multilineTextAlignment(.trailing)
        }
    }
}

private struct PreviewText: View {
    let state: GenerationAttributes.ContentState
    let lines: Int

    var body: some View {
        let collapsed = state.preview
            .replacingOccurrences(of: "\\s*\\n\\s*", with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespacesAndNewlines)
        // SwiftUI's .truncationMode(.head) is unreliable on multi-line Text, so
        // trim to the newest ~120 characters ourselves.
        let text = collapsed.count > 120 ? "…" + String(collapsed.suffix(119)) : collapsed
        let showPreview = (state.phase == .writing || state.phase == .extras || state.isFinished) && !text.isEmpty
        if showPreview {
            Text(text)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.90))
                .lineLimit(lines)
                .frame(maxWidth: .infinity, alignment: .leading)
        } else if !state.isFinished {
            Text(state.phase.placeholderMessage)
                .font(.subheadline)
                .foregroundStyle(.white.opacity(0.62))
                .lineLimit(lines)
                .frame(maxWidth: .infinity, alignment: .leading)
        }
    }
}

// MARK: - Formatting & Palette Helpers

private enum CompactFormatter {
    static func count(_ value: Int) -> String {
        if value >= 10_000 {
            return String(format: "%.1fk", Double(value) / 1000.0)
        }
        return value.formatted()
    }

    static func duration(_ seconds: TimeInterval) -> String {
        let total = max(0, Int(seconds.rounded()))
        let mins = total / 60
        let secs = total % 60
        if mins > 0 {
            return "\(mins)분 \(secs)초"
        }
        return "\(secs)초"
    }
}

private extension Color {
    // Unified Bridge v2 phase palette (matches Android Live Updates & ADR 0001)
    static let pocketRisuBlue = Color(red: 0.376, green: 0.647, blue: 0.980)    // #60A5FA
    static let pocketRisuRose = Color(red: 0.859, green: 0.153, blue: 0.467)    // #DB2777
    static let pocketRisuAmber = Color(red: 0.965, green: 0.678, blue: 0.333)   // #F6AD55
    static let pocketRisuViolet = Color(red: 0.655, green: 0.545, blue: 0.980)  // #A78BFA
    static let pocketRisuEmerald = Color(red: 0.204, green: 0.827, blue: 0.600) // #34D399
    static let pocketRisuPurple = Color(red: 0.545, green: 0.361, blue: 0.965)  // #8B5CF6
    static let pocketRisuDone = Color(red: 0.133, green: 0.773, blue: 0.369)    // #22C55E
    static let pocketRisuFail = Color(red: 0.937, green: 0.267, blue: 0.267)    // #EF4444
}

private extension GenerationAttributes {
    func displayModel(liveModel: String) -> String {
        let live = liveModel.trimmingCharacters(in: .whitespacesAndNewlines)
        return live.isEmpty ? model : live
    }

    func primaryHeading(liveModel: String) -> String {
        if !title.isEmpty { return title }
        let resolvedModel = displayModel(liveModel: liveModel)
        if !resolvedModel.isEmpty { return resolvedModel }
        return "PocketRisu"
    }

    var deepLinkURL: URL? {
        var comps = URLComponents()
        comps.scheme = "pocketrisu"
        comps.host = "open"
        comps.queryItems = [URLQueryItem(name: "jobId", value: jobId)]
        return comps.url
    }
}

private extension GenerationAttributes.ContentState.Phase {
    var isTerminal: Bool { self == .done || self == .failed || self == .stopped }

    /// 0: Prepare, 1: Memory, 2: Think/Tool/Write, 3: Post-process
    var pipelineIndex: Int {
        switch self {
        case .preparing: 0
        case .memory: 1
        case .waiting, .thinking, .tool, .writing, .reconnecting: 2
        case .extras, .done: 3
        case .failed, .stopped: 2
        }
    }

    var title: String {
        switch self {
        case .preparing: "준비 중"
        case .memory: "메모리 처리"
        case .waiting: "응답 대기"
        case .thinking: "추론중"
        case .tool: "도구 호출"
        case .writing: "응답 생성중"
        case .extras: "후처리 중"
        case .reconnecting: "재연결 중"
        case .done: "응답 완료"
        case .failed: "생성 실패"
        case .stopped: "중지됨"
        }
    }

    var placeholderMessage: String {
        switch self {
        case .preparing: "프롬프트와 로어북을 준비하는 중이에요…"
        case .memory: "메모리(기억)를 정리하는 중이에요…"
        case .thinking: "모델이 깊게 추론하는 중이에요…"
        case .tool: "외부 도구를 실행하고 결과를 기다리는 중이에요…"
        case .extras: "Lightboard 후처리를 진행하는 중이에요…"
        case .reconnecting: "연결을 다시 시도하는 중이에요…"
        default: "응답을 기다리는 중이에요…"
        }
    }

    var short: String {
        switch self {
        case .thinking: "추론"
        case .tool: "도구"
        case .writing: "생성"
        case .done: "완료"
        case .failed: "실패"
        case .stopped: "중지"
        default: ""
        }
    }

    var tint: Color {
        switch self {
        case .preparing, .reconnecting: .pocketRisuBlue
        case .memory: .pocketRisuRose
        case .thinking: .pocketRisuAmber
        case .tool: .pocketRisuViolet
        case .waiting, .writing: .pocketRisuEmerald
        case .extras: .pocketRisuPurple
        case .done: .pocketRisuDone
        case .failed: .pocketRisuFail
        case .stopped: .gray
        }
    }
}
