import PencilKit
import Testing
@testable import Etch

// MathWritingSamples, always on: every sample converts, every label has an answer to grade against, the grader tells
// right from wrong, and MathRegion crops each sample whole from its "=". MathHandwritingLiveTests reads them.
@MainActor
struct MathHandwritingBenchmarkTests {
    @Test func fixtureLoadsWithLicenseAndSamples() throws {
        let fixture = try #require(MathWritingSamples.fixture)
        print("ETCH-BENCH fixture: \(fixture.dataset); \(fixture.license); \(fixture.samples.count) samples")
        #expect(fixture.license.contains("CC BY-NC-SA"))
        #expect(fixture.attribution.contains("Google"))
        #expect(fixture.samples.count >= 50)
        #expect(Set(fixture.samples.map(\.category)).count >= 8)
    }

    @Test func everyLabelHasAComputableExpectedAnswer() throws {
        let fixture = try #require(MathWritingSamples.fixture)
        for sample in fixture.samples {
            if case .unknown = MathWritingSamples.expected(for: sample) {
                print("ETCH-BENCH NO-EXPECTED \(sample.id) [\(sample.category)] \(sample.label)")
                Issue.record("no expected answer for \(sample.id) [\(sample.category)] \(sample.label)")
            }
        }
    }

    @Test func gradingTellsRightFromWrong() throws {
        func sample(_ category: String, _ label: String) -> MathWritingSamples.Sample {
            MathWritingSamples.Sample(id: "t", split: "t", category: category, label: label, strokes: [])
        }
        #expect(MathWritingSamples.grade(["27/4"], against: MathWritingSamples.expected(for: sample("arithmetic", #"\frac{3}{4}\cdot9"#))) == .right)
        #expect(MathWritingSamples.grade(["28/4"], against: MathWritingSamples.expected(for: sample("arithmetic", #"\frac{3}{4}\cdot9"#))) != .right)
        #expect(MathWritingSamples.grade(["2828.43"], against: MathWritingSamples.expected(for: sample("root", #"2000\sqrt{2}"#))) == .right)
        #expect(MathWritingSamples.grade(["2828.5"], against: MathWritingSamples.expected(for: sample("root", #"2000\sqrt{2}"#))) != .right)
        #expect(MathWritingSamples.grade(["2 sqrt(2)"], against: MathWritingSamples.expected(for: sample("root", #"\sqrt{8}"#))) == .right)
        #expect(MathWritingSamples.grade(["625/3"], against: MathWritingSamples.expected(for: sample("definite-integral", #"\int_{2}^{5}x^{2}dx"#))) == .wrong("expected 39"))
        #expect(MathWritingSamples.grade(["39"], against: MathWritingSamples.expected(for: sample("definite-integral", #"\int_{2}^{5}x^{2}dx"#))) == .right)
        #expect(MathWritingSamples.grade(["x^4/4 + 4x + C"], against: MathWritingSamples.expected(for: sample("indefinite-integral", #"\int x^{3}+4dx"#))) == .right)
        #expect(MathWritingSamples.grade(["x^4/4 + C"], against: MathWritingSamples.expected(for: sample("indefinite-integral", #"\int x^{3}+4dx"#))) != .right)
        #expect(MathWritingSamples.grade(["2x cos(x^2)"], against: MathWritingSamples.expected(for: sample("derivative", #"\frac{d}{dx}(sin(x^{2}))"#))) == .right)
        #expect(MathWritingSamples.grade(["cos(x^2)"], against: MathWritingSamples.expected(for: sample("derivative", #"\frac{d}{dx}(sin(x^{2}))"#))) != .right)
        #expect(MathWritingSamples.grade(["0"], against: MathWritingSamples.expected(for: sample("derivative", #"\frac{d}{dx}7"#))) == .right)
        #expect(MathWritingSamples.grade(["200"], against: MathWritingSamples.expected(for: sample("sum", #"\sum_{n=6}^{9}35+2n"#))) == .right)
        #expect(MathWritingSamples.grade(["8/3"], against: MathWritingSamples.expected(for: sample("equation", "8=3x"))) == .right)
        #expect(MathWritingSamples.grade(["x = 8/3"], against: MathWritingSamples.expected(for: sample("equation", "8=3x"))) == .right)
        #expect(MathWritingSamples.grade(["3"], against: MathWritingSamples.expected(for: sample("equation", "8=3x"))) != .right)
        #expect(MathWritingSamples.grade(["12"], against: MathWritingSamples.expected(for: sample("equation", "0=x-12"))) == .right)
    }

    // Crop misses found so far in MathRegion (kept so a fix or a regression shows up as a changed set). Causes:
    //  a) the "d" before a final "x" sits above the "=" row's centre, so "x" alone reads as "x =" (solve-for or no region)
    //  b) gaps over max(48, 1.2 lines) split wide-spaced writing
    //  c) limits or a numerator more than 0.8 lines above or below their sign or bar are left out
    //  d) an integral sign and its limits are not joined to an integrand that starts far right of the upper limit
    //  e) a fraction bar much shorter than its numerator and denominator leaves no seed on the "=" line
    static let knownCropMisses: Set<String> = []

    @Test func everySampleConvertsAndIsCroppedWhole() throws {
        let fixture = try #require(MathWritingSamples.fixture)
        var misses: [String] = []
        for sample in fixture.samples {
            let (ink, all) = MathWritingSamples.page(for: sample)
            #expect(ink.count == sample.strokes.count, "\(sample.id): \(sample.strokes.count - ink.count) strokes did not convert")
            #expect(ink.allSatisfy { $0.path.count >= 2 && $0.renderBounds.width.isFinite && $0.renderBounds.height.isFinite }, "\(sample.id): a stroke has no extent")
            let records = all.map(InkGestureSession.record(for:))
            guard let region = EqualsFixture.region(of: records) else {
                misses.append(sample.id)
                print("ETCH-BENCH CROP-MISS \(sample.id) [\(sample.category)] \(sample.label): no region found")
                continue
            }
            let taken = Set(region.strokes.map(\.id))
            let missing = records.filter { !taken.contains($0.id) }
            let expectedRequest: MathRegion.Region.Request = sample.isEquation ? .solveFor : .equals
            if !missing.isEmpty || region.request != expectedRequest {
                misses.append(sample.id)
                let box = missing.reduce(CGRect.null) { $0.union($1.bounds) }
                let ink = ink.renderBounds
                print("ETCH-BENCH CROP-MISS \(sample.id) [\(sample.category)] \(sample.label): \(missing.count) of \(records.count) strokes outside the crop, request \(region.request), missing at x \(Int(box.minX - ink.minX))...\(Int(box.maxX - ink.minX)) y \(Int(box.minY - ink.minY))...\(Int(box.maxY - ink.minY)) of an ink \(Int(ink.width))x\(Int(ink.height)) pt")
            }
        }
        print("ETCH-BENCH crop: \(fixture.samples.count - misses.count) whole, \(misses.count) missed \(misses)")
        #expect(Set(misses) == Self.knownCropMisses, "crop misses changed: now \(misses.sorted())")
    }
}
