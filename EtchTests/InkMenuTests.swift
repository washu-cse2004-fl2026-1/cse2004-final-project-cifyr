import Testing
import UIKit
@testable import Etch

// The drawn-line menu: any ink from the picker, the inks used lately, and scrolling when the screen is short.
@MainActor
struct InkMenuTests {
    private func freshDefaults() -> UserDefaults {
        let suite = "ink-menu-\(UUID().uuidString)"
        let defaults = UserDefaults(suiteName: suite)!
        defaults.removePersistentDomain(forName: suite)
        return defaults
    }

    @Test func customInkRoundTripsThroughItsHexKey() throws {
        let ink = InkNamedColor(custom: UIColor(red: 0.16, green: 0.5, blue: 0.38, alpha: 1))
        #expect(ink.key == "#298061")
        #expect(ink.isCustom)
        let restored = try #require(InkColorCatalog.color(named: ink.key), "the saved key reads back")
        #expect(restored == ink)
        #expect(InkColorCatalog.color(named: "#29805") == nil, "five digits isn't a color")
        #expect(InkColorCatalog.color(named: "#zz8061") == nil)
        #expect(!InkNamedColor.red.isCustom)
    }

    @Test func customInkIsNamedAfterTheNearestNamedColor() {
        #expect(InkNamedColor(custom: UIColor(red: 0, green: 0.5, blue: 0.5, alpha: 1)).name == "teal")
        #expect(InkNamedColor(custom: UIColor(red: 0.07, green: 0.07, blue: 0.08, alpha: 1)).name == "black")
        // Navy and navy blue share a value; the shorter name is the one said.
        #expect(InkNamedColor(custom: UIColor(red: 0, green: 0, blue: 0.5, alpha: 1)).name == "navy")
    }

    // Asked for on the iPad: holding the + offers the three newest inks picked outside the fixed few.
    @Test func recentInksAreNewestFirstWithoutRepeatsAndCappedAtThree() throws {
        let defaults = freshDefaults()
        let tools = InkToolState(defaults: defaults)
        #expect(tools.recentColors.isEmpty)

        let picked = InkNamedColor(custom: UIColor(red: 0.6, green: 0.3, blue: 0.1, alpha: 1))
        let teal = try #require(InkColorCatalog.color(named: "teal"))
        let plum = try #require(InkColorCatalog.color(named: "plum"))
        let gold = try #require(InkColorCatalog.color(named: "gold"))
        tools.inkColor = picked
        tools.inkColor = .red
        #expect(tools.recentColors == [picked], "a fixed ink is already in the menu and isn't a recent one")
        tools.inkColor = teal
        tools.inkColor = plum
        #expect(tools.recentColors == [plum, teal, picked], "newest first")
        tools.inkColor = teal
        #expect(tools.recentColors == [teal, plum, picked], "picked again, it moves to the front instead of repeating")
        tools.inkColor = gold
        #expect(tools.recentColors == [gold, teal, plum], "the oldest falls off past three")
        // The same color from the picker twice is one entry: custom inks match by their hex key.
        let again = InkNamedColor(custom: UIColor(red: 0.6, green: 0.3, blue: 0.1, alpha: 1))
        tools.inkColor = again
        tools.inkColor = .blue
        tools.inkColor = again
        #expect(tools.recentColors == [picked, gold, teal])

        let relaunched = InkToolState(defaults: defaults)
        #expect(relaunched.recentColors == [picked, gold, teal], "kept between launches, in order")
        #expect(relaunched.inkColor == picked, "a picked ink is the pen's ink after a relaunch too")
    }

    @Test func savedRecentInksAreReadBackCappedAndWithoutRepeats() throws {
        let defaults = freshDefaults()
        defaults.set(["teal", "plum", "teal", "not a color", "gold", "navy"], forKey: InkToolState.recentColorsKey)
        let names = InkToolState(defaults: defaults).recentColors.map(\.name)
        #expect(names == ["teal", "plum", "gold"])
    }

    // The width and paper dropdowns drop as a column from their row, and the recent inks run back along the top row
    // from the +, so its own + lands over the menu's.
    @Test func dropdownsOpenBesideTheirControl() {
        let menu = CGRect(x: 0, y: 0, width: 360, height: 112)
        let width = CGRect(x: 8, y: 60, width: 44, height: 44)
        // Four items, three gaps, and the padding: 4 * 44 + 3 * 2 + 12.
        let up = InkMenuView.popoutFrame(.width, button: width, menu: menu, count: 4, vertical: false, opensUp: true)
        #expect(up == CGRect(x: 2, y: 60 - 4 - 194, width: 56, height: 194))
        let down = InkMenuView.popoutFrame(.paper, button: width, menu: menu, count: 4, vertical: false, opensUp: false)
        #expect(down.minY == width.maxY + 4 && down.midX == width.midX)

        let plus = CGRect(x: 308, y: 8, width: 44, height: 44)
        let recents = InkMenuView.popoutFrame(.recents, button: plus, menu: menu, count: 4, vertical: false, opensUp: true)
        #expect(recents.size == CGSize(width: 194, height: 56))
        #expect(recents.maxX - 6 == plus.maxX && recents.maxY == plus.minY - 4, "its last item sits over the +")
        // Mirrored for a left-handed writer, the + is at the other end and the row runs the other way.
        let mirrored = InkMenuView.popoutFrame(.recents, button: CGRect(x: 8, y: 8, width: 44, height: 44), menu: menu,
                                               count: 4, vertical: false, opensUp: false)
        #expect(mirrored.minX == 2 && mirrored.minY == 56)

        // Upright beside a left island: the widths drop outward from the far column, the recents over it from the +.
        let upright = CGRect(x: 0, y: 0, width: 112, height: 340)
        let farColumn = CGRect(x: 60, y: 8, width: 44, height: 44)
        let side = InkMenuView.popoutFrame(.width, button: farColumn, menu: upright, count: 4, vertical: true, opensUp: false)
        #expect(side.minX == farColumn.maxX + 4 && side.minY == farColumn.minY - 6)
        let uprightPlus = CGRect(x: 8, y: 288, width: 44, height: 44)
        let row = InkMenuView.popoutFrame(.recents, button: uprightPlus, menu: upright, count: 2, vertical: true, opensUp: false)
        #expect(row.minX == uprightPlus.maxX + 4 && row.midY == uprightPlus.midY && row.width == 2 * 44 + 2 + 12)
    }

    @Test func aFingerSlidingOverTheRecentInksFindsTheOneUnderIt() {
        let frames = ["recent-color-teal": CGRect(x: 100, y: 10, width: 44, height: 44),
                      InkMenuView.recentPickerID: CGRect(x: 146, y: 10, width: 44, height: 44)]
        #expect(InkMenuView.recentSlot(at: CGPoint(x: 120, y: 30), frames: frames) == "recent-color-teal")
        #expect(InkMenuView.recentSlot(at: CGPoint(x: 160, y: 50), frames: frames) == InkMenuView.recentPickerID)
        #expect(InkMenuView.recentSlot(at: CGPoint(x: 120, y: 90), frames: frames) == nil, "below the row picks nothing")
    }

    @Test func menuScrollsOnlyWhenItsItemsOverflow() {
        let items = CGSize(width: 470, height: 100)
        #expect(InkMenuView.scrollingRoom(content: nil, limit: CGSize(width: 100, height: 100)) == nil, "not measured yet")
        #expect(InkMenuView.scrollingRoom(content: items, limit: CGSize(width: 900, height: 700)) == nil, "fits: no scrolling")
        #expect(InkMenuView.scrollingRoom(content: items, limit: CGSize(width: 486, height: 116)) == nil, "exactly fits, card padding included")
        let short = InkMenuView.scrollingRoom(content: CGSize(width: 100, height: 500), limit: CGSize(width: 600, height: 300))
        #expect(short == CGSize(width: 100, height: 284), "as wide as its items, as tall as the room less the card")
        let narrow = InkMenuView.scrollingRoom(content: items, limit: CGSize(width: 316, height: 700))
        #expect(narrow == CGSize(width: 300, height: 100))
        let tiny = InkMenuView.scrollingRoom(content: items, limit: CGSize(width: 10, height: 10))
        #expect(tiny == CGSize(width: 44, height: 44), "never smaller than one item")
    }

    @Test func menuRoomKeepsClearOfTheRailAndTheScreenEdges() {
        let viewport = CGSize(width: 1032, height: 1376)
        let leftTool = CGRect(x: 17, y: 500, width: 48, height: 48)
        let beside = InkGestureOverlay.menuLimit(anchor: leftTool, beside: true, islandIsVertical: true, viewport: viewport)
        #expect(beside == CGSize(width: 1032 - 65 - 17 - 16, height: 1376 - 114))
        let rightTool = CGRect(x: 967, y: 500, width: 48, height: 48)
        let besideRight = InkGestureOverlay.menuLimit(anchor: rightTool, beside: true, islandIsVertical: true, viewport: viewport)
        #expect(besideRight.width == 934, "from the screen edge to 17 pt short of the rail, less a 16 pt margin")
        let topTool = CGRect(x: 400, y: 17, width: 48, height: 48)
        let below = InkGestureOverlay.menuLimit(anchor: topTool, beside: true, islandIsVertical: false, viewport: viewport)
        #expect(below == CGSize(width: 1000, height: 1376 - 65 - 17 - 24))
        let line = CGRect(x: 300, y: 600, width: 320, height: 4)
        let drawn = InkGestureOverlay.menuLimit(anchor: line, beside: false, islandIsVertical: true, viewport: viewport)
        #expect(drawn == CGSize(width: 1032 - 98, height: 1376 - 114))
        // Landscape on a small iPad: the upright menu beside a side island has less height than it needs.
        let small = InkGestureOverlay.menuLimit(anchor: leftTool, beside: true, islandIsVertical: true,
                                                viewport: CGSize(width: 1133, height: 500))
        #expect(small.height == 386)
    }
}
