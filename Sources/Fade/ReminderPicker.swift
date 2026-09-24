import SwiftUI

/// How reminder times are chosen and shown.
enum ReminderTime {
    struct Preset: Identifiable {
        let label: String
        let date: Date
        var id: String { label }
    }

    /// The few times people actually reach for. "This evening" drops out once
    /// the evening has started, since it would mean "right now".
    static func presets(from now: Date = .now, calendar: Calendar = .current) -> [Preset] {
        var list: [Preset] = []
        list.append(Preset(label: "In 1 hour", date: roundedUp(now.addingTimeInterval(3600), calendar: calendar)))
        if let evening = calendar.date(bySettingHour: 18, minute: 0, second: 0, of: now),
           evening.timeIntervalSince(now) > 3600 {
            list.append(Preset(label: "This evening", date: evening))
        }
        guard let tomorrow = calendar.date(byAdding: .day, value: 1, to: now),
              let morning = calendar.date(bySettingHour: 9, minute: 0, second: 0, of: tomorrow)
        else { return list }
        list.append(Preset(label: "Tomorrow morning", date: morning))
        // The first Monday after tomorrow morning: on a Monday that is next
        // Monday rather than today, and on a Sunday it can't repeat tomorrow.
        if let monday = calendar.nextDate(
            after: morning, matching: DateComponents(hour: 9, minute: 0, weekday: 2),
            matchingPolicy: .nextTime
        ) {
            list.append(Preset(label: "Next week", date: monday))
        }
        return list
    }

    /// The next quarter hour, so a custom time starts somewhere sensible.
    static func roundedUp(_ date: Date, calendar: Calendar = .current) -> Date {
        let minute = calendar.component(.minute, from: date)
        let step = (15 - minute % 15) % 15
        let bumped = calendar.date(byAdding: .minute, value: step == 0 ? 15 : step, to: date) ?? date
        return calendar.date(bySetting: .second, value: 0, of: bumped) ?? bumped
    }

    /// "3:30 PM", "Tomorrow 9:00 AM", "Fri 9:00 AM", "Oct 3, 9:00 AM".
    static func short(_ date: Date, now: Date = .now, calendar: Calendar = .current) -> String {
        let time = date.formatted(date: .omitted, time: .shortened)
        if calendar.isDate(date, inSameDayAs: now) { return time }
        if calendar.isDateInTomorrow(date) { return "Tomorrow \(time)" }
        if calendar.isDateInYesterday(date) { return "Yesterday \(time)" }
        let days = calendar.dateComponents([.day], from: calendar.startOfDay(for: now), to: calendar.startOfDay(for: date)).day ?? 0
        if (0..<7).contains(days) {
            return "\(date.formatted(.dateTime.weekday(.abbreviated))) \(time)"
        }
        return "\(date.formatted(.dateTime.month(.abbreviated).day())), \(time)"
    }
}

/// Picks a time for a task, or takes it away. Choosing one is what sends a task
/// to Reminders; a task with no time never leaves Fade.
struct ReminderPicker: View {
    let current: Date?
    let access: ReminderSync.Access
    /// Called with the chosen time, or nil to remove it.
    let onPick: (Date?) -> Void
    let onOpenSettings: () -> Void

    @State private var custom: Date

    init(current: Date?, access: ReminderSync.Access, onPick: @escaping (Date?) -> Void, onOpenSettings: @escaping () -> Void) {
        self.current = current
        self.access = access
        self.onPick = onPick
        self.onOpenSettings = onOpenSettings
        _custom = State(initialValue: current.map { max($0, .now) } ?? ReminderTime.roundedUp(.now))
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 10) {
            if access == .denied {
                HStack(spacing: 8) {
                    Text("Fade can't reach Reminders.")
                        .font(.system(size: 11))
                        .foregroundStyle(.secondary)
                    Spacer(minLength: 4)
                    Button("Open Settings", action: onOpenSettings)
                        .buttonStyle(.plain)
                        .font(.system(size: 11, weight: .medium))
                        .foregroundStyle(.tint)
                }
            }

            VStack(spacing: 1) {
                ForEach(ReminderTime.presets()) { preset in
                    Button { onPick(preset.date) } label: {
                        HStack {
                            Text(preset.label)
                            Spacer(minLength: 8)
                            Text(ReminderTime.short(preset.date))
                                .foregroundStyle(.secondary)
                        }
                        .font(.system(size: 12))
                    }
                    .buttonStyle(PresetStyle())
                }
            }

            Divider()

            DatePicker("", selection: $custom, in: Date.now..., displayedComponents: [.date, .hourAndMinute])
                .datePickerStyle(.graphical)
                .labelsHidden()

            HStack {
                if current != nil {
                    Button("Remove") { onPick(nil) }
                        .buttonStyle(.plain)
                        .font(.system(size: 12))
                        .foregroundStyle(.red)
                }
                Spacer()
                Button("Set \(ReminderTime.short(custom))") { onPick(custom) }
                    .keyboardShortcut(.defaultAction)
                    .controlSize(.small)
            }
        }
        .padding(12)
        .frame(width: 250)
    }
}

/// A row that lights up under the pointer, like a menu item.
private struct PresetStyle: ButtonStyle {
    func makeBody(configuration: Configuration) -> some View {
        PresetRow(configuration: configuration)
    }
}

/// Hover has to live in a view; a button style is rebuilt too often to hold it.
private struct PresetRow: View {
    let configuration: ButtonStyleConfiguration
    @State private var hovering = false

    var body: some View {
        configuration.label
            .padding(.horizontal, 8)
            .padding(.vertical, 5)
            .background(
                RoundedRectangle(cornerRadius: 5)
                    .fill(configuration.isPressed ? AnyShapeStyle(.quaternary)
                          : hovering ? AnyShapeStyle(.quinary) : AnyShapeStyle(.clear))
            )
            .contentShape(Rectangle())
            .onHover { hovering = $0 }
    }
}
