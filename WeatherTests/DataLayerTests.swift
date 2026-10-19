//
//  DataLayerTests.swift
//  WeatherTests
//
//  The data layer's quieter rules, each pinned after it was found broken:
//  Open-Meteo's one-offset stamps across a DST change, nulls that used to
//  fail a whole forecast, the nowcast's end-of-step stamps, notification
//  fire times on the days the clocks change, the iCloud places merge, and
//  the units a few labels and recomputations are read in.
//

import Testing
import Foundation
@testable import Haze_Weather

private let berlin = TimeZone(identifier: "Europe/Berlin")!

private func utc(_ stamp: String) -> Date {
    ISO8601DateFormatter().date(from: stamp)!
}

// MARK: - DST in a forecast window

/// Berlin leaves summer time at 03:00 on 2026-10-25. A response fetched the
/// day before is written at +02:00 from first stamp to last, which is what
/// Open-Meteo was seen to send live.
@Suite("A forecast straddling a DST change")
struct DSTStraddleTests {
    private let body = """
    {
      "timezone": "Europe/Berlin",
      "utc_offset_seconds": 7200,
      "current": {"time": "2026-10-24T12:00", "temperature_2m": 14},
      "hourly": {
        "time": ["2026-10-25T01:00", "2026-10-25T02:00", "2026-10-25T03:00",
                 "2026-10-25T04:00", "2026-10-26T12:00"],
        "temperature_2m": [9, 9, 8, 8, 13],
        "relative_humidity_2m": [80, 80, 82, 82, 60],
        "apparent_temperature": [7, 7, 6, 6, 12],
        "precipitation_probability": [0, 0, 0, 0, 10],
        "precipitation": [0, 0, 0, 0, 0],
        "weather_code": [1, 1, 1, 1, 2],
        "wind_speed_10m": [5, 5, 5, 5, 8],
        "wind_direction_10m": [200, 200, 200, 200, 220],
        "is_day": [0, 0, 0, 0, 1]
      },
      "daily": {
        "time": ["2026-10-25", "2026-10-26"],
        "weather_code": [1, 2],
        "temperature_2m_max": [15, 14], "temperature_2m_min": [7, 6],
        "apparent_temperature_max": [14, 13], "apparent_temperature_min": [5, 4],
        "sunrise": ["2026-10-25T08:02", "2026-10-26T08:04"],
        "sunset": ["2026-10-25T17:56", "2026-10-26T17:54"],
        "precipitation_sum": [0, 0], "precipitation_probability_max": [5, 10],
        "wind_speed_10m_max": [10, 12], "wind_gusts_10m_max": [20, 24],
        "wind_direction_10m_dominant": [200, 220]
      }
    }
    """

    private func decoded() throws -> ForecastResponse {
        try JSONDecoder().decode(ForecastResponse.self, from: Data(body.utf8))
    }

    @Test("Every hour stays one real hour from the last, through the change")
    func hoursStayEvenlySpaced() throws {
        let raw = try decoded()
        let parser = raw.timeParser(zone: berlin)
        let dates = try raw.hourly.time.prefix(4).map { try #require(parser.date(from: $0)) }
        for (a, b) in zip(dates, dates.dropFirst()) {
            #expect(abs(b.timeIntervalSince(a) - 3600) < 1)
        }
    }

    @Test("A stamp after the change is the instant Open-Meteo meant, an hour earlier on the clock")
    func afterTheChange() throws {
        let raw = try decoded()
        let parser = raw.timeParser(zone: berlin)
        let noonStamp = try #require(parser.date(from: "2026-10-26T12:00"))
        #expect(noonStamp == utc("2026-10-26T10:00:00Z"))
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = berlin
        #expect(cal.component(.hour, from: noonStamp) == 11)
        // Sunset is read the same way: 17:54 at +02:00 is 16:54 on the clock.
        let sunset = try #require(parser.date(from: raw.daily.sunset[1]))
        #expect(cal.component(.hour, from: sunset) == 16)
        #expect(cal.component(.minute, from: sunset) == 54)
    }

    @Test("Day rows stay calendar days in the zone")
    func daysStayCalendarDays() throws {
        let raw = try decoded()
        let parser = raw.timeParser(zone: berlin)
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = berlin
        let day = try #require(parser.date(from: "2026-10-26"))
        #expect(cal.startOfDay(for: day) == day)
        #expect(cal.component(.day, from: day) == 26)
    }

    @Test("The WeatherNext gap fill lines Open-Meteo's stamps up with Google's labels by instant")
    func gapFillRealignsAcrossTheChange() {
        // Same zone id on both sides, so this used to be an identity, and
        // every Open-Meteo hour after the change sat an hour off Google's.
        let realign = GapFillRealigner(from: berlin, wireOffsetSeconds: 7200, to: berlin)
        #expect(realign.dateTime("2026-10-24T12:00") == "2026-10-24T12:00")
        #expect(realign.dateTime("2026-10-26T12:00") == "2026-10-26T11:00")
        // The repeated hour: two Open-Meteo stamps, one wall-clock label.
        #expect(realign.dateTime("2026-10-25T02:00") == "2026-10-25T02:00")
        #expect(realign.dateTime("2026-10-25T03:00") == "2026-10-25T02:00")
        #expect(realign.date("2026-10-26") == "2026-10-26")
    }
}

// MARK: - Nulls

@Suite("Open-Meteo nulls")
struct OpenMeteoNullTests {
    private let body = """
    {
      "timezone": "America/Denver",
      "utc_offset_seconds": -21600,
      "current": {"time": "2026-09-08T14:00", "temperature_2m": 80, "wind_speed_10m": 9,
                  "wind_gusts_10m": null, "relative_humidity_2m": 30},
      "minutely_15": {"time": ["2026-09-08T14:15", "2026-09-08T14:30", "2026-09-08T14:45"],
                      "precipitation": [0.1, null, 0.3]},
      "hourly": {
        "time": ["2026-09-08T13:00", "2026-09-08T14:00", "2026-09-08T15:00", "2026-09-08T16:00"],
        "temperature_2m": [78, 80, null, 81],
        "relative_humidity_2m": [32, null, 30, 29],
        "apparent_temperature": [78, null, 80, 81],
        "precipitation_probability": [null, 10, 20, 30],
        "precipitation": [0, null, 0, 0.2],
        "weather_code": [1, 2, 2, null],
        "wind_speed_10m": [8, 9, 9, 10],
        "wind_direction_10m": [180, 190, 190, 200],
        "is_day": [1, 1, 1, 1],
        "dew_point_2m": [null, 45, 44, null],
        "visibility": [null, null, null, null]
      },
      "daily": {
        "time": ["2026-09-08", "2026-09-09", "2026-09-10"],
        "weather_code": [2, null, 3],
        "temperature_2m_max": [84, 83, null],
        "temperature_2m_min": [55, 54, 52],
        "apparent_temperature_max": [83, null, 80], "apparent_temperature_min": [54, 53, 50],
        "sunrise": ["2026-09-08T06:35", null, "2026-09-10T06:37"],
        "sunset": ["2026-09-08T19:10", "2026-09-09T19:08", null],
        "precipitation_sum": [0, null, 0], "precipitation_probability_max": [10, null, 20],
        "wind_speed_10m_max": [12, 14, 10], "wind_gusts_10m_max": [20, null, 18],
        "wind_direction_10m_dominant": [190, 200, 210]
      }
    }
    """

    private func decoded() throws -> ForecastResponse {
        try JSONDecoder().decode(ForecastResponse.self, from: Data(body.utf8))
    }

    @Test("A null anywhere no longer fails the whole forecast")
    func decodes() throws {
        _ = try decoded()
    }

    @Test("An hour without a temperature is dropped from every column; other nulls are bridged")
    func hourlyRules() throws {
        let h = try decoded().hourly
        #expect(h.time == ["2026-09-08T13:00", "2026-09-08T14:00", "2026-09-08T16:00"])
        #expect(h.temperature == [78, 80, 81])
        // Feels-like falls back to the hour's own temperature.
        #expect(h.apparentTemperature == [78, 80, 81])
        // Continuous series take the hour before; the first hour the one after.
        #expect(h.humidity == [32, 32, 29])
        #expect(h.precipitationProbability == [10, 10, 30])
        #expect(h.weatherCode == [1, 2, 2])
        // An amount is never borrowed from a neighbour.
        #expect(h.precipitation == [0, 0, 0.2])
        // Dew point: the leading null is bridged from the hour after, and the
        // trailing one ends the column (44 went with its temperature-less hour).
        #expect(h.dewPoint == [45, 45])
        // A column of nothing but nulls is unknown, not zero.
        #expect(h.visibility == nil)
    }

    @Test("A day without its high is dropped; other day nulls take the yesterday row's defaults")
    func dailyRules() throws {
        let d = try decoded().daily
        #expect(d.time == ["2026-09-08", "2026-09-09"])
        #expect(d.weatherCode == [2, 3])
        #expect(d.apparentMax == [83, 83])
        #expect(d.sunrise == ["2026-09-08T06:35", ""])
        #expect(d.sunset == ["2026-09-08T19:10", "2026-09-09T19:08"])
        #expect(d.precipitationSum == [0, 0])
        #expect(d.precipitationProbabilityMax == [10, 0])
        // A missing gust is never below the day's sustained wind.
        #expect(d.windGustMax == [20, 14])
    }

    @Test("Current conditions survive a null gust, and a null nowcast step is dropped, not dry")
    func currentAndNowcast() throws {
        let raw = try decoded()
        #expect(raw.current.windGust == 9)
        #expect(raw.current.apparentTemperature == 80)
        #expect(raw.minutely15?.time == ["2026-09-08T14:15", "2026-09-08T14:45"])
        #expect(raw.minutely15?.precipitation == [0.1, 0.3])
    }
}

// MARK: - Nowcast steps

@Suite("Nowcast steps")
struct NowcastStepTests {
    @Test("Open-Meteo's end-of-step stamp becomes the step's start")
    func stampIsTheEnd() throws {
        let denver = try #require(TimeZone(identifier: "America/Denver"))
        let parser = LocalTimeParser(timezone: denver, wireOffsetSeconds: -21600)
        let points = WeatherService.minutePoints(
            times: ["2026-09-08T14:15", "2026-09-08T14:30", "2026-09-08T14:45"],
            amounts: [0, nil, 0.5], parser: parser)
        // The null step is gone, and 14:45's rain fell from 14:30.
        #expect(points.count == 2)
        #expect(points[0].date == utc("2026-09-08T20:00:00Z"))
        #expect(points[1].date == utc("2026-09-08T20:30:00Z"))
    }

    @Test("Rain stamped at the end of its first wet step is announced at that step's start")
    func rainArrivesOnTime() throws {
        let parser = LocalTimeParser(timezone: .gmt, wireOffsetSeconds: 0)
        let points = WeatherService.minutePoints(
            times: ["2026-09-08T12:15", "2026-09-08T12:30", "2026-09-08T12:45", "2026-09-08T13:00"],
            amounts: [0, 0, 0.6, 0.6], parser: parser)
        let now = utc("2026-09-08T12:05:00Z")
        let nowcast = try #require(RainNowcast.compute(minutely: points, now: now, wetThreshold: 0.12))
        guard case .starting(let start) = nowcast.phase else {
            Issue.record("expected .starting, got \(nowcast.phase)")
            return
        }
        // The 12:45 amount fell between 12:30 and 12:45.
        #expect(start == utc("2026-09-08T12:30:00Z"))
    }
}

// MARK: - Notification fire times

@MainActor
@Suite("Notification fire times")
struct NotificationFireTimeTests {
    private var newYork: Calendar {
        var cal = Calendar(identifier: .gregorian)
        cal.timeZone = TimeZone(identifier: "America/New_York")!
        return cal
    }

    @Test("Tomorrow's 7:30 is 7:30 on the clock across spring forward, not 8:30")
    func springForward() throws {
        let cal = newYork
        // Saturday 2026-03-07, 09:00 EST: today's 7:30 has passed.
        let now = utc("2026-03-07T14:00:00Z")
        let fire = try #require(NotificationPlanner.nextOccurrence(ofMinutes: 7 * 60 + 30, after: now, calendar: cal))
        #expect(fire == utc("2026-03-08T11:30:00Z"))
        #expect(cal.component(.hour, from: fire) == 7)
        #expect(cal.component(.minute, from: fire) == 30)
    }

    @Test("Today's time is used while it is still ahead")
    func laterToday() throws {
        let cal = newYork
        let now = utc("2026-03-07T11:00:00Z")   // 06:00 EST
        let fire = try #require(NotificationPlanner.nextOccurrence(ofMinutes: 7 * 60 + 30, after: now, calendar: cal))
        #expect(fire == utc("2026-03-07T12:30:00Z"))
    }

    @Test("Trigger components carry the place's zone, so they fire on the place's clock")
    func triggerCarriesZone() {
        let cal = newYork
        let components = NotificationPlanner.triggerComponents(utc("2026-03-08T11:30:00Z"), calendar: cal)
        #expect(components.timeZone == cal.timeZone)
        #expect(components.hour == 7)
        #expect(components.minute == 30)
    }
}

// MARK: - iCloud places merge

@Suite("iCloud places merge")
struct CloudPlacesMergeTests {
    private func place(_ name: String, _ lat: Double) -> Place {
        Place(name: name, admin1: nil, country: nil, countryCode: nil,
              latitude: lat, longitude: 0, timezone: nil)
    }

    @Test("With no agreed list yet, nothing is lost: a first sync is a union")
    func firstSyncIsUnion() {
        let a = place("A", 1), b = place("B", 2), c = place("C", 3)
        let merged = CloudSync.mergePlaces(primary: [a, b], secondary: [c, a], base: nil)
        #expect(merged.map(\.name) == ["C", "A", "B"])
    }

    @Test("A city another device added survives this device's push")
    func remoteAdditionSurvivesPush() {
        let a = place("A", 1), b = place("B", 2), c = place("C", 3)
        // This device last agreed on [A, B]; another device has since added C.
        let merged = CloudSync.mergePlaces(primary: [a, b], secondary: [a, b, c],
                                           base: [a.id, b.id])
        #expect(merged.map(\.name) == ["A", "B", "C"])
    }

    @Test("A deletion on either side is honoured, and an unpushed local addition is kept")
    func deletionsAndAdditions() {
        let a = place("A", 1), b = place("B", 2), c = place("C", 3), d = place("D", 4)
        // Pull: the other device deleted B; this device added D and never pushed it.
        let pulled = CloudSync.mergePlaces(primary: [a, c], secondary: [d, a, b, c],
                                           base: [a.id, b.id, c.id])
        #expect(pulled.map(\.name) == ["D", "A", "C"])
        // Push: this device deleted C; the remote still lists it.
        let pushed = CloudSync.mergePlaces(primary: [a, b], secondary: [a, b, c],
                                           base: [a.id, b.id, c.id])
        #expect(pushed.map(\.name) == ["A", "B"])
    }
}

// MARK: - Units

@MainActor
@Suite("Units the labels and recomputations read")
struct DataLayerUnitTests {
    @Test("Snowfall is labelled from the precipitation unit Open-Meteo sent it in")
    func snowfallFollowsPrecipitation() {
        let saved = Fmt.precipUnit
        defer { Fmt.precipUnit = saved }
        Fmt.precipUnit = .mm
        #expect(Fmt.snowfall(8, unit: .fahrenheit) == "8 cm")
        Fmt.precipUnit = .inch
        #expect(Fmt.snowfall(3.4, unit: .celsius) == "3.4 in")
        Fmt.precipUnit = .auto
        #expect(Fmt.snowfall(3.4, unit: .fahrenheit) == "3.4 in")
        #expect(Fmt.snowfall(8, unit: .celsius) == "8 cm")
    }

    @Test("A stale reading takes the hour's own dew point, and recomputes in the bundle's unit")
    func dewPointUnits() {
        let now = Date()
        let fetchedAt = now.addingTimeInterval(-8 * 3600)
        let current = CurrentWeather(
            date: fetchedAt, temperature: 20, apparentTemperature: 20, code: 0, isDay: true,
            humidity: 60, precipitation: 0, cloudCover: 0, pressure: 1013, windSpeed: 3,
            windGust: 5, windDirection: 180, uvIndex: 1, visibility: 16000, dewPoint: 12)
        func bundle(hourDew: Double?, unit: TemperatureUnit?) -> WeatherBundle {
            var hour = HourPoint(date: now, temperature: 30, apparentTemperature: 31, code: 0,
                                 isDay: true, precipitationProbability: 0, precipitation: 0,
                                 windSpeed: 3, windDirection: 180, humidity: 50, uvIndex: 5)
            hour.dewPoint = hourDew
            var b = WeatherBundle(place: Place(name: "T", admin1: nil, country: nil, countryCode: nil,
                                               latitude: 0, longitude: 0, timezone: nil),
                                  timezone: .gmt, current: current, hourly: [hour], daily: [],
                                  airQuality: nil, fetchedAt: fetchedAt)
            b.temperatureUnit = unit
            return b
        }
        #expect(bundle(hourDew: 17.5, unit: .celsius).currentReading(at: now).dewPoint == 17.5)
        // 30 °C at 50% is a dew point near 18.4 °C, whatever the app-wide setting says.
        let recomputed = bundle(hourDew: nil, unit: .celsius).currentReading(at: now).dewPoint ?? 0
        #expect(abs(recomputed - 18.4) < 0.3)
        // Without a recorded unit, the fetched reading's own dew point says which.
        let inferred = bundle(hourDew: nil, unit: nil).currentReading(at: now).dewPoint ?? 0
        #expect(abs(inferred - 18.4) < 0.3)
    }

    @Test("NWS coverage takes in the territories, and only them")
    func nwsCoverage() {
        func place(_ cc: String?) -> Place {
            Place(name: "P", admin1: nil, country: nil, countryCode: cc,
                  latitude: 18.4, longitude: -66.1, timezone: nil)
        }
        for cc in ["US", "PR", "VI", "GU", "MP", "AS", "pr"] {
            #expect(WeatherService.isNWSCovered(place(cc)))
        }
        #expect(WeatherService.isNWSCovered(place(nil)))
        #expect(!WeatherService.isNWSCovered(place("CA")))
        #expect(!WeatherService.isNWSCovered(place("MX")))
    }

    @Test("An alert's URL id and its bare identifier are one key")
    func alertKeys() {
        let url = "https://api.weather.gov/alerts/urn:oid:2.49.0.1.840.0.abc.001.1"
        #expect(RainAlertsService.alertKey(url) == "urn:oid:2.49.0.1.840.0.abc.001.1")
        #expect(RainAlertsService.alertKey("urn:oid:2.49.0.1.840.0.abc.001.1")
                == "urn:oid:2.49.0.1.840.0.abc.001.1")
    }
}
