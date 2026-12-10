import SwiftUI
import ServiceManagement

// MARK: - Menu bar label (three styles, experiment E3 folded in)

struct MenuBarLabel: View {
    @Environment(ContextStore.self) private var store
    @AppStorage(Defaults.barStyle) private var style = BarStyle.dot.rawValue
    @AppStorage(Defaults.wrapUpK) private var wrapUpK = Defaults.wrapUpKDefault
    @AppStorage(Defaults.handOffK) private var handOffK = Defaults.handOffKDefault

    var body: some View {
        let tokens = store.current?.tokens
        let zone = store.zone(tokens)
        let text = formatTokens(tokens)
        switch BarStyle(rawValue: style) ?? .dot {
        case .dot:
            HStack(spacing: 3) {
                Image(nsImage: Glyphs.dot(zone?.nsColor ?? .secondaryLabelColor))
                Text(text).monospacedDigit()
            }
        case .bar:
            HStack(spacing: 3) {
                Image(nsImage: Glyphs.bar(fraction: Double(tokens ?? 0) / Double(max(handOffK, 1) * 1000),
                                          color: zone?.nsColor ?? .secondaryLabelColor))
                Text(text).monospacedDigit()
            }
        case .label:
            Text(zone.map { "\($0.rawValue) · \(text)" } ?? text).monospacedDigit()
        }
    }
}

enum Glyphs {
    static func dot(_ color: NSColor) -> NSImage {
        let img = NSImage(size: NSSize(width: 10, height: 10), flipped: false) { r in
            color.setFill()
            NSBezierPath(ovalIn: r.insetBy(dx: 1, dy: 1)).fill()
            return true
        }
        img.isTemplate = false
        return img
    }

    /// Five segments; full at the Hand off threshold.
    static func bar(fraction: Double, color: NSColor) -> NSImage {
        let filled = max(0, min(5, Int((fraction * 5).rounded(.up))))
        let img = NSImage(size: NSSize(width: 34, height: 10), flipped: false) { _ in
            for i in 0..<5 {
                let rect = NSRect(x: Double(i) * 7, y: 1, width: 5.5, height: 8)
                (i < filled ? color : NSColor.tertiaryLabelColor).setFill()
                NSBezierPath(roundedRect: rect, xRadius: 1, yRadius: 1).fill()
            }
            return true
        }
        img.isTemplate = false
        return img
    }
}

// MARK: - Expanded menu

struct MenuView: View {
    @Environment(ContextStore.self) private var store
    @Environment(\.openWindow) private var openWindow
    @AppStorage(Defaults.wrapUpK) private var wrapUpK = Defaults.wrapUpKDefault
    @AppStorage(Defaults.handOffK) private var handOffK = Defaults.handOffKDefault

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if let cur = store.current {
                header(cur)
            } else {
                Text("No session with a prompt in the last 12 hours.")
                    .foregroundStyle(.secondary)
            }

            Divider()
            Text("Active in the last 2 hours").font(.caption).foregroundStyle(.secondary)
            if store.recent.isEmpty {
                Text("None").foregroundStyle(.secondary)
            } else {
                ForEach(store.recent.prefix(5)) { s in row(s, isCurrent: s.id == store.current?.id) }
            }

            Divider()
            Text("Fresh < \(wrapUpK)K · Wrap up < \(handOffK)K · Hand off ≥ \(handOffK)K")
                .font(.caption2).foregroundStyle(.secondary)
            HStack {
                Button("Settings…") {
                    NSApp.activate(ignoringOtherApps: true)
                    openWindow(id: "settings")
                }
                Spacer()
                Button("Quit") { NSApp.terminate(nil) }
            }
        }
        .padding(14)
        .frame(width: 330)
    }

    @ViewBuilder private func header(_ s: SessionInfo) -> some View {
        let zone = store.zone(s.tokens)
        VStack(alignment: .leading, spacing: 4) {
            HStack(alignment: .firstTextBaseline) {
                Text(formatTokens(s.tokens)).font(.system(size: 28, weight: .semibold)).monospacedDigit()
                Text(zone?.rawValue ?? "Waiting for the first reply")
                    .font(.headline).foregroundStyle(zone?.color ?? .secondary)
            }
            Text("\(s.project) · \(s.tool.rawValue) · last prompt \(ago(s.lastPrompt))")
                .font(.caption).foregroundStyle(.secondary)
            if zone == .handOff || zone == .wrapUp {
                Button("Copy handoff prompt") { store.copyHandoffPrompt(for: s) }
                    .padding(.top, 2)
            }
        }
    }

    private func row(_ s: SessionInfo, isCurrent: Bool) -> some View {
        let zone = store.zone(s.tokens)
        return HStack(spacing: 8) {
            Circle().fill(zone?.color ?? .secondary).frame(width: 8, height: 8)
            VStack(alignment: .leading, spacing: 1) {
                Text(s.project).fontWeight(isCurrent ? .semibold : .regular).lineLimit(1)
                Text("\(s.tool.rawValue) · \(ago(s.lastPrompt))").font(.caption).foregroundStyle(.secondary)
            }
            Spacer()
            Text(formatTokens(s.tokens)).monospacedDigit()
        }
        .help(s.shortID)
    }

    private func ago(_ d: Date) -> String {
        let s = Int(Date().timeIntervalSince(d))
        if s < 60 { return "just now" }
        if s < 3600 { return "\(s / 60) min ago" }
        return "\(s / 3600) h \(s % 3600 / 60) min ago"
    }
}

// MARK: - Settings

struct SettingsView: View {
    @AppStorage(Defaults.wrapUpK) private var wrapUpK = Defaults.wrapUpKDefault
    @AppStorage(Defaults.handOffK) private var handOffK = Defaults.handOffKDefault
    @AppStorage(Defaults.barStyle) private var style = BarStyle.dot.rawValue
    @AppStorage(Defaults.handoffPrompt) private var prompt = Defaults.defaultHandoffPrompt
    @State private var launchAtLogin = SMAppService.mainApp.status == .enabled
    @State private var loginError: String?

    var body: some View {
        Form {
            Section("General") {
                Toggle("Open at login", isOn: $launchAtLogin)
                    .onChange(of: launchAtLogin) { _, on in setLaunchAtLogin(on) }
                if SMAppService.mainApp.status == .requiresApproval {
                    Text("Allow Context Preview in System Settings → General → Login Items.")
                        .font(.caption).foregroundStyle(.secondary)
                }
                if let loginError {
                    Text(loginError).font(.caption).foregroundStyle(.red)
                }
            }
            Section("Zones (tokens, not %)") {
                Stepper("Wrap up from \(wrapUpK)K", value: $wrapUpK, in: 20...2000, step: 10)
                Stepper("Hand off from \(handOffK)K", value: $handOffK, in: 30...2000, step: 10)
                if handOffK <= wrapUpK {
                    Text("Hand off should be above Wrap up.").foregroundStyle(.red).font(.caption)
                }
                Text("Claude Code sessions start at about 76K, Codex at about 25K.")
                    .font(.caption).foregroundStyle(.secondary)
            }
            Section("Menu bar style") {
                Picker("Style", selection: $style) {
                    ForEach(BarStyle.allCases) { Text($0.title).tag($0.rawValue) }
                }
                .pickerStyle(.radioGroup)
                .labelsHidden()
            }
            Section("Handoff prompt (copied by the notification and the menu)") {
                TextEditor(text: $prompt).frame(height: 90).font(.body)
                Button("Reset to default") { prompt = Defaults.defaultHandoffPrompt }
            }
        }
        .formStyle(.grouped)
        .frame(width: 440)
        .fixedSize(horizontal: false, vertical: true)
    }

    private func setLaunchAtLogin(_ on: Bool) {
        do {
            if on { try SMAppService.mainApp.register() } else { try SMAppService.mainApp.unregister() }
            loginError = nil
        } catch {
            loginError = "Could not change: \(error.localizedDescription)"
        }
        launchAtLogin = SMAppService.mainApp.status == .enabled
    }
}
