import AppIntents
import WidgetKit

/// Which baby a Watch complication shows: "Follow active baby" (nothing chosen) or one pinned baby, so a family can put two side by side.
///
/// Privacy (the LUL-10 pattern of `SelectBabyWidgetIntent`): the choice is not discoverable (no Shortcuts, no Siri suggestions, no
/// Spotlight): `WatchBabyEntity` is deliberately not indexed. WidgetKit remembers the entity it was given, so nothing here is trusted: the
/// provider uses only its `id`, looks it up in the live payload (`ComplicationBabyResolver`) and ignores it when there is no payload. The
/// name is only for the face editor's row: it never reaches `LullComplicationEntry`, the dial or an accessibility label.
struct SelectWatchBabyIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose a baby"
    static let description = IntentDescription("Show a particular baby, or follow the baby open in Lull.")
    static let isDiscoverable = false

    @Parameter(title: "Baby")
    var baby: WatchBabyEntity?

    static var parameterSummary: some ParameterSummary { Summary("Show \(\.$baby)") }

    init() {}
    init(baby: WatchBabyEntity?) { self.baby = baby }
}

struct WatchBabyEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Baby"
    static let defaultQuery = WatchBabyEntityQuery()

    /// The baby's id (lower-cased UUID).
    var id: String
    /// The name the payload had when the choice was offered: only for the picker's row, never drawn by a complication.
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(id: String, name: String) { self.id = id; self.name = name }
    init(_ entry: WatchBabyDirectory.Entry) { self.init(id: entry.id, name: entry.name) }
}

/// Only the babies in the live payload; none when signed out or the file is absent; never a made-up entity.
struct WatchBabyEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WatchBabyEntity] {
        WatchBabyDirectory.entries(for: identifiers, in: ComplicationStore().loadPayload()).map(WatchBabyEntity.init)
    }

    func suggestedEntities() async throws -> [WatchBabyEntity] {
        WatchBabyDirectory.all(ComplicationStore().loadPayload()).map(WatchBabyEntity.init)
    }
}
