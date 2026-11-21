import CoreGraphics
import Foundation
import Testing
@testable import Etch

struct UnitConversionTests {
    @Test(arguments: [
        ("30 mph to km/h", "48.28", "km/h"),
        ("30 miles per hour to kilometers per hour", "48.28", "km/h"),
        ("5 miles in kilometers", "8.047", "km"),
        ("2.5 kg to lb", "5.512", "lb"),
        ("12 in to ft", "1", "ft"),
        ("1 gallon to L", "3.785", "L"),
        ("10 m/s to mph", "22.37", "mph"),
        ("100°F to °C", "37.78", "°C"),
        ("0 C to F", "32", "°F"),
        ("300 K to C", "26.85", "°C"),
        ("1,000 m to km =", "1", "km"),
        ("2 km → mi", "1.243", "mi"),
        ("1 atm to psi", "14.7", "psi"),
        ("8 oz to g", "226.8", "g"),
    ])
    func everydayConversions(text: String, result: String, unit: String) throws {
        let conversion = try #require(UnitConversion.parse(text), "\(text) didn't read as a conversion")
        #expect(conversion.result == result)
        #expect(conversion.to == unit)
        #expect(conversion.answer == "= \(result) \(unit)")
    }

    // What college classes convert (2026-11-19 probe): prefixes, squares and cubes, acceleration, angles, data sizes,
    // and feet-and-inches. None of these read before.
    @Test(arguments: [
        ("6 ft 2 in to cm", "188", "cm"),
        ("5'10\" to cm", "177.8", "cm"),
        ("1 h 30 min to min", "90", "min"),
        ("9.8 m/s^2 to ft/s^2", "32.15", "ft/s^2"),
        ("1 GB to MB", "1000", "MB"),
        ("90 deg to rad", "1.571", "rad"),
        ("1 rev to degrees", "360", "°"),
        ("1 nm to m", "1×10^-9", "m"),
        ("500 nm to um", "0.5", "µm"),
        ("250 ms to s", "0.25", "s"),
        ("1 acre to m^2", "4047", "m^2"),
        ("1 ft^2 to m^2", "0.0929", "m^2"),
        ("2 square meters to sq ft", "21.53", "ft^2"),
        ("1 mL to cm^3", "1", "cm^3"),
        ("1 cubic inch to mL", "16.39", "mL"),
        // Found in review: case was folded away, so megabits read as megabytes and a food Calorie as a small one.
        ("100 Mb to MB", "12.5", "MB"),
        ("1 GB to Mb", "8000", "Mb"),
        ("250 Cal to kJ", "1046", "kJ"),
        ("250 cal to J", "1046", "J"),
    ])
    func collegeConversions(text: String, result: String, unit: String) throws {
        let conversion = try #require(UnitConversion.parse(text), "\(text) didn't read as a conversion")
        #expect(conversion.result == result, "\(text)")
        #expect(conversion.to == unit, "\(text)")
    }

    @Test(arguments: ["1 GB to rad", "90 deg to m", "1 m^2 to m", "5 kg to GB"])
    func unitsOfDifferentKindsDontConvert(text: String) {
        #expect(UnitConversion.parse(text) == nil, "\(text)")
    }

    // A comma before exactly three digits groups thousands; any other comma between digits is a decimal comma.
    @Test(arguments: [
        ("1,5 km to m", "1500", "1,5"),
        ("2,25 kg to g", "2250", "2,25"),
        ("1,000 m to km", "1", "1,000"),
        ("12,500,000 mm to km", "12.5", "12,500,000"),
        ("0,5 L to mL", "500", "0,5"),
        ("1,5000 m to mm", "1500", "1,5000"),
    ])
    func commasGroupThousandsOrMarkDecimals(text: String, result: String, amount: String) throws {
        let conversion = try #require(UnitConversion.parse(text), "\(text) didn't read as a conversion")
        #expect(conversion.result == result)
        #expect(conversion.amount == amount, "the amount is shown as written")
    }

    // As the iPad's recognizer reads them (2026-11-19: "3 mph tokph").
    @Test(arguments: [
        ("3 mph tokph", "4.828", "km/h"),
        ("3 mphto kph", "4.828", "km/h"),
        ("3 mph to kph", "4.828", "km/h"),
        ("5 kgtolb", "11.02", "lb"),
    ])
    func conversionsWithTheWordsRunTogether(text: String, result: String, unit: String) throws {
        let conversion = try #require(UnitConversion.parse(text), "\(text) didn't read as a conversion")
        #expect(conversion.result == result)
        #expect(conversion.to == unit)
    }

    @Test(arguments: ["1,5,0 km to m", "1,500,5 m to km", "1,5.5 km to m"])
    func numbersWithMixedSeparatorsAreNotConversions(text: String) {
        #expect(UnitConversion.parse(text) == nil)
    }

    @Test(arguments: ["5 kg to m", "red", "12 + 7", "12 pt", "to km", "5 C to mC", "30 mph to", "3 apples to oranges"])
    func notConversions(text: String) {
        #expect(UnitConversion.parse(text) == nil)
    }

    @Test func circledConversionsAreCommandsAndOtherWordsStayTheirOwn() {
        guard case .convert(let conversion) = InkGestureSemanticParser.parse("30 mph to km/h") else {
            Issue.record("30 mph to km/h isn't a conversion command"); return
        }
        #expect(conversion.summary == "30 mph = 48.28 km/h")
        #expect(InkGestureSemanticParser.parse("red") == .color(InkColorCatalog.color(named: "red")!))
        #expect(InkGestureSemanticParser.parse("12 pt") == .width(12))
        #expect(InkGestureSemanticParser.parse("grid") == .paper(.grid))
    }

    @Test func theResultFollowsTheWordsOnTheirLine() {
        let placement = ConversionPlacement(words: [
            (bounds: CGRect(x: 100, y: 200, width: 40, height: 24), widths: [3, 3.4]),
            (bounds: CGRect(x: 150, y: 196, width: 60, height: 30), widths: [3.2]),
        ])
        #expect(placement.origin.x > 210, "after the last word")
        #expect(abs(placement.origin.y - 211) < 0.5, "on the words' line")
        #expect(placement.xHeight == 25, "the median word height over 1.2")
        #expect(placement.penWidth == 3.2)
    }
}
