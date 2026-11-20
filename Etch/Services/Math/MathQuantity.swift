import Foundation

// Physics and chemistry with units: "(8.99e9 N*m^2/C^2)(2e-6 C)(3e-6 C)/(0.05 m)^2" evaluates to 21.6 N. Each unit or
// constant becomes a number in SI with its dimension (powers of kg, m, s, A, K, mol), and every sum must add like with
// like, so a misread unit shows up as a dimension error instead of a plausible wrong number.
struct Quantity: Equatable, Sendable {
    // Exponents of kg, m, s, A, K, mol.
    struct Dimension: Equatable, Sendable, CustomStringConvertible {
        var exponents: [Double]

        static let none = Dimension(exponents: [0, 0, 0, 0, 0, 0])
        static let names = ["kg", "m", "s", "A", "K", "mol"]

        init(exponents: [Double]) {
            self.exponents = exponents
        }

        init(kg: Double = 0, m: Double = 0, s: Double = 0, A: Double = 0, K: Double = 0, mol: Double = 0) {
            exponents = [kg, m, s, A, K, mol]
        }

        var isNone: Bool { exponents.allSatisfy { abs($0) < 1e-9 } }

        func matches(_ other: Dimension) -> Bool { zip(exponents, other.exponents).allSatisfy { abs($0 - $1) < 1e-9 } }

        static func * (a: Dimension, b: Dimension) -> Dimension { Dimension(exponents: zip(a.exponents, b.exponents).map(+)) }
        static func / (a: Dimension, b: Dimension) -> Dimension { Dimension(exponents: zip(a.exponents, b.exponents).map(-)) }
        func raised(to power: Double) -> Dimension { Dimension(exponents: exponents.map { $0 * power }) }

        var description: String {
            let parts = zip(Self.names, exponents).filter { abs($1) > 1e-9 }.map { name, power in
                power == 1 ? name : "\(name)^\(power == power.rounded() ? String(Int(power)) : String(power))"
            }
            return parts.isEmpty ? "no unit" : parts.joined(separator: "*")
        }
    }

    let value: Double
    let dimension: Dimension
}

enum QuantityError: Error, Equatable, CustomStringConvertible {
    case mismatch(String)
    case unknown(String)
    case unsupported(String)

    var description: String {
        switch self {
        case .mismatch(let detail): "the units don't combine: \(detail)"
        case .unknown(let name): "\"\(name)\" isn't a unit or constant the device knows"
        case .unsupported(let detail): detail
        }
    }
}

enum MathQuantity {
    private static let kg = Quantity.Dimension(kg: 1), m = Quantity.Dimension(m: 1), s = Quantity.Dimension(s: 1)
    private static let amp = Quantity.Dimension(A: 1), kelvin = Quantity.Dimension(K: 1), mole = Quantity.Dimension(mol: 1)
    private static let newton = Quantity.Dimension(kg: 1, m: 1, s: -2)
    private static let joule = Quantity.Dimension(kg: 1, m: 2, s: -2)
    private static let watt = Quantity.Dimension(kg: 1, m: 2, s: -3)
    private static let pascal = Quantity.Dimension(kg: 1, m: -1, s: -2)
    private static let coulomb = Quantity.Dimension(s: 1, A: 1)
    private static let volt = Quantity.Dimension(kg: 1, m: 2, s: -3, A: -1)
    private static let ohm = Quantity.Dimension(kg: 1, m: 2, s: -3, A: -2)
    private static let farad = Quantity.Dimension(kg: -1, m: -2, s: 4, A: 2)
    private static let tesla = Quantity.Dimension(kg: 1, s: -2, A: -1)
    private static let weber = Quantity.Dimension(kg: 1, m: 2, s: -2, A: -1)
    private static let henry = Quantity.Dimension(kg: 1, m: 2, s: -2, A: -2)
    private static let hertz = Quantity.Dimension(s: -1)
    private static let volume = Quantity.Dimension(m: 3)

    // Units and constants by the name written after a number, as SI factor and dimension.
    static let unitPrefix = "QQ"

    static let table: [String: (factor: Double, dimension: Quantity.Dimension)] = [
        "kg": (1, kg), "g": (1e-3, kg), "mg": (1e-6, kg), "ug": (1e-9, kg),
        "m": (1, m), "cm": (1e-2, m), "mm": (1e-3, m), "km": (1e3, m), "um": (1e-6, m), "nm": (1e-9, m),
        "s": (1, s), "ms": (1e-3, s), "us": (1e-6, s), "ns": (1e-9, s), "min": (60, s), "h": (3600, s), "hr": (3600, s),
        "A": (1, amp), "mA": (1e-3, amp), "uA": (1e-6, amp),
        "K": (1, kelvin),
        "mol": (1, mole), "mmol": (1e-3, mole),
        "N": (1, newton), "kN": (1e3, newton),
        "J": (1, joule), "kJ": (1e3, joule), "eV": (1.602176634e-19, joule), "cal": (4.184, joule), "kcal": (4184, joule),
        "W": (1, watt), "kW": (1e3, watt), "mW": (1e-3, watt),
        "Pa": (1, pascal), "kPa": (1e3, pascal), "atm": (101_325, pascal), "bar": (1e5, pascal),
        "mmHg": (133.322387415, pascal), "torr": (101_325.0 / 760, pascal),
        "C": (1, coulomb), "mC": (1e-3, coulomb), "uC": (1e-6, coulomb), "nC": (1e-9, coulomb), "pC": (1e-12, coulomb),
        "V": (1, volt), "kV": (1e3, volt), "mV": (1e-3, volt),
        "ohm": (1, ohm), "kohm": (1e3, ohm), "Mohm": (1e6, ohm),
        "F": (1, farad), "mF": (1e-3, farad), "uF": (1e-6, farad), "nF": (1e-9, farad), "pF": (1e-12, farad),
        "T": (1, tesla), "mT": (1e-3, tesla), "uT": (1e-6, tesla),
        "Wb": (1, weber), "H": (1, henry), "mH": (1e-3, henry),
        "Hz": (1, hertz), "kHz": (1e3, hertz), "MHz": (1e6, hertz),
        "L": (1e-3, volume), "mL": (1e-6, volume),
        "M": (1e3, Quantity.Dimension(m: -3, mol: 1)),
        // Constants (CODATA 2018).
        "k_e": (8.9875517923e9, Quantity.Dimension(kg: 1, m: 3, s: -4, A: -2)),
        "q_e": (1.602176634e-19, coulomb),
        "N_A": (6.02214076e23, Quantity.Dimension(mol: -1)),
        "R": (8.314462618, Quantity.Dimension(kg: 1, m: 2, s: -2, K: -1, mol: -1)),
        "c": (299_792_458, Quantity.Dimension(m: 1, s: -1)),
        "g_n": (9.80665, Quantity.Dimension(m: 1, s: -2)),
        "eps_0": (8.8541878128e-12, Quantity.Dimension(kg: -1, m: -3, s: 4, A: 2)),
        "mu_0": (1.25663706212e-6, Quantity.Dimension(kg: 1, m: 1, s: -2, A: -2)),
        "k_B": (1.380649e-23, Quantity.Dimension(kg: 1, m: 2, s: -2, K: -1)),
        "h_P": (6.62607015e-34, Quantity.Dimension(kg: 1, m: 2, s: -1)),
        "m_e": (9.1093837015e-31, kg), "m_p": (1.67262192369e-27, kg),
    ]

    // The unit a result of each dimension is written in when the reader gave none to copy.
    static let defaultUnits: [(String, Quantity.Dimension)] = [
        ("N", newton), ("J", joule), ("W", watt), ("Pa", pascal), ("C", coulomb), ("V", volt), ("ohm", ohm), ("F", farad),
        ("T", tesla), ("Wb", weber), ("H", henry), ("Hz", hertz), ("kg", kg), ("m", m), ("s", s), ("A", amp), ("K", kelvin),
        ("mol", mole), ("m/s", Quantity.Dimension(m: 1, s: -1)), ("m/s^2", Quantity.Dimension(m: 1, s: -2)),
        ("g/mol", Quantity.Dimension(kg: 1, mol: -1)), ("M", Quantity.Dimension(m: -3, mol: 1)), ("L", volume),
        ("N/C", Quantity.Dimension(kg: 1, m: 1, s: -3, A: -1)),
    ]

    // MARK: Preparing text

    // Units and constants get the prefix "QQ" so the calculator reads each as one name apart from any variable (a "_"
    // prefix would split k_e in two); "μ" and "Ω"
    // are spelled out; "2.16 × 10^-5" is "2.16e-5"; molar_mass(H2SO4) becomes its value in g/mol.
    static func prepare(_ text: String) throws(QuantityError) -> String {
        var out = text.replacingOccurrences(of: "μ", with: "u").replacingOccurrences(of: "µ", with: "u")
            .replacingOccurrences(of: "Ω", with: "ohm")
        out = out.replacingOccurrences(of: #"(\d)\s*[×x*·]\s*10\s*\^\s*\(?\s*([+\-−]?\d+)\)?"#, with: "$1e$2",
                                       options: .regularExpression)
        out = out.replacingOccurrences(of: "e−", with: "e-")
        // A unit sticks to its number before "/" does: "12 V/4 ohm" is 12 V over 4 ohm, as written on paper (Gemini
        // dropped the brackets on 2026-11-20 and the device read V/4*ohm). "9.8 m/s^2" divides by a unit, not a number.
        while let range = out.range(of: #"/\s*(\d[\d.]*(?:e[+-]?\d+)?)\s*\*?\s*([A-Za-z][A-Za-z_]*)(\s*\^\s*-?\d+)?(?![A-Za-z0-9_(])"#,
                                    options: .regularExpression) {
            let divisor = String(out[range].dropFirst()).trimmingCharacters(in: .whitespaces)
            let unit = divisor.drop { !$0.isLetter }.prefix { $0.isLetter || $0 == "_" }
            guard table[String(unit)] != nil else { break }
            out.replaceSubrange(range, with: "/(\(divisor))")
        }
        while let range = out.range(of: #"molar_mass\(\s*([A-Za-z0-9()\[\]·.]+)\s*\)"#, options: .regularExpression) {
            let call = String(out[range])
            let formula = String(call.dropFirst("molar_mass(".count).dropLast()).trimmingCharacters(in: .whitespaces)
            guard let mass = molarMass(formula) else { throw .unknown(formula) }
            out.replaceSubrange(range, with: "(\(mass) g/mol)")
        }
        // Names not preceded by a letter, digit-adjacent too ("5m"), but not the e of "2e-6" (not a unit anyway).
        let pattern = try! NSRegularExpression(pattern: #"(?<![A-Za-z_0-9.])([A-Za-z][A-Za-z_0-9]*)|(?<=[0-9])([A-Za-z][A-Za-z_0-9]*)"#)
        let source = out as NSString
        var result = ""
        var last = 0
        for match in pattern.matches(in: out, range: NSRange(location: 0, length: source.length)) {
            let range = match.range
            let name = source.substring(with: range)
            result += source.substring(with: NSRange(location: last, length: range.location - last))
            // "2e3" keeps its exponent: a lone e after digits is part of the number.
            let afterDigit = range.location > 0 && source.substring(with: NSRange(location: range.location - 1, length: 1)).first!.isNumber
            if afterDigit, name.first == "e" || name.first == "E", name.dropFirst().allSatisfy(\.isNumber) {
                result += name
            } else {
                result += table[name] != nil ? unitPrefix + name : name
            }
            last = range.location + range.length
        }
        result += source.substring(from: last)
        return result
    }

    // MARK: Evaluating

    static func evaluate(_ text: String) throws(QuantityError) -> Quantity {
        let prepared = try prepare(text)
        let expression: MathExpression
        do {
            expression = try MathExpression(prepared)
        } catch {
            throw .unsupported("\"\(text)\" doesn't read as math: \(error)")
        }
        return try evaluate(expression.root)
    }

    private static func evaluate(_ node: MathExpression.Node) throws(QuantityError) -> Quantity {
        switch node {
        case .number(let value):
            return Quantity(value: value, dimension: .none)
        case .constant(let constant):
            guard constant != .infinity else { throw .unsupported("infinity has no place in a measured quantity") }
            return Quantity(value: constant.value, dimension: .none)
        case .variable(let name):
            guard name.hasPrefix(unitPrefix), let entry = table[String(name.dropFirst(unitPrefix.count))] else { throw .unknown(name) }
            return Quantity(value: entry.factor, dimension: entry.dimension)
        case .negate(let operand):
            let q = try evaluate(operand)
            return Quantity(value: -q.value, dimension: q.dimension)
        case .factorial(let operand):
            let q = try evaluate(operand)
            guard q.dimension.isNone else { throw .mismatch("a factorial of \(q.dimension)") }
            return Quantity(value: (try? MathExpression(source: "", root: .factorial(.number(q.value))).evaluate()) ?? .nan,
                            dimension: .none)
        case .binary(let op, let lhs, let rhs):
            let a = try evaluate(lhs), b = try evaluate(rhs)
            switch op {
            case .add, .subtract:
                guard a.dimension.matches(b.dimension) else {
                    throw .mismatch("\(op == .add ? "adding" : "subtracting") \(a.dimension) and \(b.dimension)")
                }
                return Quantity(value: op == .add ? a.value + b.value : a.value - b.value, dimension: a.dimension)
            case .multiply: return Quantity(value: a.value * b.value, dimension: a.dimension * b.dimension)
            case .divide: return Quantity(value: a.value / b.value, dimension: a.dimension / b.dimension)
            case .power:
                guard b.dimension.isNone else { throw .mismatch("an exponent in \(b.dimension)") }
                return Quantity(value: pow(a.value, b.value), dimension: a.dimension.raised(to: b.value))
            }
        case .function(let function, let operand):
            let q = try evaluate(operand)
            switch function {
            case .abs: return Quantity(value: abs(q.value), dimension: q.dimension)
            case .sqrt: return Quantity(value: q.value.squareRoot(), dimension: q.dimension.raised(to: 0.5))
            case .cbrt: return Quantity(value: Foundation.cbrt(q.value), dimension: q.dimension.raised(to: 1.0 / 3))
            case .pH, .pOH:
                // A concentration in mol/L (SI keeps mol/m^3, a thousand times larger), or a bare number of mol/L.
                let molar = Quantity.Dimension(m: -3, mol: 1)
                guard q.dimension.isNone || q.dimension.matches(molar) else {
                    throw .mismatch("\(function.rawValue) of \(q.dimension); it takes a concentration")
                }
                let perLiter = q.dimension.isNone ? q.value : q.value / 1000
                return Quantity(value: -Foundation.log10(perLiter), dimension: .none)
            default:
                guard q.dimension.isNone else { throw .mismatch("\(function.rawValue) of \(q.dimension)") }
                return Quantity(value: MathExpression.apply(function, q.value), dimension: .none)
            }
        case .calculus:
            throw .unsupported("integrals and sums with units aren't checked on the device")
        }
    }

    // MARK: Writing results

    // Significant figures of the measured numbers in the problem (those with a point or an exponent), 2 to 6, else 3.
    static func significantFigures(of text: String) -> Int {
        // NSRegularExpression, since Swift's Regex has no lookbehind.
        let pattern = try! NSRegularExpression(pattern: #"(?<![A-Za-z_\d.])(\d+\.\d*(?:[eE][+-]?\d+)?|\d+[eE][+-]?\d+)"#)
        let source = text as NSString
        let numbers = pattern.matches(in: text, range: NSRange(location: 0, length: source.length)).map { source.substring(with: $0.range) }
        let figures = numbers.compactMap { SignificantNumber($0)?.figures }
        return min(6, max(2, figures.min() ?? 3))
    }

    static func format(_ value: Double, figures: Int) -> String {
        guard value != 0 else { return "0" }
        let exponent = Int(Foundation.log10(abs(value)).rounded(.down))
        if (-3..<6).contains(exponent) {
            return String(format: "%.\(max(0, figures - 1 - exponent))f", value)
        }
        let mantissa = value / pow(10, Double(exponent))
        return String(format: "%.\(figures - 1)f", mantissa) + "e\(exponent)"
    }

    // The unit at the end of an answer line ("21.6 N" -> "N", "98.08 g/mol" -> "g/mol"), if it reads as one.
    static func unit(of text: String) -> String? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        guard let number = trimmed.firstMatch(of: try! Regex(#"^[+\-−]?(\d+\.?\d*|\.\d+)([eE][+\-]?\d+)?"#)) else { return nil }
        let rest = String(trimmed[number.range.upperBound...]).trimmingCharacters(in: .whitespaces)
        return rest.isEmpty ? nil : rest
    }

    // MARK: Molar mass

    // Standard atomic weights (IUPAC, abridged to 5 significant figures) through uranium.
    static let atomicWeights: [String: Double] = [
        "H": 1.008, "He": 4.0026, "Li": 6.94, "Be": 9.0122, "B": 10.81, "C": 12.011, "N": 14.007, "O": 15.999, "F": 18.998,
        "Ne": 20.180, "Na": 22.990, "Mg": 24.305, "Al": 26.982, "Si": 28.085, "P": 30.974, "S": 32.06, "Cl": 35.45,
        "Ar": 39.948, "K": 39.098, "Ca": 40.078, "Sc": 44.956, "Ti": 47.867, "V": 50.942, "Cr": 51.996, "Mn": 54.938,
        "Fe": 55.845, "Co": 58.933, "Ni": 58.693, "Cu": 63.546, "Zn": 65.38, "Ga": 69.723, "Ge": 72.630, "As": 74.922,
        "Se": 78.971, "Br": 79.904, "Kr": 83.798, "Rb": 85.468, "Sr": 87.62, "Y": 88.906, "Zr": 91.224, "Nb": 92.906,
        "Mo": 95.95, "Tc": 98, "Ru": 101.07, "Rh": 102.91, "Pd": 106.42, "Ag": 107.87, "Cd": 112.41, "In": 114.82,
        "Sn": 118.71, "Sb": 121.76, "Te": 127.60, "I": 126.90, "Xe": 131.29, "Cs": 132.91, "Ba": 137.33, "La": 138.91,
        "Ce": 140.12, "Pr": 140.91, "Nd": 144.24, "Pm": 145, "Sm": 150.36, "Eu": 151.96, "Gd": 157.25, "Tb": 158.93,
        "Dy": 162.50, "Ho": 164.93, "Er": 167.26, "Tm": 168.93, "Yb": 173.05, "Lu": 174.97, "Hf": 178.49, "Ta": 180.95,
        "W": 183.84, "Re": 186.21, "Os": 190.23, "Ir": 192.22, "Pt": 195.08, "Au": 196.97, "Hg": 200.59, "Tl": 204.38,
        "Pb": 207.2, "Bi": 208.98, "Po": 209, "At": 210, "Rn": 222, "Fr": 223, "Ra": 226, "Ac": 227, "Th": 232.04,
        "Pa": 231.04, "U": 238.03,
    ]

    // MARK: Chemistry asked in words

    private static let strongAcids: Set<String> = ["HCl", "HBr", "HI", "HNO3", "HClO4", "HClO3"]
    private static let strongBases: Set<String> = ["LiOH", "NaOH", "KOH", "RbOH", "CsOH"]

    // "pH of 0.001 M HCl", "molar mass of NaCl", "36 g of H2O in mol" as the device's own calls; nil for anything else.
    // pH from a concentration only for a strong acid or base with one H or OH, where the concentration is [H+] or [OH-].
    static func phrase(_ written: String) -> String? {
        var text = written.replacingOccurrences(of: #"\\(?:text|mathrm|textrm)\{([^{}]*)\}"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\\[,;: !]|~"#, with: " ", options: .regularExpression)
        text = text.replacingOccurrences(of: #"_\{?(\d+)\}?"#, with: "$1", options: .regularExpression)
        text = text.replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression).trimmingCharacters(in: .whitespaces)
        while text.hasSuffix("=") { text = String(text.dropLast()).trimmingCharacters(in: .whitespaces) }
        let number = #"(\d*\.?\d+(?:[eE][+\-−]?\d+)?)"#, formula = #"([A-Z][A-Za-z0-9()]*)"#
        func match(_ pattern: String) -> [String]? {
            guard let regex = try? NSRegularExpression(pattern: "^" + pattern + "$", options: .caseInsensitive),
                  let found = regex.firstMatch(in: text, range: NSRange(text.startIndex..., in: text)) else { return nil }
            return (0..<found.numberOfRanges).map { index in
                Range(found.range(at: index), in: text).map { String(text[$0]) } ?? ""
            }
        }
        if let parts = match(#"p(H|OH)\s*(?:of|for|=|:)?\s*(?:an?\s+)?"# + number + #"\s*(M|mol/L)?\s*"# + formula + "?") {
            let wantsOH = parts[1].uppercased() == "OH", value = parts[2].replacingOccurrences(of: "−", with: "-")
            // Below about 1e-6 M water's own ions matter, and -log(c) is no longer the answer.
            guard let concentration = Double(value), concentration >= 1e-6 else { return nil }
            switch parts[4] {
            // "pH of 3" may say the pH is 3: a bare number needs its M.
            case "": return parts[3].isEmpty ? nil : wantsOH ? "pOH(\(value))" : "pH(\(value))"
            case let acid where strongAcids.contains(acid): return wantsOH ? "14 - pH(\(value))" : "pH(\(value))"
            case let base where strongBases.contains(base): return wantsOH ? "pOH(\(value))" : "14 - pOH(\(value))"
            default: return nil
            }
        }
        if let parts = match(#"molar mass (?:of )?"# + formula), molarMass(parts[1]) != nil {
            return "molar_mass(\(parts[1]))"
        }
        if let parts = match(number + #"\s*(g|kg|mg)\s*(?:of\s+)?"# + formula + #"\s*(?:in|to|=)\s*mol(?:es)?"#),
           molarMass(parts[3]) != nil {
            return "(\(parts[1]) \(parts[2].lowercased()))/molar_mass(\(parts[3]))"
        }
        if let parts = match(number + #"\s*mol(?:es)?\s*(?:of\s+)?"# + formula + #"\s*(?:in|to|=)\s*(?:g|grams)"#),
           molarMass(parts[2]) != nil {
            return "(\(parts[1]) mol)*molar_mass(\(parts[2]))"
        }
        return nil
    }

    // g/mol for a formula such as "H2SO4", "Ca(OH)2" or "CuSO4·5H2O"; nil for an unknown element or a malformed formula.
    static func molarMass(_ formula: String) -> Double? {
        let parts = formula.components(separatedBy: CharacterSet(charactersIn: "·.*"))
        var total = 0.0
        for part in parts where !part.isEmpty {
            var characters = Array(part)
            var multiplier = 1.0
            var leading = ""
            while let first = characters.first, first.isNumber { leading.append(first); characters.removeFirst() }
            if !leading.isEmpty { multiplier = Double(leading) ?? 1 }
            var index = 0
            guard let mass = group(characters, &index), index == characters.count else { return nil }
            total += multiplier * mass
        }
        return total > 0 ? (total * 1000).rounded() / 1000 : nil
    }

    private static func group(_ characters: [Character], _ index: inout Int) -> Double? {
        var total = 0.0
        while index < characters.count {
            let character = characters[index]
            var mass: Double
            if character == "(" || character == "[" {
                index += 1
                guard let inner = group(characters, &index), index < characters.count,
                      characters[index] == ")" || characters[index] == "]" else { return nil }
                index += 1
                mass = inner
            } else if character == ")" || character == "]" {
                return total
            } else if character.isUppercase {
                var symbol = String(character)
                index += 1
                if index < characters.count, characters[index].isLowercase {
                    symbol.append(characters[index])
                    index += 1
                }
                guard let weight = atomicWeights[symbol] else { return nil }
                mass = weight
            } else {
                return nil
            }
            var count = ""
            while index < characters.count, characters[index].isNumber { count.append(characters[index]); index += 1 }
            total += mass * (count.isEmpty ? 1 : Double(count)!)
        }
        return total
    }
}

// A written number's precision: "21.6" has 3 figures, "2.16e-5" has 3, "0.050" has 2; halfUnit is half its last place.
struct SignificantNumber: Equatable, Sendable {
    let figures: Int
    let halfUnit: Double

    init?(_ text: String) {
        let trimmed = text.trimmingCharacters(in: .whitespaces).replacingOccurrences(of: "−", with: "-")
        guard let match = trimmed.wholeMatch(of: try! Regex(#"[+-]?(\d*)(?:\.(\d*))?(?:[eE]([+-]?\d+))?"#)) else { return nil }
        let whole = match.output[1].substring.map(String.init) ?? ""
        let fraction = match.output[2].substring.map(String.init) ?? ""
        let exponent = match.output[3].substring.flatMap { Int($0) } ?? 0
        guard !(whole + fraction).isEmpty else { return nil }
        let digits = (whole + fraction).drop { $0 == "0" }
        figures = max(1, digits.count)
        halfUnit = 0.5 * pow(10, Double(exponent - fraction.count))
    }
}
