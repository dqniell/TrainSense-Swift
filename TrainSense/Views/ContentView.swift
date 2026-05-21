//
//  ContentView.swift
//  TrainSense
//
//  Created by Daniel Lee on 4/30/26.
//

import SwiftUI
import MapKit

struct ContentView: View {
    @State private var position: MapCameraPosition = .userLocation(
        fallback: .region(MKCoordinateRegion(
            center: CLLocationCoordinate2D(latitude: 40.7128, longitude: -74.0060),
            span: MKCoordinateSpan(latitudeDelta: 0.05, longitudeDelta: 0.05)
        ))
    )
    @State private var routes: [Route] = []
    @State private var stations: [Station] = []
    @State private var hubComponents: [String: [Station]] = [:]
    @State private var spanDelta: Double = 0.05
    @State private var selectedStation: Station? = nil
    @State private var selectedHubStation: Station? = nil  // parent hub when a component is tapped

    // Stations only appear below this zoom level (zoomed in enough)
    private let showStationsThreshold: Double = 0.08
    // Threshold below which hubs split into individual stations
    private let splitThreshold: Double = 0.02

    var body: some View {
        Map(position: $position) {
            UserAnnotation()

            ForEach(routes) { route in
                ForEach(Array(route.coordinates.enumerated()), id: \.offset) { _, segment in
                    MapPolyline(coordinates: segment)
                        .stroke(route.color, lineWidth: 3)
                }
            }

            ForEach(visibleStations) { station in
                Annotation("", coordinate: station.coordinate) {
                    let isHub = station.stopIds.count > 1
                    Circle()
                        .fill(Color.white)
                        .overlay(Circle().stroke(Color(white: 0.12), lineWidth: 1.5))
                        .frame(width: isHub ? 10 : 6, height: isHub ? 10 : 6)
                        .onTapGesture {
                            // If this is a split hub component, find and store the parent hub
                            selectedHubStation = stations.first { parent in
                                hubComponents[parent.id]?.contains(where: { $0.id == station.id }) == true
                            }
                            selectedStation = station
                        }
                }
            }
        }
        .mapStyle(.standard(pointsOfInterest: .including([.publicTransport])))
        .onMapCameraChange { context in
            spanDelta = context.region.span.latitudeDelta
        }
        .sheet(item: $selectedStation) { station in
            StationSheetView(
                station: station,
                hubStation: selectedHubStation,
                hubComponents: selectedHubStation.flatMap { hubComponents[$0.id] } ?? []
            )
            .presentationDetents([.medium, .large])
            .presentationDragIndicator(.visible)
        }
        .task {
            let parser = GTFSParser()
            let (parsedRoutes, parsedStations, parsedHubComponents) = await Task.detached(priority: .userInitiated) {
                let routes = parser.parseRoutes()
                let (stations, hubs) = parser.parseStations(routes: routes)
                return (routes, stations, hubs)
            }.value
            routes = parsedRoutes
            stations = parsedStations
            hubComponents = parsedHubComponents
        }
    }

    // When zoomed in past the threshold, replace hub dots with their individual components
    private var visibleStations: [Station] {
        // Too zoomed out — show no stations at all
        guard spanDelta < showStationsThreshold else { return [] }
        guard spanDelta < splitThreshold else { return stations }

        var result: [Station] = []
        for station in stations {
            if let components = hubComponents[station.id] {
                // Hub is split — show individual stops instead of the combined dot
                result.append(contentsOf: components)
            } else {
                result.append(station)
            }
        }
        return result
    }

    private func dotSize(_ station: Station) -> CGFloat {
        if spanDelta >= splitThreshold {
            return station.stopIds.count > 1 ? 12 : 9
        } else {
            return 9
        }
    }
}

#Preview {
    ContentView()
}
