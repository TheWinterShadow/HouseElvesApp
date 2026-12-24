import SwiftUI

/// Settings > Usage: how hard the model worked over the last week, per day and per elf.
struct UsageView: View {
    @Environment(AppStore.self) private var store
    @AppStorage("showUsageUnderReplies") private var showUnderReplies = true
    @State private var summary: UsageSummary?
    @State private var days = 7
    @State private var error: String?

    var body: some View {
        List {
            Section {
                Toggle("Show under each reply", isOn: $showUnderReplies)
            } footer: {
                Text("A small line under replies: how long it took and how full the model's context got.")
            }
            if let error {
                Section { Text(error).foregroundStyle(.red) }
            }
            if let summary {
                Section {
                    Picker("Period", selection: $days) {
                        Text("Today").tag(1)
                        Text("7 days").tag(7)
                        Text("30 days").tag(30)
                    }
                    .pickerStyle(.segmented)
                    LabeledContent("Model calls", value: "\(summary.modelCalls)")
                    LabeledContent("Average call", value: "\(summary.averageSeconds.formatted()) s")
                    if let limit = summary.contextLimit {
                        LabeledContent("Context size", value: UsageFormat.tokens(limit))
                    }
                }
                Section("By day") {
                    let longest = summary.days.map(\.seconds).max() ?? 1
                    ForEach(summary.days) { day in
                        VStack(alignment: .leading, spacing: 4) {
                            HStack {
                                Text(day.title).font(.subheadline)
                                Spacer()
                                Text("\(day.modelCalls) calls · \(UsageFormat.duration(day.seconds))")
                                    .font(.caption.monospacedDigit())
                                    .foregroundStyle(.secondary)
                            }
                            GeometryReader { geo in
                                Capsule().fill(Color.accentColor.opacity(0.6))
                                    .frame(width: max(4, geo.size.width * day.seconds / max(longest, 1)))
                            }
                            .frame(height: 6)
                        }
                    }
                }
                Section("By elf") {
                    ForEach(summary.agents) { row in
                        LabeledContent(row.name) {
                            Text("\(row.modelCalls) calls · \(UsageFormat.duration(row.seconds)) · up to \(UsageFormat.tokens(row.biggestContext))")
                                .font(.caption.monospacedDigit())
                        }
                    }
                }
            }
        }
        .overlay { if summary == nil && error == nil { ProgressView() } }
        .navigationTitle("Usage")
        .task(id: days) { await load() }
        .refreshable { await load() }
    }

    private func load() async {
        do {
            summary = try await store.usage(days: days)
            error = nil
        } catch {
            self.error = LiveBackend.describe(error)
        }
    }
}

enum UsageFormat {
    static func tokens(_ count: Int) -> String {
        count >= 1000 ? "\((Double(count) / 1000).formatted(.number.precision(.fractionLength(0...1))))k" : "\(count)"
    }

    static func duration(_ seconds: Double) -> String {
        seconds >= 60 ? "\(Int(seconds) / 60) min \(Int(seconds) % 60) s"
            : "\(seconds.formatted(.number.precision(.fractionLength(0...1)))) s"
    }
}
