import SwiftUI

@main
struct ContextPreviewApp: App {
    @State private var store = ContextStore()

    init() {
        // `ContextPreview --dump` prints what the app would show and exits (for checking against /context).
        if CommandLine.arguments.contains("--dump") { DumpMode.run() }
    }

    var body: some Scene {
        MenuBarExtra {
            MenuView().environment(store)
        } label: {
            MenuBarLabel().environment(store)
        }
        .menuBarExtraStyle(.window)

        Window("Context Preview Settings", id: "settings") {
            SettingsView().environment(store)
        }
        .windowResizability(.contentSize)
    }
}

enum DumpMode {
    static func run() -> Never {
        let sem = DispatchSemaphore(value: 0)
        Task.detached {
            let all = await SessionScanner().scan()
            let now = Date()
            for (i, s) in all.prefix(8).enumerated() {
                let age = Int(now.timeIntervalSince(s.lastPrompt))
                print("\(i == 0 ? "CURRENT" : "       ")  \(s.tool.rawValue)  \(s.shortID)  \(s.project)  tokens=\(s.tokens.map(String.init) ?? "—")  prompt \(age)s ago")
            }
            sem.signal()
        }
        sem.wait()
        exit(0)
    }
}
