import Foundation

// What a circled "help" lists: every word the parser takes, grouped by what it does and read from its keyword table so
// the list can't fall behind it, then the words that take more after them and the gestures that aren't words.
enum InkCommandGuide {
    struct Entry: Identifiable, Equatable, Sendable {
        let title: String
        // What to write and circle, as the parser takes it.
        let words: [String]
        var id: String { title }
    }

    struct Gesture: Identifiable, Equatable, Sendable {
        let title: String
        let how: String
        var id: String { title }
    }

    static var commands: [Entry] {
        let grouped = InkGestureSemanticParser.keywordGroups.compactMap { group -> (rank: Int, entry: Entry)? in
            guard let described = describe(group.action) else { return nil }
            return (described.rank, Entry(title: described.title, words: group.words))
        }
        return grouped.sorted { $0.rank != $1.rank ? $0.rank < $1.rank : $0.entry.title < $1.entry.title }.map(\.entry)
    }

    // Commands that read what's written with them, so the table has no one word for each.
    static var patterns: [Entry] {
        let palette = InkNamedColor.palette.map(\.name)
        let others = InkColorCatalog.allNames.filter { !palette.contains($0) }.sorted()
        return [
            Entry(title: "Ink color, by name (\(InkColorCatalog.allNames.count) names)", words: palette + others.prefix(5) + ["…"]),
            Entry(title: "Pen width", words: ["2pt", "8 pt", "12 points"]),
            Entry(title: "Convert units, written after the words", words: ["30 mph to km/h", "5 ft in m"]),
            Entry(title: "Rename the notebook straight away", words: ["rename Biology", "rename Week 3 notes"]),
            Entry(title: "Ask a question, then tap to answer", words: ["define photosynthesis", "what is ATP?", "half-life of C-14?"]),
        ]
    }

    static let gestures: [Gesture] = [
        Gesture(title: "Loop to select", how: "Draw a loop around ink, then drag it with a finger or tap it for its buttons."),
        Gesture(title: "Loop a word to use it", how: "Loop a word from the list above and tap the dashed outline. Nothing happens until you tap."),
        Gesture(title: "Scribble to erase", how: "Scribble loops or a zigzag over ink and lift. A light zigzag needs a moment's hold first."),
        Gesture(title: "Hold to snap a shape", how: "Draw a rough shape and keep the Pencil still until it snaps clean."),
        Gesture(title: "Write = to solve", how: "Write 12+7=, tap the =, then Tap to solve to see the answer; tap again to write it in your hand."),
        Gesture(title: "Slide up for Explain", how: "On Tap to solve, slide up onto Explain to get the answer with its steps."),
        Gesture(title: "Draw the menu", how: "Draw a long, flat line in open space, then tap it."),
        Gesture(title: "Next color", how: "Draw two short lines, ||, in open space, then tap them."),
        Gesture(title: "Eraser and back", how: "Tap the Pencil tip three times on one spot for the eraser, twice for the pen."),
        Gesture(title: "Undo and redo", how: "Tap the page with two fingers to undo, three to redo."),
        Gesture(title: "The dog-ear", how: "Lift the folded top-right corner for every notebook; swiping in from the left edge works too."),
    ]

    // Where each action sits in the list and what it's called there; nil for one the keyword table never holds.
    // Exhaustive on purpose: a new command doesn't build until it has a line here.
    static func describe(_ action: InkGestureSemanticAction) -> (rank: Int, title: String)? {
        switch action {
        case .help: (0, "This list of commands")
        case .tool(.pen): (10, "Pen")
        case .tool(.marker): (11, "Highlighter")
        case .tool(.eraser): (12, "Eraser")
        case .menu: (13, "Open the ink menu")
        case .paper(.blank): (20, "Blank paper")
        case .paper(.ruled): (21, "Ruled paper")
        case .paper(.grid): (22, "Grid paper")
        case .paper(.dotted): (23, "Dotted paper")
        case .undo: (30, "Undo")
        case .redo: (31, "Redo")
        case .paste: (32, "Paste copied ink")
        case .newPage: (40, "Add a page")
        case .deletePage: (41, "Delete this page")
        case .clearPage: (42, "Clear the page's writing (written exactly)")
        case .pages: (43, "Open the page editor")
        case .newNotebook: (50, "Start a new notebook")
        case .rename: (51, "Rename this notebook")
        case .explainSteps: (60, "Show the steps for the math just above or beside it")
        case .define: (61, "Define the word just before it")
        case .dictate: (70, "Dictate, written in your hand")
        case .typeText: (71, "Type, written in your hand")
        case .image: (72, "Place a photo")
        case .color, .width, .convert: nil
        }
    }
}
