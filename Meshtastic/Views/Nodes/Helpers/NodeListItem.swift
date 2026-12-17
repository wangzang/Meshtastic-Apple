//
//  NodeListItem.swift
//  Meshtastic
//
//  Created by Garth Vander Houwen on 9/8/23.
//

import SwiftUI
import CoreLocation
import Foundation

struct NodeListRowRefreshGate {
	private var hasRunTask = false

	mutating func shouldRefresh() -> Bool {
		defer { hasRunTask = true }
		return hasRunTask
	}
}

/// A complete, value-type snapshot of everything a node-list row renders, captured from the live
/// `NodeInfoEntity` (and its `user` relationship) while it is valid.
///
/// SwiftData fatally traps (SIGTRAP in `_SD_get_faulting_backingdata_tsd`) when a persisted
/// property — especially a relationship like `NodeInfoEntity.user` — is read on a model whose
/// backing row has been removed. Bulk deletes (`clearStaleNodes`, `clearDatabase`'s
/// `delete(model:)`) invalidate in-memory instances *without* flipping `isDeleted`, so a retained
/// List row that re-evaluates its body before the List drops it reads a zombie and crashes — the
/// top crash on 2.7.15 (NodeListItem/NodeListItemCompact).
///
/// The row memoizes one of these snapshots in `@State` (see `NodeListItem.body`) and renders from
/// it, so a re-evaluation after the model dies never touches the live object. Value types can't
/// fault.
/// What a node row watches to rebuild its snapshot: the last-heard time, the radio's answer on
/// whether it heard the node on the current LoRa settings, which can change without a new packet,
/// and the stored AQI, which is written a little after the packet that changes it.
struct NodeRowRefreshKey: Equatable {
	let lastHeard: Date?
	let heardOnCurrentLora: Bool?
	let airQualityAQI: Int32?
	let airQualityAQIExpiry: Date?

	@MainActor init(_ node: NodeInfoEntity) {
		lastHeard = node.lastHeard
		heardOnCurrentLora = node.heardOnCurrentLora
		airQualityAQI = node.airQualityAQI
		airQualityAQIExpiry = node.airQualityAQIExpiry
	}
}

/// A node row's first snapshot. A class, so keeping it doesn't draw the row a second time the
/// way setting the row's `@State` did. A later snapshot goes in `@State`, which redraws the row,
/// and only when something in it changed.
final class NodeRowFirstSnapshot {
	var summary: NodeListRowSummary?
}

struct NodeListRowSummary: Equatable {
	/// A position as plain numbers, so the summary can be compared.
	struct Coordinate: Equatable {
		let latitude: Double
		let longitude: Double
	}

	#if DEBUG
	@MainActor static var testInitializationObserver: (() -> Void)?
	#endif

	// Identity / name
	let num: Int64
	let shortName: String?
	let displayLongName: String
	let role: DeviceRoles?
	let pkiEncrypted: Bool
	let keyMatch: Bool
	let unmessagable: Bool

	// Node scalars
	let favorite: Bool
	let hasXeddsaSigned: Bool
	let isKeyManuallyVerified: Bool
	let firmwareVersion: String?
	let statusMessage: String?
	let lastHeard: Date?
	let isOnline: Bool
	/// Not heard over RF on the radio's current LoRa settings (firmware 2.8.1+). A different claim
	/// from offline, so the row shows it separately.
	let isUnheardOnCurrentLora: Bool
	let hopsAway: Int32
	let snr: Float
	let rssi: Int32
	let channel: Int32
	let viaMqtt: Bool
	let isStoreForwardRouter: Bool

	// Snapshotted metrics / position / log availability (never vend live PositionEntity/
	// TelemetryEntity — those rows are pruned constantly underneath the list and would fault too).
	let batteryLevel: Int32?
	/// Only looked up when the node has another log, the only time its icon shows.
	let hasDeviceMetrics: Bool
	let hasPosition: Bool
	private let latestNodePosition: Coordinate?
	var latestNodeCoordinate: CLLocationCoordinate2D? {
		latestNodePosition.map { CLLocationCoordinate2D(latitude: $0.latitude, longitude: $0.longitude) }
	}
	let hasEnvironmentMetrics: Bool
	let hasDetectionSensorMetrics: Bool
	let hasTraceRoutes: Bool
	/// The AQI to show, or nil when there's none or it has expired.
	let airQualityAQI: Int?

	/// The AQI the row shows: the stored value, clamped to the 0-500 scale, until it expires.
	static func displayedAirQualityAQI(_ aqi: Int32?, expiry: Date?, now: Date = Date()) -> Int? {
		guard let aqi, let expiry, now < expiry else { return nil }
		return min(500, max(0, Int(aqi)))
	}

	/// Waits until the node's stored AQI expires, at once if it already has. Returns false when
	/// there's no stored AQI, the task was cancelled, or the node is gone, so the caller only
	/// rebuilds when needed.
	@MainActor static func sleepUntilAirQualityExpires(_ node: NodeInfoEntity) async -> Bool {
		guard node.modelContext != nil, !node.isDeleted,
			  node.airQualityAQI != nil, let expiry = node.airQualityAQIExpiry else { return false }
		let delay = expiry.timeIntervalSinceNow
		if delay > 0 {
			do { try await Task.sleep(for: .seconds(delay)) } catch { return false }
		}
		return !Task.isCancelled && node.modelContext != nil && !node.isDeleted
	}

	/// VoiceOver text for the AQI, e.g. "Air quality index 92, Moderate".
	static func airQualityAccessibilityText(_ aqi: Int) -> String {
		String(format: "%@ %d, %@", "Air quality index".localized, aqi, Aqi.getAqi(for: aqi).description)
	}

	@MainActor init(
		node: NodeInfoEntity,
		includeDeviceMetrics: Bool = true,
		includePosition: Bool = true,
		includeLogAvailability: Bool = true
	) {
		#if DEBUG
		Self.testInitializationObserver?()
		#endif

		num = node.num
		// Meshtastic Perf: each lookup below is timed while a page scrolls (row.*).
		// The user is a relationship: reading its first field is what loads it.
		let user = node.user
		let userFields = PhonePerf.work("row.user") {
			(user?.shortName, user?.displayLongName, user?.role, user?.pkiEncrypted, user?.keyMatch, user?.unmessagable)
		}
		shortName = userFields.0
		displayLongName = userFields.1 ?? "Unknown".localized
		role = DeviceRoles(rawValue: Int(userFields.2 ?? 0))
		pkiEncrypted = userFields.3 ?? false
		keyMatch = userFields.4 ?? false
		unmessagable = userFields.5 ?? false

		favorite = node.favorite
		hasXeddsaSigned = node.hasXeddsaSigned
		isKeyManuallyVerified = node.isKeyManuallyVerified
		firmwareVersion = PhonePerf.work("row.metadata") { node.metadata?.firmwareVersion }
		statusMessage = node.statusMessageDisplay
		lastHeard = node.lastHeard
		isOnline = node.isOnline
		isUnheardOnCurrentLora = node.isUnheardOnCurrentLora
		hopsAway = node.hopsAway
		snr = node.snr
		rssi = node.rssi
		channel = node.channel
		viaMqtt = node.viaMqtt
		isStoreForwardRouter = node.isStoreForwardRouter

		// The node keeps its latest battery reading, so the row doesn't search telemetry for it.
		batteryLevel = includeDeviceMetrics ? node.batteryLevel : nil
		// Searching the node's logs is most of a row's cost, so a row scrolled back into view
		// reuses what it found while the node hasn't been heard from since.
		let lookups = NodeRowLookups.lookUp(node, includePosition: includePosition, includeLogAvailability: includeLogAvailability)
		hasPosition = lookups.hasPosition
		latestNodePosition = lookups.latestNodeCoordinate.map { Coordinate(latitude: $0.latitude, longitude: $0.longitude) }
		hasEnvironmentMetrics = lookups.hasEnvironmentMetrics
		hasDetectionSensorMetrics = lookups.hasDetectionSensorMetrics
		hasTraceRoutes = lookups.hasTraceRoutes
		hasDeviceMetrics = lookups.hasDeviceMetrics
		airQualityAQI = Self.displayedAirQualityAQI(node.airQualityAQI, expiry: node.airQualityAQIExpiry)
	}

	/// The security glyph and color for the row — signing state on 2.8+, PKI locks below,
	/// a mismatch warning at any version. Derived from the snapshot so the row never re-reads
	/// `node.user` at render time.
	func keyStatus(isConnectedNode: Bool = false) -> (image: String, color: Color) {
		NodeSecurityIndicator.status(
			firmwareVersion: firmwareVersion,
			pkiEncrypted: pkiEncrypted,
			keyMatch: keyMatch,
			signed: hasXeddsaSigned,
			verified: isKeyManuallyVerified,
			isOwnNode: isConnectedNode
		).glyph
	}
}

struct NodeListItem: View {

	private static let relativeDateFormatter: RelativeDateTimeFormatter = {
		let f = RelativeDateTimeFormatter()
		f.unitsStyle = .full
		return f
	}()

	private static let distanceFormatter: LengthFormatter = {
		let f = LengthFormatter()
		f.unitStyle = .medium
		return f
	}()

	private func accessibilityDescription(_ summary: NodeListRowSummary, cachedLocationData: (nodeLocation: CLLocation, myLocation: CLLocation)?) -> String {
		var desc = ""
		// The device shortName is never overridden by a local display name, so it's safe to branch
		// on it directly here; only the longName fallback needs the display-name-aware variant.
		if let shortName = summary.shortName, !shortName.isEmpty {
			desc = shortName.formatNodeNameForVoiceOver()
		} else if !summary.displayLongName.isEmpty {
			desc = summary.displayLongName
		} else {
			desc = "Unknown".localized + " " + "Node".localized
		}
		if isDirectlyConnected {
			desc += ", " + "Connected".localized
		}
		if summary.favorite {
			desc += ", " + "Favorite".localized
		}
		if let status = summary.statusMessage {
			desc += ", " + String(format: "%@: %@", "Status".localized, status)
		}
		if let lastHeard = summary.lastHeard {
			let relative = Self.relativeDateFormatter.localizedString(for: lastHeard, relativeTo: Date())
			desc += ", " + String(format: "%@: %@", "Last heard".localized, relative)
		}
		if summary.isOnline {
			desc += ", " + "Online".localized
		} else {
			desc += ", " + "Offline".localized
		}
		if summary.isUnheardOnCurrentLora {
			desc += ", " + UnheardOnCurrentLora.label
		}
		if let roleName = summary.role?.name {
			desc += ", " + String(format: "%@: %@", "Role".localized, roleName)
		}
		if summary.hopsAway > 0 {
			desc += ", " + String(localized: "\(Int(summary.hopsAway)) hops away")
		}
		if let battery = summary.batteryLevel {
			if battery > 100 {
				desc += ", " + "Plugged in".localized
			} else if battery == 100 {
				desc += ", " + "Charging".localized
			} else {
				desc += ", " + String(format: "%@: %@", "Battery".localized, (Double(battery) / 100).formatted(.percent))
			}
		}
		if let aqi = summary.airQualityAQI {
			desc += ", " + NodeListRowSummary.airQualityAccessibilityText(aqi)
		}
		if !isDirectlyConnected, let (nodeCoord, myCoord) = cachedLocationData {
			let metersAway = nodeCoord.distance(from: myCoord)
			let formattedDistance = Self.distanceFormatter.string(fromMeters: metersAway)
			desc += ", " + String(format: "%@: %@", "Distance".localized, formattedDistance)
			let trueBearing = getBearingBetweenTwoPoints(point1: myCoord, point2: nodeCoord)
			let heading = Measurement(value: trueBearing, unit: UnitAngle.degrees)
			let formattedHeading = heading.formatted(.measurement(width: .narrow, numberFormatStyle: .number.precision(.fractionLength(0))))
			desc += ", " + "Heading".localized + " " + formattedHeading
		}
		if summary.snr != 0 && !summary.viaMqtt {
			let signalStrength: BLESignalStrength
			if summary.snr < -10 {
				signalStrength = .weak
			} else if summary.snr < 5 {
				signalStrength = .normal
			} else {
				signalStrength = .strong
			}
			let signalString: String
			switch signalStrength {
			case .weak:
				signalString = "Signal strength weak".localized
			case .normal:
				signalString = "Signal strength normal".localized
			case .strong:
				signalString = "Signal strength strong".localized
			}
			desc += ", " + signalString
		}
		// The signing state shows only as the glyph beside the name, so VoiceOver
		// announces it too — affirmative only, never for unsigned nodes.
		if summary.hasXeddsaSigned {
			desc += ", " + "Signed node".localized
		}
		return desc
	}

	@Bindable var node: NodeInfoEntity
	/// The memoized value-type snapshot the row renders from. Captured while the node is live and
	/// never re-derived from the live model during a plain re-evaluation, so a retained row can't
	/// fault on a zombie @Model. Refreshed (guarded) when the node's `lastHeard` changes or the
	/// row comes back into view, and set only when the refresh found something new.
	@State private var rowSummary: NodeListRowSummary?
	/// The snapshot the row first drew with. See `NodeRowFirstSnapshot`.
	@State private var firstSnapshot = NodeRowFirstSnapshot()
	@State private var refreshGate = NodeListRowRefreshGate()
	var isDirectlyConnected: Bool
	var connectedNode: Int64
	var modemPreset: ModemPresets = ModemPresets(rawValue: UserDefaults.modemPreset) ?? ModemPresets.longFast

	private func makeSummary() -> NodeListRowSummary {
		PhonePerf.work("row.summary") { NodeListRowSummary(node: node) }
	}

	/// The first snapshot, read from the live node only while it's still valid.
	private func firstSummaryIfLive() -> NodeListRowSummary? {
		guard node.modelContext != nil && !node.isDeleted else { return nil }
		let summary = makeSummary()
		firstSnapshot.summary = summary
		return summary
	}

	/// Redraws the row with a new snapshot only if something in it changed.
	private func refreshSummary() {
		let fresh = makeSummary()
		if fresh != (rowSummary ?? firstSnapshot.summary) {
			rowSummary = fresh
		} else {
			// Meshtastic Perf: a refresh that found nothing new and didn't redraw the row.
			PhonePerf.body("row.unchanged")
		}
	}

	func locationData(for nodeCoordinate: CLLocationCoordinate2D?) -> (nodeLocation: CLLocation, myLocation: CLLocation)? {
		guard let nodeCoordinate else {
			return nil
		}
		guard let currentLocation = LocationsHandler.shared.locationsArray.last else {
			return nil
		}

		let myCoord = CLLocation(latitude: currentLocation.coordinate.latitude, longitude: currentLocation.coordinate.longitude)

		if myCoord.coordinate.longitude != LocationsHandler.DefaultLocation.longitude && myCoord.coordinate.latitude != LocationsHandler.DefaultLocation.latitude {
			return (CLLocation(latitude: nodeCoordinate.latitude, longitude: nodeCoordinate.longitude), myCoord)
		}
		return nil
	}

	var body: some View {
		let _ = PhonePerf.body("NodeListItem")
		// Render from the cached snapshot whenever we have one — this path never touches the live
		// @Model, so a row retained past the node's deletion (nodes/positions are pruned constantly;
		// bulk deletes leave zombies that `isDeleted` doesn't flag) can't fault. Only the first
		// appearance reads the live node, and only while it's still valid.
		if let summary = rowSummary ?? firstSnapshot.summary ?? firstSummaryIfLive() {
			// Meshtastic Perf: how long building the row's views takes.
			PhonePerf.work("row.body") { rowContent(summary) }
		} else {
			EmptyView()
		}
	}

	@ViewBuilder private func rowContent(_ summary: NodeListRowSummary) -> some View {
		let cachedBatteryLevel = summary.batteryLevel
		let cachedLocationData = connectedNode == summary.num ? nil : locationData(for: summary.latestNodeCoordinate)
		let cachedHasPositions = summary.hasPosition
		let cachedHasDeviceMetrics = summary.hasDeviceMetrics
		let cachedHasEnvironmentMetrics = summary.hasEnvironmentMetrics
		let cachedHasDetectionSensorMetrics = summary.hasDetectionSensorMetrics
		let cachedHasTraceRoutes = summary.hasTraceRoutes
		let cachedHasLogs = cachedHasPositions || cachedHasEnvironmentMetrics || cachedHasDetectionSensorMetrics || cachedHasTraceRoutes
		let statusMessage = summary.statusMessage
		// Meshtastic Perf: how long the VoiceOver text takes; it's built on every draw.
		let accessibilityText: String = PhonePerf.work("row.a11y") { accessibilityDescription(summary, cachedLocationData: cachedLocationData) }
		// A plain VStack — NOT LazyVStack. A LazyVStack reports inconsistent self-sized
		// heights when measured inside a List cell (it sizes lazily from a scroll viewport),
		// which sends UICollectionViewCompositionalLayout into a recursive layout loop and
		// traps on iOS 18+/26 (_UICollectionViewFeedbackLoopDebugger). The laziness was also
		// pointless here — it wrapped a single HStack.
		VStack(alignment: .leading) {
			HStack {
				VStack(alignment: .center) {
					CircleText(text: summary.shortName ?? "?", color: Color(UIColor(hex: UInt32(summary.num))), circleSize: 70)
						.padding(.trailing, 5)
					if let batteryLevel = cachedBatteryLevel {
						BatteryCompact(batteryLevel: batteryLevel, font: .caption, iconFont: .callout, color: .accentColor)
							.padding(.trailing, 5)
					}
					if let aqi = summary.airQualityAQI {
						NodeRowAirQuality(aqi: aqi, font: .caption)
							.padding(.trailing, 5)
					}
				}
				VStack(alignment: .leading) {
					HStack {
						let (image, color) = summary.keyStatus(isConnectedNode: isDirectlyConnected)
						IconAndText(systemName: image,
									imageColor: color,
									text: summary.displayLongName.addingVariationSelectors,
									textColor: .primary)
						if summary.favorite {
							Spacer()
							Image(systemName: "star.fill")
								.symbolRenderingMode(.multicolor)
						}
					}
					// User-authored status broadcast by the node — shown directly beneath the
					// name, clamped to 2 lines so it can never grow the card unbounded. Omitted
					// entirely when empty (no placeholder). Untrusted free text: plain only.
					if let statusMessage {
						NodeCardStatusRow(
							status: statusMessage,
							iconWidth: 30,
							textFont: UIDevice.current.userInterfaceIdiom == .phone ? .callout : .caption,
							lineLimit: 2
						)
					}
					if isDirectlyConnected {
						IconAndText(systemName: "antenna.radiowaves.left.and.right.circle.fill",
									imageColor: .green,
									text: "Connected".localized)
					}
					if summary.lastHeard?.timeIntervalSince1970 ?? 0 > 0 && summary.lastHeard! < Calendar.current.date(byAdding: .year, value: 1, to: Date())! {
						IconAndText(systemName: summary.isOnline ? "checkmark.circle.fill" : "moon.circle.fill",
									imageColor: summary.isOnline ? .green : .orange,
							text: summary.lastHeard?.formatted(date: .numeric, time: .shortened) ?? "Unknown Age".localized)
					}
					if summary.isUnheardOnCurrentLora {
						IconAndText(systemName: UnheardOnCurrentLora.systemImage,
									imageColor: .secondary,
									text: UnheardOnCurrentLora.shortLabel)
					}
					IconAndText(systemName: summary.role?.systemName ?? "figure",
								text: String(localized: "Role: \(summary.role?.name ?? "Unknown".localized)"))
					if summary.unmessagable {
						IconAndText(systemName: "iphone.slash",
									renderingMode: .multicolor,
									text: "Unmonitored".localized)
					}
					if summary.isStoreForwardRouter {
						IconAndText(systemName: "envelope.arrow.triangle.branch",
									renderingMode: .multicolor,
									text: "Store & Forward".localized)
					}

					if connectedNode != summary.num {
						HStack {
							if let (nodeCoord, myCoord) = cachedLocationData {
								let metersAway = nodeCoord.distance(from: myCoord)
								Image(systemName: "lines.measurement.horizontal")
									.font(.callout)
									.symbolRenderingMode(.multicolor)
									.frame(width: 30)
								DistanceText(meters: metersAway)
									.font(UIDevice.current.userInterfaceIdiom == .phone ? .callout : .caption)
									.foregroundColor(.gray)
								let trueBearing = getBearingBetweenTwoPoints(point1: myCoord, point2: nodeCoord)
								let headingDegrees = Measurement(value: trueBearing, unit: UnitAngle.degrees)
								Image(systemName: "location.north")
									.font(.callout)
									.symbolRenderingMode(.multicolor)
									.clipShape(Circle())
									.rotationEffect(Angle(degrees: headingDegrees.value))
								let heading = Measurement(value: trueBearing, unit: UnitAngle.degrees)
								Text("\(heading.formatted(.measurement(width: .narrow, numberFormatStyle: .number.precision(.fractionLength(0)))))")
									.font(UIDevice.current.userInterfaceIdiom == .phone ? .callout : .caption)
									.foregroundColor(.gray)
							}
						}
					}
					HStack {
						if summary.channel > 0 {
							IconAndText(systemName: "\(summary.channel).circle.fill", text: "Channel".localized)
						}

						if summary.viaMqtt && connectedNode != summary.num {
							IconAndText(systemName: "dot.radiowaves.up.forward",
										renderingMode: .multicolor,
										text: "MQTT")
						}
					}
					if cachedHasLogs {
						HStack {
							IconAndText(systemName: "scroll", text: "Logs:".localized)
							if cachedHasDeviceMetrics {
								DefaultIcon(systemName: "flipphone")
							}
							if cachedHasPositions {
								DefaultIcon(systemName: "mappin.and.ellipse")
							}
							if cachedHasEnvironmentMetrics {
								DefaultIcon(systemName: "cloud.sun.rain")
							}
							if cachedHasDetectionSensorMetrics {
								DefaultIcon(systemName: "sensor")
							}
							if cachedHasTraceRoutes {
								DefaultIcon(systemName: "signpost.right.and.left")
							}
						}
					}
					if summary.hopsAway > 0 {
						HStack {
							IconAndText(systemName: "hare", text: "Hops Away:".localized)
							Image(systemName: "\(summary.hopsAway).square")
								.font(.title2)
						}
					} else {
						if summary.snr != 0 && !summary.viaMqtt {
							LoRaSignalStrengthMeter(snr: summary.snr, rssi: summary.rssi, preset: modemPreset, compact: true)
								.padding(.top, cachedHasLogs ? 0 : 15)
						}
					}
				}
				.frame(maxWidth: .infinity, alignment: .leading)
			}
		}
		.padding(.top, 3)
		.padding(.bottom, 3)
		// Gate the identity on liveness too: `.task(id:)` reads the node during body construction,
		// which would fault on an invalidated model before the body's guard runs.
		.task(id: (node.modelContext != nil && !node.isDeleted) ? NodeRowRefreshKey(node) : nil) {
			// Refresh the snapshot when the node changes, but only while it is still live.
			guard node.modelContext != nil && !node.isDeleted else { return }
			// The initial snapshot was just built synchronously; later task runs represent a
			// last-heard or heard-on-current-LoRa change, or the row reappearing, and must refresh
			// all snapshotted fields.
			if refreshGate.shouldRefresh() {
				refreshSummary()
			}
			// Nothing else rebuilds the row as time passes, so hide the AQI when it expires.
			guard await NodeListRowSummary.sleepUntilAirQualityExpires(node) else { return }
			refreshSummary()
		}
		.accessibilityElement(children: .ignore)
		.accessibilityLabel(accessibilityText)
	}
}

/// Single source of truth for the Status Message presentation so the Notes glyph, color,
/// and plain-text/clamp policy stay identical across every surface that shows a node's
/// status (the two list cards and node detail) — the design spec requires the *same* Notes
/// icon on every surface and client.
enum NodeStatusStyle {
	/// The Notes glyph that labels a node's status everywhere it appears.
	static let glyph = "note.text"
}

/// The user-authored status row shown directly beneath a node's name on the list cards
/// (`NodeListItem`, `NodeListItemCompact`). Renders the Notes glyph (decorative) plus the
/// status as verbatim, clamped, plain text — `Text(_: String)` never parses markdown, so
/// untrusted mesh text can't inject markup. Callers gate on `node.statusMessageDisplay`.
struct NodeCardStatusRow: View {
	let status: String
	/// Width of the leading icon column; pass the surrounding rows' column width (e.g. 30)
	/// to keep the glyph aligned with sibling metadata icons, or `nil` for natural width.
	var iconWidth: CGFloat?
	var iconFont: Font = .callout
	var textFont: Font
	var lineLimit: Int

	var body: some View {
		let _ = PhonePerf.body("NodeCardStatusRow")
		HStack(alignment: .top) {
			Image(systemName: NodeStatusStyle.glyph)
				.font(iconFont)
				.symbolRenderingMode(.hierarchical)
				.foregroundColor(.secondary)
				.frame(width: iconWidth)
				.accessibilityHidden(true)
			Text(status)
				.font(textFont)
				.foregroundColor(.primary)
				.lineLimit(lineLimit)
				.truncationMode(.tail)
				.allowsTightening(true)
		}
	}
}

/// The node row's AQI: a small dot in the category color beside the number, which keeps the
/// row's text color so it stays readable on every category.
struct NodeRowAirQuality: View {
	let aqi: Int
	var font: Font = .caption

	var body: some View {
		let _ = PhonePerf.body("NodeRowAirQuality")
		HStack(spacing: 4) {
			Circle()
				.fill(Aqi.getAqi(for: aqi).color)
				.frame(width: 8, height: 8)
			Text("AQI \(aqi)")
				.font(font)
				.foregroundColor(.gray)
				.lineLimit(1)
				.fixedSize()
		}
	}
}

struct DefaultIcon: View {
	let systemName: String

	var body: some View {
		let _ = PhonePerf.body("DefaultIcon")
		Image(systemName: systemName)
			.symbolRenderingMode(.hierarchical)
			.font(.callout)
	}
}

struct IconAndText: View {
	let systemName: String
	var imageColor: Color?
	var renderingMode: SymbolRenderingMode = .hierarchical
	let text: String
	var textColor: Color = .gray

	/// System symbol when the name resolves, custom symbol from the asset catalog otherwise
	/// (custom.link.slash, radio.badge.shield.checkmark, ...). Custom symbols follow the same
	/// template pipeline, so rendering mode and color apply either way.
	private var symbolImage: Image {
		UIImage(systemName: systemName) != nil ? Image(systemName: systemName) : Image(systemName)
	}

	@ViewBuilder
	var image: some View {
		if let color = imageColor {
			symbolImage
				.foregroundColor(color)
		} else {
			symbolImage
		}
	}

	var body: some View {
		let _ = PhonePerf.body("IconAndText")
		HStack {
			image
				.font(.callout)
				.symbolRenderingMode(renderingMode)
				.frame(width: 30)
			Text(text)
				.font(UIDevice.current.userInterfaceIdiom == .phone ? .callout : .caption)
				.foregroundColor(textColor)
				.allowsTightening(true)
		}
	}
}

#Preview {
	List {
		NodeListItem(node: {
			let nodeInfo = NodeInfoEntity()
			let user = UserEntity()
			user.longName = "Test User"
			user.shortName = "TU"
			nodeInfo.user = user
			return nodeInfo
		}(), isDirectlyConnected: true, connectedNode: 0, modemPreset: .longFast)
	}
}
