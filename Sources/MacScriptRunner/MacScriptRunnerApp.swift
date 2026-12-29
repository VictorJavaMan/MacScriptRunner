import SwiftUI

@main
struct MacScriptRunnerApp: App {
    @Environment(\.openWindow) private var openWindow
    @StateObject private var model: ScriptLibrary
    @StateObject private var telegram: TelegramBot
    @StateObject private var power: PowerManager
    @AppStorage("appearance") private var appearance = Appearance.system.rawValue

    init() {
        let library = ScriptLibrary()
        _model = StateObject(wrappedValue: library)
        // Created eagerly so the bot starts at launch, not when Settings is first shown.
        let bot = TelegramBot(library: library)
        _telegram = StateObject(wrappedValue: bot)
        _power = StateObject(wrappedValue: PowerManager(library: library, bot: bot))
    }

    var body: some Scene {
        WindowGroup {
            ContentView()
                .environmentObject(model)
                .preferredColorScheme(Appearance(rawValue: appearance)?.colorScheme)
                .frame(minWidth: 900, minHeight: 560)
        }
        .commands {
            CommandGroup(replacing: .newItem) {
                Button("Новый скрипт…") {
                    if let scriptID = model.createScript() {
                        openWindow(id: "script-editor", value: scriptID)
                    }
                }
                .keyboardShortcut("n", modifiers: .command)
            }
            CommandMenu("Скрипты") {
                Button("Обновить список") { model.reload() }
                    .keyboardShortcut("r", modifiers: .command)
                Button("Остановить выполняемый скрипт") { model.stopRunningScript() }
                    .keyboardShortcut(".", modifiers: .command)
                    .disabled(!model.isSelectedScriptRunning)
            }
        }

        Settings {
            SettingsView()
                .environmentObject(model)
                .environmentObject(telegram)
                .environmentObject(power)
                .preferredColorScheme(Appearance(rawValue: appearance)?.colorScheme)
        }

        WindowGroup("Редактор скрипта", id: "script-editor", for: String.self) { $scriptID in
            ScriptEditorView(scriptID: scriptID ?? "")
                .environmentObject(model)
                .preferredColorScheme(Appearance(rawValue: appearance)?.colorScheme)
        }
        .defaultSize(width: 820, height: 620)
    }
}

enum Appearance: String, CaseIterable, Identifiable {
    case system, light, dark

    var id: String { rawValue }
    var title: String {
        switch self {
        case .system: "Системная"
        case .light: "Светлая"
        case .dark: "Тёмная"
        }
    }
    var colorScheme: ColorScheme? {
        switch self {
        case .system: nil
        case .light: .light
        case .dark: .dark
        }
    }
}
