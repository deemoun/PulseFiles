// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import PulseFilesCapabilities
import Foundation
import Darwin
import PulseFilesModels
import PulseFilesUtilities

/// Resolves launch navigation independently from preference presentation. It is
/// the sole owner of fallback probing and saved-folder access-policy validation.
package final class StartupNavigationService: StartupDirectoryResolving {
    private let settings: SettingsPersisting
    private let accessPolicyOverride: SandboxFileAccessPolicy?
    private let grantService: FolderAccessGrantService
    private let home: () -> URL
    private let documents: () -> URL
    private let applicationSupport: () -> URL

    package init(
        settings: SettingsPersisting,
        accessPolicy: SandboxFileAccessPolicy? = nil,
        grantService: FolderAccessGrantService = .shared,
        homeDirectoryProvider: @escaping () -> URL = { FileManager.default.homeDirectoryForCurrentUser },
        documentsDirectoryProvider: @escaping () -> URL = { FileManager.default.urls(for: .documentDirectory, in: .userDomainMask).first ?? FileManager.default.homeDirectoryForCurrentUser.appendingPathComponent("Documents") },
        applicationSupportDirectoryProvider: @escaping () -> URL = { SettingsRepository.defaultJSONURL.deletingLastPathComponent() }
    ) {
        self.settings = settings; accessPolicyOverride = accessPolicy; self.grantService = grantService
        home = homeDirectoryProvider; documents = documentsDirectoryProvider; applicationSupport = applicationSupportDirectoryProvider
    }

    package func resolution(for pane: PaneID) -> StartupDirectoryResolution {
        let s = settings.snapshot
        let selected = pane == .left ? s.startupLeftDirectory : s.startupRightDirectory
        let visited = pane == .left ? s.lastLeftDirectory : s.lastRightDirectory
        let fallback = defaultDirectory(for: pane)
        let path = selected ?? visited ?? fallback.path
        let source: StartupDirectorySource = selected != nil ? .userSelected : (visited != nil ? .lastVisited : .default)
        let requested = URL(fileURLWithPath: path, isDirectory: true)
        let access = policy
        let allowed = access.canAccess(requested)
        let failure: StartupDirectoryFailure?
        if !allowed && access.isEnabled {
            failure = .permissionDenied
        } else {
            failure = access.withAccess(to: [requested]) { Self.failureOpening(requested, allowed: allowed) }
        }
        return .init(directory: failure == nil ? requested : access.validatedDirectory(fallback),
                     requestedDirectory: requested, source: source, failure: source == .userSelected ? failure : nil)
    }

    private static func failureOpening(_ directory: URL, allowed: Bool) -> StartupDirectoryFailure? {
        var info = stat()
        if stat(directory.path, &info) == 0 {
            guard info.st_mode & S_IFMT == S_IFDIR else { return .missingFolder }
            return allowed ? nil : .permissionDenied
        }
        switch errno {
        case EACCES, EPERM: return .permissionDenied
        case ENOENT, ENOTDIR:
            let components = directory.standardizedFileURL.pathComponents
            if components.count >= 3, components[1] == "Volumes" {
                let mount = URL(fileURLWithPath: "/Volumes").appendingPathComponent(components[2])
                if stat(mount.path, &info) != 0 { return .unavailable }
            }
            return .missingFolder
        default: return .unavailable
        }
    }

    package func validatedSavedDirectory(path: String?, fallback: URL) -> URL {
        policy.validatedDirectory(path.map { URL(fileURLWithPath: $0, isDirectory: true) } ?? fallback, fallback: fallback)
    }

    private var policy: SandboxFileAccessPolicy {
        if let accessPolicyOverride { return accessPolicyOverride }
        return SandboxFileAccessPolicy(isEnabled: settings.snapshot.experimentalSandboxEnabled ?? false, rootURL: ExperimentalFlags.appSandboxRoot, grantService: grantService)
    }

    private func defaultDirectory(for pane: PaneID) -> URL {
        if settings.snapshot.experimentalSandboxEnabled ?? false {
            let name = pane == .left ? "Left Pane" : "Right Pane"
            return policy.validatedDirectory(ExperimentalFlags.appSandboxRoot.appendingPathComponent(name, isDirectory: true))
        }
        let candidates = pane == .left ? [home(), documents()] : [home()]
        if let accessible = candidates.first(where: { policy.canAccess($0) }) { return accessible }
        let support = applicationSupport(); try? FileManager.default.createDirectory(at: support, withIntermediateDirectories: true)
        return policy.canAccess(support) ? support : policy.validatedDirectory(support)
    }
}
