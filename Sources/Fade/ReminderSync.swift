import Foundation
import EventKit

// MARK: - The sync rules

/// What Fade needs to know about one reminder, lifted out of EventKit so the
/// sync rules can be checked without touching anyone's real Reminders.
struct ReminderSnapshot: Equatable, Sendable {
    var id: String
    /// Stable across devices and full re-syncs, where `id` is not guaranteed to be.
    var externalID: String?
    var title: String
    var dueDate: Date?
    var isCompleted: Bool
    var completionDate: Date?
    var priority: Priority
}

enum ReminderReconciler {
    /// Folds changes made in Reminders, on this Mac or on the iPhone, back into
    /// Fade. Only tasks Fade itself linked are touched; anything else in the
    /// Fade list is left alone.
    ///
    /// - Parameters:
    ///   - remote: every reminder in the Fade list, or nil if the list could not
    ///     be read. A failed read changes nothing, so a hiccup can never look
    ///     like "everything was deleted".
    ///   - listExists: false when the user deleted the Fade list itself.
    static func reconcile(_ items: [TodoItem], remote: [ReminderSnapshot]?, listExists: Bool) -> [TodoItem] {
        guard let remote else { return items }
        let byID = Dictionary(remote.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let byExternal = Dictionary(
            remote.compactMap { r in r.externalID.map { ($0, r) } },
            uniquingKeysWith: { first, _ in first }
        )

        var result: [TodoItem] = []
        for var item in items {
            guard let id = item.reminderID else {
                result.append(item)
                continue
            }

            guard listExists else {
                // Deleting the whole list in Reminders turns these back into
                // ordinary tasks, rather than Fade quietly recreating the list.
                item.reminderID = nil
                item.reminderExternalID = nil
                item.remindAt = nil
                result.append(item)
                continue
            }

            guard let r = byID[id] ?? item.reminderExternalID.flatMap({ byExternal[$0] }) else {
                // Deleted in Reminders, so it goes from Fade too.
                continue
            }

            item.reminderID = r.id
            if let external = r.externalID { item.reminderExternalID = external }
            if !r.title.isEmpty { item.title = r.title }
            item.remindAt = r.dueDate
            item.priority = r.priority
            if r.isCompleted != item.isComplete {
                item.isComplete = r.isCompleted
                item.dateCompleted = r.isCompleted ? (r.completionDate ?? .now) : nil
            }
            result.append(item)
        }
        return result
    }
}

extension Priority {
    /// EventKit's scale: 1–4 high, 5 medium, 6–9 low, 0 none.
    var eventKitValue: Int {
        switch self {
        case .high: 1
        case .normal: 0
        case .low: 9
        }
    }

    init(eventKitValue value: Int) {
        switch value {
        case 1...4: self = .high
        case 6...9: self = .low
        default: self = .normal
        }
    }
}

// MARK: - EventKit

/// Fade's one door into Reminders. It owns a list called "Fade", and only the
/// tasks given a time ever go through it. Reminders syncs that list over
/// iCloud, which is the whole of how a task reaches the iPhone.
@MainActor
final class ReminderSync {
    enum Access: Equatable { case notAsked, granted, denied }

    private let store = EKEventStore()
    private(set) var access: Access = ReminderSync.currentAccess()
    /// Called when Reminders changes underneath us, including from the iPhone.
    var onChange: (() -> Void)?

    private static let listKey = "reminderListIdentifier"
    private static let listTitle = "Fade"
    private var observer: NSObjectProtocol?

    init() {
        observer = NotificationCenter.default.addObserver(
            forName: .EKEventStoreChanged, object: store, queue: .main
        ) { [weak self] _ in
            MainActor.assumeIsolated { self?.onChange?() }
        }
    }

    private static func currentAccess() -> Access {
        switch EKEventStore.authorizationStatus(for: .reminder) {
        case .fullAccess: .granted
        case .notDetermined: .notAsked
        default: .denied
        }
    }

    /// Asks the first time a task is given a time, never before.
    func requestAccess() async -> Bool {
        access = Self.currentAccess()
        if access == .granted { return true }
        if access == .denied { return false }
        let granted = (try? await store.requestFullAccessToReminders()) ?? false
        access = granted ? .granted : .denied
        return granted
    }

    // MARK: The list

    /// The Fade list. Found by the identifier saved when it was made, then by
    /// name, so a reinstall adopts the existing list instead of making another.
    private func list(creating: Bool) -> EKCalendar? {
        let defaults = UserDefaults.standard
        if let id = defaults.string(forKey: Self.listKey), let list = store.calendar(withIdentifier: id) {
            return list
        }
        if let named = store.calendars(for: .reminder).first(where: { $0.title == Self.listTitle }) {
            defaults.set(named.calendarIdentifier, forKey: Self.listKey)
            return named
        }
        guard creating else { return nil }

        let list = EKCalendar(for: .reminder, eventStore: store)
        list.title = Self.listTitle
        // Wherever new reminders go by default is the account that reaches the
        // iPhone, which is iCloud for almost everyone.
        guard let source = store.defaultCalendarForNewReminders()?.source
            ?? store.sources.first(where: { $0.sourceType == .calDAV })
            ?? store.sources.first(where: { $0.sourceType == .local })
        else { return nil }
        list.source = source
        do {
            try store.saveCalendar(list, commit: true)
        } catch {
            NSLog("Fade: could not create the Reminders list - \(error.localizedDescription)")
            return nil
        }
        defaults.set(list.calendarIdentifier, forKey: Self.listKey)
        return list
    }

    // MARK: Writing

    /// Creates or updates the reminder for `item`. Returns its identifiers, or
    /// nil if it could not be written.
    func push(_ item: TodoItem) -> (id: String, externalID: String?)? {
        guard access == .granted, let list = list(creating: true) else { return nil }

        let existing = item.reminderID.flatMap { store.calendarItem(withIdentifier: $0) as? EKReminder }
        let reminder = existing ?? EKReminder(eventStore: store)
        // A new reminder goes in the Fade list. An existing one stays wherever
        // it is, even if it was dragged to another list on the iPhone.
        if existing == nil { reminder.calendar = list }

        reminder.title = item.title
        reminder.priority = item.priority.eventKitValue
        if let at = item.remindAt {
            reminder.dueDateComponents = Calendar.current.dateComponents(
                [.calendar, .timeZone, .year, .month, .day, .hour, .minute], from: at
            )
            // The alarm is what makes the iPhone actually buzz.
            reminder.alarms = [EKAlarm(absoluteDate: at)]
        } else {
            reminder.dueDateComponents = nil
            reminder.alarms = nil
        }
        reminder.isCompleted = item.isComplete
        if item.isComplete { reminder.completionDate = item.dateCompleted ?? .now }

        do {
            try store.save(reminder, commit: true)
        } catch {
            NSLog("Fade: could not save reminder - \(error.localizedDescription)")
            return nil
        }
        return (reminder.calendarItemIdentifier, reminder.calendarItemExternalIdentifier)
    }

    func remove(_ id: String) {
        guard access == .granted,
              let reminder = store.calendarItem(withIdentifier: id) as? EKReminder else { return }
        do {
            try store.remove(reminder, commit: true)
        } catch {
            NSLog("Fade: could not delete reminder - \(error.localizedDescription)")
        }
    }

    // MARK: Reading

    /// Everything in the Fade list, or nil if it could not be read.
    func fetchAll() async -> (reminders: [ReminderSnapshot], listExists: Bool)? {
        access = Self.currentAccess()
        guard access == .granted else { return nil }
        guard let list = list(creating: false) else {
            // Never made one: nothing is linked, so there is nothing to compare.
            // Made one and it is gone: the user deleted it.
            return UserDefaults.standard.string(forKey: Self.listKey) == nil ? nil : ([], false)
        }
        let predicate = store.predicateForReminders(in: [list])
        let snapshots: [ReminderSnapshot]? = await withCheckedContinuation { continuation in
            store.fetchReminders(matching: predicate) { reminders in
                // Lifted out here, on EventKit's queue, so nothing EventKit
                // owns has to cross back to the main thread.
                let lifted = reminders?.map { r in
                    ReminderSnapshot(
                        id: r.calendarItemIdentifier,
                        externalID: r.calendarItemExternalIdentifier,
                        title: r.title ?? "",
                        dueDate: r.dueDateComponents.flatMap { $0.date ?? Calendar.current.date(from: $0) },
                        isCompleted: r.isCompleted,
                        completionDate: r.completionDate,
                        priority: Priority(eventKitValue: r.priority)
                    )
                }
                continuation.resume(returning: lifted)
            }
        }
        guard let snapshots else { return nil }
        return (snapshots, true)
    }
}
