//
//  NodeListScrollHoldTests.swift
//  MeshtasticTests
//

import Foundation
import Testing
@testable import Meshtastic

@Suite("NodeListScrollHold")
struct NodeListScrollHoldTests {
	private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

	@Test func refreshesWhileStill() {
		#expect(NodeListScrollHold.shouldRefresh(scrollingSince: nil, now: start))
	}

	@Test func holdsWhileScrolling() {
		#expect(!NodeListScrollHold.shouldRefresh(scrollingSince: start, now: start))
		#expect(!NodeListScrollHold.shouldRefresh(scrollingSince: start, now: start.addingTimeInterval(9.9)))
	}

	@Test func aScrollThatNeverEndsHoldsAtMostMaxHold() {
		let later = start.addingTimeInterval(NodeListScrollHold.maxHold)
		#expect(NodeListScrollHold.shouldRefresh(scrollingSince: start, now: later))
	}
}
