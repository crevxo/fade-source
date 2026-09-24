import Foundation

enum Priority: String, Codable, CaseIterable, Identifiable, Hashable {
    case high
    case normal
    case low

    var id: String { rawValue }

    /// Sort weight — lower floats to the top of the list.
    var rank: Int {
        switch self {
        case .high:   return 0
        case .normal: return 1
        case .low:    return 2
        }
    }

    var label: String {
        switch self {
        case .high:   return "High"
        case .normal: return "Normal"
        case .low:    return "Low"
        }
    }

    var symbolName: String {
        switch self {
        case .high:   return "flag.fill"
        case .normal: return "flag"
        case .low:    return "flag"
        }
    }
}

struct TodoItem: Identifiable, Codable, Hashable {
    var id: UUID = UUID()
    var title: String
    var isComplete: Bool = false
    var dateCreated: Date = .now
    var dateCompleted: Date? = nil
    var priority: Priority = .normal
    /// When to be reminded. A task with a time is mirrored into the Fade list
    /// in Reminders, which is how it reaches the iPhone; a task without one
    /// never leaves Fade.
    var remindAt: Date? = nil
    /// The matching reminder, once one exists.
    var reminderID: String? = nil
    /// The same reminder by the identifier every device agrees on, kept as a
    /// fallback in case `reminderID` changes after a full iCloud re-sync.
    var reminderExternalID: String? = nil
}

// Declared in an extension so the memberwise initializer survives. Every field
// past `title` is optional on the way in, so task files written by older
// versions keep loading instead of failing shut.
extension TodoItem {
    init(from decoder: any Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        id = try c.decodeIfPresent(UUID.self, forKey: .id) ?? UUID()
        title = try c.decode(String.self, forKey: .title)
        isComplete = try c.decodeIfPresent(Bool.self, forKey: .isComplete) ?? false
        dateCreated = try c.decodeIfPresent(Date.self, forKey: .dateCreated) ?? .now
        dateCompleted = try c.decodeIfPresent(Date.self, forKey: .dateCompleted)
        priority = try c.decodeIfPresent(Priority.self, forKey: .priority) ?? .normal
        remindAt = try c.decodeIfPresent(Date.self, forKey: .remindAt)
        reminderID = try c.decodeIfPresent(String.self, forKey: .reminderID)
        reminderExternalID = try c.decodeIfPresent(String.self, forKey: .reminderExternalID)
    }
}

enum AutoDeleteInterval: String, CaseIterable, Identifiable, Codable {
    case never
    case oneHour
    case sixHours
    case oneDay
    case threeDays
    case oneWeek

    var id: String { rawValue }

    /// How long a completed task sticks around. `nil` means it never disappears.
    var seconds: TimeInterval? {
        switch self {
        case .never:     return nil
        case .oneHour:   return 60 * 60
        case .sixHours:  return 6 * 60 * 60
        case .oneDay:    return 24 * 60 * 60
        case .threeDays: return 3 * 24 * 60 * 60
        case .oneWeek:   return 7 * 24 * 60 * 60
        }
    }

    var label: String {
        switch self {
        case .never:     return "Never"
        case .oneHour:   return "After 1 hour"
        case .sixHours:  return "After 6 hours"
        case .oneDay:    return "After 24 hours"
        case .threeDays: return "After 3 days"
        case .oneWeek:   return "After 1 week"
        }
    }
}
