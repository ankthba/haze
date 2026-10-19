//
//  WidgetPlaceIntent.swift
//  WeatherWidget
//
//  Widget configuration: by default a widget follows the device, but editing
//  it offers the app's saved cities so a widget can be pinned to one. The app
//  mirrors its saved-places list into the App Group; the entity query reads it.
//

import AppIntents
import Foundation

/// The saved-places mirror the app writes. Matches the app's copy in
/// `Weather/Services/WidgetSharing.swift` — keep the two in sync.
nonisolated struct WidgetSavedPlace: Codable {
    let id: String
    let name: String
    let subtitle: String
    let latitude: Double
    let longitude: Double
    var countryCode: String? = nil
}

extension WeatherSnapshotStore {
    /// Called from the entity query's nonisolated async context.
    nonisolated static func readSavedPlaces() -> [WidgetSavedPlace] {
        readPlaces(forKey: "weather_widget_saved_places_v1")
    }

    /// Every place the app has ever offered the picker, most recent first,
    /// kept by the app so a widget pinned to a city since removed from the
    /// list still knows what it is pinned to.
    nonisolated static func readKnownPlaces() -> [WidgetSavedPlace] {
        readPlaces(forKey: "weather_widget_known_places_v1")
    }

    private nonisolated static func readPlaces(forKey key: String) -> [WidgetSavedPlace] {
        guard let data = UserDefaults(suiteName: appGroup)?.data(forKey: key) else { return [] }
        return (try? JSONDecoder().decode([WidgetSavedPlace].self, from: data)) ?? []
    }

    // MARK: Per-place snapshot cache (pinned widgets)

    /// The temperature unit is part of the key, so a unit change is a cache
    /// miss instead of an hour of stale Fahrenheit on a pinned widget.
    private nonisolated static func snapshotKey(forPlaceID id: String, unit: String) -> String {
        "weather_widget_snapshot_v1_place_\(id)_\(unit)"
    }

    nonisolated static func read(forPlaceID id: String, unit: String) -> WeatherWidgetSnapshot? {
        guard let data = UserDefaults(suiteName: appGroup)?
            .data(forKey: snapshotKey(forPlaceID: id, unit: unit)) else { return nil }
        return try? JSONDecoder().decode(WeatherWidgetSnapshot.self, from: data)
    }

    static func cache(_ snapshot: WeatherWidgetSnapshot, forPlaceID id: String, unit: String) {
        guard let data = try? JSONEncoder().encode(snapshot) else { return }
        UserDefaults(suiteName: appGroup)?.set(data, forKey: snapshotKey(forPlaceID: id, unit: unit))
    }
}

// MARK: - Entity

struct WidgetPlaceEntity: AppEntity {
    static let typeDisplayRepresentation: TypeDisplayRepresentation = "City"
    static let defaultQuery = WidgetPlaceQuery()

    let id: String
    let name: String
    let subtitle: String
    let latitude: Double
    let longitude: Double
    let countryCode: String?

    var displayRepresentation: DisplayRepresentation {
        DisplayRepresentation(title: "\(name)",
                              subtitle: subtitle.isEmpty ? nil : "\(subtitle)")
    }

    init(place: WidgetSavedPlace) {
        id = place.id
        name = place.name
        subtitle = place.subtitle
        latitude = place.latitude
        longitude = place.longitude
        countryCode = place.countryCode
    }

    /// A pinned id no list knows any more. `Place.id` is the coordinate
    /// pair itself ("38.846,-77.306"), so the place can still be fetched;
    /// the name comes from the last forecast filed for it, when there is one.
    nonisolated init?(orphanedID id: String) {
        let parts = id.split(separator: ",")
        guard parts.count == 2, let lat = Double(parts[0]), let lon = Double(parts[1]),
              (-90...90).contains(lat), (-180...180).contains(lon) else { return nil }
        self.id = id
        latitude = lat
        longitude = lon
        countryCode = nil
        subtitle = ""
        let filed = ["fahrenheit", "celsius"].lazy
            .compactMap { WeatherSnapshotStore.read(forPlaceID: id, unit: $0)?.locationName }
            .first
        name = filed ?? "Pinned City"
    }
}

struct WidgetPlaceQuery: EntityQuery {
    /// Saved cities first, then the archive of removed ones, then the id
    /// itself. Answering with nothing would quietly turn a widget pinned to
    /// a removed city into one that follows the device.
    func entities(for identifiers: [String]) async throws -> [WidgetPlaceEntity] {
        let saved = WeatherSnapshotStore.readSavedPlaces()
        let known = WeatherSnapshotStore.readKnownPlaces()
        return identifiers.compactMap { id in
            if let place = saved.first(where: { $0.id == id }) ?? known.first(where: { $0.id == id }) {
                return WidgetPlaceEntity(place: place)
            }
            return WidgetPlaceEntity(orphanedID: id)
        }
    }

    func suggestedEntities() async throws -> [WidgetPlaceEntity] {
        WeatherSnapshotStore.readSavedPlaces().map(WidgetPlaceEntity.init(place:))
    }
}

// MARK: - Configuration intent

struct WidgetPlaceIntent: WidgetConfigurationIntent {
    static let title: LocalizedStringResource = "City"
    static let description = IntentDescription("Choose which city this widget shows.")

    /// nil = follow the device (the app's current location snapshot).
    @Parameter(title: "City")
    var place: WidgetPlaceEntity?
}
