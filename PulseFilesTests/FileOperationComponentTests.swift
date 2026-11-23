// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import PulseFiles
import PulseFilesServices
import PulseFilesUtilities

final class FileOperationComponentTests: XCTestCase {
    func testKeepBothPlannerSkipsReservedAndExistingNames() {
        let destination = URL(fileURLWithPath: "/tmp/report.txt")
        let reserved = Set([FilePathComparison.normalizedPath(URL(fileURLWithPath: "/tmp/report copy.txt"))])
        let result = FileTransferPlanner.keepBothDestination(for: destination, reservedDestinations: reserved) { $0.lastPathComponent == "report copy 2.txt" }
        XCTAssertEqual(result.lastPathComponent, "report copy 3.txt")
    }
}
