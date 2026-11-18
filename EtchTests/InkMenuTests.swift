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

    // Asked for on the iPad: one extra ink beside the fixed few, replaced by whichever is picked next.
    @Test func oneExtraInkSlotTakesTheLatestPick() throws {
        let defaults = freshDefaults()
        let tools = InkToolState(defaults: defaults)
        #expect(tools.recentColors.isEmpty)

        let picked = InkNamedColor(custom: UIColor(red: 0.6, green: 0.3, blue: 0.1, alpha: 1))
        let teal = try #require(InkColorCatalog.color(named: "teal"))
        let plum = try #require(InkColorCatalog.color(named: "plum"))
        tools.inkColor = picked
        tools.inkColor = .red
        #expect(tools.recentColors == [picked], "a fixed ink is already in the menu and leaves the slot alone")
        tools.inkColor = teal
        #expect(tools.recentColors == [teal], "the next pick replaces the last")
        tools.inkColor = plum
        #expect(tools.recentColors == [plum])

        let relaunched = InkToolState(defaults: defaults)
        #expect(relaunched.recentColors == [plum], "kept between launches")
        #expect(relaunched.inkColor == plum)
        tools.inkColor = picked
        #expect(InkToolState(defaults: defaults).inkColor == picked, "a picked ink is the pen's ink after a relaunch too")
    }

    @Test func extraInksSavedByAnOlderBuildShowOnlyTheNewest() throws {
        let defaults = freshDefaults()
        defaults.set(["teal", "plum", "gold"], forKey: InkToolState.recentColorsKey)
        let teal = try #require(InkColorCatalog.color(named: "teal"))
        #expect(InkToolState(defaults: defaults).recentColors == [teal])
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
