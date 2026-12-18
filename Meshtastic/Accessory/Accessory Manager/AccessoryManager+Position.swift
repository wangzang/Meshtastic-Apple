//
//  AccessoryManager+Position.swift
//  Meshtastic
//
//  Created by Jake Bordens on 7/24/25.
//

import Foundation
import OSLog
import MeshtasticProtobufs
import CoreLocation

/// Why the phone's position could not be sent, said so the person can do something about it.
enum PhonePositionError: Error, LocalizedError {
	case notConnected
	case locationNotAllowed
	case locationRestricted
	case locationNotAskedYet
	case locationNotStarted
	case noFixYet

	var errorDescription: String? {
		switch self {
		case .notConnected:
			return "Not connected to a radio.".localized
		case .locationNotAllowed:
			return "The app isn't allowed to use your location, or Location Services are off. Exchanging positions sends your phone's position, so it needs location access. You can turn it on in Settings > Privacy & Security > Location Services.".localized
		case .locationRestricted:
			return "Location access is restricted on this phone, for example by Screen Time or a device management profile, so there is no position to send.".localized
		case .locationNotAskedYet:
			return "The app hasn't been given location access yet, so there is no position to send.".localized
		case .locationNotStarted:
			return "Location access was turned on after the app opened, and the app hasn't read your location since. Close the app and open it again.".localized
		case .noFixYet:
			return "Your phone doesn't have a location yet. Try again in a moment.".localized
		}
	}

	/// Why the phone has no position to send.
	@MainActor static var noPhoneLocation: PhonePositionError {
		let locations = LocationsHandler.shared
		switch locations.manager.authorizationStatus {
		case .denied:
			return .locationNotAllowed
		case .restricted:
			return .locationRestricted
		case .notDetermined:
			return .locationNotAskedYet
		default:
			return locations.locationDeliveryStarted ? .noFixYet : .locationNotStarted
		}
	}
}

extension AccessoryManager {
	nonisolated static func locationProviderSleepSeconds(configuredInterval: Int) -> Int {
		max(5, configuredInterval)
	}

	func initializeLocationProvider() {
		self.locationTask = Task {
			// Meshtastic Perf: each run of this timer, and how it ends, go to the location counters.
			PerfLocation.event("sender_start", "every \(Self.locationProviderSleepSeconds(configuredInterval: UserDefaults.provideLocationInterval)) s")
			repeat {
				let sleepSeconds = Self.locationProviderSleepSeconds(configuredInterval: UserDefaults.provideLocationInterval)
				try? await Task.sleep(for: .seconds(sleepSeconds)) // Throws if task is cancelled

				guard let fromNodeNum = activeConnection?.device.num else {
					PerfLocation.event("sender_end", "no radio")
					return
				}

				if UserDefaults.provideLocation {
					do {
						_ = try await sendPosition(channel: 0, destNum: fromNodeNum, wantResponse: false)
						PerfLocation.send("sent")
					} catch {
						// As before, an error ends the timer until the next connection.
						PerfLocation.send(LocationsHandler.shared.locationsArray.isEmpty ? "no_fix" : "failed")
						PerfLocation.event("sender_end", "after a failed send")
						throw error
					}
				} else {
					PerfLocation.send("off")
				}
			} while !Task.isCancelled
			PerfLocation.event("sender_end", "cancelled")
		}
	}

	/// `exchangeWith`: the node's name when this is a position exchange, so a routing error
	/// that answers it can be shown.
	public func sendPosition(channel: Int32, destNum: Int64, hopsAway: Int32 = 0, wantResponse: Bool, exchangeWith nodeName: String? = nil) async throws {
		guard let fromNodeNum = activeConnection?.device.num else {
			throw PhonePositionError.notConnected
		}

		guard let positionPacket = try await getPositionFromPhoneGPS(destNum: destNum, fixedPosition: false) else {
			let reason = PhonePositionError.noPhoneLocation
			Logger.services.error("Unable to get position data from device GPS to send to node: \(String(describing: reason), privacy: .public)")
			throw reason
		}

		var meshPacket = MeshPacket()
		meshPacket.to = UInt32(destNum)
		meshPacket.channel = UInt32(channel)
		meshPacket.from	= UInt32(fromNodeNum)
		if hopsAway > 0 {
			meshPacket.hopLimit = UInt32(truncatingIfNeeded: hopsAway)
		}
		if nodeName != nil {
			// The app picks the id, so a routing error can be matched to this exchange, and
			// asks for an acknowledgment, so the radio reports a send that never arrives. A
			// telemetry request is sent the same way.
			meshPacket.id = UInt32.random(in: UInt32(UInt8.max)..<UInt32.max)
			meshPacket.wantAck = true
		}
		var dataMessage = DataMessage()
		if let serializedData: Data = try? positionPacket.serializedData() {
			dataMessage.payload = serializedData
			dataMessage.portnum = PortNum.positionApp
			dataMessage.wantResponse = wantResponse
			meshPacket.decoded = dataMessage
		} else {
			Logger.services.error("Failed to serialize position packet data")
			throw AccessoryError.ioFailed("sendPosition: Unable to serialize position packet data")
		}

		var toRadio: ToRadio!
		toRadio = ToRadio()
		toRadio.packet = meshPacket
		// Before the send, so a fast routing error from the connected radio finds its request.
		if let nodeName {
			TelemetryRequestTracker.shared.sent(id: meshPacket.id, kind: .positionExchange, nodeName: nodeName)
		}
		do {
			try await self.send(toRadio)
		} catch {
			if nodeName != nil {
				TelemetryRequestTracker.shared.forget(id: meshPacket.id)
			}
			throw error
		}
	}

	public func getPositionFromPhoneGPS(destNum: Int64, fixedPosition: Bool) async throws -> Position? {
		var positionPacket = Position()

		guard let lastLocation = LocationsHandler.shared.locationsArray.last else {
			return nil
		}

		if lastLocation == CLLocation(latitude: 0, longitude: 0) {
			return nil
		}

		positionPacket.latitudeI = Int32(lastLocation.coordinate.latitude * 1e7)
		positionPacket.longitudeI = Int32(lastLocation.coordinate.longitude * 1e7)
		// The radio sets its clock from `time`, so it is the phone's clock now. The fix can be
		// much older when the phone isn't moving; its time goes in `timestamp`.
		positionPacket.time = UInt32(Date().timeIntervalSince1970)
		positionPacket.timestamp = UInt32(lastLocation.timestamp.timeIntervalSince1970)
		positionPacket.altitude = Int32(lastLocation.altitude)
		positionPacket.satsInView = UInt32(LocationsHandler.satsInView)
		positionPacket.setSpeedTrackAndHae(from: lastLocation)
		/// Set location source for time
		if !fixedPosition {
			/// From GPS treat time as good
			positionPacket.locationSource = Position.LocSource.locExternal
		} else {
			/// From GPS, but time can be old and have drifted
			positionPacket.locationSource = Position.LocSource.locManual
		}
		return positionPacket
	}
}
