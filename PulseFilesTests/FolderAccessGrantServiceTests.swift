// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import XCTest
@testable import PulseFiles
@testable import PulseFilesCapabilities
@testable import PulseFilesPresentationSupport
@testable import PulseFilesServices
@testable import PulseFilesSettings

struct FakeFolderAccessBookmarkResolver: FolderAccessBookmarkResolving {
    var stalePaths: Set<String> = []

    func makeBookmarkData(for url: URL) throws -> Data {
        Data(url.standardizedFileURL.path.utf8)
    }

    func resolveBookmarkData(_ data: Data) throws -> (url: URL, isStale: Bool) {
        guard let path = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        let url = URL(fileURLWithPath: path, isDirectory: true)
        return (url, stalePaths.contains(path))
    }
}

final class FolderAccessGrantServiceTests: XCTestCase {
    private var fixture: IsolatedDefaultsFixture!
    private var temporaryDirectory: TemporaryDirectoryFixture!

    override func setUpWithError() throws {
        try super.setUpWithError()
        fixture = try IsolatedDefaultsFixture(prefix: "FolderAccessGrantServiceTests", testCase: self)
        temporaryDirectory = try TemporaryDirectoryFixture(named: "FolderAccessGrantServiceTests", testCase: self)
    }

    override func tearDownWithError() throws {
        try temporaryDirectory.cleanup()
        fixture.cleanup()
        temporaryDirectory = nil
        fixture = nil
        try super.tearDownWithError()
    }

    func testVolumeRootGrantCoversNestedFolders() throws {
        let service = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(),
                                               startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in })
        let root = URL(fileURLWithPath: "/", isDirectory: true)
        let folder = try temporaryDirectory.folder("Nested")
        try service.grantAccess(to: root)
        XCTAssertEqual(try service.grantAccess(to: folder).url.path, "/")
        XCTAssertEqual(service.grants.count, 1)
    }

    func testGrantPersistsBookmarkDataAndResolvesOnReload() throws {
        let grantedFolder = try temporaryDirectory.folder("Granted")
        let service = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(), startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in })

        let grant = try service.grantAccess(to: grantedFolder)

        XCTAssertEqual(grant.url.path, grantedFolder.path)
        XCTAssertEqual(service.grants.count, 1)
        let reloaded = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(), startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in })
        XCTAssertTrue(reloaded.hasGrant(containing: grantedFolder.appendingPathComponent("Nested/File.txt")))
        XCTAssertTrue(reloaded.staleGrantURLs.isEmpty)
    }

    func testStaleBookmarksAreDetectedForReauthorization() throws {
        let grantedFolder = try temporaryDirectory.folder("Stale")
        let resolver = AlwaysStaleFolderAccessBookmarkResolver()
        let service = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(), startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in })
        try service.grantAccess(to: grantedFolder)

        let reloaded = FolderAccessGrantService(defaults: fixture.defaults, resolver: resolver)

        XCTAssertEqual(reloaded.staleGrantURLs.map(\.path), [grantedFolder.path])
        XCTAssertFalse(reloaded.hasGrant(containing: grantedFolder))
    }

    func testStaleBookmarksAreRewrittenWhenResolutionCanCreateFreshBookmark() throws {
        let grantedFolder = try temporaryDirectory.folder("RefreshableStale")
        let resolver = RenewalResolver(original: grantedFolder, replacement: grantedFolder, stillStale: false)
        let service = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(), startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in })
        try service.grantAccess(to: grantedFolder)

        let reloaded = FolderAccessGrantService(defaults: fixture.defaults, resolver: resolver)

        XCTAssertTrue(reloaded.staleGrantURLs.isEmpty)
        XCTAssertTrue(reloaded.hasGrant(containing: grantedFolder))
    }

    func testInvalidRenewalKeepsOriginalBookmark() throws {
        let folder = try temporaryDirectory.folder("Original")
        let other = try temporaryDirectory.folder("Other")
        let original = FolderAccessGrant(url: folder, bookmarkData: Data(folder.path.utf8))
        for (replacement, stale) in [(folder, true), (other, false)] {
            let resolver = RenewalResolver(original: folder, replacement: replacement, stillStale: stale)
            let service = FolderAccessGrantService(defaults: fixture.defaults, resolver: resolver)
            service.grants = [original]
            XCTAssertEqual(service.grants, [original])
            XCTAssertEqual(service.staleGrantURLs.map(\.path), [folder.path])
            XCTAssertFalse(service.hasGrant(containing: folder))
            XCTAssertFalse(service.hasGrant(containing: other))
        }
    }

    func testGrantAccessReusesExistingAncestorGrantForDescendant() throws {
        let parent = try temporaryDirectory.folder("Parent")
        let child = try temporaryDirectory.folder("Parent/Child")
        let service = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(), startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in })
        let parentGrant = try service.grantAccess(to: parent)

        let childGrant = try service.grantAccess(to: child)

        XCTAssertEqual(childGrant.url.path, parentGrant.url.path)
        XCTAssertEqual(service.grants.map { $0.url.path }, [parent.path])
        XCTAssertTrue(service.hasGrant(containing: child.appendingPathComponent("Nested.txt")))
    }

    func testGrantStatusUsesAncestorGrantAndStopsScopedAccess() throws {
        let parent = try temporaryDirectory.folder("StatusParent")
        let child = try temporaryDirectory.folder("StatusParent/Child")
        var started: [URL] = []
        var stopped: [URL] = []
        let service = FolderAccessGrantService(
            defaults: fixture.defaults,
            resolver: FakeFolderAccessBookmarkResolver(),
            startSecurityScopedAccess: { started.append($0); return true },
            stopSecurityScopedAccess: { stopped.append($0) }
        )
        try service.grantAccess(to: parent)

        started.removeAll(); stopped.removeAll()
        XCTAssertEqual(service.grantStatus(containing: child, canRead: { _ in true }), .available)
        XCTAssertEqual(started.map(\.path), [parent.path])
        XCTAssertEqual(stopped.map(\.path), [parent.path])
    }

    func testWithSecurityScopedAccessStopsAfterThrownBody() throws {
        let folder = try temporaryDirectory.folder("ThrowingScope")
        var events: [String] = []
        let service = FolderAccessGrantService(
            defaults: fixture.defaults,
            resolver: FakeFolderAccessBookmarkResolver(),
            startSecurityScopedAccess: { _ in events.append("start"); return true },
            stopSecurityScopedAccess: { _ in events.append("stop") }
        )
        try service.grantAccess(to: folder)

        events.removeAll()
        XCTAssertThrowsError(try service.withSecurityScopedAccess(to: [folder]) {
            XCTAssertEqual(events, ["start"])
            throw CocoaError(.fileReadNoPermission)
        })
        XCTAssertEqual(events, ["start", "stop"])
    }

    func testGrantStatusReportsStaleWhenMatchingBookmarkCannotResolve() throws {
        let folder = try temporaryDirectory.folder("Unresolvable")
        let service = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(), startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in })
        service.grants = [FolderAccessGrant(url: folder, bookmarkData: Data(folder.path.utf8))]
        let reloaded = FolderAccessGrantService(defaults: fixture.defaults, resolver: FailingFolderAccessBookmarkResolver())

        XCTAssertEqual(reloaded.grantStatus(containing: folder, canRead: { _ in true }), .staleOrUnavailable)
    }

    func testGrantStatusReportsResolvedGrantThatCannotProvideRequiredAccess() throws {
        let folder = try temporaryDirectory.folder("Inaccessible")
        var stops = 0
        let service = FolderAccessGrantService(
            defaults: fixture.defaults,
            resolver: FakeFolderAccessBookmarkResolver(),
            startSecurityScopedAccess: { _ in true },
            stopSecurityScopedAccess: { _ in stops += 1 }
        )
        try service.grantAccess(to: folder)

        XCTAssertEqual(service.grantStatus(containing: folder, requireWritable: true, canRead: { _ in true }, canWrite: { _ in false }), .inaccessible)
        XCTAssertEqual(stops, 2)
    }

    func testResolvedBookmarkWhoseSecurityScopeCannotStartIsInaccessible() throws {
        let folder = try temporaryDirectory.folder("DeniedBookmark")
        let writer = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(), startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in })
        try writer.grantAccess(to: folder)
        let reloaded = FolderAccessGrantService(
            defaults: fixture.defaults,
            resolver: FakeFolderAccessBookmarkResolver(),
            startSecurityScopedAccess: { _ in false }
        )

        XCTAssertEqual(reloaded.grantStatus(containing: folder, canRead: { _ in true }), .inaccessible)
        XCTAssertTrue(reloaded.hasGrant(containing: folder), "The persisted grant remains available for reauthorization")
    }

    func testRepairChildOfUnusableAncestorPersistsWithoutWideningAccess() throws {
        let parent = try temporaryDirectory.folder("Repair")
        let child = try temporaryDirectory.folder("Repair/Child")
        let sibling = try temporaryDirectory.folder("Repair/Sibling")
        var denied = Set<String>()
        let service = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(),
            startSecurityScopedAccess: { !denied.contains($0.path) }, stopSecurityScopedAccess: { _ in })
        try service.grantAccess(to: parent)
        denied.insert(parent.path)
        XCTAssertEqual(try service.grantAccess(to: child).url.path, child.path)
        let reloaded = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(),
            startSecurityScopedAccess: { !denied.contains($0.path) }, stopSecurityScopedAccess: { _ in })
        XCTAssertEqual(Set(reloaded.grants.map { $0.url.path }), [child.path, parent.path])
        XCTAssertEqual(reloaded.grantStatus(containing: child, canRead: { _ in true }), .available)
        XCTAssertEqual(reloaded.grantStatus(containing: sibling, canRead: { _ in true }), .inaccessible)
        let before = reloaded.grants
        denied.insert(sibling.path)
        XCTAssertThrowsError(try reloaded.grantAccess(to: sibling))
        XCTAssertEqual(reloaded.grants, before)
    }

    func testUnresolvableParentBookmarkSurvivesNarrowChildRepair() throws {
        let parent = try temporaryDirectory.folder("StaleParent")
        let child = try temporaryDirectory.folder("StaleParent/Child")
        let unrelated = try temporaryDirectory.folder("Unrelated")
        let service = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(),
            startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in })
        let broken = FolderAccessGrant(url: parent, bookmarkData: Data([0xff]))
        service.grants = [broken]
        let other = try service.grantAccess(to: unrelated)
        let repaired = try service.grantAccess(to: child)
        service.refreshResolvedGrants()
        XCTAssertEqual(repaired.url, child)
        XCTAssertTrue(service.grants.contains(broken))
        XCTAssertTrue(service.grants.contains(other))
        XCTAssertEqual(service.grantStatus(containing: child, canRead: { _ in true }), .available)
        XCTAssertEqual(service.grantStatus(containing: parent, canRead: { _ in true }), .staleOrUnavailable)
    }

    func testReadOnlyGrantCannotSatisfyWriteRequest() throws {
        let folder = try temporaryDirectory.folder("ReadOnly")
        try FileManager.default.setAttributes([.posixPermissions: 0o500], ofItemAtPath: folder.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: folder.path) }
        try XCTSkipIf(FileManager.default.isWritableFile(atPath: folder.path), "Runner can bypass write permissions")
        let service = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(),
            startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in })
        _ = try service.grantAccess(to: folder)
        let before = service.grants
        XCTAssertThrowsError(try service.grantAccess(to: folder, requireWritable: true))
        XCTAssertEqual(service.grants, before)
    }

    func testIndependentChildWriteScopeSurvivesParentGrantAndReload() throws {
        let parent = try temporaryDirectory.folder("CompactParent")
        let child = try temporaryDirectory.folder("CompactParent/Child")
        let service = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(), startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in })
        try service.grantAccess(to: child)

        try service.grantAccess(to: parent)

        XCTAssertEqual(service.grants.map { $0.url.path }, [child.path, parent.path])
        var active: URL?
        let reloaded = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(),
            startSecurityScopedAccess: { active = $0; return true }, stopSecurityScopedAccess: { _ in active = nil })
        XCTAssertEqual(reloaded.grantStatus(containing: child, requireWritable: true,
            canRead: { _ in true }, canWrite: { _ in active?.path == child.path }), .available)
        XCTAssertNil(active)
    }

    func testRemoveGrantDeletesPersistedAndResolvedCapability() throws {
        let grantedFolder = try temporaryDirectory.folder("Revocable")
        let service = FolderAccessGrantService(defaults: fixture.defaults, resolver: FakeFolderAccessBookmarkResolver(), startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in })
        try service.grantAccess(to: grantedFolder)

        XCTAssertTrue(service.removeGrant(for: grantedFolder))
        XCTAssertTrue(service.grants.isEmpty)
        XCTAssertFalse(service.hasGrant(containing: grantedFolder.appendingPathComponent("Nested")))
        XCTAssertFalse(service.removeGrant(for: grantedFolder))
    }

    func testRefreshResolvedGrantsUpdatesStaleGrantState() throws {
        let grantedFolder = try temporaryDirectory.folder("RefreshStale")
        let staleResolver = AlwaysStaleFolderAccessBookmarkResolver()
        let service = FolderAccessGrantService(defaults: fixture.defaults, resolver: staleResolver)
        fixture.defaults.set(try JSONEncoder().encode([FolderAccessGrant(url: grantedFolder, bookmarkData: Data(grantedFolder.path.utf8))]), forKey: FolderAccessGrantService.defaultsKey)

        XCTAssertTrue(service.staleGrantURLs.isEmpty)
        service.refreshResolvedGrants()

        XCTAssertEqual(service.staleGrantURLs.map(\.path), [grantedFolder.path])
    }

    func testSettingsServiceExposesStoredFolderAccessGrants() throws {
        let grantedFolder = try temporaryDirectory.folder("SettingsGrant")
        let data = Data(grantedFolder.path.utf8)
        let settings = SettingsService.testing(defaults: fixture.defaults)

        settings.folderAccessGrants = [FolderAccessGrant(url: grantedFolder, bookmarkData: data)]

        XCTAssertEqual(SettingsService.testing(defaults: fixture.defaults).folderAccessGrants, [FolderAccessGrant(url: grantedFolder, bookmarkData: data)])
    }
}

private struct RenewalResolver: FolderAccessBookmarkResolving {
    let original: URL
    let replacement: URL
    let stillStale: Bool

    func makeBookmarkData(for url: URL) throws -> Data { Data("replacement".utf8) }

    func resolveBookmarkData(_ data: Data) throws -> (url: URL, isStale: Bool) {
        data == Data("replacement".utf8) ? (replacement, stillStale) : (original, true)
    }
}

private struct AlwaysStaleFolderAccessBookmarkResolver: FolderAccessBookmarkResolving {
    func makeBookmarkData(for url: URL) throws -> Data {
        throw CocoaError(.fileWriteNoPermission)
    }

    func resolveBookmarkData(_ data: Data) throws -> (url: URL, isStale: Bool) {
        guard let path = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (URL(fileURLWithPath: path, isDirectory: true), true)
    }
}

private struct FailingFolderAccessBookmarkResolver: FolderAccessBookmarkResolving {
    func makeBookmarkData(for url: URL) throws -> Data { Data() }
    func resolveBookmarkData(_ data: Data) throws -> (url: URL, isStale: Bool) {
        throw CocoaError(.fileReadCorruptFile)
    }
}

#if canImport(AppKit)
final class SettingsPermissionsCategoryTests: XCTestCase {
    func testPermissionsCategoryIsAvailableWithLockShieldSymbol() {
        XCTAssertTrue(SettingsViewController.Category.allCases.contains(.access))
        XCTAssertEqual(SettingsViewController.Category.access.symbolName, "lock.shield")
        XCTAssertEqual(SettingsViewController.Category.access.title, "Access".localized)
        XCTAssertEqual("Files & Folders Access".localized, "Files & Folders Access")
        XCTAssertEqual("Request Access".localized, "Request Access")
    }
}
#endif
