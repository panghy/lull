import Foundation
import WidgetKit

/// Keeps `widget-snapshot.json` in step with the app: written after a sync, a change of events or of the baby on screen and when the app
/// comes forward or goes back, a moment after the last change of a burst (so a run of edits does not spend WidgetKit's daily reload
/// budget), and not at all when nothing a widget shows has changed. Taking the data away is never debounced: signing out, a 401, leaving
/// the family, deleting the account or a baby, and a plan lapsing to free all rewrite or delete the file and reload every widget at once.
@MainActor final class WidgetSnapshotPublisher {
    enum Reload: Equatable {
        /// Both widgets' timelines, for a routine change.
        case widgets
        /// Every widget timeline now: the file was deleted or had data taken out of it.
        case all
    }

    /// A burst of changes waits this long after its last one.
    static let debounce: TimeInterval = 1.5

    let store: WidgetSnapshotStore
    private let build: () -> WidgetSnapshot?
    private let reload: (Reload) -> Void
    private let wait: (TimeInterval) async -> Void
    private var scheduled: Task<Void, Never>?
    /// What the file holds, to skip a write of the same payload.
    private var written: WidgetSnapshot?

    /// `build` returns nil when nobody is signed in (or there is no baby): the file is then deleted.
    init(store: WidgetSnapshotStore, build: @escaping () -> WidgetSnapshot?, reload: @escaping (Reload) -> Void = WidgetSnapshotPublisher.systemReload,
         wait: @escaping (TimeInterval) async -> Void = { try? await Task.sleep(for: .seconds($0)) }) {
        self.store = store; self.build = build; self.reload = reload; self.wait = wait
    }

    nonisolated static func systemReload(_ r: Reload) {
        switch r {
        case .widgets:
            WidgetCenter.shared.reloadTimelines(ofKind: LullWidgetKind.home)
            WidgetCenter.shared.reloadTimelines(ofKind: LullWidgetKind.lockScreen)
        case .all:
            WidgetCenter.shared.reloadAllTimelines()
        }
    }

    /// A change happened: publish once the changes stop.
    func schedule() {
        scheduled?.cancel()
        scheduled = Task { [weak self] in
            guard let self else { return }
            await self.wait(Self.debounce)
            guard !Task.isCancelled else { return }
            self.publishNow()
        }
    }

    /// Waits for a scheduled publish (tests).
    func settle() async { await scheduled?.value }

    /// Writes the snapshot now, and reloads the widgets only when it differs from the one on disk. Signed out: deletes the file.
    func publishNow() {
        guard let snapshot = build(), !snapshot.babies.isEmpty else {
            // nothing to show: delete what is there; with nothing there, there is nothing to reload
            if written != nil || store.load() != nil { wipe() }
            return
        }
        scheduled?.cancel()
        if let written, isCurrent(written, for: snapshot), store.load() != nil { return }
        guard store.save(snapshot) else { return }
        written = snapshot
        reload(.widgets)
    }

    /// The file already says what `snapshot` would, and is still fresh: no baby on it has reached its stale date as of `snapshot`'s time. An
    /// aged file with the same content is rewritten, or a widget gone to "Open Lull" would stay there.
    private func isCurrent(_ written: WidgetSnapshot, for snapshot: WidgetSnapshot) -> Bool {
        guard written.sameContent(as: snapshot), abs(snapshot.updatedAt - written.updatedAt) < Self.refreshAfter else { return false }
        return !written.babies.contains { WidgetDisplay.staleDate($0, updatedAt: written.updated) <= snapshot.updated }
    }

    /// An unchanged snapshot is still rewritten once its file is this old, so `updatedAt` never lags far behind.
    static let refreshAfter: TimeInterval = 3600

    /// Sign-out, a 401, leaving the family, deleting the account: the file goes and every widget says "Open Lull" now.
    func signedOut() {
        scheduled?.cancel()
        wipe()
    }

    /// A baby was deleted or removed: the file is rewritten without it (or deleted, with no baby left) and every widget reloads now.
    func babyRemoved() {
        scheduled?.cancel()
        guard let snapshot = build(), !snapshot.babies.isEmpty else { wipe(); return }
        write(snapshot)
    }

    /// The family's plan lapsed to free: every plan-derived date and word leaves the file now, so no widget shows a stale prediction.
    func becameFree() {
        scheduled?.cancel()
        guard let snapshot = build(), !snapshot.babies.isEmpty else { wipe(); return }
        write(snapshot.clearingPlanDerived())
    }

    private func write(_ snapshot: WidgetSnapshot) {
        if store.save(snapshot) { written = snapshot }
        reload(.all)
    }

    private func wipe() {
        store.wipe()
        written = nil
        reload(.all)
    }
}
