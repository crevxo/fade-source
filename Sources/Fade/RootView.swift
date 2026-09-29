import SwiftUI
import ServiceManagement
import AppKit

struct RootView: View {
    @Bindable var store: Store
    var updater = Updater.shared
    @State private var draft = ""
    /// A time chosen for the task being typed. Cleared once the task is added.
    @State private var pendingReminder: Date?
    @State private var pickingReminder = false
    @State private var contentHeight: CGFloat = 0
    @State private var draggingID: UUID?
    @State private var insertionGap: Int?
    @State private var rowHeights: [UUID: CGFloat] = [:]
    @FocusState private var composerFocused: Bool

    /// A ScrollView has no natural height, and a menu bar window sizes itself to
    /// its content — left alone the list collapses to nothing. So we measure the
    /// tasks and hand the ScrollView that height, capped so long lists scroll.
    private var listHeight: CGFloat {
        min(max(contentHeight, 60), 380)
    }

    var body: some View {
        VStack(spacing: 0) {
            if let release = updater.available {
                updateBanner(release)
                Divider().opacity(0.5)
            }
            if let message = updater.failureMessage ?? store.persistenceError {
                failureBanner(message)
                Divider().opacity(0.5)
            }
            composer
            Divider().opacity(0.5)
            list
            Divider().opacity(0.5)
            footer
        }
        .frame(width: 320)
        // The menu bar window is translucent by default, which washes the list
        // out over bright wallpapers. A solid fill keeps text and the priority
        // stripes the same on any background.
        .background { Color(nsColor: .windowBackgroundColor).ignoresSafeArea() }
        .onAppear {
            composerFocused = true
            // The user can change this in System Settings while we're closed.
            store.refreshLoginItemStatus()
        }
    }

    /// Sits above the composer, takes no action on its own, and is gone for the
    /// rest of the launch once dismissed.
    private func updateBanner(_ release: Updater.Release) -> some View {
        HStack(spacing: 8) {
            Text("A new version (v\(release.version)) is available.")
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
                .lineLimit(2)
                .fixedSize(horizontal: false, vertical: true)

            Spacer(minLength: 4)

            Button("Later") { updater.dismiss() }
                .buttonStyle(.plain)
                .font(.system(size: 11))
                .foregroundStyle(.tertiary)

            Button(updater.isInstalling ? "Updating…" : "Update") { updater.install() }
                .buttonStyle(.plain)
                .font(.system(size: 11, weight: .medium))
                .foregroundStyle(.tint)
                .disabled(updater.isInstalling)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private func failureBanner(_ message: String) -> some View {
        HStack(spacing: 8) {
            Text(message)
                .font(.system(size: 11))
                .foregroundStyle(.secondary)
            Spacer(minLength: 4)
            if updater.failureMessage != nil {
                Button("Dismiss") { updater.dismissFailure() }
                    .buttonStyle(.plain)
                    .font(.system(size: 11, weight: .medium))
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    // MARK: - Composer

    private var composer: some View {
        HStack(spacing: 9) {
            Image(systemName: "plus")
                .font(.system(size: 12, weight: .semibold))
                .foregroundStyle(draft.isEmpty ? .tertiary : .primary)
            TextField("What needs doing?", text: $draft)
                .textFieldStyle(.plain)
                .font(.system(size: 13))
                .focused($composerFocused)
                .onSubmit(submit)
            reminderButton
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 12)
    }

    /// Leave it alone and the task is an ordinary Fade task. Give it a time and
    /// it also goes to Reminders, and from there to the iPhone.
    private var reminderButton: some View {
        Button { pickingReminder.toggle() } label: {
            HStack(spacing: 4) {
                Image(systemName: pendingReminder == nil ? "bell" : "bell.fill")
                    .font(.system(size: 11))
                if let at = pendingReminder {
                    Text(ReminderTime.short(at))
                        .font(.system(size: 11))
                        .lineLimit(1)
                }
            }
            .foregroundStyle(pendingReminder == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
            .contentShape(Rectangle())
        }
        .buttonStyle(.plain)
        .help(pendingReminder == nil ? "Remind me" : "Change or remove the reminder")
        .popover(isPresented: $pickingReminder, arrowEdge: .bottom) {
            ReminderPicker(
                current: pendingReminder,
                access: store.reminderAccess,
                onPick: { date in
                    pendingReminder = date
                    pickingReminder = false
                    composerFocused = true
                },
                onOpenSettings: store.openReminderSettings
            )
        }
    }

    private func submit() {
        guard !draft.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty else { return }
        store.add(draft, remindAt: pendingReminder)
        draft = ""
        pendingReminder = nil
    }

    // MARK: - List

    private var list: some View {
        ScrollView {
            VStack(alignment: .leading, spacing: 1) {
                if store.items.isEmpty {
                    emptyState
                }

                let ordered = store.active
                ForEach(Array(ordered.enumerated()), id: \.element.id) { index, item in
                    insertionLine(at: index)
                    TaskRow(
                        item: item,
                        store: store,
                        isSource: draggingID == item.id,
                        onHeight: { rowHeights[item.id] = $0 },
                        onDragChanged: { dragChanged(item, by: $0, in: ordered) },
                        onDragEnded: { dragEnded(item, in: ordered) }
                    )
                }
                insertionLine(at: ordered.count)

                if !store.completed.isEmpty {
                    sectionHeader
                    ForEach(store.completed) { item in
                        TaskRow(item: item, store: store)
                    }
                }
            }
            .padding(.vertical, 6)
            .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { contentHeight = $0 }
        }
        .frame(height: listHeight)
        .scrollBounceBehavior(.basedOnSize)
    }

    // MARK: - Reordering

    /// Drawn in a zero-height container so showing it never nudges the list.
    @ViewBuilder
    private func insertionLine(at gap: Int) -> some View {
        if draggingID != nil, insertionGap == gap {
            Color.clear
                .frame(height: 0)
                .overlay {
                    Capsule()
                        .fill(.tint)
                        .frame(height: 2)
                        .padding(.horizontal, 12)
                }
        }
    }

    /// Nothing in the list moves while you drag — only the line does. Gaps are
    /// numbered from above row 0 to below the last row, so dragging downward
    /// lands you *after* the row you're pointing at.
    private func dragChanged(_ item: TodoItem, by dy: CGFloat, in ordered: [TodoItem]) {
        draggingID = item.id
        guard let from = ordered.firstIndex(where: { $0.id == item.id }) else { return }

        // Priority owns the sort, so a task dropped outside its own level would
        // just snap back. Same-priority tasks are contiguous in `ordered`, so
        // clamping to that run means the line only ever points at slots the
        // drop can actually honour.
        let band = ordered.indices.filter { ordered[$0].priority == item.priority }
        guard let first = band.first, let last = band.last else { return }

        var target = from
        var distance: CGFloat = 0
        if dy > 0, from < last {
            for index in (from + 1)...last {
                distance += (height(at: index - 1, in: ordered) + height(at: index, in: ordered)) / 2
                if dy >= distance { target = index }
            }
        } else if dy < 0, from > first {
            for index in stride(from: from - 1, through: first, by: -1) {
                distance += (height(at: index + 1, in: ordered) + height(at: index, in: ordered)) / 2
                if -dy >= distance { target = index }
            }
        }
        let gap = target > from ? target + 1 : target
        // Hide the line where dropping would change nothing.
        insertionGap = (gap == from || gap == from + 1) ? nil : gap
    }

    private func height(at index: Int, in ordered: [TodoItem]) -> CGFloat {
        max(rowHeights[ordered[index].id] ?? 26, 12)
    }

    private func dragEnded(_ item: TodoItem, in ordered: [TodoItem]) {
        defer {
            draggingID = nil
            insertionGap = nil
        }
        guard let gap = insertionGap,
              let from = ordered.firstIndex(where: { $0.id == item.id }) else { return }
        withAnimation(.snappy(duration: 0.2)) {
            store.move(item, to: gap > from ? gap - 1 : gap)
        }
    }

    private var emptyState: some View {
        VStack(spacing: 5) {
            Image(systemName: "checkmark.circle")
                .font(.system(size: 22, weight: .light))
                .foregroundStyle(.quaternary)
            Text("Nothing on the list")
                .font(.system(size: 12))
                .foregroundStyle(.tertiary)
        }
        .frame(maxWidth: .infinity)
        .padding(.vertical, 28)
    }

    private var sectionHeader: some View {
        HStack {
            Text("Completed")
                .font(.system(size: 10, weight: .semibold))
                .foregroundStyle(.tertiary)
                .textCase(.uppercase)
                .tracking(0.6)
            Spacer()
            Button("Clear") { store.clearCompleted() }
                .buttonStyle(.plain)
                .font(.system(size: 10, weight: .medium))
                .foregroundStyle(.tertiary)
        }
        .padding(.horizontal, 14)
        .padding(.top, 12)
        .padding(.bottom, 4)
    }

    // MARK: - Footer

    private var footer: some View {
        HStack(spacing: 0) {
            Menu {
                Picker("Finished tasks disappear", selection: $store.autoDelete) {
                    ForEach(AutoDeleteInterval.allCases) { option in
                        Text(option.label).tag(option)
                    }
                }
                .pickerStyle(.inline)

                Divider()

                Toggle("Show count in menu bar", isOn: $store.showCountInMenuBar)
                Toggle("Animate completing tasks", isOn: $store.animateCompletion)
                Toggle("Open at login", isOn: $store.launchAtLogin)

                if store.loginItemNeedsApproval {
                    Button("Allow Fade in Login Items…") {
                        store.openLoginItemSettings()
                    }
                }
            } label: {
                Image(systemName: "gearshape")
                    .font(.system(size: 11))
            }
            .menuStyle(.borderlessButton)
            .menuIndicator(.hidden)
            .fixedSize()

            Spacer()

            Text(statusLine)
                .font(.system(size: 10))
                .foregroundStyle(.tertiary)

            Spacer()

            Button {
                NSApp.terminate(nil)
            } label: {
                Image(systemName: "power")
                    .font(.system(size: 11))
            }
            .buttonStyle(.plain)
            .foregroundStyle(.secondary)
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 9)
    }

    private var statusLine: String {
        let count = store.activeCount
        let tasks = count == 1 ? "1 task left" : "\(count) tasks left"
        guard store.autoDelete != .never else { return tasks }
        return "\(tasks) · clears \(store.autoDelete.label.lowercased())"
    }
}

// MARK: - Row

private struct TaskRow: View {
    let item: TodoItem
    let store: Store
    var isSource: Bool = false
    var onHeight: (CGFloat) -> Void = { _ in }
    var onDragChanged: (CGFloat) -> Void = { _ in }
    var onDragEnded: () -> Void = {}
    @State private var hovering = false
    // Drive the checkbox/strikethrough visually ahead of the model so the
    // sequence (strike, then fade, then actually move to Completed) can play
    // out before `item.isComplete` — and the list re-sort — ever flips.
    @State private var completing = false
    @State private var fadingOut = false
    /// Held here rather than on the bell, which only exists while hovering:
    /// moving into the popover would otherwise take the bell, and the popover
    /// with it, away.
    @State private var pickingReminder = false

    private var showsComplete: Bool { item.isComplete || completing }

    var body: some View {
        if item.isComplete {
            row
                .transition(.asymmetric(
                    insertion: .move(edge: .top).combined(with: .opacity),
                    removal: .opacity
                ))
        } else {
            row
                // The task itself holds still; it only dims so you can see which
                // one you picked up. `minimumDistance` leaves clicks to the buttons.
                .opacity(isSource ? 0.45 : 1)
                // Each row measures itself and hands its own height to the drag,
                // so a two-line task can't skew the step size for every other row.
                .onGeometryChange(for: CGFloat.self) { $0.size.height } action: { onHeight($0) }
                .simultaneousGesture(
                    DragGesture(minimumDistance: 4)
                        .onChanged { onDragChanged($0.translation.height) }
                        .onEnded { _ in onDragEnded() }
                )
        }
    }

    private var row: some View {
        HStack(alignment: .firstTextBaseline, spacing: 9) {
            Button(action: complete) {
                Image(systemName: showsComplete ? "checkmark.circle.fill" : "circle")
                    .font(.system(size: 13))
                    .foregroundStyle(showsComplete ? AnyShapeStyle(.tint) : AnyShapeStyle(.tertiary))
            }
            .buttonStyle(.plain)

            VStack(alignment: .leading, spacing: 2) {
                Text(item.title)
                    .font(.system(size: 13))
                    .foregroundStyle(titleStyle)
                    .lineLimit(2)
                    .fixedSize(horizontal: false, vertical: true)
                    // A real .strikethrough() just appears; this draws the line
                    // across instead. Its pace is set by the withAnimation that
                    // flips `completing`/`fadingOut` in complete() below, not by
                    // a blanket modifier here.
                    .overlay {
                        GeometryReader { geo in
                            // A wrapped title is 1 or 2 lines tall; one capsule
                            // fixed to the block's vertical center only ever
                            // struck the top line and left the second bare.
                            // Draw one capsule per line instead.
                            let lines = max(1, Int((geo.size.height / Self.lineHeight).rounded()))
                            ForEach(0..<lines, id: \.self) { line in
                                Capsule()
                                    .fill(.secondary)
                                    .frame(height: 1)
                                    .frame(maxWidth: .infinity, alignment: .leading)
                                    .position(x: geo.size.width / 2, y: Self.lineHeight * (CGFloat(line) + 0.5))
                                    .scaleEffect(x: showsComplete ? 1 : 0, y: 1, anchor: .leading)
                            }
                        }
                    }

                if let at = item.remindAt, !item.isComplete {
                    HStack(spacing: 3) {
                        Image(systemName: "bell.fill")
                            .font(.system(size: 8))
                        Text(ReminderTime.short(at, now: store.now))
                    }
                    .font(.system(size: 10))
                    .foregroundStyle(at < store.now ? AnyShapeStyle(.orange) : AnyShapeStyle(.secondary))
                    .help("Also in Reminders")
                }
            }

            Spacer(minLength: 4)

            if hovering || pickingReminder {
                HStack(spacing: 7) {
                    if !item.isComplete {
                        Button { pickingReminder = true } label: {
                            Image(systemName: item.remindAt == nil ? "bell" : "bell.fill")
                                .font(.system(size: 10))
                                .foregroundStyle(item.remindAt == nil ? AnyShapeStyle(.tertiary) : AnyShapeStyle(.tint))
                        }
                        .buttonStyle(.plain)
                        .help(item.remindAt == nil ? "Remind me" : "Change or remove the reminder")
                        priorityMenu
                    }
                    Button {
                        withAnimation(.snappy(duration: 0.18)) { store.delete(item) }
                    } label: {
                        Image(systemName: "xmark")
                            .font(.system(size: 9, weight: .semibold))
                            .foregroundStyle(.tertiary)
                    }
                    .buttonStyle(.plain)
                    .help("Delete now")
                }
            } else if let remaining = store.timeRemaining(for: item) {
                Text(Self.countdown(remaining))
                    .font(.system(size: 10, design: .rounded))
                    .foregroundStyle(.quaternary)
                    .help("Disappears on its own")
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 5)
        .background(
            RoundedRectangle(cornerRadius: 5)
                .fill(hovering ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear))
                .padding(.horizontal, 8)
        )
        // Priority has to be readable without hovering, so high-priority tasks
        // carry a stripe. Normal shows nothing; low simply sits back.
        .overlay(alignment: .leading) {
            if item.priority == .high && !item.isComplete {
                Capsule()
                    .fill(.orange)
                    .frame(width: 2.5)
                    .padding(.vertical, 3)
                    .padding(.leading, 8)
            }
        }
        .contentShape(Rectangle())
        .onHover { hovering = $0 }
        .popover(isPresented: $pickingReminder, arrowEdge: .trailing) {
            ReminderPicker(
                current: item.remindAt,
                access: store.reminderAccess,
                onPick: { date in
                    store.setReminder(item, at: date)
                    pickingReminder = false
                },
                onOpenSettings: store.openReminderSettings
            )
        }
        .opacity(fadingOut ? 0 : 1)
    }

    /// The task title's own line height (13pt system font), so the strike can
    /// tell how many lines it wrapped to and place one capsule per line.
    private static let lineHeight: CGFloat = {
        let font = NSFont.systemFont(ofSize: 13)
        return font.ascender - font.descender + font.leading
    }()

    private var titleStyle: AnyShapeStyle {
        if showsComplete || item.priority == .low { return AnyShapeStyle(.secondary) }
        return AnyShapeStyle(.primary)
    }

    /// Checking a task off: strike it through (slow enough to actually read
    /// as "drawing a line"), hold, fade the whole row, and only then hand it
    /// to the store — which is what actually moves it into Completed and
    /// plays that section's own slide-down transition. Unchecking, and the
    /// disabled setting, skip straight to the old instant toggle.
    private func complete() {
        guard !item.isComplete else {
            withAnimation(.snappy(duration: 0.22)) { store.toggle(item) }
            return
        }
        guard !completing else { return }
        guard store.animateCompletion else {
            withAnimation(.snappy(duration: 0.22)) { store.toggle(item) }
            return
        }

        withAnimation(.easeInOut(duration: 0.6)) { completing = true }
        Task { @MainActor in
            try? await Task.sleep(for: .milliseconds(600))
            withAnimation(.easeOut(duration: 0.25)) { fadingOut = true }
            try? await Task.sleep(for: .milliseconds(250))
            withAnimation(.snappy(duration: 0.32)) { store.toggle(item) }
        }
    }

    private var priorityMenu: some View {
        Menu {
            Picker("Priority", selection: Binding(
                get: { item.priority },
                set: { newValue in
                    withAnimation(.snappy(duration: 0.22)) {
                        store.setPriority(item, to: newValue)
                    }
                }
            )) {
                ForEach(Priority.allCases) { level in
                    Text(level.label).tag(level)
                }
            }
            .pickerStyle(.inline)
        } label: {
            Image(systemName: item.priority.symbolName)
                .font(.system(size: 9, weight: .semibold))
                .foregroundStyle(Self.tint(for: item.priority))
        }
        .menuStyle(.borderlessButton)
        .menuIndicator(.hidden)
        .fixedSize()
        .help("Priority")
    }

    /// Orange is deliberately not the app's accent — priority is a severity
    /// signal, and it shouldn't read as the same thing as "done".
    static func tint(for priority: Priority) -> AnyShapeStyle {
        switch priority {
        case .high:   return AnyShapeStyle(.orange)
        case .normal: return AnyShapeStyle(.tertiary)
        case .low:    return AnyShapeStyle(.quaternary)
        }
    }

    /// Short, glanceable countdown — "3h", "12m", "<1m".
    private static func countdown(_ seconds: TimeInterval) -> String {
        if seconds >= 3600 { return "\(Int(seconds / 3600))h" }
        if seconds >= 60 { return "\(Int(seconds / 60))m" }
        return "<1m"
    }
}
