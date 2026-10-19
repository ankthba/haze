//
//  PlaceSummaries.swift
//  HazeMac
//
//  The temperature and condition beside each saved place in the sidebar. Most
//  come free: the forecast cache already holds a recent bundle for any place
//  that's been opened. The rest are the smallest request the current source
//  answers (current temperature and code only), fetched one at a time and no
//  more than once a quarter hour per place, so a long sidebar never turns into
//  a burst of traffic. The last known values are kept between launches so the
//  sidebar is never blank on opening.
//

import Foundation
import Observation

@MainActor
@Observable
final class PlaceSummaries {
    struct Summary: Codable {
        let temperature: Double
        let code: Int
        let isDay: Bool
        let fetchedAt: Date

        var condition: WeatherCondition { WeatherCondition(code: code, isDay: isDay) }
    }

    private struct Stored: Codable {
        let unit: TemperatureUnit
        /// Absent in files written before the source could change; those
        /// were all Open-Meteo.
        var source: ForecastSource?
        let summaries: [String: Summary]
    }

    private static let key = "mac_sidebar_summaries_v1"
    /// How long a reading stays good enough for a glance in a list. Not
    /// private only because it is the default `snapshotMaxAge`.
    nonisolated static let freshFor: TimeInterval = 15 * 60

    private(set) var byPlace: [String: Summary] = [:]
    private var unit: TemperatureUnit?
    private var source: ForecastSource = .classic
    private var inFlight = false
    /// A pass asked for while another was running. Dropping it lost exactly
    /// the pass that mattered: flip °F to °C just after launch and the forced
    /// refresh bounced off the launch pass, which went on writing Fahrenheit
    /// readings (and flipping the stored unit back) for a quarter hour beside
    /// a Celsius page. It runs as soon as the current pass stops.
    private var pending: (places: [Place], units: WeatherCache.Units, force: Bool, snapshotMaxAge: TimeInterval)?
    private let service = WeatherService()

    init() {
        guard let data = UserDefaults.standard.data(forKey: Self.key),
              let stored = try? JSONDecoder().decode(Stored.self, from: data) else { return }
        unit = stored.unit
        source = stored.source ?? .classic
        byPlace = stored.summaries
    }

    func summary(for place: Place) -> Summary? { byPlace[place.id] }

    /// A full bundle just landed for this place; its numbers are the freshest
    /// anyone has.
    ///
    /// A WeatherNext page that fell back to Classic Haze (it carries a
    /// notice) is still the answer to the source the sidebar is following,
    /// so it never switches the sidebar's source and wipes every row.
    func note(_ bundle: WeatherBundle, unit: TemperatureUnit) {
        let pageSource = bundle.sourceNotice != nil ? source : (bundle.source ?? .classic)
        adopt(unit: unit, source: pageSource)
        record(bundle)
    }

    private func record(_ bundle: WeatherBundle) {
        let current = bundle.current
        byPlace[bundle.place.id] = Summary(temperature: current.temperature,
                                           code: current.code,
                                           isDay: current.isDay,
                                           fetchedAt: bundle.fetchedAt)
        persist()
    }

    /// Bring every listed place up to date, cache first, network second.
    ///
    /// `snapshotMaxAge` is passed through to the WeatherNext path: a stored
    /// Google snapshot no older than this answers with no call at all. It is
    /// deliberately not tied to `force`, which means "the unit or source
    /// changed, so the known values are wrong"; a unit change is exactly the
    /// case the snapshot exists for, since the adapter converts locally.
    func refresh(places: [Place], units: WeatherCache.Units, force: Bool = false,
                 snapshotMaxAge: TimeInterval = PlaceSummaries.freshFor) async {
        adopt(unit: units.temperature, source: units.source)
        guard !inFlight else {
            // The newest request wins, and a forced one stays forced.
            pending = (places, units, force || (pending?.force ?? false), snapshotMaxAge)
            return
        }
        inFlight = true
        defer { inFlight = false }

        var next: (places: [Place], units: WeatherCache.Units, force: Bool, snapshotMaxAge: TimeInterval)?
            = (places, units, force, snapshotMaxAge)
        while let pass = next {
            await run(pass.places, units: pass.units, force: pass.force,
                      snapshotMaxAge: pass.snapshotMaxAge)
            if Task.isCancelled { return }
            next = pending
            pending = nil
        }
    }

    /// One pass, one place at a time. It stops the moment the units or the
    /// source it was started for are no longer the sidebar's, so a reading in
    /// the old unit is never filed beside the new one.
    private func run(_ places: [Place], units: WeatherCache.Units, force: Bool,
                     snapshotMaxAge: TimeInterval) async {
        func isCurrent() -> Bool { units.temperature == unit && units.source == source }
        for place in places {
            if Task.isCancelled { return }
            guard isCurrent() else { break }
            if !force, let known = byPlace[place.id],
               Date().timeIntervalSince(known.fetchedAt) < Self.freshFor { continue }

            // Keyed by these very units, so the cache answers in them; filed
            // without `note`, which would adopt the bundle's own source.
            if let cached = await WeatherCache.shared.bundle(for: place, units: units),
               Date().timeIntervalSince(cached.fetchedAt) < 2 * Self.freshFor {
                guard isCurrent() else { break }
                record(cached)
                continue
            }

            if let current = try? await service.fetchCurrentSummary(
                for: place, temperatureUnit: units.temperature, source: units.source,
                maxAge: snapshotMaxAge) {
                guard isCurrent() else { break }
                byPlace[place.id] = Summary(temperature: current.temperature,
                                            code: current.code,
                                            isDay: current.isDay,
                                            fetchedAt: Date())
                persist()
            }
            // Spaced out on purpose; the sidebar is a glance, not a dashboard.
            try? await Task.sleep(for: .milliseconds(250))
        }
    }

    /// Readings are in whatever unit, and from whatever source, was current
    /// when they were fetched; a change of either throws them away rather
    /// than showing 72 under a °C label or Open-Meteo's number beside a
    /// WeatherNext page.
    private func adopt(unit newUnit: TemperatureUnit, source newSource: ForecastSource) {
        guard unit != newUnit || source != newSource else { return }
        if unit != nil { byPlace = [:] }
        unit = newUnit
        source = newSource
        persist()
    }

    private func persist() {
        guard let unit,
              let data = try? JSONEncoder().encode(Stored(unit: unit, source: source, summaries: byPlace))
        else { return }
        UserDefaults.standard.set(data, forKey: Self.key)
    }
}
