import Contacts
import EventKit
import Foundation
import HealthKit

/// The iPhone's own data the elves can ask for: Calendar and Reminders, Contacts, and Health.
///
/// Each is off until you turn it on in Settings > iPhone data, which asks iOS for permission.
/// Nothing is read unless an elf asks (the server sends a question down the live connection
/// and this answers it), except a small snapshot uploaded when the app opens (upcoming events,
/// open reminders, recent Health numbers, today's steps) for when the phone isn't connected.
/// Everything goes only to your own server.
final class PhoneData {
    static let shared = PhoneData()

    enum Source: String, CaseIterable, Identifiable {
        case calendar, contacts, health

        var id: String { rawValue }
        var storageKey: String { "share.\(rawValue)" }

        var title: String {
            switch self {
            case .calendar: "Calendar & Reminders"
            case .contacts: "Contacts"
            case .health: "Health"
            }
        }

        var symbol: String {
            switch self {
            case .calendar: "calendar"
            case .contacts: "person.crop.circle"
            case .health: "heart.fill"
            }
        }
    }

    struct Refusal: LocalizedError {
        let errorDescription: String?
        init(_ text: String) { errorDescription = text }
    }

    private let events = EKEventStore()
    private let contacts = CNContactStore()
    private let health = HKHealthStore()
    private weak var store: AppStore?
    private var watchingSteps = false
    private var lastStepUpload: Date?

    func configure(store: AppStore) {
        self.store = store
        startStepUpdates()
    }

    func isOn(_ source: Source) -> Bool { UserDefaults.standard.bool(forKey: source.storageKey) }

    /// Turns sharing on, asking iOS for permission. Returns whether it's on now.
    func enable(_ source: Source) async -> Bool {
        var granted = false
        switch source {
        case .calendar:
            let calendar = (try? await events.requestFullAccessToEvents()) ?? false
            let reminders = (try? await events.requestFullAccessToReminders()) ?? false
            granted = calendar || reminders
        case .contacts:
            granted = (try? await contacts.requestAccess(for: .contacts)) ?? false
        case .health:
            if HKHealthStore.isHealthDataAvailable() {
                // iOS never says whether you allowed reading, only that it asked; unshared data just comes back empty.
                granted = (try? await health.requestAuthorization(toShare: [], read: Self.healthTypes)) != nil
            }
        }
        UserDefaults.standard.set(granted, forKey: source.storageKey)
        if granted && source == .health { startStepUpdates() }
        return granted
    }

    func disable(_ source: Source) {
        UserDefaults.standard.set(false, forKey: source.storageKey)
    }

    // MARK: Answering the server

    /// The answer to one question from the server: plain JSON values (strings, numbers, arrays, objects).
    func answer(kind: String, arguments: [String: Any]) async throws -> Any {
        switch kind {
        case "calendarEvents":
            try require(.calendar)
            guard EKEventStore.authorizationStatus(for: .event) == .fullAccess else {
                throw Refusal("Calendar access is off in the iPhone's Settings > Privacy & Security > Calendars.")
            }
            return calendarEvents(back: arguments["days_back"] as? Int ?? 0, ahead: arguments["days_ahead"] as? Int ?? 7)
        case "reminders":
            try require(.calendar)
            return await openReminders()
        case "addEvent":
            try require(.calendar)
            return try addEvent(arguments)
        case "addReminder":
            try require(.calendar)
            return try addReminder(arguments)
        case "contacts":
            try require(.contacts)
            return try findContacts(arguments["query"] as? String ?? "")
        case "health":
            try require(.health)
            return try await healthSummary(days: min(max(arguments["days"] as? Int ?? 7, 1), 31))
        case "stepsToday":
            try require(.health)
            return ["steps": try await stepsToday(), "date": Self.dayKey(.now)] as [String: Any]
        default:
            throw Refusal("This version of the app doesn't know how to answer \"\(kind)\". Update the app.")
        }
    }

    /// What the server keeps for when the phone isn't connected.
    func snapshot() async -> [String: Any] {
        var data: [String: Any] = [:]
        if isOn(.calendar) {
            if EKEventStore.authorizationStatus(for: .event) == .fullAccess {
                data["events"] = calendarEvents(back: 0, ahead: 7)
            }
            if EKEventStore.authorizationStatus(for: .reminder) == .fullAccess {
                data["reminders"] = await openReminders()
            }
        }
        if isOn(.health) {
            if let summary = try? await healthSummary(days: 3) { data["health"] = summary }
            if let steps = try? await stepsToday() { data["stepsToday"] = ["steps": steps, "date": Self.dayKey(.now)] as [String: Any] }
        }
        return data
    }

    private func require(_ source: Source) throws {
        guard isOn(source) else {
            throw Refusal("\(source.title) isn't shared. The person can turn it on in the House Elves app: "
                          + "Settings > iPhone data.")
        }
    }

    // MARK: Calendar and Reminders

    private func calendarEvents(back: Int, ahead: Int) -> [[String: Any]] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        guard let start = calendar.date(byAdding: .day, value: -max(back, 0), to: today),
              let end = calendar.date(byAdding: .day, value: min(max(ahead, 0), 60) + 1, to: today) else { return [] }
        let predicate = events.predicateForEvents(withStart: start, end: end, calendars: nil)
        return events.events(matching: predicate)
            .sorted { $0.startDate < $1.startDate }
            .prefix(150)
            .map { event in
                var row: [String: Any] = [
                    "title": event.title ?? "",
                    "start": Self.iso(event.startDate),
                    "end": Self.iso(event.endDate),
                    "calendar": event.calendar?.title ?? "",
                ]
                if event.isAllDay { row["allDay"] = true }
                if let location = event.location, !location.isEmpty { row["location"] = location }
                return row
            }
    }

    private func openReminders() async -> [[String: String]] {
        guard EKEventStore.authorizationStatus(for: .reminder) == .fullAccess else { return [] }
        let predicate = events.predicateForIncompleteReminders(withDueDateStarting: nil, ending: nil, calendars: nil)
        return await withCheckedContinuation { continuation in
            events.fetchReminders(matching: predicate) { @Sendable reminders in
                let rows = (reminders ?? []).prefix(100).map { reminder -> [String: String] in
                    var row = ["title": reminder.title ?? "", "list": reminder.calendar?.title ?? ""]
                    if let parts = reminder.dueDateComponents, let due = Calendar.current.date(from: parts) {
                        row["due"] = PhoneData.iso(due)
                    }
                    return row
                }
                continuation.resume(returning: Array(rows))
            }
        }
    }

    private func addEvent(_ arguments: [String: Any]) throws -> String {
        guard let title = arguments["title"] as? String, !title.isEmpty,
              let start = Self.date(arguments["start"]), let end = Self.date(arguments["end"]) else {
            throw Refusal("An event needs a title, and a start and end in ISO 8601.")
        }
        guard let calendar = events.defaultCalendarForNewEvents else {
            throw Refusal("There's no default calendar on the iPhone to add events to.")
        }
        let event = EKEvent(eventStore: events)
        event.title = title
        event.startDate = start
        event.endDate = max(end, start)
        event.location = arguments["location"] as? String
        event.notes = arguments["notes"] as? String
        event.calendar = calendar
        try events.save(event, span: .thisEvent)
        return "Added \"\(title)\" to the \(calendar.title) calendar, "
            + "\(start.formatted(date: .abbreviated, time: .shortened))."
    }

    private func addReminder(_ arguments: [String: Any]) throws -> String {
        guard let title = arguments["title"] as? String, !title.isEmpty else {
            throw Refusal("A reminder needs a title.")
        }
        guard let list = events.defaultCalendarForNewReminders() else {
            throw Refusal("There's no default Reminders list on the iPhone.")
        }
        let reminder = EKReminder(eventStore: events)
        reminder.title = title
        reminder.notes = arguments["notes"] as? String
        reminder.calendar = list
        var when = ""
        if let due = Self.date(arguments["due"]) {
            reminder.dueDateComponents = Calendar.current.dateComponents([.year, .month, .day, .hour, .minute], from: due)
            reminder.addAlarm(EKAlarm(absoluteDate: due))
            when = ", due \(due.formatted(date: .abbreviated, time: .shortened))"
        }
        try events.save(reminder, commit: true)
        return "Added \"\(title)\" to \(list.title)\(when)."
    }

    // MARK: Contacts

    private func findContacts(_ query: String) throws -> [[String: Any]] {
        let query = query.trimmingCharacters(in: .whitespaces)
        guard !query.isEmpty else { throw Refusal("Give a name or email to look up.") }
        let keys = [CNContactGivenNameKey, CNContactFamilyNameKey, CNContactNicknameKey,
                    CNContactOrganizationNameKey, CNContactPhoneNumbersKey, CNContactEmailAddressesKey] as [CNKeyDescriptor]
        let predicate = query.contains("@")
            ? CNContact.predicateForContacts(matchingEmailAddress: query)
            : CNContact.predicateForContacts(matchingName: query)
        return try contacts.unifiedContacts(matching: predicate, keysToFetch: keys).prefix(10).map { contact in
            var row: [String: Any] = [
                "name": [contact.givenName, contact.familyName].filter { !$0.isEmpty }.joined(separator: " "),
            ]
            if !contact.nickname.isEmpty { row["nickname"] = contact.nickname }
            if !contact.organizationName.isEmpty { row["company"] = contact.organizationName }
            let phones = contact.phoneNumbers.map { number in
                let label = number.label.map { CNLabeledValue<CNPhoneNumber>.localizedString(forLabel: $0) } ?? "phone"
                return "\(label): \(number.value.stringValue)"
            }
            if !phones.isEmpty { row["phones"] = phones }
            let emails = contact.emailAddresses.map { $0.value as String }
            if !emails.isEmpty { row["emails"] = emails }
            return row
        }
    }

    // MARK: Health

    private static var healthTypes: Set<HKObjectType> {
        [HKQuantityType(.stepCount), HKQuantityType(.activeEnergyBurned), HKQuantityType(.restingHeartRate),
         HKCategoryType(.sleepAnalysis), HKObjectType.workoutType()]
    }

    private func stepsToday() async throws -> Int {
        let totals = try await dailyTotals(.stepCount, unit: .count(), options: .cumulativeSum, days: 1)
        return Int(totals[Self.dayKey(.now)] ?? 0)
    }

    private func healthSummary(days: Int) async throws -> [String: Any] {
        let steps = try await dailyTotals(.stepCount, unit: .count(), options: .cumulativeSum, days: days)
        let energy = try await dailyTotals(.activeEnergyBurned, unit: .kilocalorie(), options: .cumulativeSum, days: days)
        let heart = try await dailyTotals(.restingHeartRate, unit: HKUnit.count().unitDivided(by: .minute()),
                                          options: .discreteAverage, days: days)
        let sleep = try await sleepHours(days: days)

        let dates = Set(steps.keys).union(energy.keys).union(heart.keys).union(sleep.keys).sorted()
        let rows: [[String: Any]] = dates.map { day in
            var row: [String: Any] = ["date": day]
            if let value = steps[day] { row["steps"] = Int(value) }
            if let value = energy[day] { row["activeCalories"] = Int(value) }
            if let value = sleep[day] { row["sleepHours"] = (value * 10).rounded() / 10 }
            if let value = heart[day] { row["restingHeartRate"] = Int(value) }
            return row
        }
        return ["days": rows, "workouts": try await recentWorkouts(days: days)]
    }

    private func dailyTotals(_ identifier: HKQuantityTypeIdentifier, unit: HKUnit, options: HKStatisticsOptions,
                             days: Int) async throws -> [String: Double] {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        guard let start = calendar.date(byAdding: .day, value: -(days - 1), to: today) else { return [:] }
        let descriptor = HKStatisticsCollectionQueryDescriptor(
            predicate: .quantitySample(type: HKQuantityType(identifier),
                                       predicate: HKQuery.predicateForSamples(withStart: start, end: .now)),
            options: options, anchorDate: today, intervalComponents: DateComponents(day: 1))
        let collection = try await descriptor.result(for: health)
        var totals: [String: Double] = [:]
        collection.enumerateStatistics(from: start, to: .now) { statistics, _ in
            let quantity = options.contains(.cumulativeSum) ? statistics.sumQuantity() : statistics.averageQuantity()
            if let value = quantity?.doubleValue(for: unit) {
                totals[PhoneData.dayKey(statistics.startDate)] = value.rounded()
            }
        }
        return totals
    }

    /// Hours asleep per night, filed under the day you woke up. A watch and a phone both record
    /// sleep, so each night counts the one source that recorded the most, never both added up.
    private func sleepHours(days: Int) async throws -> [String: Double] {
        let calendar = Calendar.current
        guard let start = calendar.date(byAdding: .day, value: -(days - 1), to: calendar.startOfDay(for: .now))
        else { return [:] }
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.categorySample(type: HKCategoryType(.sleepAnalysis),
                                         predicate: HKQuery.predicateForSamples(withStart: start.addingTimeInterval(-12 * 3600),
                                                                                end: .now))],
            sortDescriptors: [])
        let asleep = Set(HKCategoryValueSleepAnalysis.allAsleepValues.map(\.rawValue))
        var bySource: [String: [String: Double]] = [:]
        for sample in try await descriptor.result(for: health) where asleep.contains(sample.value) {
            let night = Self.dayKey(sample.endDate)
            let source = sample.sourceRevision.source.bundleIdentifier
            bySource[night, default: [:]][source, default: 0] += sample.endDate.timeIntervalSince(sample.startDate) / 3600
        }
        return bySource.compactMapValues { $0.values.max() }
    }

    private func recentWorkouts(days: Int) async throws -> [[String: Any]] {
        guard let start = Calendar.current.date(byAdding: .day, value: -days, to: .now) else { return [] }
        let descriptor = HKSampleQueryDescriptor(
            predicates: [.workout(HKQuery.predicateForSamples(withStart: start, end: .now))],
            sortDescriptors: [SortDescriptor(\.startDate, order: .reverse)], limit: 10)
        return try await descriptor.result(for: health).map { workout in
            var row: [String: Any] = [
                "type": Self.name(of: workout.workoutActivityType),
                "start": Self.iso(workout.startDate),
                "minutes": Int(workout.duration / 60),
            ]
            if let calories = workout.statistics(for: HKQuantityType(.activeEnergyBurned))?.sumQuantity() {
                row["activeCalories"] = Int(calories.doubleValue(for: .kilocalorie()))
            }
            return row
        }
    }

    private static func name(of activity: HKWorkoutActivityType) -> String {
        switch activity {
        case .walking: "walk"
        case .running: "run"
        case .cycling: "ride"
        case .hiking: "hike"
        case .swimming: "swim"
        case .yoga: "yoga"
        case .traditionalStrengthTraining, .functionalStrengthTraining: "strength training"
        case .highIntensityIntervalTraining: "HIIT"
        case .elliptical: "elliptical"
        case .rowing: "rowing"
        default: "workout"
        }
    }

    // MARK: Steps for the afternoon nudges

    /// Health wakes the app in the background when new steps are recorded (at most hourly), and
    /// the count goes to the server, so Dobby can tell when you've been sitting still.
    private func startStepUpdates() {
        guard isOn(.health), !watchingSteps, HKHealthStore.isHealthDataAvailable() else { return }
        watchingSteps = true
        let steps = HKQuantityType(.stepCount)
        let query = HKObserverQuery(sampleType: steps, predicate: nil) { @Sendable _, done, _ in
            // HealthKit's done isn't marked Sendable but may be called from any thread.
            nonisolated(unsafe) let done = done
            Task { @MainActor in
                await PhoneData.shared.uploadSteps()
                done()
            }
        }
        health.execute(query)
        health.enableBackgroundDelivery(for: steps, frequency: .hourly) { _, _ in }
    }

    private func uploadSteps() async {
        if let last = lastStepUpload, last.timeIntervalSinceNow > -15 * 60 { return }
        guard let store, let steps = try? await stepsToday() else { return }
        lastStepUpload = .now
        await store.uploadPhoneSnapshot(["stepsToday": ["steps": steps, "date": Self.dayKey(.now)] as [String: Any]])
    }

    // MARK: Dates

    nonisolated static func iso(_ date: Date) -> String {
        let formatter = ISO8601DateFormatter()
        formatter.timeZone = .current
        return formatter.string(from: date)
    }

    nonisolated static func dayKey(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }

    /// ISO 8601 with or without the UTC offset (without: the phone's own time zone), or just a date.
    private static func date(_ value: Any?) -> Date? {
        guard let text = (value as? String)?.trimmingCharacters(in: .whitespaces), !text.isEmpty else { return nil }
        if let date = ISO8601DateFormatter().date(from: text) { return date }
        let formatter = DateFormatter()
        formatter.locale = Locale(identifier: "en_US_POSIX")
        formatter.timeZone = .current
        for format in ["yyyy-MM-dd'T'HH:mm:ss", "yyyy-MM-dd'T'HH:mm", "yyyy-MM-dd HH:mm", "yyyy-MM-dd"] {
            formatter.dateFormat = format
            if let date = formatter.date(from: text) { return date }
        }
        return nil
    }
}
