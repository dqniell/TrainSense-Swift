//
//  Station.swift
//  TrainSense
//
//  Created by Daniel Lee on 4/30/26.
//

import MapKit

struct Station: Identifiable {
    let id: String              // root stop ID, used as unique key
    let stopIds: [String]       // all stop IDs in this complex (for fetching arrivals)
    let name: String
    let coordinate: CLLocationCoordinate2D
    var trackAngle: Double = 0  // rotation in degrees; 0 = vertical (N-S), 90 = horizontal (E-W)
    var staticRoutes: [String] = []  // routes that serve this station, from GTFS static data
}
