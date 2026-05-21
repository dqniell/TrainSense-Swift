//
//  StationSheetView.swift
//  TrainSense
//
//  Created by Daniel Lee on 4/30/26.
//

import SwiftUI

struct StationSheetView: View {
    let station: Station
    var hubStation: Station? = nil          // parent hub when this is a split component
    var hubComponents: [Station] = []       // all sibling component stations of the hub

    @State private var arrivals: [ArrivalTime] = []
    @State private var isLoading = true
    @State private var selectedDirection: String? = nil  // "N" or "S"

    // Directions present in live arrivals
    private var hasNorth: Bool { arrivals.contains { $0.direction == "Uptown" } }
    private var hasSouth: Bool { arrivals.contains { $0.direction == "Downtown" } }

    // Arrivals filtered by selected direction
    private var filteredArrivals: [ArrivalTime] {
        guard let dir = selectedDirection else { return arrivals }
        let dirLabel = dir == "N" ? "Uptown" : "Downtown"
        return arrivals.filter { $0.direction == dirLabel }
    }

    // Group filtered arrivals by (route, headsign)
    private var groupedArrivals: [(route: String, headsign: String, minutes: [Int])] {
        var order: [(String, String)] = []
        var map: [String: [Int]] = [:]
        for arrival in filteredArrivals {
            let key = "\(arrival.route)|\(arrival.headsign)"
            if map[key] == nil { order.append((arrival.route, arrival.headsign)) }
            map[key, default: []].append(arrival.minutes)
        }
        return order
            .compactMap { (route, headsign) -> (route: String, headsign: String, minutes: [Int])? in
                guard let mins = map["\(route)|\(headsign)"] else { return nil }
                return (route: route, headsign: headsign, minutes: mins)
            }
            .sorted { MTAService.trunkSortIndex($0.route) < MTAService.trunkSortIndex($1.route) }
    }

    // All routes serving this station (or hub), trunk-sorted, flat list
    private var displayRoutes: [String] {
        let source = hubStation ?? station
        let routes = source.staticRoutes.isEmpty
            ? Array(Set(arrivals.map(\.route)))
            : source.staticRoutes
        return MTAService.sortedByTrunk(routes)
    }

    // Direction button label: "Uptown & Bronx", "Downtown & Brooklyn", etc.
    private func directionLabel(north: Bool) -> String {
        let source = hubStation ?? station
        let routes = source.staticRoutes.isEmpty
            ? Array(Set(arrivals.map(\.route)))
            : source.staticRoutes
        var seen = Set<String>()
        var unique: [String] = []
        for borough in routes.compactMap({ MTAService.terminalBorough(route: $0, north: north) }) {
            if seen.insert(borough).inserted { unique.append(borough) }
        }
        let suffix = unique.prefix(2).joined(separator: " / ")
        return north ? "Uptown & \(suffix)" : "Downtown & \(suffix)"
    }

    var body: some View {
        VStack(alignment: .leading, spacing: 0) {

            // Handle
            RoundedRectangle(cornerRadius: 2)
                .fill(Color(white: 0.8))
                .frame(width: 36, height: 4)
                .frame(maxWidth: .infinity)
                .padding(.top, 12)
                .padding(.bottom, 16)

            // Station name
            Text(station.name)
                .font(.system(size: 22, weight: .bold))
                .padding(.horizontal, 20)
                .padding(.bottom, 12)

            // Route badges — flat trunk-sorted row, no grouping or highlights
            if !displayRoutes.isEmpty {
                ScrollView(.horizontal, showsIndicators: false) {
                    HStack(spacing: 4) {
                        ForEach(Array(displayRoutes.enumerated()), id: \.offset) { _, route in
                            RouteBadgeView(route: route, size: 30)
                        }
                    }
                    .padding(.horizontal, 20)
                }
                .padding(.bottom, 14)
            }

            // Direction toggle buttons
            if !isLoading {
                HStack(spacing: 10) {
                    if hasNorth {
                        DirectionButton(
                            label: directionLabel(north: true),
                            isSelected: selectedDirection == "N"
                        ) {
                            selectedDirection = selectedDirection == "N" ? nil : "N"
                        }
                    }
                    if hasSouth {
                        DirectionButton(
                            label: directionLabel(north: false),
                            isSelected: selectedDirection == "S"
                        ) {
                            selectedDirection = selectedDirection == "S" ? nil : "S"
                        }
                    }
                }
                .padding(.horizontal, 20)
                .padding(.bottom, 14)
            }

            Divider()

            if isLoading {
                Spacer()
                ProgressView()
                    .frame(maxWidth: .infinity)
                Spacer()
            } else if groupedArrivals.isEmpty {
                Spacer()
                Text("No upcoming arrivals")
                    .font(.subheadline)
                    .foregroundStyle(.secondary)
                    .frame(maxWidth: .infinity)
                Spacer()
            } else {
                ScrollView {
                    VStack(spacing: 0) {
                        ForEach(Array(groupedArrivals.enumerated()), id: \.offset) { _, group in
                            ArrivalRowView(route: group.route, headsign: group.headsign, minutes: group.minutes)
                            Divider()
                                .padding(.leading, 20)
                        }
                    }
                    .padding(.bottom, 24)
                }
            }
        }
        .presentationDetents([.medium, .large])
        .presentationDragIndicator(.hidden)
        .task {
            let service = MTAService()
            arrivals = await service.fetchArrivals(for: station.stopIds)
            isLoading = false
            // Default to the first available direction
            if hasNorth { selectedDirection = "N" }
            else if hasSouth { selectedDirection = "S" }
        }
    }

}

// MARK: - Route Badge

struct RouteBadgeView: View {
    let route: String
    let size: CGFloat

    private var isExpress: Bool { route.uppercased().hasSuffix("X") }
    private var label: String { isExpress ? String(route.dropLast()) : route }
    private var fontSize: CGFloat { size * 0.43 }

    var body: some View {
        Text(label)
            .font(.system(size: fontSize, weight: .bold))
            .foregroundStyle(labelColor)
            .frame(width: size, height: size)
            .background(
                Group {
                    if isExpress {
                        Rectangle()
                            .fill(MTAService.color(for: route))
                            .frame(width: size * 0.72, height: size * 0.72)
                            .rotationEffect(.degrees(45))
                    } else {
                        Circle()
                            .fill(MTAService.color(for: route))
                    }
                }
            )
    }

    // N/Q/R/W are yellow — use dark text for contrast
    private var labelColor: Color {
        let base = isExpress ? String(route.dropLast()) : route
        switch base.uppercased() {
        case "N", "Q", "R", "W": return Color(hex: "1a1a1a")
        default: return .white
        }
    }
}

// MARK: - Direction Button

struct DirectionButton: View {
    let label: String
    let isSelected: Bool
    let action: () -> Void

    var body: some View {
        Button(action: action) {
            Text(label)
                .font(.system(size: 13, weight: .semibold))
                .foregroundStyle(isSelected ? .white : .primary)
                .padding(.horizontal, 14)
                .padding(.vertical, 8)
                .frame(maxWidth: .infinity)
                .background(
                    RoundedRectangle(cornerRadius: 20)
                        .fill(isSelected ? Color.primary : Color(white: 0.92))
                )
        }
    }
}

// MARK: - Arrival Row

struct ArrivalRowView: View {
    let route: String
    let headsign: String
    let minutes: [Int]

    var body: some View {
        HStack(spacing: 14) {
            RouteBadgeView(route: route, size: 30)

            Text(headsign)
                .font(.system(size: 15, weight: .medium))
                .foregroundStyle(.primary)

            Spacer()

            HStack(spacing: 6) {
                ForEach(minutes.prefix(3), id: \.self) { min in
                    MinutePillView(minutes: min)
                }
            }
        }
        .padding(.horizontal, 20)
        .padding(.vertical, 14)
    }
}

// MARK: - Minute Pill

struct MinutePillView: View {
    let minutes: Int

    var body: some View {
        Text(minutes == 0 ? "Now" : "\(minutes)")
            .font(.system(size: 13, weight: .semibold))
            .foregroundStyle(minutes == 0 ? .white : .primary)
            .frame(minWidth: 32)
            .padding(.horizontal, 8)
            .padding(.vertical, 4)
            .background(
                RoundedRectangle(cornerRadius: 8)
                    .fill(minutes == 0 ? Color.green : Color(white: 0.93))
            )
    }
}
