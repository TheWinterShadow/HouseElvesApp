import AppIntents
import OSLog
import SwiftUI
import WidgetKit

/// Shows in Console.app (filter on "AskDobby") when the widget misbehaves.
let widgetLog = Logger(subsystem: "com.thewintershadow.house.elves.widget", category: "AskDobby")

/// The Ask Dobby widget: a glowing orb, in small and medium sizes.
///
/// Small: the orb and "Ask Dobby…". Medium: the orb, a greeting, the quote of the day and a
/// message box. Either one opens Dobby's latest chat with the keyboard up. It's a still picture
/// (iOS doesn't run animations in widgets); the greeting changes through the day, and the quote
/// comes fresh from the internet each morning (see QuoteOfTheDay).
/// Its look comes from the same five themes as the app, picked in Edit Widget, and starts on
/// "Same as app".
struct AskDobbyWidget: Widget {
    static let askURL = URL(string: "houseelves://ask")!

    var body: some WidgetConfiguration {
        AppIntentConfiguration(kind: "AskDobby", intent: AskDobbyConfiguration.self, provider: OrbTimeline()) { entry in
            OrbWidgetView(entry: entry)
                .widgetURL(Self.askURL)
        }
        .configurationDisplayName("Ask Dobby")
        .description("A quick way into Dobby, with the quote of the day.")
        .supportedFamilies([.systemSmall, .systemMedium])
    }
}

// MARK: - Edit Widget options

enum WidgetTheme: String, AppEnum, CaseIterable {
    case sameAsApp, classic, storybook, bubbly, nightSky, glass

    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Theme"
    static let caseDisplayRepresentations: [WidgetTheme: DisplayRepresentation] = [
        .sameAsApp: "Same as app",
        .classic: "Classic",
        .storybook: "Cozy Storybook",
        .bubbly: "Bright & Bubbly",
        .nightSky: "Magical Night Sky",
        .glass: "Playful Glass",
    ]
}

struct AskDobbyConfiguration: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Ask Dobby"
    static let description = IntentDescription("Pick the widget's look. It can differ from the app's.")

    @Parameter(title: "Theme", default: .sameAsApp)
    var theme: WidgetTheme

    @Parameter(title: "Quote of the day", default: true)
    var showQuote: Bool

    @Parameter(title: "Greeting", default: true)
    var showGreeting: Bool
}

// MARK: - Timeline

struct OrbEntry: TimelineEntry {
    let date: Date
    let theme: WidgetTheme  // Never .sameAsApp here: already resolved.
    let name: String
    let greeting: String
    let quote: (text: String, author: String)?
}

struct OrbTimeline: AppIntentTimelineProvider {
    static let sample = (text: "Do or do not. There is no try.", author: "Yoda")

    func placeholder(in context: Context) -> OrbEntry {
        entry(at: .now, configuration: AskDobbyConfiguration(), quote: Self.sample)
    }

    func snapshot(for configuration: AskDobbyConfiguration, in context: Context) async -> OrbEntry {
        let quote = context.isPreview ? Self.sample : (await QuoteOfTheDay.today()).quote ?? Self.sample
        return entry(at: .now, configuration: configuration, quote: quote)
    }

    /// Today only: an entry now and at each change of greeting. Tomorrow's quote isn't known yet,
    /// so the widget asks again a little after midnight (after the quote services have moved on).
    func timeline(for configuration: AskDobbyConfiguration, in context: Context) async -> Timeline<OrbEntry> {
        let calendar = Calendar.current
        let today = calendar.startOfDay(for: .now)
        // Never waits long on the internet: iOS gives up on a slow widget and leaves its grey
        // placeholder up. Without a fresh quote it shows the last one and tries again soon.
        var quote: QuoteOfTheDay.Quote?
        var fresh = true
        if configuration.showQuote { (quote, fresh) = await QuoteOfTheDay.today() }
        widgetLog.info("Timeline: theme \(configuration.theme.rawValue, privacy: .public), quote fresh: \(fresh)")
        var moments: [Date] = [.now]
        for hour in [5, 12, 18] {
            if let moment = calendar.date(byAdding: .hour, value: hour, to: today), moment > .now {
                moments.append(moment)
            }
        }
        let tomorrow = calendar.date(byAdding: DateComponents(day: 1, hour: 1, minute: 5), to: today) ?? .now
        let refresh = fresh ? tomorrow : min(tomorrow, Date.now.addingTimeInterval(20 * 60))
        return Timeline(entries: moments.map { entry(at: $0, configuration: configuration, quote: quote) },
                        policy: .after(refresh))
    }

    private func entry(at date: Date, configuration: AskDobbyConfiguration,
                       quote: (text: String, author: String)?) -> OrbEntry {
        let shared = UserDefaults(suiteName: QuoteOfTheDay.group)
        let theme = configuration.theme == .sameAsApp
            ? WidgetTheme(rawValue: shared?.string(forKey: "widget.appTheme") ?? "") ?? .classic
            : configuration.theme
        let name = shared?.string(forKey: "widget.name") ?? "Dobby"
        return OrbEntry(date: date, theme: theme == .sameAsApp ? .classic : theme, name: name,
                        greeting: configuration.showGreeting ? Self.greeting(at: date) : "",
                        quote: configuration.showQuote ? quote : nil)
    }

    private static func greeting(at date: Date) -> String {
        switch Calendar.current.component(.hour, from: date) {
        case 5..<12: "Good morning"
        case 12..<18: "Good afternoon"
        default: "Good evening"
        }
    }
}

// MARK: - Quote of the day

/// The quote of the day, from the internet.
///
/// ZenQuotes' daily quote first: free, no key, one quote for everyone each day (it asks for a
/// credit, which the app's Settings gives). If it doesn't answer, FavQs' quote of the day. The
/// answer is kept for the day in the App Group, so the widget asks once a day; with no network,
/// the last quote it got stands in, and nothing is shown only if it has never got one.
enum QuoteOfTheDay {
    static let group = "group.com.thewintershadow.house.elves"
    typealias Quote = (text: String, author: String)

    /// Today's quote, and whether it's really today's (false: the last one saved, or none).
    /// Gives the internet at most a few seconds.
    static func today() async -> (quote: Quote?, fresh: Bool) {
        let shared = UserDefaults(suiteName: group)
        let day = dayKey(.now)
        if shared?.string(forKey: "quote.day") == day, let saved = saved(shared) { return (saved, true) }
        let fetched = await withTaskGroup(of: Quote?.self) { group -> Quote? in
            group.addTask { await fromTheInternet() }
            group.addTask {
                try? await Task.sleep(for: .seconds(5))
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let fetched else {
            widgetLog.error("No quote from ZenQuotes or FavQs in time")
            return (saved(shared), false)
        }
        shared?.set(day, forKey: "quote.day")
        shared?.set(fetched.text, forKey: "quote.text")
        shared?.set(fetched.author, forKey: "quote.author")
        return (fetched, true)
    }

    private static func fromTheInternet() async -> Quote? {
        if let quote = await zenQuotes(), !quote.text.isEmpty { return quote }
        return await favQs()
    }

    /// [{"q": "…", "a": "…", "h": "…"}]
    private static func zenQuotes() async -> Quote? {
        guard let rows = await json(from: "https://zenquotes.io/api/today") as? [[String: Any]],
              let text = rows.first?["q"] as? String, let author = rows.first?["a"] as? String,
              !author.lowercased().contains("zenquotes") else { return nil }  // Its "too many requests" note.
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), author)
    }

    /// {"qotd_date": "…", "quote": {"body": "…", "author": "…"}}
    private static func favQs() async -> Quote? {
        guard let body = await json(from: "https://favqs.com/api/qotd") as? [String: Any],
              let quote = body["quote"] as? [String: Any],
              let text = quote["body"] as? String, let author = quote["author"] as? String else { return nil }
        return (text.trimmingCharacters(in: .whitespacesAndNewlines), author)
    }

    private static func json(from address: String) async -> Any? {
        guard let url = URL(string: address) else { return nil }
        var request = URLRequest(url: url, timeoutInterval: 4)
        request.setValue("application/json", forHTTPHeaderField: "Accept")
        guard let answer = try? await URLSession.shared.data(for: request),
              (answer.1 as? HTTPURLResponse)?.statusCode == 200 else { return nil }
        return try? JSONSerialization.jsonObject(with: answer.0)
    }

    private static func saved(_ shared: UserDefaults?) -> Quote? {
        guard let text = shared?.string(forKey: "quote.text"), let author = shared?.string(forKey: "quote.author")
        else { return nil }
        return (text, author)
    }

    private static func dayKey(_ date: Date) -> String {
        let parts = Calendar.current.dateComponents([.year, .month, .day], from: date)
        return String(format: "%04d-%02d-%02d", parts.year ?? 0, parts.month ?? 0, parts.day ?? 0)
    }
}

// MARK: - Looks

/// Each theme's colors for the widget, from the app's themes.
struct OrbLook {
    let background: LinearGradient
    let ink: Color
    let soft: Color
    let orb: [Color]  // Center to edge.
    let glow: Color
    let spark: Color
    let field: Color
    let fieldInk: Color
    let fieldBorder: Color
    let send: Color
    let sendInk: Color
    let serifQuote: Bool
    let stars: Bool
    let bubbles: Color?

    static func of(_ theme: WidgetTheme, dark: Bool) -> OrbLook {
        switch theme {
        case .storybook:
            OrbLook(background: gradient(0xFFF8E8, 0xF3E6C8), ink: hex(0x3B2A12), soft: hex(0x7A6646),
                    orb: [hex(0xFFFBE8), hex(0xFFD97A), hex(0xD9A441), hex(0x9A6A12)], glow: hex(0xD9A441),
                    spark: hex(0xC45B4A), field: hex(0xFFFAF0), fieldInk: hex(0x9A8566), fieldBorder: hex(0xE7D7B6),
                    send: hex(0x5E8C4A), sendInk: hex(0xFFFDF4), serifQuote: true, stars: false, bubbles: nil)
        case .bubbly:
            OrbLook(background: gradient(0xFFF0F7, 0xEEF6FF), ink: hex(0x3A1D4F), soft: hex(0x7A6A8A),
                    orb: [.white, hex(0xFFB3D4), hex(0xFF5FA2), hex(0x8B5CF6)], glow: hex(0xFF5FA2),
                    spark: hex(0x3DDC97), field: .white, fieldInk: hex(0xA08CB3), fieldBorder: hex(0xF1DCF0),
                    send: hex(0x8B5CF6), sendInk: .white, serifQuote: false, stars: false,
                    bubbles: hex(0x8B5CF6).opacity(0.16))
        case .nightSky:
            OrbLook(background: gradient(0x2A2370, 0x0B1230), ink: hex(0xF6F1E3), soft: hex(0xF6F1E3).opacity(0.7),
                    orb: [hex(0xFFFBE8), hex(0xFFE2A3), hex(0xFFC56B), hex(0xE08A3C)], glow: hex(0xFFC56B),
                    spark: hex(0x6BE4FF), field: .white.opacity(0.1), fieldInk: .white.opacity(0.75),
                    fieldBorder: .white.opacity(0.16), send: hex(0xFFC56B), sendInk: hex(0x0B1230),
                    serifQuote: true, stars: true, bubbles: nil)
        case .glass:
            OrbLook(background: LinearGradient(colors: ([0xFFD6C9, 0xD9C8FF, 0xC8F5E4, 0xC9E6FF] as [UInt32]).map(hex),
                                               startPoint: .topLeading, endPoint: .bottomTrailing),
                    ink: hex(0x2A2550), soft: hex(0x5A568A),
                    orb: [.white, hex(0xC9E6FF), hex(0xD9C8FF), hex(0x5B4BDB)], glow: hex(0x5B4BDB),
                    spark: hex(0xFF7A59), field: .white.opacity(0.65), fieldInk: hex(0x7A76A8),
                    fieldBorder: .white.opacity(0.9), send: hex(0x5B4BDB), sendInk: .white,
                    serifQuote: false, stars: false, bubbles: nil)
        case .classic, .sameAsApp:
            dark
                ? OrbLook(background: gradient(0x1C1C1E, 0x1C1C1E), ink: hex(0xF2F2F7), soft: hex(0xA1A1AA),
                          orb: [.white, hex(0xC9B8FF), hex(0x9F7AEA), hex(0x6D3FD1)], glow: hex(0x9F7AEA),
                          spark: hex(0xD6C8FF), field: hex(0x2C2C2E), fieldInk: hex(0xA1A1AA),
                          fieldBorder: hex(0x3A3A3C), send: hex(0x9F7AEA), sendInk: .white,
                          serifQuote: false, stars: false, bubbles: nil)
                : OrbLook(background: gradient(0xFFFFFF, 0xFFFFFF), ink: hex(0x1C1C1E), soft: hex(0x6E6E73),
                          orb: [.white, hex(0xC9B8FF), hex(0x8B5CF6), hex(0x5B2FD1)], glow: hex(0x8B5CF6),
                          spark: hex(0x8B5CF6), field: hex(0xF2F2F7), fieldInk: hex(0x8E8E93),
                          fieldBorder: hex(0xE5E5EA), send: hex(0x7C3AED), sendInk: .white,
                          serifQuote: false, stars: false, bubbles: nil)
        }
    }

    private static func hex(_ value: UInt32) -> Color {
        Color(red: Double((value >> 16) & 0xFF) / 255, green: Double((value >> 8) & 0xFF) / 255,
              blue: Double(value & 0xFF) / 255)
    }

    private static func gradient(_ top: UInt32, _ bottom: UInt32) -> LinearGradient {
        LinearGradient(colors: [hex(top), hex(bottom)], startPoint: .top, endPoint: .bottom)
    }
}

// MARK: - Views

struct OrbWidgetView: View {
    let entry: OrbEntry
    @Environment(\.widgetFamily) private var family
    @Environment(\.colorScheme) private var colorScheme

    var body: some View {
        let look = OrbLook.of(entry.theme, dark: colorScheme == .dark)
        Group {
            if family == .systemMedium {
                medium(look)
            } else {
                small(look)
            }
        }
        .foregroundStyle(look.ink)
        .fontDesign(.rounded)
        .containerBackground(for: .widget) {
            ZStack {
                look.background
                if entry.theme == .glass { Color.white.opacity(0.35) }
                Decorations(look: look)
            }
        }
    }

    private func small(_ look: OrbLook) -> some View {
        VStack(alignment: .leading, spacing: 0) {
            Orb(look: look, size: 46)
            Spacer(minLength: 8)
            Text("Ask \(entry.name)…")
                .font(.system(size: 20, weight: .heavy, design: .rounded))
                .lineLimit(2)
                .minimumScaleFactor(0.8)
            Text("Tap to start typing")
                .font(.caption2.weight(.medium))
                .foregroundStyle(look.soft)
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }

    private func medium(_ look: OrbLook) -> some View {
        VStack(alignment: .leading, spacing: 10) {
            HStack(alignment: .center, spacing: 12) {
                Orb(look: look, size: 56)
                VStack(alignment: .leading, spacing: 3) {
                    if !entry.greeting.isEmpty {
                        Text(entry.greeting)
                            .font(.system(size: 18, weight: .heavy, design: .rounded))
                            .lineLimit(1)
                    }
                    if let quote = entry.quote {
                        Text("\u{201C}\(quote.text)\u{201D}")
                            .font(look.serifQuote
                                  ? Font.system(size: 13, weight: .medium, design: .serif).italic()
                                  : Font.system(size: 13, weight: .semibold, design: .rounded))
                            .lineLimit(3)
                            .minimumScaleFactor(0.85)
                        Text(quote.author)
                            .font(.caption2.weight(.semibold))
                            .foregroundStyle(look.soft)
                    } else if entry.greeting.isEmpty {
                        Text("Ask \(entry.name) anything")
                            .font(.system(size: 18, weight: .heavy, design: .rounded))
                    }
                }
            }
            Spacer(minLength: 0)
            MessageField(look: look, prompt: "Ask \(entry.name) anything…")
        }
        .frame(maxWidth: .infinity, maxHeight: .infinity, alignment: .topLeading)
    }
}

/// The orb: a lit sphere with its glow and two sparks drawn in.
private struct Orb: View {
    let look: OrbLook
    let size: CGFloat

    var body: some View {
        Circle()
            .fill(RadialGradient(colors: look.orb, center: UnitPoint(x: 0.35, y: 0.3),
                                 startRadius: 0, endRadius: size * 0.62))
            .frame(width: size, height: size)
            .shadow(color: look.glow.opacity(0.55), radius: size * 0.28)
            .overlay {
                spark(diameter: size * 0.11, angle: -35, distance: size * 0.68)
                spark(diameter: size * 0.08, angle: 150, distance: size * 0.66)
            }
    }

    private func spark(diameter: CGFloat, angle: Double, distance: CGFloat) -> some View {
        Circle()
            .fill(look.spark)
            .frame(width: diameter, height: diameter)
            .shadow(color: look.spark, radius: 3)
            .offset(x: cos(angle * .pi / 180) * distance, y: sin(angle * .pi / 180) * distance)
    }
}

/// Looks like the chat's message box, so the widget reads as "type here".
private struct MessageField: View {
    let look: OrbLook
    let prompt: String

    var body: some View {
        HStack(spacing: 6) {
            Text(prompt)
                .font(.subheadline.weight(.bold))
                .foregroundStyle(look.fieldInk)
                .lineLimit(1)
            Spacer(minLength: 4)
            Image(systemName: "arrow.up")
                .font(.system(size: 13, weight: .heavy))
                .foregroundStyle(look.sendInk)
                .frame(width: 26, height: 26)
                .background(Circle().fill(look.send))
        }
        .padding(.leading, 13)
        .padding(.trailing, 6)
        .padding(.vertical, 6)
        .background(Capsule().fill(look.field))
        .overlay(Capsule().strokeBorder(look.fieldBorder, lineWidth: 1))
    }
}

/// Night Sky's stars and Bubbly's bubbles, drawn in place.
private struct Decorations: View {
    let look: OrbLook

    var body: some View {
        GeometryReader { geometry in
            let width = geometry.size.width, height = geometry.size.height
            if look.stars {
                ForEach(0..<18, id: \.self) { index in
                    Circle()
                        .fill(.white.opacity(index % 3 == 0 ? 0.9 : 0.55))
                        .frame(width: index % 4 == 0 ? 3 : 2, height: index % 4 == 0 ? 3 : 2)
                        .position(x: width * CGFloat((index * 37) % 96) / 100,
                                  y: height * CGFloat((index * 59) % 92) / 100)
                }
            }
            if let bubble = look.bubbles {
                ForEach(0..<6, id: \.self) { index in
                    let diameter = CGFloat(12 + (index % 3) * 9)
                    Circle()
                        .fill(bubble)
                        .frame(width: diameter, height: diameter)
                        .position(x: width * CGFloat((index * 29 + 40) % 95) / 100,
                                  y: height * CGFloat((index * 23 + 20) % 90) / 100)
                }
            }
        }
    }
}

#Preview(as: .systemMedium) {
    AskDobbyWidget()
} timeline: {
    OrbEntry(date: .now, theme: .nightSky, name: "Dobby", greeting: "Good evening",
             quote: ("It does not do to dwell on dreams and forget to live.", "Albus Dumbledore"))
}
