import Foundation

// Checks the rules that decide what a change in Reminders does to Fade, using
// made-up reminders. Nothing here opens EventKit or touches real Reminders.
//   ./Tools/run-tests.sh

setvbuf(stdout, nil, _IONBF, 0)
var failures = 0
func check(_ name: String, _ condition: @autoclosure () -> Bool, _ detail: @autoclosure () -> String = "") {
    if condition() { print("  ok   \(name)") } else { failures += 1; print("  FAIL \(name) — \(detail())") }
}

let t0 = Date(timeIntervalSince1970: 1_800_000_000)
func task(_ title: String, linked id: String? = nil, external: String? = nil, at: Date? = nil) -> TodoItem {
    var item = TodoItem(title: title, remindAt: at)
    item.reminderID = id
    item.reminderExternalID = external
    return item
}
func remote(_ id: String, _ title: String, external: String? = nil, due: Date? = nil,
            done: Bool = false, doneAt: Date? = nil, priority: Priority = .normal) -> ReminderSnapshot {
    ReminderSnapshot(id: id, externalID: external, title: title, dueDate: due,
                     isCompleted: done, completionDate: doneAt, priority: priority)
}

print("\nTasks without a time")
do {
    let plain = task("buy milk")
    let out = ReminderReconciler.reconcile([plain], remote: [], listExists: true)
    check("are never touched by a sync", out == [plain])
}

print("\nChanges made on the iPhone")
do {
    let item = task("call mom", linked: "r1", at: t0)
    let done = ReminderReconciler.reconcile([item], remote: [remote("r1", "call mom", due: t0, done: true, doneAt: t0)], listExists: true)
    check("checking it off there checks it off here", done.first?.isComplete == true)
    check("and starts the fade timer from when it was checked off", done.first?.dateCompleted == t0,
          "\(String(describing: done.first?.dateCompleted))")

    var finished = item; finished.isComplete = true; finished.dateCompleted = t0
    let reopened = ReminderReconciler.reconcile([finished], remote: [remote("r1", "call mom", due: t0)], listExists: true)
    check("unchecking it there unchecks it here", reopened.first?.isComplete == false && reopened.first?.dateCompleted == nil)

    let later = t0.addingTimeInterval(3600)
    let edited = ReminderReconciler.reconcile([item], remote: [remote("r1", "call mom back", due: later, priority: .high)], listExists: true)
    check("a new title comes across", edited.first?.title == "call mom back")
    check("a new time comes across", edited.first?.remindAt == later)
    check("a new priority comes across", edited.first?.priority == .high)

    let deleted = ReminderReconciler.reconcile([item, task("other")], remote: [], listExists: true)
    check("deleting it there deletes it here", deleted.map(\.title) == ["other"], "\(deleted.map(\.title))")
}

print("\nThings that must never lose a task")
do {
    let item = task("call mom", linked: "r1", at: t0)
    let failed = ReminderReconciler.reconcile([item], remote: nil, listExists: true)
    check("a failed read changes nothing", failed == [item])

    let listGone = ReminderReconciler.reconcile([item], remote: [], listExists: false)
    check("deleting the whole Fade list keeps the task", listGone.count == 1)
    check("and turns it back into an ordinary task",
          listGone.first?.reminderID == nil && listGone.first?.remindAt == nil)

    let moved = task("call mom", linked: "old-id", external: "ext-1", at: t0)
    let resynced = ReminderReconciler.reconcile([moved], remote: [remote("new-id", "call mom", external: "ext-1", due: t0)], listExists: true)
    check("an iCloud re-sync that changes the reminder's ID keeps the task", resynced.count == 1)
    check("and relinks it to the new ID", resynced.first?.reminderID == "new-id", resynced.first?.reminderID ?? "nil")

    let blank = ReminderReconciler.reconcile([item], remote: [remote("r1", "", due: t0)], listExists: true)
    check("a reminder with its title cleared keeps Fade's title", blank.first?.title == "call mom")
}

print("\nReminders Fade didn't make")
do {
    let mine = task("call mom", linked: "r1", at: t0)
    let out = ReminderReconciler.reconcile([mine], remote: [remote("r1", "call mom", due: t0), remote("r2", "made on the iPhone")], listExists: true)
    check("are not pulled into Fade", out.map(\.title) == ["call mom"], "\(out.map(\.title))")
}

print("\nPriority")
for p in Priority.allCases {
    check("\(p.label) survives the trip through Reminders", Priority(eventKitValue: p.eventKitValue) == p)
}
check("Reminders' \"medium\" reads as normal", Priority(eventKitValue: 5) == .normal)
check("anything 1–4 reads as high", (1...4).allSatisfy { Priority(eventKitValue: $0) == .high })
check("anything 6–9 reads as low", (6...9).allSatisfy { Priority(eventKitValue: $0) == .low })

print("\nTimes")
var cal = Calendar(identifier: .gregorian)
cal.timeZone = TimeZone(identifier: "America/New_York")!
func at(_ day: Int, _ hour: Int, _ minute: Int = 0) -> Date {
    cal.date(from: DateComponents(year: 2026, month: 9, day: day, hour: hour, minute: minute))!
}
let afternoon = at(24, 14, 10)            // Thursday 2:10 PM
let presets = ReminderTime.presets(from: afternoon, calendar: cal)
check("every preset is in the future", presets.allSatisfy { $0.date > afternoon })
check("\"In 1 hour\" lands on a quarter hour", presets.first { $0.label == "In 1 hour" }?.date == at(24, 15, 15),
      "\(String(describing: presets.first?.date))")
check("\"This evening\" is 6 PM today", presets.first { $0.label == "This evening" }?.date == at(24, 18))
check("\"Tomorrow morning\" is 9 AM tomorrow", presets.first { $0.label == "Tomorrow morning" }?.date == at(25, 9))
check("\"Next week\" is Monday 9 AM", presets.first { $0.label == "Next week" }?.date == at(28, 9))
check("\"This evening\" drops out once it's nearly evening",
      !ReminderTime.presets(from: at(24, 17, 30), calendar: cal).contains { $0.label == "This evening" })
check("on a Monday morning, \"Next week\" is next Monday, not today",
      ReminderTime.presets(from: at(28, 8), calendar: cal).first { $0.label == "Next week" }?.date == at(28 + 7, 9))
check("on a Sunday, \"Next week\" doesn't repeat tomorrow morning",
      ReminderTime.presets(from: at(27, 8), calendar: cal).first { $0.label == "Next week" }?.date == at(28 + 7, 9))
check("a time exactly on the quarter moves to the next one", ReminderTime.roundedUp(at(24, 14, 15), calendar: cal) == at(24, 14, 30))

print(failures == 0 ? "\nall checks passed\n" : "\n\(failures) FAILED\n")
exit(failures == 0 ? 0 : 1)
