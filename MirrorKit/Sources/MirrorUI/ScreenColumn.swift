import MirrorCore
import MirrorProtocol
import MirrorSession
import SwiftUI

extension View {
    /// Lays a scrolling screen's content out as a column no wider than reads well, centred on the
    /// screen itself. For a list or a scroll view: the view keeps the whole width, so that it
    /// scrolls from anywhere on the screen, its scroll bar is at the screen's edge and the bars
    /// blur over all of it, and the column is made by its content's margins.
    ///
    /// On an iPhone Duo unfolded and held sideways, iOS stands the status bar and the navigation
    /// bar's buttons in a column down one side of the screen. Content laid out in what is left
    /// sits off centre, and a list as wide as that screen is stretched thin: a name at one edge,
    /// its button at the other. So the column is kept to `maxWidth` and balanced against that side
    /// column, which puts it in the middle of the screen. On an iPhone held upright it changes
    /// nothing: the screen is narrower than the column and its sides are alike.
    /// `list` is true for a list or a form, which draws its groups as cards, and false for a
    /// scroll view with content of its own.
    public func screenColumn(maxWidth: CGFloat = 520, list: Bool = true) -> some View {
        modifier(ScreenColumn(maxWidth: maxWidth, list: list))
    }
}

private struct ScreenColumn: ViewModifier {
    let maxWidth: CGFloat
    let list: Bool
    @Environment(\.horizontalSizeClass) private var sizeClass

    func body(content: Content) -> some View {
        GeometryReader { proxy in
            let balance = ScreenBalance(proxy)
            let sides = list ? balance.listSides(maxWidth: maxWidth, compact: sizeClass == .compact) : balance.sides(maxWidth: maxWidth)
            content
                .contentMargins(.leading, sides.leading, for: .scrollContent)
                .contentMargins(.trailing, sides.trailing, for: .scrollContent)
                .contentMargins(.trailing, list ? balance.scrollBarShift : 0, for: .scrollIndicators)
                .frame(maxWidth: .infinity, maxHeight: .infinity)
        }
    }
}

/// What a screen has room for: the padding that makes a view's two sides alike when the safe
/// area's are not, and whether there is width for a layout of its own.
public struct ScreenBalance {
    public let leading: CGFloat
    public let trailing: CGFloat
    /// True when there is about as much width to use as an unfolded iPhone Duo held sideways, an
    /// iPhone on its side, or an iPad has.
    public let wide: Bool
    /// True when there is little height: an iPhone on its side.
    public let short: Bool
    private let width: CGFloat
    private let insets: EdgeInsets

    /// The margins that keep a scroll view's content to a column `maxWidth` wide in the middle
    /// of the screen, while the view itself has the whole width.
    public func sides(maxWidth: CGFloat) -> (leading: CGFloat, trailing: CGFloat) {
        let spare = max(0, (width - leading - trailing - maxWidth) / 2)
        return (spare + leading, spare + trailing)
    }

    /// The same for a list or a form. A list's margins are where its cards stand, measured from
    /// the list's own edges, and they stand in for the margins it would give itself: so these
    /// have the list's usual margin in them, and the safe area's, which the cards would
    /// otherwise run under.
    public func listSides(maxWidth: CGFloat, compact: Bool) -> (leading: CGFloat, trailing: CGFloat) {
        let sides = sides(maxWidth: maxWidth)
        let usual = GroupedListMargin.usual(compact: compact)
        return (sides.leading + insets.leading + usual, sides.trailing + insets.trailing + usual)
    }

    /// How far a list's scroll bar is from the screen's edge when it should be at it. An unfolded
    /// iPhone Duo held sideways has its status bar and buttons in a column down one side; a list
    /// keeps its scroll bar out of that column, in the middle of nowhere, where a scroll view puts
    /// its own at the edge. A screen inset on both sides, an iPhone on its side, is left alone:
    /// its corners are round.
    public var scrollBarShift: CGFloat { insets.leading == 0 ? -insets.trailing : 0 }

    public init(_ proxy: GeometryProxy) {
        width = proxy.size.width
        self.insets = proxy.safeAreaInsets
        let insets = proxy.safeAreaInsets
        let lead = max(0, insets.trailing - insets.leading), trail = max(0, insets.leading - insets.trailing)
        // Balancing gives width away. A screen with little of it, such as the Duo's outer screen
        // with the status bar down its side, keeps all it has and sits a little off centre.
        let affordable = proxy.size.width - lead - trail >= 520
        leading = affordable ? lead : 0
        trailing = affordable ? trail : 0
        wide = proxy.size.width >= 700
        short = proxy.size.height < 520
    }
}

/// A list beside what is chosen from it, where the screen has the width for both, and `narrow`
/// where it has not: an unfolded iPhone Duo or an iPad held sideways gets the pair, a phone held
/// upright the one. SwiftUI chooses (`ViewThatFits`): the pair is offered first, says how much
/// width it needs, and is taken only when it fits. Nothing here measures the screen.
public struct SideBySide<Side: View, Main: View, Narrow: View>: View {
    private let side: Side
    private let main: Main
    private let narrow: Narrow

    public init(@ViewBuilder side: () -> Side, @ViewBuilder main: () -> Main, @ViewBuilder narrow: () -> Narrow) {
        self.side = side()
        self.main = main()
        self.narrow = narrow()
    }

    public var body: some View {
        ViewThatFits(in: .horizontal) {
            HStack(spacing: 0) {
                // A sidebar's width, as a split view gives its first column.
                side.frame(width: 320)
                // What it needs to be worth having beside the list; it takes all there is.
                main.frame(minWidth: 380, idealWidth: 380, maxWidth: .infinity, maxHeight: .infinity)
            }
            narrow
        }
    }
}
