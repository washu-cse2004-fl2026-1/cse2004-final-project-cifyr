import PencilKit
import UIKit

// The notebook a first launch opens on: one idea per page, drawn as pencil sketches with hand-lettered captions and a
// dashed space beside each to try it. Each page is a background picture made here, not ink, so the examples can't be
// looped, erased or read as the writer's own words, and an update can redraw them under whatever the writer wrote.
@MainActor
enum StartHereGuide {
    // Bump when the pages change so a kept Start here notebook is redrawn.
    static let version = 1
    static let notebookName = "Start here"
    static let pageSize = PageSize.portrait.cgSize

    struct Page {
        let title: String
        let lede: String
        let lessons: [Lesson]
    }

    struct Lesson {
        let heading: String
        let detail: String
        // What to write in the dashed space; nil leaves the picture the whole width.
        let tryIt: String?
        let picture: (CGRect) -> [Mark]
    }

    enum Role {
        case writing, gesture, result
    }

    enum Mark {
        case ink([PKStroke], Role)
        // A finger tapping, with `fingers` prints and a caption beside them.
        case tap(CGPoint, fingers: Int, caption: String?)
        // Hand-drawn chrome and arrows: lines, boxes and loops in pencil.
        case sketch(seed: String, color: UIColor, width: CGFloat, draw: (inout SketchPen) -> Void)
        case note(String, CGPoint, size: CGFloat, color: UIColor)
    }

    static let margin: CGFloat = 112
    static let lessonsTop: CGFloat = 430
    static let bottomMargin: CGFloat = 96
    static let tryColumnX: CGFloat = 800

    static let graphite = UIColor(red: 0x3A / 255, green: 0x3A / 255, blue: 0x3A / 255, alpha: 1)
    static let graphiteSoft = UIColor(red: 0x50 / 255, green: 0x53 / 255, blue: 0x57 / 255, alpha: 1)
    static let faint = UIColor(red: 0x66 / 255, green: 0x6B / 255, blue: 0x70 / 255, alpha: 0.8)
    static let pencilBlue = UIColor(red: 0x3E / 255, green: 0x5F / 255, blue: 0x8C / 255, alpha: 1)
    static let pencilRed = UIColor(red: 0x9A / 255, green: 0x44 / 255, blue: 0x31 / 255, alpha: 1)

    private static let hand = InkGestureSynthesizer.Style(xHeight: 30, slant: 0.1, jitter: 0.02, seed: 11)
    private static let smallHand = InkGestureSynthesizer.Style(xHeight: 22, slant: 0.1, jitter: 0.02, seed: 7)

    // The lesson area of a page split into equal blocks, top to bottom.
    static func lessonRect(_ index: Int, of count: Int) -> CGRect {
        let height = (pageSize.height - lessonsTop - bottomMargin) / CGFloat(max(count, 1))
        return CGRect(x: margin, y: lessonsTop + CGFloat(index) * height, width: pageSize.width - margin * 2, height: height)
    }

    // Under the lesson's heading and detail: the picture on the left, the dashed space on the right.
    static func pictureRect(in block: CGRect, hasTry: Bool) -> CGRect {
        let top = block.minY + 164
        let width = hasTry ? tryColumnX - margin - 48 : block.width
        return CGRect(x: block.minX, y: top, width: width, height: max(block.maxY - top - 40, 120))
    }

    static func tryRect(in block: CGRect) -> CGRect {
        let top = block.minY + 152
        return CGRect(x: tryColumnX, y: top, width: block.maxX - tryColumnX, height: max(block.maxY - top - 28, 140))
    }

    // MARK: Pages

    static let pages: [Page] = [
        Page(
            title: "Start here",
            lede: "Etch is a notebook you mostly write on. The Pencil writes; a finger taps, scrolls and drags. Each page here shows one idea, with room beside it to try it.",
            lessons: [
                Lesson(heading: "Write with Apple Pencil",
                       detail: "Just write. Nothing turns into a command until you tap it with a finger.",
                       tryIt: "write your name") { rect in
                    [.ink(words("hello there", in: rect, at: 0.45), .writing)]
                },
                Lesson(heading: "Scroll, zoom, and add pages",
                       detail: "Two fingers scroll and pinch. Pull up past the last page and hold to add one.",
                       tryIt: nil) { rect in
                    let center = CGPoint(x: rect.minX + 150, y: rect.midY)
                    return [
                        .tap(CGPoint(x: center.x - 28, y: center.y + 30), fingers: 1, caption: nil),
                        .tap(CGPoint(x: center.x + 28, y: center.y + 30), fingers: 1, caption: nil),
                        .sketch(seed: "scroll", color: graphiteSoft, width: 3) { pen in
                            pen.line(CGPoint(x: center.x, y: center.y - 10), CGPoint(x: center.x, y: center.y - 110), width: 3)
                            pen.arrowHead(at: CGPoint(x: center.x, y: center.y - 110), angle: -.pi / 2, size: 22, width: 3)
                            sheet(&pen, CGRect(x: rect.minX + 420, y: rect.minY + 10, width: 150, height: 190))
                            sheet(&pen, CGRect(x: rect.minX + 640, y: rect.minY + 10, width: 150, height: 190))
                            pen.line(CGPoint(x: rect.minX + 715, y: rect.minY + 70), CGPoint(x: rect.minX + 715, y: rect.minY + 140), width: 4)
                            pen.line(CGPoint(x: rect.minX + 680, y: rect.minY + 105), CGPoint(x: rect.minX + 750, y: rect.minY + 105), width: 4)
                        },
                        .note("pull and hold", CGPoint(x: rect.minX + 620, y: rect.minY + 216), size: 30, color: pencilRed)
                    ]
                },
                Lesson(heading: "Undo",
                       detail: "Tap the page with three fingers to undo, four to redo. The island has undo too.",
                       tryIt: "scribble, then tap with three fingers") { rect in
                    let center = CGPoint(x: rect.minX + 200, y: rect.midY)
                    return [
                        .tap(center, fingers: 3, caption: "three fingers"),
                        .sketch(seed: "undo", color: graphiteSoft, width: 3) { pen in
                            pen.curve([CGPoint(x: rect.minX + 520, y: rect.midY + 30), CGPoint(x: rect.minX + 470, y: rect.midY - 40),
                                       CGPoint(x: rect.minX + 380, y: rect.midY - 30)], width: 3)
                            pen.arrowHead(at: CGPoint(x: rect.minX + 380, y: rect.midY - 30), angle: .pi * 0.92, size: 22, width: 3)
                        }
                    ]
                }
            ]
        ),
        Page(
            title: "Loop a word to use it",
            lede: "Write a word, draw a loop around it, then tap inside the loop with a finger. Keep writing instead, and it stays plain ink.",
            lessons: [
                Lesson(heading: "Colors",
                       detail: "Any color name: red, navy, forest green.",
                       tryIt: "write a color and loop it") { rect in
                    circled("red", in: rect)
                },
                Lesson(heading: "Pen size",
                       detail: "A size in points, like 12 pt or 0.5 pt.",
                       tryIt: "write a size and loop it") { rect in
                    circled("12 pt", in: rect)
                },
                Lesson(heading: "Paper and tools",
                       detail: "grid, ruled, dotted, blank, or pen, marker, eraser.",
                       tryIt: "grid, then blank") { rect in
                    circled("grid", in: rect) + [.ink(words("marker", in: rect, at: 0.62, x: 0.55), .writing)]
                }
            ]
        ),
        Page(
            title: "Marks that do things",
            lede: "A few small marks work anywhere there's open space. Draw them, then tap them with a finger.",
            lessons: [
                Lesson(heading: "Favorite colors",
                       detail: "Two short bars, ||, then tap: black, red, blue. Three bars, |||, step back.",
                       tryIt: "draw || and tap it") { rect in
                    let x = rect.minX + 120
                    return [
                        .ink([InkGestureSynthesizer.line(from: CGPoint(x: x, y: rect.midY - 50), to: CGPoint(x: x + 3, y: rect.midY + 50)),
                              InkGestureSynthesizer.line(from: CGPoint(x: x + 34, y: rect.midY - 50), to: CGPoint(x: x + 37, y: rect.midY + 50))], .gesture),
                        .tap(CGPoint(x: x + 18, y: rect.midY), fingers: 1, caption: "tap"),
                        .sketch(seed: "bars", color: graphiteSoft, width: 3) { pen in
                            for index in 0..<3 {
                                pen.loop(center: CGPoint(x: rect.minX + 360 + CGFloat(index) * 90, y: rect.midY), rx: 26, ry: 26, turns: 1.05, width: 3)
                            }
                        },
                        .note("black · red · blue", CGPoint(x: rect.minX + 330, y: rect.midY + 50), size: 28, color: graphiteSoft)
                    ]
                },
                Lesson(heading: "Eraser",
                       detail: "Tap the Pencil tip three times on one spot for the eraser, twice to go back to the pen.",
                       tryIt: "tap the tip three times") { rect in
                    let center = CGPoint(x: rect.minX + 140, y: rect.midY)
                    return [
                        .ink((0..<3).map { index in
                            InkGestureSynthesizer.loop(around: CGRect(origin: center, size: .zero), padding: 6 + CGFloat(index) * 18,
                                                       gapFraction: 0.01, wobble: 0, width: index == 0 ? 8 : 2)
                        }, .gesture),
                        .note("tip, tip, tip", CGPoint(x: center.x + 90, y: center.y - 20), size: 30, color: pencilBlue),
                        .sketch(seed: "eraser", color: graphite, width: 3) { pen in
                            let box = CGRect(x: rect.minX + 470, y: rect.midY - 40, width: 140, height: 70)
                            pen.poly([CGPoint(x: box.minX + 30, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                                      CGPoint(x: box.maxX - 30, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)], closed: true, width: 3)
                            pen.line(CGPoint(x: box.minX + 70, y: box.minY), CGPoint(x: box.minX + 40, y: box.maxY), width: 2)
                        }
                    ]
                },
                Lesson(heading: "The menu",
                       detail: "Draw a long, flat line in open space, then tap it. Tap the page to close the menu.",
                       tryIt: "draw a long line, tap it") { rect in
                    [
                        .ink([InkGestureSynthesizer.line(from: CGPoint(x: rect.minX + 30, y: rect.midY), to: CGPoint(x: rect.minX + 560, y: rect.midY + 3))], .gesture),
                        .tap(CGPoint(x: rect.minX + 300, y: rect.midY + 2), fingers: 1, caption: "tap")
                    ]
                }
            ]
        ),
        Page(
            title: "Math and units",
            lede: "Etch works sums and conversions out right on the page, and writes the answer in your hand.",
            lessons: [
                Lesson(heading: "Solve",
                       detail: "Write a sum that ends in =. Tap the dashed = to see the answer, tap again to write it.",
                       tryIt: "write 23 x 4 =") { rect in
                    let baseline = rect.minY + rect.height * 0.5
                    let sum = InkGestureSynthesizer.handwriting("12+7", origin: CGPoint(x: rect.minX + 30, y: baseline), style: hand)
                    let equals = InkGestureSynthesizer.handwriting("=", origin: CGPoint(x: InkGestureSynthesizer.bounds(of: sum).maxX + 14, y: baseline), style: hand)
                    let answer = InkGestureSynthesizer.handwriting("19", origin: CGPoint(x: InkGestureSynthesizer.bounds(of: equals).maxX + 18, y: baseline), style: hand)
                    let tap = InkGestureSynthesizer.bounds(of: equals)
                    return [.ink(sum, .writing), .ink(equals, .gesture), .ink(answer, .result),
                            .tap(CGPoint(x: tap.midX, y: tap.maxY + 70), fingers: 1, caption: "tap, tap")]
                },
                Lesson(heading: "Convert",
                       detail: "Loop something like 30 mph to km/h and tap. The answer is written after it.",
                       tryIt: "loop 5 ft to cm") { rect in
                    let baseline = rect.minY + rect.height * 0.42
                    let phrase = InkGestureSynthesizer.handwriting("30 mph to km/h", origin: CGPoint(x: rect.minX + 30, y: baseline), style: smallHand)
                    let area = InkGestureSynthesizer.bounds(of: phrase)
                    let answer = InkGestureSynthesizer.handwriting("= 48.28 km/h", origin: CGPoint(x: rect.minX + 30, y: area.maxY + 100), style: smallHand)
                    return [.ink(phrase, .writing),
                            .ink([InkGestureSynthesizer.loop(around: area, padding: 18, seed: 3)], .gesture),
                            .tap(CGPoint(x: area.maxX + 60, y: area.midY), fingers: 1, caption: "tap"),
                            .ink(answer, .result)]
                }
            ]
        ),
        Page(
            title: "Talk and pictures",
            lede: "Two words reach past the page: dictate listens to you, and image brings in a photo.",
            lessons: [
                Lesson(heading: "Dictate",
                       detail: "Write dictate, loop it, tap, and speak. Your words are written where it was. Tap the page to stop.",
                       tryIt: "write dictate and loop it") { rect in
                    circled("dictate", in: rect, x: 0.02) + [
                        .sketch(seed: "speech", color: pencilBlue, width: 3) { pen in
                            for index in 0..<3 {
                                let radius = 30 + CGFloat(index) * 26
                                let center = CGPoint(x: rect.minX + 420, y: rect.midY)
                                pen.curve([CGPoint(x: center.x + radius * 0.5, y: center.y - radius * 0.85),
                                           CGPoint(x: center.x + radius, y: center.y),
                                           CGPoint(x: center.x + radius * 0.5, y: center.y + radius * 0.85)], width: 3)
                            }
                        }
                    ]
                },
                Lesson(heading: "Image",
                       detail: "Write image, loop it, tap, and pick a photo. It lands where the word was; drag or pinch it after.",
                       tryIt: "write image and loop it") { rect in
                    circled("image", in: rect, x: 0.02) + [
                        .sketch(seed: "photo", color: graphite, width: 3) { pen in
                            pen.line(CGPoint(x: rect.minX + 300, y: rect.midY), CGPoint(x: rect.minX + 380, y: rect.midY), width: 3)
                            pen.arrowHead(at: CGPoint(x: rect.minX + 380, y: rect.midY), angle: 0, size: 18, width: 3)
                            let frame = CGRect(x: rect.minX + 410, y: rect.midY - 90, width: 220, height: 170)
                            pen.poly([CGPoint(x: frame.minX, y: frame.minY), CGPoint(x: frame.maxX, y: frame.minY),
                                      CGPoint(x: frame.maxX, y: frame.maxY), CGPoint(x: frame.minX, y: frame.maxY)], closed: true, width: 3)
                            pen.poly([CGPoint(x: frame.minX + 14, y: frame.maxY - 14), CGPoint(x: frame.minX + 80, y: frame.minY + 60),
                                      CGPoint(x: frame.minX + 120, y: frame.maxY - 60), CGPoint(x: frame.minX + 150, y: frame.minY + 80),
                                      CGPoint(x: frame.maxX - 14, y: frame.maxY - 14)], closed: false, width: 2.5)
                            pen.loop(center: CGPoint(x: frame.maxX - 44, y: frame.minY + 40), rx: 16, ry: 16, width: 2.5)
                        }
                    ]
                }
            ]
        ),
        Page(
            title: "Shapes and erasing",
            lede: "Finish a stroke by keeping the Pencil still for a moment. Lift right away instead, and it stays just as you drew it.",
            lessons: [
                Lesson(heading: "Clean shapes",
                       detail: "Draw a rough box, circle, triangle or line, and hold still: it snaps clean.",
                       tryIt: "draw a box and hold") { rect in
                    let rough = rect.minX + 40, top = rect.midY - 80
                    let wobbly = [CGPoint(x: rough, y: top + 4), CGPoint(x: rough + 158, y: top - 4), CGPoint(x: rough + 152, y: top + 160),
                                  CGPoint(x: rough - 6, y: top + 154), CGPoint(x: rough + 4, y: top + 10)]
                    let clean = CGRect(x: rect.minX + 400, y: top, width: 160, height: 160)
                    return [
                        .ink([InkGestureSynthesizer.polyline(wobbly)], .writing),
                        .note("hold", CGPoint(x: rough + 120, y: top + 166), size: 28, color: pencilBlue),
                        .sketch(seed: "snap", color: graphiteSoft, width: 3) { pen in
                            pen.line(CGPoint(x: rough + 210, y: rect.midY), CGPoint(x: rough + 320, y: rect.midY), width: 3)
                            pen.arrowHead(at: CGPoint(x: rough + 320, y: rect.midY), angle: 0, size: 18, width: 3)
                        },
                        .ink([InkGestureSynthesizer.polyline([CGPoint(x: clean.minX, y: clean.minY), CGPoint(x: clean.maxX, y: clean.minY),
                                                              CGPoint(x: clean.maxX, y: clean.maxY), CGPoint(x: clean.minX, y: clean.maxY),
                                                              CGPoint(x: clean.minX, y: clean.minY)])], .result)
                    ]
                },
                Lesson(heading: "Scratch out",
                       detail: "Scribble hard over ink and lift: it's erased. A light zigzag needs a moment's hold first.",
                       tryIt: "write, then scribble it out") { rect in
                    let word = InkGestureSynthesizer.handwriting("oops", origin: CGPoint(x: rect.minX + 40, y: rect.midY + 20), style: hand)
                    let area = InkGestureSynthesizer.bounds(of: word).insetBy(dx: -10, dy: -10)
                    let zigzag = (0...13).map { index in
                        CGPoint(x: area.minX + area.width * CGFloat(index) / 13, y: index % 2 == 0 ? area.minY : area.maxY)
                    }
                    return [.ink(word, .writing), .ink([InkGestureSynthesizer.polyline(zigzag)], .gesture)]
                }
            ]
        ),
        Page(
            title: "Select, move, copy",
            lede: "A loop around ink selects it at once. A finger then moves it; the Pencil just keeps writing.",
            lessons: [
                Lesson(heading: "Move and resize",
                       detail: "Loop some ink and drag it with a finger. Pinch with two fingers to resize or turn it. Tap a drawn shape to select it.",
                       tryIt: "loop your writing, drag it") { rect in
                    // No tap: a loop around plain ink selects it at once.
                    circled("notes", in: rect, x: 0.02, tapped: false) + [
                        .sketch(seed: "drag", color: graphiteSoft, width: 3) { pen in
                            pen.curve([CGPoint(x: rect.minX + 280, y: rect.midY + 10), CGPoint(x: rect.minX + 380, y: rect.midY + 60),
                                       CGPoint(x: rect.minX + 480, y: rect.midY + 40)], width: 3)
                            pen.arrowHead(at: CGPoint(x: rect.minX + 480, y: rect.midY + 40), angle: -0.2, size: 18, width: 3)
                        },
                        .tap(CGPoint(x: rect.minX + 380, y: rect.midY + 110), fingers: 1, caption: "drag")
                    ]
                },
                Lesson(heading: "The selection bar",
                       detail: "Above what you select: copy, duplicate, delete, new ink colors and weights. Hold duplicate and slide for a picture or share.",
                       tryIt: nil) { rect in
                    let bar = CGRect(x: rect.minX + 20, y: rect.midY - 44, width: 760, height: 88)
                    return [
                        .sketch(seed: "bar", color: graphite, width: 3) { pen in
                            pen.poly([CGPoint(x: bar.minX + 20, y: bar.minY), CGPoint(x: bar.maxX - 20, y: bar.minY + 2),
                                      CGPoint(x: bar.maxX, y: bar.midY), CGPoint(x: bar.maxX - 20, y: bar.maxY),
                                      CGPoint(x: bar.minX + 20, y: bar.maxY - 1), CGPoint(x: bar.minX, y: bar.midY)], closed: true, width: 3)
                            for index in 0..<3 {
                                let box = CGRect(x: bar.minX + 40 + CGFloat(index) * 90, y: bar.minY + 22, width: 44, height: 44)
                                pen.poly([CGPoint(x: box.minX, y: box.minY), CGPoint(x: box.maxX, y: box.minY),
                                          CGPoint(x: box.maxX, y: box.maxY), CGPoint(x: box.minX, y: box.maxY)], closed: true, width: 2)
                            }
                            pen.line(CGPoint(x: bar.minX + 320, y: bar.minY + 16), CGPoint(x: bar.minX + 320, y: bar.maxY - 16), width: 1.5)
                            for index in 0..<4 {
                                pen.loop(center: CGPoint(x: bar.minX + 370 + CGFloat(index) * 60, y: bar.midY), rx: 16, ry: 16, width: 2.5)
                            }
                        },
                        .note("copy   dup   delete        inks and weights", CGPoint(x: bar.minX + 30, y: bar.maxY + 14), size: 26, color: graphiteSoft)
                    ]
                }
            ]
        ),
        Page(
            title: "Pages",
            lede: "Every page of a notebook, laid out to rearrange. Loop the word pages and tap.",
            lessons: [
                Lesson(heading: "The page editor",
                       detail: "Drag a page to reorder. Add one, change its paper, put a picture behind it, add a PDF's pages, or delete one; undo brings it back.",
                       tryIt: "write pages and loop it") { rect in
                    circled("pages", in: rect, x: 0.02) + [
                        .sketch(seed: "pages", color: graphite, width: 2.5) { pen in
                            for row in 0..<2 {
                                for column in 0..<3 {
                                    sheet(&pen, CGRect(x: rect.minX + 330 + CGFloat(column) * 110, y: rect.midY - 120 + CGFloat(row) * 130,
                                                       width: 84, height: 112))
                                }
                            }
                        }
                    ]
                },
                Lesson(heading: "A new page",
                       detail: "Loop new page and tap, or pull up past the last page and hold.",
                       tryIt: "write new page and loop it") { rect in
                    circled("new page", in: rect, x: 0.02)
                }
            ]
        ),
        Page(
            title: "Switch notebooks",
            lede: "Every notebook lives behind the folded corner at the top right of the page.",
            lessons: [
                Lesson(heading: "The folded corner",
                       detail: "Tap it to open the index: Quick Notes, your recent notebooks, and sections. Tap a notebook to switch; the corner closes it again.",
                       tryIt: nil) { rect in
                    let corner = CGPoint(x: rect.maxX - 60, y: rect.minY + 10)
                    return [
                        .sketch(seed: "corner", color: graphite, width: 3) { pen in
                            pen.line(CGPoint(x: rect.minX + 300, y: rect.minY + 10), CGPoint(x: corner.x - 110, y: corner.y), width: 3)
                            pen.line(CGPoint(x: corner.x - 110, y: corner.y), CGPoint(x: corner.x, y: corner.y + 110), width: 3)
                            pen.line(CGPoint(x: corner.x, y: corner.y + 110), CGPoint(x: corner.x, y: rect.maxY), width: 3)
                            pen.poly([CGPoint(x: corner.x - 110, y: corner.y), CGPoint(x: corner.x - 110, y: corner.y + 110),
                                      CGPoint(x: corner.x, y: corner.y + 110)], closed: false, width: 2.5)
                            let card = CGRect(x: rect.minX + 40, y: rect.minY + 60, width: 420, height: rect.height - 80)
                            pen.poly([CGPoint(x: card.minX, y: card.minY), CGPoint(x: card.maxX, y: card.minY),
                                      CGPoint(x: card.maxX, y: card.maxY), CGPoint(x: card.minX, y: card.maxY)], closed: true, width: 2.5)
                            for index in 0..<4 {
                                let y = card.minY + 100 + CGFloat(index) * 54
                                guard y < card.maxY - 20 else { continue }
                                pen.line(CGPoint(x: card.minX + 30, y: y), CGPoint(x: card.minX + 140 + CGFloat((index * 53) % 160), y: y), width: 2)
                            }
                        },
                        .tap(CGPoint(x: corner.x - 50, y: corner.y + 60), fingers: 1, caption: "tap"),
                        .note("Quick Notes", CGPoint(x: rect.minX + 72, y: rect.minY + 76), size: 26, color: graphiteSoft)
                    ]
                },
                Lesson(heading: "Other ways in",
                       detail: "Swipe in from the left edge with a finger, or press Command-K on a keyboard. Search finds any notebook by name.",
                       tryIt: nil) { rect in
                    [
                        .sketch(seed: "swipe", color: graphiteSoft, width: 3) { pen in
                            pen.line(CGPoint(x: rect.minX + 10, y: rect.minY + 10), CGPoint(x: rect.minX + 10, y: rect.maxY - 10), width: 3)
                            pen.line(CGPoint(x: rect.minX + 30, y: rect.midY), CGPoint(x: rect.minX + 260, y: rect.midY), width: 3)
                            pen.arrowHead(at: CGPoint(x: rect.minX + 260, y: rect.midY), angle: 0, size: 20, width: 3)
                        },
                        .tap(CGPoint(x: rect.minX + 60, y: rect.midY), fingers: 1, caption: nil)
                    ]
                },
                Lesson(heading: "That's all of it",
                       detail: "Etch opens where you left off. This notebook stays in the index; delete it there when you're done with it.",
                       tryIt: "anything you like") { rect in
                    [.ink(words("you're set", in: rect, at: 0.5), .writing)]
                }
            ]
        )
    ]

    // MARK: Drawing

    static func renderPNG(page index: Int, scale: CGFloat = 2) -> Data? {
        guard pages.indices.contains(index) else { return nil }
        let page = pages[index]
        let bounds = CGRect(origin: .zero, size: pageSize)
        var strokes: [PKStroke] = []
        var later: [Mark] = []
        for (number, lesson) in page.lessons.enumerated() {
            let block = lessonRect(number, of: page.lessons.count)
            for mark in lesson.picture(pictureRect(in: block, hasTry: lesson.tryIt != nil)) {
                if case .ink(let marks, let role) = mark {
                    strokes += marks.map { recolored($0, role: role) }
                } else {
                    later.append(mark)
                }
            }
        }
        let inkImage = PKDrawing(strokes: strokes).lightImage(from: bounds, scale: scale)

        let format = UIGraphicsImageRendererFormat()
        format.scale = scale
        format.opaque = true
        let image = UIGraphicsImageRenderer(size: pageSize, format: format).image { context in
            let cg = context.cgContext
            PaperBackgroundView.paperColor.setFill()
            context.fill(bounds)
            drawHeader(page, number: index, in: cg)
            for (number, lesson) in page.lessons.enumerated() {
                drawLesson(lesson, block: lessonRect(number, of: page.lessons.count), in: cg)
            }
            for mark in later { draw(mark, in: cg) }
            inkImage.draw(in: bounds)
        }
        return image.pngData()
    }

    static func font(_ size: CGFloat) -> UIFont {
        UIFont(name: GraphiteFont.postScriptName, size: size) ?? UIFont.systemFont(ofSize: size)
    }

    private static func drawHeader(_ page: Page, number: Int, in context: CGContext) {
        let title = NSAttributedString(string: page.title, attributes: [.font: font(84), .foregroundColor: graphite])
        title.draw(at: CGPoint(x: margin, y: 96))
        let width = min(title.size().width + 30, pageSize.width - margin * 2)
        var pen = SketchPen(seed: "start-title-\(number)", wobble: 2)
        pen.line(CGPoint(x: margin - 6, y: 214), CGPoint(x: margin + width, y: 208), width: 3.5, roughness: 0.6)
        stroke(pen.passes, color: graphite, in: context)
        let folio = NSAttributedString(string: "\(number + 1) of \(pages.count)", attributes: [.font: font(26), .foregroundColor: faint])
        folio.draw(at: CGPoint(x: pageSize.width - margin - folio.size().width, y: 128))
        let paragraph = NSMutableParagraphStyle()
        paragraph.lineSpacing = 4
        NSAttributedString(string: page.lede, attributes: [.font: font(34), .foregroundColor: graphiteSoft, .paragraphStyle: paragraph])
            .draw(with: CGRect(x: margin, y: 248, width: pageSize.width - margin * 2, height: 170), options: .usesLineFragmentOrigin, context: nil)
    }

    private static func drawLesson(_ lesson: Lesson, block: CGRect, in context: CGContext) {
        NSAttributedString(string: lesson.heading, attributes: [.font: font(44), .foregroundColor: graphite])
            .draw(at: CGPoint(x: block.minX, y: block.minY))
        NSAttributedString(string: lesson.detail, attributes: [.font: font(28), .foregroundColor: graphiteSoft])
            .draw(with: CGRect(x: block.minX, y: block.minY + 62, width: block.width, height: 80),
                  options: [.usesLineFragmentOrigin, .truncatesLastVisibleLine], context: nil)
        guard let tryIt = lesson.tryIt else { return }
        let area = tryRect(in: block)
        var pen = SketchPen(seed: "try-\(lesson.heading)", wobble: 1.4)
        let corners = [CGPoint(x: area.minX, y: area.minY), CGPoint(x: area.maxX, y: area.minY),
                       CGPoint(x: area.maxX, y: area.maxY), CGPoint(x: area.minX, y: area.maxY), CGPoint(x: area.minX, y: area.minY)]
        // Dashed: each side is drawn in short pencil dashes, so the space reads as "here", not as a box to fill in.
        for (start, end) in zip(corners, corners.dropFirst()) {
            let length = hypot(end.x - start.x, end.y - start.y)
            let dashes = Int(length / 34)
            for dash in 0..<max(dashes, 1) where dash.isMultiple(of: 2) {
                let from = CGFloat(dash) / CGFloat(max(dashes, 1)), to = CGFloat(dash + 1) / CGFloat(max(dashes, 1))
                pen.line(CGPoint(x: start.x + (end.x - start.x) * from, y: start.y + (end.y - start.y) * from),
                         CGPoint(x: start.x + (end.x - start.x) * to, y: start.y + (end.y - start.y) * to), width: 2, roughness: 0.4)
            }
        }
        stroke(pen.passes, color: faint, in: context)
        NSAttributedString(string: "try it here", attributes: [.font: font(26), .foregroundColor: faint])
            .draw(at: CGPoint(x: area.minX + 20, y: area.minY + 12))
        NSAttributedString(string: tryIt, attributes: [.font: font(24), .foregroundColor: faint.withAlphaComponent(0.6)])
            .draw(at: CGPoint(x: area.minX + 20, y: area.maxY - 46))
    }

    private static func draw(_ mark: Mark, in context: CGContext) {
        switch mark {
        case .ink:
            break
        case .tap(let center, let fingers, let caption):
            var pen = SketchPen(seed: "tap-\(Int(center.x))-\(Int(center.y))", wobble: 1.5)
            let spacing: CGFloat = 46
            for finger in 0..<fingers {
                let x = center.x + (CGFloat(finger) - CGFloat(fingers - 1) / 2) * spacing
                pen.loop(center: CGPoint(x: x, y: center.y), rx: 17, ry: 20, turns: 1.1, width: 3)
                pen.curve([CGPoint(x: x - 26, y: center.y - 30), CGPoint(x: x, y: center.y - 42), CGPoint(x: x + 26, y: center.y - 30)], width: 1.8)
            }
            stroke(pen.passes, color: pencilRed, in: context)
            if let caption {
                let width = CGFloat(fingers) * spacing / 2 + 16
                NSAttributedString(string: caption, attributes: [.font: font(28), .foregroundColor: pencilRed])
                    .draw(at: CGPoint(x: center.x + width, y: center.y - 18))
            }
        case .sketch(let seed, let color, let width, let draw):
            var pen = SketchPen(seed: "start-\(seed)", wobble: 2)
            draw(&pen)
            stroke(pen.passes.map { pass in
                var pass = pass
                pass.width = max(pass.width, width * 0.6)
                return pass
            }, color: color, in: context)
        case .note(let text, let point, let size, let color):
            NSAttributedString(string: text, attributes: [.font: font(size), .foregroundColor: color]).draw(at: point)
        }
    }

    private static func stroke(_ passes: [SketchPass], color: UIColor, in context: CGContext) {
        context.saveGState()
        context.setLineCap(.round)
        context.setLineJoin(.round)
        for pass in passes where pass.points.count > 1 {
            context.setStrokeColor(color.withAlphaComponent(CGFloat(pass.opacity) * color.cgColor.alpha).cgColor)
            context.setLineWidth(pass.width)
            context.addLines(between: pass.points)
            context.strokePath()
        }
        context.restoreGState()
    }

    // A small sheet of paper with a few lines on it, for pictures of pages.
    static func sheet(_ pen: inout SketchPen, _ rect: CGRect) {
        pen.poly([CGPoint(x: rect.minX, y: rect.minY), CGPoint(x: rect.maxX, y: rect.minY),
                  CGPoint(x: rect.maxX, y: rect.maxY), CGPoint(x: rect.minX, y: rect.maxY)], closed: true, width: 2.5, roughness: 0.6)
        for line in 1...3 {
            let y = rect.minY + rect.height * CGFloat(line) / 4.5
            pen.line(CGPoint(x: rect.minX + 12, y: y), CGPoint(x: rect.maxX - 12 - CGFloat(line % 2) * 18, y: y), width: 1.2, roughness: 0.4)
        }
    }

    private static func recolored(_ stroke: PKStroke, role: Role) -> PKStroke {
        let color: UIColor = switch role {
        case .writing: graphite
        case .gesture: pencilBlue
        case .result: pencilRed
        }
        return PKStroke(ink: PKInk(.pencil, color: color), path: stroke.path, transform: stroke.transform, mask: stroke.mask)
    }

    // Words written on the picture's line at `at` of its height, starting `x` of the way across.
    private static func words(_ text: String, in rect: CGRect, at: CGFloat, x: CGFloat = 0.04) -> [PKStroke] {
        InkGestureSynthesizer.handwriting(text, origin: CGPoint(x: rect.minX + rect.width * x, y: rect.minY + rect.height * at), style: hand)
    }

    // The word, a loop around it, and a finger tapping inside.
    private static func circled(_ word: String, in rect: CGRect, x: CGFloat = 0.04, tapped: Bool = true) -> [Mark] {
        let strokes = words(word, in: rect, at: 0.58, x: x)
        let area = InkGestureSynthesizer.bounds(of: strokes)
        let marks: [Mark] = [
            .ink(strokes, .writing),
            .ink([InkGestureSynthesizer.loop(around: area, padding: 20, seed: UInt64(word.count))], .gesture)
        ]
        return tapped ? marks + [.tap(CGPoint(x: area.midX + 8, y: area.maxY + 72), fingers: 1, caption: "tap")] : marks
    }
}
