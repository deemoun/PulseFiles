// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import XCTest
@testable import PulseFiles
import PulseFilesCapabilities
import PulseFilesModels
import PulseFilesPresentationSupport
import PulseFilesServices
import PulseFilesUtilities

@MainActor
final class CompositionRootTests: XCTestCase {
    func testPaneCompositionReplacementUsesOneInjectedGrantCapability() {
        let policy = SandboxFileAccessPolicy(isEnabled: true, rootURL: URL(fileURLWithPath: "/sandbox"))
        let grants = CompositionRootGrantSpy()
        let base = MainWindowDependencies.production(accessPolicy: policy, folderAccessGrants: grants)
        let replaced = base.replacingPaneComposition(
            accessPolicy: policy,
            paneFileSystem: CompositionRootFileSystemSpy(),
            folderAccessGrants: grants,
            directorySizing: CompositionRootDirectorySizingSpy()
        )

        XCTAssertTrue(replaced.folderAccessGrants === grants)
        XCTAssertTrue(replaced.authorizedFolderSelection.grantServiceForCompositionTesting === grants)
    }

    func testStartupConfigurationAndWindowFactoryShareInjectedSettings() throws {
        let fixture = try IsolatedDefaultsFixture(prefix: "CompositionRootTests", testCase: self)
        let settings = SettingsService.testing(defaults: fixture.defaults)
        settings.appLanguage = .russian
        settings.fileColorScheme = .minimal

        var windowSettings: SettingsService?
        var windowController: MainWindowController?
        let delegate = AppDelegate(
            launchArguments: ["PulseFiles"],
            userDefaults: fixture.defaults,
            settings: settings
        ) { suppliedSettings in
            windowSettings = suppliedSettings
            let controller = AppDelegate.makeMainWindowController(
                settings: suppliedSettings,
                accessPolicy: SandboxFileAccessPolicy(isEnabled: false, rootURL: ExperimentalFlags.appSandboxRoot),
                sandboxRootEnsurer: {}
            )
            windowController = controller
            return controller
        }
        defer {
            windowController?.close()
            LocalizationConfiguration.configure(language: .english)
            FileTypeColorPalette.activeScheme = .default
        }

        delegate.applicationDidFinishLaunching(
            Notification(name: NSApplication.didFinishLaunchingNotification)
        )

        XCTAssertTrue(windowSettings === settings)
        XCTAssertEqual(LocalizationConfiguration.language, .russian)
        XCTAssertEqual(
            FileTypeColorPalette.activeScheme.color(for: .folder).usingColorSpace(.deviceRGB),
            settings.fileColorScheme.color(for: .folder).usingColorSpace(.deviceRGB)
        )
    }

    func testProductionWindowCompositionSharesItsSettingsGrantCapability() throws {
        let fixture = try IsolatedDefaultsFixture(prefix: "ProductionComposition", testCase: self)
        let controller = AppDelegate.makeProductionMainWindowController(
            userDefaults: fixture.defaults,
            sandboxRootEnsurer: {}
        )
        defer { controller.close() }

        let content = try XCTUnwrap(controller.contentViewController as? MainWindowViewController)
        XCTAssertTrue(
            controller.settingsForComposition.folderAccessGrantsForComposition
                === content.folderAccessGrantsForCompositionTesting
        )
        XCTAssertTrue(
            content.folderAccessGrantsForCompositionTesting
                === content.authorizedFolderSelectionForCompositionTesting.grantServiceForCompositionTesting
        )
    }
}

private final class CompositionRootGrantSpy: FolderAccessGrantProviding {
    func grantAccess(to directory: URL, requireWritable: Bool) throws -> FolderAccessGrant {
        FolderAccessGrant(url: directory, bookmarkData: Data())
    }
}

private final class CompositionRootFileSystemSpy: FileSystemServicing {
    func contentsOfDirectory(at url: URL, includingHidden: Bool, sort: FileSortDescriptor) async throws -> DirectoryContentsResult {
        DirectoryContentsResult(items: [], itemReadFailures: [])
    }
    func directorySnapshotMetadata(at url: URL) async throws -> DirectorySnapshotMetadata {
        DirectorySnapshotMetadata(resourceIdentifier: nil, changeDate: nil)
    }
}

private struct CompositionRootDirectorySizingSpy: DirectorySizing {
    func size(of root: URL) async throws -> DirectorySizeResult {
        DirectorySizeResult(bytes: 0, completeness: .complete)
    }
}
