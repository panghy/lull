import SwiftUI

/// "+ More": the one-tap extras, picked by what the grid does not show.
struct MoreSheet: View {
    let store: WatchStore
    let close: () -> Void

    var body: some View {
        let state = store.nowState(at: store.clock())
        List {
            ForEach(WatchQuickLog.moreActions(for: state), id: \.self) { action in
                Button {
                    store.perform(action)
                    close()
                } label: {
                    Label(WatchQuickLog.title(of: action, snapshot: store.snapshot), systemImage: WatchQuickLog.symbol(of: action))
                        .font(LullActivityFont.ui(15, .semibold))
                }
            }
        }
        .navigationTitle("More")
    }
}
