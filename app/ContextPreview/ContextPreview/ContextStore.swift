import SwiftUI
import UserNotifications

enum Zone: String {
    case fresh = "Fresh", wrapUp = "Wrap up", handOff = "Hand off"

    /// Zones are absolute token thresholds, never % of the window (see Tests/RuleTests.swift).
    static func of(_ tokens: Int?, wrapUp: Int, handOff: Int) -> Zone? {
        guard let tokens else { return nil }
        if tokens >= handOff { return .handOff }
        if tokens >= wrapUp { return .wrapUp }
        return .fresh
    }

    var color: Color {
        switch self {
        case .fresh: .green
        case .wrapUp: .orange
        case .handOff: .red
        }
    }
    var nsColor: NSColor {
        switch self {
        case .fresh: .systemGreen
        case .wrapUp: .systemOrange
        case .handOff: .systemRed
        }
    }
}

enum BarStyle: String, CaseIterable, Identifiable {
    case dot, bar, label
    var id: String { rawValue }
    var title: String {
        switch self {
        case .dot: "Dot  ● 212K"
        case .bar: "Bar  ▓▓▓▓░ 212K"
        case .label: "Label  Wrap up · 212K"
        }
    }
}

enum Defaults {
    static let wrapUpK = "wrapUpK"
    static let handOffK = "handOffK"
    static let wrapUpKDefault = 150
    static let handOffKDefault = 250
    static let barStyle = "barStyle"
    static let handoffPrompt = "handoffPrompt"
    static let notifiedSessions = "notifiedSessions"
    static let defaultHandoffPrompt =
        "Our context is getting full. Please write a handoff: the goal, what is done, what is next, open questions and the key files, so a fresh session can continue from it. Save it to .handoff/HANDOFF.md and tell me when it is ready."
}

func formatTokens(_ t: Int?) -> String {
    guard let t else { return "—" }
    if t >= 1_000_000 { return String(format: "%.2fM", Double(t) / 1_000_000) }
    if t < 1_000 { return "\(t)" }
    return "\(Int((Double(t) / 1000).rounded()))K"
}

@Observable
final class ContextStore {
    /// Sessions with a prompt in the last 2 hours, newest prompt first (by prompt time, not file time).
    private(set) var recent: [SessionInfo] = []
    /// The session where the user last sent a prompt (may be older than 2 h if nothing newer exists).
    private(set) var current: SessionInfo?
    private(set) var lastScan: Date?

    private let scanner = SessionScanner()
    private var timer: Timer?
    private var lastSeenTokens: [String: Int] = [:]   // session id → tokens at the previous scan
    static let recentWindow: TimeInterval = 2 * 3600

    init() {
        UserDefaults.standard.register(defaults: [
            Defaults.wrapUpK: Defaults.wrapUpKDefault, Defaults.handOffK: Defaults.handOffKDefault,
            Defaults.barStyle: BarStyle.dot.rawValue,
            Defaults.handoffPrompt: Defaults.defaultHandoffPrompt,
        ])
        Notifier.shared.setUp()
        refresh()
        timer = Timer.scheduledTimer(withTimeInterval: 2, repeats: true) { [weak self] _ in
            MainActor.assumeIsolated { self?.refresh() }
        }
    }

    var wrapUp: Int { UserDefaults.standard.integer(forKey: Defaults.wrapUpK) * 1000 }
    var handOff: Int { UserDefaults.standard.integer(forKey: Defaults.handOffK) * 1000 }

    func zone(_ tokens: Int?) -> Zone? { Zone.of(tokens, wrapUp: wrapUp, handOff: handOff) }

    private var scanning = false
    func refresh() {
        guard !scanning else { return }
        scanning = true
        Task {
            let all = await scanner.scan()
            let now = Date()
            current = all.first
            recent = all.filter { now.timeIntervalSince($0.lastPrompt) < Self.recentWindow }
            lastScan = now
            checkCrossings(recent)
            scanning = false
        }
    }

    /// One notification per session, when it crosses into Hand off while the app is watching.
    /// The first reading of a session is a baseline: a session that is already red at launch is not announced.
    private func checkCrossings(_ sessions: [SessionInfo]) {
        var notified = Set(UserDefaults.standard.stringArray(forKey: Defaults.notifiedSessions) ?? [])
        for s in sessions {
            guard let t = s.tokens else { continue }
            defer { lastSeenTokens[s.id] = t }
            guard let prev = lastSeenTokens[s.id] else { continue }
            if prev < handOff, t >= handOff, !notified.contains(s.id) {
                notified.insert(s.id)
                Notifier.shared.notifyHandOff(session: s)
                EventLog.write("notified", s)
            }
        }
        UserDefaults.standard.set(Array(notified.suffix(500)), forKey: Defaults.notifiedSessions)
    }

    func copyHandoffPrompt(for s: SessionInfo?) {
        let text = UserDefaults.standard.string(forKey: Defaults.handoffPrompt) ?? Defaults.defaultHandoffPrompt
        NSPasteboard.general.clearContents()
        NSPasteboard.general.setString(text, forType: .string)
        EventLog.write("copied_from_menu", s)
    }
}

/// Appends a line to ~/Library/Application Support/ContextPreview/events.tsv (no prompt text),
/// so a trial period can be reviewed afterwards.
enum EventLog {
    static func write(_ event: String, _ s: SessionInfo?) {
        let fm = FileManager.default
        guard let dir = fm.urls(for: .applicationSupportDirectory, in: .userDomainMask).first?
            .appendingPathComponent("ContextPreview") else { return }
        try? fm.createDirectory(at: dir, withIntermediateDirectories: true)
        let url = dir.appendingPathComponent("events.tsv")
        if !fm.fileExists(atPath: url.path) {
            try? "time\tevent\ttool\tsession\tproject\ttokens\n".write(to: url, atomically: true, encoding: .utf8)
        }
        let line = [ISO8601DateFormatter().string(from: Date()), event, s?.tool.rawValue ?? "",
                    s?.shortID ?? "", s?.project ?? "", s?.tokens.map(String.init) ?? ""].joined(separator: "\t") + "\n"
        if let h = try? FileHandle(forWritingTo: url) {
            h.seekToEndOfFile(); h.write(Data(line.utf8)); try? h.close()
        }
    }
}

final class Notifier: NSObject, UNUserNotificationCenterDelegate {
    static let shared = Notifier()
    static let category = "HANDOFF"
    static let copyAction = "COPY_HANDOFF"

    func setUp() {
        let c = UNUserNotificationCenter.current()
        c.delegate = self
        let copy = UNNotificationAction(identifier: Self.copyAction, title: "Copy handoff prompt", options: [])
        c.setNotificationCategories([UNNotificationCategory(identifier: Self.category, actions: [copy],
                                                            intentIdentifiers: [], options: [])])
        c.requestAuthorization(options: [.alert, .sound]) { _, _ in }
    }

    func notifyHandOff(session s: SessionInfo) {
        let content = UNMutableNotificationContent()
        content.title = "Time to hand off · \(formatTokens(s.tokens))"
        content.body = "\(s.project) (\(s.tool.rawValue)) crossed into Hand off. Ask it for a handoff, then continue in a fresh session."
        content.categoryIdentifier = Self.category
        content.sound = .default
        content.userInfo = ["tool": s.tool.rawValue, "session": s.shortID, "project": s.project, "tokens": s.tokens ?? 0]
        UNUserNotificationCenter.current().add(UNNotificationRequest(identifier: "handoff-" + s.id, content: content, trigger: nil))
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, willPresent notification: UNNotification) async -> UNNotificationPresentationOptions {
        [.banner, .sound]
    }

    nonisolated func userNotificationCenter(_ center: UNUserNotificationCenter, didReceive response: UNNotificationResponse) async {
        let action = response.actionIdentifier
        let info = response.notification.request.content.userInfo
        let session = info["session"] as? String ?? ""
        let project = info["project"] as? String ?? ""
        let tool = info["tool"] as? String ?? ""
        await MainActor.run {
            // Both the button and a click on the notification copy the prompt.
            let text = UserDefaults.standard.string(forKey: Defaults.handoffPrompt) ?? Defaults.defaultHandoffPrompt
            NSPasteboard.general.clearContents()
            NSPasteboard.general.setString(text, forType: .string)
            let s = SessionInfo(id: session, tool: Tool(rawValue: tool) ?? .claudeCode, shortID: session,
                                project: project, lastPrompt: Date(), tokens: nil)
            EventLog.write(action == Self.copyAction ? "copied_from_notification" : "notification_clicked", s)
        }
    }
}
