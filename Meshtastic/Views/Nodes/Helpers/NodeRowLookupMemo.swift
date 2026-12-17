//
//  NodeRowLookupMemo.swift
//  Meshtastic
//

import CoreLocation
import Foundation
import SwiftData

/// Remembers a value per key while its version stays the same, for at most `maxAge`.
struct VersionedMemo<Key: Hashable, Version: Equatable, Value> {
	let maxAge: TimeInterval
	/// Above this many entries, the expired ones are dropped before another is added.
	let pruneAbove: Int
	private var entries: [Key: (version: Version, at: Date, value: Value)] = [:]

	init(maxAge: TimeInterval, pruneAbove: Int = 4000) {
		self.maxAge = maxAge
		self.pruneAbove = pruneAbove
	}

	var count: Int { entries.count }

	private static func isFresh(_ at: Date, now: Date, maxAge: TimeInterval) -> Bool {
		let age = now.timeIntervalSince(at)
		return age >= 0 && age < maxAge
	}

	mutating func value(for key: Key, version: Version, now: Date, make: () -> Value) -> Value {
		if let entry = entries[key], entry.version == version, Self.isFresh(entry.at, now: now, maxAge: maxAge) {
			return entry.value
		}
		let value = make()
		if entries[key] == nil, entries.count >= pruneAbove {
			let limit = self.maxAge
			entries = entries.filter { Self.isFresh($0.value.at, now: now, maxAge: limit) }
			if entries.count >= pruneAbove {
				entries.removeAll()
			}
		}
		entries[key] = (version, now, value)
		return value
	}

	mutating func removeAll() {
		entries.removeAll()
	}
}

/// What a node row found in the node's logs. Searching them costs about 1 ms a row, and the
/// list rebuilds a row each time it scrolls back into view, so the answers are remembered per
/// node until it's heard from again (every packet from a node updates its last-heard time), and
/// for at most half a minute, so logs added or deleted without a new packet still show soon.
struct NodeRowLookups {
	var hasPosition = false
	var latestNodeCoordinate: CLLocationCoordinate2D?
	var hasEnvironmentMetrics = false
	var hasDetectionSensorMetrics = false
	var hasTraceRoutes = false
	/// Only looked up when the node has another log, the only time its icon shows.
	var hasDeviceMetrics = false

	struct Key: Hashable {
		let node: PersistentIdentifier
		let includePosition: Bool
		let includeLogAvailability: Bool
	}

	@MainActor private static var memo = VersionedMemo<Key, Date?, NodeRowLookups>(maxAge: 30)

	@MainActor static func lookUp(_ node: NodeInfoEntity, includePosition: Bool, includeLogAvailability: Bool) -> NodeRowLookups {
		guard includePosition || includeLogAvailability else { return NodeRowLookups() }
		let key = Key(node: node.persistentModelID, includePosition: includePosition, includeLogAvailability: includeLogAvailability)
		var looked = false
		let lookups = memo.value(for: key, version: node.lastHeard, now: .now) {
			looked = true
			return NodeRowLookups(searching: node, includePosition: includePosition, includeLogAvailability: includeLogAvailability)
		}
		// Meshtastic Perf: how often a row reused what it found before.
		if !looked { PhonePerf.body("row.lookups.reused") }
		return lookups
	}

	@MainActor static func forgetAll() {
		memo.removeAll()
	}

	init() {}

	@MainActor init(searching node: NodeInfoEntity, includePosition: Bool, includeLogAvailability: Bool) {
		// Meshtastic Perf: each lookup below is timed while a page scrolls (row.*).
		let latestPosition = includePosition ? PhonePerf.work("row.position") { node.latestPosition } : nil
		hasPosition = latestPosition != nil
		latestNodeCoordinate = latestPosition?.nodeCoordinate
		hasEnvironmentMetrics = includeLogAvailability ? PhonePerf.work("row.environment") { node.hasEnvironmentMetrics } : false
		hasDetectionSensorMetrics = includeLogAvailability ? PhonePerf.work("row.sensor") { node.hasDetectionSensorMetrics } : false
		hasTraceRoutes = includeLogAvailability ? PhonePerf.work("row.traceroute") { node.hasTraceRoutes } : false
		let hasOtherLogs = hasPosition || hasEnvironmentMetrics || hasDetectionSensorMetrics || hasTraceRoutes
		hasDeviceMetrics = includeLogAvailability && hasOtherLogs
			? PhonePerf.work("row.devicemetrics") { node.hasDeviceMetrics }
			: false
	}
}
