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
		#expect(NodeListScrollHold().shouldRefresh(now: start))
	}

	@Test func holdsWhileScrolling() {
		var hold = NodeListScrollHold()
		#expect(!hold.phaseChanged(isScrolling: true, now: start))
		#expect(!hold.shouldRefresh(now: start))
		#expect(!hold.shouldRefresh(now: start.addingTimeInterval(9.9)))
	}

	@Test func comingToRestCatchesUpOnce() {
		var hold = NodeListScrollHold()
		_ = hold.phaseChanged(isScrolling: true, now: start)
		#expect(hold.phaseChanged(isScrolling: false, now: start.addingTimeInterval(1)))
		#expect(hold.shouldRefresh(now: start.addingTimeInterval(1)))
		#expect(!hold.phaseChanged(isScrolling: false, now: start.addingTimeInterval(2)))
	}

	@Test func aScrollThatNeverEndsHoldsAtMostMaxHold() {
		var hold = NodeListScrollHold()
		_ = hold.phaseChanged(isScrolling: true, now: start)
		#expect(hold.shouldRefresh(now: start.addingTimeInterval(NodeListScrollHold.maxHold)))
	}

	/// Flicking again before the list comes to rest is one long scroll; build 30 let refreshes
	/// back in 10 s after its first touch.
	@Test func eachFlickRestartsTheHold() {
		var hold = NodeListScrollHold()
		_ = hold.phaseChanged(isScrolling: true, now: start)
		_ = hold.phaseChanged(isScrolling: true, now: start.addingTimeInterval(8))
		#expect(!hold.shouldRefresh(now: start.addingTimeInterval(12)))
		#expect(hold.shouldRefresh(now: start.addingTimeInterval(8 + NodeListScrollHold.maxHold)))
	}
}
