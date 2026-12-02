// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later
import AppKit
import XCTest
@testable import PulseFiles
@testable import PulseFilesPane
import PulseFilesCapabilities
import PulseFilesModels
import PulseFilesServices
import PulseFilesPresentationSupport

@MainActor
final class PaneScrollingTests: XCTestCase {
    func testScrollingLoadedListing() async throws {
        _ = NSApplication.shared
        let fixture = try SandboxFixture(testCase: self)
        let directory = fixture.allowedDirectory
        let count = ProcessInfo.processInfo.environment["PULSEFILES_SCROLL_BENCHMARK"] == "1" ? 10_000 : 200
        let items = (0..<count).map { TestFileSystem.item(named: String(format: "%05d.txt", $0), in: directory) }
        let fs = TestFileSystem(itemsByDirectory: [directory: items])
        let policy = MutableParentPolicy(base: fixture.policy)
        let model = FilePaneViewModel(initialDirectory: directory, fileSystem: fs, accessPolicy: policy)
        let loader = DeferredThumbnailLoader()
        let pane = FilePaneViewController(paneID: .left, viewModel: model, thumbnailLoader: loader,
            fileSystemProbe: FileSystemProbeService(), authorizedFolderSelection: AuthorizedFolderSelectionCoordinator(accessPolicy: fixture.policy, grantService: FolderAccessGrantService.shared),
            liquidGlassStyle: LiquidGlassStyle(liquidGlassEnabled: false))
        let window = NSWindow(contentRect: NSRect(x: 0, y: 0, width: 800, height: 400), styleMask: [.titled], backing: .buffered, defer: false)
        window.contentViewController = pane
        window.setContentSize(NSSize(width: 800, height: 400))
        window.orderFront(nil)
        defer { window.orderOut(nil) }
        let start = ProcessInfo.processInfo.systemUptime
        await withCheckedContinuation { continuation in pane.loadDirectory { continuation.resume() } }
        pane.view.layoutSubtreeIfNeeded()
        XCTAssertEqual(model.visibleItems.count, count)
        let openTime = ProcessInfo.processInfo.systemUptime - start
        let metrics = model.renderingMetrics
        let checks = metrics?.parentChecks
        let enumerations = metrics?.enumerations
        var warmAllocations = 0
        let scrollStart = ProcessInfo.processInfo.systemUptime
        for page in 1...16 {
            pane.tableView.scrollRowToVisible(page * 10)
            pane.tableView.layoutSubtreeIfNeeded()
            for row in (page * 10 - 9)...(page * 10) {
                for column in 0..<3 {
                    XCTAssertNotNil(pane.tableView.view(atColumn: column, row: row, makeIfNecessary: true))
                }
            }
            window.displayIfNeeded()
            try await Task.sleep(nanoseconds: 10_000_000)

            if page == 8 { warmAllocations = metrics?.allocations ?? 0 }
        }
        print("Pane fixture \(count) entries: open \(openTime)s, 16 scroll steps \(ProcessInfo.processInfo.systemUptime - scrollStart)s")
        XCTAssertEqual(fs.requests.count, 1)
        if let metrics {
            print("Pane counters: parent checks \(metrics.parentChecks), scans \(metrics.enumerations), allocated \(metrics.allocations), reused \(metrics.reuses), warm \(warmAllocations)")
            XCTAssertGreaterThan(metrics.reuses, 0)
            XCTAssertLessThanOrEqual(metrics.allocations, warmAllocations + pane.tableView.numberOfColumns * 2)
            XCTAssertEqual(metrics.parentChecks, checks)
            XCTAssertEqual(metrics.enumerations, enumerations)
        }
        let original = items[0]
        let replacement = items[1]
        let image = GalleryImageView(frame: .zero)
        image.representedURL = original.url
        let placeholder = NSImage(size: NSSize(width: 10, height: 10))
        image.image = placeholder
        pane.loadThumbnail(for: original, into: image)
        await fulfillment(of: [loader.started], timeout: 2)
        image.representedURL = replacement.url
        loader.finish()
        await Task.yield()
        XCTAssertTrue(image.image === placeholder)

        let row = try XCTUnwrap(pane.row(for: original))
        pane.tableView.selectRowIndexes(IndexSet(integer: row), byExtendingSelection: false)
        pane.setFocusedURL(original.url)
        var changed = items
        changed[1] = TestFileSystem.item(named: replacement.filename, in: directory, size: 42)
        fs.setItems(changed, for: directory)
        model.reloadAfterExternalDirectoryChange()
        while model.isLoading { await Task.yield() }
        XCTAssertEqual(pane.item(for: replacement.url)?.size, 42)
        XCTAssertEqual(pane.focusedItem?.url, original.url)
        XCTAssertEqual(pane.selectedItems.map(\.url), [original.url])
        XCTAssertTrue(pane.canShowParentRow)
        pane.setSearchQuery("txt")
        XCTAssertFalse(pane.canShowParentRow)
        pane.setSearchQuery("")
        XCTAssertTrue(pane.canShowParentRow)
        policy.denyParent = true
        pane.goParent()
        XCTAssertEqual(model.currentDirectory, directory)
        XCTAssertFalse(model.isLoading)
        NotificationCenter.default.post(name: FolderAccessGrantService.didResolveGrants, object: nil)
        XCTAssertFalse(pane.canShowParentRow)
        policy.denyParent = false
        NotificationCenter.default.post(name: FolderAccessGrantService.didResolveGrants, object: nil)
        XCTAssertTrue(pane.canShowParentRow)
        model.navigate(to: fixture.root)
        while model.isLoading { await Task.yield() }
        XCTAssertFalse(pane.canShowParentRow)
        pane.goParent()
        XCTAssertEqual(model.currentDirectory, fixture.root)
    }
}

private final class MutableParentPolicy: BrowseAccessPolicy {
    let base: SandboxFileAccessPolicy
    var denyParent = false
    init(base: SandboxFileAccessPolicy) { self.base = base }
    var isEnabled: Bool { base.isEnabled }
    var rootURL: URL { base.rootURL }
    func canAccess(_ url: URL, logDecision: Bool) -> Bool {
        !(denyParent && url.standardizedFileURL.path == rootURL.standardizedFileURL.path)
            && base.canAccess(url, logDecision: logDecision)
    }
    func validateAccess(to url: URL) throws {
        guard canAccess(url, logDecision: false) else { throw CocoaError(.fileReadNoPermission) }
    }
    func validatedDirectory(_ url: URL, fallback: URL?) -> URL { base.validatedDirectory(url, fallback: fallback) }
    func withValidatedAccess<T>(to url: URL, _ body: () async throws -> T) async throws -> T {
        try validateAccess(to: url)
        return try await base.withValidatedAccess(to: url, body)
    }
}

private final class DeferredThumbnailLoader: ThumbnailLoading {
    let started = XCTestExpectation(description: "thumbnail requested")
    private var continuation: CheckedContinuation<NSImage?, Never>?
    @MainActor func thumbnail(for url: URL, size: CGSize, scale: CGFloat) async -> NSImage? {
        await withCheckedContinuation { pending in
            continuation = pending
            started.fulfill()
        }
    }
    @MainActor func finish() {
        continuation?.resume(returning: NSImage(size: NSSize(width: 8, height: 8)))
        continuation = nil
    }
}
