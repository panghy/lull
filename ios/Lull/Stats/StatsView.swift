import SwiftUI
import Charts

/// Kept on this phone: when a Stats day starts, and the range last shown (Week at first).
enum StatsPrefs {
    static let boundaryKey = "stats.dayBoundary"
    static let rangeKey = "stats.range"
}

/// The colours of Stats (the approved mocks), on the dark backdrop.
enum StatsColors {
    static let night = Color(red: 0x6E / 255, green: 0x61 / 255, blue: 0xCC / 255)
    static let nightLine = Color(red: 0xB3 / 255, green: 0xA9 / 255, blue: 0xFA / 255)
    static let naps = Color(red: 0xC9 / 255, green: 0xC2 / 255, blue: 0xFF / 255)
    static let napsLine = Color(red: 0xEE / 255, green: 0xEB / 255, blue: 0xFF / 255)
    static let formula = Color(red: 0x93 / 255, green: 0xDC / 255, blue: 0xC4 / 255)
    static let breastMilk = Color(red: 0xF1 / 255, green: 0xE4 / 255, blue: 0xC8 / 255)
    static let unspecified = Color.white.opacity(0.45)
    static let band = Color(red: 0xE6 / 255, green: 0xD1 / 255, blue: 0xA8 / 255)
    static let diapers = Color(red: 0xF2 / 255, green: 0xB4 / 255, blue: 0x8C / 255)
    /// Diapers stacked by kind, warm peach to terracotta: wet the lightest, both the diapers peach, dirty the deepest.
    static let diaperWet = Color(red: 0xF8 / 255, green: 0xD6 / 255, blue: 0xB4 / 255)
    static let diaperBoth = diapers
    static let diaperDirty = Color(red: 0xD0 / 255, green: 0x83 / 255, blue: 0x5E / 255)
    static let better = Color(red: 0x9F / 255, green: 0xE3 / 255, blue: 0xC9 / 255)
    /// Unselected bars while another is touched.
    static let dimmed = 0.4

    static func of(_ part: StatsPart) -> Color {
        switch part {
        case .night: night
        case .naps, .planned: naps
        case .target: band
        case .formula: formula
        case .breastMilk: breastMilk
        case .unspecified: unspecified
        }
    }
}

/// Stats for the baby on screen: Sleep and Feeding for a day, the last 7 complete days, or the last 30. Self-contained: Home's first page
/// on the iPhone, and a rail destination on the iPad.
struct StatsView<Chip: View>: View {
    let store: AppStore
    /// False while the page is off screen in Home's pager: nothing is computed then.
    var active = true
    /// The baby's name chip, at the top of the page in the rail layouts (on the phone it is pinned above Home's pages).
    var babyChip: (() -> Chip)?
    @State private var width: Double = 0
    @AppStorage(StatsPrefs.rangeKey) private var rangeRaw = StatsRange.week.rawValue
    @AppStorage(StatsPrefs.boundaryKey) private var boundaryRaw = DayBoundary.midnight.rawValue
    @State private var offset = 0
    @State private var memo = StatsMemo()
    @Environment(\.layoutMode) private var mode
    /// Above the chip row, below the status bar: Home's (`EdgeMargins.top`).
    @Environment(\.headerTop) private var headerTop

    private var range: StatsRange { StatsRange(rawValue: rangeRaw) ?? .week }
    private var boundary: DayBoundary { DayBoundary(rawValue: boundaryRaw) ?? .midnight }

    var body: some View {
        let columns = StatsLayout.columns(width: width)
        let pinned = StatsLayout.pinsHeader(hasChip: babyChip != nil)
        let side = StatsLayout.sideMargin(mode)
        let s = sums
        VStack(spacing: 0) {
            // beside the rail the chip row is pinned above the scroll, at Home's margins, so the baby's chip does not move between them
            if pinned, let babyChip {
                HStack(alignment: .center, spacing: 20) {
                    babyChip()
                    if columns == 2 {
                        // the mock's rail layout: the chip and the period on the left, the range on the right
                        if let s { header(s).frame(maxWidth: 360) }
                        Spacer(minLength: 0)
                        rangePicker.frame(maxWidth: 420)
                    } else {
                        Spacer(minLength: 0)
                    }
                }
                .padding(.horizontal, side).padding(.top, headerTop)
                .clearsStatusCluster(side: side)
            }
            ScrollView {
                VStack(alignment: .leading, spacing: 16) {
                    if let s {
                        if !pinned || columns == 1 {
                            rangePicker
                            header(s)
                        }
                        Group {
                            switch s {
                            case .day(let d): StatsDayContent(store: store, day: d, offset: offset, boundary: boundary, columns: columns)
                            case .period(let p): StatsPeriodContent(store: store, period: p, offset: offset, columns: columns)
                            }
                        }
                        // a touched bar belongs to this baby, range, period and day boundary: a change of any clears it
                        .id("\(store.currentBabyID ?? "")|\(rangeRaw)|\(offset)|\(boundaryRaw)")
                    }
                }
                .padding(.horizontal, side)
                .padding(.top, StatsLayout.scrollTopInset(pinned: pinned))
                .padding(.bottom, 12)
            }
            .scrollIndicators(.hidden)
            .refreshable { await store.pullToRefresh() }
            .accessibilityIdentifier("statsView")
        }
        // the page's width less its margins: the same 800 pt rule for two columns as before
        .onGeometryChange(for: Double.self) { Double($0.size.width) } action: { width = max(0, $0 - 2 * Double(side)) }
        .onChange(of: rangeRaw) { offset = 0 }
    }

    /// The sums on screen, from the cache while nothing they depend on changed (the same minute, events, range and day boundary).
    private var sums: StatsMemo.Sums? {
        let key = StatsMemo.Key(baby: store.currentBabyID, range: range, offset: offset, boundary: boundary, revision: store.eventsRevision,
                                minute: Int(store.now.timeIntervalSince1970 / 60))
        return memo.sums(for: key, active: active) {
            switch range {
            case .day: .day(StatsEngine.dayView(offset: offset, events: store.events, now: store.now, boundary: boundary, calendar: store.calendar))
            case .week, .month: .period(StatsEngine.period(range, offset: offset, events: store.events, now: store.now, boundary: boundary, calendar: store.calendar))
            }
        }
    }

    private var rangePicker: some View {
        HStack(spacing: 4) {
            ForEach(StatsRange.allCases) { r in
                let on = r == range
                Button { rangeRaw = r.rawValue } label: {
                    Text(r.title).font(Theme.ui(16, weight: .semibold)).foregroundStyle(on ? Theme.text : Theme.textDim)
                        .frame(maxWidth: .infinity, minHeight: StatsLayout.rangeSegmentMinHeight)
                        .modifier(StatsRangeFill(on: on))
                }
                .buttonStyle(.plain)
                .accessibilityAddTraits(on ? .isSelected : [])
                .accessibilityIdentifier("stats.range.\(r.rawValue)")
            }
        }.glassGroup(4)
        .padding(StatsLayout.rangePickerInset)
        .background(Capsule().fill(.regularMaterial))
        .overlay(Capsule().strokeBorder(Theme.line, lineWidth: 0.5))
        .layoutProbe("stats.rangePicker")
    }

    private func header(_ s: StatsMemo.Sums) -> some View {
        let t = StatsTitles.title(range: range, offset: offset, sums: s, calendar: store.calendar)
        return HStack {
            Button { offset += 1 } label: { Image(systemName: "chevron.left").frame(width: 44, height: 44) }
                .accessibilityLabel(range == .day ? "Previous day" : range == .week ? "Previous week" : "Previous 30 days")
                .accessibilityIdentifier("stats.prev")
            Spacer()
            VStack(spacing: 2) {
                Text(t.title).font(Theme.ui(19, weight: .bold)).foregroundStyle(Theme.text)
                Text(t.subtitle).font(Theme.ui(14)).foregroundStyle(Theme.textDim)
            }
            .accessibilityElement(children: .combine).accessibilityIdentifier("stats.title")
            Spacer()
            Button { offset = max(0, offset - 1) } label: { Image(systemName: "chevron.right").frame(width: 44, height: 44) }
                .disabled(offset == 0).opacity(offset == 0 ? 0.3 : 1)
                .accessibilityLabel(range == .day ? "Next day" : range == .week ? "Next week" : "Next 30 days")
                .accessibilityIdentifier("stats.next")
        }
        .foregroundStyle(Theme.text)
    }
}

/// The last sums Stats computed, and what they were computed for: the page shows them again until something changes.
@MainActor final class StatsMemo {
    struct Key: Equatable {
        var baby: String?
        var range: StatsRange
        var offset: Int
        var boundary: DayBoundary
        var revision: Int
        var minute: Int
    }
    enum Sums: Equatable { case day(StatsDay), period(StatsPeriod) }
    private var key: Key?
    private var value: Sums?
    var hasValue: Bool { value != nil }
    /// Shown (`active`): the sums for `k`, computed only when `k` changed. Off screen: the last sums as they were (nil before the first
    /// time it was shown), nothing computed whatever ticked or arrived meanwhile.
    func sums(for k: Key, active: Bool, compute: () -> Sums) -> Sums? {
        guard active else { return value }
        if k == key, let value { return value }
        let v = compute(); key = k; value = v
        return v
    }
}

extension StatsView where Chip == EmptyView {
    /// Home's first page on the phone: the chip is pinned above the pages.
    init(store: AppStore, active: Bool = true) { self.init(store: store, active: active, babyChip: nil) }
}

/// One column on the phone; Sleep and Feeding side by side on a page this wide (the iPad, the unfolded Duo).
enum StatsLayout {
    static let twoColumnsFrom = 800.0
    /// The page's side margins: Home's (20 pt on the phone, 28 pt beside the rail).
    static func sideMargin(_ mode: LayoutMode) -> CGFloat { EdgeMargins.side(mode) }
    /// The range control: 36 pt segments inside a 4 pt inset, 44 pt in all, the baby chip's height (one centre line, a full touch target).
    static let rangeSegmentMinHeight: CGFloat = 36
    static let rangePickerInset: CGFloat = 4
    static let rangePickerHeight: CGFloat = rangeSegmentMinHeight + 2 * rangePickerInset
    /// With the chip (beside the rail) its row is pinned above the scroll, as on Home; on the phone Home pins the chip itself.
    static func pinsHeader(hasChip: Bool) -> Bool { hasChip }
    /// LUL-150: in Home's pager (`!pinned`), clears the compact daytime sun disc & rays in the upper-right sky just like `HomeFeedPage`;
    /// beside the rail (`pinned`), Stats sits on the plain backdrop and keeps its 12 pt scroll inset.
    static func scrollTopInset(pinned: Bool) -> CGFloat { pinned ? 12 : HomeFeedPage.topInset }
    static func columns(width: Double) -> Int { width >= twoColumnsFrom ? 2 : 1 }
}

/// "Compared with the week before" (or the 30 days before): each average and its change; nil when there is nothing to compare with.
enum StatsCompare {
    struct Row: Equatable { var label: String; var value: String; var change: String?; var better: Bool }
    static func rows(_ p: StatsPeriod, unit: VolumeUnit = .ml) -> [Row] {
        let q = p.previousPeriod
        func time(_ label: String, _ f: (StatsPeriod) -> Double?) -> Row {
            let now = f(p), before = f(q)
            var change: String?, up = false
            if let now, let before {
                let d = Int(((now - before) / 60).rounded())
                change = d == 0 ? "same" : d > 0 ? "▲ +\(StatsText.hm(Double(d) * 60))" : "−\(StatsText.hm(Double(-d) * 60))"
                up = d > 0
            }
            return Row(label: label, value: now.map { StatsText.hm($0) } ?? "–", change: change, better: up)
        }
        func amount(_ label: String, _ unit: String, digits: Int, trim: Bool = false, _ f: (StatsPeriod) -> Double?) -> Row {
            let now = f(p), before = f(q)
            let fmt = { (v: Double) in trim ? VolumeUnit.trimmed(v) : digits == 0 ? String(Int(v.rounded())) : String(format: "%.\(digits)f", v) }
            var change: String?, up = false
            if let now, let before {
                let d = now - before, step = digits == 0 ? 0.5 : 0.05
                change = abs(d) < step ? "same" : d > 0 ? "▲ +\(fmt(d))\(unit)" : "−\(fmt(-d))\(unit)"
                up = d > 0 && abs(d) >= step
            }
            return Row(label: label, value: now.map { fmt($0) + (unit.isEmpty ? " a day" : "\(unit) a day") } ?? "–", change: change, better: up)
        }
        return [time("Total sleep") { $0.averageTotal }, time("Night") { $0.averageNight }, time("Naps") { $0.averageNaps },
                unit == .ml ? amount("Milk", " ml", digits: 0) { $0.averageMilk(.ml) }
                    : amount("Milk", " oz", digits: 1, trim: true) { $0.averageMilk(.oz) }, amount("Feeds", "", digits: 1) { $0.averageFeeds },
                amount("Diapers", "", digits: 1) { $0.averageDiapers }]
    }
}

extension StatsCompare {
    /// "12 ml" / "0.5 oz": the size of a change in the average bottle, nil when it would read as nothing in `unit` (a 1 ml change is "0 oz").
    static func bottleChange(_ diffMl: Double, unit: VolumeUnit) -> String? {
        switch unit {
        case .ml: return Int(diffMl.rounded()) != 0 ? unit.format(abs(diffMl)) : nil
        case .oz: let oz = VolumeUnit.fromMl(abs(diffMl)); return oz >= 0.1 ? unit.formatShown(oz) : nil
        }
    }
}

/// The comparison card: a row per average, its value and its change (an increase in the "better" mint).
struct StatsCompareCard: View {
    let rows: [StatsCompare.Row]
    var body: some View {
        StatsCard {
            ForEach(Array(rows.enumerated()), id: \.offset) { i, r in
                if i > 0 { Rectangle().fill(Theme.line).frame(height: 0.5) }
                HStack(spacing: 12) {
                    Text(r.label).font(Theme.ui(16)).foregroundStyle(Theme.text)
                    Spacer(minLength: 8)
                    Text(r.value).font(.system(size: 17, weight: .bold)).monospacedDigit().foregroundStyle(Theme.text)
                    Text(r.change ?? "").font(Theme.ui(15)).monospacedDigit().foregroundStyle(r.better ? StatsColors.better : Theme.textDim)
                        .frame(minWidth: 90, alignment: .trailing)
                }
                .padding(.horizontal, 18).padding(.vertical, 12)
                .accessibilityElement(children: .combine)
            }
        }
        .accessibilityIdentifier("stats.compare")
    }
}

/// The period's title and the line under it.
enum StatsTitles {
    static func title(range: StatsRange, offset: Int, sums: StatsMemo.Sums, calendar: Calendar) -> (title: String, subtitle: String) {
        let f = DateFormatter(); f.calendar = calendar; f.timeZone = calendar.timeZone; f.locale = Locale(identifier: "en_GB")
        switch sums {
        case .day(let day):
            f.dateFormat = "EEE d MMM"
            let date = f.string(from: day.start)
            if offset == 0 { return ("Today", "\(date) · so far") }
            if offset == 1 { return ("Yesterday", date) }
            f.dateFormat = "EEEE"
            return (f.string(from: day.start), date)
        case .period(let period):
            guard let first = period.days.first, let last = period.days.last else { return ("", "") }
            f.dateFormat = "d MMM"
            let a = f.string(from: first.start), b = f.string(from: last.start)
            let sameMonth = calendar.component(.month, from: first.start) == calendar.component(.month, from: last.start)
            let title = sameMonth ? "\(calendar.component(.day, from: first.start)) – \(b)" : "\(a) – \(b)"
            let n = range.days
            return (title, offset == 0 ? "last \(n) days" : "\(n) days")
        }
    }
}

// MARK: Pieces

/// A section heading in small caps with a note on its right.
struct StatsHeading: View {
    let title: String
    var note: String?
    var body: some View {
        HStack(alignment: .firstTextBaseline) {
            Text(title).textCase(.uppercase).font(Theme.ui(13, weight: .semibold)).foregroundStyle(Theme.textDim).accessibilityAddTraits(.isHeader)
            Spacer(minLength: 8)
            if let note { Text(note).font(Theme.ui(13)).foregroundStyle(Theme.textDim).multilineTextAlignment(.trailing) }
        }
        .padding(.horizontal, 6).padding(.top, 8)
    }
}

/// A glass card, as the Today feed's.
struct StatsCard<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        VStack(alignment: .leading, spacing: 0) { content }
            .background(.regularMaterial, in: RoundedRectangle(cornerRadius: 20, style: .continuous))
            .overlay(RoundedRectangle(cornerRadius: 20, style: .continuous).strokeBorder(Theme.line, lineWidth: 0.5))
            .clipShape(RoundedRectangle(cornerRadius: 20, style: .continuous))
    }
}

/// The big number ("13 h 58") with its words on the right.
struct StatsBigNumber: View {
    let value: String
    var unit: String?
    let line1: String
    var line2: String?
    var line2Color: Color = Theme.textDim
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        let layout = size.isAccessibilitySize ? AnyLayout(VStackLayout(alignment: .leading, spacing: 6)) : AnyLayout(HStackLayout(alignment: .center, spacing: 14))
        layout {
            (Text(Fmt.keepingTimesTogether(Fmt.keepingAmountsTogether(value))).font(.system(size: 46, weight: .bold)).monospacedDigit()
             + Text(unit ?? "").font(.system(size: 26, weight: .semibold)).foregroundStyle(Theme.textDim))
                .foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.6)
            VStack(alignment: .leading, spacing: 2) {
                Text(Fmt.keepingTimesTogether(Fmt.keepingAmountsTogether(line1))).font(Theme.ui(16)).foregroundStyle(Theme.text)
                    .accessibilityLabel(line1)
                if let line2 {
                    Text(Fmt.keepingTimesTogether(Fmt.keepingAmountsTogether(line2))).font(Theme.ui(15)).foregroundStyle(line2Color)
                        .accessibilityLabel(line2)
                }
            }
            Spacer(minLength: 0)
        }
        .padding(.horizontal, 18).padding(.top, 16).padding(.bottom, 10)
        .accessibilityElement(children: .combine)
    }
}

/// A tile: a label (with an optional colour key), a number and a line.
struct StatsTile: View {
    let label: String
    var key: Color?
    let value: String
    var detail: String?
    var body: some View {
        VStack(alignment: .leading, spacing: 3) {
            HStack(spacing: 6) {
                if let key { RoundedRectangle(cornerRadius: 2).fill(key).frame(width: 10, height: 10) }
                Text(label).font(Theme.ui(15)).foregroundStyle(Theme.text)
            }
            Text(Fmt.keepingTimesTogether(Fmt.keepingAmountsTogether(value))).font(.system(size: 26, weight: .bold)).monospacedDigit().foregroundStyle(Theme.text).lineLimit(1).minimumScaleFactor(0.7)
            if let detail {
                Text(Fmt.keepingTimesTogether(Fmt.keepingAmountsTogether(detail))).font(Theme.ui(14)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
                    .accessibilityLabel(detail)
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .padding(.horizontal, 18).padding(.vertical, 12)
        .accessibilityElement(children: .combine)
    }
}

/// Tiles two by two, with hairlines between them.
struct StatsTiles: View {
    let tiles: [StatsTile]
    @Environment(\.dynamicTypeSize) private var size
    var body: some View {
        if size.isAccessibilitySize {
            VStack(spacing: 0) {
                ForEach(tiles.indices, id: \.self) { i in
                    Rectangle().fill(Theme.line).frame(height: 0.5)
                    tiles[i]
                }
            }
        } else {
            pairs
        }
    }
    private var pairs: some View {
        VStack(spacing: 0) {
            ForEach(Array(stride(from: 0, to: tiles.count, by: 2)), id: \.self) { i in
                Rectangle().fill(Theme.line).frame(height: 0.5)
                HStack(spacing: 0) {
                    tiles[i]
                    Rectangle().fill(Theme.line).frame(width: 0.5)
                    if i + 1 < tiles.count { tiles[i + 1] } else { Color.clear.frame(maxWidth: .infinity) }
                }
                .fixedSize(horizontal: false, vertical: true)
            }
        }
    }
}

/// A legend entry.
struct StatsKey: View {
    let color: Color
    let label: String
    var dashed = false
    var body: some View {
        HStack(spacing: 6) {
            RoundedRectangle(cornerRadius: 3)
                .fill(dashed ? .clear : color)
                .overlay(RoundedRectangle(cornerRadius: 3).strokeBorder(color, style: StrokeStyle(lineWidth: 1.2, dash: dashed ? [2, 2] : [])))
                .frame(width: 12, height: 12)
            Text(label).font(Theme.ui(14)).foregroundStyle(Theme.text)
        }
    }
}

/// A chart's legend: on one line when it fits, else one entry a line.
struct StatsLegend<Content: View>: View {
    @ViewBuilder var content: Content
    var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 14) { content }
            VStack(alignment: .leading, spacing: 6) { content }
        }
    }
}

/// The legend while a bar is touched: its date and total, then its parts in their colours.
struct StatsSelectionLegendView: View {
    let legend: StatsSelectionLegend
    let id: String
    var body: some View {
        VStack(alignment: .leading, spacing: 6) {
            Text(legend.title).font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text)
            if !legend.keys.isEmpty {
                // wrapped like a line of text, so four keys take two short rows, not four
                StatsFlow(spacing: 14, lineSpacing: 6) {
                    ForEach(legend.keys, id: \.label) { k in StatsKey(color: StatsColors.of(k.part), label: k.label, dashed: k.part == .planned || k.part == .target) }
                }
            }
        }
        .frame(maxWidth: .infinity, alignment: .leading)
        .accessibilityElement(children: .ignore)
        .accessibilityLabel(legend.spoken)
        .accessibilityIdentifier(id)
    }
}

/// Its subviews left to right, wrapping to a new line when the next one doesn't fit.
struct StatsFlow: Layout {
    /// Tolerance for floating-point summation differences (e.g. 3x Retina fractional widths).
    static let epsilon: CGFloat = 0.001

    var spacing: CGFloat = 14
    var lineSpacing: CGFloat = 6

    /// Splits item widths into wrapped row index lists for a given `maxWidth` and horizontal `spacing`.
    static func layoutRows(widths: [CGFloat], maxWidth: CGFloat, spacing: CGFloat) -> [[Int]] {
        var rows: [[Int]] = [], x: CGFloat = 0
        for i in widths.indices {
            let w = widths[i]
            if rows.isEmpty || (x > 0 && x + spacing + w > maxWidth + epsilon) { rows.append([i]); x = w }
            else { rows[rows.count - 1].append(i); x += spacing + w }
        }
        return rows
    }

    private static func rowWidth(_ row: [Int], sizes: [CGSize], spacing: CGFloat) -> CGFloat {
        var x: CGFloat = 0
        for (offset, i) in row.enumerated() {
            let w = sizes[i].width
            x = offset == 0 ? w : x + spacing + w
        }
        return x
    }

    private func itemLayout(_ subview: Subviews.Element, maxWidth: CGFloat) -> CGSize {
        let ideal = subview.sizeThatFits(.unspecified)
        guard maxWidth.isFinite, maxWidth > 0, ideal.width > maxWidth + Self.epsilon else { return ideal }
        let wrapped = subview.sizeThatFits(ProposedViewSize(width: maxWidth, height: nil))
        return CGSize(width: min(wrapped.width, maxWidth), height: wrapped.height)
    }

    func sizeThatFits(proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) -> CGSize {
        let maxWidth = proposal.width ?? .infinity
        let sizes = subviews.map { itemLayout($0, maxWidth: maxWidth) }
        let rows = Self.layoutRows(widths: sizes.map(\.width), maxWidth: maxWidth, spacing: spacing)
        let totalHeight = height(rows, sizes)
        if let proposed = proposal.width, proposed.isFinite, proposed > 0 {
            return CGSize(width: proposed, height: totalHeight)
        }
        let width = rows.map { Self.rowWidth($0, sizes: sizes, spacing: spacing) }.max() ?? 0
        return CGSize(width: width, height: totalHeight)
    }

    func placeSubviews(in bounds: CGRect, proposal: ProposedViewSize, subviews: Subviews, cache: inout ()) {
        let sizes = subviews.map { itemLayout($0, maxWidth: bounds.width) }
        var y = bounds.minY
        for r in Self.layoutRows(widths: sizes.map(\.width), maxWidth: bounds.width, spacing: spacing) {
            var x = bounds.minX
            let h = r.map { sizes[$0].height }.max() ?? 0
            for i in r {
                let size = sizes[i]
                let placedWidth = min(size.width, max(0, bounds.maxX - x))
                subviews[i].place(
                    at: CGPoint(x: x, y: y + (h - size.height) / 2),
                    proposal: ProposedViewSize(width: placedWidth, height: size.height)
                )
                x += size.width + spacing
            }
            y += h + lineSpacing
        }
    }

    private func height(_ rows: [[Int]], _ sizes: [CGSize]) -> CGFloat {
        var total: CGFloat = lineSpacing * CGFloat(max(0, rows.count - 1))
        for r in rows { total += r.map { sizes[$0].height }.max() ?? 0 }
        return total
    }
}

/// A one-line note under a card's tiles.
struct StatsNote: View {
    let text: String
    var body: some View {
        VStack(spacing: 0) {
            Rectangle().fill(Theme.line).frame(height: 0.5)
            HStack(alignment: .firstTextBaseline, spacing: 8) {
                Circle().fill(StatsColors.band).frame(width: 6, height: 6).alignmentGuide(.firstTextBaseline) { $0[.bottom] + 3 }
                Text(text).font(Theme.ui(15)).foregroundStyle(Theme.text).fixedSize(horizontal: false, vertical: true)
            }
            .frame(maxWidth: .infinity, alignment: .leading)
            .padding(.horizontal, 18).padding(.vertical, 12)
            .accessibilityElement(children: .combine).accessibilityIdentifier("stats.note")
        }
    }
}

/// A neon tube: a 55% fill with a short glow, for charts of a week; flat and quiet for a month.
private extension ChartContent {
    func tube(_ c: Color, glow: Bool) -> some ChartContent {
        foregroundStyle(c.opacity(glow ? 0.55 : 0.8)).shadow(color: glow ? c.opacity(0.6) : .clear, radius: glow ? 4 : 0)
    }
}

// MARK: Day

struct StatsDayContent: View {
    let store: AppStore
    let day: StatsDay
    let offset: Int
    let boundary: DayBoundary

    /// Sleep and Feeding side by side (2) on a wide page, else stacked (1).
    var columns = 1
    var body: some View {
        let band = StatsBaby.band(store)
        let now = store.now
        let planned = offset == 0 ? StatsBaby.plannedNaps(store) : []
        let plannedTime = planned.map { $0.end.timeIntervalSince($0.at) }.reduce(0, +)
        let sleep = VStack(alignment: .leading, spacing: 10) {
            StatsHeading(title: "Sleep", note: band.map { "target \($0.label)" + (StatsBaby.age(store).map { " · \($0)" } ?? "") })
            StatsCard {
                StatsBigNumber(value: StatsText.hm(day.total), line1: offset == 0 ? "so far" : "asleep",
                               line2: plannedTime > 0 ? "~\(StatsText.hm(day.total + plannedTime)) with the \(StatsBaby.clock(planned.last!.at, store, short: true)) nap" : nil,
                               line2Color: StatsColors.nightLine)
                    .accessibilityIdentifier("stats.sleep.total")
                StatsDayMeter(day: day, planned: plannedTime, band: band).padding(.horizontal, 18).padding(.bottom, 14)
                StatsTiles(tiles: [
                    StatsTile(label: "Night", key: StatsColors.night, value: StatsText.hm(day.night),
                              detail: day.nightSpan.map { "\(StatsBaby.clock($0.start, store)) – \(StatsBaby.clock($0.end, store))" }),
                    StatsTile(label: "Naps", key: StatsColors.naps, value: StatsText.hm(day.naps),
                              detail: ["\(day.napCount) \(day.napCount == 1 ? "nap" : "naps")",
                                       planned.isEmpty ? nil : "\(planned.count) more planned"].compactMap { $0 }.joined(separator: " · ")),
                    StatsTile(label: "Longest stretch", value: day.longest > 0 ? StatsText.hm(day.longest) : "–",
                              detail: day.longestSpan.map { "\(StatsBaby.clock($0.start, store)) – \(StatsBaby.clock($0.end, store))" }),
                    offset == 0
                        ? StatsTile(label: "Asleep", value: StatsBaby.percent(StatsEngine.asleepShare(last24hTo: now, events: store.events, calendar: store.calendar)),
                                    detail: "of the last 24 h")
                        : StatsTile(label: "Asleep", value: StatsBaby.percent(day.total / day.duration), detail: "of the day"),
                ])
            }
        }
        let feeding = VStack(alignment: .leading, spacing: 10) {
            StatsHeading(title: "Feeding", note: offset == 0 ? (boundary == .midnight ? "since midnight" : "since the morning wake-up") : nil)
            StatsCard {
                StatsBigNumber(value: store.volumeUnit.numberShown(day.milk(store.volumeUnit)), unit: store.volumeUnit.symbol, line1: "milk", line2: "\(day.feeds) \(day.feeds == 1 ? "feed" : "feeds")")
                    .accessibilityIdentifier("stats.milk.total")
                StatsMilkBar(day: day, unit: store.volumeUnit).padding(.horizontal, 18).padding(.bottom, 14)
                StatsTiles(tiles: [
                    StatsTile(label: "Bottles", value: "\(day.bottles)",
                              detail: day.bottles > 0 ? "avg \(store.volumeUnit.format(day.bottleTakenMl / Double(day.bottles)))" : nil),
                    StatsTile(label: "Breastfeeding", value: StatsText.hm(day.breastMinutes * 60).replacingOccurrences(of: "0 min", with: "0 min"),
                              detail: StatsText.sides(left: day.leftMinutes, right: day.rightMinutes, both: day.bothMinutes)),
                    offset == 0
                        ? StatsTile(label: "Feeds", value: "\(day.feeds)", detail: "\(day.bottles) bottles · \(day.breastFeeds) breast")
                        : StatsTile(label: "Taken", value: store.volumeUnit.formatShown(day.bottleTaken(store.volumeUnit)),
                                    detail: day.bottles > 0 ? "of \(store.volumeUnit.formatShown(day.bottleOffered(store.volumeUnit))) offered" : nil),
                    offset == 0
                        ? StatsTile(label: "Last feed", value: day.lastFeed.map { StatsText.hm(now.timeIntervalSince($0)) } ?? "–",
                                    detail: day.lastFeed.map { "ago · \(StatsBaby.clock($0, store))" })
                        : StatsTile(label: "Feeds", value: "\(day.feeds)", detail: "\(day.bottles) bottles · \(day.breastFeeds) breast"),
                ])
            }
        }
        let diapers = VStack(alignment: .leading, spacing: 10) {
            StatsHeading(title: "Diapers", note: offset == 0 ? (boundary == .midnight ? "since midnight" : "since the morning wake-up") : nil)
            StatsCard {
                StatsBigNumber(value: "\(day.diapers)", line1: day.diapers == 1 ? "diaper" : "diapers", line2: "\(day.wet) wet · \(day.dirty) dirty")
                    .accessibilityIdentifier("stats.diapers.total")
                StatsDiaperBar(day: day).padding(.horizontal, 18).padding(.bottom, 14)
                StatsTiles(tiles: [
                    StatsTile(label: "Wet", key: StatsColors.diaperWet, value: "\(day.wet)", detail: day.bothDiapers > 0 ? "with \(day.bothDiapers) both" : nil),
                    StatsTile(label: "Dirty", key: StatsColors.diaperDirty, value: "\(day.dirty)", detail: day.bothDiapers > 0 ? "with \(day.bothDiapers) both" : nil),
                ] + (offset == 0 ? [
                    StatsTile(label: "Both", key: StatsColors.diaperBoth, value: "\(day.bothDiapers)", detail: "wet and dirty"),
                    StatsTile(label: "Last diaper", value: day.lastDiaper.map { StatsText.hm(now.timeIntervalSince($0)) } ?? "–",
                              detail: day.lastDiaper.map { "ago · \(StatsBaby.clock($0, store))" }),
                ] : []))
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            if columns == 2 {
                // Sleep and Feeding side by side at the top; Diapers under Sleep
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 10) { sleep; diapers }.frame(maxWidth: .infinity)
                    feeding.frame(maxWidth: .infinity)
                }
            } else {
                sleep
                feeding
                diapers
            }
        }
    }
}

/// The day's diapers in one bar, by kind (wet, both, dirty, and any logged without a kind), with a legend of the counts.
struct StatsDiaperBar: View {
    let day: StatsDay
    static func parts(_ d: StatsDay) -> [(String, Int, Color)] {
        [("Wet", d.wetOnly, StatsColors.diaperWet), ("Both", d.bothDiapers, StatsColors.diaperBoth), ("Dirty", d.dirtyOnly, StatsColors.diaperDirty),
         ("Not specified", d.otherDiapers, StatsColors.unspecified)].filter { $0.1 > 0 }
    }
    var body: some View {
        let parts = Self.parts(day)
        VStack(alignment: .leading, spacing: 8) {
            if parts.isEmpty {
                Capsule().fill(Theme.line).frame(height: 14)
            } else {
                Chart {
                    ForEach(parts, id: \.0) { p in
                        BarMark(x: .value("Diapers", p.1), y: .value("Row", "diapers"), height: 14).foregroundStyle(p.2.opacity(0.85))
                    }
                }
                .chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 16)
                .clipShape(Capsule())
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Diapers, " + parts.map { "\($0.1) \($0.0.lowercased())" }.joined(separator: ", "))
                .accessibilityIdentifier("stats.diaperBar.chart")
            }
            StatsLegend {
                ForEach(parts, id: \.0) { p in StatsKey(color: p.2, label: "\(p.0) \(p.1)") }
            }
        }
        .accessibilityElement(children: .contain).accessibilityIdentifier("stats.diaperBar")
    }
}

/// The day's sleep on a 0–18 h meter: night, naps, the planned rest (dashed) and the target band (dashed edges).
struct StatsDayMeter: View {
    let day: StatsDay
    let planned: TimeInterval
    let band: TargetBand?
    static let scale: Double = 18
    /// A tap shows the total and the parts in the legend; another tap hides them.
    @State private var selected = false
    var body: some View {
        let h = { (t: TimeInterval) in min(t / 3600, Self.scale) / Self.scale }
        VStack(alignment: .leading, spacing: 8) {
          VStack(alignment: .leading, spacing: 8) {
            GeometryReader { g in
                let w = g.size.width
                ZStack(alignment: .leading) {
                    Capsule().fill(Color.white.opacity(0.06)).frame(height: 22)
                    if let band {
                        RoundedRectangle(cornerRadius: 6).fill(StatsColors.band.opacity(0.13))
                            .overlay(RoundedRectangle(cornerRadius: 6).strokeBorder(StatsColors.band.opacity(0.7), style: StrokeStyle(lineWidth: 1, dash: [4, 3])))
                            .frame(width: w * (h(band.high * 3600) - h(band.low * 3600)), height: 34).offset(x: w * h(band.low * 3600))
                    }
                    if planned > 0 {
                        Capsule().strokeBorder(StatsColors.naps.opacity(0.8), style: StrokeStyle(lineWidth: 1.5, dash: [3, 3]))
                            .frame(width: max(22, w * (h(day.total + planned) - h(day.total)) + 11), height: 22).offset(x: w * h(day.total) - 11)
                    }
                    if day.naps > 0 {
                        Capsule().fill(StatsColors.naps.opacity(0.55)).overlay(Capsule().strokeBorder(StatsColors.napsLine, lineWidth: 1.5))
                            .shadow(color: StatsColors.naps.opacity(0.5), radius: 4)
                            .frame(width: max(22, w * (h(day.total) - h(day.night)) + 11), height: 22).offset(x: max(0, w * h(day.night) - 11))
                    }
                    if day.night > 0 {
                        Capsule().fill(StatsColors.night.opacity(0.85)).overlay(Capsule().strokeBorder(StatsColors.nightLine, lineWidth: 1.5))
                            .shadow(color: StatsColors.night.opacity(0.6), radius: 4)
                            .frame(width: max(22, w * h(day.night)), height: 22)
                    }
                }
                .frame(height: 34)
            }
            .frame(height: 34)
            HStack {
                ForEach([0, 6, 12, 18], id: \.self) { v in
                    Text("\(v)h").font(Theme.ui(13)).foregroundStyle(Theme.textDim)
                    if v != 18 { Spacer() }
                }
            }
            .dynamicTypeSize(...Theme.ringTypeLimit)
          }
          .contentShape(Rectangle())
          .onTapGesture { selected.toggle() }
          .accessibilityElement(children: .ignore)
          .accessibilityLabel("Sleep \(StatsText.hm(day.total)): night \(StatsText.hm(day.night)), naps \(StatsText.hm(day.naps))"
                              + (planned > 0 ? ", \(StatsText.hm(planned)) more planned" : "") + (band.map { ", target \($0.label)" } ?? ""))
          .accessibilityAddTraits(.isButton)
          .accessibilityValue(selected ? "selected" : "")
          .accessibilityIdentifier("stats.dayMeter")
            if selected {
                StatsSelectionLegendView(legend: .dayMeter(day, planned: planned, band: band), id: "stats.dayMeter.selection")
            } else {
                StatsLegend {
                    StatsKey(color: StatsColors.night, label: "Night")
                    StatsKey(color: StatsColors.naps, label: "Naps")
                    if planned > 0 { StatsKey(color: StatsColors.naps, label: "Planned", dashed: true) }
                    if band != nil { StatsKey(color: StatsColors.band, label: "Target", dashed: true) }
                }
            }
        }
    }
}

/// The day's milk: formula, breast milk and bottles with no type, in one bar.
struct StatsMilkBar: View {
    let day: StatsDay
    var unit: VolumeUnit = .ml
    /// A tap shows the day's total beside the parts; another tap hides it.
    @State private var selected = false
    var body: some View {
        let parts: [(String, Double, Color)] = [("Formula", day.formula(unit), StatsColors.formula), ("Breast milk", day.breastMilk(unit), StatsColors.breastMilk),
                                                ("Not specified", day.unspecified(unit), StatsColors.unspecified)].filter { $0.1 > 0 }
        VStack(alignment: .leading, spacing: 8) {
            if parts.isEmpty {
                Capsule().fill(Theme.line).frame(height: 14)
            } else {
                Chart {
                    ForEach(parts, id: \.0) { p in
                        BarMark(x: .value("ml", p.1), y: .value("Row", "milk"), height: 14).foregroundStyle(p.2.opacity(0.8))
                    }
                }
                .chartXAxis(.hidden).chartYAxis(.hidden).frame(height: 16)
                .clipShape(Capsule())
                // a 44 pt tap target around the 16 pt bar, without moving the rows around it
                .frame(minHeight: 44).contentShape(Rectangle())
                .onTapGesture { selected.toggle() }
                .accessibilityElement(children: .ignore)
                .accessibilityLabel("Milk, " + StatsSelectionLegend.dayMilk(day, unit: unit).spoken)
                .accessibilityAddTraits(.isButton)
                .accessibilityIdentifier("stats.milkBar")
                .padding(.vertical, -14)
            }
            if selected {
                StatsSelectionLegendView(legend: .dayMilk(day, unit: unit), id: "stats.milkBar.selection")
            } else {
                StatsLegend {
                    ForEach(parts, id: \.0) { p in StatsKey(color: p.2, label: "\(p.0) \(unit.formatShown(p.1))") }
                }
            }
        }
    }
}

// MARK: Week and Month

struct StatsPeriodContent: View {
    let store: AppStore
    let period: StatsPeriod
    let offset: Int

    /// Sleep and Feeding side by side (2) on a wide page, else stacked (1).
    var columns = 1
    var body: some View {
        let band = StatsBaby.band(store)
        let month = period.range == .month
        let logged = period.loggedSleepDays
        let sleep = VStack(alignment: .leading, spacing: 10) {
            StatsHeading(title: "Sleep", note: period.fillingIn ? "\(logged) of \(period.days.count) days logged"
                         : band.map { "\(period.inTarget($0)) of \(logged) days in target" })
            StatsCard {
                StatsBigNumber(value: period.averageTotal.map { StatsText.hm($0) } ?? "–", line1: "average a day",
                               line2: period.fillingIn ? "shows after \(StatsPeriod.minimumDays) full days" : sleepLine2(band: band),
                               line2Color: nightChange != nil ? StatsColors.better : Theme.textDim)
                    .accessibilityIdentifier("stats.sleep.average")
                StatsSleepChart(period: period, band: band, store: store).padding(.horizontal, 14).padding(.bottom, 12)
                if period.fillingIn {
                    let days = period.days.filter(\.sleepLogged).suffix(4)
                    if !days.isEmpty {
                        StatsTiles(tiles: days.map { d in
                            StatsTile(label: StatsBaby.dayName(d.start, store), value: StatsText.hm(d.total),
                                      detail: "\(d.napCount) naps · longest \(StatsText.hm(d.longest))")
                        })
                    }
                } else {
                    StatsTiles(tiles: [
                        StatsTile(label: "Night", key: StatsColors.night, value: period.averageNight.map { StatsText.hm($0) } ?? "–", detail: "average"),
                        StatsTile(label: "Naps", key: StatsColors.naps, value: period.averageNaps.map { StatsText.hm($0) } ?? "–",
                                  detail: period.averageNapCount.map { String(format: "%.1f naps a day", $0) }),
                        StatsTile(label: "Longest stretch", value: period.longest.map { StatsText.hm($0.longest) } ?? "–",
                                  detail: period.longest.map { StatsBaby.dayName($0.start, store) }),
                        StatsTile(label: "Asleep", value: period.asleepShare.map { StatsBaby.percent($0) } ?? "–", detail: "of each day"),
                    ])
                    if let band, let note = StatsNotes.underTarget(period.underTarget(band), store: store) { StatsNote(text: note) }
                }
            }
        }
        let feeding = VStack(alignment: .leading, spacing: 10) {
            StatsHeading(title: "Feeding", note: period.averageMilk(store.volumeUnit).map { "avg \(store.volumeUnit.formatShown($0)) a day" }
                         ?? "\(period.loggedFeedDays) of \(period.days.count) days logged")
            StatsCard {
                StatsMilkChart(period: period, store: store).padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 12)
                let sides = period.sides
                StatsTiles(tiles: [
                    StatsTile(label: "Feeds", value: period.averageFeeds.map { String(format: "%.1f", $0) } ?? "–", detail: "a day"),
                    StatsTile(label: "Average bottle", value: period.averageBottle.map { store.volumeUnit.format($0.taken) } ?? "–",
                              detail: bottleDetail),
                    StatsTile(label: "Breastfeeding", value: period.averageBreastMinutes.map { StatsText.hm($0 * 60) } ?? "–",
                              detail: ["a day", StatsText.sideShare(left: sides.left, right: sides.right, both: sides.both)].compactMap { $0 }.joined(separator: " · ")),
                    StatsTile(label: "Bottles", value: period.averageBottles.map { String(format: "%.1f", $0) } ?? "–", detail: "a day"),
                ])
            }
            if columns == 2, let rows = Optional(StatsCompare.rows(period, unit: store.volumeUnit)), rows.contains(where: { $0.change != nil }) {
                StatsHeading(title: period.range == .week ? "Compared with the week before" : "Compared with the 30 days before")
                StatsCompareCard(rows: rows)
            }
        }
        let diapers = VStack(alignment: .leading, spacing: 10) {
            StatsHeading(title: "Diapers", note: period.averageDiapers.map { String(format: "avg %.1f a day", $0) }
                         ?? "\(period.loggedDiaperDays) of \(period.days.count) days logged")
            StatsCard {
                StatsDiaperChart(period: period, store: store).padding(.horizontal, 14).padding(.top, 14).padding(.bottom, 12)
                StatsTiles(tiles: [
                    StatsTile(label: "Diapers", key: StatsColors.diaperBoth, value: period.averageDiapers.map { String(format: "%.1f", $0) } ?? "–", detail: "a day"),
                    StatsTile(label: "Wet", key: StatsColors.diaperWet, value: period.averageWet.map { String(format: "%.1f", $0) } ?? "–", detail: "a day"),
                    StatsTile(label: "Dirty", key: StatsColors.diaperDirty, value: period.averageDirty.map { String(format: "%.1f", $0) } ?? "–", detail: "a day"),
                    StatsTile(label: "Total", value: "\(period.totalDiapers)", detail: "\(period.totalWet) wet · \(period.totalDirty) dirty"),
                ])
            }
        }
        VStack(alignment: .leading, spacing: 10) {
            if period.fillingIn { StatsFillingIn(name: store.baby?.name) }
            if columns == 2 {
                // Sleep and Feeding side by side at the top; Diapers under Sleep, the comparison under Feeding
                HStack(alignment: .top, spacing: 20) {
                    VStack(alignment: .leading, spacing: 10) { sleep; diapers }.frame(maxWidth: .infinity)
                    feeding.frame(maxWidth: .infinity)
                }
            } else {
                sleep
                feeding
                diapers
            }
        }
    }

    /// "night +26 min vs previous 30 days" (Month), when both periods have averages.
    private var nightChange: TimeInterval? {
        guard period.range == .month, let now = period.averageNight, let before = period.previousPeriod.averageNight else { return nil }
        let d = now - before
        return abs(d) >= 60 ? d : nil
    }
    private func sleepLine2(band: TargetBand?) -> String? {
        if let d = nightChange { return "\(d > 0 ? "▲" : "▼") night \(d > 0 ? "+" : "−")\(StatsText.hm(abs(d))) vs previous 30 days" }
        guard let band else { return nil }
        return "target \(band.label)"
    }
    private var bottleDetail: String? {
        guard let b = period.averageBottle else { return nil }
        if period.range == .month, let before = period.previousPeriod.averageBottle {
            let unit = store.volumeUnit
            let diff = b.taken - before.taken
            if let change = StatsCompare.bottleChange(diff, unit: unit) { return "\(diff > 0 ? "▲" : "▼") \(change) vs previous 30 days" }
        }
        return "taken, of \(store.volumeUnit.format(b.offered)) offered"
    }
}

/// "Ava's stats are filling in."
struct StatsFillingIn: View {
    let name: String?
    var body: some View {
        HStack(alignment: .top, spacing: 14) {
            Image(systemName: "sparkle").font(.system(size: 18, weight: .semibold)).foregroundStyle(Theme.sun)
                .frame(width: 40, height: 40).background(Circle().fill(Theme.sun.opacity(0.18)))
            VStack(alignment: .leading, spacing: 4) {
                Text("\(name.map { "\($0)'s" } ?? "Your baby's") stats are filling in").font(Theme.ui(18, weight: .bold)).foregroundStyle(Theme.text)
                Text("Averages and trends show after \(StatsPeriod.minimumDays) full days. Keep logging sleeps, feeds and diapers; nothing else to set up.")
                    .font(Theme.ui(15)).foregroundStyle(Theme.textDim).fixedSize(horizontal: false, vertical: true)
            }
        }
        .padding(18)
        .frame(maxWidth: .infinity, alignment: .leading)
        .background(RoundedRectangle(cornerRadius: 24, style: .continuous).fill(Theme.statusCard))
        .accessibilityElement(children: .combine).accessibilityIdentifier("stats.fillingIn")
    }
}

/// Night and naps stacked a day, the target band, and for a Month the 7-day average.
struct StatsSleepChart: View {
    let period: StatsPeriod
    let band: TargetBand?
    let store: AppStore
    /// The touched day (its start): its bar stays bright and the legend shows its total and parts.
    @State private var selected: Date?
    var body: some View {
        let week = period.range == .week
        let h = { (t: TimeInterval) in t / 3600 }
        VStack(alignment: .leading, spacing: 10) {
            Chart {
                if let band {
                    RectangleMark(yStart: .value("Low", band.low), yEnd: .value("High", band.high)).foregroundStyle(StatsColors.band.opacity(0.13))
                    RuleMark(y: .value("Low", band.low)).foregroundStyle(StatsColors.band.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                    RuleMark(y: .value("High", band.high)).foregroundStyle(StatsColors.band.opacity(0.7)).lineStyle(StrokeStyle(lineWidth: 1, dash: [4, 3]))
                        .annotation(position: .top, alignment: .leading) { Text(band.label).font(Theme.ui(12, weight: .semibold)).foregroundStyle(Theme.text) }
                }
                if let d = period.days.first(where: { $0.start == selected }) {
                    RuleMark(x: .value("Day", StatsBaby.axisLabel(d, period: period, store: store)))
                        .foregroundStyle(Color.white.opacity(0.14)).lineStyle(StrokeStyle(lineWidth: week ? 30 : 8)).accessibilityHidden(true)
                }
                ForEach(period.days) { d in
                    let label = StatsBaby.axisLabel(d, period: period, store: store)
                    let dim = selected != nil && selected != d.start
                    if d.sleepLogged {
                        BarMark(x: .value("Day", label), yStart: .value("From", 0), yEnd: .value("Night", h(d.night)), width: .ratio(week ? 0.62 : 0.55))
                            .tube(StatsColors.night, glow: week).cornerRadius(week ? 7 : 2).opacity(dim ? StatsColors.dimmed : 1)
                            .accessibilityLabel(StatsBaby.longDay(d.start, store))
                            .accessibilityValue(StatsBaby.daySummary(d, band: band))
                        BarMark(x: .value("Day", label), yStart: .value("From", h(d.night)), yEnd: .value("Naps", h(d.total)), width: .ratio(week ? 0.62 : 0.55))
                            .tube(StatsColors.naps, glow: week).cornerRadius(week ? 7 : 2).opacity(dim ? StatsColors.dimmed : 1)
                            .accessibilityHidden(true)
                    } else {
                        BarMark(x: .value("Day", label), yStart: .value("From", 0), yEnd: .value("Empty", 0.25), width: .ratio(0.55))
                            .foregroundStyle(Theme.line).opacity(dim ? StatsColors.dimmed : 1).accessibilityLabel(StatsBaby.longDay(d.start, store)).accessibilityValue("nothing logged")
                    }
                }
                if !week {
                    ForEach(period.rollingTotal(), id: \.day.start) { p in
                        LineMark(x: .value("Day", StatsBaby.axisLabel(p.day, period: period, store: store)), y: .value("7-day average", h(p.average)))
                            .foregroundStyle(.white.opacity(0.85)).lineStyle(StrokeStyle(lineWidth: 2)).interpolationMethod(.catmullRom)
                            .accessibilityHidden(true)
                    }
                }
            }
            .chartYScale(domain: 0...18)
            .chartYAxis { AxisMarks(position: .trailing, values: [6, 12, 18]) { v in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel { Text("\(v.as(Int.self) ?? 0)h").foregroundStyle(Theme.textDim) }
            } }
            .chartXAxis { AxisMarks(values: StatsBaby.axisValues(period, store: store)) { v in AxisValueLabel(collisionResolution: .disabled) { Text(v.as(String.self).map(StatsBaby.visibleAxis) ?? "").foregroundStyle(Theme.textDim) } } }
            // the days in order, so the touched day's band (drawn first, behind the bars) doesn't move its day to the front
            .chartXScale(domain: period.days.map { StatsBaby.axisLabel($0, period: period, store: store) })
            .chartOverlay { proxy in StatsBarTaps(proxy: proxy, period: period, store: store, selected: $selected) }
            .frame(height: 220).dynamicTypeSize(...Theme.ringTypeLimit)
            .accessibilityIdentifier("stats.sleepChart")
            if let d = period.days.first(where: { $0.start == selected }) {
                StatsSelectionLegendView(legend: .sleepDay(d, date: StatsBaby.dayName(d.start, store)), id: "stats.sleepChart.selection")
            } else {
                StatsLegend {
                    StatsKey(color: StatsColors.night, label: "Night")
                    StatsKey(color: StatsColors.naps, label: "Naps")
                    if week { if band != nil { StatsKey(color: StatsColors.band, label: "Target band", dashed: true) } }
                    else { StatsKey(color: .white, label: "7-day average") }
                }
            }
        }
    }
}

/// Milk a day: formula, breast milk and bottles with no type, and the average line.
struct StatsMilkChart: View {
    let period: StatsPeriod
    let store: AppStore
    /// The touched day (its start): its bar stays bright and the legend shows its total and parts.
    @State private var selected: Date?
    private var unit: VolumeUnit { store.volumeUnit }
    var body: some View {
        let week = period.range == .week
        VStack(alignment: .leading, spacing: 10) {
            Chart {
                if let d = period.days.first(where: { $0.start == selected }) {
                    RuleMark(x: .value("Day", StatsBaby.axisLabel(d, period: period, store: store)))
                        .foregroundStyle(Color.white.opacity(0.14)).lineStyle(StrokeStyle(lineWidth: week ? 30 : 8)).accessibilityHidden(true)
                }
                ForEach(period.days) { d in
                    let label = StatsBaby.axisLabel(d, period: period, store: store)
                    let dim = selected != nil && selected != d.start
                    let parts: [(String, Double, Color)] = [("Formula", d.formula(unit), StatsColors.formula), ("Breast milk", d.breastMilk(unit), StatsColors.breastMilk),
                                                            ("Not specified", d.unspecified(unit), StatsColors.unspecified)]
                    if d.feedLogged {
                        ForEach(parts, id: \.0) { p in
                            BarMark(x: .value("Day", label), y: .value(unit.symbol, p.1), width: .ratio(week ? 0.62 : 0.55))
                                .tube(p.2, glow: week).cornerRadius(week ? 7 : 2).opacity(dim ? StatsColors.dimmed : 1)
                                .accessibilityLabel(StatsBaby.longDay(d.start, store))
                                .accessibilityValue("\(p.0) \(unit.formatShown(p.1))")
                        }
                    } else {
                        BarMark(x: .value("Day", label), y: .value(unit.symbol, unit == .ml ? 12 : 0.4), width: .ratio(0.55)).foregroundStyle(Theme.line).opacity(dim ? StatsColors.dimmed : 1)
                            .accessibilityLabel(StatsBaby.longDay(d.start, store)).accessibilityValue("nothing logged")
                    }
                }
                if let avg = period.averageMilk(unit) {
                    RuleMark(y: .value("Average", avg)).foregroundStyle(.white.opacity(0.8)).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .annotation(position: .top, alignment: .trailing) { Text("avg \(unit.numberShown(avg))").font(Theme.ui(13, weight: .semibold)).foregroundStyle(Theme.text) }
                }
            }
            .chartYScale(domain: 0...max(unit == .ml ? 800 : 27, (period.days.map { $0.milk(unit) }.max() ?? 0) * 1.1))
            .chartYAxis { AxisMarks(position: .trailing, values: .automatic(desiredCount: 3)) { v in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel { Text(v.as(Double.self).map(VolumeUnit.trimmed) ?? "0").foregroundStyle(Theme.textDim) }
            } }
            .chartXAxis { AxisMarks(values: StatsBaby.axisValues(period, store: store)) { v in AxisValueLabel(collisionResolution: .disabled) { Text(v.as(String.self).map(StatsBaby.visibleAxis) ?? "").foregroundStyle(Theme.textDim) } } }
            // the days in order, so the touched day's band (drawn first, behind the bars) doesn't move its day to the front
            .chartXScale(domain: period.days.map { StatsBaby.axisLabel($0, period: period, store: store) })
            .chartOverlay { proxy in StatsBarTaps(proxy: proxy, period: period, store: store, selected: $selected) }
            .frame(height: 160).dynamicTypeSize(...Theme.ringTypeLimit)
            .accessibilityIdentifier("stats.milkChart")
            if let d = period.days.first(where: { $0.start == selected }) {
                StatsSelectionLegendView(legend: .milkDay(d, date: StatsBaby.dayName(d.start, store), unit: unit), id: "stats.milkChart.selection")
            } else {
                StatsLegend {
                    StatsKey(color: StatsColors.formula, label: "Formula")
                    StatsKey(color: StatsColors.breastMilk, label: "Breast milk")
                    if period.days.contains(where: { $0.unspecifiedMl > 0 }) { StatsKey(color: StatsColors.unspecified, label: "Not specified") }
                }
            }
        }
    }
}

/// The diapers a day, stacked by kind (wet, both, dirty, not specified), with the average dashed. A tap on a day shows its counts.
struct StatsDiaperChart: View {
    let period: StatsPeriod
    let store: AppStore
    @State private var selected: Date?
    /// Whole-number marks, about three of them.
    static func yMarks(top: Int) -> [Int] {
        let step = max(1, Int((Double(top) / 3).rounded(.up)))
        return Array(stride(from: 0, through: top, by: step))
    }
    var body: some View {
        let week = period.range == .week
        let top = max(4, (period.days.map(\.diapers).max() ?? 0) + 1)
        VStack(alignment: .leading, spacing: 10) {
            Chart {
                if let d = period.days.first(where: { $0.start == selected }) {
                    RuleMark(x: .value("Day", StatsBaby.axisLabel(d, period: period, store: store)))
                        .foregroundStyle(Color.white.opacity(0.14)).lineStyle(StrokeStyle(lineWidth: week ? 30 : 8)).accessibilityHidden(true)
                }
                ForEach(period.days) { d in
                    let label = StatsBaby.axisLabel(d, period: period, store: store)
                    let dim = selected != nil && selected != d.start
                    if d.diaperLogged {
                        ForEach(StatsDiaperBar.parts(d), id: \.0) { p in
                            BarMark(x: .value("Day", label), y: .value("Diapers", p.1), width: .ratio(week ? 0.62 : 0.55))
                                .foregroundStyle(p.2.opacity(0.85)).cornerRadius(week ? 5 : 2).opacity(dim ? StatsColors.dimmed : 1)
                                .accessibilityLabel(StatsBaby.longDay(d.start, store))
                                .accessibilityValue("\(p.1) \(p.0.lowercased())")
                        }
                    } else {
                        BarMark(x: .value("Day", label), y: .value("Diapers", 0.1), width: .ratio(0.55)).foregroundStyle(Theme.line).opacity(dim ? StatsColors.dimmed : 1)
                            .accessibilityLabel(StatsBaby.longDay(d.start, store)).accessibilityValue("nothing logged")
                    }
                }
                if let avg = period.averageDiapers {
                    RuleMark(y: .value("Average", avg)).foregroundStyle(.white.opacity(0.8)).lineStyle(StrokeStyle(lineWidth: 1.5, dash: [4, 3]))
                        .annotation(position: .top, alignment: .trailing) { Text(String(format: "avg %.1f", avg)).font(Theme.ui(13, weight: .semibold)).foregroundStyle(Theme.text) }
                        .accessibilityLabel("Average").accessibilityValue(String(format: "%.1f diapers a day", avg))
                }
            }
            .chartYScale(domain: 0...Double(top))
            .chartYAxis { AxisMarks(position: .trailing, values: Self.yMarks(top: top)) { v in
                AxisGridLine().foregroundStyle(Theme.line)
                AxisValueLabel { Text("\(v.as(Int.self) ?? 0)").foregroundStyle(Theme.textDim) }
            } }
            .chartXAxis { AxisMarks(values: StatsBaby.axisValues(period, store: store)) { v in AxisValueLabel(collisionResolution: .disabled) { Text(v.as(String.self).map(StatsBaby.visibleAxis) ?? "").foregroundStyle(Theme.textDim) } } }
            .chartXScale(domain: period.days.map { StatsBaby.axisLabel($0, period: period, store: store) })
            .chartOverlay { proxy in StatsBarTaps(proxy: proxy, period: period, store: store, selected: $selected) }
            .frame(height: 140).dynamicTypeSize(...Theme.ringTypeLimit)
            .accessibilityIdentifier("stats.diaperChart")
            if let d = period.days.first(where: { $0.start == selected }) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("\(StatsBaby.dayName(d.start, store)): \(d.diapers) \(d.diapers == 1 ? "diaper" : "diapers")")
                        .font(Theme.ui(15, weight: .semibold)).foregroundStyle(Theme.text)
                    StatsLegend { ForEach(StatsDiaperBar.parts(d), id: \.0) { p in StatsKey(color: p.2, label: "\(p.0) \(p.1)") } }
                }
                .accessibilityElement(children: .combine).accessibilityIdentifier("stats.diaperChart.selection")
            } else {
                StatsLegend {
                    StatsKey(color: StatsColors.diaperWet, label: "Wet")
                    StatsKey(color: StatsColors.diaperBoth, label: "Both")
                    StatsKey(color: StatsColors.diaperDirty, label: "Dirty")
                    if period.days.contains(where: { $0.otherDiapers > 0 }) { StatsKey(color: StatsColors.unspecified, label: "Not specified") }
                }
            }
        }
    }
}

/// Taps on a Week or Month chart: a tap on a day's column selects it, a tap on the selected one clears it. A tap only, no drag, so the
/// page still scrolls up and down and Home still pages sideways.
struct StatsBarTaps: View {
    let proxy: ChartProxy
    let period: StatsPeriod
    let store: AppStore
    @Binding var selected: Date?
    var body: some View {
        GeometryReader { g in
            Rectangle().fill(.clear).contentShape(Rectangle())
                .onTapGesture { location in
                    guard let plot = proxy.plotFrame else { return }
                    let frame = g[plot]
                    let x = location.x - frame.origin.x
                    guard x >= 0, x <= frame.width, let label: String = proxy.value(atX: x) else { return }
                    let day = StatsSelectionLegend.dayIndex(label).flatMap { period.days.indices.contains($0) ? period.days[$0] : nil }
                    selected = StatsSelectionLegend.toggle(selected, tapped: day?.start)
                }
                .accessibilityHidden(true)
        }
    }
}

// MARK: Helpers

/// The baby, the plan and the formatting Stats reads from the store.
@MainActor enum StatsBaby {
    static func band(_ store: AppStore) -> TargetBand? {
        TargetBand.band(birthDate: store.baby?.birthDate, dueDate: store.baby?.dueDate, now: store.now, calendar: store.calendar)
    }
    static func age(_ store: AppStore) -> String? { BabyLook.age(birthDate: store.baby?.birthDate, now: store.now, calendar: store.calendar) }
    /// Naps the plan still expects today.
    static func plannedNaps(_ store: AppStore) -> [DayRingGeometry.Capsule] {
        DayRingGeometry.plannedNaps(plan: store.plan, now: store.now).filter { $0.at > store.now }
    }
    static func clock(_ d: Date, _ store: AppStore, short: Bool = false) -> String { clock(d, calendar: store.calendar, short: short) }
    /// "4:55 PM" ("4:55" short), or "16:55" on a 24-hour device (LUL-75).
    static func clock(_ d: Date, calendar: Calendar, short: Bool = false) -> String {
        short ? Fmt.clock(d, calendar: calendar) : Fmt.clockAmPm(d, calendar: calendar)
    }
    static func percent(_ x: Double) -> String { "\(Int((x * 100).rounded()))%" }
    static func dayName(_ d: Date, _ store: AppStore) -> String {
        let f = DateFormatter(); f.calendar = store.calendar; f.timeZone = store.calendar.timeZone; f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEE d MMM"
        return f.string(from: d)
    }
    static func longDay(_ d: Date, _ store: AppStore) -> String {
        let f = DateFormatter(); f.calendar = store.calendar; f.timeZone = store.calendar.timeZone; f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEEE d MMMM"
        return f.string(from: d)
    }
    /// A unique x value per day; `visibleAxis` shows its short form (a weekday letter for a week, a day number every 7 days for a month).
    static func axisLabel(_ d: StatsDay, period: StatsPeriod, store: AppStore) -> String {
        let f = DateFormatter(); f.calendar = store.calendar; f.timeZone = store.calendar.timeZone; f.locale = Locale(identifier: "en_GB")
        let i = period.days.firstIndex(of: d) ?? 0
        if period.range == .week { f.dateFormat = "EEEEE"; return "\(i)|\(f.string(from: d.start))" }
        let show = (period.days.count - 1 - i) % 7 == 0
        return "\(i)|\(show ? String(store.calendar.component(.day, from: d.start)) : "")"
    }
    static func axisValues(_ period: StatsPeriod, store: AppStore) -> [String] {
        period.days.map { axisLabel($0, period: period, store: store) }.filter { !visibleAxis($0).isEmpty }
    }
    static func visibleAxis(_ s: String) -> String { s.split(separator: "|", maxSplits: 1).dropFirst().first.map(String.init) ?? "" }
    static func daySummary(_ d: StatsDay, band: TargetBand?) -> String {
        var s = "\(StatsText.hm(d.total)): night \(StatsText.hm(d.night)), naps \(StatsText.hm(d.naps))"
        if let band { s += band.contains(d.total) ? ", in target" : d.total < band.low * 3600 ? ", under target" : ", over target" }
        return s
    }
}

/// The line about days under target, linked to a logged status (teething, sick) where there was one.
@MainActor enum StatsNotes {
    static func underTarget(_ days: [StatsDay], store: AppStore) -> String? {
        guard !days.isEmpty else { return nil }
        let f = DateFormatter(); f.calendar = store.calendar; f.timeZone = store.calendar.timeZone; f.locale = Locale(identifier: "en_GB")
        f.dateFormat = "EEE d"
        let ref = store.ref
        func status(_ d: StatsDay) -> String? {
            guard let k = d.statuses.first else { return nil }
            return k == "sick" ? "you logged \(ref.object) as sick" : "you logged \(k)"
        }
        if days.count == 1, let d = days.first {
            return "\(f.string(from: d.start)): \(StatsText.hm(d.total)), under target." + (status(d).map { " \($0.prefix(1).uppercased() + $0.dropFirst())." } ?? "")
        }
        let named = days.prefix(3).map { d in f.string(from: d.start) + (d.statuses.first.map { " (\($0))" } ?? "") }
        return "\(days.count) days under target: " + named.joined(separator: ", ") + (days.count > 3 ? ", and more." : ".")
    }
}

/// The picked range: the shared selected glass (accent tint and stroke); the others plain text on the bar.
private struct StatsRangeFill: ViewModifier {
    let on: Bool
    @ViewBuilder func body(content: Content) -> some View {
        if on { content.glassButton(.selected(Theme.accent), in: Capsule()) } else { content.contentShape(Capsule()) }
    }
}
