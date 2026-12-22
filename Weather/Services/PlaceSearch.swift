//
//  PlaceSearch.swift
//  Weather
//
//  Finding a place from whatever was typed. Two sources answer at once: the
//  Open-Meteo gazetteer, which knows how big each town is and is good at half
//  a name ("lon", "san fran"), and Apple Maps, which forgives spelling and
//  understands "paris texas", postcodes, airports, parks and addresses. Their
//  answers are merged into one list, likeliest first.
//

import Foundation
import MapKit
import Observation

nonisolated struct PlaceHit: Identifiable, Hashable {
    enum Kind: Hashable {
        case town, airport, nature, address

        var symbol: String {
            switch self {
            case .town:    "mappin"
            case .airport: "airplane"
            case .nature:  "leaf"
            case .address: "mappin.and.ellipse"
            }
        }
    }

    var place: Place
    var kind: Kind = .town
    var score: Double
    var id: String { place.id }
}

/// One search field's state, shared by the iPhone's page and the wide
/// layout's column so both find the same things.
@MainActor
@Observable
final class PlaceSearch {
    enum Status { case idle, searching, done, failed }

    var query = "" {
        didSet { if query != oldValue { schedule() } }
    }
    private(set) var hits: [PlaceHit] = []
    private(set) var status = Status.idle

    var trimmed: String { query.trimmingCharacters(in: .whitespacesAndNewlines) }
    var isActive: Bool { trimmed.count >= 2 }

    /// What to say with nothing to list.
    var emptyMessage: String {
        status == .failed ? "Couldn't search. Check your connection."
            : "No places called \u{201C}\(trimmed)\u{201D}."
    }

    private var task: Task<Void, Never>?

    init() {
        #if DEBUG
        // `-hazeSearch paris`: opens with that already typed.
        if let typed = UserDefaults.standard.string(forKey: "hazeSearch") {
            query = typed
            schedule()
        }
        #endif
    }

    func clear() {
        query = ""
    }

    func schedule(immediately: Bool = false) {
        task?.cancel()
        let text = trimmed
        guard text.count >= 2 else {
            hits = []
            status = .idle
            return
        }
        status = .searching
        task = Task {
            if !immediately { try? await Task.sleep(for: .milliseconds(220)) }
            guard !Task.isCancelled else { return }

            // Whichever source answers first is shown at once; the other's
            // answers are folded in when they land.
            var towns: [PlaceHit]?, maps: [PlaceHit]?
            await withTaskGroup(of: (isMaps: Bool, found: [PlaceHit]?).self) { group in
                group.addTask { (false, await Self.gazetteer(text)) }
                group.addTask { (true, await Self.appleMaps(text)) }
                for await answer in group {
                    guard !Task.isCancelled else { return }
                    if answer.isMaps { maps = answer.found } else { towns = answer.found }
                    let merged = PlaceRanking.merge(towns: towns ?? [], maps: maps ?? [])
                    if !merged.isEmpty { hits = merged }
                }
            }
            guard !Task.isCancelled else { return }
            hits = PlaceRanking.merge(towns: towns ?? [], maps: maps ?? [])
            // Empty-handed with a source unheard from isn't "no such place".
            status = hits.isEmpty && (towns == nil || maps == nil) ? .failed : .done
        }
    }

    // MARK: - Sources

    /// Nil when it couldn't be asked, empty when it knows nothing.
    private nonisolated static func gazetteer(_ text: String) async -> [PlaceHit]? {
        guard let found = try? await GeocodingService().search(text) else { return nil }
        return found.enumerated().map { index, town in
            PlaceHit(place: town.place, score: PlaceRanking.townScore(
                name: town.place.name, population: town.population, rank: index, query: text))
        }
    }

    /// Towns and addresses in one request, landmarks in another: asked for
    /// together, a misspelt "new yrok" comes back as three New York hotels.
    private nonisolated static func appleMaps(_ text: String) async -> [PlaceHit]? {
        async let towns = appleMaps(text, .address)
        // Maps answers only so many requests a minute, and a few letters name
        // no landmark.
        async let sights = text.count < 4 ? [] : appleMaps(text, .pointOfInterest)
        let (found, seen) = await (towns, sights)
        if found == nil, seen == nil { return nil }
        return (found ?? []) + (seen ?? [])
    }

    private nonisolated static func appleMaps(_ text: String,
                                              _ kind: MKLocalSearch.ResultType) async -> [PlaceHit]? {
        let request = MKLocalSearch.Request()
        request.naturalLanguageQuery = text
        request.resultTypes = kind
        if kind == .pointOfInterest {
            // Somewhere you might want the weather for, not somewhere to eat.
            request.pointOfInterestFilter = MKPointOfInterestFilter(including: [
                .airport, .nationalPark, .park, .beach, .campground, .marina,
                .landmark, .castle, .nationalMonument, .skiing, .hiking])
        }
        // The whole world, so a search made in Ohio still finds Osaka.
        request.region = MKCoordinateRegion(.world)
        do {
            let response = try await MKLocalSearch(request: request).start()
            return response.mapItems.prefix(kind == .address ? 5 : 3).enumerated().compactMap { index, item in
                hit(for: item, rank: index, query: text)
            }
        } catch let error as MKError where error.code == .placemarkNotFound {
            return []
        } catch {
            return nil
        }
    }

    private nonisolated static func hit(for item: MKMapItem, rank: Int, query: String) -> PlaceHit? {
        let mark = item.placemark
        guard let name = item.name ?? mark.locality, !name.isEmpty else { return nil }
        let state = USStates.expand(mark.administrativeArea, countryCode: mark.countryCode)
        let town = mark.locality
        // A town goes by its own name; anything inside one also says which.
        let isTown = item.pointOfInterestCategory == nil && (town == nil || town == name)
        let region: String? = isTown || town == nil || town == state
            ? (state == name ? nil : state)
            : [town, state].compactMap { $0 }.joined(separator: ", ")

        let kind: PlaceHit.Kind = switch item.pointOfInterestCategory {
        case .airport?: .airport
        case .nationalPark?, .park?, .beach?, .campground?: .nature
        case nil: isTown ? .town : .address
        default: .address
        }
        let place = Place(name: name, admin1: region, country: mark.country,
                          countryCode: mark.countryCode,
                          latitude: mark.coordinate.latitude, longitude: mark.coordinate.longitude,
                          timezone: item.timeZone?.identifier)
        guard let score = PlaceRanking.mapScore(
            name: name, region: [town, state, mark.administrativeArea, mark.country].compactMap { $0 },
            isTown: isTown, isSight: item.pointOfInterestCategory != nil,
            isAirport: kind == .airport, rank: rank, query: query)
        else { return nil }
        return PlaceHit(place: place, kind: kind, score: score)
    }
}

/// How likely each answer is to be the one meant. The scale is the town's
/// size: a city of a million that starts with what was typed scores about six.
nonisolated enum PlaceRanking {
    static func words(_ text: String) -> [String] {
        text.folding(options: [.diacriticInsensitive, .caseInsensitive], locale: nil)
            .components(separatedBy: CharacterSet.alphanumerics.inverted)
            .filter { !$0.isEmpty }
    }

    static func townScore(name: String, population: Int?, rank: Int, query: String) -> Double {
        let typed = words(query).joined(separator: " ")
        let own = words(name).joined(separator: " ")
        var score = log10(Double(population ?? 0) + 10)
        if own == typed { score += 1.2 }
        else if !own.hasPrefix(typed) {
            // The gazetteer's first answer is often a nickname, a postcode or
            // an airport's code ("nyc", "LAX") that the name doesn't show.
            score += rank == 0 ? 2 : -2.5
        }
        return score
    }

    /// Nil for a landmark whose name isn't what was typed.
    static func mapScore(name: String, region: [String], isTown: Bool, isSight: Bool, isAirport: Bool,
                         rank: Int, query: String) -> Double? {
        let own = words(name), around = Set(region.flatMap(words))
        var usesName = false, usesRegion = false, matches = true
        for word in words(query) {
            if own.contains(where: { $0.hasPrefix(word) }) { usesName = true }
            else if around.contains(word) { usesRegion = true }
            else { matches = false }
        }
        let step = 0.6 * Double(rank)
        if isSight {
            guard matches, usesName else { return nil }
            return (isAirport ? 6.5 : 5.9) - step
        }
        // "paris texas": a name and where it is, both borne out, is no guess.
        if matches, usesName, usesRegion { return (isTown ? 9 : 5) - step }
        if matches, usesName { return (isTown ? 6.3 : 4) - step }
        // Nothing typed is in the name, but Maps put it first: a misspelling,
        // a postcode, a name in another language.
        return (rank == 0 ? 6.6 : 3.5) - step
    }

    /// One list, best first, with a place both sources know listed once and
    /// trusted more for it.
    static func merge(towns: [PlaceHit], maps: [PlaceHit], limit: Int = 12) -> [PlaceHit] {
        var list: [PlaceHit] = []
        for hit in towns + maps {
            if let twin = list.firstIndex(where: { isSame($0, hit) }) {
                list[twin].score = max(list[twin].score, hit.score) + 0.8
            } else {
                list.append(hit)
            }
        }
        // Stable for equal scores, so rows don't trade places as answers land.
        return Array(list.enumerated()
            .sorted { ($0.element.score, -$0.offset) > ($1.element.score, -$1.offset) }
            .map(\.element).prefix(limit))
    }

    private static func isSame(_ a: PlaceHit, _ b: PlaceHit) -> Bool {
        if a.id == b.id { return true }
        guard a.kind == .town, b.kind == .town else { return false }
        guard abs(a.place.latitude - b.place.latitude) < 0.3,
              abs(a.place.longitude - b.place.longitude) < 0.4 else { return false }
        return words(a.place.name) == words(b.place.name)
    }
}
