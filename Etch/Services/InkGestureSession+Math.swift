import OSLog
import PencilKit

extension InkGestureSession {
    // "12+7=": once the writer pauses after an "=" that follows writing, the "=" is marked as one to tap; tapping it
    // shows "Tap to solve" and "steps". Nothing pops up on its own. Sums are worked out on the iPad at once; a reader
    // that costs nothing per read (MathEngine.readsAhead) reads the picture ahead, and Claude is asked only at the
    // solve. That shows the answer faintly, a second tap writes it.
    func checkForEquation(_ record: InkGestureStrokeRecord, pageID: UUID, before: PKDrawing, written: PKStroke?) {
        // Most strokes aren't a bar, so the page isn't searched for the stroke before them.
        let zoom = environment.zoomScale()
        guard tools.tool == .pen, proposal == nil, InkMath.isEqualsBar(record, zoom: zoom),
              let previousStroke = newestStroke(in: before, written: written) else { return }
        let previous = cachedRecord(previousStroke)
        guard InkMath.isEqualsSign(previous, record, zoom: zoom) else {
            logger.debug("Two bars at \(Self.describe(previous.bounds), privacy: .public) and \(Self.describe(record.bounds), privacy: .public) aren't an = at zoom \(zoom)")
            return
        }
        guard let job = mathJob(equalsBars: previous, record, pageID: pageID) else { return }
        flushDeferred()
        let serial = strokeSerial
        cancelPendingMath()
        // A reader that reads ahead starts now, during the pause, rather than after it: the pause is most of a second
        // of the writer's wait. Writing on cancels it.
        if environment.prefetchesMath(), job.region != nil {
            mathJob = job
            logger.info("Reading the = at \(Self.describe(job.equals), privacy: .public) while waiting to offer it")
            startMath(allowRemote: true)
        }
        pendingEquals = job
        mathOfferTask = Task { [weak self] in
            // "2x+3=" is often the start of "2x+3=7": the offer waits for a pause, so a writer still going sees nothing.
            try? await Task.sleep(for: self?.remoteMathPause ?? .zero)
            guard let self else { return }
            if self.pendingEquals?.id == job.id { self.pendingEquals = nil }
            guard !Task.isCancelled, self.strokeSerial == serial, self.proposal == nil, self.selection == nil else {
                self.logger.debug("Writing went on after the =; not offering to solve it")
                if let early = self.mathJob, early.id == job.id, early.proposalID == nil {
                    early.task?.cancel()
                    self.mathJob = nil
                }
                return
            }
            self.offerMath(job)
        }
    }

    // The rightmost "=" in the ink, when nothing is written after it yet: "2x+3=" circled asks about that "=". "7+2=9"
    // already has its answer, so it has none. Read as words ("red" has strokes that pass for an "="), it has none.
    func circledEquals(_ selected: InkGestureSelection, text: String?) -> (InkGestureStrokeRecord, InkGestureStrokeRecord)? {
        if let text, !Self.looksLikeMath(text) { return nil }
        if let memo = circledEqualsMemo, memo.ids == selected.strokeIDs { return memo.bars }
        let zoom = environment.zoomScale()
        let strokes = environment.drawing(selected.pageID).strokes.filter { selected.strokeIDs.contains($0.id) }
        let bars = strokes.map(cachedRecord).filter { InkMath.isEqualsBar($0, zoom: zoom) }
        var equals: (first: InkGestureStrokeRecord, second: InkGestureStrokeRecord)?
        for first in bars {
            for second in bars where second.id != first.id && second.beganAt >= first.beganAt
                && InkMath.isEqualsSign(first, second, zoom: zoom, justWritten: false) {
                let right = max(first.bounds.maxX, second.bounds.maxX)
                if equals.map({ right > max($0.first.bounds.maxX, $0.second.bounds.maxX) }) ?? true { equals = (first, second) }
            }
        }
        var found = equals.map { ($0.first, $0.second) }
        if let equals {
            let sign = equals.first.bounds.union(equals.second.bounds)
            let answered = strokes.contains { stroke in
                stroke.id != equals.first.id && stroke.id != equals.second.id && stroke.renderBounds.midX > sign.maxX
            }
            if answered {
                logger.debug("The = at \(Self.describe(sign), privacy: .public) already has writing after it")
                found = nil
            }
        }
        circledEqualsMemo = (selected.strokeIDs, found)
        return found
    }

    enum SelectionAsk: Equatable {
        // Math: a tap solves it, sliding up onto Explain solves it with the steps.
        case solve
        // A question in words: a tap asks it.
        case answer
        // One circled word: a tap asks what it means (asked for after simulated first use, 2026-11-23, where people
        // looking up a word circled, held or tapped it and never wrote "define").
        case define
    }

    // What the selected (or still waiting) loop can be asked: circling never asks by itself, so the ink can still be
    // dragged; the ask waits on a scrap for a tap. Nil for ink that's neither math nor a question.
    var selectionAsk: SelectionAsk? {
        guard drag == nil, proposal?.isReading != true, let shown = selection ?? pendingSelection, !shown.strokeIDs.isEmpty,
              !shown.isArea else { return nil }
        let text = selectionText
        // "half-life of C-14?" has digits, but it's asked as a question.
        if let text, Self.isQuestion(text) { return .answer }
        if selectionLooksLikeMath || circledEquals(shown, text: text) != nil { return .solve }
        if let text, Self.isDefinableWord(text) { return .define }
        return nil
    }

    // A single word of three letters or more that isn't a command: "photosynthesis", "osmosis", "café".
    nonisolated static func isDefinableWord(_ text: String) -> Bool {
        let word = text.trimmingCharacters(in: .whitespacesAndNewlines.union(.punctuationCharacters))
        guard word.count >= 3, !word.contains(" "), word.allSatisfy({ $0.isLetter || $0 == "-" || $0 == "'" }) else { return false }
        return InkGestureSemanticParser.parse(word) == nil
    }

    // The tap (or slide onto Explain) on the selection's ask.
    func askSelection(explains: Bool = false) {
        guard let ask = selectionAsk else { return }
        adoptPendingSelection()
        guard let selected = selection else { return }
        logger.info("Asked about the selection: \(String(describing: ask), privacy: .public)\(explains ? ", with steps" : "")")
        switch ask {
        case .answer:
            askQuestion(about: selected)
        case .define:
            askQuestion(about: selected, request: .define)
        case .solve:
            if let (first, second) = circledEquals(selected, text: selected.recognizedText), let job = mathJob(equalsBars: first, second, pageID: selected.pageID) {
                logger.info("Solving the circled = at \(Self.describe(job.equals), privacy: .public)")
                trace.log("math-circled", pageID: selected.pageID, fields: ["equals": Self.describe(job.equals), "selected": "\(selected.strokeIDs.count)",
                                                                           "explains": "\(explains)"])
                endSelection()
                flushDeferred()
                cancelPendingMath()
                offerMath(job)
                if let offered = proposal, offered.mathStage == .offered { requestMath(offered, explains: explains) }
            } else {
                solveSelection(explains: explains)
            }
        }
    }

    // What the selected (or still waiting) loop read as, when the recognizer read it.
    var selectionText: String? {
        selection?.recognizedText ?? (pendingSelection != nil ? proposal?.recognizedText : nil)
    }

    // The selection bar offers Solve only for what reads as math: a digit, or a sign words don't have. "hi" doesn't.
    var selectionLooksLikeMath: Bool { selectionText.map(Self.looksLikeMath) ?? false }

    nonisolated static func looksLikeMath(_ text: String) -> Bool {
        text.contains { $0.isNumber || "=+×÷^√∫∑Σπ≤≥<>²³⁴".contains($0) }
    }

    // Plain arithmetic the device can do itself ("3+2", "12 x 7 ="), from the recognizer's reading: digits, the four
    // operations, decimal points, brackets and a trailing "=", with x only between digits as a times sign.
    nonisolated static func deviceArithmetic(_ text: String) -> InkMath.Solution? {
        let plain = text.trimmingCharacters(in: .whitespacesAndNewlines).droppingTrailingEquals
        guard plain.contains(where: \.isNumber), plain.contains(where: { "+-−×÷*/x".contains($0) }),
              plain.allSatisfy({ $0.isNumber || " +-−×÷*/().x".contains($0) }),
              plain.range(of: #"(^|[^0-9 ])\s*x|x\s*($|[^0-9 ])"#, options: .regularExpression) == nil else { return nil }
        return InkMath.solve(plain)
    }

    // The selection's Solve: the selected ink is the problem, whatever it is ("3x^2 = x + 3", "∫x dx", "12 x 7"),
    // with no "=" written after it. The answer is worked out at once and shows faintly right of the selection; a tap
    // writes it there.
    func solveSelection(explains: Bool = false) {
        guard let selection, !selection.strokeIDs.isEmpty else { return }
        let drawing = environment.drawing(selection.pageID)
        let records = drawing.strokes.filter { selection.strokeIDs.contains($0.id) }.map(cachedRecord)
        guard !records.isEmpty else { return }
        let reader = environment.mathReader()
        let text = selection.recognizedText
        let trusted = text.map { InkMath.accountsForMarks($0, strokes: records) } ?? false
        let local = trusted ? text.flatMap(Self.deviceArithmetic) : nil
        // "3 mph to kph" the circle didn't take as a command: converted here rather than sent to the reader.
        let conversion = trusted && local == nil ? text.flatMap(UnitConversion.parse) : nil
        // "1053/140 to decimal", "0.75 as a fraction": the same number in the form asked for.
        let form = trusted && local == nil && conversion == nil
            ? text.flatMap(NumberForm.requested).flatMap { NumberForm.write($0.value, as: $0.form) } : nil
        guard reader != nil || local != nil || conversion != nil || form != nil else {
            logger.notice("Solve asked for, but no math reader is set up")
            environment.showStatus("Set up math in Settings to solve this")
            return
        }
        let bounds = records.reduce(CGRect.null) { $0.union($1.bounds) }
        let heights = records.map(\.bounds.height).filter { $0 >= 4 }.sorted()
        let xHeight = MathRegion.answerXHeight(markHeight: heights.isEmpty ? 24 : heights[heights.count / 2])
        // Where an "=" would have ended: the answer starts a little right of the ink, level with its middle.
        let anchor = CGRect(x: bounds.maxX + xHeight * 0.6, y: bounds.midY, width: 0, height: 0)
        let region = MathRegion.Region(request: .circled, strokes: records, problem: records)
        var job = MathJob(pageID: selection.pageID, equals: anchor, triggers: [], local: nil, region: region, reader: reader,
                          xHeight: xHeight, bounds: bounds.union(anchor))
        // A sum is answered here at once, like "3+2=" is; nothing goes to the reader.
        if let answer = local?.answer ?? conversion?.answer ?? form.map({ "= \($0)" }) {
            logger.info("Solved the selected \(text ?? "", privacy: .public) on the iPad: \(answer, privacy: .public)")
            trace.log("math", pageID: selection.pageID, fields: ["raw": text ?? "", "answer": answer, "via": "selection"])
            job.outcome = .answer(lines: [answer], origin: CGPoint(x: anchor.minX, y: bounds.maxY), xHeight: xHeight, problem: nil,
                                  hand: environment.handwriting?.hand, problemIDs: Set(records.map(\.id)))
            // Worked out here, it has no steps a reader could add.
            job.solvedExplaining = true
        }
        logger.info("Solving \(records.count) selected strokes at \(Self.describe(bounds), privacy: .public)")
        trace.log("math-solve-selection", pageID: selection.pageID, fields: ["strokes": "\(records.count)", "bounds": Self.describe(bounds)])
        endSelection()
        flushDeferred()
        cancelPendingMath()
        offerMath(job)
        if let offered = proposal, offered.mathStage == .offered { requestMath(offered, explains: explains) }
    }

    // A waiting offer and any read under way give way to a new "=" or a solve.
    private func cancelPendingMath() {
        mathOfferTask?.cancel()
        mathOfferTask = nil
        pendingEquals = nil
        mathJob?.task?.cancel()
        mathJob = nil
    }

    // What the "=" made of these two bars asks: the writing before it, read on the iPad when it's a plain sum and by
    // the reader otherwise. nil when there's nothing before it either could read.
    func mathJob(equalsBars previous: InkGestureStrokeRecord, _ record: InkGestureStrokeRecord, pageID: UUID) -> MathJob? {
        let equals = previous.bounds.union(record.bounds)
        let line = MathRegion.lineHeight(for: equals)
        // Wide enough for a solve request's equation, which can stand several lines up and run right of the "x =".
        let around = CGRect(
            x: equals.minX - 900,
            y: equals.midY - max(200, line * 6),
            width: 900 + equals.width + line * 15,
            height: max(200, line * 6) + 200
        )
        let content = strokeRecords(in: environment.drawing(pageID), near: around).filter { $0.id != previous.id && $0.id != record.id }
        let local = InkMath.expression(leftOf: equals, in: content)
        let reader = environment.mathReader()
        let crop = MathRegion.region(leftOf: equals, equalsStrokes: [previous, record], in: content)
        let region = reader == nil ? nil : crop
        // The arithmetic reader sees one row (or a fraction) as flat text; when the problem spreads past that, or has
        // a raised mark ("2²" read as "22"), its reading would be of another problem.
        let localCoversProblem = local.map { expression in
            guard !expression.hasRaisedMarks else { return false }
            guard let crop else { return true }
            let outside = Set(crop.problem.map(\.id)).subtracting(expression.strokes.map(\.id))
            if !outside.isEmpty {
                logger.info("The flat reading leaves out \(outside.count) strokes of the \(String(describing: crop.request), privacy: .public) problem: \(crop.problem.filter { outside.contains($0.id) }.map { Self.describe($0.bounds) }.joined(separator: " "), privacy: .public)")
            }
            return crop.request == .equals && outside.isEmpty
        } ?? false
        guard localCoversProblem || region != nil else {
            logger.debug("An = was drawn with nothing written before it\(reader == nil ? " the device can read" : "")")
            return nil
        }
        return MathJob(
            pageID: pageID,
            equals: equals,
            triggers: [previous.id, record.id],
            local: localCoversProblem ? local : nil,
            region: region,
            reader: reader,
            xHeight: local.map { max(8, $0.answerLine.height / 1.4) }
                ?? region.map { MathRegion.answerXHeight(problem: $0.problem, equals: equals) } ?? 12,
            bounds: equals.union(region?.bounds ?? local?.bounds ?? equals)
        )
    }

    // A job asked for outright, like a circled question: offered and requested at once, so the answer shows when back.
    func askMath(_ job: MathJob) {
        offerMath(job)
        if let offered = proposal, offered.mathStage == .offered { requestMath(offered) }
    }

    // The "=" still in its pause before being offered, when `point` is on it (or the problem it ends).
    func pendingEquals(at point: CGPoint, pageID: UUID?) -> MathJob? {
        guard mathOfferTask != nil, let job = pendingEquals, job.pageID == pageID else { return nil }
        let padding = 24 / max(environment.zoomScale(), 0.1)
        return job.bounds.insetBy(dx: -padding, dy: -padding).contains(point) ? job : nil
    }

    // Tapped before the pause ended: offered now, with its chips, rather than after a read or a wait.
    func offerEqualsNow(_ job: MathJob) {
        logger.info("Tap on the = at \(Self.describe(job.equals), privacy: .public) before its pause; offering it now")
        mathOfferTask?.cancel()
        mathOfferTask = nil
        pendingEquals = nil
        offerMath(job)
        showMathAsk()
    }

    // The tap on an offered "=": "Tap to solve" and "steps" show at once, whatever is still being read behind them.
    func showMathAsk() {
        guard var current = proposal, current.mathStage == .offered, !current.showsMathAsk else { return }
        current.showsMathAsk = true
        proposal = current
        environment.feedback()
        logger.info("Tap on the offered =; showing Tap to solve")
        trace.log("math-ask-shown", pageID: current.pageID, fields: ["ready": mathJob?.outcome == nil ? "no" : "yes"])
    }

    // The offered "=" has its answer (or its failure) back, whether or not anyone has asked yet.
    var hasMathOutcome: Bool { mathJob?.outcome != nil }

    private func offerMath(_ job: MathJob) {
        // The read started at the "=" carries on under the offer; setProposal would cancel it.
        let early = mathJob.flatMap { $0.id == job.id ? $0 : nil }
        mathJob = nil
        if case .noAnswer(nil) = early?.outcome {
            logger.info("The = before the pause wasn't math; not offering it")
            return
        }
        let current = environment.drawing(job.pageID)
        setProposal(
            kind: .writeAnswer([], origin: CGPoint(x: job.equals.maxX + job.xHeight * 0.45, y: job.equals.midY), xHeight: job.xHeight),
            label: "Tap to solve",
            bounds: job.bounds,
            triggerStrokeIDs: job.triggers,
            selectedStrokeIDs: [],
            pageID: job.pageID,
            before: current,
            after: current,
            hidesTriggers: false
        )
        guard let proposalID = proposal?.proposal.id else { return }
        proposal?.mathStage = .offered
        var job = early ?? job
        job.proposalID = proposalID
        mathJob = job
        if job.outcome != nil {
            logger.info("Offering to solve the = at \(Self.describe(job.equals), privacy: .public); worked out before it was offered")
            return
        }
        let remoteAhead = environment.prefetchesMath()
        let ahead = job.local != nil || remoteAhead
        logger.info("Offering to solve the = at \(Self.describe(job.equals), privacy: .public)\(ahead ? "; working it out ahead of the tap" : "")")
        if ahead { startMath(allowRemote: remoteAhead) }
    }

    // The tap on an offered "=": show the answer if it's back, otherwise say it's being worked on (and start, for a
    // reader that waits to be asked).
    func requestMath(_ current: InkGestureActiveProposal, explains: Bool = false) {
        guard var job = mathJob, job.proposalID == current.proposal.id else { return }
        job.requested = true
        if explains, !job.explains {
            job.explains = true
            if let reader = environment.explainingMathReader() { job.reader = reader }
            // Read ahead without steps: asked again for them. A read still under way is redone when it lands.
            if job.outcome != nil, !job.solvedExplaining {
                logger.info("Explain asked after a read without steps; reading again for them")
                job.outcome = nil
                job.task = nil
                job.localTried = false
            }
        }
        mathJob = job
        trace.log("math-request", pageID: current.pageID, fields: ["ready": job.outcome == nil ? "no" : "yes", "explains": "\(job.explains)"])
        if let outcome = job.outcome {
            if case .noAnswer(let status) = outcome, status != nil, !job.retriedOnTap {
                // The tunnel may have been down a moment, or the first look shaky: the tap gets a fresh try.
                logger.info("The read ahead of the tap failed (\(status ?? "", privacy: .public)); trying again now it's asked")
                job.outcome = nil
                job.task = nil
                job.retriedOnTap = true
                mathJob = job
            } else {
                present(outcome)
                return
            }
        }
        var working = current
        working.mathStage = .working
        working.isReading = true
        working.label = "Working it out…"
        proposal = working
        environment.feedback()
        if job.task == nil { startMath(allowRemote: true) }
    }

    // `allowRemote` false works out only what the device can, so nothing leaves the iPad before the writer asks.
    private func startMath(allowRemote: Bool) {
        guard var job = mathJob, job.task == nil else { return }
        let started = environment.now()
        job.task = Task { [weak self] in
            guard let self else { return }
            let device = await self.solveOnDevice(job)
            let outcome = device != nil ? device : await self.solve(job, allowRemote: allowRemote)
            guard !Task.isCancelled, var finished = self.mathJob, finished.id == job.id else { return }
            if finished.explains != job.explains {
                // Explain was asked while a plain read was out: its answer has no steps, so it's read again.
                self.logger.info("Explain came during a plain read; reading again for the steps")
                finished.task = nil
                finished.localTried = false
                self.mathJob = finished
                self.startMath(allowRemote: true)
                return
            }
            if outcome == nil {
                // The sum wasn't the device's to do; the reader waits for the tap (or runs now if it already came).
                finished.task = nil
                finished.localTried = true
                self.mathJob = finished
                self.logger.info("The device couldn't do it alone; the reader waits for the tap")
                if finished.requested { self.startMath(allowRemote: true) }
                return
            }
            guard let outcome else { return }
            finished.outcome = outcome
            // A sum the device worked out has no steps to ask a reader for.
            finished.solvedExplaining = job.explains || device != nil
            self.mathJob = finished
            let elapsed = Int((self.environment.now() - started) * 1000)
            self.logger.info("Math worked out in \(elapsed) ms\(finished.requested ? "" : " ahead of a tap")")
            if finished.requested {
                self.present(outcome)
            } else if case .noAnswer(let status) = outcome, let offered = finished.proposalID, self.proposal?.proposal.id == offered {
                if status == nil {
                    // Not math at all (prose before an "="): the "=" steps back before anyone asks.
                    self.logger.info("Nothing to offer for the =; withdrawing it quietly")
                    self.clearProposal()
                } else {
                    // Withdrawing here made "Tap to solve" flash and vanish before it could be tapped (reported on
                    // the iPad when Ollama was out of reach). It stays; the tap tries again or says why.
                    self.logger.info("The read ahead of the tap found no answer (\(status ?? "", privacy: .public)); keeping the offer")
                }
            }
        }
        mathJob = job
    }

    private func present(_ outcome: MathOutcome) {
        guard var current = proposal, let job = mathJob, current.proposal.id == job.proposalID else { return }
        current.isReading = false
        switch outcome {
        case .answer(let lines, let origin, let xHeight, let problem, let lesson, let hand, let problemIDs, let work):
            if let lesson { handwritingLesson = (current.proposal.id, lesson) }
            current.mathHand = hand
            current.mathProblemIDs = problemIDs
            current.mathWork = work
            current.proposal = InkGestureProposal(
                id: current.proposal.id,
                kind: .writeAnswer(lines, origin: origin, xHeight: xHeight),
                bounds: current.proposal.bounds,
                triggerStrokeIDs: current.proposal.triggerStrokeIDs
            )
            current.mathStage = .ready
            current.ghost = MathAnswerWriter.paths(lines: lines, origin: origin, xHeight: xHeight, hand: hand) + (work?.paths(hand: hand) ?? [])
            current.label = Self.answerLabel(lines, problem: problem, steps: work?.lines.count ?? 0)
            proposal = current
            reach(.answerShown)
        case .noAnswer(let status):
            let reason = status ?? "Not math I can read"
            current.mathStage = .failed(reason)
            current.label = reason
            proposal = current
            let proposalID = current.proposal.id
            Task { [weak self] in
                try? await Task.sleep(for: .seconds(2.5))
                guard let self, self.proposal?.proposal.id == proposalID, case .failed = self.proposal?.mathStage else { return }
                self.clearProposal()
            }
        }
        environment.feedback()
    }

    // A sum the device can read and work out itself; nil when it can't.
    private func solveOnDevice(_ job: MathJob) async -> MathOutcome? {
        if let local = job.local, !job.localTried {
            let drawing = environment.drawing(job.pageID)
            let reading = await InkMath.read(local, in: drawing, with: recognizer)
            let answer: String, lesson: MathLesson?
            if let solution = reading.solution {
                logger.info("Read \(reading.raw, privacy: .public) as \(solution.expression, privacy: .public) = \(solution.answer, privacy: .public)")
                trace.log("math", pageID: job.pageID, fields: ["raw": reading.raw, "answer": solution.answer])
                answer = solution.answer
                lesson = local.bar == nil ? MathLesson(strokeIDs: Set(local.numerator.map(\.id)), text: reading.raw) : nil
            } else if local.bar == nil, let conversion = UnitConversion.parse(reading.raw),
                      InkMath.accountsForMarks(reading.raw, strokes: local.numerator) {
                answer = "\(conversion.result) \(conversion.to)"
                lesson = nil
                logger.info("Read \(reading.raw, privacy: .public) as a unit conversion: \(conversion.summary, privacy: .public)")
                trace.log("math", pageID: job.pageID, fields: ["raw": reading.raw, "answer": answer, "via": "conversion"])
            } else if local.bar == nil, let asked = NumberForm.requested(in: reading.raw), let written = NumberForm.write(asked.value, as: asked.form),
                      InkMath.accountsForMarks(reading.raw, strokes: local.numerator) {
                answer = written
                lesson = nil
                logger.info("Read \(reading.raw, privacy: .public) as a request for a \(asked.form.rawValue, privacy: .public): \(answer, privacy: .public)")
                trace.log("math", pageID: job.pageID, fields: ["raw": reading.raw, "answer": answer, "via": "number form"])
            } else {
                logger.info("Read \(reading.raw, privacy: .public) before the =; no arithmetic answer: \(reading.outcome, privacy: .public)")
                trace.log("math", pageID: job.pageID, fields: ["raw": reading.raw, "outcome": reading.outcome])
                return nil
            }
            return .answer(lines: [answer], origin: CGPoint(x: job.equals.maxX + job.xHeight * 0.45, y: local.answerLine.maxY),
                           xHeight: job.xHeight, problem: nil, lesson: lesson, hand: environment.handwriting?.hand,
                           problemIDs: Set(local.strokes.map(\.id)))
        }
        return nil
    }

    // The picture goes to the reader and the answer has to pass MathVerifier. nil when the reader isn't allowed yet.
    private func solve(_ job: MathJob, allowRemote: Bool) async -> MathOutcome? {
        // Nothing could ever read it: no status, so the "=" steps back quietly instead of waiting to be tapped.
        guard let region = job.region, let reader = job.reader else { return .noAnswer(status: nil) }
        guard allowRemote else { return nil }
        let drawing = environment.drawing(job.pageID)
        let ids = Set(region.strokes.map(\.id))
        let strokes = drawing.strokes.filter { ids.contains($0.id) }
        let trace = trace
        let pageID = job.pageID
        let secondLook = environment.mathSecondLook()
        let recognizer = recognizer
        let deadline = mathSolveDeadline
        let solved: MathSolver.Result? = await withTaskGroup(of: MathSolver.Result?.self) { group in
            group.addTask {
                await MathSolver.solve(
                    strokes: strokes,
                    region: region,
                    reader: reader,
                    secondLook: secondLook,
                    transcribe: { strokes in
                        await recognizer.recognizedText(drawing: PKDrawing(strokes: strokes), strokeIDs: Set(strokes.map(\.id)))
                    },
                    note: { event, fields in trace.log(event, pageID: pageID, fields: fields) }
                )
            }
            group.addTask {
                try? await Task.sleep(for: deadline)
                return nil
            }
            let first = await group.next() ?? nil
            group.cancelAll()
            return first
        }
        guard let result = solved else {
            guard !Task.isCancelled else { return .noAnswer(status: nil) }
            logger.error("Working out the math took over \(deadline, privacy: .public); stopped it")
            trace.log("math", pageID: pageID, fields: ["outcome": "deadline"])
            return .noAnswer(status: "That took too long to work out")
        }
        switch result {
        case .answer(let lines, let reading):
            let hand = environment.handwriting?.hand
            environment.learner?.saw(reading.skills ?? [])
            let frame = MathAnswerWriter.frame(lines: lines, origin: .zero, xHeight: job.xHeight, hand: hand)
            // The answer block starts just right of the "=" and centres on it, so a matrix stands level with the problem.
            // A circled question's answer reads as a reply instead: under it, from its left edge.
            var origin = region.request.asksInWords
                ? CGPoint(x: job.equals.minX - frame.minX, y: job.equals.minY - frame.minY)
                : CGPoint(x: job.equals.maxX + job.xHeight * 0.45 - frame.minX, y: job.equals.midY - frame.midY)
            // An "=" near the sheet's right edge: the answer goes under the problem, from its left edge, instead of
            // running off the page where it can't be seen or erased.
            if !region.request.asksInWords, let page = environment.pageBounds(job.pageID),
               origin.x + frame.maxX > page.maxX - job.xHeight {
                let problem = region.problem.reduce(job.equals) { $0.union($1.bounds) }
                // From the problem's left edge, or further left when even that leaves too little room.
                let left = min(problem.minX, page.maxX - job.xHeight - frame.width)
                origin = CGPoint(x: max(left, page.minX + job.xHeight) - frame.minX,
                                 y: problem.maxY + job.xHeight * 0.8 - frame.minY)
                logger.info("The answer would pass the sheet's edge at \(page.maxX); writing it under the problem")
            }
            let work = job.explains
                ? workLayout(for: reading, region: region, answer: frame.offsetBy(dx: origin.x, dy: origin.y), xHeight: job.xHeight,
                             hand: hand, drawing: drawing, triggers: job.triggers, pageID: job.pageID)
                : nil
            // Only kinds whose plain text is exactly what's written: "∫", "d/dx" and limits add marks the page doesn't have,
            // and after "x =" the problem's strokes are the letter, not the equation the text spells.
            let lessonText = region.request == .equals && [.arithmetic, .evaluate, .simplify].contains(reading.kind) ? reading.plainProblem : nil
            let lesson = lessonText.map { MathLesson(strokeIDs: Set(region.problem.map(\.id)), text: $0) }
            return .answer(lines: lines, origin: origin, xHeight: job.xHeight, problem: reading.plainProblem, lesson: lesson,
                           hand: hand, problemIDs: Set(region.strokes.map(\.id)).subtracting(job.triggers), work: work)
        case .noAnswer(let status, _):
            return .noAnswer(status: status)
        }
    }

    // Names the problem as it was read, so a misreading shows before the tap writes anything; the answer itself is
    // already showing faintly on the page.
    static func answerLabel(_ lines: [String], problem: String?, steps: Int = 0) -> String {
        let write = steps > 0 ? "tap to write with steps" : "tap to write"
        guard var problem, !problem.isEmpty else { return write.prefix(1).uppercased() + write.dropFirst() }
        if problem.count > 30 { problem = String(problem.prefix(28)).trimmingCharacters(in: .whitespaces) + "…" }
        return "Read \(problem) · \(write)"
    }
}
