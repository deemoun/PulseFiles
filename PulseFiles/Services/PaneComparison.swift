// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation
import PulseFilesModels
import PulseFilesUtilities

package enum PaneComparison {
    package struct Row {
        package enum Status: String {
            case left = "Left only", right = "Right only", different = "Different metadata"
            case matching = "Matching metadata", unknown = "Incomplete metadata"
        }
        package let name: String
        package let status: Status
        package let left: URL?
        package let right: URL?
    }

    /// Retains pane order; byte-exact names avoid collapsing distinct Linux filenames.
    package static func rows(left: [FileItem], right: [FileItem], includeHidden: Bool) throws -> [Row] {
        var indexes = [Data: Int]()
        indexes.reserveCapacity(right.count)
        for (index, item) in right.enumerated() where includeHidden || !item.isHidden {
            try Task.checkCancellation()
            indexes[Data(item.filename.utf8)] = index
        }
        var paired = Array(repeating: false, count: right.count)
        var rows = [Row]()
        rows.reserveCapacity(max(left.count, right.count))
        for item in left where includeHidden || !item.isHidden {
            try Task.checkCancellation()
            guard let index = indexes[Data(item.filename.utf8)] else {
                rows.append(.init(name: item.filename, status: .left, left: nil, right: nil))
                continue
            }
            paired[index] = true
            let other = right[index]
            let regular = item.fileType == .file && other.fileType == .file && !item.isSymbolicLink && !other.isSymbolicLink
            let status: Row.Status
            if item.fileType != other.fileType || item.isSymbolicLink != other.isSymbolicLink ||
                item.isDirectory != other.isDirectory || item.size != other.size {
                status = .different
            } else if let a = item.modificationDate, let b = other.modificationDate {
                status = a == b ? .matching : .different
            } else {
                status = .unknown
            }
            rows.append(.init(name: item.filename, status: status, left: regular ? item.url : nil, right: regular ? other.url : nil))
        }
        for (index, item) in right.enumerated() where !paired[index] && (includeHidden || !item.isHidden) {
            try Task.checkCancellation()
            rows.append(.init(name: item.filename, status: .right, left: nil, right: nil))
        }
        return rows
    }

    private final class Input {
        let parent: OpenDirectoryCapability
        let name: String
        let handle: FileHandle
        let initial: stat

        init(_ url: URL) throws {
            let directory = try OpenDirectoryCapability(directory: url.deletingLastPathComponent())
            var acquired = false
            defer { if !acquired { directory.close() } }
            parent = directory
            name = url.lastPathComponent
            try OpenDirectoryCapability.validateName(name)
            let fd = Darwin.openat(parent.fileDescriptor, name, O_RDONLY | O_NOFOLLOW | O_NONBLOCK | O_CLOEXEC)
            guard fd >= 0 else { throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO) }
            handle = FileHandle(fileDescriptor: fd, closeOnDealloc: true)
            var info = stat()
            guard fstat(fd, &info) == 0, info.st_mode & S_IFMT == S_IFREG else { throw CocoaError(.fileReadUnknown) }
            initial = info
            acquired = true
        }

        deinit { parent.close() }

        func validate() throws {
            let currentParent = try OpenDirectoryCapability(directory: parent.directoryURL)
            defer { currentParent.close() }
            guard currentParent.identity == parent.identity else { throw POSIXError(.ESTALE) }
            var info = stat()
            guard fstatat(parent.fileDescriptor, name, &info, AT_SYMLINK_NOFOLLOW) == 0,
                  info.st_dev == initial.st_dev, info.st_ino == initial.st_ino, info.st_size == initial.st_size,
                  info.st_ctimespec.tv_sec == initial.st_ctimespec.tv_sec,
                  info.st_ctimespec.tv_nsec == initial.st_ctimespec.tv_nsec else { throw CocoaError(.fileReadUnknown) }
        }

        func read(_ count: Int) throws -> Data {
            var bytes = try handle.read(upToCount: count) ?? Data()
            while bytes.count < count {
                try Task.checkCancellation()
                guard let next = try handle.read(upToCount: count - bytes.count), !next.isEmpty else { throw CocoaError(.fileReadUnknown) }
                bytes.append(next)
            }
            return bytes
        }
    }

    package static func identical(_ left: URL, _ right: URL, policy: SandboxFileAccessPolicy) throws -> Bool {
        try policy.withValidatedAccess(to: [left, right]) {
            try Task.checkCancellation()
            let a = try Input(left), b = try Input(right)
            var remaining = a.initial.st_size
            var equal = remaining == b.initial.st_size
            while equal && remaining > 0 {
                try Task.checkCancellation()
                let count = Int(min(remaining, 256 * 1024))
                equal = try a.read(count) == b.read(count)
                remaining -= Int64(count)
            }
            try a.validate()
            try b.validate()
            return equal
        }
    }
}
