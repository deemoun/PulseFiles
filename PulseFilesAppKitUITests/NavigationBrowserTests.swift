// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import XCTest
@testable import PulseFiles

@MainActor
final class NavigationBrowserTests: XCTestCase {
    func testTreeLoadsOneLevelAndOpensKeyboardSelection() async throws {
        let window = NSWindow(contentRect: .init(x: 0, y: 0, width: 600, height: 400),
                              styleMask: [.titled], backing: .buffered, defer: false)
        let root = URL(fileURLWithPath: "/example")
        let child = root.appendingPathComponent("child")
        var requests: [URL] = []
        var opened: URL?
        let sheet = NavigationBrowser.showTree(root, in: window, children: { url in
            requests.append(url)
            return [child]
        }, open: { opened = $0 })
        defer { if sheet.sheetParent != nil { window.endSheet(sheet) } }
        let stack = try XCTUnwrap(sheet.contentView as? NSStackView)
        let scroll = try XCTUnwrap(stack.arrangedSubviews.compactMap { $0 as? NSScrollView }.first)
        let outline = try XCTUnwrap(scroll.documentView as? NSOutlineView)
        for _ in 0..<100 where outline.numberOfRows < 2 { try await Task.sleep(nanoseconds: 10_000_000) }
        XCTAssertEqual(outline.accessibilityIdentifier(), "navigationBrowserOutline")
        XCTAssertEqual(outline.numberOfRows, 2)
        XCTAssertEqual(requests, [root])
        outline.selectRowIndexes(IndexSet(integer: 1), byExtendingSelection: false)
        let enter = try XCTUnwrap(NSEvent.keyEvent(with: .keyDown, location: .zero, modifierFlags: [],
            timestamp: 0, windowNumber: sheet.windowNumber, context: nil, characters: "\r",
            charactersIgnoringModifiers: "\r", isARepeat: false, keyCode: 36))
        outline.keyDown(with: enter)
        XCTAssertEqual(opened, child)
    }
}
