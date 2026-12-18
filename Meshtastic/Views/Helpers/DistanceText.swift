//
//  DistanceText.swift
//  Meshtastic
//
//  Copyright(c) Garth Vander Houwen 8/19/22.
//

import SwiftUI
import CoreLocation
import MapKit

struct DistanceText: View {

	var meters: CLLocationDistance
	var isCompact = false

	// Shared: a formatter made in each init cost one per node row, and being a new object
	// every time, it made SwiftUI redraw the text whenever the row did.
	@MainActor private static let formatter = MKDistanceFormatter()
	@MainActor private static let compactFormatter: MKDistanceFormatter = {
		let formatter = MKDistanceFormatter()
		formatter.unitStyle = .abbreviated
		return formatter
	}()

	init(meters: CLLocationDistance, isCompact: Bool = false) {
		self.meters = meters
		self.isCompact = isCompact
	}

	var body: some View {
		let _ = PhonePerf.body("DistanceText")

		if isCompact {
			Text("\(Self.compactFormatter.string(fromDistance: Double(meters)))")
		} else {
			Text("\(Self.formatter.string(fromDistance: Double(meters))) away")
		}
	}
}
struct DistanceText_Previews: PreviewProvider {
	static var previews: some View {

		VStack {
			DistanceText(meters: 100)
			DistanceText(meters: 1000)
			DistanceText(meters: 10000)
			DistanceText(meters: 100000)
			DistanceText(meters: 1000000)
		}
	}
}
