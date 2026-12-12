import AppIntents
import SwiftUI
import WidgetKit

// MARK: - AppIntent Configuration (Zero App Groups — Free Apple ID compatible)

struct SelectPocketRisuServerIntent: WidgetConfigurationIntent {
    static var title: LocalizedStringResource = "PocketRisu 서버 설정"
    static var description = IntentDescription("최근 채팅을 불러올 PocketRisu 서버 주소를 설정합니다.")

    @Parameter(title: "서버 주소", default: "")
    var serverURL: String

    @Parameter(title: "인증 토큰 (선택)", default: "")
    var authToken: String

    init() {}

    init(serverURL: String, authToken: String = "") {
        self.serverURL = serverURL
        self.authToken = authToken
    }
}

// MARK: - Data Model

struct RecentChatItem: Codable, Hashable, Identifiable {
    let chaId: String
    let chatId: String
    let name: String
    let chatName: String
    let lastInteraction: Double

    var id: String {
        let key = "\(chaId)::\(chatId)"
        return key == "::" ? name : key
    }

    init(chaId: String, chatId: String, name: String, chatName: String, lastInteraction: Double) {
        self.chaId = chaId
        self.chatId = chatId
        self.name = name
        self.chatName = chatName
        self.lastInteraction = lastInteraction
    }

    private enum CodingKeys: String, CodingKey {
        case chaId, chatId, name, chatName, lastInteraction
    }

    init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        self.chaId = try c.decodeIfPresent(String.self, forKey: .chaId) ?? ""
        self.chatId = try c.decodeIfPresent(String.self, forKey: .chatId) ?? ""
        let rawName = try c.decodeIfPresent(String.self, forKey: .name) ?? ""
        self.name = rawName.isEmpty ? "이름 없음" : rawName
        self.chatName = try c.decodeIfPresent(String.self, forKey: .chatName) ?? ""
        self.lastInteraction = try c.decodeIfPresent(Double.self, forKey: .lastInteraction) ?? 0
    }

    var deepLinkURL: URL {
        var comps = URLComponents()
        comps.scheme = "pocketrisu"
        comps.host = "open-char"
        var query: [URLQueryItem] = []
        if !chaId.isEmpty { query.append(URLQueryItem(name: "chaId", value: chaId)) }
        if !chatId.isEmpty { query.append(URLQueryItem(name: "chatId", value: chatId)) }
        comps.queryItems = query.isEmpty ? nil : query
        return comps.url ?? URL(string: "pocketrisu://open-char")!
    }

    var interactionDate: Date? {
        guard lastInteraction > 0 else { return nil }
        let seconds = lastInteraction > 1_000_000_000_000 ? (lastInteraction / 1000.0) : lastInteraction
        return Date(timeIntervalSince1970: seconds)
    }

    var monogram: String {
        let trimmed = name.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let first = trimmed.first else { return "R" }
        return String(first).uppercased()
    }
}

private struct RecentChatsResponse: Decodable {
    let generatedAt: Double?
    let items: [RecentChatItem]
}

struct RecentChatsEntry: TimelineEntry {
    enum Status: Equatable {
        case unconfigured
        case loaded
        case authRequired
        case error(String)
    }

    let date: Date
    let serverHost: String
    let items: [RecentChatItem]
    let status: Status

    static var sample: RecentChatsEntry {
        let nowMs = Date().timeIntervalSince1970 * 1000
        return RecentChatsEntry(
            date: Date(),
            serverHost: "risu.example.com",
            items: [
                RecentChatItem(chaId: "sample-1", chatId: "chat-1", name: "세라", chatName: "에피소드 12", lastInteraction: nowMs - 120_000),
                RecentChatItem(chaId: "sample-2", chatId: "chat-2", name: "루나", chatName: "밤하늘 대화", lastInteraction: nowMs - 1_800_000),
                RecentChatItem(chaId: "sample-3", chatId: "chat-3", name: "아린", chatName: "모험의 시작", lastInteraction: nowMs - 7_200_000),
                RecentChatItem(chaId: "sample-4", chatId: "chat-4", name: "노아", chatName: "기본 채팅", lastInteraction: nowMs - 86_400_000),
            ],
            status: .loaded
        )
    }
}

// MARK: - Timeline Provider

struct RecentChatsProvider: AppIntentTimelineProvider {
    typealias Entry = RecentChatsEntry
    typealias Intent = SelectPocketRisuServerIntent

    func placeholder(in context: Context) -> RecentChatsEntry {
        .sample
    }

    func snapshot(for configuration: SelectPocketRisuServerIntent, in context: Context) async -> RecentChatsEntry {
        let trimmed = configuration.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        if context.isPreview && trimmed.isEmpty {
            return .sample
        }
        return await fetchEntry(for: configuration)
    }

    func timeline(for configuration: SelectPocketRisuServerIntent, in context: Context) async -> Timeline<RecentChatsEntry> {
        let entry = await fetchEntry(for: configuration)
        let nextRefresh = Calendar.current.date(byAdding: .minute, value: 15, to: Date())
            ?? Date().addingTimeInterval(15 * 60)
        return Timeline(entries: [entry], policy: .after(nextRefresh))
    }

    private func fetchEntry(for configuration: SelectPocketRisuServerIntent) async -> RecentChatsEntry {
        let now = Date()
        let rawServer = configuration.serverURL.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !rawServer.isEmpty else {
            return RecentChatsEntry(date: now, serverHost: "", items: [], status: .unconfigured)
        }
        guard let target = Self.buildEndpointURL(from: rawServer) else {
            return RecentChatsEntry(date: now, serverHost: "", items: [], status: .error("서버 주소 형식을 확인해 주세요"))
        }

        var request = URLRequest(url: target.url)
        request.httpMethod = "GET"
        request.timeoutInterval = 8
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        let token = configuration.authToken.trimmingCharacters(in: .whitespacesAndNewlines)
        if !token.isEmpty {
            request.setValue(token, forHTTPHeaderField: "risu-auth")
        }

        let sessionConfig = URLSessionConfiguration.ephemeral
        sessionConfig.timeoutIntervalForRequest = 8
        sessionConfig.timeoutIntervalForResource = 10
        let session = URLSession(configuration: sessionConfig)
        defer { session.finishTasksAndInvalidate() }

        do {
            let (data, response) = try await session.data(for: request)
            guard let http = response as? HTTPURLResponse else {
                return RecentChatsEntry(date: now, serverHost: target.host, items: [], status: .error("서버 응답을 읽을 수 없습니다"))
            }
            if http.statusCode == 401 || http.statusCode == 403 {
                return RecentChatsEntry(date: now, serverHost: target.host, items: [], status: .authRequired)
            }
            guard (200...299).contains(http.statusCode) else {
                return RecentChatsEntry(date: now, serverHost: target.host, items: [], status: .error("서버 오류 (HTTP \(http.statusCode))"))
            }
            let decoded = try JSONDecoder().decode(RecentChatsResponse.self, from: data)
            return RecentChatsEntry(
                date: now,
                serverHost: target.host,
                items: Array(decoded.items.prefix(4)),
                status: .loaded
            )
        } catch {
            return RecentChatsEntry(date: now, serverHost: target.host, items: [], status: .error("서버에 연결할 수 없습니다"))
        }
    }

    private static func buildEndpointURL(from rawInput: String) -> (url: URL, host: String)? {
        var raw = rawInput.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !raw.isEmpty else { return nil }
        if !raw.contains("://") {
            raw = "https://" + raw
        }
        while raw.hasSuffix("/") {
            raw.removeLast()
        }
        guard let base = URL(string: raw),
              let scheme = base.scheme?.lowercased(),
              scheme == "http" || scheme == "https",
              let host = base.host, !host.isEmpty else {
            return nil
        }
        let endpointBase = base
            .appendingPathComponent("api")
            .appendingPathComponent("widget")
            .appendingPathComponent("recent")
        guard var comps = URLComponents(url: endpointBase, resolvingAgainstBaseURL: false) else {
            return nil
        }
        comps.queryItems = [URLQueryItem(name: "limit", value: "4")]
        guard let finalURL = comps.url else { return nil }
        return (finalURL, host)
    }
}

// MARK: - Widget Definition

struct RecentChatsWidget: Widget {
    let kind = "RecentChatsWidget"

    var body: some WidgetConfiguration {
        AppIntentConfiguration(
            kind: kind,
            intent: SelectPocketRisuServerIntent.self,
            provider: RecentChatsProvider()
        ) { entry in
            RecentChatsWidgetView(entry: entry)
        }
        .configurationDisplayName("PocketRisu 최근 채팅")
        .description("최근 대화한 캐릭터로 빠르게 이동합니다.")
        .supportedFamilies([.systemSmall, .systemMedium, .accessoryRectangular])
    }
}

// MARK: - Views

private struct RecentChatsWidgetView: View {
    @Environment(\.widgetFamily) private var family
    let entry: RecentChatsEntry

    var body: some View {
        Group {
            switch family {
            case .systemSmall:
                SmallRecentChatsView(entry: entry)
            case .systemMedium:
                MediumRecentChatsView(entry: entry)
            case .accessoryRectangular:
                AccessoryRecentChatView(entry: entry)
            default:
                MediumRecentChatsView(entry: entry)
            }
        }
        .containerBackground(for: .widget) {
            if family == .accessoryRectangular {
                Color.clear
            } else {
                LinearGradient(
                    colors: [
                        Color(red: 0.08, green: 0.10, blue: 0.15),
                        Color(red: 0.04, green: 0.05, blue: 0.08),
                    ],
                    startPoint: .topLeading,
                    endPoint: .bottomTrailing
                )
            }
        }
    }
}

private struct SmallRecentChatsView: View {
    let entry: RecentChatsEntry

    private let accentEmerald = Color(red: 0.204, green: 0.827, blue: 0.600)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 5) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(accentEmerald)
                Text("최근 채팅")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 0)
            }

            if entry.status == .loaded && !entry.items.isEmpty {
                VStack(alignment: .leading, spacing: 6) {
                    ForEach(Array(entry.items.prefix(2).enumerated()), id: \.offset) { idx, item in
                        Link(destination: item.deepLinkURL) {
                            HStack(spacing: 8) {
                                MonogramBadge(text: item.monogram, index: idx, size: 28)
                                VStack(alignment: .leading, spacing: 1) {
                                    Text(item.name)
                                        .font(.caption.weight(.semibold))
                                        .foregroundStyle(.white)
                                        .lineLimit(1)
                                    Text(item.chatName.isEmpty ? WidgetRelativeTime.format(item.interactionDate, relativeTo: entry.date) : item.chatName)
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.62))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 0)
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 6)
                            .background(Color.white.opacity(0.08), in: RoundedRectangle(cornerRadius: 12, style: .continuous))
                        }
                    }
                }
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                WidgetStatusNotice(status: entry.status, compact: true)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
        .widgetURL(entry.items.first?.deepLinkURL)
    }
}

private struct MediumRecentChatsView: View {
    let entry: RecentChatsEntry

    private let accentEmerald = Color(red: 0.204, green: 0.827, blue: 0.600)

    var body: some View {
        VStack(alignment: .leading, spacing: 8) {
            HStack(spacing: 6) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.caption.weight(.semibold))
                    .foregroundStyle(accentEmerald)
                Text("PocketRisu 최근 채팅")
                    .font(.caption.weight(.bold))
                    .foregroundStyle(.white)
                    .lineLimit(1)
                Spacer(minLength: 4)
                if !entry.serverHost.isEmpty {
                    Text(entry.serverHost)
                        .font(.caption2)
                        .foregroundStyle(.white.opacity(0.45))
                        .lineLimit(1)
                }
            }

            if entry.status == .loaded && !entry.items.isEmpty {
                VStack(spacing: 5) {
                    ForEach(Array(entry.items.prefix(4).enumerated()), id: \.offset) { idx, item in
                        Link(destination: item.deepLinkURL) {
                            HStack(spacing: 8) {
                                MonogramBadge(text: item.monogram, index: idx, size: 22)
                                Text(item.name)
                                    .font(.caption.weight(.semibold))
                                    .foregroundStyle(.white)
                                    .lineLimit(1)
                                if !item.chatName.isEmpty {
                                    Text(item.chatName)
                                        .font(.caption2)
                                        .foregroundStyle(.white.opacity(0.58))
                                        .lineLimit(1)
                                }
                                Spacer(minLength: 4)
                                let rel = WidgetRelativeTime.format(item.interactionDate, relativeTo: entry.date)
                                if !rel.isEmpty {
                                    Text(rel)
                                        .font(.caption2.monospacedDigit())
                                        .foregroundStyle(.white.opacity(0.48))
                                        .lineLimit(1)
                                }
                            }
                            .padding(.horizontal, 8)
                            .padding(.vertical, 4)
                            .background(Color.white.opacity(0.07), in: RoundedRectangle(cornerRadius: 9, style: .continuous))
                        }
                    }
                }
                Spacer(minLength: 0)
            } else {
                Spacer(minLength: 0)
                WidgetStatusNotice(status: entry.status, compact: false)
                Spacer(minLength: 0)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

private struct AccessoryRecentChatView: View {
    let entry: RecentChatsEntry

    var body: some View {
        VStack(alignment: .leading, spacing: 2) {
            HStack(spacing: 4) {
                Image(systemName: "bubble.left.and.bubble.right.fill")
                    .font(.caption2.weight(.semibold))
                Text("PocketRisu")
                    .font(.caption2.weight(.semibold))
                    .foregroundStyle(.secondary)
            }
            if entry.status == .loaded, let latest = entry.items.first {
                Text(latest.name)
                    .font(.headline)
                    .lineLimit(1)
                let sub = latest.chatName.isEmpty
                    ? WidgetRelativeTime.format(latest.interactionDate, relativeTo: entry.date)
                    : latest.chatName
                if !sub.isEmpty {
                    Text(sub)
                        .font(.caption2)
                        .foregroundStyle(.secondary)
                        .lineLimit(1)
                }
            } else {
                Text(accessoryMessage(for: entry.status))
                    .font(.caption)
                    .foregroundStyle(.secondary)
                    .lineLimit(2)
            }
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .leading)
        .widgetURL(entry.items.first?.deepLinkURL)
    }

    private func accessoryMessage(for status: RecentChatsEntry.Status) -> String {
        switch status {
        case .unconfigured: return "위젯을 길게 눌러 서버 설정"
        case .authRequired: return "인증 토큰 설정 필요"
        case .loaded: return "최근 채팅 없음"
        case .error: return "서버 연결 확인 필요"
        }
    }
}

private struct WidgetStatusNotice: View {
    let status: RecentChatsEntry.Status
    let compact: Bool

    var body: some View {
        VStack(alignment: .leading, spacing: 4) {
            Image(systemName: iconName)
                .font(compact ? .subheadline : .title3)
                .foregroundStyle(iconColor)
            Text(message)
                .font(compact ? .caption2 : .caption)
                .foregroundStyle(.white.opacity(0.75))
                .lineLimit(3)
                .fixedSize(horizontal: false, vertical: true)
        }
        .frame(maxWidth: .infinity, alignment: .leading)
    }

    private var iconName: String {
        switch status {
        case .unconfigured: return "slider.horizontal.3"
        case .authRequired: return "key.fill"
        case .loaded: return "tray"
        case .error: return "wifi.exclamationmark"
        }
    }

    private var iconColor: Color {
        switch status {
        case .unconfigured: return Color(red: 0.376, green: 0.647, blue: 0.980)
        case .authRequired: return Color(red: 0.965, green: 0.678, blue: 0.333)
        case .loaded: return .white.opacity(0.6)
        case .error: return Color(red: 0.937, green: 0.267, blue: 0.267)
        }
    }

    private var message: String {
        switch status {
        case .unconfigured:
            return "위젯을 길게 눌러 서버 주소를 설정하세요"
        case .authRequired:
            return "서버 인증이 필요합니다. 위젯 편집에서 인증 토큰을 입력해 주세요"
        case .loaded:
            return "최근 대화한 캐릭터가 없습니다"
        case .error(let msg):
            return msg
        }
    }
}

private struct MonogramBadge: View {
    let text: String
    let index: Int
    let size: CGFloat

    private static let palette: [Color] = [
        Color(red: 0.204, green: 0.827, blue: 0.600), // emerald
        Color(red: 0.376, green: 0.647, blue: 0.980), // blue
        Color(red: 0.655, green: 0.545, blue: 0.980), // violet
        Color(red: 0.965, green: 0.678, blue: 0.333), // amber
    ]

    var body: some View {
        let tint = Self.palette[index % Self.palette.count]
        ZStack {
            Circle()
                .fill(tint.opacity(0.22))
                .frame(width: size, height: size)
            Circle()
                .stroke(tint.opacity(0.60), lineWidth: 1)
                .frame(width: size, height: size)
            Text(text)
                .font(.system(size: size * 0.46, weight: .bold))
                .foregroundStyle(tint)
        }
    }
}

private enum WidgetRelativeTime {
    static func format(_ date: Date?, relativeTo now: Date) -> String {
        guard let date else { return "" }
        let diff = max(0, Int(now.timeIntervalSince(date)))
        if diff < 60 { return "방금" }
        let mins = diff / 60
        if mins < 60 { return "\(mins)분 전" }
        let hours = mins / 60
        if hours < 24 { return "\(hours)시간 전" }
        let days = hours / 24
        if days < 7 { return "\(days)일 전" }
        let comps = Calendar.current.dateComponents([.month, .day], from: date)
        if let m = comps.month, let d = comps.day {
            return "\(m)/\(d)"
        }
        return ""
    }
}
