import XCTest
@testable import MirrorJournal

@MainActor final class WorkflowExecutionTests: XCTestCase {
    func testConcurrentStartupJoinsOneInitialization() async {
        let execution = WorkflowExecution()
        var resume: CheckedContinuation<Void, Never>?
        var count = 0
        let first = Task { await execution.initialize { count += 1; await withCheckedContinuation { resume = $0 }; return true } }
        while resume == nil { await Task.yield() }
        let second = Task { await execution.initialize { count += 100; return true } }
        await Task.yield()
        XCTAssertEqual(count, 1)
        resume?.resume()
        await first.value; await second.value
        await execution.initialize { count += 100; return true }
        XCTAssertEqual(count, 1)
    }

    func testFailedBackgroundAuthorityCanRetryOnForeground() async {
        let execution = WorkflowExecution()
        var attempts = 0
        await execution.initialize { attempts += 1; return false }
        await execution.initialize { attempts += 1; return true }
        await execution.initialize { attempts += 100; return true }
        XCTAssertEqual(attempts, 2)
    }

    func testExpiredInitializationDoesNotKeepRunningWithoutWaiters() async {
        let execution = WorkflowExecution()
        var started = false, cancelled = false
        let caller = Task {
            await execution.initialize {
                started = true
                do { try await Task.sleep(for: .seconds(100)) }
                catch { cancelled = true }
                return !Task.isCancelled
            }
        }
        while !started { await Task.yield() }
        caller.cancel(); await caller.value
        while !cancelled { await Task.yield() }
        var retried = false
        await execution.initialize { retried = true; return true }
        XCTAssertTrue(retried)
    }

    func testPreviewAndSyntheticModesRemainDistinct() {
        let preview = JournalRuntimeMode(environment: ["JOURNAL_LOCK_SCREEN_PREVIEW": "1"])
        XCTAssertTrue(preview.isPreview); XCTAssertFalse(preview.isSynthetic)
        let synthetic = JournalRuntimeMode(environment: ["JOURNAL_UI_TEST_ID": "fixture"])
        XCTAssertFalse(synthetic.isPreview); XCTAssertTrue(synthetic.isSynthetic)
    }

    func testCancellingOneInitializationWaiterKeepsTheOther() async {
        let execution = WorkflowExecution()
        var resume: CheckedContinuation<Void, Never>?
        var calls = 0, secondFinished = false
        let first = Task { await execution.initialize {
            calls += 1; await withCheckedContinuation { resume = $0 }; return !Task.isCancelled
        } }
        while resume == nil { await Task.yield() }
        let second = Task { await execution.initialize { calls += 100; return true }; secondFinished = true }
        // Give the second task an opportunity to register its waiter.
        for _ in 0..<10 { await Task.yield() }
        first.cancel(); await first.value
        XCTAssertFalse(secondFinished)
        resume?.resume(); await second.value
        XCTAssertEqual(calls, 1)
        await execution.initialize { calls += 100; return true }
        XCTAssertEqual(calls, 1)
    }

    func testLateCancelledInitializationCannotCompleteReplacement() async {
        let execution = WorkflowExecution()
        var oldResume: CheckedContinuation<Void, Never>?
        var newResume: CheckedContinuation<Void, Never>?
        var replacementFinished = false
        let old = Task { await execution.initialize {
            await withCheckedContinuation { oldResume = $0 }; return true
        } }
        while oldResume == nil { await Task.yield() }
        old.cancel(); await old.value
        let replacement = Task { await execution.initialize {
            await withCheckedContinuation { newResume = $0 }; return true
        }; replacementFinished = true }
        while newResume == nil { await Task.yield() }
        oldResume?.resume()
        for _ in 0..<10 { await Task.yield() }
        XCTAssertFalse(replacementFinished)
        newResume?.resume(); await replacement.value
        XCTAssertTrue(replacementFinished)
    }

    func testBackgroundAndForegroundCannotRunMaintenanceConcurrently() async {
        let execution = WorkflowExecution()
        var resume: CheckedContinuation<Void, Never>?
        var calls = 0
        let foreground = Task { await execution.perform { calls += 1; await withCheckedContinuation { resume = $0 } } }
        while resume == nil { await Task.yield() }
        await execution.perform { calls += 100 }
        XCTAssertEqual(calls, 1)
        resume?.resume(); await foreground.value
        await execution.perform { calls += 1 }
        XCTAssertEqual(calls, 2)
    }

    func testCancelledCallerCannotStartAndCancelledPassReleasesAdmission() async {
        let execution = WorkflowExecution()
        var resume: CheckedContinuation<Void, Never>?
        var calls = 0
        let task = Task {
            await execution.perform {
                calls += 1
                await withCheckedContinuation { resume = $0 }
            }
            await execution.perform { calls += 100 }
        }
        while resume == nil { await Task.yield() }
        task.cancel(); resume?.resume(); await task.value
        XCTAssertEqual(calls, 1)
        await execution.perform { calls += 1 }
        XCTAssertEqual(calls, 2)
    }
    #if DEBUG && targetEnvironment(simulator)
    func testMalformedUITestMarkerCannotFallThroughToTheRealJournalStore() throws {
        let key = "JOURNAL_UI_TEST_ID", previous = ProcessInfo.processInfo.environment["JOURNAL_UI_TEST_ID"]
        defer { if let previous { setenv(key, previous, 1) } else { unsetenv(key) } }
        setenv(key, "invalid-test-id", 1)
        XCTAssertNil(JournalUITestFixture.id)
        XCTAssertThrowsError(try JournalUITestFixture.makeContainer(accountAccess: SupabaseBackup()))
    }
    #endif

}
