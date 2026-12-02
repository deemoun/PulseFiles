// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import PulseFilesCapabilities
import PulseFilesUtilities
import PulseFilesModels
import Foundation

package enum ScratchFolderCleanupError: LocalizedError, Equatable {
    case contentsChanged
    case notDirectory(URL)
    case inaccessible(URL)
    case unsafeLocation(URL)
    case symbolicLink(URL)
    case uncertainTarget(URL)

    package var errorDescription: String? {
        switch self {
        case .contentsChanged: return "Folder contents changed. Review again.".localized
        case .notDirectory: return "The scratch folder is missing or is not a directory.".localized
        case .inaccessible: return "The scratch folder could not be read.".localized
        case .unsafeLocation: return "That location is too broad to use for scratch-folder cleanup.".localized
        case .symbolicLink: return "A scratch folder reached through a symbolic link cannot be cleaned safely.".localized
        case .uncertainTarget: return "The scratch folder has moved, been replaced, or changed since it was selected.".localized
        }
    }

    package var failureReason: String? {
        switch self {
        case .contentsChanged: return nil
        case .notDirectory(let url), .inaccessible(let url), .unsafeLocation(let url),
             .symbolicLink(let url), .uncertainTarget(let url):
            return "No contents were changed. Choose the folder again after verifying this path: %@".localized(with: url.path)
        }
    }
}

/// Explicitly inventories and cleans a user-owned scratch folder. This is
/// intentionally unrelated to PulseFiles' privately owned transfer staging.
package final class ScratchFolderCleanupService: ScratchFolderCleanupProviding, @unchecked Sendable {
    private let fileManager: FileManager
    private let accessPolicy: SandboxFileAccessPolicy
    private let fileOperations: ScratchInventoryMutating
    private let activePaneRoots: () -> [URL]
    private let identity: (URL) -> String?

    package init(
        fileManager: FileManager = .default,
        accessPolicy: SandboxFileAccessPolicy = .current,
        fileOperations: ScratchInventoryMutating? = nil,
        activePaneRoots: @escaping () -> [URL] = { [] },
        identity: @escaping (URL) -> String? = StagingCleanupService.resourceIdentity
    ) {
        self.fileManager = fileManager
        self.accessPolicy = accessPolicy
        self.fileOperations = fileOperations ?? FileOperationService(fileManager: fileManager, accessPolicy: accessPolicy)
        self.activePaneRoots = activePaneRoots
        self.identity = identity
    }

    package func captureSelection(for directory: URL) throws -> ScratchFolderSelection {
        try accessPolicy.withValidatedAccess(to: directory) {
            try validateDirectory(directory, expectedSelection: nil)
            guard let identity = identity(directory) else { throw ScratchFolderCleanupError.uncertainTarget(directory) }
            return .init(directory: directory.standardizedFileURL, identity: identity,
                         resolvedPath: directory.resolvingSymlinksInPath().standardizedFileURL.path)
        }
    }

    package func inventory(for selection: ScratchFolderSelection) throws -> ScratchFolderInventory {
        try accessPolicy.withValidatedAccess(to: selection.directory) {
            try validateDirectory(selection.directory, expectedSelection: selection)
            let snapshot = try ScratchInventorySnapshot.capture(selection.directory)
            let top = snapshot.identities.keys.filter { !$0.isEmpty && !$0.contains("/") }.sorted()
            let urls = top.map { selection.directory.appendingPathComponent($0) }
            for child in urls { try validateDeletionDestination(child, inside: selection.directory) }
            try validateDirectory(selection.directory, expectedSelection: selection)
            return .init(selection: selection, deletionURLs: urls, itemCount: snapshot.identities.count - 1,
                         allocatedByteCount: snapshot.bytes, identities: snapshot.identities)
        }
    }

    package func cleanup(_ inventory: ScratchFolderInventory, action: ScratchFolderCleanupAction?) async throws -> FileOperationResult {
        guard let action else {
            return .init(completedItems: [], skippedItems: [], failedItems: [], wasCancelled: true)
        }
        do {
            let fresh = try self.inventory(for: inventory.selection)
            guard fresh.identities == inventory.identities else { throw ScratchFolderCleanupError.contentsChanged }
            if fresh.itemCount == 0 {
                return .init(completedItems: [], skippedItems: [], failedItems: [], wasCancelled: false)
            }
            return try await fileOperations.cleanReviewed(fresh, action: action)
        } catch is CancellationError {
            return .init(completedItems: [], skippedItems: [], failedItems: [], wasCancelled: true)
        }
    }

    private func validateDirectory(_ directory: URL, expectedSelection: ScratchFolderSelection?) throws {
        let url = directory.standardizedFileURL
        var isDirectory: ObjCBool = false
        guard fileManager.fileExists(atPath: url.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw expectedSelection == nil ? ScratchFolderCleanupError.notDirectory(url) : ScratchFolderCleanupError.uncertainTarget(url)
        }
        try accessPolicy.validateAccess(to: url)
        try accessPolicy.validateDestinationAccess(to: url.appendingPathComponent(".pulsefiles-cleanup-validation"))
        let resolved = url.resolvingSymlinksInPath().standardizedFileURL
        guard resolved.path == url.path else { throw ScratchFolderCleanupError.symbolicLink(url) }

        let protectedPaths = ["/", "/Applications", "/Library", "/System", "/Users", "/Volumes", "/bin", "/etc", "/private", "/sbin", "/tmp", "/usr", "/var"]
        let volumeRoots = fileManager.mountedVolumeURLs(includingResourceValuesForKeys: nil)?.map(\.standardizedFileURL) ?? []
        let protected = protectedPaths.map { URL(fileURLWithPath: $0, isDirectory: true) }
            + [fileManager.homeDirectoryForCurrentUser]
            + volumeRoots
            + activePaneRoots()
        guard !protected.contains(where: { $0.standardizedFileURL.path == url.path }),
              url.pathComponents.count > 2 else {
            throw ScratchFolderCleanupError.unsafeLocation(url)
        }
        if let expectedSelection,
           (expectedSelection.resolvedPath != resolved.path || expectedSelection.identity != identity(url)) {
            throw ScratchFolderCleanupError.uncertainTarget(url)
        }
    }

    private func validateDeletionDestination(_ url: URL, inside directory: URL) throws {
        let parent = url.deletingLastPathComponent().standardizedFileURL
        guard parent.path == directory.standardizedFileURL.path else { throw ScratchFolderCleanupError.uncertainTarget(url) }
        try accessPolicy.validateAccess(to: url)
        try accessPolicy.validateDestinationAccess(to: url)
    }
}
