import CoreServices
import Foundation
import Testing
@testable import PerglassesCore

@Suite("Forge Stage 2 Regression Tests (Core)")
struct ForgeRegressionTests {
    // MARK: - P0-2: BoundedSubprocessRunner >64 KB concurrent stdout + stderr drain & timeout

    @Test("BoundedSubprocessRunner drains >64 KB stdout and stderr concurrently without deadlocking")
    func boundedSubprocessDrainsLargeStdoutAndStderrWithoutDeadlock() {
        let python = ["/usr/bin/python3", "/opt/homebrew/bin/python3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let python else { return }

        let script = """
        import sys
        sys.stdout.buffer.write(b"A" * 262144)
        sys.stdout.buffer.flush()
        sys.stderr.buffer.write(b"B" * 131072)
        sys.stderr.buffer.flush()
        """
        let started = Date()
        let result = BoundedSubprocessRunner.run(
            executablePath: python,
            arguments: ["-c", script],
            timeoutSeconds: 5.0
        )
        let elapsed = Date().timeIntervalSince(started)

        #expect(result.succeeded)
        #expect(!result.timedOut)
        #expect(!result.launchFailed)
        #expect(result.exitStatus == 0)
        #expect(result.stdout.count == 262_144)
        #expect(result.stderr.count == 131_072)
        #expect(elapsed < 4.0)
    }

    @Test("BoundedSubprocessRunner terminates hung subprocess cleanly within timeout budget")
    func boundedSubprocessEnforcesTimeout() {
        let started = Date()
        let result = BoundedSubprocessRunner.run(
            executablePath: "/bin/sleep",
            arguments: ["10"],
            timeoutSeconds: 0.15
        )
        let elapsed = Date().timeIntervalSince(started)

        #expect(result.timedOut)
        #expect(!result.succeeded)
        #expect(elapsed < 2.0)
    }

    @Test("BoundedSubprocessRunner preserves valid UTF-8 prefix when byte cap slices a multi-byte character")
    func boundedSubprocessTruncationPreservesUTF8Prefix() {
        let python = ["/usr/bin/python3", "/opt/homebrew/bin/python3"]
            .first { FileManager.default.isExecutableFile(atPath: $0) }
        guard let python else { return }

        // Each CJK char is 3 UTF-8 bytes; cap at 10 bytes so the cap cuts right inside the 4th char.
        let result = BoundedSubprocessRunner.run(
            executablePath: python,
            arguments: ["-c", "import sys; sys.stdout.buffer.write(('你好世界测试' * 20).encode('utf-8'))"],
            timeoutSeconds: 3.0,
            maxOutputBytes: 10
        )

        #expect(result.succeeded)
        #expect(result.stdoutTruncated)
        #expect(result.stdout.count == 10)
        #expect(result.stdoutString == "你好世")
    }

    // MARK: - P0-3: MDQuery QueryLifecycleBox lock-free synchronous callback reentrancy

    @Test("QueryLifecycleBox does not deadlock when notifications fire synchronously during MDQueryExecute")
    func mdQueryLifecycleBoxAllowsSynchronousReentrantCallbacks() async {
        guard let query = MDQueryCreate(
            kCFAllocatorDefault,
            "kMDItemFSName == \"nonexistent-perglasses-probe-xyz\"" as CFString,
            nil,
            nil
        ) else {
            Issue.record("MDQueryCreate returned nil")
            return
        }

        let box = SpotlightMetadataBridge.QueryLifecycleBox()
        let items: [SpotlightMetadataBridge.RawSpotlightItem] = await withCheckedContinuation { continuation in
            box.start(
                query: query,
                maxCount: 10,
                timeoutMs: 1000,
                continuation: continuation,
                execute: { q in
                    // Fire both Progress and DidFinish notifications synchronously ON THE CALLING THREAD
                    // inside `execute`. Previously this deadlocked on the non-recursive `NSLock`.
                    NotificationCenter.default.post(
                        name: Notification.Name(rawValue: kMDQueryProgressNotification as String),
                        object: q
                    )
                    NotificationCenter.default.post(
                        name: Notification.Name(rawValue: kMDQueryDidFinishNotification as String),
                        object: q
                    )
                    return true
                }
            )
        }
        #expect(items.isEmpty)
    }

    @Test("QueryLifecycleBox resumes cleanly when cancelled before start")
    func mdQueryLifecycleBoxPreStartCancelDoesNotLeakContinuation() async {
        guard let query = MDQueryCreate(
            kCFAllocatorDefault,
            "kMDItemFSName == \"nonexistent-perglasses-probe-cancel\"" as CFString,
            nil,
            nil
        ) else {
            Issue.record("MDQueryCreate returned nil")
            return
        }

        let box = SpotlightMetadataBridge.QueryLifecycleBox()
        box.cancel()
        // Allow queued cancel to transition `finished = true` before start.
        try? await Task.sleep(for: .milliseconds(30))

        let items: [SpotlightMetadataBridge.RawSpotlightItem] = await withCheckedContinuation { continuation in
            box.start(
                query: query,
                maxCount: 10,
                timeoutMs: 500,
                continuation: continuation,
                execute: { _ in
                    Issue.record("execute should not run after pre-start cancel")
                    return false
                }
            )
        }
        #expect(items.isEmpty)
    }

    @Test("QueryLifecycleBox handles concurrent cancellation during execute without leaking an unmanaged query")
    func mdQueryLifecycleBoxHandlesCancelDuringExecuteWindow() async {
        guard let query = MDQueryCreate(
            kCFAllocatorDefault,
            "kMDItemFSName == \"nonexistent-perglasses-probe-race\"" as CFString,
            nil,
            nil
        ) else {
            Issue.record("MDQueryCreate returned nil")
            return
        }

        let box = SpotlightMetadataBridge.QueryLifecycleBox()
        let items: [SpotlightMetadataBridge.RawSpotlightItem] = await withCheckedContinuation { continuation in
            box.start(
                query: query,
                maxCount: 10,
                timeoutMs: 1000,
                continuation: continuation,
                execute: { _ in
                    // Cancel arrives while `start` is in the starting/execute window before returning.
                    box.cancel()
                    return true
                }
            )
        }
        #expect(items.isEmpty)
    }

    // MARK: - P1-2: Cached Mounted Volumes

    @Test("SpotlightMetadataBridge caches mounted external volumes and supports cache invalidation")
    func spotlightMountedVolumeCacheWorks() {
        SpotlightMetadataBridge.invalidateMountedVolumeCache()
        let parsed = QueryFilterParser.parse("readme")
        let first = SpotlightMetadataBridge.searchScopes(for: parsed)
        let second = SpotlightMetadataBridge.searchScopes(for: parsed)
        #expect(!first.isEmpty)
        #expect(first == second)
    }

    // MARK: - Stage 2 #1: Unified MultilingualSearchNormalizer.score

    @Test("MultilingualSearchNormalizer.score handles exact, prefix, Pinyin, and Hangul Choseong")
    func unifiedMultilingualScoreCoversMajorScripts() {
        let wechatKeys = MultilingualSearchNormalizer.combinedSearchKeys(primaryName: "微信", aliases: ["WeChat"])
        let kakaoKeys = MultilingualSearchNormalizer.combinedSearchKeys(primaryName: "카카오톡", aliases: ["KakaoTalk"])

        let pinyinScore = MultilingualSearchNormalizer.score(
            query: MultilingualSearchNormalizer.prepareQuery("weixin"),
            keys: wechatKeys
        )
        let initialsScore = MultilingualSearchNormalizer.score(
            query: MultilingualSearchNormalizer.prepareQuery("wx"),
            keys: wechatKeys
        )
        let choseongScore = MultilingualSearchNormalizer.score(
            query: MultilingualSearchNormalizer.prepareQuery("ㅋㅋㅇㅌ"),
            keys: kakaoKeys
        )
        let missScore = MultilingualSearchNormalizer.score(
            query: MultilingualSearchNormalizer.prepareQuery("zzzznomatch"),
            keys: wechatKeys
        )

        #expect((pinyinScore ?? 0) >= 90)
        #expect((initialsScore ?? 0) >= 84)
        #expect((choseongScore ?? 0) >= 100)
        #expect(missScore == nil)
    }
}
