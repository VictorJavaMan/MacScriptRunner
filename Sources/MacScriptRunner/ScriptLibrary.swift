import AppKit
import Combine
import Foundation
import UniformTypeIdentifiers

struct ScriptItem: Identifiable, Hashable {
    let url: URL
    var id: String { url.path }
    var name: String { url.deletingPathExtension().lastPathComponent }
    var folderName: String { url.deletingLastPathComponent().lastPathComponent }
}

struct ScriptGroup: Identifiable, Codable, Hashable {
    let id: UUID
    var name: String
    var scriptIDs: [String]
    var favorite: Bool? = nil
    var isFavorite: Bool { favorite == true }
}

/// Output changes published for the Telegram bot.
enum ScriptOutputEvent {
    /// The whole output was replaced; `nil` means it was cleared.
    case replaced(scriptID: String, text: String?)
    case appended(scriptID: String, text: String)
    case finished(scriptID: String, status: Int32)
}

private struct PersistedTerminalState: Codable {
    var outputs: [String: String]
    var terminationStatuses: [String: Int32]
    var lastRunDates: [String: Date]?
    var completionDates: [String: Date]?
}

@MainActor
final class ScriptLibrary: ObservableObject {
    static let emptyOutputMessage = "Выберите скрипт и нажмите кнопку запуска."

    @Published private(set) var scripts: [ScriptItem] = []
    @Published private(set) var groups: [ScriptGroup] = []
    @Published private(set) var folderURLs: [URL] = []
    @Published var selectedScriptID: String? {
        didSet { updateDisplayedOutput() }
    }
    @Published private(set) var runningScriptIDs: Set<String> = []
    @Published private(set) var output = ScriptLibrary.emptyOutputMessage
    @Published private(set) var terminationStatus: Int32?
    let outputEvents = PassthroughSubject<ScriptOutputEvent, Never>()

    private final class Session {
        let id = UUID()
        let process: Process
        let input: Pipe
        var cursor: Int?
        init(_ process: Process, _ input: Pipe) {
            self.process = process
            self.input = input
        }
    }
    private var sessions: [String: Session] = [:]
    func sessionID(for id: String) -> UUID? { sessions[id]?.id }
    var terminalCursor: Int? { selectedScriptID.flatMap { sessions[$0]?.cursor } }
    func isRunning(_ id: String) -> Bool { runningScriptIDs.contains(id) }

    private var outputsByScriptID: [String: String] = [:]
    private var terminationStatusesByScriptID: [String: Int32] = [:]
    private var lastRunDatesByScriptID: [String: Date] = [:]
    private var completionDatesByScriptID: [String: Date] = [:]

    var selectedCompletionDate: Date? {
        guard let id = selectedScriptID, terminationStatus != nil, !isRunning(id) else { return nil }
        return completionDatesByScriptID[id]
    }
    private var persistenceTask: Task<Void, Never>?
    private let defaults = UserDefaults.standard
    private let folderKey = "scriptsFolderPath"
    private let folderPathsKey = "scriptsFolderPaths"
    private let notesKey = "scriptNotes"
    private let argumentsKey = "scriptArguments"
    private let argumentHistoryKey = "scriptArgumentHistory"

    func argumentHistory(for id: String) -> [String] {
        (defaults.dictionary(forKey: argumentHistoryKey) as? [String: [String]])?[id] ?? []
    }

    private func rememberArguments(for id: String) {
        let value = arguments(for: id)
        var all = defaults.dictionary(forKey: argumentHistoryKey) as? [String: [String]] ?? [:]
        var history = all[id] ?? []
        history.removeAll { $0 == value }
        history.insert(value, at: 0)
        all[id] = Array(history.prefix(20))
        defaults.set(all, forKey: argumentHistoryKey)
        objectWillChange.send()
    }

    func arguments(for id: String) -> String {
        (defaults.dictionary(forKey: argumentsKey) as? [String: String])?[id] ?? ""
    }

    func setArguments(_ value: String, for id: String) {
        objectWillChange.send()
        var values = defaults.dictionary(forKey: argumentsKey) as? [String: String] ?? [:]
        values[id] = value
        defaults.set(values, forKey: argumentsKey)
    }
    private let orderKey = "scriptOrder"
    private let groupsKey = "scriptGroups"

    var isSelectedScriptRunning: Bool {
        selectedScriptID.map(isRunning) ?? false
    }

    init() {
        loadFolders()
        loadGroups()
        loadPersistedOutputs()
        reload()
    }

    func chooseFolder() {
        let panel = NSOpenPanel()
        panel.title = "Добавьте папки со скриптами"
        panel.prompt = "Добавить"
        panel.canChooseDirectories = true
        panel.canChooseFiles = false
        panel.allowsMultipleSelection = true
        if let lastFolder = folderURLs.last { panel.directoryURL = lastFolder }

        guard panel.runModal() == .OK else { return }
        let existingPaths = Set(folderURLs.map(\.path))
        let newFolders = panel.urls
            .map(\.standardizedFileURL)
            .filter { !existingPaths.contains($0.path) }
        guard !newFolders.isEmpty else { return }
        folderURLs.append(contentsOf: newFolders)
        saveFolders()
        reload()
    }

    func createScript() -> String? {
        let panel = NSSavePanel()
        panel.title = "Создать shell-скрипт"
        panel.prompt = "Создать"
        panel.nameFieldStringValue = "new-script.sh"
        panel.allowedContentTypes = [UTType(filenameExtension: "sh") ?? .plainText]
        panel.allowsOtherFileTypes = false
        panel.canCreateDirectories = true
        panel.directoryURL = scripts.first(where: { $0.id == selectedScriptID })?.url.deletingLastPathComponent() ?? folderURLs.first
        guard panel.runModal() == .OK, let chosenURL = panel.url else { return nil }
        let url = (chosenURL.pathExtension.lowercased() == "sh"
                   ? chosenURL : chosenURL.appendingPathExtension("sh")).standardizedFileURL
        do {
            // Never overwrite an existing script when creating a new one.
            let template = "#!/bin/sh\n\n# Ваш скрипт\n"
            try Data(template.utf8).write(to: url, options: .withoutOverwriting)
            let folder = url.deletingLastPathComponent()
            if !folderURLs.contains(where: { $0.path == folder.path }) {
                folderURLs.append(folder)
                saveFolders()
            }
            reload()
            selectedScriptID = url.path
            return url.path
        } catch {
            let alert = NSAlert()
            alert.messageText = "Не удалось создать скрипт"
            alert.informativeText = error.localizedDescription
            alert.alertStyle = .warning
            alert.runModal()
            return nil
        }
    }

    func removeFolder(_ folder: URL) {
        folderURLs.removeAll { $0.standardizedFileURL.path == folder.standardizedFileURL.path }
        saveFolders()
        reload()
    }

    func reload() {
        guard !folderURLs.isEmpty else {
            scripts = []
            selectedScriptID = nil
            return
        }
        let keys: Set<URLResourceKey> = [.isRegularFileKey, .isHiddenKey]
        let urls = folderURLs.flatMap { folderURL in
            (try? FileManager.default.contentsOfDirectory(
                at: folderURL,
                includingPropertiesForKeys: Array(keys),
                options: [.skipsHiddenFiles]
            )) ?? []
        }

        let discoveredScripts = urls.filter { url in
            let values = try? url.resourceValues(forKeys: keys)
            return values?.isRegularFile == true && url.pathExtension.lowercased() == "sh"
        }
        .map(ScriptItem.init)
        .sorted { $0.name.localizedStandardCompare($1.name) == .orderedAscending }

        let savedOrder = defaults.stringArray(forKey: orderKey) ?? []
        let orderPositions = Dictionary(uniqueKeysWithValues: savedOrder.enumerated().map { ($1, $0) })
        scripts = discoveredScripts.sorted { left, right in
            switch (orderPositions[left.id], orderPositions[right.id]) {
            case let (leftIndex?, rightIndex?): leftIndex < rightIndex
            case (_?, nil): true
            case (nil, _?): false
            case (nil, nil): left.name.localizedStandardCompare(right.name) == .orderedAscending
            }
        }
        saveCurrentOrder()

        if selectedScriptID == nil || !scripts.contains(where: { $0.id == selectedScriptID }) {
            selectedScriptID = scripts.first?.id
        }
    }

    func note(for script: ScriptItem) -> String {
        notes()[script.id] ?? ""
    }

    func lastRunDate(for script: ScriptItem) -> Date? {
        lastRunDatesByScriptID[script.id]
    }

    var ungroupedScripts: [ScriptItem] {
        let groupedIDs = Set(groups.flatMap(\.scriptIDs))
        return scripts.filter { !groupedIDs.contains($0.id) }
    }

    func scripts(in group: ScriptGroup) -> [ScriptItem] {
        let positions = Dictionary(uniqueKeysWithValues: group.scriptIDs.enumerated().map { ($1, $0) })
        return scripts
            .filter { positions[$0.id] != nil }
            .sorted { (positions[$0.id] ?? 0) < (positions[$1.id] ?? 0) }
    }

    func groupID(for script: ScriptItem) -> UUID? {
        groups.first(where: { $0.scriptIDs.contains(script.id) })?.id
    }

    func createGroup(named rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty else { return }
        groups.append(ScriptGroup(id: UUID(), name: name, scriptIDs: []))
        saveGroups()
    }

    func renameGroup(_ groupID: UUID, to rawName: String) {
        let name = rawName.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !name.isEmpty, let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[index].name = name
        saveGroups()
    }

    func deleteGroup(_ groupID: UUID) {
        groups.removeAll { $0.id == groupID }
        saveGroups()
    }

    func toggleGroupFavorite(_ groupID: UUID) {
        guard let index = groups.firstIndex(where: { $0.id == groupID }) else { return }
        groups[index].favorite = groups[index].isFavorite ? nil : true
        saveGroups()
    }

    func assign(_ script: ScriptItem, to groupID: UUID?) {
        for index in groups.indices {
            groups[index].scriptIDs.removeAll { $0 == script.id }
        }
        if let groupID, let index = groups.firstIndex(where: { $0.id == groupID }) {
            groups[index].scriptIDs.append(script.id)
        }
        saveGroups()
    }

    func setNote(_ note: String, for script: ScriptItem) {
        var allNotes = notes()
        if note.isEmpty { allNotes.removeValue(forKey: script.id) }
        else { allNotes[script.id] = note }
        defaults.set(allNotes, forKey: notesKey)
        objectWillChange.send()
    }

    func moveScript(withID sourceID: String, to targetID: String) {
        if let groupIndex = groups.firstIndex(where: { $0.scriptIDs.contains(targetID) }) {
            guard sourceID != targetID,
                  let script = scripts.first(where: { $0.id == sourceID }) else { return }
            if !groups[groupIndex].scriptIDs.contains(sourceID) {
                assign(script, to: groups[groupIndex].id)
            }
            guard let sourceIndex = groups[groupIndex].scriptIDs.firstIndex(of: sourceID),
                  let targetIndex = groups[groupIndex].scriptIDs.firstIndex(of: targetID) else { return }
            groups[groupIndex].scriptIDs.remove(at: sourceIndex)
            groups[groupIndex].scriptIDs.insert(sourceID, at: min(targetIndex, groups[groupIndex].scriptIDs.count))
            saveGroups()
            return
        }
        guard sourceID != targetID,
              let sourceIndex = scripts.firstIndex(where: { $0.id == sourceID }),
              let targetIndex = scripts.firstIndex(where: { $0.id == targetID }) else { return }

        let movedScript = scripts.remove(at: sourceIndex)
        let destination = min(targetIndex, scripts.endIndex)
        scripts.insert(movedScript, at: destination)
        saveCurrentOrder()
    }

    func scriptWasRenamed(from oldURL: URL, to newURL: URL) {
        let oldID = oldURL.path
        let newID = newURL.path
        var histories = defaults.dictionary(forKey: argumentHistoryKey) as? [String: [String]] ?? [:]
        if let history = histories.removeValue(forKey: oldID) {
            histories[newID] = history
            defaults.set(histories, forKey: argumentHistoryKey)
        }
        var savedArguments = defaults.dictionary(forKey: argumentsKey) as? [String: String] ?? [:]
        if let value = savedArguments.removeValue(forKey: oldID) {
            savedArguments[newID] = value
            defaults.set(savedArguments, forKey: argumentsKey)
        }

        var allNotes = notes()
        if let note = allNotes.removeValue(forKey: oldID) {
            allNotes[newID] = note
            defaults.set(allNotes, forKey: notesKey)
        }

        var savedOrder = defaults.stringArray(forKey: orderKey) ?? []
        if let index = savedOrder.firstIndex(of: oldID) {
            savedOrder[index] = newID
            defaults.set(savedOrder, forKey: orderKey)
        }


        var didChangeGroups = false
        for index in groups.indices {
            if let scriptIndex = groups[index].scriptIDs.firstIndex(of: oldID) {
                groups[index].scriptIDs[scriptIndex] = newID
                didChangeGroups = true
            }
        }
        if didChangeGroups { saveGroups() }

        if let storedOutput = outputsByScriptID.removeValue(forKey: oldID) {
            outputsByScriptID[newID] = storedOutput
        }
        if let storedStatus = terminationStatusesByScriptID.removeValue(forKey: oldID) {
            terminationStatusesByScriptID[newID] = storedStatus
        }
        if let lastRunDate = lastRunDatesByScriptID.removeValue(forKey: oldID) {
            lastRunDatesByScriptID[newID] = lastRunDate
        }
        if let date = completionDatesByScriptID.removeValue(forKey: oldID) {
            completionDatesByScriptID[newID] = date
        }
        if selectedScriptID == oldID { selectedScriptID = newID }
        savePersistedOutputs()
        reload()
    }

    func toggle(_ script: ScriptItem) {
        if isRunning(script.id) { stopRunningScript(script.id) }
        else { run(script) }
    }

    func run(_ script: ScriptItem) {
        if let message = startScript(script) {
            let alert = NSAlert()
            alert.messageText = "Не удалось запустить скрипт"
            alert.informativeText = message
            alert.runModal()
        }
    }

    func script(withID id: String) -> ScriptItem? {
        scripts.first { $0.id == id }
    }

    func storedOutput(forScriptID id: String) -> String? {
        outputsByScriptID[id]
    }

    func storedTerminationStatus(forScriptID id: String) -> Int32? {
        terminationStatusesByScriptID[id]
    }

    func clearOutput(forScriptID id: String) {
        guard !isRunning(id) else { return }
        outputsByScriptID.removeValue(forKey: id)
        terminationStatusesByScriptID.removeValue(forKey: id)
        completionDatesByScriptID.removeValue(forKey: id)
        outputEvents.send(.replaced(scriptID: id, text: nil))
        updateDisplayedOutput()
        savePersistedOutputs()
        objectWillChange.send()
    }

    /// Starts the script without UI alerts. Returns an error message when arguments are invalid.
    @discardableResult
    func startScript(_ script: ScriptItem, select: Bool = true) -> String? {
        guard sessions[script.id] == nil else { return "Скрипт уже выполняется." }
        let extraArguments: [String]
        do {
            extraArguments = try Self.parseArguments(arguments(for: script.id))
        } catch {
            return "Некорректные аргументы: закройте кавычки и не оставляйте обратный слеш в конце строки."
        }
        var launch = launchCommand(for: script.url)
        launch.arguments += extraArguments
        if select { selectedScriptID = script.id }
        lastRunDatesByScriptID[script.id] = Date()
        completionDatesByScriptID.removeValue(forKey: script.id)
        terminationStatusesByScriptID.removeValue(forKey: script.id)
        setOutput(
            "$ \(([launch.executable.path] + launch.arguments).map(Self.quoteArgument).joined(separator: " "))\n\n",
            for: script.id
        )
        terminationStatusesByScriptID.removeValue(forKey: script.id)
        updateDisplayedOutput()
        scheduleOutputPersistence()

        let newProcess = Process()
        let pipe = Pipe()
        let newInputPipe = Pipe()
        // macOS script(1) supplies a controlling PTY, including /dev/tty and
        // terminal echo control used by password prompts. argv is not shell-expanded.
        newProcess.executableURL = URL(fileURLWithPath: "/usr/bin/script")
        newProcess.arguments = ["-q", "-F", "/dev/null", launch.executable.path] + launch.arguments
        var environment = ProcessInfo.processInfo.environment
        environment["TERM"] = "xterm-256color"
        environment["COLUMNS"] = "120"
        environment["LINES"] = "40"
        environment["NO_COLOR"] = "1"
        environment["FORCE_COLOR"] = "0"
        newProcess.environment = environment
        newProcess.currentDirectoryURL = script.url.deletingLastPathComponent()
        newProcess.standardOutput = pipe
        newProcess.standardError = pipe
        newProcess.standardInput = newInputPipe

        let screen = TerminalScreenBuffer()
        let commandHeader = outputsByScriptID[script.id] ?? ""
        do {
            try newProcess.run()
            rememberArguments(for: script.id)
            sessions[script.id] = Session(newProcess, newInputPipe)
            runningScriptIDs.insert(script.id)
            // Drain the PTY before publishing completion, even for short-lived jobs.
            DispatchQueue.global(qos: .userInitiated).async { [weak self] in
                while true {
                    let data = pipe.fileHandleForReading.availableData
                    if data.isEmpty { break }
                    let snapshot = screen.consume(data)
                    DispatchQueue.main.async { [weak self] in
                        guard let self, let session = self.sessions[script.id],
                              session.process === newProcess else { return }
                        session.cursor = snapshot.cursor.map { commandHeader.utf16.count + $0 }
                        self.setOutput(commandHeader + snapshot.text, for: script.id)
                    }
                }
                newProcess.waitUntilExit()
                let status = newProcess.terminationStatus
                let completedAt = Date()
                DispatchQueue.main.async { [weak self] in
                    guard let self, self.sessions[script.id]?.process === newProcess else { return }
                    self.appendOutput("\n\n[Процесс завершён с кодом \(status)]\n", for: script.id)
                    self.terminationStatusesByScriptID[script.id] = status
                    self.completionDatesByScriptID[script.id] = completedAt
                    if self.selectedScriptID == script.id { self.terminationStatus = status }
                    self.sessions[script.id] = nil
                    self.runningScriptIDs.remove(script.id)
                    self.scheduleOutputPersistence()
                    self.outputEvents.send(.finished(scriptID: script.id, status: status))
                }
            }
        } catch {
            appendOutput("Ошибка запуска: \(error.localizedDescription)\n", for: script.id)
            terminationStatusesByScriptID[script.id] = -1
            completionDatesByScriptID[script.id] = Date()
            outputEvents.send(.finished(scriptID: script.id, status: -1))
            updateDisplayedOutput()
            scheduleOutputPersistence()
            return "Ошибка запуска: \(error.localizedDescription)"
        }
        return nil
    }

    func stopRunningScript(_ id: String? = nil) {
        guard let runningScriptID = id ?? selectedScriptID,
              let process = sessions[runningScriptID]?.process, process.isRunning else { return }
        appendOutput("\n[Остановка процесса…]\n", for: runningScriptID)
        sendTerminalKey("\u{03}", to: runningScriptID)
        DispatchQueue.global().asyncAfter(deadline: .now() + 1.5) { [weak process] in
            if process?.isRunning == true { process?.terminate() }
        }
    }

    func clearOutput() {
        if let selectedScriptID {
            outputsByScriptID.removeValue(forKey: selectedScriptID)
            terminationStatusesByScriptID.removeValue(forKey: selectedScriptID)
            completionDatesByScriptID.removeValue(forKey: selectedScriptID)
            outputEvents.send(.replaced(scriptID: selectedScriptID, text: nil))
        }
        updateDisplayedOutput()
        savePersistedOutputs()
    }

    func sendInput(_ input: String, to id: String? = nil) {
        sendTerminalKey(input + "\n", to: id)
    }

    func sendTerminalKey(_ value: String, to id: String? = nil) {
        guard let runningScriptID = id ?? selectedScriptID, let session = sessions[runningScriptID],
              session.process.isRunning else { return }
        let inputPipe = session.input
        guard let data = value.data(using: .utf8) else { return }
        do {
            try inputPipe.fileHandleForWriting.write(contentsOf: data)
            // PTY echoes normal input itself; never copy passwords into the log.
        } catch {
            appendOutput("\n[Не удалось отправить ввод: \(error.localizedDescription)]\n", for: runningScriptID)
        }
    }

    private func setOutput(_ value: String, for scriptID: String) {
        outputsByScriptID[scriptID] = value
        outputEvents.send(.replaced(scriptID: scriptID, text: value))
        if selectedScriptID == scriptID { output = value }
        scheduleOutputPersistence()
    }

    private func appendOutput(_ value: String, for scriptID: String) {
        outputsByScriptID[scriptID, default: ""] += value
        outputEvents.send(.appended(scriptID: scriptID, text: value))
        if selectedScriptID == scriptID { output = outputsByScriptID[scriptID] ?? Self.emptyOutputMessage }
        scheduleOutputPersistence()
    }

    private func updateDisplayedOutput() {
        guard let selectedScriptID else {
            output = Self.emptyOutputMessage
            terminationStatus = nil
            return
        }
        output = outputsByScriptID[selectedScriptID] ?? Self.emptyOutputMessage
        terminationStatus = terminationStatusesByScriptID[selectedScriptID]
    }

    private func notes() -> [String: String] {
        defaults.dictionary(forKey: notesKey) as? [String: String] ?? [:]
    }

    private func saveCurrentOrder() {
        defaults.set(scripts.map(\.id), forKey: orderKey)
    }

    private func loadFolders() {
        var paths = defaults.stringArray(forKey: folderPathsKey) ?? []
        if paths.isEmpty,
           let legacyPath = defaults.string(forKey: folderKey),
           !legacyPath.isEmpty {
            paths = [legacyPath]
        }
        var seenPaths = Set<String>()
        folderURLs = paths.compactMap { path in
            let url = URL(fileURLWithPath: path, isDirectory: true).standardizedFileURL
            return seenPaths.insert(url.path).inserted ? url : nil
        }
        saveFolders()
    }

    private func saveFolders() {
        defaults.set(folderURLs.map(\.path), forKey: folderPathsKey)
        defaults.removeObject(forKey: folderKey)
    }

    private func loadGroups() {
        guard let data = defaults.data(forKey: groupsKey),
              let storedGroups = try? JSONDecoder().decode([ScriptGroup].self, from: data) else { return }
        groups = storedGroups
    }

    private func saveGroups() {
        guard let data = try? JSONEncoder().encode(groups) else { return }
        defaults.set(data, forKey: groupsKey)
    }

    private var outputStateURL: URL? {
        guard let applicationSupport = FileManager.default.urls(
            for: .applicationSupportDirectory,
            in: .userDomainMask
        ).first else { return nil }
        return applicationSupport
            .appendingPathComponent("MacScriptRunner", isDirectory: true)
            .appendingPathComponent("terminal-state.json")
    }

    private func loadPersistedOutputs() {
        guard let outputStateURL,
              let data = try? Data(contentsOf: outputStateURL),
              let state = try? JSONDecoder().decode(PersistedTerminalState.self, from: data) else { return }
        outputsByScriptID = state.outputs
        terminationStatusesByScriptID = state.terminationStatuses
        lastRunDatesByScriptID = state.lastRunDates ?? [:]
        completionDatesByScriptID = state.completionDates ?? [:]
    }

    private func scheduleOutputPersistence() {
        persistenceTask?.cancel()
        persistenceTask = Task { [weak self] in
            try? await Task.sleep(for: .milliseconds(350))
            guard !Task.isCancelled else { return }
            self?.savePersistedOutputs()
        }
    }

    private func savePersistedOutputs() {
        guard let outputStateURL else { return }
        let state = PersistedTerminalState(
            outputs: outputsByScriptID,
            terminationStatuses: terminationStatusesByScriptID,
            lastRunDates: lastRunDatesByScriptID,
            completionDates: completionDatesByScriptID
        )
        do {
            try FileManager.default.createDirectory(
                at: outputStateURL.deletingLastPathComponent(),
                withIntermediateDirectories: true
            )
            let data = try JSONEncoder().encode(state)
            try data.write(to: outputStateURL, options: .atomic)
        } catch {
            // A persistence failure must not interrupt a running script.
        }
    }

    private static func quoteArgument(_ value: String) -> String {
        if !value.isEmpty && value.allSatisfy({ $0.isLetter || $0.isNumber || "_./:-=".contains($0) }) { return value }
        return "'" + value.replacingOccurrences(of: "'", with: "'\\''") + "'"
    }

    // Split argv without evaluating shell commands, variables or substitutions.
    static func parseArguments(_ input: String) throws -> [String] {
        var result: [String] = []
        var token = ""
        var quote: Character?
        var escaped = false
        var started = false
        for character in input {
            if escaped {
                token.append(character)
                escaped = false
            } else if character == "\\" && quote != "'" {
                escaped = true
                started = true
            } else if let activeQuote = quote {
                if character == activeQuote { quote = nil }
                else { token.append(character) }
            } else if character == "'" || character == "\"" {
                quote = character
                started = true
            } else if character.isWhitespace {
                if started { result.append(token); token = ""; started = false }
            } else {
                token.append(character)
                started = true
            }
        }
        guard quote == nil && !escaped else {
            throw NSError(domain: "ScriptArguments", code: 1)
        }
        if started { result.append(token) }
        return result
    }

    private func launchCommand(for scriptURL: URL) -> (executable: URL, arguments: [String]) {
        if let contents = try? String(contentsOf: scriptURL, encoding: .utf8),
           let firstLine = contents.split(separator: "\n", maxSplits: 1).first,
           firstLine.hasPrefix("#!") {
            let command = firstLine.dropFirst(2).trimmingCharacters(in: .whitespaces)
            let parts = command.split(whereSeparator: \.isWhitespace).map(String.init)
            if let interpreter = parts.first {
                return (URL(fileURLWithPath: interpreter), Array(parts.dropFirst()) + [scriptURL.path])
            }
        }
        return (URL(fileURLWithPath: "/bin/zsh"), [scriptURL.path])
    }
}
