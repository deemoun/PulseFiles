// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import AppKit
import XCTest
@testable import PulseFiles
import PulseFilesCapabilities
import PulseFilesPresentationSupport
import PulseFilesServices
import PulseFilesTerminal

final class TerminalBehaviorTests: XCTestCase {
    private var defaultsFixture: IsolatedDefaultsFixture!
    private var sandboxFixture: SandboxFixture!
    private var settings: SettingsService!
    private var service: TerminalService!

    override func setUpWithError() throws {
        try super.setUpWithError()
        defaultsFixture = try IsolatedDefaultsFixture(prefix: "TerminalBehaviorTests", testCase: self)
        sandboxFixture = try SandboxFixture(testCase: self)
        settings = SettingsService.testing(defaults: defaultsFixture.defaults)
        service = TerminalService()
    }

    override func tearDownWithError() throws {
        defaultsFixture.cleanup()
        settings = nil
        service = nil
        sandboxFixture = nil
        defaultsFixture = nil
        try super.tearDownWithError()
    }

    @MainActor
    func testTerminalOutputHasViewportWidthAfterOpeningAndResizing() throws {
        let controller = TerminalViewController(terminalService: TerminalService(),
            processFactory: { FakeTerminalProcess() }, accessPolicy: sandboxFixture.policy)
        let window = NSWindow(contentViewController: controller)
        defer { window.contentViewController = nil }
        let text = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? TerminalTextView }.first)
        window.setContentSize(NSSize(width: 640, height: 180))
        controller.view.layoutSubtreeIfNeeded()
        controller.receiveOutputForTesting("VISIBLE_OUTPUT\n")
        controller.flushOutputForTesting()
        for size in [NSSize(width: 640, height: 180), NSSize(width: 900, height: 250), NSSize(width: 400, height: 140)] {
            window.setContentSize(size)
            controller.view.layoutSubtreeIfNeeded()
            XCTAssertGreaterThan(text.frame.width, 100)
            XCTAssertEqual(text.frame.width, controller.view.bounds.width, accuracy: 1)
            XCTAssertGreaterThan(text.getTerminal().cols, 1)
            XCTAssertTrue(controller.terminalTextForTesting.contains("VISIBLE_OUTPUT"))
        }
    }

    func testTerminalRemainsDisabledByDefault() {
        let state = service.defaultVisibilityState(settings: settings)

        XCTAssertFalse(state.isExperimentEnabled)
        XCTAssertFalse(state.isVisibleByDefault)
        XCTAssertFalse(settings.isTerminalVisible)
    }

    func testExperimentalTerminalMustBeEnabledBeforeDefaultVisibilityCanBeEnabled() {
        settings.defaultTerminalVisible = true

        XCTAssertFalse(service.defaultVisibilityState(settings: settings).isVisibleByDefault)

        settings.experimentalTerminalEnabled = true
        settings.defaultTerminalVisible = true

        let reloadedSettings = SettingsService.testing(defaults: defaultsFixture.defaults)
        let state = service.defaultVisibilityState(settings: reloadedSettings)
        XCTAssertTrue(state.isExperimentEnabled)
        XCTAssertTrue(state.isVisibleByDefault)
    }

    func testFirstUseWarningAcknowledgementIsPersisted() {
        XCTAssertFalse(service.warningState(settings: settings, accessPolicy: sandboxFixture.policy).isAcknowledged)

        service.acknowledgeFirstUseWarning(settings: settings)

        let reloadedSettings = SettingsService.testing(defaults: defaultsFixture.defaults)
        XCTAssertTrue(service.warningState(settings: reloadedSettings, accessPolicy: sandboxFixture.policy).isAcknowledged)
    }

    func testFirstUseWarningAcknowledgementRequiresAcknowledgementResponse() {
        XCTAssertTrue(service.shouldAcknowledgeFirstUseWarning(response: 1000, acknowledgementResponse: 1000))
        XCTAssertFalse(service.shouldAcknowledgeFirstUseWarning(response: 1001, acknowledgementResponse: 1000))
    }

    func testWorkingDirectoryFollowsActivePaneWhenURLIsAllowed() {
        let workingDirectory = service.resolvedWorkingDirectory(
            activePaneURL: sandboxFixture.allowedDirectory,
            accessPolicy: sandboxFixture.policy
        )

        XCTAssertEqual(workingDirectory, sandboxFixture.allowedDirectory)
    }

    func testWorkingDirectoryFallsBackWhenActivePaneURLIsUnavailableOrDisallowed() {
        XCTAssertEqual(
            service.resolvedWorkingDirectory(activePaneURL: nil, accessPolicy: sandboxFixture.policy),
            sandboxFixture.root
        )

        XCTAssertEqual(
            service.resolvedWorkingDirectory(activePaneURL: sandboxFixture.externalDirectory, accessPolicy: sandboxFixture.policy),
            sandboxFixture.root
        )
    }

    func testWorkingDirectoryAllowsExternalPaneURLWhenSandboxRestrictionsAreDisabled() {
        let workingDirectory = service.resolvedWorkingDirectory(
            activePaneURL: sandboxFixture.externalDirectory,
            accessPolicy: sandboxFixture.unrestrictedPolicy
        )

        XCTAssertEqual(workingDirectory, sandboxFixture.externalDirectory)
    }

    func testFirstUseWarningDescribesAuthorizedLocationRisk() {
        let warning = service.warningState(settings: settings, accessPolicy: sandboxFixture.unrestrictedPolicy)

        XCTAssertFalse(warning.areSandboxRestrictionsEnabled)
        XCTAssertEqual(warning.messageText, "Beta Terminal warning".localized)
        XCTAssertTrue(warning.informativeText.localizedCaseInsensitiveContains("modify or delete files"))
        XCTAssertTrue(warning.informativeText.localizedCaseInsensitiveContains("any locations macOS has authorized for PulseFiles"))
    }

    @MainActor
    func testStopTerminatesPersistentSessionAndReportsTermination() {
        let process = FakeTerminalProcess()
        let controller = TerminalViewController(terminalService: TerminalService(), processFactory: { process }, accessPolicy: SandboxFileAccessPolicy.current)
        controller.isShellInteractionAllowedProvider = { true }
        controller.loadView()
        controller.viewDidLoad()

        controller.runCommandForTesting("cd /tmp")
        controller.runCommandForTesting("pwd")

        XCTAssertTrue(process.didRun)
        XCTAssertEqual(process.writes, ["cd /tmp\n", "pwd\n"])

        controller.stopRunningCommand()

        XCTAssertTrue(process.didTerminate)
        XCTAssertTrue(controller.terminalTextForTesting.contains("[terminated]"))
    }

    @MainActor
    func testDeferredTerminalStartKeepsInputUntilLaunchAndCanBeStopped() {
        let process = FakeTerminalProcess()
        process.deferStart = true
        let controller = TerminalViewController(terminalService: TerminalService(), processFactory: { process }, accessPolicy: sandboxFixture.policy)
        controller.isShellInteractionAllowedProvider = { true }
        controller.suggestedWorkingDirectory = sandboxFixture.allowedDirectory
        controller.loadViewIfNeeded()
        controller.runCommandForTesting("pwd")
        XCTAssertTrue(process.writes.isEmpty)
        process.finishStart()
        XCTAssertEqual(process.writes, ["pwd\n"])
        controller.stopRunningCommand()

        controller.runCommandForTesting("discard me")
        controller.stopRunningCommand()
        process.finishStart()
        XCTAssertTrue(process.didTerminate)
        XCTAssertEqual(process.writes, ["pwd\n"])
        XCTAssertFalse(controller.hasRunningAccessScopeForTesting)
    }

    @MainActor
    func testActivatingAcknowledgedTerminalStartsShellBeforeFirstKeystroke() {
        let process = FakeTerminalProcess()
        let controller = TerminalViewController(terminalService: TerminalService(), processFactory: { process }, accessPolicy: sandboxFixture.policy)
        controller.isShellInteractionAllowedProvider = { true }
        controller.isShellInteractionAllowedProvider = { true }
        controller.suggestedWorkingDirectory = sandboxFixture.allowedDirectory
        controller.loadView()
        controller.viewDidLoad()

        controller.startSessionIfAllowed()

        XCTAssertTrue(process.didRun)
        XCTAssertTrue(process.writes.isEmpty)
        XCTAssertEqual(process.currentDirectoryURL, sandboxFixture.allowedDirectory)
    }

    @MainActor
    func testMissingPermissionProviderCannotLaunchShell() {
        let process = FakeTerminalProcess()
        let controller = TerminalViewController(terminalService: TerminalService(), processFactory: { process }, accessPolicy: sandboxFixture.policy)
        controller.suggestedWorkingDirectory = sandboxFixture.allowedDirectory
        controller.loadView()
        controller.viewDidLoad()
        controller.startSessionIfAllowed()
        controller.runCommandForTesting("pwd")
        XCTAssertFalse(process.didRun)
        XCTAssertTrue(process.writes.isEmpty)
    }

    @MainActor
    func testRevokedPermissionStopsExistingShellAndRejectsInput() {
        let process = FakeTerminalProcess()
        let controller = TerminalViewController(terminalService: TerminalService(), processFactory: { process }, accessPolicy: sandboxFixture.policy)
        controller.isShellInteractionAllowedProvider = { true }
        controller.suggestedWorkingDirectory = sandboxFixture.allowedDirectory
        controller.loadView()
        controller.viewDidLoad()
        controller.runCommandForTesting("pwd")
        controller.isShellInteractionAllowedProvider = { false }
        controller.runCommandForTesting("touch forbidden")
        XCTAssertTrue(process.didTerminate)
        XCTAssertEqual(process.writes, ["pwd\n"])
        XCTAssertFalse(controller.hasRunningAccessScopeForTesting)
    }

    @MainActor
    func testNativeKeyboardSendsBackspaceAndArrowsExactlyOnce() {
        let text = TerminalTextView(frame: NSRect(x: 0, y: 0, width: 640, height: 180))
        text.terminalDelegate = text
        var sent = [Data]()
        text.onInput = { sent.append($0) }
        text.doCommand(by: #selector(NSResponder.deleteBackward(_:)))
        text.doCommand(by: #selector(NSResponder.moveLeft(_:)))
        text.doCommand(by: #selector(NSResponder.moveUp(_:)))
        text.insertText("x", replacementRange: NSRange(location: 0, length: 0))
        XCTAssertEqual(sent, [Data([0x7f]), Data("\u{1B}[D".utf8), Data("\u{1B}[A".utf8), Data("x".utf8)])
    }

    @MainActor
    func testShellRedrawErasesExistingCellsAcrossOutputChunks() {
        let controller = TerminalViewController(terminalService: TerminalService(),
            processFactory: { FakeTerminalProcess() }, accessPolicy: sandboxFixture.policy)
        controller.loadViewIfNeeded()
        controller.receiveOutputForTesting("\r\nPROMPT> abc")
        controller.flushOutputForTesting()
        controller.receiveOutputForTesting("\u{8} ")
        controller.flushOutputForTesting()
        controller.receiveOutputForTesting("\u{8}\r\u{1B}[")
        controller.flushOutputForTesting()
        controller.receiveOutputForTesting("KEDITED")
        controller.flushOutputForTesting()
        XCTAssertTrue(controller.terminalTextForTesting.contains("EDITED"))
        XCTAssertFalse(controller.terminalTextForTesting.contains("PROMPT> abc"))
    }

    @MainActor
    func testUTF8OutputCanBeSplitAcrossPTYReads() {
        let controller = TerminalViewController(terminalService: TerminalService(),
            processFactory: { FakeTerminalProcess() }, accessPolicy: sandboxFixture.policy)
        controller.loadViewIfNeeded()
        let bytes = Data("café".utf8)
        controller.receiveOutputDataForTesting(Data(bytes.dropLast()))
        controller.flushOutputForTesting()
        controller.receiveOutputDataForTesting(Data(bytes.suffix(1)))
        controller.flushOutputForTesting()
        XCTAssertTrue(controller.terminalTextForTesting.contains("café"))
        XCTAssertFalse(controller.terminalTextForTesting.contains("�"))
    }

    @MainActor
    func testStoppingFinishedTerminalSessionDoesNotReportTermination() {
        let process = FakeTerminalProcess()
        process.isRunning = false
        let controller = TerminalViewController(terminalService: TerminalService(), processFactory: { process }, accessPolicy: SandboxFileAccessPolicy.current)
        controller.isShellInteractionAllowedProvider = { true }
        controller.loadView()
        controller.viewDidLoad()

        controller.runCommandForTesting("echo done")
        controller.stopRunningCommand()

        XCTAssertFalse(process.didTerminate)
        XCTAssertFalse(controller.terminalTextForTesting.contains("[terminated]"))
    }

    @MainActor
    func testResetSessionStopsCommandAndClearsPriorTerminalOutput() {
        let process = FakeTerminalProcess()
        let controller = TerminalViewController(terminalService: TerminalService(), processFactory: { process }, accessPolicy: SandboxFileAccessPolicy.current)
        controller.isShellInteractionAllowedProvider = { true }
        controller.loadView()
        controller.viewDidLoad()

        controller.runCommandForTesting("sleep 10")
        controller.receiveOutputForTesting("previous command output\n")
        controller.resetSession()

        XCTAssertTrue(process.didTerminate)
        XCTAssertFalse(controller.terminalTextForTesting.contains("sleep 10"))
        XCTAssertFalse(controller.terminalTextForTesting.contains("previous command output"))
        XCTAssertFalse(controller.terminalTextForTesting.contains("[terminated]"))
        XCTAssertTrue(controller.terminalTextForTesting.contains("[terminal reset]"))
    }

    @MainActor
    func testTerminalCommandDoesNotLaunchBeforeFirstUseWarningAcknowledgement() {
        let process = FakeTerminalProcess()
        let controller = TerminalViewController(terminalService: TerminalService(), processFactory: { process }, accessPolicy: sandboxFixture.policy)
        controller.isShellInteractionAllowedProvider = { true }
        controller.isShellInteractionAllowedProvider = { false }
        controller.suggestedWorkingDirectory = sandboxFixture.allowedDirectory
        controller.loadView()
        controller.viewDidLoad()

        controller.runCommandForTesting("pwd")

        XCTAssertFalse(process.didRun)
        XCTAssertNil(process.currentDirectoryURL)
        XCTAssertTrue(controller.terminalTextForTesting.contains("Acknowledge the Beta Terminal warning"))
    }

    @MainActor
    func testTerminalCommandDoesNotLaunchWhenWorkingDirectoryIsDenied() {
        let process = FakeTerminalProcess()
        let controller = TerminalViewController(terminalService: TerminalService(), processFactory: { process }, accessPolicy: sandboxFixture.policy)
        controller.isShellInteractionAllowedProvider = { true }
        controller.suggestedWorkingDirectory = sandboxFixture.externalDirectory
        controller.loadView()
        controller.viewDidLoad()

        controller.runCommandForTesting("pwd")

        XCTAssertFalse(process.didRun)
        XCTAssertNil(process.currentDirectoryURL)
        XCTAssertTrue(controller.terminalTextForTesting.contains("working directory is not authorized"))
    }

    @MainActor
    func testTerminalCommandUsesGrantedWorkingDirectoryOutsideSandboxRoot() throws {
        let grantDefaults = try IsolatedDefaultsFixture(prefix: "TerminalBehaviorGrantTests", testCase: self)
        defer { grantDefaults.cleanup() }
        let grantService = FolderAccessGrantService(defaults: grantDefaults.defaults, resolver: TerminalBehaviorFakeBookmarkResolver(), startSecurityScopedAccess: { _ in true }, stopSecurityScopedAccess: { _ in })
        try grantService.grantAccess(to: sandboxFixture.externalDirectory)
        let policy = SandboxFileAccessPolicy(isEnabled: true, rootURL: sandboxFixture.root, grantService: grantService)
        let process = FakeTerminalProcess()
        let controller = TerminalViewController(terminalService: TerminalService(), processFactory: { process }, accessPolicy: policy)
        controller.isShellInteractionAllowedProvider = { true }
        let child = try sandboxFixture.temporaryDirectory.folder("External/Selected")
        let picker = AuthorizedFolderSelectionCoordinator(accessPolicy: policy, grantService: grantService)
        let selection = try picker.resolve(selectedURL: child, for: .init(prompt: "Choose", acceptsExistingAccessibleURL: false)).get()
        XCTAssertEqual(selection, child)
        controller.suggestedWorkingDirectory = selection
        controller.loadView()
        controller.viewDidLoad()

        controller.runCommandForTesting("pwd")

        XCTAssertTrue(process.didRun)
        XCTAssertEqual(process.currentDirectoryURL, child)
    }

    @MainActor
    func testHighVolumeOutputIsBoundedAndReturnsToPromptAfterCompletion() throws {
        let process = FakeTerminalProcess()
        let controller = TerminalViewController(terminalService: TerminalService(), processFactory: { process }, accessPolicy: sandboxFixture.policy)
        controller.isShellInteractionAllowedProvider = { true }
        controller.suggestedWorkingDirectory = sandboxFixture.allowedDirectory
        controller.loadView()
        controller.viewDidLoad()

        controller.runCommandForTesting("noisy-command")
        controller.receiveOutputForTesting(String(repeating: "output line\n", count: 30_000))
        XCTAssertLessThanOrEqual(controller.pendingOutputByteCountForTesting, TerminalViewController.maximumPendingOutputBytes)
        controller.flushOutputForTesting()
        process.complete()

        let completion = expectation(description: "terminal completion")
        DispatchQueue.main.async { completion.fulfill() }
        wait(for: [completion], timeout: 1)

        let text = controller.terminalTextForTesting
        let surface = try XCTUnwrap(controller.view.subviews.compactMap { $0 as? TerminalTextView }.first)
        let terminal = surface.getTerminal()
        XCTAssertLessThanOrEqual(text.filter { $0 == "\n" }.count, terminal.options.scrollback + terminal.rows + 2)
        XCTAssertTrue(text.contains("[Earlier terminal output truncated]"))
        XCTAssertTrue(text.contains("[shell exited]"))
    }

    @MainActor
    func testStoppingNoisyCommandClearsHandlersAndAccessScope() {
        let process = FakeTerminalProcess()
        let controller = TerminalViewController(terminalService: TerminalService(), processFactory: { process }, accessPolicy: sandboxFixture.policy)
        controller.isShellInteractionAllowedProvider = { true }
        controller.suggestedWorkingDirectory = sandboxFixture.allowedDirectory
        controller.loadView()
        controller.viewDidLoad()

        controller.runCommandForTesting("noisy-command")
        controller.receiveOutputForTesting(String(repeating: "output\n", count: 10_000))
        XCTAssertTrue(controller.hasRunningAccessScopeForTesting)

        controller.stopRunningCommand()

        XCTAssertNil(process.terminationHandler)
        XCTAssertFalse(controller.hasRunningAccessScopeForTesting)
    }
}

private struct TerminalBehaviorFakeBookmarkResolver: FolderAccessBookmarkResolving {
    func makeBookmarkData(for url: URL) throws -> Data {
        Data(url.standardizedFileURL.path.utf8)
    }

    func resolveBookmarkData(_ data: Data) throws -> (url: URL, isStale: Bool) {
        guard let path = String(data: data, encoding: .utf8) else {
            throw CocoaError(.fileReadCorruptFile)
        }
        return (URL(fileURLWithPath: path, isDirectory: true), false)
    }
}

private final class FakeTerminalProcess: TerminalProcess {
    var isRunning = true
    var terminationStatus: Int32 = 0
    var terminationReason: Process.TerminationReason = .exit
    var outputHandler: ((Data) -> Void)?
    var terminationHandler: ((TerminalProcess) -> Void)?

    private(set) var didRun = false
    private(set) var didTerminate = false
    private(set) var currentDirectoryURL: URL?
    private(set) var writes: [String] = []

    func configure(
        executableURL: URL,
        arguments: [String],
        environment: [String: String],
        currentDirectoryURL: URL,
    ) {
        self.currentDirectoryURL = currentDirectoryURL
    }

    var deferStart = false
    private var startCompletion: (@MainActor (Result<Void, Error>) -> Void)?
    @MainActor func start(completion: @escaping @MainActor (Result<Void, Error>) -> Void) {
        if deferStart { startCompletion = completion }
        else { completion(Result { try run() }) }
    }
    @MainActor func finishStart() {
        isRunning = true
        startCompletion?(.success(()))
        startCompletion = nil
    }
    func run() throws {
        didRun = true
    }

    func terminate() {
        didTerminate = true
        isRunning = false
    }

    func write(_ data: Data) {
        writes.append(String(decoding: data, as: UTF8.self))
    }

    func resize(columns: Int, rows: Int) {}

    func complete(status: Int32 = 0) {
        terminationStatus = status
        isRunning = false
        terminationHandler?(self)
    }
}
