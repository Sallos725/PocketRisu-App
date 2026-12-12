import ActivityKit
import AppIntents
import Foundation

extension Notification.Name {
    static let pocketRisuStopRequested = Notification.Name("com.pocketrisu.app.stopRequested")
    static let pocketRisuRerollRequested = Notification.Name("com.pocketrisu.app.rerollRequested")
}

/// Interactive Live Activity button intent (iOS 17+): executes in the host app
/// process without opening the app or requiring App Groups.
struct StopGenerationIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "응답 생성 중지"
    static var description = IntentDescription("진행 중인 AI 응답 생성을 중지합니다.")

    @Parameter(title: "Job ID")
    var jobId: String

    init() { self.jobId = "" }
    init(jobId: String) { self.jobId = jobId }

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            NotificationCenter.default.post(
                name: .pocketRisuStopRequested,
                object: nil,
                userInfo: ["jobId": jobId]
            )
        }
        return .result()
    }
}

/// Interactive Live Activity button intent (iOS 17+): requests reroll / retry
/// for a completed or failed generation directly from the Lock Screen or Dynamic Island.
struct RerollGenerationIntent: LiveActivityIntent {
    static var title: LocalizedStringResource = "다시 생성"
    static var description = IntentDescription("AI 응답을 다시 생성하거나 재시도합니다.")

    @Parameter(title: "Job ID")
    var jobId: String

    init() { self.jobId = "" }
    init(jobId: String) { self.jobId = jobId }

    func perform() async throws -> some IntentResult {
        await MainActor.run {
            NotificationCenter.default.post(
                name: .pocketRisuRerollRequested,
                object: nil,
                userInfo: ["jobId": jobId]
            )
        }
        return .result()
    }
}

/// One Live Activity per chat generation (one server model job).
/// Shared by the app (which starts and updates it) and the widget (which draws it).
struct GenerationAttributes: ActivityAttributes {
    struct ContentState: Codable, Hashable {
        enum Phase: String, Codable, Hashable {
            /// Stage 1 (#60A5FA blue): prompt / lorebook preparation.
            case preparing
            /// Stage 2 (#DB2777 rose/red): memory processing (HypaV3).
            case memory
            /// Stage 3 (#34D399 emerald): model request created, no answer bytes yet.
            case waiting
            /// Stage 3 (#F6AD55 amber): reasoning/thought deltas arriving.
            case thinking
            /// Stage 3 (#A78BFA violet): tool / function call in progress.
            case tool
            /// Stage 3 (#34D399 emerald): answer text is arriving.
            case writing
            /// Stage 4 (#8B5CF6 purple): post-processing (Lightboard modules, scripts).
            case extras
            /// Web process died in the background or upstream is retrying / reconnecting.
            case reconnecting
            case done
            case failed
            case stopped
        }

        var phase: Phase
        /// Characters (or tokens when `countUnit == "tokens"`) of answer text received so far.
        var chars: Int
        /// Approximate generation speed in characters/sec while writing.
        var charsPerSec: Int?
        /// Tail of the answer text (kept short: the whole payload must stay under 4 KB).
        var preview: String
        var endedAt: Date?
        /// Characters/tokens of reasoning/thought content received so far.
        var thoughtChars: Int
        /// Counter unit: `"chars"` or `"tokens"`.
        var countUnit: String
        /// Optional speed override reported by Provider Manager (chars/sec or tokens/sec).
        var speed: Int?
        /// Active tool / function name when `phase == .tool`.
        var toolName: String
        /// Retry / reconnect counter (e.g. `"2/3"`) when `phase == .reconnecting`.
        var retryInfo: String
        /// Actual routed model reported live by Provider Manager (overrides `attributes.model`).
        var liveModel: String
        /// Latest 1-line reasoning snippet shown during `.thinking` (clipped to 120 chars).
        var thoughtPreview: String
        /// User preference for showing the 1-line reasoning preview during `.thinking`.
        var showThoughtPreview: Bool

        init(
            phase: Phase,
            chars: Int,
            charsPerSec: Int? = nil,
            preview: String = "",
            endedAt: Date? = nil,
            thoughtChars: Int = 0,
            countUnit: String = "chars",
            speed: Int? = nil,
            toolName: String = "",
            retryInfo: String = "",
            liveModel: String = "",
            thoughtPreview: String = "",
            showThoughtPreview: Bool = true
        ) {
            self.phase = phase
            self.chars = chars
            self.charsPerSec = charsPerSec
            self.preview = preview
            self.endedAt = endedAt
            self.thoughtChars = thoughtChars
            self.countUnit = countUnit
            self.speed = speed
            self.toolName = toolName
            self.retryInfo = retryInfo
            self.liveModel = liveModel
            self.thoughtPreview = thoughtPreview
            self.showThoughtPreview = showThoughtPreview
        }

        private enum CodingKeys: String, CodingKey {
            case phase, chars, charsPerSec, preview, endedAt
            case thoughtChars, countUnit, speed, toolName, retryInfo, liveModel
            case thoughtPreview, showThoughtPreview
        }

        init(from decoder: Decoder) throws {
            let c = try decoder.container(keyedBy: CodingKeys.self)
            self.phase = try c.decodeIfPresent(Phase.self, forKey: .phase) ?? .waiting
            self.chars = try c.decodeIfPresent(Int.self, forKey: .chars) ?? 0
            self.charsPerSec = try c.decodeIfPresent(Int.self, forKey: .charsPerSec)
            self.preview = try c.decodeIfPresent(String.self, forKey: .preview) ?? ""
            self.endedAt = try c.decodeIfPresent(Date.self, forKey: .endedAt)
            self.thoughtChars = try c.decodeIfPresent(Int.self, forKey: .thoughtChars) ?? 0
            self.countUnit = try c.decodeIfPresent(String.self, forKey: .countUnit) ?? "chars"
            self.speed = try c.decodeIfPresent(Int.self, forKey: .speed)
            self.toolName = try c.decodeIfPresent(String.self, forKey: .toolName) ?? ""
            self.retryInfo = try c.decodeIfPresent(String.self, forKey: .retryInfo) ?? ""
            self.liveModel = try c.decodeIfPresent(String.self, forKey: .liveModel) ?? ""
            self.thoughtPreview = try c.decodeIfPresent(String.self, forKey: .thoughtPreview) ?? ""
            self.showThoughtPreview = try c.decodeIfPresent(Bool.self, forKey: .showThoughtPreview) ?? true
        }

        var isFinished: Bool {
            phase == .done || phase == .failed || phase == .stopped
        }

        var isTokenUnit: Bool {
            countUnit == "tokens"
        }

        var unitSuffix: String {
            isTokenUnit ? "t" : "자"
        }

        var speedSuffix: String {
            isTokenUnit ? "t/s" : "자/초"
        }

        var effectiveSpeed: Int? {
            if let speed, speed > 0 { return speed }
            if let charsPerSec, charsPerSec > 0 { return charsPerSec }
            return nil
        }
    }

    /// Job identifier (`chat:<chatKey>` or legacy server job id) for deep-link, stop & reroll.
    var jobId: String
    /// Character the answer is for (empty when unknown).
    var title: String
    /// Model / preset label the generation runs on.
    var model: String
    var startedAt: Date
    /// Compact 48×48 JPEG thumbnail (≤ 1800 bytes) so no App Group is needed.
    var avatarData: Data?

    init(
        jobId: String,
        title: String,
        model: String,
        startedAt: Date,
        avatarData: Data? = nil
    ) {
        self.jobId = jobId
        self.title = title
        self.model = model
        self.startedAt = startedAt
        self.avatarData = avatarData
    }
}
