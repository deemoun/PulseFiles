// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import PulseFilesCapabilities
import PulseFilesUtilities
import PulseFilesModels
import Foundation

package struct SystemFolderAccessBookmarkResolver: FolderAccessBookmarkResolving {
    package init() {}

    package func makeBookmarkData(for url: URL) throws -> Data {
        try url.bookmarkData(options: [.withSecurityScope], includingResourceValuesForKeys: nil, relativeTo: nil)
    }

    package func resolveBookmarkData(_ data: Data) throws -> (url: URL, isStale: Bool) {
        var isStale = false
        let url = try URL(resolvingBookmarkData: data, options: [.withSecurityScope], relativeTo: nil, bookmarkDataIsStale: &isStale)
        return (url, isStale)
    }
}

package final class FolderAccessGrantService: FolderAccessGrantProviding {
    package static let shared = FolderAccessGrantService()

    package static let didResolveGrants = Notification.Name("PulseFilesFolderGrantsResolved")
    package static let defaultsKey = "folderAccessGrants"

    private let defaults: UserDefaults
    private let resolver: FolderAccessBookmarkResolving
    private let fileManager: FileManager
    private let startSecurityScopedAccess: (URL) -> Bool
    private let stopSecurityScopedAccess: (URL) -> Void
    private let grantLock = NSRecursiveLock()
    private var resolvedGrants: [String: URL] = [:]
    private var staleURLs: [URL] = []
    var staleGrantURLs: [URL] { grantLock.withLock { staleURLs } }

    package init(
        defaults: UserDefaults = .standard,
        resolver: FolderAccessBookmarkResolving = SystemFolderAccessBookmarkResolver(),
        fileManager: FileManager = .default,
        startSecurityScopedAccess: @escaping (URL) -> Bool = { $0.startAccessingSecurityScopedResource() },
        stopSecurityScopedAccess: @escaping (URL) -> Void = { $0.stopAccessingSecurityScopedResource() }
    ) {
        self.defaults = defaults
        self.resolver = resolver
        self.fileManager = fileManager
        self.startSecurityScopedAccess = startSecurityScopedAccess
        self.stopSecurityScopedAccess = stopSecurityScopedAccess
        resolveStoredBookmarks()
    }

    package var grants: [FolderAccessGrant] {
        get {
            guard let data = defaults.data(forKey: Self.defaultsKey),
                  let grants = try? JSONDecoder().decode([FolderAccessGrant].self, from: data) else { return [] }
            return grants
        }
        set {
            grantLock.lock()
            defer { grantLock.unlock() }
            guard store(newValue) else { return }
            // Consumers share this long-lived capability, so replacing grants
            // must update its resolved security-scoped view synchronously.
            resolveStoredBookmarks()
        }
    }

    @discardableResult
    package func grantAccess(to directory: URL, requireWritable: Bool = false) throws -> FolderAccessGrant {
        grantLock.lock()
        defer { grantLock.unlock() }
        var isDirectory = ObjCBool(false)
        guard fileManager.fileExists(atPath: directory.path, isDirectory: &isDirectory), isDirectory.boolValue else {
            throw CocoaError(.fileNoSuchFile)
        }
        let standardizedDirectory = directory.standardizedFileURL
        if let resolved = resolvedGrant(containing: standardizedDirectory),
           let existingGrant = grants.first(where: { normalizedPath($0.url) == normalizedPath(resolved) }),
           grantStatus(containing: standardizedDirectory, requireWritable: requireWritable,
                       canRead: fileManager.isReadableFile(atPath:), canWrite: fileManager.isWritableFile(atPath:)) == .available {
            return existingGrant
        }

        let bookmarkData = try resolver.makeBookmarkData(for: directory)
        let grant = FolderAccessGrant(url: standardizedDirectory, bookmarkData: bookmarkData)
        let fresh = try resolver.resolveBookmarkData(bookmarkData)
        guard !fresh.isStale, normalizedPath(fresh.url) == normalizedPath(standardizedDirectory),
              startSecurityScopedAccess(fresh.url) else { throw CocoaError(.fileReadNoPermission) }
        defer { stopSecurityScopedAccess(fresh.url) }
        guard fileManager.isReadableFile(atPath: standardizedDirectory.path) else { throw CocoaError(.fileReadNoPermission) }
        if requireWritable && !fileManager.isWritableFile(atPath: standardizedDirectory.path) { throw CocoaError(.fileWriteNoPermission) }
        try upsert(grant, resolvedURL: fresh.url)
        return grant
    }

    package func resolveStoredBookmarks() {
        grantLock.lock()
        defer { grantLock.unlock() }
        defer { notifyGrantChange() }
        resolvedGrants.removeAll()
        staleURLs.removeAll()
        var resolvedStoredGrants: [FolderAccessGrant] = []
        var shouldRewriteStoredGrants = false

        for grant in grants {
            do {
                let resolved = try resolver.resolveBookmarkData(grant.bookmarkData)
                let standardized = resolved.url.standardizedFileURL
                var scopedURL = resolved.url
                var resolvedGrant = FolderAccessGrant(url: standardized, bookmarkData: grant.bookmarkData)
                if resolved.isStale {
                    do {
                        let data = try resolver.makeBookmarkData(for: resolved.url)
                        let renewed = try resolver.resolveBookmarkData(data)
                        guard !renewed.isStale, normalizedPath(renewed.url) == normalizedPath(standardized) else {
                            throw CocoaError(.fileReadCorruptFile)
                        }
                        scopedURL = renewed.url
                        resolvedGrant = FolderAccessGrant(url: standardized, bookmarkData: data)
                        shouldRewriteStoredGrants = true
                    } catch {
                        staleURLs.append(standardized)
                        resolvedStoredGrants.append(grant)
                        continue
                    }
                }
                resolvedGrants[normalizedPath(standardized)] = scopedURL
                if resolvedGrant.url != grant.url.standardizedFileURL {
                    shouldRewriteStoredGrants = true
                }
                resolvedStoredGrants.append(resolvedGrant)
            } catch {
                staleURLs.append(grant.url)
                resolvedStoredGrants.append(grant)
            }
        }

        if shouldRewriteStoredGrants { _ = store(resolvedStoredGrants) }
    }

    /// Refreshes bookmark resolution after folders have moved, become available, or been reauthorized.
    package func refreshResolvedGrants() {
        resolveStoredBookmarks()
    }

    /// Removes the persisted capability for a folder and immediately refreshes the resolved state.
    @discardableResult
    package func removeGrant(for directory: URL) -> Bool {
        grantLock.lock()
        defer { grantLock.unlock() }
        let path = normalizedPath(directory)
        let stored = grants
        let remaining = stored.filter { normalizedPath($0.url) != path }
        guard remaining.count != stored.count, store(remaining) else { return false }
        resolveStoredBookmarks()
        return true
    }

    package func hasGrant(containing url: URL) -> Bool {
        resolvedGrant(containing: url) != nil
    }

    /// Checks a matching bookmark without leaving a security-scoped resource active.
    /// `canRead` and `canWrite` are deliberately injected so this decision is testable
    /// and can use the caller's filesystem access policy.
    package func grantStatus(
        containing url: URL,
        requireWritable: Bool = false,
        canRead: (String) -> Bool,
        canWrite: (String) -> Bool = { _ in true }
    ) -> FolderAccessGrantStatus {
        guard let grantURL = resolvedGrant(containing: url) else {
            return storedGrant(containing: url) == nil ? .noMatchingGrant : .staleOrUnavailable
        }

        guard startSecurityScopedAccess(grantURL) else { return .inaccessible }
        defer { stopSecurityScopedAccess(grantURL) }

        let path = normalizedPath(url)
        guard canRead(path), !requireWritable || canWrite(path) else { return .inaccessible }
        return .available
    }

    package func withSecurityScopedAccess<T>(to urls: [URL], _ body: () throws -> T) rethrows -> T {
        let scope = beginSecurityScopedAccess(to: urls)
        defer { endSecurityScopedAccess(scope) }
        return try body()
    }

    package func withSecurityScopedAccess<T>(to urls: [URL], _ body: () async throws -> T) async rethrows -> T {
        let scope = beginSecurityScopedAccess(to: urls)
        defer { endSecurityScopedAccess(scope) }
        return try await body()
    }

    package func beginSecurityScopedAccess(to urls: [URL]) -> FolderAccessScope {
        FolderAccessScope(urls: startAccessing(urls))
    }

    package func endSecurityScopedAccess(_ scope: FolderAccessScope) {
        stopAccessing(scope.urls)
    }

    private func upsert(_ grant: FolderAccessGrant, resolvedURL: URL) throws {
        let path = normalizedPath(grant.url)
        var stored = grants.filter { normalizedPath($0.url) != path }
        stored.append(grant)
        guard store(stored) else { throw CocoaError(.fileWriteUnknown) }
        let retainedPaths = Set(stored.map { normalizedPath($0.url) })
        resolvedGrants = resolvedGrants.filter { retainedPaths.contains($0.key) }
        resolvedGrants[path] = resolvedURL
        staleURLs.removeAll { normalizedPath($0) == path || !retainedPaths.contains(normalizedPath($0)) }
        notifyGrantChange()
    }

    @discardableResult
    private func store(_ grants: [FolderAccessGrant]) -> Bool {
        if grants.isEmpty {
            defaults.removeObject(forKey: Self.defaultsKey)
            return true
        }
        guard let data = try? JSONEncoder().encode(grants) else { return false }
        defaults.set(data, forKey: Self.defaultsKey)
        return true
    }

    private func startAccessing(_ urls: [URL]) -> [URL] {
        var started: [URL] = []
        var seen = Set<String>()
        for url in urls.compactMap({ resolvedGrant(containing: $0) }) {
            guard seen.insert(normalizedPath(url)).inserted else { continue }
            if startSecurityScopedAccess(url) {
                started.append(url)
            }
        }
        return started
    }

    private func stopAccessing(_ urls: [URL]) {
        urls.reversed().forEach(stopSecurityScopedAccess)
    }

    private func resolvedGrant(containing url: URL) -> URL? {
        let candidate = normalizedPath(url)
        let snapshot = grantLock.withLock { resolvedGrants }
        return snapshot.filter { path, _ in
            candidate == path || candidate.hasPrefix(path == "/" ? "/" : path + "/")
        }.max { $0.key.count < $1.key.count }?.value
    }

    private func storedGrant(containing url: URL) -> FolderAccessGrant? {
        let candidate = normalizedPath(url)
        return grants.first { grant in
            let grantPath = normalizedPath(grant.url)
            return candidate == grantPath || candidate.hasPrefix(grantPath == "/" ? "/" : grantPath + "/")
        }
    }

    private func notifyGrantChange() {
        DispatchQueue.main.async { NotificationCenter.default.post(name: Self.didResolveGrants, object: self) }
    }

    private func normalizedPath(_ url: URL) -> String {
        url.standardizedFileURL.resolvingSymlinksInPath().path
    }
}
