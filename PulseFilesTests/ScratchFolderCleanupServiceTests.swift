// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import Foundation
import XCTest
@testable import PulseFiles
import PulseFilesModels
import PulseFilesCapabilities
@testable import PulseFilesServices

final class ScratchFolderCleanupServiceTests: XCTestCase {
    func testEmptyFolderInventoryAndCleanupPreserveRoot() async throws {
        let fixture = try TemporaryDirectoryFixture(named: "ScratchCleanupEmpty", testCase: self)
        let scratch = try fixture.folder("scratch")
        let operations = ScratchOperationSpy()
        let service = makeService(root: fixture.root, operations: operations)
        let inventory = try service.inventory(for: service.captureSelection(for: scratch))

        XCTAssertEqual(inventory.itemCount, 0)
        XCTAssertEqual(inventory.allocatedByteCount, 0)
        let result = try await service.cleanup(inventory, action: .moveToTrash)
        XCTAssertTrue(result.succeededCompletely)
        XCTAssertTrue(FileManager.default.fileExists(atPath: scratch.path))
        XCTAssertEqual(operations.trashCalls.count, 0)
    }

    func testNestedInventoryCountsAllContentsButDeletesOnlyTopLevelItems() async throws {
        let fixture = try TemporaryDirectoryFixture(named: "ScratchCleanupNested", testCase: self)
        let scratch = try fixture.folder("scratch")
        _ = try fixture.file("scratch/folder/nested.txt", contents: "data")
        _ = try fixture.file("scratch/top.txt", contents: "more data")
        let operations = ScratchOperationSpy()
        let service = makeService(root: fixture.root, operations: operations)
        let inventory = try service.inventory(for: service.captureSelection(for: scratch))

        XCTAssertEqual(inventory.itemCount, 3)
        XCTAssertEqual(Set(inventory.deletionURLs.map(\.lastPathComponent)), ["folder", "top.txt"])
        _ = try await service.cleanup(inventory, action: .permanentlyDelete)
        XCTAssertEqual(operations.deleteCalls.single?.count, 2)
        XCTAssertFalse(operations.deleteCalls.single?.contains(scratch) ?? true)
    }

    func testConfiguredSymlinkIsRejected() throws {
        let fixture = try TemporaryDirectoryFixture(named: "ScratchCleanupSymlink", testCase: self)
        let target = try fixture.folder("target")
        let link = fixture.path("scratch-link")
        try FileManager.default.createSymbolicLink(at: link, withDestinationURL: target)
        let service = makeService(root: fixture.root)
        XCTAssertThrowsError(try service.captureSelection(for: link)) { error in
            XCTAssertEqual(error as? ScratchFolderCleanupError, .symbolicLink(link.standardizedFileURL))
        }
    }

    func testInaccessibleFolderIsRejected() throws {
        let fixture = try TemporaryDirectoryFixture(named: "ScratchCleanupInaccessible", testCase: self)
        let scratch = try fixture.folder("scratch")
        let policy = SandboxFileAccessPolicy(
            isEnabled: false,
            rootURL: fixture.root,
            accessProbe: .init(fileExists: { _ in true }, isReadableFile: { _ in false }, isWritableFile: { _ in false })
        )
        let service = ScratchFolderCleanupService(accessPolicy: policy, fileOperations: ScratchOperationSpy(), identity: { $0.path })
        XCTAssertThrowsError(try service.captureSelection(for: scratch))
    }

    func testUnsafeRootsAndActivePaneRootAreRejected() throws {
        let fixture = try TemporaryDirectoryFixture(named: "ScratchCleanupUnsafe", testCase: self)
        let scratch = try fixture.folder("scratch")
        let service = makeService(root: fixture.root, activeRoots: [scratch])
        XCTAssertThrowsError(try service.captureSelection(for: scratch)) { error in
            XCTAssertEqual(error as? ScratchFolderCleanupError, .unsafeLocation(scratch.standardizedFileURL))
        }
        XCTAssertThrowsError(try service.captureSelection(for: URL(fileURLWithPath: "/", isDirectory: true)))
        XCTAssertThrowsError(try service.captureSelection(for: FileManager.default.homeDirectoryForCurrentUser))
    }

    func testCancellationDoesNotInvokeFileOperations() async throws {
        let fixture = try TemporaryDirectoryFixture(named: "ScratchCleanupCancel", testCase: self)
        let scratch = try fixture.folder("scratch")
        _ = try fixture.file("scratch/keep.txt")
        let operations = ScratchOperationSpy()
        let service = makeService(root: fixture.root, operations: operations)
        let inventory = try service.inventory(for: service.captureSelection(for: scratch))
        let result = try await service.cleanup(inventory, action: nil)
        XCTAssertTrue(result.wasCancelled)
        XCTAssertTrue(operations.trashCalls.isEmpty)
        XCTAssertTrue(operations.deleteCalls.isEmpty)
    }

    func testPartialFailureIsReturnedUnchanged() async throws {
        let fixture = try TemporaryDirectoryFixture(named: "ScratchCleanupPartial", testCase: self)
        let scratch = try fixture.folder("scratch")
        let first = try fixture.file("scratch/first.txt")
        let second = try fixture.file("scratch/second.txt")
        let failure = CocoaError(.fileWriteNoPermission)
        let operations = ScratchOperationSpy(result: .init(completedItems: [first], skippedItems: [], failedItems: [.init(url: second, error: failure)], wasCancelled: false))
        let service = makeService(root: fixture.root, operations: operations)
        let result = try await service.cleanup(try service.inventory(for: service.captureSelection(for: scratch)), action: .moveToTrash)
        XCTAssertEqual(result.completedItems, [first])
        XCTAssertEqual(result.failedItems.map(\.url), [second])
    }

    func testReplacementAfterInventoryAbortsBeforeMutation() throws {
        let fixture = try TemporaryDirectoryFixture(named: "ScratchCleanupReplacement", testCase: self)
        let scratch = try fixture.folder("scratch")
        let service = makeService(root: fixture.root)
        let selection = try service.captureSelection(for: scratch)
        try FileManager.default.removeItem(at: scratch)
        try FileManager.default.createDirectory(at: scratch, withIntermediateDirectories: false)
        XCTAssertThrowsError(try service.inventory(for: selection)) { error in
            XCTAssertEqual(error as? ScratchFolderCleanupError, .uncertainTarget(scratch.standardizedFileURL))
        }
    }

    func testChangedChildAbortsBeforeAnyMutation() async throws {
        let fixture = try TemporaryDirectoryFixture(named: "ChangedScratch", testCase: self)
        let root = try fixture.folder("scratch")
        let child = try fixture.file("scratch/original")
        let spy = ScratchOperationSpy()
        let service = makeService(root: fixture.root, operations: spy)
        for action in [ScratchFolderCleanupAction.moveToTrash, .permanentlyDelete] {
            let preview = try service.inventory(for: service.captureSelection(for: root))
            let old = fixture.path(UUID().uuidString)
            try FileManager.default.moveItem(at: child, to: old)
            try Data().write(to: child)
            do {
                _ = try await service.cleanup(preview, action: action)
                XCTFail("Replacement accepted")
            } catch { XCTAssertEqual(error as? ScratchFolderCleanupError, .contentsChanged) }
        }
        XCTAssertTrue(spy.trashCalls.isEmpty && spy.deleteCalls.isEmpty)
    }

    func testNestedAdditionInvalidatesPreview() async throws {
        let fixture = try TemporaryDirectoryFixture(named: "ChangedNestedScratch", testCase: self)
        let root = try fixture.folder("scratch")
        _ = try fixture.folder("scratch/child")
        let spy = ScratchOperationSpy()
        let service = makeService(root: fixture.root, operations: spy)
        let preview = try service.inventory(for: service.captureSelection(for: root))
        _ = try fixture.file("scratch/child/new.txt")
        do {
            _ = try await service.cleanup(preview, action: .moveToTrash)
            XCTFail("Unexpected cleanup")
        } catch { XCTAssertEqual(error as? ScratchFolderCleanupError, .contentsChanged) }
        XCTAssertTrue(spy.trashCalls.isEmpty)
    }

    func testReviewedPermanentDeleteRemovesChildrenFirstAndPreservesRoot() async throws {
        let fixture = try TemporaryDirectoryFixture(named: "ReviewedScratch", testCase: self)
        let root = try fixture.folder("scratch")
        _ = try fixture.file("scratch/child/file")
        let policy = SandboxFileAccessPolicy(isEnabled: true, rootURL: fixture.root)
        let service = ScratchFolderCleanupService(accessPolicy: policy)
        let preview = try service.inventory(for: service.captureSelection(for: root))
        let result = try await service.cleanup(preview, action: .permanentlyDelete)
        XCTAssertTrue(result.succeededCompletely)
        XCTAssertEqual(result.completedItems.map(\.lastPathComponent), ["file", "child"])
        XCTAssertEqual(try FileManager.default.contentsOfDirectory(atPath: root.path), [])
    }

    func testSymlinkReplacementInvalidatesPreviewAndPreservesTarget() async throws {
        let fixture = try TemporaryDirectoryFixture(named: "ReplacedLink", testCase: self)
        let root = try fixture.folder("scratch")
        let child = try fixture.file("scratch/item")
        let target = try fixture.file("keep")
        let spy = ScratchOperationSpy()
        let service = makeService(root: fixture.root, operations: spy)
        let preview = try service.inventory(for: service.captureSelection(for: root))
        try FileManager.default.removeItem(at: child)
        try FileManager.default.createSymbolicLink(at: child, withDestinationURL: target)
        do {
            _ = try await service.cleanup(preview, action: .permanentlyDelete)
            XCTFail("Unexpected cleanup")
        } catch { XCTAssertEqual(error as? ScratchFolderCleanupError, .contentsChanged) }
        XCTAssertTrue(spy.deleteCalls.isEmpty)
        XCTAssertTrue(FileManager.default.fileExists(atPath: target.path))
    }

    func testUnreadableSubdirectoryPreventsPreview() throws {
        let fixture = try TemporaryDirectoryFixture(named: "UnreadableScratch", testCase: self)
        let root = try fixture.folder("scratch")
        let hidden = try fixture.folder("scratch/blocked")
        try FileManager.default.setAttributes([.posixPermissions: 0], ofItemAtPath: hidden.path)
        defer { try? FileManager.default.setAttributes([.posixPermissions: 0o700], ofItemAtPath: hidden.path) }
        try XCTSkipIf(FileManager.default.isReadableFile(atPath: hidden.path), "Runner can bypass directory permissions")
        let spy = ScratchOperationSpy()
        let service = makeService(root: fixture.root, operations: spy)
        XCTAssertThrowsError(try service.inventory(for: service.captureSelection(for: root)))
        XCTAssertTrue(spy.trashCalls.isEmpty && spy.deleteCalls.isEmpty)
    }

    func testReplacementBetweenTrashCallsReportsPartialResult() async throws {
        let fixture = try TemporaryDirectoryFixture(named: "ReviewedTrash", testCase: self)
        let root = try fixture.folder("scratch")
        let first = try fixture.file("scratch/a")
        let second = try fixture.file("scratch/b")
        let manager = RecordingTrashManager()
        manager.trash = { url in
            let destination = fixture.path("trashed")
            try FileManager.default.moveItem(at: url, to: destination)
            try FileManager.default.moveItem(at: second, to: fixture.path("original-b"))
            try Data("replacement".utf8).write(to: second)
            return destination
        }
        let policy = SandboxFileAccessPolicy(isEnabled: true, rootURL: fixture.root)
        let operations = FileOperationService(fileManager: manager as FileManager, accessPolicy: policy)
        let service = ScratchFolderCleanupService(accessPolicy: policy, fileOperations: operations)
        let result = try await service.cleanup(service.inventory(for: service.captureSelection(for: root)), action: .moveToTrash)
        XCTAssertEqual(result.completedItems, [first])
        XCTAssertEqual(result.failedItems.map(\.url), [second])
        XCTAssertEqual(result.failedItems.first?.error as? ScratchFolderCleanupError, .contentsChanged)
        XCTAssertEqual(manager.calls, [first])
        XCTAssertEqual(try String(contentsOf: second), "replacement")
    }

    private func makeService(root: URL, operations: ScratchOperationSpy = ScratchOperationSpy(), activeRoots: [URL] = []) -> ScratchFolderCleanupService {
        let policy = SandboxFileAccessPolicy(isEnabled: true, rootURL: root)
        return ScratchFolderCleanupService(accessPolicy: policy, fileOperations: operations, activePaneRoots: { activeRoots })
    }
}

private final class ScratchOperationSpy: ScratchInventoryMutating, FileOperationServicing, @unchecked Sendable {
    var trashCalls: [[URL]] = []
    var deleteCalls: [[URL]] = []
    let result: FileOperationResult?
    init(result: FileOperationResult? = nil) { self.result = result }
    func trash(_ urls: [URL], progressHandler: FileOperationProgressHandler?) async throws -> FileOperationResult { trashCalls.append(urls); return result ?? success(urls) }
    func delete(_ urls: [URL], progressHandler: FileOperationProgressHandler?) async throws -> FileOperationResult { deleteCalls.append(urls); return result ?? success(urls) }
    func cleanReviewed(_ inventory: ScratchFolderInventory, action: ScratchFolderCleanupAction) async throws -> FileOperationResult {
        if action == .moveToTrash { return try await trash(inventory.deletionURLs, progressHandler: nil) }
        return try await delete(inventory.deletionURLs, progressHandler: nil)
    }
    private func success(_ urls: [URL]) -> FileOperationResult { .init(completedItems: urls, skippedItems: [], failedItems: [], wasCancelled: false) }
    func transferCapacityPreflight(for request: FileOperationRequest, isMove: Bool) async throws -> FileTransferCapacityPreflight { .notRequired }
    func copy(_ request: FileOperationRequest, conflictHandler: @escaping FileConflictHandler, progressHandler: FileOperationProgressHandler?) async throws -> FileOperationResult { fatalError() }
    func move(_ request: FileOperationRequest, conflictHandler: @escaping FileConflictHandler, progressHandler: FileOperationProgressHandler?) async throws -> FileOperationResult { fatalError() }
    func rename(_ source: URL, to rawName: String, progressHandler: FileOperationProgressHandler?) async throws -> FileOperationResult { fatalError() }
    func undo(_ recovery: FileOperationRecovery, progressHandler: FileOperationProgressHandler?) async throws -> FileOperationResult { fatalError() }
    func createFolder(named rawName: String, in directory: URL) async throws -> FileOperationResult { fatalError() }
    func createFile(named rawName: String, in directory: URL) async throws -> FileOperationResult { fatalError() }
}

private extension Array {
    var single: Element? { count == 1 ? first : nil }
}

private final class RecordingTrashManager: FileManager, @unchecked Sendable {
    var calls: [URL] = []
    var trash: ((URL) throws -> URL)?
    override func trashItem(at url: URL, resultingItemURL: AutoreleasingUnsafeMutablePointer<NSURL?>?) throws {
        calls.append(url)
        let action = try XCTUnwrap(trash)
        resultingItemURL?.pointee = try action(url) as NSURL
    }
}
