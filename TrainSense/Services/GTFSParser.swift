//
//  GTFSParser.swift
//  TrainSense
//
//  Created by Daniel Lee on 4/30/26.
//

import SwiftUI
import MapKit

private struct FeatureCollection: Codable {
    let features: [Feature]
}

private struct Feature: Codable {
    let geometry: Geometry
    let properties: Properties
}

private struct Geometry: Codable {
    let coordinates: [[[Double]]]
}

private struct Properties: Codable {
    let service: String
    let service_name: String
}

class GTFSParser {
    func parseRoutes() -> [Route] {
        // Load subway-lines.json
        guard let url = Bundle.main.url(forResource: "subway-lines", withExtension: "json"),
              let data = try? Data(contentsOf: url) else {
            return []
        }

        // Decode JSON into structs
        guard let collection = try? JSONDecoder().decode(FeatureCollection.self, from: data) else {
            return []
        }

        // Build color lookup from routes.txt
        var colorMap: [String: Color] = [:]

        if let routesURL = Bundle.main.url(forResource: "routes", withExtension: "txt"),
           let routesText = try? String(contentsOf: routesURL, encoding: .utf8) {
            let lines = routesText.components(separatedBy: "\n").dropFirst()
            for line in lines {
                let fields = splitCSVLine(line)
                if fields.count >= 8 {
                    let routeId = fields[1].trimmingCharacters(in: .whitespaces)
                    let hex = fields[7].trimmingCharacters(in: .whitespaces)
                    colorMap[routeId] = Color(hex: hex)
                }
            }
        }

        // Convert each GeoJSON feature into a Route
        var routes: [Route] = []

        for feature in collection.features {
            let service = feature.properties.service
            let name = feature.properties.service_name

            // GeoJSON is [longitude, latitude] — flip to CLLocationCoordinate2D
            let segments: [[CLLocationCoordinate2D]] = feature.geometry.coordinates.map { segment in
                segment.map { point in
                    CLLocationCoordinate2D(latitude: point[1], longitude: point[0])
                }
            }

            let color = colorMap[service] ?? .gray

            routes.append(Route(id: service, name: name, coordinates: segments, color: color))
        }

        return routes
    }

    // Returns grouped stations plus a map of hub root ID → individual component stations
    // Single-line stations have no entry in hubComponents
    func parseStations(routes: [Route] = []) -> (stations: [Station], hubComponents: [String: [Station]]) {
        // --- Step 1: Load all parent stations from stops.txt ---
        guard let stopsURL = Bundle.main.url(forResource: "stops", withExtension: "txt"),
              let stopsText = try? String(contentsOf: stopsURL, encoding: .utf8) else {
            return ([], [:])
        }

        struct RawStop {
            let id: String
            let name: String
            let lat: Double
            let lon: Double
        }

        var rawStops: [String: RawStop] = [:]
        for line in stopsText.components(separatedBy: "\n").dropFirst() {
            let fields = line.components(separatedBy: ",")
            guard fields.count >= 6 else { continue }
            let stopId  = fields[0].trimmingCharacters(in: .whitespaces)
            let name    = fields[1].trimmingCharacters(in: .whitespaces)
            let latStr  = fields[2].trimmingCharacters(in: .whitespaces)
            let lonStr  = fields[3].trimmingCharacters(in: .whitespaces)
            let locType = fields[4].trimmingCharacters(in: .whitespaces)
            guard locType == "1",
                  let lat = Double(latStr),
                  let lon = Double(lonStr) else { continue }
            rawStops[stopId] = RawStop(id: stopId, name: name, lat: lat, lon: lon)
        }

        // --- Step 2: Build transfer connections from transfers.txt ---
        // Merge stops that share a timed in-station transfer (type=2, time≤180s).
        // This precisely matches MTA's own definition of a single station complex.
        var neighbors: [String: Set<String>] = [:]
        if let transfersURL = Bundle.main.url(forResource: "transfers", withExtension: "txt"),
           let transfersText = try? String(contentsOf: transfersURL, encoding: .utf8) {
            for line in transfersText.components(separatedBy: "\n").dropFirst() {
                let fields = line.components(separatedBy: ",")
                guard fields.count >= 4 else { continue }
                let from         = fields[0].trimmingCharacters(in: .whitespaces)
                let to           = fields[1].trimmingCharacters(in: .whitespaces)
                let transferType = fields[2].trimmingCharacters(in: .whitespaces)
                let minTime      = Int(fields[3].trimmingCharacters(in: .whitespaces)) ?? Int.max
                guard from != to,
                      transferType == "2",
                      minTime <= 180,
                      rawStops[from] != nil,
                      rawStops[to] != nil else { continue }
                neighbors[from, default: []].insert(to)
                neighbors[to, default: []].insert(from)
            }
        }

        // --- Step 3: Union-Find to group connected stations into complexes ---
        var parent: [String: String] = [:]
        for id in rawStops.keys { parent[id] = id }

        func find(_ x: String) -> String {
            var x = x
            while parent[x] != x { x = parent[x] ?? x }
            return x
        }

        func union(_ a: String, _ b: String) {
            let ra = find(a), rb = find(b)
            if ra != rb { parent[ra] = rb }
        }

        for (id, connected) in neighbors {
            for other in connected { union(id, other) }
        }

        // --- Step 4: Group stops by their root ---
        var groups: [String: [RawStop]] = [:]
        for (id, stop) in rawStops {
            let root = find(id)
            groups[root, default: []].append(stop)
        }

        // --- Step 5: Build stop → routes map from static GTFS ---
        let routesByStop = parseRoutesByStop()

        // --- Step 6: Build grouped stations + hub component map ---
        var stations: [Station] = []
        var hubComponents: [String: [Station]] = [:]

        for (root, stops) in groups {
            let avgLat = stops.map(\.lat).reduce(0, +) / Double(stops.count)
            let avgLon = stops.map(\.lon).reduce(0, +) / Double(stops.count)
            let name = rawStops[root]?.name ?? stops[0].name
            let coord = CLLocationCoordinate2D(latitude: avgLat, longitude: avgLon)

            let angle = stops.count > 1 ? nearestSegmentAngle(to: coord, routes: routes) : 0.0

            // Collect all routes serving any stop in this group
            var routeSet = Set<String>()
            for stop in stops { routeSet.formUnion(routesByStop[stop.id] ?? []) }
            let staticRoutes = routeSet.sorted()

            var grouped = Station(
                id: root,
                stopIds: stops.map(\.id),
                name: name,
                coordinate: coord,
                trackAngle: angle
            )
            grouped.staticRoutes = staticRoutes
            stations.append(grouped)

            // For hubs (multiple stops), also store the individual component stations
            if stops.count > 1 {
                let components = stops.map { stop in
                    var s = Station(
                        id: stop.id,
                        stopIds: [stop.id],
                        name: stop.name,
                        coordinate: CLLocationCoordinate2D(latitude: stop.lat, longitude: stop.lon)
                    )
                    s.staticRoutes = (routesByStop[stop.id] ?? []).sorted()
                    return s
                }
                hubComponents[root] = components
            }
        }

        return (stations, hubComponents)
    }

    // Builds a map of parent stop ID → set of route IDs from trips.txt + stop_times.txt
    private func parseRoutesByStop() -> [String: Set<String>] {
        // Build trip_id → route_id from trips.txt
        var tripRoutes: [String: String] = [:]
        if let tripsURL = Bundle.main.url(forResource: "trips", withExtension: "txt"),
           let tripsText = try? String(contentsOf: tripsURL, encoding: .utf8) {
            for line in tripsText.components(separatedBy: "\n").dropFirst() {
                let fields = line.components(separatedBy: ",")
                guard fields.count >= 2 else { continue }
                let routeId = fields[0].trimmingCharacters(in: .whitespaces)
                let tripId  = fields[1].trimmingCharacters(in: .whitespaces)
                tripRoutes[tripId] = routeId
            }
        }

        // Scan stop_times.txt: strip N/S suffix to get parent stop, map to route
        var result: [String: Set<String>] = [:]
        if let stURL = Bundle.main.url(forResource: "stop_times", withExtension: "txt"),
           let stText = try? String(contentsOf: stURL, encoding: .utf8) {
            for line in stText.components(separatedBy: "\n").dropFirst() {
                guard !line.isEmpty else { continue }
                // Format: trip_id,stop_id,arrival_time,departure_time,stop_sequence
                let firstComma = line.firstIndex(of: ",") ?? line.endIndex
                let tripId = String(line[line.startIndex..<firstComma])
                guard let route = tripRoutes[tripId] else { continue }
                let afterFirst = line.index(after: firstComma)
                let secondComma = line[afterFirst...].firstIndex(of: ",") ?? line.endIndex
                var stopId = String(line[afterFirst..<secondComma])
                if stopId.last == "N" || stopId.last == "S" { stopId.removeLast() }
                result[stopId, default: []].insert(route)
            }
        }

        return result
    }

    // Returns the great-circle distance in meters between two lat/lon points
    private func haversineMeters(_ lat1: Double, _ lon1: Double, _ lat2: Double, _ lon2: Double) -> Double {
        let dLat = (lat2 - lat1) * .pi / 180
        let dLon = (lon2 - lon1) * .pi / 180
        let a = sin(dLat/2)*sin(dLat/2) + cos(lat1 * .pi/180)*cos(lat2 * .pi/180)*sin(dLon/2)*sin(dLon/2)
        return 6371000 * 2 * atan2(sqrt(a), sqrt(1-a))
    }

    // Finds the bearing (in SwiftUI rotation degrees) of the route segment closest to a coordinate.
    // Returns 0 (vertical) if no routes are available.
    private func nearestSegmentAngle(to coord: CLLocationCoordinate2D, routes: [Route]) -> Double {
        var bestDistSq = Double.infinity
        var bestAngle = 0.0

        for route in routes {
            for segment in route.coordinates {
                for i in 0..<(segment.count - 1) {
                    let a = segment[i]
                    let b = segment[i + 1]
                    let midLat = (a.latitude + b.latitude) / 2
                    let midLon = (a.longitude + b.longitude) / 2
                    let dLat = midLat - coord.latitude
                    let dLon = midLon - coord.longitude
                    let distSq = dLat * dLat + dLon * dLon
                    if distSq < bestDistSq {
                        bestDistSq = distSq
                        // Bearing: atan2 of delta-lon vs delta-lat gives compass angle.
                        // SwiftUI rotation 0° = upright (N-S), 90° = horizontal (E-W).
                        let dx = (b.longitude - a.longitude) * cos(coord.latitude * .pi / 180)
                        let dy = b.latitude - a.latitude
                        bestAngle = atan2(dx, dy) * 180 / .pi
                    }
                }
            }
        }

        return bestAngle
    }

    // Splits a CSV line respecting quoted fields (some route descriptions contain commas)
    private func splitCSVLine(_ line: String) -> [String] {
        var fields: [String] = []
        var current = ""
        var inQuotes = false

        for char in line {
            if char == "\"" {
                inQuotes.toggle()
            } else if char == "," && !inQuotes {
                fields.append(current)
                current = ""
            } else {
                current.append(char)
            }
        }
        fields.append(current)
        return fields
    }
}

extension Color {
    init(hex: String) {
        let hex = hex.trimmingCharacters(in: .alphanumerics.inverted)
        var int: UInt64 = 0
        Scanner(string: hex).scanHexInt64(&int)
        let r = Double((int >> 16) & 0xFF) / 255
        let g = Double((int >> 8) & 0xFF) / 255
        let b = Double(int & 0xFF) / 255
        self.init(red: r, green: g, blue: b)
    }
}
