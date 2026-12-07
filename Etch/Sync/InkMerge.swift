import Foundation
import OSLog
import PencilKit

// Pages merge stroke by stroke, since two people (or one person's iPad and phone) write on them at once: every stroke
// either side added is kept, and a stroke either side erased since the last sync goes on both. Only a sync engine made
// without mergesAllInk still keeps an unshared page's two sides whole as a conflicted copy. PKStroke ids last through
// saving and syncing; a moved stroke gets a new one.
enum InkMerge {
    private static let logger = Logger(subsystem: "com.cadenwarren.etch", category: "ink-merge")

    // What a stroke looks like, cheaply: a pixel eraser keeps the id and changes the mask, and a move changes the
    // transform, so both show as an edit.
    static func fingerprint(_ stroke: PKStroke) -> String {
        let t = stroke.transform
        let mask = stroke.mask.map { path -> String in
            let b = path.bounds
            return "\(Int(b.minX * 4)),\(Int(b.minY * 4)),\(Int(b.width * 4)),\(Int(b.height * 4))"
        } ?? "-"
        let first = stroke.path.first?.location ?? .zero
        return "\(stroke.path.count)|\(Int(first.x * 4)),\(Int(first.y * 4))|\(t.a),\(t.b),\(t.c),\(t.d),\(Int(t.tx * 4)),\(Int(t.ty * 4))|\(mask)"
    }

    static func fingerprints(of drawing: PKDrawing) -> [String: String] {
        Dictionary(drawing.strokes.map { ($0.id.uuidString, fingerprint($0)) }, uniquingKeysWith: { first, _ in first })
    }

    static func fingerprints(of data: Data) -> [String: String]? {
        (try? PKDrawing(data: data)).map(fingerprints(of:))
    }

    // `base`: the strokes both sides had at the last sync, nil when unknown (then nothing counts as erased).
    static func merge(base: [String: String]?, local: PKDrawing, remote: PKDrawing) -> PKDrawing {
        let base = base ?? [:]
        let localByID = Dictionary(local.strokes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let remoteByID = Dictionary(remote.strokes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        func changed(_ stroke: PKStroke) -> Bool { base[stroke.id.uuidString] != fingerprint(stroke) }

        var kept: [UUID: PKStroke] = [:]
        var erased = 0
        for (id, mine) in localByID {
            if let theirs = remoteByID[id] {
                // Both have it: whichever side changed it wins, this side when both did.
                kept[id] = !changed(mine) && changed(theirs) ? theirs : mine
            } else if base[id.uuidString] == nil || changed(mine) {
                kept[id] = mine
            } else {
                erased += 1
            }
        }
        for (id, theirs) in remoteByID where localByID[id] == nil {
            if base[id.uuidString] == nil || changed(theirs) {
                kept[id] = theirs
            } else {
                erased += 1
            }
        }

        // This side's order, with the other side's new strokes after the stroke they followed there.
        var order = local.strokes.map(\.id).filter { kept[$0] != nil }
        var placed = Set(order)
        let remoteOrder = remote.strokes.map(\.id)
        for (index, id) in remoteOrder.enumerated() where kept[id] != nil && !placed.contains(id) {
            let anchor = remoteOrder[..<index].last { placed.contains($0) }
            let position = anchor.flatMap { order.firstIndex(of: $0) }.map { $0 + 1 } ?? order.count
            order.insert(id, at: position)
            placed.insert(id)
        }
        let merged = PKDrawing(strokes: order.compactMap { kept[$0] })
        logger.info("Merged shared ink: \(local.strokes.count) here, \(remote.strokes.count) there, \(merged.strokes.count) kept, \(erased) erased on one side")
        return merged
    }

    // Every stroke of `extra` that `current` lacks, after the stroke it followed in `extra`; a stroke both hold keeps
    // `current`'s version. Nothing is taken away.
    static func adding(_ extra: PKDrawing, to current: PKDrawing) -> PKDrawing {
        var strokes = current.strokes
        var present = Set(strokes.map(\.id))
        let order = extra.strokes.map(\.id)
        for (index, stroke) in extra.strokes.enumerated() where !present.contains(stroke.id) {
            let anchor = order[..<index].last { present.contains($0) }
            let position = anchor.flatMap { anchor in strokes.firstIndex { $0.id == anchor } }.map { $0 + 1 } ?? strokes.count
            strokes.insert(stroke, at: position)
            present.insert(stroke.id)
        }
        if strokes.count != current.strokes.count {
            logger.info("Added \(strokes.count - current.strokes.count) strokes from a set-aside write")
        }
        return PKDrawing(strokes: strokes)
    }

    // `drawing` with strokes erased by id, and added ones put in (a stroke already there is replaced).
    static func applying(added: [PKStroke], erased: [UUID], to drawing: PKDrawing) -> PKDrawing {
        var strokes = drawing.strokes
        let gone = Set(erased)
        strokes.removeAll { gone.contains($0.id) }
        for stroke in added {
            if let index = strokes.firstIndex(where: { $0.id == stroke.id }) {
                strokes[index] = stroke
            } else {
                strokes.append(stroke)
            }
        }
        return PKDrawing(strokes: strokes)
    }

    // What changed from one drawing to the next: strokes new or redrawn (by fingerprint), and ids gone.
    static func delta(from before: PKDrawing, to after: PKDrawing) -> (added: [PKStroke], erased: [UUID]) {
        let was = fingerprints(of: before)
        let now = fingerprints(of: after)
        let added = after.strokes.filter { was[$0.id.uuidString] != now[$0.id.uuidString] }
        let erased = before.strokes.map(\.id).filter { now[$0.uuidString] == nil }
        return (added, erased)
    }

    // Undo and redo on a shared page put back only what the step changed, so strokes the other person wrote since stay.
    // `target` is what the step goes back (or forward) to, `source` what it left.
    static func replay(to target: PKDrawing, from source: PKDrawing, onto current: PKDrawing) -> PKDrawing {
        let targetByID = Dictionary(target.strokes.map { ($0.id, $0) }, uniquingKeysWith: { first, _ in first })
        let sourceIDs = Set(source.strokes.map(\.id))
        let dropped = sourceIDs.subtracting(targetByID.keys)
        var strokes = current.strokes.filter { !dropped.contains($0.id) }.map { stroke in
            sourceIDs.contains(stroke.id) ? (targetByID[stroke.id] ?? stroke) : stroke
        }
        var present = Set(strokes.map(\.id))
        let targetOrder = target.strokes.map(\.id)
        for (index, id) in targetOrder.enumerated() where !present.contains(id) {
            guard let stroke = targetByID[id] else { continue }
            let anchor = targetOrder[..<index].last { present.contains($0) }
            let position = anchor.flatMap { anchor in strokes.firstIndex { $0.id == anchor } }.map { $0 + 1 } ?? 0
            strokes.insert(stroke, at: position)
            present.insert(id)
        }
        return PKDrawing(strokes: strokes)
    }
}
