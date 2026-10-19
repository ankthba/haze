//
//  InsightsTests.swift
//  WeatherTests
//
//  The pure logic the app leans on hardest: rain-window detection, the brief's
//  sentence branches, moon phase, and the local-time parsing that everything
//  downstream depends on. No network, no UI, just the functions that would
//  otherwise rot silently.
//

import Testing
import Foundation
@testable import Haze_Weather

// MARK: - Helpers

private let tz = TimeZone(identifier: "America/New_York")!

private func minutes(_ pattern: [Double], from start: Date) -> [MinutePoint] {
    pattern.enumerated().map { index, precip in
        MinutePoint(date: start.addingTimeInterval(Double(index) * 15 * 60),
                    precipitation: precip)
    }
}

// MARK: - RainNowcast

@Suite("Rain nowcast")
struct RainNowcastTests {
    private let wet = 0.12

    @Test("Dry throughout produces no nowcast")
    func dryWindow() {
        let now = Date()
        let result = RainNowcast.compute(minutely: minutes([0, 0, 0, 0, 0], from: now),
                                         now: now, wetThreshold: wet)
        #expect(result == nil)
    }

    @Test("Rain beginning later is reported as starting")
    func startingLater() throws {
        let now = Date()
        let result = RainNowcast.compute(minutely: minutes([0, 0, 0.5, 0.5, 0.5], from: now),
                                         now: now, wetThreshold: wet)
        let phase = try #require(result?.phase)
        guard case .starting(let start) = phase else {
            Issue.record("expected .starting, got \(phase)")
            return
        }
        // Third step = 30 minutes out.
        #expect(abs(start.timeIntervalSince(now) - 1800) < 1)
    }

    @Test("A shower that starts and stops inside the window reports both ends")
    func startsAndEnds() throws {
        let now = Date()
        let result = RainNowcast.compute(minutely: minutes([0, 0.4, 0.4, 0, 0], from: now),
                                         now: now, wetThreshold: wet)
        let phase = try #require(result?.phase)
        guard case .startingAndEnding(let start, let end) = phase else {
            Issue.record("expected .startingAndEnding, got \(phase)")
            return
        }
        #expect(abs(start.timeIntervalSince(now) - 900) < 1)    // step 1
        #expect(abs(end.timeIntervalSince(now) - 2700) < 1)     // step 3
    }

    @Test("Raining now with a clear tail reports easing")
    func easing() throws {
        let now = Date()
        let result = RainNowcast.compute(minutely: minutes([0.5, 0.5, 0, 0, 0], from: now),
                                         now: now, wetThreshold: wet)
        let phase = try #require(result?.phase)
        guard case .easing(let end) = phase else {
            Issue.record("expected .easing, got \(phase)")
            return
        }
        #expect(abs(end.timeIntervalSince(now) - 1800) < 1)
    }

    @Test("Rain throughout reports persisting")
    func persisting() throws {
        let now = Date()
        let result = RainNowcast.compute(minutely: minutes([0.4, 0.4, 0.4, 0.4], from: now),
                                         now: now, wetThreshold: wet)
        let phase = try #require(result?.phase)
        guard case .persisting = phase else {
            Issue.record("expected .persisting, got \(phase)")
            return
        }
    }

    @Test("A single dry step inside a shower is not 'easing'")
    func flickerIsNotEasing() throws {
        let now = Date()
        let result = RainNowcast.compute(minutely: minutes([0.4, 0, 0.4, 0.4], from: now),
                                         now: now, wetThreshold: wet)
        let phase = try #require(result?.phase)
        guard case .persisting = phase else {
            Issue.record("a momentary gap should still read as persisting, got \(phase)")
            return
        }
    }

    @Test("Amounts under the threshold count as dry")
    func traceIsDry() {
        let now = Date()
        let result = RainNowcast.compute(minutely: minutes([0, 0.01, 0.02, 0.01], from: now),
                                         now: now, wetThreshold: wet)
        #expect(result == nil)
    }

    @Test("Steps already past are ignored")
    func pastStepsIgnored() {
        let now = Date()
        // Two steps that ended before now, then dry.
        let stale = minutes([0.9, 0.9, 0, 0], from: now.addingTimeInterval(-3600))
        let result = RainNowcast.compute(minutely: stale, now: now, wetThreshold: wet)
        #expect(result == nil)
    }

    @Test("Too few remaining steps yields nothing")
    func notEnoughSteps() {
        let now = Date()
        let result = RainNowcast.compute(minutely: minutes([0.4], from: now),
                                         now: now, wetThreshold: wet)
        #expect(result == nil)
    }
}

// MARK: - MoonPhase

@Suite("Moon phase")
struct MoonPhaseTests {
    /// 2000-01-06 18:14 UTC is the reference new moon.
    private let referenceNewMoon = Date(timeIntervalSince1970: 947_182_440)

    @Test("The reference epoch is a new moon")
    func referenceIsNew() {
        let phase = MoonPhase.current(on: referenceNewMoon)
        #expect(phase.fraction < 0.01 || phase.fraction > 0.99)
        #expect(phase.name == "New Moon")
        #expect(phase.illumination < 0.01)
    }

    @Test("Half a synodic month later is full")
    func halfCycleIsFull() {
        let half = referenceNewMoon.addingTimeInterval(29.530588 * 86_400 / 2)
        let phase = MoonPhase.current(on: half)
        #expect(phase.name == "Full Moon")
        #expect(phase.illumination > 0.99)
    }

    @Test("A quarter in is the first quarter, half lit")
    func quarterCycle() {
        let quarter = referenceNewMoon.addingTimeInterval(29.530588 * 86_400 / 4)
        let phase = MoonPhase.current(on: quarter)
        #expect(phase.name == "First Quarter")
        #expect(abs(phase.illumination - 0.5) < 0.02)
    }

    @Test("Dates before the epoch still yield a valid fraction")
    func beforeEpoch() {
        let phase = MoonPhase.current(on: referenceNewMoon.addingTimeInterval(-100 * 86_400))
        #expect(phase.fraction >= 0 && phase.fraction < 1)
        #expect(!phase.symbolName.isEmpty)
    }

    @Test("Every phase name maps to a moonphase symbol")
    func symbolsExist() {
        for step in 0..<40 {
            let date = referenceNewMoon.addingTimeInterval(Double(step) * 0.75 * 86_400)
            #expect(MoonPhase.current(on: date).symbolName.hasPrefix("moonphase."))
        }
    }
}

// MARK: - GoldenHour

@Suite("Golden hour")
struct GoldenHourTests {
    @Test("Evening window is the hour before sunset")
    func eveningWindow() throws {
        let sunset = Date()
        let window = try #require(GoldenHour.evening(sunset: sunset))
        #expect(window.upperBound == sunset)
        #expect(abs(window.lowerBound.timeIntervalSince(sunset) + 3600) < 1)
    }

    @Test("No sunset means no window")
    func missingSunset() {
        #expect(GoldenHour.evening(sunset: nil) == nil)
        #expect(GoldenHour.morning(sunrise: nil) == nil)
    }
}

// MARK: - LocalTimeParser

@Suite("Local time parsing")
struct LocalTimeParserTests {
    @Test("Hourly wall-clock strings anchor to the location's zone")
    func parsesDateTime() throws {
        let parser = LocalTimeParser(timezone: tz)
        let date = try #require(parser.date(from: "2026-06-04T15:00"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        #expect(cal.component(.hour, from: date) == 15)
        #expect(cal.component(.day, from: date) == 4)
    }

    @Test("Date-only strings (daily rows) parse too")
    func parsesDateOnly() throws {
        let parser = LocalTimeParser(timezone: tz)
        let date = try #require(parser.date(from: "2026-06-04"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        #expect(cal.component(.day, from: date) == 4)
    }

    @Test("Empty and malformed strings return nil, never a wrong date")
    func rejectsGarbage() {
        let parser = LocalTimeParser(timezone: tz)
        #expect(parser.date(from: "") == nil)
        #expect(parser.date(from: "not a date") == nil)
    }

    /// This used to assert the opposite: that "01:00" and "03:00" on the
    /// spring-forward morning are one real hour apart, which is true of wall
    /// clocks and false of Open-Meteo. A response fetched on the Saturday is
    /// written at that day's -05:00 throughout, so it carries a "02:00" that
    /// the zone says does not exist, and its "03:00" is 08:00 UTC, which the
    /// zone shows as 04:00 EDT. Parsed in the zone, every hour after the
    /// change landed an hour early.
    @Test("Across the spring-forward gap, Open-Meteo's stamps keep their one offset")
    func dstTransition() throws {
        // US DST 2026 begins 2026-03-08 at 02:00 local.
        let parser = LocalTimeParser(timezone: tz, wireOffsetSeconds: -5 * 3600)
        let one = try #require(parser.date(from: "2026-03-08T01:00"))
        let two = try #require(parser.date(from: "2026-03-08T02:00"))
        let three = try #require(parser.date(from: "2026-03-08T03:00"))
        #expect(abs(two.timeIntervalSince(one) - 3600) < 1)
        #expect(abs(three.timeIntervalSince(two) - 3600) < 1)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = tz
        // Shown on the zone's clock, the stamp after the change reads an hour on.
        #expect(cal.component(.hour, from: three) == 4)
    }

    @Test("Without a wire offset the stamps are wall-clock time in the zone")
    func wallClockStamps() throws {
        // The WeatherNext adapter's convention: its "03:00" is 03:00 EDT.
        let parser = LocalTimeParser(timezone: tz)
        let before = try #require(parser.date(from: "2026-03-08T01:00"))
        let after = try #require(parser.date(from: "2026-03-08T03:00"))
        #expect(abs(after.timeIntervalSince(before) - 3600) < 1)
    }

    @Test("A day that begins with a midnight DST jump still parses, at its first real hour")
    func midnightTransitionDay() throws {
        // Chile springs forward at midnight: 2026-09-06 has no 00:00.
        let santiago = try #require(TimeZone(identifier: "America/Santiago"))
        let parser = LocalTimeParser(timezone: santiago, wireOffsetSeconds: -4 * 3600)
        let day = try #require(parser.date(from: "2026-09-06"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = santiago
        #expect(cal.component(.day, from: day) == 6)
        #expect(cal.startOfDay(for: day) == day)
        // And a date that is not a date never rolls into the next month.
        #expect(parser.date(from: "2026-02-31") == nil)
    }
}

// MARK: - AQI

@Suite("Air quality categories")
struct AQICategoryTests {
    @Test("Breakpoints land in the right category",
          arguments: [(0, AQICategory.good), (50, .good), (51, .moderate), (100, .moderate),
                      (101, .sensitive), (150, .sensitive), (151, .unhealthy), (200, .unhealthy),
                      (201, .veryUnhealthy), (300, .veryUnhealthy), (301, .hazardous)])
    func breakpoints(value: Int, expected: AQICategory) {
        #expect(AQICategory(aqi: value) == expected)
    }
}

// MARK: - Formatters

@Suite("Formatting")
struct FormatterTests {
    @Test("Wind bearings map to compass labels")
    func windLabels() {
        #expect(Fmt.windDirectionLabel(0) == "N")
        #expect(Fmt.windDirectionLabel(90) == "E")
        #expect(Fmt.windDirectionLabel(180) == "S")
        #expect(Fmt.windDirectionLabel(270) == "W")
        #expect(Fmt.windDirectionLabel(360) == "N")
    }

    @Test("Visibility follows the temperature unit and caps politely")
    func visibility() {
        #expect(Fmt.visibility(16_100, unit: .fahrenheit) == "10+ mi")
        #expect(Fmt.visibility(1609.344, unit: .fahrenheit) == "1.0 mi")
        #expect(Fmt.visibility(20_000, unit: .celsius) == "16+ km")
        #expect(Fmt.visibility(5_000, unit: .celsius) == "5.0 km")
    }

    @Test("UV labels follow the standard bands")
    func uvLabels() {
        #expect(Fmt.uvLabel(1) == "Low")
        #expect(Fmt.uvLabel(4) == "Moderate")
        #expect(Fmt.uvLabel(7) == "High")
        #expect(Fmt.uvLabel(9) == "Very High")
        #expect(Fmt.uvLabel(12) == "Extreme")
    }
}

// MARK: - UV window

/// A UV window of one hour used to print "from 1 PM to 1 PM", a range whose
/// ends are the same time. It reached the App Store, and it is the kind of
/// wording nobody reads back until a screenshot puts it in front of them.
@Suite("UV window wording")
struct UVWindowTests {
    private let zone = TimeZone(identifier: "America/Phoenix")!

    private func hour(_ date: Date, uv: Double) -> HourPoint {
        HourPoint(date: date, temperature: 99, apparentTemperature: 99, code: 0,
                  isDay: true, precipitationProbability: 0, precipitation: 0,
                  windSpeed: 4, windDirection: 180, humidity: 15, uvIndex: uv)
    }

    /// Noon local on a fixed day, so the test never straddles midnight.
    private func noon() -> Date {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = zone
        return cal.date(from: DateComponents(year: 2026, month: 9, day: 15,
                                             hour: 12, minute: 0))!
    }

    private func bundle(uvHours: [Double]) -> WeatherBundle {
        let start = noon()
        let hours = uvHours.enumerated().map { i, uv in
            hour(start.addingTimeInterval(Double(i + 1) * 3600), uv: uv)
        }
        let current = CurrentWeather(
            date: start, temperature: 99, apparentTemperature: 99, code: 0,
            isDay: true, humidity: 15, precipitation: 0, cloudCover: 5,
            pressure: 1010, windSpeed: 4, windGust: 8, windDirection: 180,
            uvIndex: 9, visibility: 16000, dewPoint: 45)
        let day = DayForecast(
            date: start, code: 0, tempMax: 100, tempMin: 86, apparentMax: 100,
            apparentMin: 86, sunrise: nil, sunset: nil, uvIndexMax: 10,
            precipitationSum: 0, precipitationProbabilityMax: 0,
            windSpeedMax: 8, windGustMax: 12, windDirectionDominant: 180)
        return WeatherBundle(
            place: Place(name: "Phoenix", admin1: "Arizona", country: "United States",
                         countryCode: "US", latitude: 33.45, longitude: -112.07,
                         timezone: "America/Phoenix"),
            timezone: zone, current: current, hourly: hours, daily: [day],
            airQuality: nil, fetchedAt: start)
    }

    /// Formatted the way the app formats it: `Fmt.hour` separates the number
    /// from AM/PM with a narrow no-break space, not a plain one, so a literal
    /// "1 PM" in a test matches nothing and passes vacuously.
    private func label(_ hoursAfterNoon: Int) -> String {
        Fmt.hour(noon().addingTimeInterval(Double(hoursAfterNoon) * 3600), timezone: zone)
    }

    @Test("A single strong hour reads as a moment, not a range")
    func singleHour() {
        // uvHours[0] is 1 PM, so the one strong hour here is 2 PM.
        let brief = DailyBrief.compose(bundle: bundle(uvHours: [3, 9, 3]),
                                       nowcast: nil, now: noon())
        let two = label(2)
        #expect(!brief.contains("from \(two) to \(two)"))
        #expect(brief.contains("around \(two)"))
    }

    @Test("A real window still reads as a range")
    func realWindow() {
        let brief = DailyBrief.compose(bundle: bundle(uvHours: [9, 9, 9]),
                                       nowcast: nil, now: noon())
        #expect(brief.contains("from \(label(1)) to \(label(3))"))
    }

    @Test("No range ever prints the same hour on both sides")
    func neverDegenerate() {
        for count in 1...6 {
            for voice in [Voice.editorial, Voice.whimsical] {
                let uv = Array(repeating: 9.0, count: count)
                let brief = DailyBrief.compose(bundle: bundle(uvHours: uv),
                                               nowcast: nil, voice: voice, now: noon())
                for h in 1...6 {
                    let t = label(h)
                    #expect(!brief.contains("from \(t) to \(t)"))
                }
            }
        }
    }
}
