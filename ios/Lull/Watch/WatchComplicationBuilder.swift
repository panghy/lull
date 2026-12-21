import Foundation

/// The Watch face payload of the babies on this phone, from the cache with the rules of the Watch's Now (`ComplicationPayloadBuilder`):
/// no network, nothing new asked of the server. A family on the free plan gets no plan-derived cue (`isFree`: the plan is left out, as
/// `WidgetSnapshotBuilder` does).
enum WatchComplicationBuilder {
    /// Nil when no one is signed in; an empty payload (the Watch wipes its face) when the family has no baby.
    @MainActor static func make(store: AppStore, isFree: Bool) -> ComplicationPayload? {
        guard store.signedIn else { return nil }
        var infos = store.babies
        // a family's first pull may not have the list yet: the baby on screen stands in, but never a baby that was removed (no current id)
        if infos.isEmpty, let one = store.baby, let current = store.currentBabyID, one.id.lowercased() == current.lowercased() { infos = [one] }
        let babies = infos.map { info -> ComplicationPayloadBuilder.Baby in
            let id = info.id.lowercased()
            return ComplicationPayloadBuilder.Baby(id: id, name: BabyLook.label(info.name), events: store.events(ofBaby: id),
                                                   plan: store.plan(ofBaby: id), dreamFeedOn: info.dreamFeed == .open, colorIndex: info.colorIndex)
        }
        return ComplicationPayloadBuilder.payload(babies: babies, activeBabyId: store.currentBabyID, now: store.now, isFree: isFree)
    }
}
