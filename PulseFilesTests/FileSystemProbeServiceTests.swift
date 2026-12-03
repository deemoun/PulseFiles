// Copyright (c) 2026 Dmitry Yarygin
// SPDX-License-Identifier: GPL-3.0-or-later

import XCTest
@testable import PulseFiles
@testable import PulseFilesCapabilities
@testable import PulseFilesPresentationSupport
@testable import PulseFilesServices

final class FileSystemProbeServiceTests: XCTestCase {
    func testDeadlineReturnsTimedOutWithoutWaitingForSlowFilesystem() async {
        let probe = FileSystemProbeService(
            existsOperation: { _ in Thread.sleep(forTimeInterval: 0.2); return true },
            directoryOperation: { _ in false },
            volumeOperation: { _ in nil }
        )

        let answer = await probe.exists(URL(fileURLWithPath: "/slow"), deadline: .milliseconds(10))
        XCTAssertEqual(answer, .timedOut)
    }

    func testVolumeIdentifierReportsDisappearedVolumeAsUnavailableIdentity() async {
        let probe = FileSystemProbeService(
            existsOperation: { _ in false },
            directoryOperation: { _ in false },
            volumeOperation: { _ in nil }
        )

        let answer = await probe.volumeIdentifier(URL(fileURLWithPath: "/Volumes/Ejected"), deadline: .milliseconds(50))
        XCTAssertEqual(answer, .value(nil))
    }

    func testAsyncRouterFallsBackWhenProbeCannotReachEjectedDirectory() async {
        let directory = URL(fileURLWithPath: "/Volumes/Ejected/Work", isDirectory: true)
        let change = VolumeChange(previous: [Volume(url: URL(fileURLWithPath: "/Volumes/Ejected", isDirectory: true), displayName: "Ejected", isRemovable: true, isLocal: true, isNetwork: false, isReadOnly: false)], current: [])

        let actions = await VolumeChangePaneRefreshRouter.actions(for: [directory], change: change) { _ in .unavailable }
        XCTAssertEqual(actions, [.revalidate])
    }

    func testNetworkVolumeTimeoutIsUncertainRatherThanMissing() async {
        let directory = URL(fileURLWithPath: "/Volumes/Network/Work", isDirectory: true)
        let root = URL(fileURLWithPath: "/Volumes/Network", isDirectory: true)
        let network = Volume(url: root, displayName: "Network", isRemovable: false, isLocal: false,
            isNetwork: true, isReadOnly: false)
        let change = VolumeChange(previous: [network], current: [network])

        let actions = await VolumeChangePaneRefreshRouter.actions(for: [directory], change: change) { _ in .timedOut }

        XCTAssertEqual(actions, [.revalidate])
    }

    @MainActor
    func testProbeCacheDoesNotPublishStaleResultAfterAnUnavailableAnswer() async {
        let probe = DelayedProbe()
        let cache = FileSystemProbeCache(probe: probe, deadline: .milliseconds(5))
        let url = URL(fileURLWithPath: "/Volumes/Slow", isDirectory: true)
        cache.requestDirectory(url)
        try? await Task.sleep(for: .milliseconds(25))
        XCTAssertNil(cache.directoryValue(for: url))
    }
}

private struct DelayedProbe: FileSystemProbing {
    func exists(_ url: URL, deadline: Duration) async -> FileSystemProbeAnswer<Bool> { .unavailable }
    func isDirectory(_ url: URL, deadline: Duration) async -> FileSystemProbeAnswer<Bool> {
        try? await Task.sleep(for: .milliseconds(50))
        return .value(true)
    }
    func volumeIdentifier(_ url: URL, deadline: Duration) async -> FileSystemProbeAnswer<String?> { .unavailable }
}

final class FileSystemOperationSchedulerTests: XCTestCase {
    func testCancellingRunningPaneLoadReachesEnumerationWorker() async throws {
        let scheduler = FileSystemOperationScheduler(configuration: .init(maximumConcurrentOperations: 1))
        let started = expectation(description: "Directory enumeration started")
        let work = Task {
            try await scheduler.submit(priority: .visiblePane) {
                started.fulfill()
                let deadline = ProcessInfo.processInfo.systemUptime + 2
                while ProcessInfo.processInfo.systemUptime < deadline {
                    try Task.checkCancellation()
                    Thread.sleep(forTimeInterval: 0.001)
                }
            }
        }
        await fulfillment(of: [started], timeout: 2)
        work.cancel()
        do {
            try await work.value
            XCTFail("The cancelled enumeration continued to its deadline")
        } catch is CancellationError {}
        let next = try await scheduler.submit(priority: .visiblePane) { 42 }
        XCTAssertEqual(next, 42)
    }

    func testInspectionConcurrencyIsBoundedIndependently() async {
        let scheduler = FileSystemOperationScheduler(configuration: .init(
            maximumConcurrentOperations: 3, maximumQueuedOperations: 4,
            maximumAbandonedOperations: 1, maximumConcurrentInspections: 1,
            maximumQueuedInspections: 2
        ))
        let gate = DispatchSemaphore(value: 0)
        let active = LockedCounter()
        let first = Task { try? await scheduler.submitInspection { _ in active.increment(); gate.wait(); return 1 } }
        while active.value == 0 { await Task.yield() }
        let second = Task { try? await scheduler.submitInspection { _ in active.increment(); return 2 } }
        try? await Task.sleep(for: .milliseconds(20))
        XCTAssertEqual(active.value, 1)
        gate.signal()
        _ = await first.value
        _ = await second.value
        XCTAssertEqual(active.value, 2)
    }

    func testInspectionQueueHasItsOwnSaturationLimit() async {
        let scheduler = FileSystemOperationScheduler(configuration: .init(
            maximumConcurrentOperations: 2, maximumQueuedOperations: 8,
            maximumAbandonedOperations: 1, maximumConcurrentInspections: 1,
            maximumQueuedInspections: 1
        ))
        let gate = DispatchSemaphore(value: 0)
        let first = Task { try? await scheduler.submitInspection { _ in gate.wait(); return 1 } }
        try? await Task.sleep(for: .milliseconds(10))
        let queued = Task { try? await scheduler.submitInspection { _ in 2 } }
        try? await Task.sleep(for: .milliseconds(10))
        do {
            _ = try await scheduler.submitInspection { _ in 3 }
            XCTFail("Expected inspection queue saturation")
        } catch let rejection as FileSystemOperationScheduler.Rejection {
            XCTAssertEqual(rejection, .inspectionQueueFull)
        } catch { XCTFail("Unexpected error: \(error)") }
        gate.signal()
        _ = await first.value
        _ = await queued.value
    }

    func testRepeatedTimedOutProbesStopStartingAfterAbandonedLimit() async {
        let scheduler = FileSystemOperationScheduler(configuration: .init(maximumConcurrentOperations: 2, maximumQueuedOperations: 4, maximumAbandonedOperations: 2))
        let probe = FileSystemProbeService(
            existsOperation: { _ in Thread.sleep(forTimeInterval: 0.2); return true },
            directoryOperation: { _ in false },
            volumeOperation: { _ in nil },
            scheduler: scheduler
        )

        async let first = probe.exists(URL(fileURLWithPath: "/slow-1"), deadline: .milliseconds(5))
        async let second = probe.exists(URL(fileURLWithPath: "/slow-2"), deadline: .milliseconds(5))
        let firstAnswer = await first
        let secondAnswer = await second
        XCTAssertEqual(firstAnswer, .timedOut)
        XCTAssertEqual(secondAnswer, .timedOut)
        try? await Task.sleep(for: .milliseconds(10))

        let thirdAnswer = await probe.exists(URL(fileURLWithPath: "/slow-3"), deadline: .milliseconds(50))
        let statistics = await scheduler.statistics()
        XCTAssertEqual(thirdAnswer, .unavailable)
        XCTAssertEqual(statistics.abandoned, 2)
    }

    func testCancellationRemovesQueuedWorkWithoutStartingIt() async {
        let scheduler = FileSystemOperationScheduler(configuration: .init(maximumConcurrentOperations: 1, maximumQueuedOperations: 2, maximumAbandonedOperations: 1))
        let started = LockedCounter()
        let blocker = Task {
            try? await scheduler.submit(priority: .visiblePane) {
                started.increment()
                Thread.sleep(forTimeInterval: 0.15)
                return true
            }
        }
        while started.value == 0 { await Task.yield() }
        let queued = Task {
            try await scheduler.submit(priority: .visiblePane) {
                started.increment()
                return true
            }
        }
        while await scheduler.statistics().queued == 0 { await Task.yield() }
        queued.cancel()
        _ = await queued.result
        _ = await blocker.result
        XCTAssertEqual(started.value, 1)
        let statistics = await scheduler.statistics()
        XCTAssertEqual(statistics.staleOperations, 1)
    }

    func testQueueSaturationAndRecoveryAfterBlockedOperationCompletes() async {
        let scheduler = FileSystemOperationScheduler(configuration: .init(maximumConcurrentOperations: 1, maximumQueuedOperations: 1, maximumAbandonedOperations: 1))
        let gate = DispatchSemaphore(value: 0)
        let blocker = Task { try? await scheduler.submit(priority: .visiblePane) { gate.wait(); return 1 } }
        try? await Task.sleep(for: .milliseconds(10))
        let queued = Task { try? await scheduler.submit(priority: .probe) { 2 } }
        try? await Task.sleep(for: .milliseconds(10))
        do {
            _ = try await scheduler.submit(priority: .probe) { 3 }
            XCTFail("Expected saturated scheduler queue")
        } catch let rejection as FileSystemOperationScheduler.Rejection {
            XCTAssertEqual(rejection, .queueFull)
        } catch { XCTFail("Unexpected error: \(error)") }

        gate.signal()
        _ = await blocker.value
        let queuedValue = await queued.value
        let recoveredValue = try? await scheduler.submit(priority: .visiblePane) { 4 }
        XCTAssertEqual(queuedValue, 2)
        XCTAssertEqual(recoveredValue, 4)
    }
}

private final class LockedCounter: @unchecked Sendable {
    private let lock = NSLock()
    private var storage = 0
    var value: Int { lock.lock(); defer { lock.unlock() }; return storage }
    func increment() { lock.lock(); storage += 1; lock.unlock() }
}
