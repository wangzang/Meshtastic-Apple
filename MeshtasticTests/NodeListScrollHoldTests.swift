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
		hold.phaseChanged(isScrolling: true, now: start)
		#expect(!hold.shouldRefresh(now: start))
		#expect(!hold.shouldRefresh(now: start.addingTimeInterval(9.9)))
	}

	/// Build 31 caught up the moment the list stopped, where the next flick of a quick series
	/// lands.
	@Test func catchesUpOnceStillForRestDelay() {
		var hold = NodeListScrollHold()
		hold.phaseChanged(isScrolling: true, now: start)
		hold.phaseChanged(isScrolling: false, now: start.addingTimeInterval(1))
		#expect(!hold.shouldRefresh(now: start.addingTimeInterval(1)))
		#expect(!hold.shouldRefresh(now: start.addingTimeInterval(1.9)))
		#expect(hold.shouldRefresh(now: start.addingTimeInterval(1 + NodeListScrollHold.restDelay)))
		#expect(hold.shouldRefresh(now: start.addingTimeInterval(60)))
	}

	@Test func aFlickBeforeTheCatchUpKeepsHolding() {
		var hold = NodeListScrollHold()
		hold.phaseChanged(isScrolling: true, now: start)
		hold.phaseChanged(isScrolling: false, now: start.addingTimeInterval(1))
		hold.phaseChanged(isScrolling: true, now: start.addingTimeInterval(1.5))
		#expect(!hold.shouldRefresh(now: start.addingTimeInterval(3)))
	}

	@Test func aScrollThatNeverEndsHoldsAtMostMaxHold() {
		var hold = NodeListScrollHold()
		hold.phaseChanged(isScrolling: true, now: start)
		#expect(hold.shouldRefresh(now: start.addingTimeInterval(NodeListScrollHold.maxHold)))
	}

	/// Flicking again before the list comes to rest is one long scroll; build 30 let refreshes
	/// back in 10 s after its first touch.
	@Test func eachFlickRestartsTheHold() {
		var hold = NodeListScrollHold()
		hold.phaseChanged(isScrolling: true, now: start)
		hold.phaseChanged(isScrolling: true, now: start.addingTimeInterval(8))
		#expect(!hold.shouldRefresh(now: start.addingTimeInterval(12)))
		#expect(hold.shouldRefresh(now: start.addingTimeInterval(8 + NodeListScrollHold.maxHold)))
	}
}
