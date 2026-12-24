import SwiftUI

/// Settings > Scheduled tasks: what the elves do on their own, and when.
/// Dobby can add these from a chat too ("every Monday at 9, check the NAS disks").
struct ScheduledTasksView: View {
    @Environment(AppStore.self) private var store
    @State private var schedules: [ScheduledTask] = []
    @State private var isLoading = true
    @State private var error: String?
    @State private var adding = false

    var body: some View {
        List {
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
            Section {
                ForEach($schedules) { $schedule in
                    row($schedule)
                }
                .onDelete { offsets in
                    let gone = offsets.map { schedules[$0] }
                    schedules.remove(atOffsets: offsets)
                    Task { for item in gone { await attempt { try await store.deleteSchedule(item.id) } } }
                }
            } footer: {
                Text("Each runs in its own chat and notifies you when it's done. You can also ask \(store.orchestrator?.persona.name ?? "Dobby") in a chat: \u{201C}every Monday at 9, check the NAS disks.\u{201D}")
            }
        }
        .overlay {
            if isLoading {
                ProgressView()
            } else if schedules.isEmpty {
                ContentUnavailableView("Nothing scheduled", systemImage: "clock",
                                       description: Text("Tap + to have an elf do something on a schedule."))
            }
        }
        .navigationTitle("Scheduled tasks")
        .toolbar {
            ToolbarItem(placement: .primaryAction) {
                Button("Add", systemImage: "plus") { adding = true }
            }
        }
        .sheet(isPresented: $adding) {
            NavigationStack {
                AddScheduleView { created in
                    schedules.append(created)
                }
            }
        }
        .task { await load() }
        .refreshable { await load() }
    }

    private func row(_ schedule: Binding<ScheduledTask>) -> some View {
        let item = schedule.wrappedValue
        return VStack(alignment: .leading, spacing: 4) {
            Toggle(isOn: Binding(
                get: { item.enabled },
                set: { on in
                    schedule.wrappedValue.enabled = on
                    Task {
                        await attempt {
                            let updated = try await store.setSchedule(item.id, enabled: on)
                            if let index = schedules.firstIndex(where: { $0.id == updated.id }) {
                                schedules[index] = updated
                            }
                        }
                    }
                }
            )) {
                VStack(alignment: .leading, spacing: 2) {
                    Text(item.title).font(.headline)
                    Text("\(item.summary) · \(store.agent(item.agentID)?.persona.name ?? "Dobby")")
                        .font(.subheadline)
                        .foregroundStyle(.secondary)
                }
            }
            Text(item.request)
                .font(.caption)
                .foregroundStyle(.secondary)
                .lineLimit(2)
            HStack {
                if item.enabled, let next = item.nextRun {
                    Text("Next: \(next.formatted(.relative(presentation: .named)))")
                        .font(.caption2)
                        .foregroundStyle(.tertiary)
                }
                Spacer()
                Button("Run now") {
                    Task {
                        await attempt {
                            if let chat = try await store.runSchedule(item.id) { store.openThreadRequest = chat }
                        }
                    }
                }
                .font(.caption.weight(.semibold))
                .buttonStyle(.borderless)
            }
        }
        .padding(.vertical, 2)
    }

    private func load() async {
        await attempt { schedules = try await store.schedules() }
        isLoading = false
    }

    private func attempt(_ work: () async throws -> Void) async {
        do {
            try await work()
            error = nil
        } catch {
            self.error = LiveBackend.describe(error)
        }
    }
}

/// A new scheduled task: what to ask, which elf, and when.
struct AddScheduleView: View {
    @Environment(AppStore.self) private var store
    @Environment(\.dismiss) private var dismiss
    let onCreated: (ScheduledTask) -> Void

    @State private var request = ""
    @State private var title = ""
    @State private var agentID: UUID?
    @State private var repeatKind: ScheduledTask.Repeat = .daily
    @State private var time = Calendar.current.date(bySettingHour: 9, minute: 0, second: 0, of: .now) ?? .now
    @State private var weekday = 0
    @State private var everyHours = 4
    @State private var day = Date.now
    @State private var isSaving = false
    @State private var error: String?

    var body: some View {
        Form {
            Section("What to do") {
                TextField("Check the NAS disks and tell me if anything's off", text: $request, axis: .vertical)
                    .lineLimit(2...5)
                TextField("Name (optional)", text: $title)
            }
            Section("Who") {
                Picker("Elf", selection: $agentID) {
                    ForEach(store.agents) { agent in
                        Text(agent.persona.name).tag(Optional(agent.id))
                    }
                }
            }
            Section("When") {
                Picker("Repeat", selection: $repeatKind) {
                    ForEach(ScheduledTask.Repeat.allCases, id: \.self) { kind in
                        Text(kind.title).tag(kind)
                    }
                }
                switch repeatKind {
                case .hourly:
                    Stepper("Every \(everyHours) hour\(everyHours == 1 ? "" : "s")", value: $everyHours, in: 1...24)
                case .once:
                    DatePicker("Day", selection: $day, in: Date.now..., displayedComponents: .date)
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                case .weekly:
                    Picker("Day", selection: $weekday) {
                        ForEach(Array(ScheduledTask.weekdays.enumerated()), id: \.offset) { index, name in
                            Text(name).tag(index)
                        }
                    }
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                default:
                    DatePicker("Time", selection: $time, displayedComponents: .hourAndMinute)
                }
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
        }
        .navigationTitle("New scheduled task")
        .navigationBarTitleDisplayMode(.inline)
        .toolbar {
            ToolbarItem(placement: .cancellationAction) { Button("Cancel") { dismiss() } }
            ToolbarItem(placement: .confirmationAction) {
                Button("Save") { Task { await save() } }
                    .disabled(request.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty || isSaving)
            }
        }
        .onAppear { agentID = agentID ?? store.orchestrator?.id }
    }

    private func save() async {
        isSaving = true
        defer { isSaving = false }
        let clock = Calendar.current.dateComponents([.hour, .minute], from: time)
        var body: [String: Any] = [
            "request": request.trimmingCharacters(in: .whitespacesAndNewlines),
            "title": title.trimmingCharacters(in: .whitespacesAndNewlines),
            "repeat": repeatKind.rawValue,
            "at": String(format: "%02d:%02d", clock.hour ?? 9, clock.minute ?? 0),
            "timeZone": TimeZone.current.identifier,
        ]
        if let agentID { body["agentId"] = agentID.uuidString.lowercased() }
        switch repeatKind {
        case .weekly: body["weekday"] = weekday
        case .hourly: body["everyHours"] = everyHours
        case .once: body["on"] = day.formatted(.iso8601.year().month().day())
        default: break
        }
        do {
            onCreated(try await store.addSchedule(body))
            dismiss()
        } catch {
            self.error = LiveBackend.describe(error)
        }
    }
}
