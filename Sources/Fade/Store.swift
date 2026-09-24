import Foundation
import Observation
import ServiceManagement
import AppKit

@MainActor
@Observable
final class Store {
    static let shared = Store()

    var items: [TodoItem] = []
    private(set) var persistenceError: String?
    private var persistenceBlocked = false

    /// Bumped on a timer so "vanishes in 3h" labels stay honest without a manual refresh.
    var now: Date = .now

    @ObservationIgnored private let reminders = ReminderSync()
    /// Whether Fade may write to Reminders. Only asked the first time a task is
    /// given a time.
    private(set) var reminderAccess: ReminderSync.Access = .notAsked
    /// Bumped on every write to Reminders. A read that started before the latest
    /// write is thrown away, so a stale copy can never undo what was just done.
    @ObservationIgnored private var writeGeneration = 0

    var autoDelete: AutoDeleteInterval = .oneDay {
        didSet {
            UserDefaults.standard.set(autoDelete.rawValue, forKey: Keys.autoDelete)
            prune()
        }
    }

    var showCountInMenuBar: Bool = true {
        didSet { UserDefaults.standard.set(showCountInMenuBar, forKey: Keys.showCount) }
    }

    var animateCompletion: Bool = true {
        didSet { UserDefaults.standard.set(animateCompletion, forKey: Keys.animateCompletion) }
    }

    /// macOS owns this, not us — the user can flip it in System Settings at any
    /// time, so it's re-read rather than cached. `.requiresApproval` means they
    /// turned it off there and only they can turn it back on.
    private(set) var loginItemStatus: SMAppService.Status = SMAppService.mainApp.status

    var launchAtLogin: Bool {
        get { loginItemStatus == .enabled }
        set { setLaunchAtLogin(newValue) }
    }

    var loginItemNeedsApproval: Bool { loginItemStatus == .requiresApproval }

    func refreshLoginItemStatus() {
        loginItemStatus = SMAppService.mainApp.status
    }

    private enum Keys {
        static let autoDelete = "autoDeleteInterval"
        static let showCount = "showCountInMenuBar"
        static let animateCompletion = "animateCompletion"
    }

    /// High priority floats to the top. Within a level the list keeps its stored
    /// order, so raising one task never scrambles the rest.
    var active: [TodoItem] {
        items.filter { !$0.isComplete }
            .enumerated()
            .sorted { ($0.element.priority.rank, $0.offset) < ($1.element.priority.rank, $1.offset) }
            .map(\.element)
    }

    var completed: [TodoItem] { items.filter(\.isComplete) }

    /// Counting doesn't care about order, so this deliberately skips the sort in
    /// `active` — it's read on every menu bar redraw.
    var activeCount: Int { items.lazy.filter { !$0.isComplete }.count }

    private init() {
        let defaults = UserDefaults.standard
        if let raw = defaults.string(forKey: Keys.autoDelete),
           let stored = AutoDeleteInterval(rawValue: raw) {
            autoDelete = stored
        }
        if defaults.object(forKey: Keys.showCount) != nil {
            showCountInMenuBar = defaults.bool(forKey: Keys.showCount)
        }
        if defaults.object(forKey: Keys.animateCompletion) != nil {
            animateCompletion = defaults.bool(forKey: Keys.animateCompletion)
        }
        load()
        prune()
        startClock()
        reminderAccess = reminders.access
        reminders.onChange = { [weak self] in self?.pullFromReminders() }
        // Catch up on anything done on the iPhone while Fade was closed.
        pullFromReminders()
    }

    // MARK: - Editing

    func add(_ title: String, remindAt: Date? = nil) {
        let trimmed = title.trimmingCharacters(in: .whitespacesAndNewlines)
        guard !trimmed.isEmpty else { return }
        let item = TodoItem(title: trimmed, remindAt: remindAt)
        items.insert(item, at: 0)
        save()
        mirror(item.id)
    }

    func toggle(_ item: TodoItem) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].isComplete.toggle()
        items[index].dateCompleted = items[index].isComplete ? .now : nil
        save()
        mirror(item.id)
    }

    func delete(_ item: TodoItem) {
        let gone = items.filter { $0.id == item.id }
        items.removeAll { $0.id == item.id }
        save()
        forget(gone)
    }

    func setPriority(_ item: TodoItem, to priority: Priority) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].priority = priority
        save()
        mirror(item.id)
    }

    /// Gives a task a time, moves it, or (with nil) takes it back out of Reminders.
    func setReminder(_ item: TodoItem, at date: Date?) {
        guard let index = items.firstIndex(where: { $0.id == item.id }) else { return }
        items[index].remindAt = date
        if date == nil, let id = items[index].reminderID {
            items[index].reminderID = nil
            items[index].reminderExternalID = nil
            writeGeneration += 1
            reminders.remove(id)
        }
        save()
        mirror(item.id)
    }

    /// Lifts a task out of the list and drops it back in at `index`. Priority
    /// still wins the sort afterwards, so a task can't leave its own level.
    func move(_ item: TodoItem, to index: Int) {
        var order = active
        let finished = completed
        guard let from = order.firstIndex(where: { $0.id == item.id }),
              order.indices.contains(index), index != from else { return }
        order.insert(order.remove(at: from), at: index)
        items = order + finished
        save()
    }

    func clearCompleted() {
        let gone = items.filter(\.isComplete)
        items.removeAll { $0.isComplete }
        save()
        forget(gone)
    }

    // MARK: - Auto-delete

    /// Seconds until this task disappears on its own, or `nil` if it never will.
    func timeRemaining(for item: TodoItem) -> TimeInterval? {
        guard item.isComplete,
              let lifespan = autoDelete.seconds,
              let completedAt = item.dateCompleted else { return nil }
        return max(0, lifespan - now.timeIntervalSince(completedAt))
    }

    private func prune() {
        guard let lifespan = autoDelete.seconds else { return }
        let cutoff = Date.now.addingTimeInterval(-lifespan)
        let expired: (TodoItem) -> Bool = { item in
            guard item.isComplete else { return false }
            // load() stamps any completed task that arrived without one.
            guard let completedAt = item.dateCompleted else { return false }
            return completedAt <= cutoff
        }
        let gone = items.filter(expired)
        guard !gone.isEmpty else { return }
        items.removeAll(where: expired)
        save()
        // A task that fades out of Fade is deleted from Reminders on the same
        // schedule, so the iPhone clears it at the same moment.
        forget(gone)
    }

    private func startClock() {
        Task { [weak self] in
            while !Task.isCancelled {
                try? await Task.sleep(for: .seconds(30))
                guard let self else { return }
                // With nothing counting down there is no label to refresh and
                // nothing for prune to find, so skip the tick entirely rather
                // than redrawing every row twice a minute for no reason.
                let countingDown = self.autoDelete.seconds != nil && self.items.contains(where: \.isComplete)
                // A reminder time turns orange once it passes, so it needs the
                // clock too.
                let timed = self.items.contains { !$0.isComplete && $0.remindAt != nil }
                guard countingDown || timed else { continue }
                self.now = .now
                self.prune()
            }
        }
    }

    // MARK: - Reminders

    /// Writes one task to Reminders if it has a time, or already has a reminder.
    /// Everything else stays inside Fade.
    private func mirror(_ id: UUID) {
        guard let item = items.first(where: { $0.id == id }),
              item.remindAt != nil || item.reminderID != nil else { return }
        Task {
            let allowed = await reminders.requestAccess()
            reminderAccess = reminders.access
            guard allowed, let index = items.firstIndex(where: { $0.id == id }) else { return }
            writeGeneration += 1
            guard let linked = reminders.push(items[index]) else { return }
            if items[index].reminderID != linked.id || items[index].reminderExternalID != linked.externalID {
                items[index].reminderID = linked.id
                items[index].reminderExternalID = linked.externalID
                save()
            }
        }
    }

    /// Deletes the reminders behind tasks that just left Fade.
    private func forget(_ gone: [TodoItem]) {
        let ids = gone.compactMap(\.reminderID)
        guard !ids.isEmpty else { return }
        writeGeneration += 1
        ids.forEach(reminders.remove)
    }

    /// Reads the Fade list and folds in whatever changed there: a task checked
    /// off, renamed, moved or deleted on the iPhone.
    /// Never asks for access; without it this reads nothing and changes nothing.
    private func pullFromReminders() {
        let started = writeGeneration
        Task {
            guard let snapshot = await reminders.fetchAll() else { return }
            reminderAccess = reminders.access
            // Something was written while this was reading; its own change
            // notification will bring a fresher read.
            guard started == writeGeneration else { return }
            let merged = ReminderReconciler.reconcile(items, remote: snapshot.reminders, listExists: snapshot.listExists)
            if merged != items {
                items = merged
                save()
            }
            // Tasks timed while Reminders was unreachable go out now.
            for item in items where item.remindAt != nil && item.reminderID == nil {
                mirror(item.id)
            }
        }
    }

    /// Where the user turns Reminders access back on after saying no.
    func openReminderSettings() {
        if let url = URL(string: "x-apple.systempreferences:com.apple.preference.security?Privacy_Reminders") {
            NSWorkspace.shared.open(url)
        }
    }

    // MARK: - Persistence

    /// Resolved once. This used to be computed, which meant a directory-create
    /// syscall on every single save.
    private let storeURL: URL = {
        let base = FileManager.default
            .urls(for: .applicationSupportDirectory, in: .userDomainMask)[0]
            .appendingPathComponent("Fade", isDirectory: true)
        try? FileManager.default.createDirectory(at: base, withIntermediateDirectories: true)
        return base.appendingPathComponent("tasks.json")
    }()

    private static let decoder: JSONDecoder = {
        let decoder = JSONDecoder()
        decoder.dateDecodingStrategy = .iso8601
        return decoder
    }()

    private static let encoder: JSONEncoder = {
        let encoder = JSONEncoder()
        encoder.dateEncodingStrategy = .iso8601
        encoder.outputFormatting = [.prettyPrinted]
        return encoder
    }()

    private func load() {
        guard let data = try? Data(contentsOf: storeURL) else { return }
        do {
            items = try Self.decoder.decode([TodoItem].self, from: data)
        } catch {
            // Never overwrite a file we couldn't read. A half-written tasks.json
            // (force quit, full disk) is set aside intact rather than being
            // replaced by the next save with an empty list.
            let stamp = Int(Date.now.timeIntervalSince1970)
            let kept = storeURL.deletingLastPathComponent()
                .appendingPathComponent("tasks-damaged-\(stamp).json")
            do {
                try FileManager.default.moveItem(at: storeURL, to: kept)
                NSLog("Fade: tasks.json unreadable (\(error)) - kept a copy at \(kept.path)")
            } catch {
                persistenceBlocked = true
                persistenceError = "Tasks couldn't be loaded safely. The original file was left untouched."
                NSLog("Fade: tasks.json unreadable and could not be moved - \(error.localizedDescription)")
            }
            items = []
            return
        }

        // A finished task with no timestamp would never expire, silently
        // outliving the promise in the footer. Start its clock now.
        var stamped = false
        for index in items.indices where items[index].isComplete && items[index].dateCompleted == nil {
            items[index].dateCompleted = .now
            stamped = true
        }
        if stamped { save() }
    }

    private func save() {
        guard !persistenceBlocked else { return }
        do {
            let data = try Self.encoder.encode(items)
            try data.write(to: storeURL, options: .atomic)
            persistenceError = nil
        } catch {
            persistenceError = "Changes couldn't be saved. Check available disk space."
            NSLog("Fade: could not save tasks - \(error.localizedDescription)")
        }
    }

    // MARK: - Login item

    private func setLaunchAtLogin(_ enabled: Bool) {
        do {
            if enabled {
                if SMAppService.mainApp.status != .enabled {
                    try SMAppService.mainApp.register()
                }
            } else {
                if SMAppService.mainApp.status == .enabled {
                    try SMAppService.mainApp.unregister()
                }
            }
        } catch {
            NSLog("Fade: could not update login item — \(error.localizedDescription)")
        }
        // Always re-read: register() can land in .requiresApproval rather than
        // .enabled, and a toggle that lies about that is worse than no toggle.
        refreshLoginItemStatus()
    }

    /// The only place macOS lets the user grant this. There is no in-app prompt
    /// for login items, so the honest move is to take them straight to it.
    func openLoginItemSettings() {
        SMAppService.openSystemSettingsLoginItems()
    }
}
