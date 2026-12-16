import ActivityKit
import AppIntents
import Foundation

/// A Live Activity button. The system runs `perform()` in Lull's own process (a `LiveActivityIntent`), so the write goes through the app's
/// store and queue; the widget extension only draws the button.
struct LullActivityIntent: LiveActivityIntent {
    static let title: LocalizedStringResource = "Lull Lock Screen action"
    static let isDiscoverable = false

    @Parameter(title: "Baby") var babyId: String
    @Parameter(title: "Action") var action: String
    @Parameter(title: "Event") var eventId: String
    @Parameter(title: "Plan row") var rowId: String
    @Parameter(title: "Night") var isNight: Bool
    @Parameter(title: "Amount") var amountMl: Int
    @Parameter(title: "Point") var point: String
    @Parameter(title: "Token") var token: String

    init() {}

    init(_ r: LullActivityRequest) {
        babyId = r.babyId; action = r.action.rawValue; eventId = r.eventId ?? ""; rowId = r.rowId ?? ""; isNight = r.isNight
        amountMl = r.amountMl ?? 0; point = r.point ?? ""; token = r.token ?? ""
    }

    var request: LullActivityRequest? {
        guard let a = LullActivityAction(rawValue: action) else { return nil }
        func text(_ s: String) -> String? { s.isEmpty ? nil : s }
        return LullActivityRequest(babyId: babyId.lowercased(), action: a, eventId: text(eventId)?.lowercased(), rowId: text(rowId), isNight: isNight,
                                   amountMl: amountMl > 0 ? amountMl : nil, point: text(point), token: text(token))
    }

    func perform() async throws -> some IntentResult {
        #if LULL_APP
        if let r = request { await LiveActivityActions.perform(r) }
        #endif
        return .result()
    }
}
