// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import PulseFilesCapabilities
import PulseFilesUtilities
import PulseFilesModels
import Foundation
import UniformTypeIdentifiers

package final class FileSystemService: FileSystemServicing {
    private let fileManager: FileManager
    private let accessPolicy: SandboxFileAccessPolicy
    private let scheduler: FileSystemOperationScheduler

    package init(fileManager: FileManager = .default, accessPolicy: SandboxFileAccessPolicy, scheduler: FileSystemOperationScheduler) {
        self.fileManager = fileManager
        self.accessPolicy = accessPolicy
        self.scheduler = scheduler
    }

    package func contentsOfDirectory(at url: URL, includingHidden: Bool, sort: FileSortDescriptor) async throws -> DirectoryContentsResult {
        // FilePaneViewModel owns the validated operation scope so snapshot
        // metadata and enumeration do not start nested bookmark scopes.
        try accessPolicy.validateAccess(to: url)
        return try await self.scheduler.submit(priority: .visiblePane) {
                let keys: Set<URLResourceKey> = [
                .nameKey,
                .localizedNameKey,
                .isDirectoryKey,
                .isSymbolicLinkKey,
                .isHiddenKey,
                .fileSizeKey,
                .totalFileSizeKey,
                .creationDateKey,
                .contentModificationDateKey,
                .addedToDirectoryDateKey,
                .contentAccessDateKey,
                .localizedTypeDescriptionKey,
                .contentTypeKey,
                .isPackageKey,
                .isAliasFileKey
            ]
            let urls = try self.fileManager.contentsOfDirectory(
                at: url,
                includingPropertiesForKeys: Array(keys),
                options: includingHidden ? [] : [.skipsHiddenFiles]
            )

            var items: [FileItem] = []
            var itemReadFailures: [DirectoryItemReadFailure] = []
            for child in urls {
                try Task.checkCancellation()
                do {
                    items.append(try self.fileItem(for: child, in: url))
                } catch {
                    itemReadFailures.append(DirectoryItemReadFailure(url: child, error: error))
                }
            }

                return DirectoryContentsResult(
                    items: Self.sorted(items, descriptor: sort),
                    itemReadFailures: itemReadFailures
                )
        }
    }

    package func directorySnapshotMetadata(at url: URL) async throws -> DirectorySnapshotMetadata {
        try accessPolicy.validateAccess(to: url)
        return try await scheduler.submit(priority: .visiblePane) { try Self.readSnapshotMetadata(at: url) }
    }

    package func metadataForCacheWrite(at url: URL) async throws -> DirectorySnapshotMetadata {
        try accessPolicy.validateAccess(to: url)
        return try await scheduler.submitInspection { token in
            try token.checkCancellation()
            return try Self.readSnapshotMetadata(at: url)
        }
    }

    private static func readSnapshotMetadata(at url: URL) throws -> DirectorySnapshotMetadata {
        let values = try url.resourceValues(forKeys: [.fileResourceIdentifierKey, .contentModificationDateKey])
        return DirectorySnapshotMetadata(resourceIdentifier: values.fileResourceIdentifier.map { String(describing: $0) },
                                         changeDate: values.contentModificationDate)
    }

    private func fileItem(for url: URL, in directory: URL) throws -> FileItem {
        let values = try url.resourceValues(forKeys: [
            .nameKey,
            .localizedNameKey,
            .isDirectoryKey,
            .isSymbolicLinkKey,
            .isHiddenKey,
            .fileSizeKey,
            .totalFileSizeKey,
            .creationDateKey,
            .contentModificationDateKey,
            .addedToDirectoryDateKey,
            .contentAccessDateKey,
            .isPackageKey,
            .isAliasFileKey
        ])
        let presentation = try? url.resourceValues(forKeys: [.localizedTypeDescriptionKey, .contentTypeKey])
        let attributes = try? fileManager.attributesOfItem(atPath: url.path)
        let permissions = attributes?[.posixPermissions] as? Int
        let owner = attributes?[.ownerAccountName] as? String
        let group = attributes?[.groupOwnerAccountName] as? String
        let isDirectory = values.isDirectory == true
        let isLink = values.isSymbolicLink == true
        let isPackage = values.isPackage == true
        let type: FileItemType
        if isLink {
            type = .symbolicLink
        } else if isPackage {
            type = .package
        } else if isDirectory {
            type = .folder
        } else {
            type = .file
        }

        let filename = values.name ?? url.lastPathComponent
        let typeDescription = Self.typeDescription(
            for: url,
            presentation: presentation,
            isAlias: values.isAliasFile == true,
            fileType: type,
            isDirectory: isDirectory
        )
        let size: Int64
        if isDirectory && !isLink {
            size = 0
        } else if let fileSize = values.totalFileSize ?? values.fileSize {
            size = Int64(fileSize)
        } else {
            size = (attributes?[.size] as? NSNumber)?.int64Value ?? 0
        }
        return FileItem(
            url: directory.appendingPathComponent(url.lastPathComponent, isDirectory: isDirectory),
            filename: filename,
            displayName: values.localizedName ?? filename,
            fileExtension: url.pathExtension,
            fileType: type,
            isDirectory: isDirectory,
            isSymbolicLink: isLink,
            isHidden: values.isHidden == true || filename.hasPrefix("."),
            size: size,
            creationDate: values.creationDate,
            modificationDate: values.contentModificationDate,
            addedDate: values.addedToDirectoryDate,
            accessDate: values.contentAccessDate,
            posixPermissions: permissions,
            owner: owner,
            group: group,
            typeDescription: typeDescription,
            localizedTypeDescription: typeDescription,
            iconKey: FileIconKey(
                fileType: type,
                fileExtension: url.pathExtension,
                contentTypeIdentifier: presentation?.contentType?.identifier,
                isAlias: values.isAliasFile == true
            )
        )
    }

    private static func typeDescription(
        for url: URL,
        presentation: URLResourceValues?,
        isAlias: Bool,
        fileType: FileItemType,
        isDirectory: Bool
    ) -> String {
        if let localizedTypeDescription = presentation?.localizedTypeDescription, !localizedTypeDescription.isEmpty {
            return localizedTypeDescription
        }

        if fileType == .symbolicLink {
            return "Symbolic Link"
        }
        if isAlias {
            return "Finder Alias (not supported for mutation)"
        }
        if fileType == .package {
            return "Package"
        }
        if isDirectory {
            return "Folder"
        }

        if let localizedDescription = presentation?.contentType?.localizedDescription
            ?? UTType(filenameExtension: url.pathExtension)?.localizedDescription,
            !localizedDescription.isEmpty {
            return localizedDescription
        }

        return "File"
    }

    package static func sorted(_ items: [FileItem], descriptor: FileSortDescriptor) -> [FileItem] {
        items.sorted { lhs, rhs in
            if descriptor.foldersFirst && lhs.isDirectory != rhs.isDirectory {
                // Keep folders grouped before files regardless of ascending/descending order.
                return lhs.isDirectory && !rhs.isDirectory
            }

            let stringCompare: (String, String) -> ComparisonResult = { left, right in
                switch descriptor.comparisonMode {
                case .naturalLocalized: return left.localizedStandardCompare(right)
                case .caseInsensitive: return left.compare(right, options: [.caseInsensitive])
                case .caseSensitive: return left.compare(right, options: [.literal])
                }
            }
            let valueComparison: ComparisonResult
            switch descriptor.key {
            case .name:
                valueComparison = stringCompare(lhs.displayName, rhs.displayName)
            case .extension:
                valueComparison = stringCompare(lhs.fileExtension, rhs.fileExtension)
            case .kind:
                valueComparison = stringCompare(lhs.typeDescription, rhs.typeDescription)
            case .size:
                valueComparison = lhs.size == rhs.size ? .orderedSame : (lhs.size < rhs.size ? .orderedAscending : .orderedDescending)
            case .modified: valueComparison = compare(lhs.modificationDate, rhs.modificationDate)
            case .created: valueComparison = compare(lhs.creationDate, rhs.creationDate)
            case .added: valueComparison = compare(lhs.addedDate, rhs.addedDate)
            case .accessed: valueComparison = compare(lhs.accessDate, rhs.accessDate)
            }
            let nameComparison = stringCompare(lhs.displayName, rhs.displayName)
            let comparison = valueComparison != .orderedSame ? valueComparison
                : (nameComparison != .orderedSame ? nameComparison : lhs.url.path.compare(rhs.url.path, options: [.literal]))
            return descriptor.ascending ? comparison == .orderedAscending : comparison == .orderedDescending
        }
    }

    /// Missing metadata is explicit and consistently precedes present values.
    private static func compare(_ lhs: Date?, _ rhs: Date?) -> ComparisonResult {
        switch (lhs, rhs) {
        case (nil, nil): return .orderedSame
        case (nil, _): return .orderedAscending
        case (_, nil): return .orderedDescending
        case let (left?, right?): return left == right ? .orderedSame : (left < right ? .orderedAscending : .orderedDescending)
        }
    }
}
