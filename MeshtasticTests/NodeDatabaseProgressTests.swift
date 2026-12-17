//
//  NodeDatabaseProgressTests.swift
//  MeshtasticTests
//

import Foundation
import Testing
@testable import Meshtastic

@Suite("NodeDatabaseProgress")
struct NodeDatabaseProgressTests {
	private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

	@Test func showsTheFirstNode() {
		#expect(NodeDatabaseProgress.shouldShow(lastShownAt: nil, now: start))
	}

	@Test func skipsNodesThatArriveSoonAfter() {
		#expect(!NodeDatabaseProgress.shouldShow(lastShownAt: start, now: start))
		#expect(!NodeDatabaseProgress.shouldShow(lastShownAt: start, now: start.addingTimeInterval(0.2)))
	}

	@Test func showsAgainAfterTheInterval() {
		let later = start.addingTimeInterval(NodeDatabaseProgress.interval)
		#expect(NodeDatabaseProgress.shouldShow(lastShownAt: start, now: later))
	}
}
