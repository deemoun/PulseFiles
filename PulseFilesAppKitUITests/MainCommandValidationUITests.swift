// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import XCTest
@testable import PulseFiles
import PulseFilesPresentationSupport
import PulseFilesServices
import PulseFilesWorkflows

@MainActor
final class MainCommandValidationUITests: XCTestCase {
    func testEveryMenuCommandValidationMatchesItsRouterRoute() throws {
        let dependencies = MainWindowDependencies.production(accessPolicy: .current, folderAccessGrants: FolderAccessGrantService.shared)
        let controller = MainWindowViewController(settings: SettingsService.testing(defaults: .standard), dependencies: dependencies, workflowDependencies: .production(from: dependencies, accessPolicy: dependencies.accessPolicy))
        controller.loadViewIfNeeded()
        let menu = AppDelegate(launchArguments: ["PulseFiles"]).buildMainMenu()

        for command in MainCommand.allCases {
            guard let item = menu.flattenedItems.first(where: {
                $0.identifier?.rawValue == AccessibilityIdentifiers.Command.menuItem(command)
            }) else {
                continue // Some commands intentionally have no menu entry.
            }
            let expectedEnabled: Bool
            if case .disabled = controller.commandRouteForValidation(command) {
                expectedEnabled = false
            } else {
                expectedEnabled = true
            }
            XCTAssertEqual(controller.validateMenuItem(item), expectedEnabled, "Menu validation diverged for \(command)")
        }
    }

    func testComparePanesMenuAndResultsTableAreKeyboardAccessible() throws {
        let menu = AppDelegate(launchArguments: ["PulseFiles"]).buildMainMenu()
        let item = try XCTUnwrap(menu.flattenedItems.first {
            $0.identifier?.rawValue == AccessibilityIdentifiers.Command.menuItem(.comparePanes)
        })
        XCTAssertEqual(item.keyEquivalent, "c")
        XCTAssertEqual(item.keyEquivalentModifierMask, [.option, .command, .shift])
        let controller = ComparisonSheet()
        controller.loadViewIfNeeded()
        let stack = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? NSStackView }.first)
        let scroll = try XCTUnwrap(stack.arrangedSubviews.compactMap { $0 as? NSScrollView }.first)
        let table = try XCTUnwrap(scroll.documentView as? NSTableView)
        XCTAssertEqual(table.accessibilityIdentifier(), "paneComparisonResults")
        XCTAssertEqual(table.tableColumns.count, 2)
    }

    func testInitialLastTabAndMissingFocusAreDisabledByAppKitValidation() throws {
        let dependencies = MainWindowDependencies.production(accessPolicy: .current, folderAccessGrants: FolderAccessGrantService.shared)
        let controller = MainWindowViewController(settings: SettingsService.testing(defaults: .standard), dependencies: dependencies, workflowDependencies: .production(from: dependencies, accessPolicy: dependencies.accessPolicy))
        controller.loadViewIfNeeded()
        let menu = AppDelegate(launchArguments: ["PulseFiles"]).buildMainMenu()

        for command in [MainCommand.closeTab, .viewer, .rename, .openWith] {
            let item = try XCTUnwrap(menu.flattenedItems.first {
                $0.identifier?.rawValue == AccessibilityIdentifiers.Command.menuItem(command)
            })
            XCTAssertFalse(controller.validateMenuItem(item), "\(command) must be disabled without the required tab or focus")
        }
    }
}

private extension NSMenu {
    var flattenedItems: [NSMenuItem] {
        items.flatMap { [$0] + ($0.submenu?.flattenedItems ?? []) }
    }
}
