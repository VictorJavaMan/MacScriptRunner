import AppKit
import SwiftUI

struct ContentView: View {
    @Environment(\.openWindow) private var openWindow
    @EnvironmentObject private var model: ScriptLibrary
    @AppStorage("lastExpandedScriptGroupID") private var lastExpandedScriptGroupID = ""
    @State private var editingGroupID: UUID?
    @State private var groupName = ""
    @State private var showingGroupEditor = false
    @State private var groupPendingDeletion: ScriptGroup?

    var body: some View {
        NavigationSplitView {
            VStack(spacing: 0) {
                if model.scripts.isEmpty && model.groups.isEmpty {
                    ContentUnavailableView {
                        Label("Нет скриптов", systemImage: "terminal")
                    } description: {
                        Text(model.folderURLs.isEmpty
                             ? "Добавьте одну или несколько папок в настройках приложения."
                             : "В добавленных папках нет файлов .sh")
                    } actions: {
                        Button("Добавить папки") { model.chooseFolder() }
                    }
                } else {
                    ScrollView(.vertical, showsIndicators: false) {
                        LazyVStack(spacing: 4) {
                            groupRows(model.groups.filter(\.isFavorite))
                            if model.groups.contains(where: \.isFavorite) &&
                                (model.groups.contains(where: { !$0.isFavorite }) || !model.ungroupedScripts.isEmpty) {
                                Divider()
                                    .padding(.leading, 10)
                                    .padding(.vertical, 4)
                            }
                            groupRows(model.groups.filter { !$0.isFavorite })
                            ForEach(model.ungroupedScripts) { script in
                                ScriptRow(script: script)
                            }
                        }
                        .padding(.leading, 2)
                        .padding(.trailing, 6)
                        .padding(.vertical, 4)
                        .frame(maxWidth: .infinity, alignment: .leading)
                        .background(HiddenListScroller())
                    }
                    // Hidden even when "Show scroll bars: Always" is set in System Settings.
                    .scrollIndicators(.never)
                }

                Divider()
                HStack {
                    Text("\(model.scripts.count) скриптов")
                        .foregroundStyle(.secondary)
                    Spacer()
                    Button {
                        if let scriptID = model.createScript() {
                            openWindow(id: "script-editor", value: scriptID)
                        }
                    } label: {
                        Image(systemName: "doc.badge.plus")
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(width: 30, height: 26)
                    .help("Создать скрипт")
                    Button { beginCreatingGroup() } label: {
                        Image(systemName: "folder.badge.plus")
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(width: 30, height: 26)
                    .help("Создать группу")
                    Button { model.reload() } label: {
                        Image(systemName: "arrow.clockwise")
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(width: 30, height: 26)
                    .help("Обновить список")
                    Button { model.chooseFolder() } label: {
                        Image(systemName: "folder")
                            .frame(width: 14, height: 14)
                    }
                    .buttonStyle(.bordered)
                    .controlSize(.small)
                    .frame(width: 30, height: 26)
                    .help("Добавить папки")
                }
                .padding(10)
            }
            .navigationSplitViewColumnWidth(min: 280, ideal: 340, max: 440)
        } detail: {
            TerminalOutputView()
        }
        .navigationTitle("Script Runner")
        .onReceive(NotificationCenter.default.publisher(for: NSApplication.didBecomeActiveNotification)) { _ in
            model.reload()
        }
        .alert(editingGroupID == nil ? "Новая группа" : "Переименовать группу", isPresented: $showingGroupEditor) {
            TextField("Название группы", text: $groupName)
            Button("Отмена", role: .cancel) { }
            Button("Сохранить") { saveGroupName() }
                .disabled(groupName.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
        } message: {
            Text("Введите название, которое будет показано в списке скриптов.")
        }
        .confirmationDialog(
            "Удалить группу «\(groupPendingDeletion?.name ?? "")»?",
            isPresented: Binding(
                get: { groupPendingDeletion != nil },
                set: { if !$0 { groupPendingDeletion = nil } }
            )
        ) {
            Button("Удалить группу", role: .destructive) {
                if let group = groupPendingDeletion {
                    model.deleteGroup(group.id)
                    if lastExpandedScriptGroupID == group.id.uuidString {
                        lastExpandedScriptGroupID = ""
                    }
                }
                groupPendingDeletion = nil
            }
            Button("Отмена", role: .cancel) { groupPendingDeletion = nil }
        } message: {
            Text("Скрипты останутся в общей папке и вернутся в основной список.")
        }
    }

    private func beginCreatingGroup() {
        editingGroupID = nil
        groupName = ""
        showingGroupEditor = true
    }

    private func beginRenaming(_ group: ScriptGroup) {
        editingGroupID = group.id
        groupName = group.name
        showingGroupEditor = true
    }

    private func saveGroupName() {
        if let editingGroupID { model.renameGroup(editingGroupID, to: groupName) }
        else { model.createGroup(named: groupName) }
    }

    private func groupRows(_ groups: [ScriptGroup]) -> some View {
        ForEach(groups) { group in
            ScriptGroupRow(
                group: group,
                isExpanded: groupExpansionBinding(for: group.id),
                onRename: { beginRenaming(group) },
                onDelete: { groupPendingDeletion = group }
            )
            .padding(.leading, 10)
        }
    }

    private func groupExpansionBinding(for groupID: UUID) -> Binding<Bool> {
        Binding(
            get: { lastExpandedScriptGroupID == groupID.uuidString },
            set: { isExpanded in
                if isExpanded {
                    lastExpandedScriptGroupID = groupID.uuidString
                } else if lastExpandedScriptGroupID == groupID.uuidString {
                    lastExpandedScriptGroupID = ""
                }
            }
        )
    }
}

// Configure only the containing list, without changing the terminal or global preferences.
/// Removes the scroll bar of the script list only (the terminal keeps its own).
private struct HiddenListScroller: NSViewRepresentable {
    func makeNSView(context: Context) -> ScrollerConfigurationView {
        ScrollerConfigurationView()
    }

    func updateNSView(_ nsView: ScrollerConfigurationView, context: Context) {
        nsView.configureScroller()
    }

    final class ScrollerConfigurationView: NSView {
        override func hitTest(_ point: NSPoint) -> NSView? { nil }

        override func viewDidMoveToWindow() {
            super.viewDidMoveToWindow()
            configureScroller()
        }

        override func viewDidMoveToSuperview() {
            super.viewDidMoveToSuperview()
            configureScroller()
        }

        func configureScroller() {
            DispatchQueue.main.async { [weak self] in
                guard let scrollView = self?.enclosingScrollView else { return }
                scrollView.scrollerStyle = .overlay
                scrollView.hasVerticalScroller = false
                scrollView.hasHorizontalScroller = false
            }
        }
    }
}

private struct ScriptGroupRow: View {
    @EnvironmentObject private var model: ScriptLibrary
    @Environment(\.colorScheme) private var colorScheme
    @State private var isDropTarget = false
    let group: ScriptGroup
    @Binding var isExpanded: Bool
    let onRename: () -> Void
    let onDelete: () -> Void

    var body: some View {
        VStack(spacing: 2) {
            HStack(spacing: 9) {
                Button {
                    withAnimation(.easeInOut(duration: 0.16)) {
                        isExpanded.toggle()
                    }
                } label: {
                    HStack(spacing: 9) {
                        Image(systemName: "chevron.right")
                            .font(.caption.weight(.semibold))
                            .foregroundStyle(groupControlColor)
                            .rotationEffect(.degrees(isExpanded ? 90 : 0))
                        Image(systemName: isDropTarget ? "folder.fill.badge.plus" : (isExpanded ? "folder.fill" : "folder"))
                            .foregroundStyle(isDropTarget ? Color.accentColor : Color.secondary)
                            .font(.title3)
                        VStack(alignment: .leading, spacing: 2) {
                            Text(group.name)
                                .font(.headline)
                                .lineLimit(1)
                            Text(groupScripts.isEmpty ? "Нет скриптов" : "\(groupScripts.count) скриптов")
                                .font(.caption)
                                .foregroundStyle(.secondary)
                        }
                        Spacer()
                        let runningCount = group.scriptIDs.filter { model.isRunning($0) }.count
                        if runningCount > 0 {
                            HStack(spacing: 4) {
                                Image(systemName: "play.fill")
                                Text(String(runningCount))
                            }
                            .font(.caption.monospacedDigit().weight(.semibold))
                            .foregroundStyle(Color.accentColor)
                            .padding(.horizontal, 7)
                            .padding(.vertical, 3)
                            .background(Color.accentColor.opacity(0.13), in: Capsule())
                            .fixedSize()
                            .accessibilityElement(children: .ignore)
                            .accessibilityLabel("Выполняется скриптов: \(runningCount)")
                            .help("Выполняется скриптов: \(runningCount)")
                        }
                        if group.isFavorite {
                            Image(systemName: "star.fill")
                                .font(.caption)
                                .foregroundStyle(.yellow)
                                .accessibilityLabel("Избранное")
                        }
                    }
                    .frame(maxWidth: .infinity, alignment: .leading)
                    .contentShape(Rectangle())
                }
                .buttonStyle(.plain)
            }
            .padding(.horizontal, 9)
            .padding(.vertical, 8)
            .contentShape(Rectangle())
            .contextMenu {
                Button(group.isFavorite ? "Убрать из избранного" : "В избранное",
                       systemImage: group.isFavorite ? "star.slash" : "star") {
                    model.toggleGroupFavorite(group.id)
                }
                Button("Переименовать…", systemImage: "pencil", action: onRename)
                Button("Удалить группу…", systemImage: "trash", role: .destructive, action: onDelete)
            }
            .background {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(isDropTarget ? Color.accentColor.opacity(0.16) : Color.secondary.opacity(0.06))
            }

            if isExpanded {
                if groupScripts.isEmpty {
                    Text("Перетащите сюда скрипт или выберите группу в контекстном меню скрипта")
                        .font(.caption)
                        .foregroundStyle(.secondary)
                        .padding(.vertical, 8)
                        .padding(.leading, 28)
                        .frame(maxWidth: .infinity, alignment: .leading)
                } else {
                    ForEach(groupScripts) { script in
                        ScriptRow(script: script)
                            .padding(.leading, 10)
                    }
                }
            }
        }
        .dropDestination(for: String.self) { scriptIDs, _ in
            guard let scriptID = scriptIDs.first,
                  let script = model.scripts.first(where: { $0.id == scriptID }) else { return false }
            model.assign(script, to: group.id)
            return true
        } isTargeted: { isDropTarget = $0 }
        .listRowInsets(EdgeInsets(top: 2, leading: 6, bottom: 2, trailing: 6))
        .listRowBackground(Color.clear)
        .help("Нажмите, чтобы раскрыть группу. Перетащите сюда скрипт, чтобы добавить его. Правая кнопка — переименовать или удалить.")
    }

    private var groupScripts: [ScriptItem] { model.scripts(in: group) }

    private var groupControlColor: Color {
        colorScheme == .dark ? .white : .black
    }
}

private struct ScriptRow: View {
    @EnvironmentObject private var model: ScriptLibrary
    @Environment(\.colorScheme) private var colorScheme
    @Environment(\.openWindow) private var openWindow
    @State private var isEditingNote = false
    @State private var isDropTarget = false
    @FocusState private var noteFieldIsFocused: Bool
    let script: ScriptItem

    private var note: Binding<String> {
        Binding(
            get: { model.note(for: script) },
            set: { model.setNote($0, for: script) }
        )
    }

    var body: some View {
        HStack(alignment: .top, spacing: 7) {
            Image(systemName: "line.3.horizontal")
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)
                .frame(width: 16, height: 24)
                .contentShape(Rectangle())
                .draggable(script.id) {
                    HStack(spacing: 8) {
                        Image(systemName: "terminal")
                        Text(script.name)
                    }
                    .padding(10)
                    .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 8))
                }
                .help("Перетащить скрипт")
            Button {
                model.selectedScriptID = script.id
            } label: {
                VStack(alignment: .leading, spacing: 3) {
                    Text(script.name)
                        .font(.system(size: 13, weight: .semibold))
                        .lineLimit(1)
                    if isEditingNote {
                        TextField("Примечание", text: note)
                            .textFieldStyle(.plain)
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .focused($noteFieldIsFocused)
                            .onSubmit { finishEditingNote() }
                    } else {
                        Text(model.note(for: script).isEmpty ? "Без примечания" : model.note(for: script))
                            .font(.system(size: 11))
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                    }
                    HStack(spacing: 6) {
                        if model.folderURLs.count > 1 {
                            Label(script.folderName, systemImage: "folder")
                                .lineLimit(1)
                                .truncationMode(.middle)
                                .help(script.url.deletingLastPathComponent().path)
                        }
                        if model.isRunning(script.id) {
                            Label("Выполняется", systemImage: "play.circle.fill")
                                .foregroundStyle(Color.accentColor)
                                .lineLimit(1)
                        } else if let lastRunDate = model.lastRunDate(for: script) {
                            Label {
                                Text(lastRunDate, format: .dateTime.day().month().hour().minute())
                            } icon: {
                                Image(systemName: "clock")
                            }
                            .lineLimit(1)
                            .help(lastRunDate.formatted(date: .complete, time: .complete))
                        }
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(.tertiary)
                }
                .frame(maxWidth: .infinity, alignment: .leading)
                .contentShape(Rectangle())
            }
            .buttonStyle(.plain)
            .frame(maxWidth: .infinity, alignment: .leading)
            .simultaneousGesture(
                // Double click runs the script; it is stopped from the terminal toolbar.
                TapGesture(count: 2).onEnded {
                    model.selectedScriptID = script.id
                    if !model.isRunning(script.id) { model.run(script) }
                }
            )
        }
        .padding(.leading, 5)
        .padding(.trailing, 9)
        .padding(.vertical, 6)
        .contentShape(Rectangle())
        .background {
            if isDropTarget {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(Color.accentColor.opacity(colorScheme == .dark ? 0.20 : 0.14))
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(0.55), lineWidth: 1.5)
                    }
            } else if model.selectedScriptID == script.id {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .fill(selectionColor)
                    .overlay {
                        RoundedRectangle(cornerRadius: 8, style: .continuous)
                            .strokeBorder(Color.accentColor.opacity(colorScheme == .dark ? 0.18 : 0.12))
                    }
            } else {
                RoundedRectangle(cornerRadius: 8, style: .continuous)
                    .strokeBorder(Color.primary.opacity(colorScheme == .dark ? 0.16 : 0.12), lineWidth: 1)
            }
        }
        .onChange(of: noteFieldIsFocused) { _, hasFocus in
            if !hasFocus { isEditingNote = false }
        }
        .onChange(of: model.selectedScriptID) { _, selectedID in
            if selectedID != script.id { finishEditingNote() }
        }
        .listRowInsets(EdgeInsets(top: 2, leading: 2, bottom: 2, trailing: 6))
        .listRowBackground(Color.clear)
        .dropDestination(for: String.self) { draggedIDs, _ in
            guard let draggedID = draggedIDs.first else { return false }
            model.moveScript(withID: draggedID, to: script.id)
            return true
        } isTargeted: { targeted in
            isDropTarget = targeted
        }
        .contextMenu { contextMenuItems }
        .help("Двойной клик — запустить. Правая кнопка — другие действия.")
    }

    @ViewBuilder
    private var contextMenuItems: some View {
        if model.isRunning(script.id) {
            Button("Остановить", systemImage: "stop.fill") { model.stopRunningScript(script.id) }
        } else {
            Button("Запустить", systemImage: "play.fill") {
                model.selectedScriptID = script.id
                model.run(script)
            }
        }
        Divider()
        Button("Открыть в редакторе", systemImage: "pencil") {
            model.selectedScriptID = script.id
            openWindow(id: "script-editor", value: script.id)
        }
        Button("Изменить примечание", systemImage: "text.bubble") { beginEditingNote() }
        if !model.groups.isEmpty {
            Menu("Группа") {
                Button {
                    model.assign(script, to: nil)
                } label: {
                    if model.groupID(for: script) == nil { Label("Без группы", systemImage: "checkmark") }
                    else { Text("Без группы") }
                }
                Divider()
                ForEach(model.groups) { group in
                    Button {
                        model.assign(script, to: group.id)
                    } label: {
                        if model.groupID(for: script) == group.id { Label(group.name, systemImage: "checkmark") }
                        else { Text(group.name) }
                    }
                }
            }
        }
        Divider()
        Button("Показать в Finder", systemImage: "folder") {
            NSWorkspace.shared.activateFileViewerSelecting([script.url])
        }
        Button("Скопировать путь", systemImage: "doc.on.doc") {
            let pasteboard = NSPasteboard.general
            pasteboard.clearContents()
            pasteboard.setString(script.url.path, forType: .string)
        }
    }

    private func beginEditingNote() {
        model.selectedScriptID = script.id
        isEditingNote = true
        // Focus after the context menu has closed.
        Task { @MainActor in noteFieldIsFocused = true }
    }

    private var selectionColor: Color {
        colorScheme == .dark
            ? Color.accentColor.opacity(0.11)
            : Color.accentColor.opacity(0.09)
    }

    private func finishEditingNote() {
        noteFieldIsFocused = false
        isEditingNote = false
    }
}

private struct TerminalOutputView: View {
    @EnvironmentObject private var model: ScriptLibrary
    @Environment(\.colorScheme) private var colorScheme
    @AppStorage("terminalFontSize") private var terminalFontSize = 13.0
    @AppStorage("terminalLineWrapping") private var terminalLineWrapping = true
    @State private var terminalInput = ""
    @State private var secureTerminalInput = false
    @State private var showingTerminalKeys = false
    @State private var showingArguments = false
    @State private var didCopyOutput = false
    @FocusState private var inputIsFocused: Bool

    var body: some View {
        VStack(spacing: 0) {
            HStack {
                HStack(alignment: .firstTextBaseline, spacing: 8) {
                    Label(statusText, systemImage: statusIcon)
                        .foregroundStyle(statusColor)
                    if !model.isSelectedScriptRunning,
                       model.terminationStatus != nil,
                       let id = model.selectedScriptID,
                       let script = model.script(withID: id),
                       let date = model.lastRunDate(for: script) {
                        Text(date, format: .dateTime.day().month().hour().minute())
                            .foregroundStyle(.secondary)
                            .lineLimit(1)
                            .help(date.formatted(date: .complete, time: .complete))
                    }
                }
                Spacer()
                if didCopyOutput {
                    Label("Скопировано", systemImage: "checkmark.circle.fill")
                        .font(.caption)
                        .foregroundStyle(.green)
                        .transition(.opacity)
                }
                Menu {
                    Button("Копировать весь вывод") {
                        copyToPasteboard(model.output)
                    }
                    .keyboardShortcut("c", modifiers: [.command, .shift])

                    Button("Копировать только результат") {
                        copyToPasteboard(outputWithoutServiceLines)
                    }

                    Divider()

                    Button("Копировать вывод как изображение") {
                        copyOutputAsImage()
                    }
                } label: {
                    Image(systemName: "doc.on.doc")
                }
                .menuStyle(.borderlessButton)
                .fixedSize()
                .disabled(model.output.isEmpty || model.isSelectedScriptRunning)
                .help("Копировать вывод. Выделенный фрагмент также можно скопировать сочетанием ⌘C")
                Button {
                    showingArguments.toggle()
                } label: {
                    Label("Аргументы", systemImage: showingArguments ? "chevron.up" : "chevron.down")
                }
                .help(showingArguments ? "Скрыть аргументы" : "Показать аргументы запуска")
                Button {
                    if model.isSelectedScriptRunning {
                        model.stopRunningScript()
                    } else if let id = model.selectedScriptID, let script = model.script(withID: id) {
                        model.run(script)
                    }
                } label: {
                    Label(
                        model.isSelectedScriptRunning ? "Остановить" : "Запустить",
                        systemImage: model.isSelectedScriptRunning ? "stop.fill" : "play.fill"
                    )
                    .foregroundStyle(model.isSelectedScriptRunning ? Color.red : Color.accentColor)
                }
                .disabled(model.selectedScriptID == nil)
                .keyboardShortcut(.return, modifiers: .command)
                .help(model.isSelectedScriptRunning
                      ? "Остановить выбранный скрипт (⌘↩)"
                      : "Запустить выбранный скрипт (⌘↩). Также — двойной клик по скрипту в списке.")
                Button("Очистить") { model.clearOutput() }
                    .disabled(model.isSelectedScriptRunning)
            }
            .padding(12)
            Divider()
            if showingArguments {
            HStack(spacing: 8) {
                Text("Аргументы:")
                    .foregroundStyle(.secondary)
                TextField("", text: Binding(
                    get: { model.selectedScriptID.map { model.arguments(for: $0) } ?? "" },
                    set: { value in
                        if let id = model.selectedScriptID { model.setArguments(value, for: id) }
                    }
                ))
                .textFieldStyle(.roundedBorder)
                .font(.system(size: 12, design: .monospaced))
                .disabled(model.selectedScriptID == nil || model.isSelectedScriptRunning)
                .help("Только параметры, без имени скрипта. Значения с пробелами заключайте в кавычки. Сохраняются для каждого скрипта.")
                Menu {
                    Button("Без аргументов") {
                        if let id = model.selectedScriptID { model.setArguments("", for: id) }
                    }
                    if let id = model.selectedScriptID {
                        let history = model.argumentHistory(for: id).filter { !$0.isEmpty }
                        if !history.isEmpty {
                            Divider()
                            ForEach(history, id: \.self) { value in
                                Button(value) { model.setArguments(value, for: id) }
                            }
                        }
                    }
                } label: {
                    Label("История", systemImage: "clock.arrow.circlepath")
                }
                .disabled(model.selectedScriptID == nil || model.isSelectedScriptRunning)
            }
            .padding(.horizontal, 12)
            .padding(.vertical, 8)
            Divider()
            }
            TerminalOutputTextView(
                text: model.output,
                cursor: model.isSelectedScriptRunning ? model.terminalCursor : nil,
                scriptID: model.selectedScriptID,
                fontSize: terminalFontSize,
                wrapsLines: terminalLineWrapping,
                onMiddleClickCopy: showCopyConfirmation
            )
            Divider()
            HStack(spacing: 8) {
                Image(systemName: "chevron.right")
                    .foregroundStyle(model.isSelectedScriptRunning ? Color.accentColor : Color.secondary.opacity(0.45))
                Group {
                    if secureTerminalInput {
                        SecureField("Пароль или секрет…", text: $terminalInput)
                    } else {
                        TextField("Введите ответ для скрипта…", text: $terminalInput)
                    }
                }
                    .textFieldStyle(.plain)
                    .font(.system(size: terminalFontSize, design: .monospaced))
                    .focused($inputIsFocused)
                    .disabled(!model.isSelectedScriptRunning)
                    .onSubmit { sendTerminalInput() }
                Button {
                    secureTerminalInput.toggle()
                    inputIsFocused = true
                } label: {
                    Image(systemName: secureTerminalInput ? "eye.slash" : "eye")
                }
                .buttonStyle(.borderless)
                .help("Скрывать ввод в поле (для паролей)")
                Button {
                    showingTerminalKeys.toggle()
                } label: {
                    Image(systemName: showingTerminalKeys ? "keyboard.chevron.compact.down" : "keyboard")
                }
                .buttonStyle(.borderless)
                .help(showingTerminalKeys ? "Скрыть управляющие клавиши" : "Показать управляющие клавиши")
                .accessibilityLabel("Управляющие клавиши")
                .accessibilityValue(showingTerminalKeys ? "Развёрнуты" : "Свёрнуты")
                Button { sendTerminalInput() } label: {
                    Image(systemName: "arrow.up.circle.fill")
                }
                .buttonStyle(.borderless)
                .disabled(!model.isSelectedScriptRunning)
                .help("Отправить ввод")
            }
            .padding(.horizontal, 14)
            .padding(.vertical, 10)
            .background(.bar)
            if showingTerminalKeys {
            HStack(spacing: 10) {
                Button("Enter") { sendTerminalInput() }
                terminalKey("↑", value: "\u{1B}[A")
                terminalKey("↓", value: "\u{1B}[B")
                terminalKey("←", value: "\u{1B}[D")
                terminalKey("→", value: "\u{1B}[C")
                terminalKey("Tab", value: "\t")
                terminalKey("Пробел", value: " ")
                terminalKey("Ctrl+C", value: "\u{03}")
                terminalKey("Ctrl+D", value: "\u{04}")
                Spacer(minLength: 0)
            }
            .controlSize(.small)
            .padding(.horizontal, 12)
            .padding(.vertical, 6)
            .disabled(!model.isSelectedScriptRunning)
            }
        }
        .onChange(of: model.selectedScriptID.flatMap { model.sessionID(for: $0) }) { _, session in
            terminalInput = ""
            secureTerminalInput = false
            inputIsFocused = session != nil
        }
    }

    private var statusText: String {
        if model.isSelectedScriptRunning { return "Выполняется" }
        if let code = model.terminationStatus { return code == 0 ? "Завершено" : "Ошибка (код \(code))" }
        return "Терминал"
    }
    private var statusIcon: String {
        if model.isSelectedScriptRunning { return "circle.fill" }
        if model.terminationStatus == 0 { return "checkmark.circle.fill" }
        if model.terminationStatus != nil { return "exclamationmark.triangle.fill" }
        return "terminal"
    }
    private var statusColor: Color {
        if model.isSelectedScriptRunning { return .orange }
        if model.terminationStatus == 0 { return .green }
        if model.terminationStatus != nil { return .red }
        return .secondary
    }

    private func sendTerminalInput() {
        guard model.isSelectedScriptRunning else { return }
        model.sendInput(terminalInput)
        terminalInput = ""
        inputIsFocused = true
    }

    private func terminalKey(_ title: String, value: String) -> some View {
        Button(title) {
            guard model.isSelectedScriptRunning else { return }
            model.sendTerminalKey(value)
            inputIsFocused = true
        }
    }

    private var outputWithoutServiceLines: String {
        var lines = model.output.components(separatedBy: .newlines)
        if lines.first?.hasPrefix("$ ") == true {
            lines.removeFirst()
            while lines.first?.isEmpty == true { lines.removeFirst() }
        }
        while let last = lines.last,
              last.isEmpty || last.hasPrefix("[Процесс завершён") || last == "[Остановка процесса…]" {
            lines.removeLast()
        }
        return lines.joined(separator: "\n")
    }

    private func copyToPasteboard(_ text: String) {
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(text, forType: .string)
        showCopyConfirmation()
    }

    private func copyOutputAsImage() {
        let style = TerminalImageRenderer.Style(fontSize: terminalFontSize, isDark: colorScheme == .dark)
        let image = TerminalImageRenderer.image(for: model.output, style: style)
        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.writeObjects([image])
        showCopyConfirmation()
    }

    private func showCopyConfirmation() {
        withAnimation { didCopyOutput = true }
        DispatchQueue.main.asyncAfter(deadline: .now() + 1.5) {
            withAnimation { didCopyOutput = false }
        }
    }
}

private struct TerminalOutputTextView: NSViewRepresentable {
    let text: String
    let cursor: Int?
    let scriptID: String?
    let fontSize: Double
    let wrapsLines: Bool
    let onMiddleClickCopy: () -> Void

    func makeCoordinator() -> Coordinator {
        Coordinator(onMiddleClickCopy: onMiddleClickCopy)
    }

    func makeNSView(context: Context) -> NSScrollView {
        let scrollView = NSScrollView()
        scrollView.hasVerticalScroller = true
        scrollView.autohidesScrollers = true
        scrollView.borderType = .noBorder
        scrollView.drawsBackground = true
        scrollView.backgroundColor = .textBackgroundColor

        let textView = MiddleClickTextView()
        textView.isEditable = false
        textView.isSelectable = true
        textView.isRichText = false
        textView.drawsBackground = true
        textView.backgroundColor = .textBackgroundColor
        textView.textColor = .labelColor
        textView.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
        textView.textContainerInset = NSSize(width: 14, height: 14)
        textView.middleClickAction = context.coordinator.didCopyLine
        textView.string = text
        scrollView.documentView = textView
        configureWrapping(textView: textView, scrollView: scrollView)
        context.coordinator.observeScrolling(in: scrollView)
        context.coordinator.scheduleFollow()
        return scrollView
    }

    func updateNSView(_ scrollView: NSScrollView, context: Context) {
        guard let textView = scrollView.documentView as? MiddleClickTextView else { return }
        let coordinator = context.coordinator
        let switched = coordinator.scriptID != scriptID
        if switched {
            coordinator.scriptID = scriptID
            coordinator.followsOutput = true
            textView.setSelectedRange(NSRange(location: 0, length: 0))
        }
        coordinator.onMiddleClickCopy = onMiddleClickCopy
        let changedStyle = coordinator.fontSize != fontSize || coordinator.wraps != wrapsLines
        if changedStyle {
            coordinator.fontSize = fontSize
            coordinator.wraps = wrapsLines
            textView.font = .monospacedSystemFont(ofSize: fontSize, weight: .regular)
            configureWrapping(textView: textView, scrollView: scrollView)
        }
        if switched || changedStyle || coordinator.cursor != cursor || coordinator.pendingText != text {
            coordinator.cursor = cursor
            coordinator.pendingText = text
            coordinator.scheduleFollow()
        }
    }

    private func configureWrapping(textView: NSTextView, scrollView: NSScrollView) {
        scrollView.hasHorizontalScroller = !wrapsLines
        textView.isHorizontallyResizable = !wrapsLines
        textView.autoresizingMask = wrapsLines ? [.width] : []
        textView.textContainer?.widthTracksTextView = wrapsLines
        textView.textContainer?.containerSize = NSSize(
            width: wrapsLines ? max(scrollView.contentSize.width, 1) : CGFloat.greatestFiniteMagnitude,
            height: CGFloat.greatestFiniteMagnitude
        )
        if wrapsLines {
            textView.frame.size.width = max(scrollView.contentSize.width, 1)
        }
    }

    @MainActor
    final class Coordinator: NSObject {
        var onMiddleClickCopy: () -> Void
        private weak var scrollView: NSScrollView?
        var followsOutput = true
        var cursor: Int?
        var scriptID: String?
        var isUpdating = false
        var fontSize: Double?
        var wraps: Bool?
        var pendingText: String?
        private var followScheduled = false

        init(onMiddleClickCopy: @escaping () -> Void) {
            self.onMiddleClickCopy = onMiddleClickCopy
            super.init()
        }

        deinit { NotificationCenter.default.removeObserver(self) }

        func observeScrolling(in scrollView: NSScrollView) {
            self.scrollView = scrollView
            scrollView.contentView.postsBoundsChangedNotifications = true
            NotificationCenter.default.addObserver(self, selector: #selector(viewportChanged), name: NSView.boundsDidChangeNotification, object: scrollView.contentView)
        }

        @objc private func viewportChanged() {
            guard !isUpdating, let scrollView, let document = scrollView.documentView else { return }
            // Text layout can change clip bounds after updateNSView has returned.
            // Only a user scroll may detach the viewport from the live tail.
            guard let event = NSApp.currentEvent,
                  event.type == .scrollWheel || event.type == .leftMouseDragged else { return }
            // User scrolling to the bottom reattaches even when no new output arrives.
            let distance = document.frame.height - scrollView.contentView.bounds.maxY
            followsOutput = distance <= 24
        }

        func scheduleFollow() {
            guard !followScheduled else { return }
            followScheduled = true
            DispatchQueue.main.asyncAfter(deadline: .now() + .milliseconds(32)) { [weak self] in
                guard let self else { return }
                self.followScheduled = false
                self.render()
            }
        }

        private func render() {
            guard let scrollView, let view = scrollView.documentView as? NSTextView,
                  let storage = view.textStorage, let layout = view.layoutManager,
                  let container = view.textContainer else { return }
            isUpdating = true
            defer { isUpdating = false }
            let clip = scrollView.contentView
            let origin = clip.bounds.origin
            let selection = view.selectedRange()
            if let text = pendingText, view.string != text {
                // Keep unchanged lines and their layout intact across PTY redraws.
                let prefix = view.string.commonPrefix(with: text, options: .literal)
                let start = prefix.utf16.count
                // Empty storage has no font to inherit when a new session starts.
                let suffix = NSAttributedString(
                    string: (text as NSString).substring(from: start),
                    attributes: [
                        .font: NSFont.monospacedSystemFont(ofSize: fontSize ?? 13, weight: .regular),
                        .foregroundColor: NSColor.labelColor,
                        .ligature: 0
                    ]
                )
                storage.replaceCharacters(in: NSRange(location: start, length: storage.length - start),
                                          with: suffix)
                let location = min(selection.location, storage.length)
                view.setSelectedRange(NSRange(location: location, length: min(selection.length, storage.length - location)))
            }
            scrollView.layoutSubtreeIfNeeded()
            layout.ensureLayout(for: container)
            let end = max(layout.usedRect(for: container).maxY, layout.extraLineFragmentRect.maxY)
            let height = max(clip.bounds.height, ceil(end + view.textContainerInset.height * 2))
            if abs(view.frame.height - height) > 0.5 {
                view.setFrameSize(NSSize(width: view.frame.width, height: height))
            }
            let bottom = max(0, height - clip.bounds.height)
            var y = min(bottom, max(0, origin.y))
            if followsOutput && selection.length == 0 {
                if let cursor, cursor >= 0, cursor < storage.length {
                    let glyph = layout.glyphIndexForCharacter(at: cursor)
                    let line = layout.lineFragmentRect(forGlyphAt: glyph, effectiveRange: nil)
                    let top = line.minY + view.textContainerOrigin.y
                    // Reveal only the part outside the viewport, without recentering.
                    y = max(0, min(bottom, min(top, max(y, top + line.height - clip.bounds.height))))
                } else {
                    y = bottom
                }
            }
            if abs(clip.bounds.minY - y) > 0.5 || clip.bounds.minX != origin.x {
                clip.scroll(to: NSPoint(x: origin.x, y: y))
                scrollView.reflectScrolledClipView(clip)
            }
        }

        func didCopyLine() {
            onMiddleClickCopy()
        }
    }
}

private final class MiddleClickTextView: NSTextView {
    var middleClickAction: (() -> Void)?

    override func otherMouseDown(with event: NSEvent) {
        guard event.buttonNumber == 2 else {
            super.otherMouseDown(with: event)
            return
        }

        let point = convert(event.locationInWindow, from: nil)
        let index = characterIndexForInsertion(at: point)
        let source = string as NSString
        guard source.length > 0, index <= source.length else { return }

        let safeIndex = min(index, source.length - 1)
        let lineRange = source.lineRange(for: NSRange(location: safeIndex, length: 0))
        let line = source.substring(with: lineRange)
        let cleaned = line.replacingOccurrences(
            of: #"[ \t\r\n]+$"#,
            with: "",
            options: .regularExpression
        )

        let pasteboard = NSPasteboard.general
        pasteboard.clearContents()
        pasteboard.setString(cleaned, forType: .string)
        middleClickAction?()
    }
}
