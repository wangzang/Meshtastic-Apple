//
//  VersionedMemoTests.swift
//  MeshtasticTests
//

import Foundation
import Testing
@testable import Meshtastic

@Suite("VersionedMemo")
struct VersionedMemoTests {
	private let start = Date(timeIntervalSinceReferenceDate: 1_000_000)

	@Test func reusesWhileTheVersionIsTheSame() {
		var memo = VersionedMemo<Int, Int, String>(maxAge: 30)
		var made = 0
		let first = memo.value(for: 1, version: 7, now: start) { made += 1; return "a" }
		let again = memo.value(for: 1, version: 7, now: start.addingTimeInterval(29)) { made += 1; return "b" }
		#expect(first == "a")
		#expect(again == "a")
		#expect(made == 1)
	}

	@Test func looksAgainWhenTheVersionChanges() {
		var memo = VersionedMemo<Int, Int, String>(maxAge: 30)
		_ = memo.value(for: 1, version: 7, now: start) { "a" }
		let changed = memo.value(for: 1, version: 8, now: start.addingTimeInterval(1)) { "b" }
		#expect(changed == "b")
	}

	@Test func looksAgainOnceTooOld() {
		var memo = VersionedMemo<Int, Int, String>(maxAge: 30)
		_ = memo.value(for: 1, version: 7, now: start) { "a" }
		let old = memo.value(for: 1, version: 7, now: start.addingTimeInterval(30)) { "b" }
		#expect(old == "b")
	}

	/// A clock set back must not keep an answer alive past its age.
	@Test func looksAgainWhenTheClockGoesBack() {
		var memo = VersionedMemo<Int, Int, String>(maxAge: 30)
		_ = memo.value(for: 1, version: 7, now: start) { "a" }
		let earlier = memo.value(for: 1, version: 7, now: start.addingTimeInterval(-1)) { "b" }
		#expect(earlier == "b")
	}

	@Test func keysAreSeparate() {
		var memo = VersionedMemo<Int, Int, String>(maxAge: 30)
		_ = memo.value(for: 1, version: 7, now: start) { "a" }
		let other = memo.value(for: 2, version: 7, now: start) { "b" }
		#expect(other == "b")
		#expect(memo.value(for: 1, version: 7, now: start) { "c" } == "a")
	}

	@Test func nilIsAVersion() {
		var memo = VersionedMemo<Int, Date?, String>(maxAge: 30)
		_ = memo.value(for: 1, version: nil, now: start) { "never heard" }
		#expect(memo.value(for: 1, version: nil, now: start) { "x" } == "never heard")
		#expect(memo.value(for: 1, version: start, now: start) { "heard" } == "heard")
	}

	@Test func dropsExpiredEntriesWhenFull() {
		var memo = VersionedMemo<Int, Int, String>(maxAge: 30, pruneAbove: 3)
		for key in 1...3 {
			_ = memo.value(for: key, version: 0, now: start) { "old" }
		}
		_ = memo.value(for: 4, version: 0, now: start.addingTimeInterval(31)) { "new" }
		#expect(memo.count == 1)
	}

	@Test func neverGrowsPastTheLimit() {
		var memo = VersionedMemo<Int, Int, String>(maxAge: 30, pruneAbove: 3)
		for key in 1...10 {
			_ = memo.value(for: key, version: 0, now: start) { "fresh" }
			#expect(memo.count <= 3)
		}
	}

	@Test func removeAllForgetsEverything() {
		var memo = VersionedMemo<Int, Int, String>(maxAge: 30)
		_ = memo.value(for: 1, version: 7, now: start) { "a" }
		memo.removeAll()
		#expect(memo.count == 0)
		#expect(memo.value(for: 1, version: 7, now: start) { "b" } == "b")
	}
}
