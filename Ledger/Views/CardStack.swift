import SwiftUI

/// Cards stacked as Wallet keeps its passes (订阅管理's subscriptions, 账户's accounts with 卡面): each card behind shows
/// its top strip, the front one is whole. A card opens in place (`CardOpening`). `items` go from the back to the
/// front: the last is drawn whole, on top.
struct CardStack<Item, Card: View>: View {
    @Environment(CardOpening.self) private var opening
    let items: [Item]
    /// what opens it (`CardOpening.key`)
    let key: (Item) -> String
    let identifier: (Item) -> String
    /// a card; `still` for one only drawn: the open one, its page's card on top of it
    @ViewBuilder let card: (Item, Bool) -> Card
    /// the strip each card behind the front one shows: its padding and the name's line, larger with the text
    @ScaledMetric(relativeTo: .subheadline) private var peek: CGFloat = 50

    var body: some View {
        let cards = items.enumerated().map { (i: $0.offset, k: key($0.element), item: $0.element) }
        VStack(spacing: 0) {
            ForEach(cards, id: \.k) { i, k, item in
                let front = i == items.count - 1
                let open = opening.key == k
                Button { opening.open(k) } label: { card(item, open) }
                    .buttonStyle(.plain)
                    .accessibilityIdentifier(identifier(item))
                    // at the top: its page's card is drawn there now, over it
                    .opacity(open && opening.landed ? 0 : 1)
                    // laid out whole whatever height it is given
                    .fixedSize(horizontal: false, vertical: true)
                    .modifier(CardMove(key: k))
                    // the ones behind take only their strip; the rest of each lies under the card in front of it
                    .frame(height: front ? nil : peek, alignment: .top)
                    // on its way up over the cards in front of it; back down under them
                    .zIndex(open ? Double(items.count) : Double(i))
            }
        }
    }
}

/// the open card of a page of stacks, as Wallet opens a pass: the card moves to the top of the page and the others
/// go down below the screen, with its page under it; closing puts every card back. The card itself moves (`CardMove`)
/// and, once at the top, its page's card is drawn there (`landed`); closing goes back to the stack's card first.
/// (`matchedGeometryEffect` from a card in the stacks' ScrollView to one drawn over it did not move it on the way up:
/// the card was at the top at once.)
@Observable final class CardOpening {
    /// the open card, by its key (a subscription's link: a rename keeps it; an account's name)
    private(set) var key: String?
    /// the open card is at the top: its page's card is drawn there
    private(set) var landed = false
    /// the page's top edge, in window space: where an open card goes (`OpenCardPlace`)
    var top: CGFloat = 0
    /// the screen's bottom edge, in window space: how far a card goes to be below it
    var bottom: CGFloat = 0
    var reduceMotion = false
    /// the latest open or close: an earlier one's end is not this one's
    @ObservationIgnored private var flight = 0

    func open(_ key: String) {
        flight += 1
        let this = flight
        if reduceMotion {
            withAnimation(motion) { self.key = key; landed = true }
            return
        }
        withAnimation(motion, completionCriteria: .removed) { self.key = key } completion: { [weak self] in
            guard let self, self.flight == this else { return }
            self.landed = true
        }
    }

    /// the stack's card back at the top where the open one was, then down to its place
    func close() {
        flight += 1
        if !reduceMotion { landed = false }
        withAnimation(motion) { key = nil; landed = false }
    }

    /// at once: what it is for is gone, or the ledger changed
    func reset() { flight += 1; key = nil; landed = false }

    /// 减少动态效果: the open card fades in where it opens, nothing moves
    private var motion: Animation {
        if ProcessInfo.processInfo.environment["LEDGER_SLOW_CARDS"] != nil { return .linear(duration: 4) }
        return reduceMotion ? AppMotion.quick : .spring(duration: 0.5, bounce: 0.12)
    }
}

/// where an open card sits at the top of its page: the page's margins
struct OpenCardPlace: ViewModifier {
    static let top = AppSpacing.control
    func body(content: Content) -> some View {
        content.padding(.horizontal, AppSpacing.content).padding(.top, Self.top)
    }
}

extension View {
    /// the open card, drawn at the top of its page once the stack's card has got there: in its place exactly
    func openCard(_ opening: CardOpening) -> some View {
        modifier(OpenCardPlace()).transition(opening.reduceMotion ? .opacity : .identity)
    }
}

/// a card of a stack while one is open: the open one up to the top of the page, the others down below the screen
/// (one above the screen stays there); with 减少动态效果 nothing moves, the others fade
private struct CardMove: ViewModifier {
    @Environment(CardOpening.self) private var opening
    let key: String
    func body(content: Content) -> some View {
        let open = opening.key == key
        let away = opening.key != nil && !open
        if opening.reduceMotion { content.opacity(away ? 0 : 1) } else {
            let top = opening.top + OpenCardPlace.top, bottom = opening.bottom
            content.visualEffect { view, proxy in
                let frame = proxy.frame(in: .global)
                // past the edge by its shadow too
                let y = open ? top - frame.minY : away && frame.maxY > 0 ? max(0, bottom + AppSpacing.content - frame.minY) : 0
                return view.offset(y: y)
            }
        }
    }
}

extension View {
    /// a page of stacks (`CardStack`): its open card, and its top and the screen's bottom edge
    func cardStacks(_ opening: CardOpening) -> some View {
        modifier(CardStacks(opening: opening))
    }
}

private struct CardStacks: ViewModifier {
    @Environment(Store.self) private var store
    @Environment(\.accessibilityReduceMotion) private var reduceMotion
    let opening: CardOpening
    func body(content: Content) -> some View {
        content
            .background(Color(.systemGroupedBackground))
            // where the open card goes: the page's top, under its bar
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).minY } action: { opening.top = $0 }
            // the screen's bottom edge: past the page's, under the home indicator, where the scrolled cards still show
            .onGeometryChange(for: CGFloat.self) { $0.frame(in: .global).maxY + $0.safeAreaInsets.bottom } action: { opening.bottom = $0 }
            .environment(opening)
            .onChange(of: store.cfg.id) { _, _ in opening.reset() }
            .onChange(of: reduceMotion, initial: true) { _, on in opening.reduceMotion = on }
    }
}
