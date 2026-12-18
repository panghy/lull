import AppIntents
import WidgetKit

/// Which baby a Home Screen widget shows: "Active Baby" (nothing chosen) or one pinned baby, so a family can put two side by side.
///
/// Privacy: the choice is not discoverable (no Shortcuts, no Siri suggestions, no Spotlight): `WidgetBabyEntity` is deliberately not
/// indexed for Spotlight. WidgetKit remembers the entity it was given, so nothing here is trusted: the provider uses only its `id`, looks it up in
/// the live snapshot (`WidgetBabyResolver`) and ignores it when there is no snapshot. The query offers only the babies in the snapshot, and
/// none when signed out.
struct SelectBabyWidgetIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "Choose a baby"
    static let description = IntentDescription("Show a particular baby, or follow the baby open in Lull.")
    static let isDiscoverable = false

    @Parameter(title: "Baby")
    var baby: WidgetBabyEntity?

    static var parameterSummary: some ParameterSummary { Summary("Show \(\.$baby)") }

    init() {}
}

struct WidgetBabyEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "Baby"
    static let defaultQuery = WidgetBabyEntityQuery()

    /// The baby's id (lower-cased UUID).
    var id: String
    /// The name the snapshot had when the choice was offered: only for the picker's row, never drawn by a widget.
    var name: String

    var displayRepresentation: DisplayRepresentation { DisplayRepresentation(title: "\(name)") }

    init(id: String, name: String) { self.id = id; self.name = name }
    init(_ entry: WidgetBabyDirectory.Entry) { self.init(id: entry.id, name: entry.name) }
}

struct WidgetBabyEntityQuery: EntityQuery {
    func entities(for identifiers: [String]) async throws -> [WidgetBabyEntity] {
        WidgetBabyDirectory.entries(for: identifiers, in: WidgetSnapshotStore.appGroup().load()).map(WidgetBabyEntity.init)
    }

    func suggestedEntities() async throws -> [WidgetBabyEntity] {
        WidgetBabyDirectory.all(WidgetSnapshotStore.appGroup().load()).map(WidgetBabyEntity.init)
    }
}
