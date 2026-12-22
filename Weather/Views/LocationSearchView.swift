//
//  LocationSearchView.swift
//  Weather
//
//  Search + saved locations manager presented as a sheet.
//

import SwiftUI

struct LocationSearchView: View {
    @Bindable var viewModel: WeatherViewModel
    @Environment(\.dismiss) private var dismiss
    /// On the iPhone Duo the close button stands in the rail.
    @Environment(\.controlRailEdge) private var railEdge

    @State private var search = PlaceSearch()
    /// The weather in each saved place, as the wide layout's column shows it.
    @State private var summaries = PlaceSummaries()

    // Sky derived from the current data, with safe fallbacks for a nil bundle.
    private var skyCondition: WeatherCondition {
        viewModel.bundle?.current.condition ?? WeatherCondition(code: 1, isDay: true)
    }
    private var skySunrise: Date? { viewModel.bundle?.today?.sunrise }
    private var skySunset: Date? { viewModel.bundle?.today?.sunset }

    private let rowBackground = Color.white.opacity(0.06)

    var body: some View {
        ZStack {
            SkyBackground(condition: skyCondition,
                          now: Date(),
                          sunrise: skySunrise,
                          sunset: skySunset)

            List {
                // The title scrolls away with the content, like Settings,
                // instead of staying pinned above the list.
                titleRow

                if !search.isActive {
                    currentLocationButton
                    savedSection
                } else {
                    resultsSection
                }
            }
            .groupedListStyle()
            .scrollContentBackground(.hidden)
            .safeAreaInset(edge: .top) { Color.clear.frame(height: Platform.sheetTopInset) }
            .safeAreaInset(edge: .bottom) { searchBar }

            // Rows dissolve into the status bar instead of colliding with it.
            TopScrollBlur(maxRadius: 8, height: 72)
                .allowsHitTesting(false)

            if railEdge == nil { topBar }
        }
        .colorScheme(.dark)
        .presentationDragIndicator(.visible)
        .presentationBackground(.clear)
        .railItems(railEdge == nil ? [] : [.close { dismiss() }])
        .task {
            if let bundle = viewModel.bundle {
                summaries.note(bundle, unit: viewModel.temperatureUnit)
            }
            await summaries.refresh(
                places: viewModel.savedPlaces,
                units: WeatherCache.Units(temperature: viewModel.temperatureUnit,
                                          speed: viewModel.speedUnit,
                                          precip: viewModel.precipUnit,
                                          source: viewModel.effectiveSource),
                snapshotMaxAge: TimeInterval(viewModel.refreshMinutes * 60))
        }
    }

    private func pick(_ place: Place) {
        Haptics.tap()
        // Away at once; the page says it's loading.
        dismiss()
        Task { await viewModel.select(place) }
    }

    // MARK: - Title, top bar (close) and bottom search

    private var titleRow: some View {
        Text("Locations")
            .font(.serif(.largeTitle))
            .foregroundStyle(.white)
            .listRowBackground(Color.clear)
            .listRowSeparator(.hidden)
            .listRowInsets(EdgeInsets(top: 12, leading: 4, bottom: 6, trailing: 0))
    }

    private var topBar: some View {
        VStack {
            HStack {
                Spacer()
                Button {
                    dismiss()
                } label: {
                    Image(systemName: "xmark")
                        .font(.system(size: 15, weight: .semibold))
                        .frame(width: 34, height: 34)
                }
                .buttonStyle(CardButtonStyle())
                .keyboardShortcut(.cancelAction)
                .foregroundStyle(.white)
            }
            .padding(.horizontal, 16)
            .padding(.top, 18)
            Spacer()
        }
    }

    private var searchBar: some View {
        searchField
            .padding(.horizontal, 16)
            .padding(.top, 12)
            .padding(.bottom, 8)
            .background(
                // A soft scrim so list rows reading under the field stay legible.
                LinearGradient(colors: [.clear, .black.opacity(0.16)],
                               startPoint: .top, endPoint: .bottom)
                    .ignoresSafeArea()
            )
    }

    private var searchField: some View {
        HStack(spacing: 10) {
            Image(systemName: "magnifyingglass")
                .font(.system(size: 15, weight: .semibold))
                .foregroundStyle(.white.opacity(0.55))

            TextField("", text: $search.query,
                      prompt: Text("City, airport, park or postcode")
                        .foregroundStyle(.white.opacity(0.45)))
                .foregroundStyle(.white)
                .autocorrectionDisabled()
                .wordsAutocapitalization()
                .submitLabel(.search)
                .onSubmit {
                    if let first = search.hits.first { pick(first.place) }
                    else { search.schedule(immediately: true) }
                }

            if !search.query.isEmpty {
                Button {
                    search.clear()
                } label: {
                    Image(systemName: "xmark.circle.fill")
                        .foregroundStyle(.white.opacity(0.5))
                }
                .buttonStyle(.plain)
            }
        }
        .padding(.horizontal, 14)
        .padding(.vertical, 11)
        .hazeGlass(Capsule(), frost: 0.18, blurRadius: 14)
    }

    // MARK: - Sections

    private var currentLocationButton: some View {
        Section {
            Button {
                Haptics.tap()
                Task {
                    await viewModel.useCurrentLocation()
                    dismiss()
                }
            } label: {
                Label("Use Current Location", systemImage: "location.fill")
                    .font(.serif(.body, weight: .medium))
                    .foregroundStyle(.white)
            }
            .listRowBackground(rowBackground)
            .listRowSeparatorTint(.white.opacity(0.12))
        }
    }

    private var savedSection: some View {
        Section {
            if viewModel.savedPlaces.isEmpty {
                Text("Search below to add a location.")
                    .foregroundStyle(.white.opacity(0.6))
                    .font(.serif(.body))
                    .listRowBackground(rowBackground)
            }
            ForEach(viewModel.savedPlaces) { place in
                Button {
                    pick(place)
                } label: {
                    let summary = summaries.summary(for: place)
                    placeRow(place) {
                        if let summary {
                            Image(systemName: summary.condition.symbolName)
                                .symbolRenderingMode(.multicolor)
                                .font(.system(size: 18))
                        } else {
                            rowSymbol("mappin")
                        }
                    } trailing: {
                        if let summary {
                            Text(Fmt.tempDegree(summary.temperature))
                                .font(.serif(.title2))
                                .foregroundStyle(.white)
                        }
                    }
                }
                .listRowBackground(rowBackground)
                .listRowSeparatorTint(.white.opacity(0.12))
                .swipeActions {
                    Button(role: .destructive) {
                        viewModel.removeSavedPlace(place)
                    } label: {
                        Label("Remove", systemImage: "trash")
                    }
                }
            }
            // Press-and-hold a row to drag it into a new order.
            .onMove { offsets, destination in
                Haptics.tap()
                viewModel.moveSavedPlace(from: offsets, to: destination)
            }
        } header: {
            Text("My Locations")
                .font(.serif(.subheadline, weight: .medium))
                .foregroundStyle(.white.opacity(0.6))
        }
    }

    private var resultsSection: some View {
        Section {
            if search.status == .searching && search.hits.isEmpty {
                HazeSpinnerLabel(text: "Searching…")
                    .listRowBackground(rowBackground)
            } else if search.hits.isEmpty {
                Text(search.emptyMessage)
                    .foregroundStyle(.white.opacity(0.6))
                    .font(.subheadline)
                    .listRowBackground(rowBackground)
            }
            ForEach(search.hits) { hit in
                Button {
                    pick(hit.place)
                } label: {
                    placeRow(hit.place) {
                        rowSymbol(hit.kind.symbol)
                    } trailing: {
                        if viewModel.isSaved(hit.place) {
                            Image(systemName: "checkmark")
                                .font(.caption.weight(.bold))
                                .foregroundStyle(.white)
                                .accessibilityLabel("Saved")
                        }
                    }
                }
                .listRowBackground(rowBackground)
                .listRowSeparatorTint(.white.opacity(0.12))
            }
        }
    }

    private func rowSymbol(_ name: String) -> some View {
        Image(systemName: name)
            .font(.system(size: 16))
            .foregroundStyle(.white.opacity(0.6))
    }

    private func placeRow<Leading: View, Trailing: View>(
        _ place: Place, @ViewBuilder leading: () -> Leading,
        @ViewBuilder trailing: () -> Trailing
    ) -> some View {
        HStack(spacing: 12) {
            leading()
                .frame(width: 30)
                .accessibilityHidden(true)
            VStack(alignment: .leading, spacing: 2) {
                Text(place.name)
                    .font(.serif(.body, weight: .medium))
                    .foregroundStyle(.white)
                if !place.subtitle.isEmpty {
                    Text(place.subtitle)
                        .font(.serif(.caption))
                        .foregroundStyle(.white.opacity(0.6))
                }
            }
            Spacer()
            trailing()
        }
        .contentShape(Rectangle())
    }
}
