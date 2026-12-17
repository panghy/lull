import Foundation

/// How History writes an event: "Bottle · 120 ml", "Nap · 48m", "Diaper · Wet".
nonisolated enum WatchEventText {
    static let shownTypes: Set<String> = [EventKind.sleep, EventKind.bottle, EventKind.breast, EventKind.diaper, EventKind.cue, EventKind.stir]

    static func isShown(_ e: EventDTO) -> Bool { shownTypes.contains(e.type) }

    static func symbol(_ e: EventDTO) -> String {
        switch e.type {
        case EventKind.sleep: "moon.zzz.fill"
        case EventKind.bottle: "waterbottle.fill"
        case EventKind.breast: "heart.fill"
        case EventKind.diaper: "drop.fill"
        case EventKind.stir: "waveform"
        default: "eye.fill"
        }
    }

    /// "Bottle · 120 ml".
    static func title(_ e: EventDTO, calendar: Calendar = .current) -> String {
        switch e.type {
        case EventKind.sleep:
            let hour = calendar.component(.hour, from: e.startAt)
            let name = hour >= 19 || hour < 6 ? "Night" : "Nap"
            guard let end = e.endAt else { return "\(name) · asleep" }
            return "\(name) · \(WatchFmt.duration(end.timeIntervalSince(e.startAt)))"
        case EventKind.bottle:
            if let ml = e.payload["takenMl"]?.doubleValue ?? e.payload["offeredMl"]?.doubleValue { return "Bottle · \(Int(ml)) ml" }
            return "Bottle"
        case EventKind.breast:
            guard let end = e.endAt else { return "Breast · running" }
            return "Breast · \(WatchFmt.duration(end.timeIntervalSince(e.startAt)))"
        case EventKind.diaper:
            switch e.text("kind") { case "dirty": return "Diaper · Dirty"; case "both": return "Diaper · Both"; default: return "Diaper · Wet" }
        case EventKind.stir: return "Stir"
        default:
            let kind = (e.text("kind") ?? "").replacingOccurrences(of: "_", with: " ").capitalized
            return kind.isEmpty ? "Cue" : "Cue · \(kind)"
        }
    }

    static func time(_ e: EventDTO) -> String { WatchFmt.short(e.startAt) }
}
