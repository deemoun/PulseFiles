// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
import PulseFilesServices

final class PaneComparisonTests: XCTestCase {
    func testMetadataAndExactFilenameMatching() throws {
        let root = URL(fileURLWithPath: "/example"), date = Date()
        let left = ["a","A","é",".hidden","changed","unknown"].map { TestFileSystem.item(named: $0, in: root, modified: $0 == "unknown" ? nil : date) }
        let right = ["a","e\u{301}",".hidden","changed","unknown"].map { TestFileSystem.item(named: $0, in: root, size: $0 == "changed" ? 8 : 0, modified: date) }
        let rows = try PaneComparison.rows(left: left, right: right, includeHidden: false)
        XCTAssertEqual(rows.map(\.status), [.matching, .left, .left, .different, .unknown, .right])
        XCTAssertEqual(try PaneComparison.rows(left: left, right: right, includeHidden: true).count, 7)
    }

    func testVerifyMultipleBlocksAndRejectLinksAndDeniedPaths() throws {
        let root = FileManager.default.temporaryDirectory.appendingPathComponent(UUID().uuidString)
        try FileManager.default.createDirectory(at: root, withIntermediateDirectories: true)
        defer { try? FileManager.default.removeItem(at: root) }
        let a = root.appendingPathComponent("a"), b = root.appendingPathComponent("b")
        var bytes = Data(repeating: 1, count: 700_000)
        try bytes.write(to: a)
        try bytes.write(to: b)
        let policy = SandboxFileAccessPolicy(isEnabled: true, rootURL: root)
        XCTAssertTrue(try PaneComparison.identical(a, b, policy: policy))
        bytes[bytes.count - 1] = 2
        try bytes.write(to: b)
        XCTAssertFalse(try PaneComparison.identical(a, b, policy: policy))
        let link = root.appendingPathComponent("link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: a)
        XCTAssertThrowsError(try PaneComparison.identical(a, link, policy: policy))
        XCTAssertThrowsError(try PaneComparison.identical(a, b, policy: .init(isEnabled: true, rootURL: root.appendingPathComponent("other"))))
    }

    func testCancelledComparisonStopsBeforeReportingAResult() async {
        let work = Task {
            withUnsafeCurrentTask { $0?.cancel() }
            let item = TestFileSystem.item(named: "a", in: URL(fileURLWithPath: "/example"))
            return try PaneComparison.rows(left: [item], right: [item], includeHidden: true)
        }
        do {
            _ = try await work.value
            XCTFail("Expected cancellation")
        } catch { XCTAssertTrue(error is CancellationError) }
    }

    func testLargeSnapshotComparison() throws {
        let root = URL(fileURLWithPath: "/example"), date = Date()
        let items = (0..<20000).map { TestFileSystem.item(named: "report-\($0).txt", in: root, modified: date) }
        let start = ProcessInfo.processInfo.systemUptime
        let rows = try PaneComparison.rows(left: items, right: items, includeHidden: true)
        print("Compared 20,000 filename pairs in \(ProcessInfo.processInfo.systemUptime - start) seconds")
        XCTAssertEqual(rows.count, items.count)
        XCTAssertTrue(rows.allSatisfy { $0.status == .matching })
    }
}
