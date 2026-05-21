//
//  MTAService.swift
//  TrainSense
//

import Foundation
import SwiftUI

struct Train: Identifiable {
    let id: String
}

struct ArrivalTime: Identifiable {
    let id = UUID()
    let route: String       // e.g. "1", "A"
    let direction: String   // "Uptown" or "Downtown"
    let headsign: String    // e.g. "Van Cortlandt Park", "South Ferry"
    let minutes: Int        // minutes until arrival
}

class MTAService {
    func fetchLiveTrains() async -> [Train] {
        return []
    }

    // Fetches live arrivals for a station complex (all stop IDs in the complex)
    func fetchArrivals(for stopIds: [String]) async -> [ArrivalTime] {
        let platformIds = Set(stopIds.flatMap { [$0 + "N", $0 + "S"] })

        let feedPaths = [
            "gtfs",
            "gtfs-ace",
            "gtfs-bdfm",
            "gtfs-g",
            "gtfs-jz",
            "gtfs-l",
            "gtfs-nqrw",
            "gtfs-si"
        ]

        let now = Date()
        var arrivals: [ArrivalTime] = []

        await withTaskGroup(of: [ArrivalTime].self) { group in
            for path in feedPaths {
                guard let url = URL(string: "https://api-endpoint.mta.info/Dataservice/mtagtfsfeeds/nyct%2F\(path)") else { continue }
                group.addTask {
                    guard let data = try? await URLSession.shared.data(from: url).0 else { return [] }
                    return Self.parseArrivals(from: data, platformIds: platformIds, now: now)
                }
            }
            for await result in group {
                arrivals.append(contentsOf: result)
            }
        }

        // Remove duplicate arrivals (same route + headsign + minute from overlapping feeds)
        var seen = Set<String>()
        let deduped = arrivals.filter { arrival in
            let key = "\(arrival.route)-\(arrival.headsign)-\(arrival.minutes)"
            return seen.insert(key).inserted
        }

        return deduped.sorted { $0.minutes < $1.minutes }
    }

    // MARK: - Protobuf parsing

    private static func parseArrivals(from data: Data, platformIds: Set<String>, now: Date) -> [ArrivalTime] {
        var arrivals: [ArrivalTime] = []
        var pos = data.startIndex

        while pos < data.endIndex {
            guard let (fieldNum, wireType, newPos) = readTag(data: data, pos: pos) else { break }
            pos = newPos

            if fieldNum == 2 && wireType == 2 {
                guard let (entityData, nextPos) = readLengthDelimited(data: data, pos: pos) else { break }
                pos = nextPos
                arrivals.append(contentsOf: parseEntity(data: entityData, platformIds: platformIds, now: now))
            } else {
                guard let nextPos = skipField(data: data, pos: pos, wireType: wireType) else { break }
                pos = nextPos
            }
        }

        return arrivals
    }

    private static func parseEntity(data: Data, platformIds: Set<String>, now: Date) -> [ArrivalTime] {
        var pos = data.startIndex

        while pos < data.endIndex {
            guard let (fieldNum, wireType, newPos) = readTag(data: data, pos: pos) else { break }
            pos = newPos

            if fieldNum == 3 && wireType == 2 {
                guard let (tuData, np) = readLengthDelimited(data: data, pos: pos) else { break }
                pos = np
                return parseTripUpdate(data: tuData, platformIds: platformIds, now: now)
            } else {
                guard let np = skipField(data: data, pos: pos, wireType: wireType) else { break }
                pos = np
            }
        }

        return []
    }

    private static func parseTripUpdate(data: Data, platformIds: Set<String>, now: Date) -> [ArrivalTime] {
        var arrivals: [ArrivalTime] = []

        // First pass: extract route_id from the trip descriptor (field 1)
        var routeId = ""
        var tempPos = data.startIndex
        while tempPos < data.endIndex {
            guard let (fieldNum, wireType, newPos) = readTag(data: data, pos: tempPos) else { break }
            tempPos = newPos
            if fieldNum == 1 && wireType == 2 {
                guard let (tripData, np) = readLengthDelimited(data: data, pos: tempPos) else { break }
                tempPos = np
                routeId = extractString(from: tripData, fieldNum: 5)
            } else {
                guard let np = skipField(data: data, pos: tempPos, wireType: wireType) else { break }
                tempPos = np
            }
        }

        // Second pass: extract stop_time_updates (field 2)
        var pos = data.startIndex
        while pos < data.endIndex {
            guard let (fieldNum, wireType, newPos) = readTag(data: data, pos: pos) else { break }
            pos = newPos
            if fieldNum == 2 && wireType == 2 {
                guard let (stuData, np) = readLengthDelimited(data: data, pos: pos) else { break }
                pos = np
                if let arrival = parseStopTimeUpdate(data: stuData, routeId: routeId, platformIds: platformIds, now: now) {
                    arrivals.append(arrival)
                }
            } else {
                guard let np = skipField(data: data, pos: pos, wireType: wireType) else { break }
                pos = np
            }
        }

        return arrivals
    }

    private static func parseStopTimeUpdate(data: Data, routeId: String, platformIds: Set<String>, now: Date) -> ArrivalTime? {
        var pos = data.startIndex
        var stopId = ""
        var arrivalTime: Int64 = 0

        while pos < data.endIndex {
            guard let (fieldNum, wireType, newPos) = readTag(data: data, pos: pos) else { break }
            pos = newPos

            switch (fieldNum, wireType) {
            case (4, 2):
                guard let (strData, np) = readLengthDelimited(data: data, pos: pos) else { break }
                pos = np
                stopId = String(data: strData, encoding: .utf8) ?? ""
            case (2, 2), (3, 2):
                guard let (eventData, np) = readLengthDelimited(data: data, pos: pos) else { break }
                pos = np
                if arrivalTime == 0 {
                    arrivalTime = extractTime(from: eventData)
                }
            default:
                guard let np = skipField(data: data, pos: pos, wireType: wireType) else { break }
                pos = np
            }
        }

        guard platformIds.contains(stopId) else { return nil }
        guard arrivalTime > 0 else { return nil }

        let minutes = Int((Double(arrivalTime) - now.timeIntervalSince1970) / 60)
        guard minutes >= 0 && minutes <= 60 else { return nil }

        let isNorth = stopId.hasSuffix("N")
        let direction = isNorth ? "Uptown" : "Downtown"
        let headsign = Self.terminalDestination(route: routeId, north: isNorth)
        return ArrivalTime(route: routeId, direction: direction, headsign: headsign, minutes: minutes)
    }

    // Terminal destination label for arrival rows (e.g. "Van Cortlandt Park")
    static func terminalDestination(route: String, north: Bool) -> String {
        switch route.uppercased() {
        case "1": return north ? "Van Cortlandt Park" : "South Ferry"
        case "2": return north ? "Wakefield" : "Flatbush Av"
        case "3": return north ? "Harlem" : "New Lots Av"
        case "4": return north ? "Woodlawn" : "Crown Hts"
        case "5": return north ? "Eastchester" : "Flatbush Av"
        case "6": return north ? "Pelham Bay Park" : "Brooklyn Bridge"
        case "7": return north ? "Hudson Yards" : "Flushing"
        case "A": return north ? "Inwood" : "Far Rockaway"
        case "C": return north ? "Inwood" : "Euclid Av"
        case "E": return north ? "Jamaica" : "World Trade Ctr"
        case "B": return north ? "Bedford Park" : "Brighton Beach"
        case "D": return north ? "Norwood" : "Coney Island"
        case "F": return north ? "Jamaica" : "Coney Island"
        case "M": return north ? "Forest Hills" : "Middle Village"
        case "G": return north ? "Court Sq" : "Church Av"
        case "J": return north ? "Jamaica" : "Broad St"
        case "Z": return north ? "Jamaica" : "Broad St"
        case "L": return north ? "8 Av" : "Canarsie"
        case "N": return north ? "Astoria" : "Coney Island"
        case "Q": return north ? "Astoria" : "Coney Island"
        case "R": return north ? "Forest Hills" : "Bay Ridge"
        case "W": return north ? "Astoria" : "Whitehall St"
        case "S", "SF", "SR": return north ? "Times Sq" : "Grand Central"
        case "SIR": return north ? "St George" : "Tottenville"
        default: return north ? "Uptown" : "Downtown"
        }
    }

    // Borough/area label used in direction buttons (e.g. "Bronx", "Brooklyn")
    static func terminalBorough(route: String, north: Bool) -> String? {
        switch route.uppercased() {
        case "1", "2", "3", "A", "C", "B", "D": return north ? "Bronx / Uptown" : "Brooklyn"
        case "4", "5", "6": return north ? "Bronx" : "Brooklyn"
        case "7": return north ? "Midtown" : "Queens"
        case "E", "F", "J", "Z", "N", "Q", "R", "W", "M", "G": return north ? "Queens" : "Brooklyn"
        case "L": return north ? "Manhattan" : "Brooklyn"
        case "S", "SF", "SR": return nil  // shuttle, no meaningful borough label
        case "SIR": return north ? "St George" : "Tottenville"
        default: return nil
        }
    }

    // Canonical MTA trunk sort order — groups routes by line family, express after local
    static func trunkSortIndex(_ route: String) -> Int {
        let order = ["1","2","3","4","5","6","6X","7","7X",
                     "A","C","E","B","D","F","FX","M","G",
                     "J","Z","L","N","Q","R","W","S","SF","SR","SIR"]
        return order.firstIndex(of: route.uppercased()) ?? 999
    }

    static func sortedByTrunk(_ routes: [String]) -> [String] {
        routes.sorted { trunkSortIndex($0) < trunkSortIndex($1) }
    }

    // Returns a family identifier so adjacent badges from different trunks get a visual gap
    static func trunkFamily(_ route: String) -> String {
        let base = route.uppercased().hasSuffix("X") ? String(route.dropLast()).uppercased() : route.uppercased()
        switch base {
        case "1", "2", "3":      return "123"
        case "4", "5", "6":      return "456"
        case "7":                return "7"
        case "A", "C", "E":      return "ACE"
        case "B", "D", "F", "M": return "BDFM"
        case "G":                return "G"
        case "J", "Z":           return "JZ"
        case "L":                return "L"
        case "N", "Q", "R", "W": return "NQRW"
        case "S", "SF", "SR":    return "S"
        case "SIR":              return "SIR"
        default:                 return base
        }
    }

    // MTA brand colors — exact hex values from official MTA brand guide
    static func color(for route: String) -> Color {
        let base = route.hasSuffix("X") ? String(route.dropLast()) : route
        switch base.uppercased() {
        case "1", "2", "3":         return Color(hex: "D82233")  // Red
        case "4", "5", "6":         return Color(hex: "009952")  // Dark Green
        case "7":                   return Color(hex: "9A38A1")  // Purple
        case "A", "C", "E":         return Color(hex: "0062CF")  // Blue
        case "B", "D", "F", "M":    return Color(hex: "EB6800")  // Orange
        case "G":                   return Color(hex: "799534")  // Light Green
        case "J", "Z":              return Color(hex: "8E5C33")  // Brown
        case "L":                   return Color(hex: "7C858C")  // Grey
        case "N", "Q", "R", "W":    return Color(hex: "F6BC26")  // Yellow
        case "S", "SF", "SR":       return Color(hex: "7C858C")  // Grey
        case "SIR":                 return Color(hex: "08179C")  // MTA Blue
        default:                    return .gray
        }
    }

    // Extracts a string field with the given field number from a message
    private static func extractString(from data: Data, fieldNum targetField: Int) -> String {
        var pos = data.startIndex
        while pos < data.endIndex {
            guard let (fieldNum, wireType, newPos) = readTag(data: data, pos: pos) else { break }
            pos = newPos
            if fieldNum == targetField && wireType == 2 {
                guard let (strData, np) = readLengthDelimited(data: data, pos: pos) else { break }
                pos = np
                return String(data: strData, encoding: .utf8) ?? ""
            } else {
                guard let np = skipField(data: data, pos: pos, wireType: wireType) else { break }
                pos = np
            }
        }
        return ""
    }

    private static func extractTime(from data: Data) -> Int64 {
        var pos = data.startIndex
        while pos < data.endIndex {
            guard let (fieldNum, wireType, newPos) = readTag(data: data, pos: pos) else { break }
            pos = newPos
            if fieldNum == 2 && wireType == 0 {
                let (val, _) = readVarint(data: data, pos: pos)
                return Int64(bitPattern: val)
            } else {
                guard let np = skipField(data: data, pos: pos, wireType: wireType) else { break }
                pos = np
            }
        }
        return 0
    }

    // MARK: - Protobuf primitives

    private static func readTag(data: Data, pos: Data.Index) -> (fieldNum: Int, wireType: Int, newPos: Data.Index)? {
        guard pos < data.endIndex else { return nil }
        let (varint, newPos) = readVarint(data: data, pos: pos)
        return (Int(varint >> 3), Int(varint & 0x7), newPos)
    }

    private static func readVarint(data: Data, pos: Data.Index) -> (UInt64, Data.Index) {
        var result: UInt64 = 0
        var shift = 0
        var current = pos
        while current < data.endIndex {
            let byte = data[current]
            current = data.index(after: current)
            result |= UInt64(byte & 0x7F) << shift
            if byte & 0x80 == 0 { break }
            shift += 7
        }
        return (result, current)
    }

    private static func readLengthDelimited(data: Data, pos: Data.Index) -> (Data, Data.Index)? {
        let (length, afterLength) = readVarint(data: data, pos: pos)
        guard let end = data.index(afterLength, offsetBy: Int(length), limitedBy: data.endIndex),
              end <= data.endIndex else { return nil }
        return (data[afterLength..<end], end)
    }

    private static func skipField(data: Data, pos: Data.Index, wireType: Int) -> Data.Index? {
        switch wireType {
        case 0:
            let (_, np) = readVarint(data: data, pos: pos)
            return np
        case 1:
            return data.index(pos, offsetBy: 8, limitedBy: data.endIndex)
        case 2:
            let (len, afterLen) = readVarint(data: data, pos: pos)
            return data.index(afterLen, offsetBy: Int(len), limitedBy: data.endIndex)
        case 5:
            return data.index(pos, offsetBy: 4, limitedBy: data.endIndex)
        default:
            return nil
        }
    }
}
