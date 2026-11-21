import CoreGraphics
import Foundation
import OSLog

private let conversionLog = Logger(subsystem: "com.cadenwarren.etch", category: "unit-conversion")

// A circled "30 mph to km/h": the amount in one unit worked out in another. Units are spelled into MathQuantity's own
// SI terms, so the arithmetic and the dimension check are the ones the physics answers already use. Everyday units
// that aren't physics notation (miles, pounds, gallons, Fahrenheit) live only here.
struct UnitConversion: Equatable, Sendable {
    let amount: String
    let from: String
    let to: String
    let result: String

    // What the page gets after the circled words.
    var answer: String { "= \(result) \(to)" }
    var summary: String { "\(amount) \(from) = \(result) \(to)" }

    private struct Unit {
        let symbol: String
        // MathQuantity text for one of this unit in SI, or nil for a temperature scale.
        let si: String?
        let temperature: Temperature?
        // Angles and data sizes are plain numbers to MathQuantity: only units of the same family convert.
        var family: String? = nil
    }

    private enum Temperature { case celsius, fahrenheit, kelvin }

    // Lowercased spellings, so "Miles", "MPH" and "km/h" all read. Single letters that mean two things (c for Celsius
    // or coulomb) are decided by the pair: see `resolve`.
    private static let aliases: [(names: [String], unit: Unit)] = [
        (["mm", "millimeter", "millimeters", "millimetre", "millimetres"], Unit(symbol: "mm", si: "(1 mm)", temperature: nil)),
        (["cm", "centimeter", "centimeters", "centimetre", "centimetres"], Unit(symbol: "cm", si: "(1 cm)", temperature: nil)),
        (["m", "meter", "meters", "metre", "metres"], Unit(symbol: "m", si: "(1 m)", temperature: nil)),
        (["km", "kilometer", "kilometers", "kilometre", "kilometres"], Unit(symbol: "km", si: "(1 km)", temperature: nil)),
        (["in", "inch", "inches", "\""], Unit(symbol: "in", si: "(0.0254 m)", temperature: nil)),
        (["ft", "foot", "feet", "'"], Unit(symbol: "ft", si: "(0.3048 m)", temperature: nil)),
        (["yd", "yard", "yards"], Unit(symbol: "yd", si: "(0.9144 m)", temperature: nil)),
        (["mi", "mile", "miles"], Unit(symbol: "mi", si: "(1609.344 m)", temperature: nil)),
        (["mg", "milligram", "milligrams"], Unit(symbol: "mg", si: "(1 mg)", temperature: nil)),
        (["g", "gram", "grams"], Unit(symbol: "g", si: "(1 g)", temperature: nil)),
        (["kg", "kilogram", "kilograms", "kilo", "kilos"], Unit(symbol: "kg", si: "(1 kg)", temperature: nil)),
        (["lb", "lbs", "pound", "pounds"], Unit(symbol: "lb", si: "(0.45359237 kg)", temperature: nil)),
        (["oz", "ounce", "ounces"], Unit(symbol: "oz", si: "(0.028349523125 kg)", temperature: nil)),
        (["s", "sec", "secs", "second", "seconds"], Unit(symbol: "s", si: "(1 s)", temperature: nil)),
        (["min", "mins", "minute", "minutes"], Unit(symbol: "min", si: "(60 s)", temperature: nil)),
        (["h", "hr", "hrs", "hour", "hours"], Unit(symbol: "h", si: "(3600 s)", temperature: nil)),
        (["day", "days"], Unit(symbol: "days", si: "(86400 s)", temperature: nil)),
        (["week", "weeks", "wk"], Unit(symbol: "weeks", si: "(604800 s)", temperature: nil)),
        (["mph"], Unit(symbol: "mph", si: "(1609.344 m)/(3600 s)", temperature: nil)),
        (["kph", "kmh", "kmph"], Unit(symbol: "km/h", si: "(1000 m)/(3600 s)", temperature: nil)),
        (["knot", "knots", "kn", "kt"], Unit(symbol: "knots", si: "(1852 m)/(3600 s)", temperature: nil)),
        (["ml", "milliliter", "milliliters", "millilitre", "millilitres"], Unit(symbol: "mL", si: "(1 mL)", temperature: nil)),
        (["l", "liter", "liters", "litre", "litres"], Unit(symbol: "L", si: "(1 L)", temperature: nil)),
        (["gal", "gallon", "gallons"], Unit(symbol: "gal", si: "(3.785411784 L)", temperature: nil)),
        (["qt", "quart", "quarts"], Unit(symbol: "qt", si: "(0.946352946 L)", temperature: nil)),
        (["cup", "cups"], Unit(symbol: "cups", si: "(0.2365882365 L)", temperature: nil)),
        (["floz", "fl oz", "fluid ounce", "fluid ounces"], Unit(symbol: "fl oz", si: "(0.0295735295625 L)", temperature: nil)),
        (["j", "joule", "joules"], Unit(symbol: "J", si: "(1 J)", temperature: nil)),
        (["kj", "kilojoule", "kilojoules"], Unit(symbol: "kJ", si: "(1 kJ)", temperature: nil)),
        (["cal", "calorie", "calories"], Unit(symbol: "cal", si: "(1 cal)", temperature: nil)),
        (["kcal", "kilocalorie", "kilocalories"], Unit(symbol: "kcal", si: "(1 kcal)", temperature: nil)),
        (["kwh"], Unit(symbol: "kWh", si: "(3600000 J)", temperature: nil)),
        (["ev"], Unit(symbol: "eV", si: "(1 eV)", temperature: nil)),
        (["w", "watt", "watts"], Unit(symbol: "W", si: "(1 W)", temperature: nil)),
        (["kw", "kilowatt", "kilowatts"], Unit(symbol: "kW", si: "(1 kW)", temperature: nil)),
        (["hp", "horsepower"], Unit(symbol: "hp", si: "(745.69987158227 W)", temperature: nil)),
        (["pa", "pascal", "pascals"], Unit(symbol: "Pa", si: "(1 Pa)", temperature: nil)),
        (["kpa"], Unit(symbol: "kPa", si: "(1 kPa)", temperature: nil)),
        (["atm", "atmosphere", "atmospheres"], Unit(symbol: "atm", si: "(1 atm)", temperature: nil)),
        (["bar", "bars"], Unit(symbol: "bar", si: "(1 bar)", temperature: nil)),
        (["psi"], Unit(symbol: "psi", si: "(6894.757293168 Pa)", temperature: nil)),
        (["mmhg"], Unit(symbol: "mmHg", si: "(1 mmHg)", temperature: nil)),
        (["n", "newton", "newtons"], Unit(symbol: "N", si: "(1 N)", temperature: nil)),
        (["nm", "nanometer", "nanometers", "nanometre", "nanometres"], Unit(symbol: "nm", si: "(1 nm)", temperature: nil)),
        (["um", "µm", "μm", "micron", "microns", "micrometer", "micrometers"], Unit(symbol: "µm", si: "(1 um)", temperature: nil)),
        (["ms", "millisecond", "milliseconds"], Unit(symbol: "ms", si: "(1 ms)", temperature: nil)),
        (["us", "µs", "μs", "microsecond", "microseconds"], Unit(symbol: "µs", si: "(1 us)", temperature: nil)),
        (["ns", "nanosecond", "nanoseconds"], Unit(symbol: "ns", si: "(1 ns)", temperature: nil)),
        (["year", "years", "yr", "yrs"], Unit(symbol: "years", si: "(31557600 s)", temperature: nil)),
        (["ha", "hectare", "hectares"], Unit(symbol: "ha", si: "(10000 m^2)", temperature: nil)),
        (["acre", "acres"], Unit(symbol: "acres", si: "(4046.8564224 m^2)", temperature: nil)),
        (["cc"], Unit(symbol: "cm^3", si: "(1 cm)^3", temperature: nil)),
        (["mg/dl"], Unit(symbol: "mg/dL", si: "(1 mg)/(0.1 L)", temperature: nil)),
        (["deg", "degree", "degrees", "°"], Unit(symbol: "°", si: "(0.017453292519943295)", temperature: nil, family: "angle")),
        (["rad", "radian", "radians"], Unit(symbol: "rad", si: "(1)", temperature: nil, family: "angle")),
        (["rev", "revs", "revolution", "revolutions", "turn", "turns"], Unit(symbol: "rev", si: "(6.283185307179586)", temperature: nil, family: "angle")),
        (["byte", "bytes"], Unit(symbol: "B", si: "(1)", temperature: nil, family: "data")),
        (["kb", "kilobyte", "kilobytes"], Unit(symbol: "KB", si: "(1000)", temperature: nil, family: "data")),
        (["mb", "megabyte", "megabytes"], Unit(symbol: "MB", si: "(1000000)", temperature: nil, family: "data")),
        (["gb", "gigabyte", "gigabytes"], Unit(symbol: "GB", si: "(1000000000)", temperature: nil, family: "data")),
        (["tb", "terabyte", "terabytes"], Unit(symbol: "TB", si: "(1000000000000)", temperature: nil, family: "data")),
        (["kib"], Unit(symbol: "KiB", si: "(1024)", temperature: nil, family: "data")),
        (["mib"], Unit(symbol: "MiB", si: "(1048576)", temperature: nil, family: "data")),
        (["gib"], Unit(symbol: "GiB", si: "(1073741824)", temperature: nil, family: "data")),
        (["bit", "bits"], Unit(symbol: "bits", si: "(0.125)", temperature: nil, family: "data")),
        (["kilobit", "kilobits", "kbit"], Unit(symbol: "Kb", si: "(125)", temperature: nil, family: "data")),
        (["megabit", "megabits", "mbit"], Unit(symbol: "Mb", si: "(125000)", temperature: nil, family: "data")),
        (["gigabit", "gigabits", "gbit"], Unit(symbol: "Gb", si: "(125000000)", temperature: nil, family: "data")),
        (["°c", "c", "celsius", "degrees c", "degrees celsius", "deg c"], Unit(symbol: "°C", si: nil, temperature: .celsius)),
        (["°f", "f", "fahrenheit", "degrees f", "degrees fahrenheit", "deg f"], Unit(symbol: "°F", si: nil, temperature: .fahrenheit)),
        (["k", "kelvin", "kelvins"], Unit(symbol: "K", si: nil, temperature: .kelvin)),
    ]

    private static let lookup: [String: Unit] = {
        var table: [String: Unit] = [:]
        for entry in aliases { for name in entry.names { table[name] = entry.unit } }
        return table
    }()

    // "30 mph to km/h", "5 miles in kilometers", "100°F → °C", "2.5 kg to lb =". Nil for anything else, including
    // units of different kinds ("5 kg to m").
    static func parse(_ text: String) -> UnitConversion? {
        var written = text.trimmingCharacters(in: .whitespacesAndNewlines)
        while written.hasSuffix("=") || written.hasSuffix("?") { written = String(written.dropLast()).trimmingCharacters(in: .whitespaces) }
        written = written.replacingOccurrences(of: "→", with: " to ").replacingOccurrences(of: "->", with: " to ")
            .replacingOccurrences(of: "º", with: "°").replacingOccurrences(of: "−", with: "-")
        let pattern = #"^(-?\d[\d,]*(?:\.\d+)?|-?\.\d+)\s*(.+?)\s+(?:to|in|into|as)\s+(.+)$"#
        let amountPattern = #"^(-?\d[\d,]*(?:\.\d+)?|-?\.\d+)\s*(.+)$"#
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let amountRegex = try? NSRegularExpression(pattern: amountPattern),
              let amountMatch = amountRegex.firstMatch(in: written, range: NSRange(written.startIndex..., in: written)),
              let amountRange = Range(amountMatch.range(at: 1), in: written),
              let restRange = Range(amountMatch.range(at: 2), in: written) else { return nil }
        if let both = compound(written) { return both }
        let amount = String(written[amountRange])
        guard let value = number(amount) else { return nil }
        var pair: (from: Unit, to: Unit)?
        if let match = regex.firstMatch(in: written, range: NSRange(written.startIndex..., in: written)),
           let fromRange = Range(match.range(at: 2), in: written), let toRange = Range(match.range(at: 3), in: written) {
            pair = resolve(String(written[fromRange]), String(written[toRange]))
        }
        // The recognizer often runs "to" into the next unit ("3 mph tokph") or the last ("3 mphto kph"): any place
        // the words split into two known units is the conversion.
        if pair == nil {
            let rest = String(written[restRange])
            for joiner in [" to ", "to", " in ", " into ", "into"] {
                var search = rest.startIndex..<rest.endIndex
                while pair == nil, let found = rest.range(of: joiner, options: .caseInsensitive, range: search) {
                    let from = rest[..<found.lowerBound].trimmingCharacters(in: .whitespaces)
                    let to = rest[found.upperBound...].trimmingCharacters(in: .whitespaces)
                    if !from.isEmpty, !to.isEmpty { pair = resolve(from, to) }
                    search = found.upperBound..<rest.endIndex
                }
                if pair != nil { break }
            }
        }
        guard let pair else { return nil }
        guard let converted = convert(value, from: pair.from, to: pair.to), converted.isFinite else {
            conversionLog.info("\(written, privacy: .public): the units don't convert into each other")
            return nil
        }
        let result = format(converted)
        conversionLog.info("\(written, privacy: .public) -> \(result, privacy: .public) \(pair.to.symbol, privacy: .public)")
        return UnitConversion(amount: amount, from: pair.from.symbol, to: pair.to.symbol, result: result)
    }

    // "1,000" and "12,500,000" group thousands; "1,5" and "2,25" are decimal commas, as most of Europe writes them.
    // Anything else with a comma ("1,500,5", "1,5.5") could be either, so it isn't read.
    static func number(_ written: String) -> Double? {
        guard written.contains(",") else { return Double(written) }
        if written.range(of: #"^-?\d{1,3}(,\d{3})+(\.\d+)?$"#, options: .regularExpression) != nil {
            return Double(written.replacingOccurrences(of: ",", with: ""))
        }
        if written.range(of: #"^-?\d+,\d+$"#, options: .regularExpression) != nil {
            return Double(written.replacingOccurrences(of: ",", with: "."))
        }
        conversionLog.info("\(written, privacy: .public): a comma that is neither a thousands separator nor a decimal comma")
        return nil
    }

    // A temperature letter (C, F, K) is a temperature when the other side is one too; otherwise C is a coulomb, F a
    // farad and K a kelvin, which only convert to themselves.
    private static func resolve(_ fromText: String, _ toText: String) -> (from: Unit, to: Unit)? {
        guard let from = unit(fromText), let to = unit(toText) else { return nil }
        if (from.temperature == nil) != (to.temperature == nil) || from.family != to.family { return nil }
        return (from, to)
    }

    // A single name, a square or cube ("m^2", "ft²", "sq ft", "cubic inches"), or a compound written with "/" or
    // "per" ("miles per hour", "m/s", "m/s^2").
    // Where case is the meaning: "Mb" is megabits (a byte is "B"), and a food "Calorie" is a kilocalorie. Lowercase
    // "mb" and "cal" keep their everyday reading, megabytes and small calories.
    private static let caseSensitive: [String: String] = [
        "Kb": "kilobits", "Mb": "megabits", "Gb": "gigabits",
        "Cal": "kcal", "Calorie": "kcal", "Calories": "kcal",
    ]

    private static func unit(_ text: String) -> Unit? {
        let trimmed = text.trimmingCharacters(in: .whitespaces)
        if let meant = caseSensitive[trimmed] { return lookup[meant] }
        let name = text.lowercased().replacingOccurrences(of: #"\s+"#, with: " ", options: .regularExpression)
            .trimmingCharacters(in: .whitespaces)
        if let known = lookup[name] { return known }
        if let powered = power(name) { return powered }
        let parts = name.components(separatedBy: " per ").count == 2 ? name.components(separatedBy: " per ")
            : name.replacingOccurrences(of: " ", with: "").components(separatedBy: "/")
        guard parts.count == 2,
              let top = lookup[parts[0].trimmingCharacters(in: .whitespaces)] ?? power(parts[0].trimmingCharacters(in: .whitespaces)),
              let bottom = lookup[parts[1].trimmingCharacters(in: .whitespaces)] ?? power(parts[1].trimmingCharacters(in: .whitespaces)),
              top.family == nil, bottom.family == nil, let topSI = top.si, let bottomSI = bottom.si else { return nil }
        let symbol = top.symbol == "km" && bottom.symbol == "h" ? "km/h"
            : top.symbol == "mi" && bottom.symbol == "h" ? "mph" : "\(top.symbol)/\(bottom.symbol)"
        return Unit(symbol: symbol, si: "\(topSI)/(\(bottomSI))", temperature: nil)
    }

    private static func power(_ name: String) -> Unit? {
        var base = name, exponent = 0
        for (marks, power) in [(["^2", "²"], 2), (["^3", "³"], 3)] {
            for mark in marks where base.hasSuffix(mark) {
                base = String(base.dropLast(mark.count))
                exponent = power
            }
        }
        for (words, power) in [(["sq ", "square "], 2), (["cu ", "cubic "], 3)] {
            for word in words where base.hasPrefix(word) {
                base = String(base.dropFirst(word.count))
                exponent = power
            }
        }
        if exponent == 0, base.hasSuffix("s"), let plain = power(String(base.dropLast())) { return plain }
        guard exponent > 0, let unit = lookup[base.trimmingCharacters(in: .whitespaces)], let si = unit.si, unit.family == nil,
              unit.temperature == nil else { return nil }
        return Unit(symbol: "\(unit.symbol)^\(exponent)", si: "(\(si))^\(exponent)", temperature: nil)
    }

    // "6 ft 2 in to cm", "5 lb 3 oz in kg", "1 h 30 min to s": two amounts of one kind, added in the second's unit.
    private static func compound(_ written: String) -> UnitConversion? {
        let number = #"(\d+(?:\.\d+)?)"#
        let pattern = "^\(number)\\s*([a-z'’]+)\\s*\(number)\\s*([a-z\"”]+)\\s+(?:to|into|as|in)\\s+(.+)$"
        guard let regex = try? NSRegularExpression(pattern: pattern, options: .caseInsensitive),
              let match = regex.firstMatch(in: written, range: NSRange(written.startIndex..., in: written)) else { return nil }
        func group(_ index: Int) -> String { Range(match.range(at: index), in: written).map { String(written[$0]) } ?? "" }
        func named(_ text: String) -> String { ["'": "ft", "’": "ft", "\"": "in", "”": "in"][text] ?? text }
        guard let big = Double(group(1)), let small = Double(group(3)),
              let first = unit(named(group(2))), let second = unit(named(group(4))), let target = unit(group(5)),
              first.temperature == nil, second.temperature == nil, first.family == second.family, second.family == target.family,
              let ratio = convert(1, from: first, to: second), let total = Optional(big * ratio + small),
              let converted = convert(total, from: second, to: target), converted.isFinite else { return nil }
        let result = format(converted)
        conversionLog.info("\(written, privacy: .public) is \(total) \(second.symbol, privacy: .public) -> \(result, privacy: .public) \(target.symbol, privacy: .public)")
        return UnitConversion(amount: "\(group(1)) \(first.symbol) \(group(3))", from: second.symbol, to: target.symbol, result: result)
    }

    private static func convert(_ value: Double, from: Unit, to: Unit) -> Double? {
        if let source = from.temperature, let target = to.temperature {
            let kelvin = switch source {
            case .celsius: value + 273.15
            case .fahrenheit: (value - 32) * 5 / 9 + 273.15
            case .kelvin: value
            }
            return switch target {
            case .celsius: kelvin - 273.15
            case .fahrenheit: (kelvin - 273.15) * 9 / 5 + 32
            case .kelvin: kelvin
            }
        }
        guard let fromSI = from.si, let toSI = to.si,
              let one = try? MathQuantity.evaluate(fromSI), let other = try? MathQuantity.evaluate(toSI),
              one.dimension.matches(other.dimension), other.value != 0 else { return nil }
        return value * one.value / other.value
    }

    // Four significant figures, without trailing zeros: 48.28, 1.243, 1000, 0.6214.
    static func format(_ value: Double) -> String {
        guard value != 0 else { return "0" }
        let text = MathQuantity.format(value, figures: 4)
        // 1 nm is 1×10^-9 m on paper, not 1.000e-9.
        if text.contains("e"), let scientific = MathFormat.scientific(value, figures: 4) { return scientific }
        guard text.contains("."), !text.contains("e") else { return text }
        var trimmed = text
        while trimmed.hasSuffix("0") { trimmed.removeLast() }
        if trimmed.hasSuffix(".") { trimmed.removeLast() }
        return trimmed
    }
}

// Where a conversion's result goes: after the circled words, centred on their line, at their letter size.
struct ConversionPlacement {
    let origin: CGPoint
    let xHeight: CGFloat
    let penWidth: CGFloat?

    init(words: [(bounds: CGRect, widths: [CGFloat])]) {
        let all = words.reduce(CGRect.null) { $0.union($1.bounds) }
        let heights = words.map(\.bounds.height).filter { $0 >= 4 }.sorted()
        // Letters of a word are taller than an x-height by about the same 1.2 the "=" answers assume.
        xHeight = heights.isEmpty ? 12 : min(40, max(8, heights[heights.count / 2] / 1.2))
        origin = all.isNull ? .zero : CGPoint(x: all.maxX + xHeight * 0.6, y: all.midY)
        let widths = words.flatMap(\.widths).sorted()
        penWidth = widths.isEmpty ? nil : widths[widths.count / 2]
    }
}
