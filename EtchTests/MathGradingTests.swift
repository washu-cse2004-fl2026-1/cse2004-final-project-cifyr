import Testing
@testable import Etch

// The live suites' grading, always on: a grader that passes wrong answers would hide them from every live run.
struct MathGradingTests {
    @Test func gradingMatchesEquivalentFormsAndCatchesWrongOnes() {
        #expect(MathGrading.grade(["x^3/3 + C"], against: ["x^3/3"]))
        #expect(MathGrading.grade(["x e^x - e^x + C"], against: ["(x - 1)e^x"]))
        #expect(MathGrading.grade(["-3, 3"], against: ["3", "-3"]))
        #expect(MathGrading.grade(["1, y = 1, z = 4"], against: ["1", "y = 1", "z = 4"]))
        #expect(MathGrading.grade(["[1 -1]", "[-1 2]"], against: ["[1 -1]", "[-1 2]"]))
        #expect(MathGrading.grade(["1.204×10^24"], against: ["1.2044e24"]), "rounded to its last figure")
        #expect(!MathGrading.grade(["1.21×10^24"], against: ["1.2044e24"]))
        #expect(MathGrading.grade(["0.5"], against: ["1/2"]))
        #expect(!MathGrading.grade(["7a^2 + C"], against: ["196"]))
        #expect(!MathGrading.grade(["162"], against: ["486"]))
        #expect(!MathGrading.grade(["3"], against: ["3", "-3"]))
        #expect(MathGrading.grade(["21.57 N"], against: ["21.6 N"]))
        #expect(!MathGrading.grade(["21.6 J"], against: ["21.6 N"]))
        #expect(!MathGrading.grade(["2.16 N"], against: ["21.6 N"]))
        #expect(MathGrading.grade(["1.64493"], against: ["pi^2/6"]))
        #expect(!MathGrading.grade(["1.6"], against: ["pi^2/6"]))
        #expect(MathGrading.grade(["C1*cos(x) + C2*sin(x)"], against: ["A*cos(x) + B*sin(x)"]))
        #expect(!MathGrading.grade(["21.6"], against: ["21.6 N"]))
        #expect(MathGrading.unitlessMatch(["21.6"], against: ["21.6 N"]))
        #expect(!MathGrading.unitlessMatch(["22.6"], against: ["21.6 N"]))
        #expect(!MathGrading.unitlessMatch(["21.6 J"], against: ["21.6 N"]))
        #expect(!MathGrading.grade(["C1*cos(x) + C2*cos(x)"], against: ["A*cos(x) + B*sin(x)"]))
        #expect(!MathGrading.grade(["[7 5]", "[10 11]"], against: ["[7 5]", "[10 10]"]))
    }
}
