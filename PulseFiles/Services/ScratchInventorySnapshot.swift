// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import Darwin
import Foundation
import PulseFilesCapabilities
import PulseFilesModels

/// Relative names and no-follow identities. The empty key identifies the root.
struct ScratchInventorySnapshot {
    var identities: [String: String] = [:]
    var bytes: Int64 = 0

    static func identity(_ info: stat) -> String {
        "\(info.st_dev):\(info.st_ino):\(info.st_birthtimespec.tv_sec):\(info.st_birthtimespec.tv_nsec):\(info.st_mode & S_IFMT)"
    }

    static func status(parent: Int32, name: String) throws -> stat {
        var info = stat()
        guard fstatat(parent, name, &info, AT_SYMLINK_NOFOLLOW) == 0 else {
            throw POSIXError(POSIXErrorCode(rawValue: errno) ?? .EIO)
        }
        return info
    }

    static func capture(_ root: URL) throws -> Self {
        let parent = try OpenDirectoryCapability(directory: root.deletingLastPathComponent())
        defer { parent.close() }
        let info = try status(parent: parent.fileDescriptor, name: root.lastPathComponent)
        var snapshot = Self()
        snapshot.identities[""] = identity(info)
        guard info.st_mode & S_IFMT == S_IFDIR else { return snapshot }
        var directories = [""]
        while let relative = directories.popLast() {
            try Task.checkCancellation()
            let directory = relative.isEmpty ? root : root.appendingPathComponent(relative)
            let pin = try OpenDirectoryCapability(directory: directory)
            defer { pin.close() }
            let fd = openat(pin.fileDescriptor, ".", O_RDONLY | O_DIRECTORY | O_CLOEXEC)
            guard fd >= 0 else { throw ScratchFolderCleanupError.inaccessible(directory) }
            guard let stream = fdopendir(fd) else { Darwin.close(fd); throw ScratchFolderCleanupError.inaccessible(directory) }
            defer { closedir(stream) }
            var current = stat()
            guard fstat(fd, &current) == 0, identity(current) == snapshot.identities[relative] else {
                throw ScratchFolderCleanupError.contentsChanged
            }
            while true {
                errno = 0
                guard let entry = readdir(stream) else {
                    guard errno == 0 else { throw ScratchFolderCleanupError.inaccessible(directory) }
                    break
                }
                let name = withUnsafeBytes(of: &entry.pointee.d_name) { data in
                    data.bindMemory(to: CChar.self).baseAddress.flatMap { String(validatingUTF8: $0) }
                }
                guard let name else { throw ScratchFolderCleanupError.inaccessible(directory) }
                if name == "." || name == ".." { continue }
                try Task.checkCancellation()
                let child = try status(parent: fd, name: name)
                let path = relative.isEmpty ? name : relative + "/" + name
                guard snapshot.identities.updateValue(identity(child), forKey: path) == nil else {
                    throw ScratchFolderCleanupError.contentsChanged
                }
                snapshot.bytes += Int64(child.st_blocks) * 512
                if child.st_mode & S_IFMT == S_IFDIR {
                    guard child.st_dev == info.st_dev else { throw ScratchFolderCleanupError.unsafeLocation(directory.appendingPathComponent(name)) }
                    directories.append(path)
                }
            }
        }
        return snapshot
    }
}

package protocol ScratchInventoryMutating {
    func cleanReviewed(_ inventory: ScratchFolderInventory, action: ScratchFolderCleanupAction) async throws -> FileOperationResult
}
