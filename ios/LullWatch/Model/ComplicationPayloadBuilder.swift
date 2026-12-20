import Foundation

/// Every baby's Watch face entry, worked out with the rules of Now (`WatchNowState`, itself `HomeV2.RingCentre`'s order). Compiled into the
/// iPhone app too, so the face the iPhone pushes and the one the Watch computes after its own log are the same.
///
/// Only an id, a name (for the face editor's picker) and the generic phase leave here: no birth date, no event, no note, no token.
nonisolated enum ComplicationPayloadBuilder {
    struct Baby {
        var id: String
        var name: String
        var events: [EventDTO]
        var plan: PlanDTO?
        var dreamFeedOn: Bool
        /// LUL-70: the baby's colour slot, for the rectangular face's dot.
        var colorIndex: Int?

        init(id: String, name: String, events: [EventDTO], plan: PlanDTO?, dreamFeedOn: Bool = true, colorIndex: Int? = nil) {
            self.id = id; self.name = name; self.events = events; self.plan = plan; self.dreamFeedOn = dreamFeedOn; self.colorIndex = colorIndex
        }
    }

    /// One baby's entry at `now`; nil for an id that is not a UUID. A family on the free plan gets no plan-derived cue (`isFree`: plan = nil).
    static func entry(_ baby: Baby, now: Date, isFree: Bool) -> ComplicationBabyEntry? {
        guard UUID(uuidString: baby.id) != nil else { return nil }
        let plan = isFree ? nil : baby.plan
        var face = WatchNowState.compute(events: baby.events, plan: plan, now: now, dreamFeedOn: baby.dreamFeedOn).complication(now: now)
        face.babyColorIndex = baby.colorIndex
        return ComplicationBabyEntry(id: baby.id, name: baby.name, snapshot: face)
    }

    /// The payload of `babies` (no baby: the explicit empty payload that wipes the Watch face). The active id falls back to the first baby.
    static func payload(babies: [Baby], activeBabyId: String?, now: Date, isFree: Bool) -> ComplicationPayload {
        let entries = babies.compactMap { entry($0, now: now, isFree: isFree) }
        let active = activeBabyId?.lowercased()
        let resolvedActive = entries.contains { $0.id == active } ? active : entries.first?.id
        return ComplicationPayload(activeBabyId: resolvedActive, updatedAt: now, babies: entries)
    }
}
