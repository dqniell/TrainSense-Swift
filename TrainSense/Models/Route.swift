//
//  Route.swift
//  TrainSense
//
//  Created by Daniel Lee on 4/30/26.
//

import SwiftUI
import MapKit

struct Route: Identifiable {
    let id: String
    let name: String
    let coordinates: [[CLLocationCoordinate2D]]
    let color: Color
}
