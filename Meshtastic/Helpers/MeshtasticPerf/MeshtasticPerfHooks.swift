import Foundation
import CoreLocation
import UIKit

// Meshtastic Perf (perf branch only): which build sent a report, and the app's hooks into the meter.

/// The build's identity for its reports. The fork's TestFlight workflow writes the source commit
/// and branch into the archived Info.plist (MeshtasticPerfSourceCommit, MeshtasticPerfSourceBranch).
struct MeshtasticPerfBuildIdentity {
	let version: String
	let build: String
	let commit: String
	let branch: String

	static let current: MeshtasticPerfBuildIdentity = {
		let info = Bundle.main.infoDictionary ?? [:]
		func value(_ key: String) -> String {
			let text = (info[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
			return text.hasPrefix("$(") ? "" : text
		}
		return MeshtasticPerfBuildIdentity(
			version: value("CFBundleShortVersionString"),
			build: value("CFBundleVersion"),
			commit: value("MeshtasticPerfSourceCommit"),
			branch: value("MeshtasticPerfSourceBranch")
		)
	}()
}

enum MeshtasticPerf {
	/// Called once at launch: what "live" and "transfer" mean here, and Apple's daily MetricKit.
	@MainActor static func start(accessoryManager: AccessoryManager) {
		let meter = PhonePerfMeter.shared
		meter.attach { [weak accessoryManager] in
			guard let accessoryManager else { return (false, false) }
			return (accessoryManager.isConnected, accessoryManager.isHighMeshTraffic)
		}
		meter.startMetricKit()
		meter.attachLocationSettings { locationSettings() }
	}

	/// Called from application(_:didFinishLaunchingWithOptions:) before location starts. iOS's
	/// launch options say why it started the app: a location event, a Bluetooth restore, a
	/// notification. None: opened, or started ahead of time by iOS (prewarming); a foreground
	/// event right after says which. (applicationState can't tell: a SwiftUI app is still in the
	/// background state here even when opened.)
	@MainActor static func launched(options: [UIApplication.LaunchOptionsKey: Any]?) {
		let meter = PhonePerfMeter.shared
		meter.attachLocationSettings { locationSettings() }
		let keys = (options ?? [:]).keys.map { key -> String in
			switch key {
			case .location: return "location"
			case .bluetoothCentrals: return "bluetooth"
			case .remoteNotification: return "notification"
			default: return key.rawValue.replacingOccurrences(of: "UIApplicationLaunchOptions", with: "")
			}
		}.sorted()
		meter.locationLaunch(reason: keys.isEmpty ? "no reason given" : keys.joined(separator: ", "))
	}

	/// The location settings as the meter records them: Share Location and its interval, the
	/// 5 m filter the running app uses (read once at launch), and iOS's permission.
	@MainActor static func locationSettings() -> [(String, String)] {
		let handler = LocationsHandler.shared
		var out = [("settings", "share \(UserDefaults.provideLocation ? "on" : "off"), every \(UserDefaults.provideLocationInterval) s, 5 m filter \(handler.enableSmartPosition ? "on" : "off")")]
		if handler.enableSmartPosition != UserDefaults.enableSmartPosition {
			out.append(("settings_pending", "Accurate Locations Only \(UserDefaults.enableSmartPosition ? "on" : "off") from the next launch"))
		}
		let auth: String
		switch handler.manager.authorizationStatus {
		case .authorizedAlways: auth = "always"
		case .authorizedWhenInUse: auth = "while using"
		case .denied: auth = "denied"
		case .restricted: auth = "restricted"
		case .notDetermined: auth = "not asked"
		@unknown default: auth = "other"
		}
		out.append(("auth", auth + (handler.manager.accuracyAuthorization == .fullAccuracy ? ", precise" : ", approximate")))
		return out
	}
}
