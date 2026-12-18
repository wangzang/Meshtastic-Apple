import SwiftData
import SwiftUI

struct ExchangePositionsButton: View {
	var node: NodeInfoEntity
	var connectedNode: NodeInfoEntity

	@EnvironmentObject var accessoryManager: AccessoryManager

	@State private var isPresentingPositionSentAlert: Bool = false
	@State private var isPresentingPositionFailedAlert: Bool = false
	@State private var failureReason = ""

	var body: some View {
		let _ = PhonePerf.body("ExchangePositionsButton")
		let configuredHopLimit: Int32 = {
			guard let config = connectedNode.loRaConfig, !config.isDeleted else { return 3 }
			return config.hopLimit > 0 ? config.hopLimit : 3
		}()
		let hopsAway = Int32(truncatingIfNeeded: node.hopsAway > configuredHopLimit ? node.hopsAway : configuredHopLimit)
		Button {
			Task {
				do {
					try await accessoryManager.sendPosition(
						channel: node.channel,
						destNum: node.num,
						hopsAway: hopsAway,
						wantResponse: true,
						exchangeWith: node.user?.displayLongName ?? node.num.toHex()
					)
					Task { @MainActor in
						isPresentingPositionSentAlert = true
						DispatchQueue.main.asyncAfter(deadline: .now() + 2.0) {
							isPresentingPositionSentAlert = false
						}
					}
				} catch {
					// Stays up until dismissed, so the reason can be read.
					let reason = error.localizedDescription
					Task { @MainActor in
						failureReason = reason
						isPresentingPositionFailedAlert = true
					}
				}
			}

		} label: {
			Label {
				Text("Exchange Positions")
			} icon: {
				Image(systemName: "arrow.triangle.2.circlepath")
					.symbolRenderingMode(.hierarchical)
			}
		}.hostedAlert(
			"Position Sent",
			isPresented: $isPresentingPositionSentAlert
		) {
			Button("OK") {	}.keyboardShortcut(.defaultAction)
		} message: {
			Text("Your position has been sent with a request for a response with their position. You will receive a notification when a position is returned, or be told why if the exchange fails.")
		}.hostedAlert(
			"Position Exchange Failed",
			isPresented: $isPresentingPositionFailedAlert
		) {
			Button("OK") {	}.keyboardShortcut(.defaultAction)
		} message: {
			Text(failureReason)
		}
	}
}

// TODO: Fix preview for SwiftData
/*
#Preview {
	let node = NodeInfoEntity()
	node.num = 123456789
	let connectedNode = NodeInfoEntity()
	connectedNode.num = 987654321
	ExchangePositionsButton(node: node, connectedNode: connectedNode)
		.environmentObject(AccessoryManager.shared)
}
*/
