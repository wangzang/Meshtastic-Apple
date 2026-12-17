//
//  PhonePerfLedgerTests.swift
//  MeshtasticTests
//
//  Meshtastic Perf only.
//

import Foundation
import Testing
@testable import Meshtastic

@Suite("PhonePerfLedger")
struct PhonePerfLedgerTests {
	/// The server refuses a page with more than 64 names, and the whole report with it.
	@Test func aPageKeepsItsMostCountedNames() throws {
		var ledger = PhonePerfLedger()
		ledger.beginScroll(page: "nodes")
		for index in 0..<70 {
			for _ in 0...index { ledger.body("View\(index)") }
			ledger.work("work\(index)", ms: Double(index))
		}
		ledger.frame(timestamp: 0, frameDuration: 1.0 / 120, reportTime: 0, conditions: .init())
		ledger.frame(timestamp: 1.0 / 120, frameDuration: 1.0 / 120, reportTime: 0, conditions: .init())

		let page = try #require(ledger.reportPages().first)
		#expect(page.bodies.count == PhonePerfLedger.pageNamesKept)
		#expect(page.bodies["View69"] == 70)
		#expect(page.bodies["View5"] == nil)
		#expect(page.work.count == PhonePerfLedger.pageNamesKept)
		#expect(page.work["work69"] != nil)
		#expect(page.work["work5"] == nil)
	}
}
