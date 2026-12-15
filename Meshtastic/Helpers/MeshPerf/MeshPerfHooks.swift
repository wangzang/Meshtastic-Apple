import Foundation

// Mesh Perf (perf branch only): which build sent a report, and the app's hooks into the meter.

/// The build's identity for its reports. The fork's TestFlight workflow writes the source commit
/// and branch into the archived Info.plist (MeshPerfSourceCommit, MeshPerfSourceBranch).
struct MeshPerfBuildIdentity {
	let version: String
	let build: String
	let commit: String
	let branch: String

	static let current: MeshPerfBuildIdentity = {
		let info = Bundle.main.infoDictionary ?? [:]
		func value(_ key: String) -> String {
			let text = (info[key] as? String ?? "").trimmingCharacters(in: .whitespacesAndNewlines)
			return text.hasPrefix("$(") ? "" : text
		}
		return MeshPerfBuildIdentity(
			version: value("CFBundleShortVersionString"),
			build: value("CFBundleVersion"),
			commit: value("MeshPerfSourceCommit"),
			branch: value("MeshPerfSourceBranch")
		)
	}()
}

enum MeshPerf {
	/// Called once at launch: what "live" and "transfer" mean here, and Apple's daily MetricKit.
	@MainActor static func start(accessoryManager: AccessoryManager) {
		let meter = PhonePerfMeter.shared
		meter.attach { [weak accessoryManager] in
			guard let accessoryManager else { return (false, false) }
			return (accessoryManager.isConnected, accessoryManager.isHighMeshTraffic)
		}
		meter.startMetricKit()
	}
}
