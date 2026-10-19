//
//  OpenMeteoResponse.swift
//  Weather
//
//  Decodable mirrors of the Open-Meteo JSON wire format. WeatherNextService
//  builds the same shape from Google's answer, and OpenMeteoGapFill splices
//  into it, which is why several fields are `var` rather than `let`.
//

import Foundation

struct ForecastResponse: Decodable {
    let timezone: String
    let utcOffsetSeconds: Int
    /// Metres above sea level at the grid cell; the UV model adds a little
    /// per kilometre of thinner air. `var`: WeatherNext has no elevation and
    /// the gap fill supplies it (see OpenMeteoGapFill.swift).
    var elevation: Double?
    let current: Current
    // `var`: the NBM overlay and the gap fill splice into these; see
    // NBMOverlay.swift and OpenMeteoGapFill.swift.
    var hourly: Hourly
    var daily: Daily
    /// 15-minute precipitation for the next ~3 h; optional because the model
    /// only covers some regions and the key is absent elsewhere. `var`: under
    /// WeatherNext the gap fill provides it.
    var minutely15: Minutely15?
    /// How the local stamps map to instants. Open-Meteo writes every one at
    /// the single offset it reports (`utcOffsetSeconds`), the offset in force
    /// when it answered, even past a DST change inside the window; the
    /// WeatherNext adapter writes true wall-clock time in its zone and sets
    /// this false. Not a wire field: anything decoded is Open-Meteo's.
    var stampsUseFixedOffset = true

    enum CodingKeys: String, CodingKey {
        case timezone
        case utcOffsetSeconds = "utc_offset_seconds"
        case elevation
        case current, hourly, daily
        case minutely15 = "minutely_15"
    }

    /// The parser for this response's stamps, with `zone` (the IANA zone)
    /// drawing the calendar days. See LocalTimeParser.
    nonisolated func timeParser(zone: TimeZone) -> LocalTimeParser {
        LocalTimeParser(timezone: zone,
                        wireOffsetSeconds: stampsUseFixedOffset ? utcOffsetSeconds : nil)
    }

    struct Minutely15: Decodable {
        let time: [String]
        let precipitation: [Double]
    }

    struct Current: Decodable {
        let time: String
        let temperature: Double
        let humidity: Double
        let apparentTemperature: Double
        let isDay: Int
        let precipitation: Double
        let weatherCode: Int
        let cloudCover: Double
        let pressure: Double
        let windSpeed: Double
        let windDirection: Double
        let windGust: Double

        enum CodingKeys: String, CodingKey {
            case time
            case temperature = "temperature_2m"
            case humidity = "relative_humidity_2m"
            case apparentTemperature = "apparent_temperature"
            case isDay = "is_day"
            case precipitation
            case weatherCode = "weather_code"
            case cloudCover = "cloud_cover"
            case pressure = "pressure_msl"
            case windSpeed = "wind_speed_10m"
            case windDirection = "wind_direction_10m"
            case windGust = "wind_gusts_10m"
        }
    }

    /// `var` fields are the ones the NBM overlay may splice calibrated values
    /// into for US locations (see NBMOverlay.swift), plus the cloud columns
    /// the gap fill completes under WeatherNext (see OpenMeteoGapFill.swift).
    /// The time axis and the remaining columns are `var` for one reason only:
    /// under WeatherNext the gap fill appends whole Open-Meteo hours wherever
    /// Google's series has none (quota, a shorter horizon, a failed page),
    /// and an appended row has to reach every column at once.
    struct Hourly: Decodable {
        var time: [String]
        var temperature: [Double]
        var humidity: [Double]
        var apparentTemperature: [Double]
        var precipitationProbability: [Int]
        var precipitation: [Double]
        var weatherCode: [Int]
        var windSpeed: [Double]
        var windDirection: [Double]
        var isDay: [Int]
        /// Total cloud cover, percent. The classic request does not ask for
        /// it (the layers below carry more information), so it is absent
        /// there; the WeatherNext adapter fills it with Google's per-hour
        /// total, which the gap fill scales Open-Meteo's layers against.
        var cloudCover: [Double]?
        /// Optional: these joined the request later, and absence must not
        /// fail the whole decode.
        var dewPoint: [Double]?
        var visibility: [Double]?
        /// Element-optional: under WeatherNext the layers are spliced in hour
        /// by hour from Open-Meteo, and an hour with no usable layer data must
        /// read as "unknown" for that hour alone, not sink the whole column.
        var cloudCoverLow: [Double?]?
        var cloudCoverMid: [Double?]?
        var cloudCoverHigh: [Double?]?

        enum CodingKeys: String, CodingKey {
            case time
            case temperature = "temperature_2m"
            case humidity = "relative_humidity_2m"
            case apparentTemperature = "apparent_temperature"
            case precipitationProbability = "precipitation_probability"
            case precipitation
            case weatherCode = "weather_code"
            case windSpeed = "wind_speed_10m"
            case windDirection = "wind_direction_10m"
            case isDay = "is_day"
            case cloudCover = "cloud_cover"
            case dewPoint = "dew_point_2m"
            case visibility
            case cloudCoverLow = "cloud_cover_low"
            case cloudCoverMid = "cloud_cover_mid"
            case cloudCoverHigh = "cloud_cover_high"
        }
    }

    /// Everything here is `var`: the NBM overlay splices calibrated values
    /// into the temperature, probability and wind columns for US locations
    /// (see NBMOverlay.swift), and under WeatherNext the gap fill prepends a
    /// whole pre-today row to every column at once (see OpenMeteoGapFill.swift).
    struct Daily: Decodable {
        var time: [String]
        var weatherCode: [Int]
        var tempMax: [Double]
        var tempMin: [Double]
        var apparentMax: [Double]
        var apparentMin: [Double]
        var sunrise: [String]
        var sunset: [String]
        var precipitationSum: [Double]
        var precipitationProbabilityMax: [Int]
        var windSpeedMax: [Double]
        var windGustMax: [Double]
        var windDirectionDominant: [Double]
        /// Optional for the same forward-compatibility reason as the hourly pair.
        var snowfallSum: [Double]?

        enum CodingKeys: String, CodingKey {
            case time
            case weatherCode = "weather_code"
            case tempMax = "temperature_2m_max"
            case tempMin = "temperature_2m_min"
            case apparentMax = "apparent_temperature_max"
            case apparentMin = "apparent_temperature_min"
            case sunrise, sunset
            case precipitationSum = "precipitation_sum"
            case precipitationProbabilityMax = "precipitation_probability_max"
            case windSpeedMax = "wind_speed_10m_max"
            case windGustMax = "wind_gusts_10m_max"
            case windDirectionDominant = "wind_direction_10m_dominant"
            case snowfallSum = "snowfall_sum"
        }
    }
}

// MARK: - Null-tolerant decoding

// Open-Meteo answers null for any element a model does not cover: a far hour
// past one model's horizon, a visibility the blend lacks, a 15-minute step
// outside the nowcast, a gust or a probability a day has no ensemble for.
// Decoded element-strict, a single null failed the decode and took the whole
// forecast with it. Each column is now read element-optional and resolved
// here, at the door, so the stored shapes (and everything built on them: the
// NBM overlay, the gap fill, the WeatherNext adapter) are unchanged.
//
//  * An hour without a temperature, or a day without both its high and its
//    low, is dropped from every column at once. There is no honest stand-in
//    for the headline number; the gap fill follows the same rule.
//  * Other hourly nulls take the nearest earlier value in their column (the
//    first hours the nearest later one): these are continuous series and the
//    neighbouring hour is the best estimate there is. Precipitation amounts
//    read as zero instead, since a shower in one hour says nothing about the
//    next. A column with no values at all takes a neutral default.
//  * Day rows take the gap fill's yesterday-row defaults: overcast for a
//    missing code, the day's own temperature for a missing feels-like, zero
//    for amounts, chances and winds, the day's sustained wind for a missing
//    gust (never a gust below it), and "" for a sun time, which the parser
//    reads as no event.
//  * Dew point, visibility and total cover keep the gap fill's rule for the
//    columns whose readers treat a short column as unknown from its end:
//    interior holes are bridged, a trailing run of nulls ends the column,
//    and a column of nothing but nulls is absent.
//  * A 15-minute step with a null amount is dropped with its stamp: a gap in
//    the nowcast must not read as a dry quarter hour.
//  * Current conditions still need their time and temperature; any other
//    null there takes the same neutral defaults as a day row.

nonisolated enum OpenMeteoNulls {
    /// Every null takes the nearest earlier value, leading nulls the nearest
    /// later one, and an all-null column `fallback`.
    static func bridged<T>(_ column: [T?], fallback: T) -> [T] {
        guard let first = column.lazy.compactMap({ $0 }).first else {
            return column.map { _ in fallback }
        }
        var last = first
        return column.map { value in
            if let value { last = value }
            return last
        }
    }

    /// Interior holes bridged, a trailing run of nulls cut, all-null absent.
    static func prefix(_ column: [Double?]) -> [Double]? {
        guard !column.isEmpty else { return [] }
        guard let lastValued = column.lastIndex(where: { $0 != nil }) else { return nil }
        return bridged(Array(column[...lastValued]), fallback: 0)
    }

    /// `raw` read at `rows`, nil wherever it is short.
    static func pick<T>(_ raw: [T?], at rows: [Int]) -> [T?] {
        rows.map { $0 < raw.count ? raw[$0] : nil }
    }
}

extension ForecastResponse.Minutely15 {
    nonisolated init(from decoder: Decoder) throws {
        enum Keys: String, CodingKey { case time, precipitation }
        let c = try decoder.container(keyedBy: Keys.self)
        let stamps = try c.decode([String].self, forKey: .time)
        let amounts = try c.decode([Double?].self, forKey: .precipitation)
        var time: [String] = [], precipitation: [Double] = []
        for (i, stamp) in stamps.enumerated() {
            guard i < amounts.count, let amount = amounts[i] else { continue }
            time.append(stamp)
            precipitation.append(amount)
        }
        self.init(time: time, precipitation: precipitation)
    }
}

extension ForecastResponse.Current {
    nonisolated init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        time = try c.decode(String.self, forKey: .time)
        temperature = try c.decode(Double.self, forKey: .temperature)
        humidity = try c.decodeIfPresent(Double.self, forKey: .humidity) ?? 0
        apparentTemperature = try c.decodeIfPresent(Double.self, forKey: .apparentTemperature) ?? temperature
        isDay = try c.decodeIfPresent(Int.self, forKey: .isDay) ?? 1
        precipitation = try c.decodeIfPresent(Double.self, forKey: .precipitation) ?? 0
        weatherCode = try c.decodeIfPresent(Int.self, forKey: .weatherCode) ?? 3
        cloudCover = try c.decodeIfPresent(Double.self, forKey: .cloudCover) ?? 0
        pressure = try c.decodeIfPresent(Double.self, forKey: .pressure) ?? 0
        windSpeed = try c.decodeIfPresent(Double.self, forKey: .windSpeed) ?? 0
        windDirection = try c.decodeIfPresent(Double.self, forKey: .windDirection) ?? 0
        windGust = try c.decodeIfPresent(Double.self, forKey: .windGust) ?? windSpeed
    }
}

extension ForecastResponse.Hourly {
    nonisolated init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let stamps = try c.decode([String].self, forKey: .time)
        let temperatures = try c.decode([Double?].self, forKey: .temperature)
        // The hours that have a temperature; every column is read at these.
        let rows = stamps.indices.filter { $0 < temperatures.count && temperatures[$0] != nil }
        func column<T: Decodable>(_ key: CodingKeys) throws -> [T?] {
            OpenMeteoNulls.pick(try c.decode([T?].self, forKey: key), at: rows)
        }
        func optionalColumn<T: Decodable>(_ key: CodingKeys) throws -> [T?]? {
            try c.decodeIfPresent([T?].self, forKey: key).map { OpenMeteoNulls.pick($0, at: rows) }
        }

        time = rows.map { stamps[$0] }
        temperature = rows.compactMap { temperatures[$0] }
        let apparent: [Double?] = try column(.apparentTemperature)
        apparentTemperature = zip(apparent, temperature).map { $0 ?? $1 }
        humidity = OpenMeteoNulls.bridged(try column(.humidity), fallback: 0)
        precipitationProbability = OpenMeteoNulls.bridged(try column(.precipitationProbability), fallback: 0)
        precipitation = (try column(.precipitation) as [Double?]).map { $0 ?? 0 }
        weatherCode = OpenMeteoNulls.bridged(try column(.weatherCode), fallback: 3)
        windSpeed = OpenMeteoNulls.bridged(try column(.windSpeed), fallback: 0)
        windDirection = OpenMeteoNulls.bridged(try column(.windDirection), fallback: 0)
        isDay = OpenMeteoNulls.bridged(try column(.isDay), fallback: 1)
        cloudCover = try optionalColumn(.cloudCover).flatMap(OpenMeteoNulls.prefix)
        dewPoint = try optionalColumn(.dewPoint).flatMap(OpenMeteoNulls.prefix)
        visibility = try optionalColumn(.visibility).flatMap(OpenMeteoNulls.prefix)
        cloudCoverLow = try optionalColumn(.cloudCoverLow)
        cloudCoverMid = try optionalColumn(.cloudCoverMid)
        cloudCoverHigh = try optionalColumn(.cloudCoverHigh)
    }
}

extension ForecastResponse.Daily {
    nonisolated init(from decoder: Decoder) throws {
        let c = try decoder.container(keyedBy: CodingKeys.self)
        let stamps = try c.decode([String].self, forKey: .time)
        let highs = try c.decode([Double?].self, forKey: .tempMax)
        let lows = try c.decode([Double?].self, forKey: .tempMin)
        let rows = stamps.indices.filter { i in
            i < highs.count && i < lows.count && highs[i] != nil && lows[i] != nil
        }
        func column<T: Decodable>(_ key: CodingKeys) throws -> [T?] {
            OpenMeteoNulls.pick(try c.decode([T?].self, forKey: key), at: rows)
        }

        time = rows.map { stamps[$0] }
        tempMax = rows.compactMap { highs[$0] }
        tempMin = rows.compactMap { lows[$0] }
        weatherCode = (try column(.weatherCode) as [Int?]).map { $0 ?? 3 }
        apparentMax = zip(try column(.apparentMax) as [Double?], tempMax).map { $0 ?? $1 }
        apparentMin = zip(try column(.apparentMin) as [Double?], tempMin).map { $0 ?? $1 }
        sunrise = (try column(.sunrise) as [String?]).map { $0 ?? "" }
        sunset = (try column(.sunset) as [String?]).map { $0 ?? "" }
        precipitationSum = (try column(.precipitationSum) as [Double?]).map { $0 ?? 0 }
        precipitationProbabilityMax = (try column(.precipitationProbabilityMax) as [Int?]).map { $0 ?? 0 }
        windSpeedMax = (try column(.windSpeedMax) as [Double?]).map { $0 ?? 0 }
        windGustMax = zip(try column(.windGustMax) as [Double?], windSpeedMax).map { $0 ?? $1 }
        windDirectionDominant = (try column(.windDirectionDominant) as [Double?]).map { $0 ?? 0 }
        snowfallSum = try c.decodeIfPresent([Double?].self, forKey: .snowfallSum)
            .map { OpenMeteoNulls.pick($0, at: rows).map { $0 ?? 0 } }
    }
}

struct AirQualityResponse: Decodable {
    let current: Current

    struct Current: Decodable {
        let usAQI: Double?
        let pm25: Double?
        let pm10: Double?
        let ozone: Double?
        let no2: Double?

        enum CodingKeys: String, CodingKey {
            case usAQI = "us_aqi"
            case pm25 = "pm2_5"
            case pm10
            case ozone
            case no2 = "nitrogen_dioxide"
        }
    }
}
