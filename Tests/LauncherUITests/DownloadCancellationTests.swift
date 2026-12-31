import XCTest
import mhyCore
@testable import mhy

final class DownloadCancellationTests: XCTestCase {
    private actor Service {
        var items: [mhyService.LibraryItem] = []
        var cancellations: [String] = []
        var rejects = false

        func setItems(_ json: String, rejects: Bool = false) throws {
            items = try JSONDecoder().decode([mhyService.LibraryItem].self, from: Data(json.utf8))
            self.rejects = rejects
        }

        func stop(_ id: String) throws {
            try Task.checkCancellation()
            cancellations.append(id)
            if rejects { throw URLError(.notConnectedToInternet) }
        }

        nonisolated var job: mhyDownloads.ServiceDownload {
            .init(appID: "12", version: "1.0", read: { _ in await self.items }, cancel: { try await self.stop($0) })
        }
    }

    func testStopWhilePollingTargetsOnlyCurrentItem() async throws {
        let service = Service()
        let started = expectation(description: "first progress")
        let worker = Task {
            try await service.job.wait(shared: true, queue: {
                try await service.setItems("""
                [{"appId":"34","version":"1.0","id":"other","status":"downloading"},
                 {"appId":"12","version":"1.1","id":"newer","status":"downloading"},
                 {"appId":"12","version":"1.0","id":"previous","status":"canceled"},
                 {"appId":"12","version":"1.0","id":"current","status":"downloading","received":32}]
                """)
            }, progress: { _, value in if value?.received == 32 { started.fulfill() } })
        }
        await fulfillment(of: [started], timeout: 2)
        worker.cancel()
        worker.cancel()
        do { _ = try await worker.value; XCTFail("A stopped download must not export") }
        catch is CancellationError {}
        let stopped = await service.cancellations
        XCTAssertEqual(stopped, ["current"])
    }

    func testStopWhileSubmittingChecksForAnAcceptedJobAndReportsFailure() async throws {
        let service = Service()
        let queued = expectation(description: "accepted before client receives reply")
        let worker = Task {
            try await service.job.wait(shared: true, queue: {
                try await service.setItems("""
                [{"appId":"12","version":"1.0","id":"pending","status":"queued"}]
                """, rejects: true)
                queued.fulfill()
                try await Task.sleep(for: .seconds(30))
            }, progress: { _, _ in })
        }
        await fulfillment(of: [queued], timeout: 2)
        worker.cancel()
        do { _ = try await worker.value; XCTFail("Expected an unconfirmed stop") }
        catch is mhyDownloads.CancellationUnconfirmed {}
        let stopped = await service.cancellations
        XCTAssertEqual(stopped, ["pending"])
    }

    func testStopWhileSubmittingDoesNotMistakeAnOldCancellationForTheNewJob() async throws {
        let service = Service()
        let queued = expectation(description: "queue request in flight")
        let job = mhyDownloads.ServiceDownload(appID: "12", version: "1.0", read: { _ in
            let snapshot = await service.items
            if snapshot.first?.id == "old" {
                // First cancellation lookup still shows only the previous attempt.
                try await service.setItems(#"[{"appId":"12","version":"1.0","id":"new","status":"queued"}]"#)
            }
            return snapshot
        }, cancel: { try await service.stop($0) })
        let worker = Task {
            try await job.wait(shared: true, queue: {
                try await service.setItems(#"[{"appId":"12","version":"1.0","id":"old","status":"canceled"}]"#)
                queued.fulfill()
                try await Task.sleep(for: .seconds(30))
            }, progress: { _, _ in })
        }
        await fulfillment(of: [queued], timeout: 2)
        worker.cancel()
        do { _ = try await worker.value; XCTFail("A stopped download must not export") }
        catch is CancellationError {}
        let stopped = await service.cancellations
        XCTAssertEqual(stopped, ["new"])
    }

    func testExistingServiceJobIsNotTakenOver() async throws {
        let service = Service()
        try await service.setItems("""
        [{"appId":"12","version":"1.0","id":"existing","status":"downloading"}]
        """)
        do {
            _ = try await service.job.wait(shared: true, queue: { XCTFail("Duplicate queue request") }, progress: { _, _ in })
            XCTFail("Expected duplicate rejection")
        } catch { XCTAssertTrue(error.localizedDescription.contains("已有")) }
        let stopped = await service.cancellations
        XCTAssertTrue(stopped.isEmpty)
    }

    func testDelayedTaskMatchesVerifiedBundleWithoutStoreID() async throws {
        let service = Service()
        let job = mhyDownloads.ServiceDownload(appID: "12", version: "1.0", bundleID: "org.example.game", read: { _ in
            let snapshot = await service.items
            if snapshot.isEmpty {
                try await service.setItems(#"[{"id":"current","bundle":"org.example.game","version":"1.0","status":"done"}]"#)
            }
            return snapshot
        }, cancel: { _ in XCTFail("Unexpected cancellation") })
        var submissions = 0
        let id = try await job.wait(shared: false, queue: { submissions += 1 }, progress: { _, _ in })
        XCTAssertEqual(id, "current")
        XCTAssertEqual(submissions, 1)
    }

    func testUnmatchedTaskTimesOutWithoutTakingOverAnotherVersion() async throws {
        let service = Service()
        try await service.setItems("""
        [{"id":"conflict","appId":"34","bundle":"org.example.game","version":"1.0","status":"done"},
         {"id":"other","appId":"12","bundle":"org.example.other","version":"1.0","status":"done"},
         {"id":"older","bundle":"org.example.game","version":"0.9","status":"done"},
         {"id":"unknown","version":"1.0","status":"done"}]
        """)
        var job = service.job
        job.bundleID = "org.example.game"
        var submissions = 0
        do {
            _ = try await job.wait(shared: false, syncTimeout: .zero, queue: { submissions += 1 }, progress: { _, _ in })
            XCTFail("Another listing must not be exported")
        } catch { XCTAssertTrue(error.localizedDescription.contains("未列出 v1.0")) }
        XCTAssertEqual(submissions, 1)
        let stopped = await service.cancellations
        XCTAssertTrue(stopped.isEmpty)
    }

    func testMissingPackageRecoversFromQueuePollingAndExport() async throws {
        for stage in ["queue", "poll", "export"] {
            let service = Service()
            var attempts = 0
            var removed = [String]()
            let result = try await service.job.download(shared: false, queue: {
                attempts += 1
                if attempts == 1 {
                    let status = stage == "poll" ? "failed" : "done"
                    try await service.setItems("""
                    [{"appId":"34","version":"1.0","id":"other","status":"done"},
                     {"appId":"12","version":"1.1","id":"newer","status":"done"},
                     {"appId":"12","version":"1.0","id":"lost","status":"\(status)","error":"missing_package"}]
                    """)
                    if stage == "queue" { throw mhyService.ClientError.server("missing_package") }
                } else {
                    XCTAssertEqual(removed, ["lost"])
                    try await service.setItems(#"[{"appId":"12","version":"1.0","id":"fresh","status":"done"}]"#)
                }
            }, remove: { id in
                removed.append(id)
                try await service.setItems("[]")
            }, export: { id in
                if id == "lost" {
                    XCTAssertEqual(stage, "export")
                    throw mhyService.ClientError.server("missing_package")
                }
                return URL(fileURLWithPath: "/" + id + ".ipa")
            }, progress: { _, _ in })
            XCTAssertEqual(result.lastPathComponent, "fresh.ipa")
            XCTAssertEqual(attempts, 2)
            XCTAssertEqual(removed, ["lost"])
        }
    }

    func testMissingPackageRetryIsBoundedAndOtherErrorsDoNotPurge() async throws {
        for code in ["missing_package", "network_error"] {
            let service = Service()
            var attempts = 0
            var removed = [String]()
            do {
                _ = try await service.job.download(shared: false, queue: {
                    attempts += 1
                    try await service.setItems(#"[{"appId":"12","version":"1.0","id":"current","status":"done"}]"#)
                }, remove: { removed.append($0) }, export: { _ in
                    throw mhyService.ClientError.server(code)
                }, progress: { _, _ in })
                XCTFail("The export must not succeed")
            } catch {
                if code == "missing_package" {
                    XCTAssertTrue(error.localizedDescription.contains("再次丢失"))
                    XCTAssertEqual(attempts, 2)
                    XCTAssertEqual(removed, ["current"])
                } else {
                    XCTAssertEqual(error as? mhyService.ClientError, .server(code))
                    XCTAssertEqual(attempts, 1)
                    XCTAssertTrue(removed.isEmpty)
                }
            }
        }
    }

    func testMissingPackageDoesNotRemoveAReplacementDownload() async throws {
        let service = Service()
        try await service.setItems(#"[{"appId":"12","version":"1.0","id":"current","status":"done"}]"#)
        var attempts = 0
        do {
            _ = try await service.job.download(shared: false, queue: { attempts += 1 },
                remove: { _ in XCTFail("Must not delete an active download") }, export: { _ in
                    try await service.setItems(#"[{"appId":"12","version":"1.0","id":"current","status":"downloading"}]"#)
                    throw mhyService.ClientError.server("missing_package")
                }, progress: { _, _ in })
            XCTFail("The replacement must not be taken over")
        } catch { XCTAssertTrue(error.localizedDescription.contains("仍有下载任务")) }
        XCTAssertEqual(attempts, 1)
    }

    func testCancelDuringMissingPackageCleanupDoesNotRequeue() async throws {
        let service = Service()
        let worker = Task {
            try await service.job.download(shared: false, queue: {
                try await service.setItems(#"[{"appId":"12","version":"1.0","id":"lost","status":"failed","error":"missing_package"}]"#)
            }, remove: { _ in XCTFail("Canceled before deletion") }, export: { _ in
                XCTFail("Canceled before export")
                throw CancellationError()
            }, progress: { activity, _ in
                if activity == "清理失效安装包" { withUnsafeCurrentTask { $0?.cancel() } }
            })
        }
        do { _ = try await worker.value; XCTFail("The retry must be canceled") }
        catch is CancellationError {}
    }

    func testInstallAndCancellationAreNotCancellableDownloads() {
        for activity in ["准备下载", "检查已购记录", "正在提交任务", "等待任务同步", "等待传输", "下载中", "保存中", "清理失效安装包"] {
            XCTAssertTrue(mhyTaskProgress(activity).canCancelDownload, activity)
        }
        for activity in ["检查 IPA", "安装中", "正在取消"] {
            XCTAssertFalse(mhyTaskProgress(activity).canCancelDownload, activity)
        }
    }
}
