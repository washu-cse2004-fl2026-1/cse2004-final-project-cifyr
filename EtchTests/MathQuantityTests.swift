import Foundation
import Testing
@testable import Etch

private func quantity(_ expression: String, _ answer: String, display: String? = nil) -> MathReading {
    MathReading(readable: true, kind: .quantity, latex: "", variable: nil, expression: expression, equation: nil, lower: nil,
                upper: nil, matrixOperation: nil, matrices: nil,
                answer: .init(displayLines: [display ?? answer], values: [answer], expression: nil, matrix: nil))
}

private func isRejected(_ verdict: MathVerifier.Verdict) -> Bool {
    if case .rejected = verdict { return true }
    return false
}

private func isUnverifiable(_ verdict: MathVerifier.Verdict) -> Bool {
    if case .unverifiable = verdict { return true }
    return false
}

struct MathQuantityTests {
    private let coulomb = "(8.99e9 N*m^2/C^2)*(2e-6 C)*(3e-6 C)/(0.05 m)^2"

    @Test func preparingMarksUnitsAndNumbers() throws {
        #expect(try MathQuantity.prepare("2.16 × 10^-5 C") == "2.16e-5 QQC")
        #expect(try MathQuantity.prepare("5m + 2 cm") == "5QQm + 2 QQcm")
        #expect(try MathQuantity.prepare("2e-6 C") == "2e-6 QQC")
        #expect(try MathQuantity.prepare("3 μC / 2 Ω") == "3 QQuC /(2 QQohm)", "the unit sticks to its number before / does")
        #expect(try MathQuantity.prepare("molar_mass(H2O)") == "(18.015 QQg/QQmol)")
        #expect(try MathQuantity.prepare("k_e*q_e") == "QQk_e*QQq_e")
        #expect(throws: QuantityError.self) { _ = try MathQuantity.prepare("molar_mass(Xx2)") }
    }

    @Test func molarMasses() {
        #expect(MathQuantity.molarMass("H2SO4") == 98.072)
        #expect(MathQuantity.molarMass("Ca(OH)2") == 74.092)
        #expect(MathQuantity.molarMass("NaCl") == 58.44)
        #expect(abs((MathQuantity.molarMass("CuSO4·5H2O") ?? 0) - 249.677) < 0.002)
        #expect(MathQuantity.molarMass("Xx") == nil)
        #expect(MathQuantity.molarMass("H2(SO4") == nil)
    }

    @Test func evaluationTracksDimensions() throws {
        let force = try MathQuantity.evaluate(coulomb)
        #expect(abs(force.value - 21.576) < 1e-9)
        #expect(force.dimension == Quantity.Dimension(kg: 1, m: 1, s: -2))
        #expect(try MathQuantity.evaluate("(12 V)/(4 ohm)").dimension == Quantity.Dimension(A: 1))
        // Gemini's readings on 2026-11-20, without the brackets.
        let current = try MathQuantity.evaluate("12 V/4 ohm")
        #expect(current.dimension == Quantity.Dimension(A: 1) && abs(current.value - 3) < 1e-12)
        let molarity = try MathQuantity.evaluate("0.5 mol/2 L"), bracketed = try MathQuantity.evaluate("(0.5 mol)/(2 L)")
        #expect(abs(molarity.value - bracketed.value) < 1e-9 && molarity.dimension == bracketed.dimension)
        let starred = try MathQuantity.evaluate("0.5*mol/2*L")
        #expect(abs(starred.value - bracketed.value) < 1e-9 && starred.dimension == bracketed.dimension)
        #expect(try MathQuantity.prepare("9.8 m/s^2") == "9.8 QQm/QQs^2", "a unit over a unit stays as it is")
        #expect(try MathQuantity.prepare("1/2 (2 kg)") == "1/2 (2 QQkg)")
        #expect(throws: QuantityError.self) { _ = try MathQuantity.evaluate("(2 m) + (3 s)") }
        #expect(throws: QuantityError.self) { _ = try MathQuantity.evaluate("log(2 m)") }
        #expect(throws: QuantityError.self) { _ = try MathQuantity.evaluate("2 furlong") }
    }

    @Test func significantFiguresAndFormatting() {
        #expect(MathQuantity.significantFigures(of: "(8.99e9 N)(2.0e-6 C)") == 2)
        #expect(MathQuantity.significantFigures(of: "12 V / 4 ohm") == 3)
        #expect(MathQuantity.format(21.576, figures: 3) == "21.6")
        #expect(MathQuantity.format(0.000720, figures: 3) == "7.20e-4")
        #expect(MathQuantity.format(1.0, figures: 3) == "1.00")
        #expect(MathQuantity.format(123456789, figures: 3) == "1.23e8")
        #expect(SignificantNumber("0.050")?.figures == 2)
        #expect(SignificantNumber("2.16e-5")?.halfUnit == 0.5e-7)
        #expect(MathQuantity.unit(of: "98.08 g/mol") == "g/mol")
        #expect(MathQuantity.unit(of: "3") == nil)
    }

    @Test(arguments: [
        ("(8.99e9 N*m^2/C^2)*(2e-6 C)*(3e-6 C)/(0.05 m)^2", "21.6 N"),
        ("k_e*(2 uC)*(3 uC)/(5 cm)^2", "21.6 N"),
        ("(5 km)/(2 h)", "2.5 km/h"),
        ("(5 km)/(2 h)", "0.694 m/s"),
        ("molar_mass(H2SO4)", "98.08 g/mol"),
        ("molar_mass(H2SO4)", "98.1 g/mol"),
        ("(1 atm)*(22.4 L)/((0.08206 L*atm/(mol*K))*(273 K))", "1.00 mol"),
        ("(1 atm)*(22.4 L)/(R*(273 K))", "1.00 mol"),
        ("(12 V)/(4 ohm)", "3 A"),
        ("(10 kohm)*(100 uF)", "1.0 s"),
        ("-log(0.001)", "3"),
        ("0.5*(10 uF)*(12 V)^2", "7.2e-4 J"),
        ("(36 g)/molar_mass(H2O)", "2.00 mol"),
        ("(2.0 mol)/(0.50 L)", "4.0 M"),
    ])
    func rightAnswersWithUnitsVerify(expression: String, answer: String) {
        let verdict = MathVerifier.verify(quantity(expression, answer))
        #expect(verdict == .verified(display: [answer]), "\(expression) = \(answer): \(verdict)")
    }

    @Test(arguments: [
        ("(8.99e9 N*m^2/C^2)*(2e-6 C)*(3e-6 C)/(0.05 m)^2", "21.4 N"),
        ("(8.99e9 N*m^2/C^2)*(2e-6 C)*(3e-6 C)/(0.05 m)^2", "21.6 J"),
        ("(8.99e9 N*m^2/C^2)*(2e-6 C)*(3e-6 C)/(0.05 m)^2", "2.16 N"),
        ("molar_mass(H2SO4)", "96 g/mol"),
        ("(12 V)/(4 ohm)", "3 V"),
        ("(5 km)/(2 h)", "2.5 m/s"),
    ])
    func wrongAnswersOrUnitsAreRejected(expression: String, answer: String) {
        #expect(isRejected(MathVerifier.verify(quantity(expression, answer))), "\(expression) = \(answer)")
    }

    @Test func displayMustMatchTheAnswer() {
        #expect(isRejected(MathVerifier.verify(quantity(coulomb, "21.6 N", display: "21.7 N"))))
        #expect(isRejected(MathVerifier.verify(quantity(coulomb, "21.6 N", display: "21.6"))), "the unit is part of the answer")
    }

    @Test func problemsWhoseUnitsDontCombineAreUnverifiable() {
        #expect(isUnverifiable(MathVerifier.verify(quantity("(2 m) + (3 s)", "5 m"))))
        #expect(isUnverifiable(MathVerifier.verify(quantity("2 furlong", "2 furlong"))))
    }

    @Test func theDeviceRecomputesInTheReadersUnit() {
        let slipped = quantity(coulomb, "2.16 N")
        #expect(MathVerifier.verify(slipped.recomputingOnDevice()) == .verified(display: ["21.6 N"]))
        let speed = quantity("(5 km)/(2 h)", "3 km/h")
        let recomputed = speed.recomputingOnDevice()
        #expect(MathVerifier.verify(recomputed) == .verified(display: ["2.50 km/h"]), "\(String(describing: recomputed.answer)) \(MathVerifier.verify(recomputed))")
        let energy = quantity("0.5*(10 uF)*(12 V)^2", "7 J")
        #expect(MathVerifier.verify(energy.recomputingOnDevice()) == .verified(display: ["7.20e-4 J"]))
        let noUnit = quantity("(12 V)/(4 ohm)", "4")
        #expect(MathVerifier.verify(noUnit.recomputingOnDevice()) == .verified(display: ["3.00 A"]), "a standard unit when the reader's doesn't fit")
    }

    @Test func chemistryAskedInWordsBecomesTheDevicesCalls() {
        #expect(MathQuantity.phrase("pH of 0.001 M HCl =") == "pH(0.001)")
        #expect(MathQuantity.phrase("pOH\\ of\\ 0.00001\\ M\\ NaOH") == "pOH(0.00001)")
        #expect(MathQuantity.phrase("pH of 0.01 M NaOH") == "14 - pOH(0.01)")
        #expect(MathQuantity.phrase("pH of 0.1 M H2SO4") == nil, "two protons: the concentration isn't [H+]")
        #expect(MathQuantity.phrase("pH of 1e-8 M HCl") == nil, "water's own ions set the pH there")
        #expect(MathQuantity.phrase("pH of 3") == nil, "may say the pH is 3")
        #expect(MathQuantity.phrase("pH of 0.01 M") == "pH(0.01)")
        #expect(MathQuantity.phrase("molar mass of C_6H_{12}O_6 =") == "molar_mass(C6H12O6)")
        #expect(MathQuantity.phrase("2 mol of NaCl in g") == "(2 mol)*molar_mass(NaCl)")
        #expect(MathQuantity.phrase("molar mass of Xq") == nil)
        #expect(MathQuantity.phrase("3 + 4") == nil)
    }

}
