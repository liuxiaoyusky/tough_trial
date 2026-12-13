import AVFoundation
import Foundation
import Speech
import ToughTrialV2Core
import XCTest
#if os(macOS)
@testable import ToughTrialMac
#else
@testable import ToughTrial
#endif

@MainActor
final class V2TranscriptionTests: XCTestCase {
    func testOwnedJobCompletesPersistsAndRejectsDuplicateStart() async throws {
        let root = try directory()
        let store = V2TranscriptionStore(directory: root)
        let record = V2TranscriptionRecord(title: "任务", source: .audio, mediaFileName: "fixture.wav",
            status: .complete, transcript: "原稿")
        try store.update(record)
        var executions = 0
        store.runJob(record.id, kind: .summary) {
            executions += 1
            await Task.yield()
            var changed = try XCTUnwrap(store.record(record.id)); changed.summary = "已完成"
            try store.update(changed)
        }
        store.runJob(record.id, kind: .refinement) { executions += 100 }
        let task = try XCTUnwrap(store.jobTasks[record.id])
        XCTAssertEqual(store.jobs[record.id]?.kind, .summary)
        await task.value
        XCTAssertEqual(executions, 1)
        XCTAssertNil(store.jobs[record.id]); XCTAssertNil(store.backgroundTasks[record.id])
        XCTAssertEqual(try V2TranscriptionStore.readRecords(directory: root).first?.summary, "已完成")
        XCTAssertEqual(store.record(record.id)?.transcript, "原稿")
    }

    func testOwnedJobExpirationCancellationDeletionAndStopKeepOriginal() async throws {
        for mode in ["expire", "cancel", "delete", "stop"] {
            let store = V2TranscriptionStore(directory: try directory())
            var record = V2TranscriptionRecord(title: "任务", source: .audio, mediaFileName: "fixture.wav",
                status: .complete, transcript: "原稿", summary: "旧摘要")
            record.readableBlocks = [.init(text: "旧整理稿")]
            try store.update(record)
            store.runJob(record.id, kind: .refinement) {
                try await V2TranscriptionProcessor.refine(record, store: store, transform: { _ in
                    try await Task.sleep(for: .seconds(10)); return "不应写入"
                })
            }
            let task = try XCTUnwrap(store.jobTasks[record.id])
            await Task.yield()
            switch mode {
            case "expire": store.cancelJob(record.id, systemExpired: true)
            case "delete": try store.delete(record.id)
            case "stop": store.cancelAllJobs()
            default: store.cancelJob(record.id)
            }
            await task.value
            XCTAssertNil(store.jobs[record.id]); XCTAssertNil(store.backgroundTasks[record.id])
            if mode == "delete" { XCTAssertNil(store.record(record.id)) }
            else {
                XCTAssertEqual(store.record(record.id)?.transcript, "原稿")
                XCTAssertEqual(store.record(record.id)?.summary, "旧摘要")
                XCTAssertEqual(store.record(record.id)?.readableBlocks, record.readableBlocks)
            }
            if mode == "expire" { XCTAssertTrue(store.jobIssues[record.id]?.contains("系统已暂停") == true) }
        }
    }

    func testOwnedJobFailureCanRetryAndClearSavedError() async throws {
        let store = V2TranscriptionStore(directory: try directory())
        let record = V2TranscriptionRecord(title: "任务", source: .audio, mediaFileName: "fixture.wav",
            status: .complete, transcript: "原稿", summary: "旧摘要")
        try store.update(record)
        store.runJob(record.id, kind: .summary) { throw V2TranscriptionProcessingError.noAI }
        await store.jobTasks[record.id]?.value
        XCTAssertNotNil(store.record(record.id)?.errorMessage)
        XCTAssertEqual(store.record(record.id)?.summary, "旧摘要")
        store.runJob(record.id, kind: .summary) {
            var current = try XCTUnwrap(store.record(record.id)); current.summary = "重试成功"
            try store.update(current)
        }
        await store.jobTasks[record.id]?.value
        XCTAssertNil(store.record(record.id)?.errorMessage)
        XCTAssertNil(store.jobIssues[record.id])
        XCTAssertEqual(store.record(record.id)?.summary, "重试成功")
    }

    func testPersonalRecordingRefinementWhenExplicitlySelected() async throws {
        guard let value = ProcessInfo.processInfo.environment["TOUGH_TRIAL_TRANSCRIPTION_RECORD_ID"],
              let id = UUID(uuidString: value) else { throw XCTSkip("Requires explicit personal-device record selection") }
        let store = V2TranscriptionStore()
        let original = try XCTUnwrap(store.record(id))
        XCTAssertEqual(original.status, .complete)
        try await V2TranscriptionProcessor.refine(original, store: store)
        let saved = try XCTUnwrap(V2TranscriptionStore().record(id))
        XCTAssertEqual(saved.transcript, original.transcript)
        XCTAssertEqual(saved.segments, original.segments)
        XCTAssertEqual(saved.summary, original.summary)
        XCTAssertFalse(try XCTUnwrap(saved.readableBlocks).isEmpty)
        XCTAssertEqual(saved.readableBlocks?.map(\.start), V2TranscriptionReading.sourceBlocks(original).map(\.start))
    }

    func testReadingKeepsOriginalAndExactTimeRangesAcrossReload() async throws {
        let root = try directory()
        let store = V2TranscriptionStore(directory: root)
        var record = V2TranscriptionRecord(title: "测试", source: .audio, mediaFileName: "fixture.wav",
            provider: .funASR, status: .complete,
            segments: [.init(start: 300, end: 600, text: "嗯明天十点开会开会")],
            transcript: "嗯明天十点开会开会", summary: "原摘要")
        try store.update(record)
        try await V2TranscriptionProcessor.refine(record, store: store, transform: { prompt in
            XCTAssertTrue(prompt.contains("不总结"))
            return "明天十点开会。"
        })
        let saved = try XCTUnwrap(V2TranscriptionStore(directory: root).record(record.id))
        XCTAssertEqual(saved.transcript, record.transcript)
        XCTAssertEqual(saved.summary, "原摘要")
        XCTAssertEqual(saved.segments, record.segments)
        XCTAssertEqual(saved.readableBlocks, [.init(text: "明天十点开会。", start: 300, end: 600)])
        record = saved
        record.transcript = "手工修正的原稿"
        try store.update(record)
        XCTAssertNil(store.record(record.id)?.readableBlocks)
    }

    func testReadingFailureAndConcurrentEditDoNotReplacePriorReading() async throws {
        let store = V2TranscriptionStore(directory: try directory())
        var record = V2TranscriptionRecord(title: "测试", source: .audio, mediaFileName: "fixture.wav",
            status: .complete, transcript: "原稿")
        record.readableBlocks = [.init(text: "之前的整理稿")]
        try store.update(record)
        do {
            try await V2TranscriptionProcessor.refine(record, store: store, transform: { _ in "  " })
            XCTFail("Empty output must not be saved")
        } catch { }
        XCTAssertEqual(store.record(record.id)?.readableBlocks, record.readableBlocks)
        try await V2TranscriptionProcessor.refine(record, store: store, transform: { _ in
            var changed = record
            changed.transcript = "期间修改"
            try store.update(changed)
            return "过期结果"
        })
        XCTAssertEqual(store.record(record.id)?.transcript, "期间修改")
        XCTAssertNil(store.record(record.id)?.readableBlocks)
    }

    func testCancelledReadingAndDeletedRecordAreNotSaved() async throws {
        let store = V2TranscriptionStore(directory: try directory())
        let record = V2TranscriptionRecord(title: "测试", source: .audio, mediaFileName: "fixture.wav",
            status: .complete, transcript: "没有时间信息的原稿")
        try store.update(record)
        let task = Task {
            try await V2TranscriptionProcessor.refine(record, store: store, transform: { _ in
                withUnsafeCurrentTask { $0?.cancel() }
                return "不应保存"
            })
        }
        do { try await task.value; XCTFail("Cancellation must throw") } catch is CancellationError { }
        XCTAssertNil(store.record(record.id)?.readableBlocks)
        try await V2TranscriptionProcessor.refine(record, store: store, transform: { _ in
            try store.delete(record.id)
            return "不应重建已删除记录"
        })
        XCTAssertNil(store.record(record.id))
    }

    func testLegacyReadingDoesNotInventTimestampsAndBoundsParagraphHeight() throws {
        let record = V2TranscriptionRecord(title: "旧记录", source: .audio, mediaFileName: "fixture.wav",
            transcript: String(repeating: "没有标点的中文", count: 1_000))
        let blocks = V2TranscriptionReading.sourceBlocks(record)
        XCTAssertEqual(blocks.map(\.text).joined(), record.transcript)
        XCTAssertTrue(blocks.allSatisfy { $0.start == nil && $0.end == nil && $0.text.count <= 3_000 })
        let paragraphs = V2TranscriptionReading.paragraphs(record.transcript)
        XCTAssertTrue(paragraphs.allSatisfy { $0.count <= 600 })
        XCTAssertEqual(paragraphs.joined(), record.transcript)
        var legacy = try XCTUnwrap(JSONSerialization.jsonObject(with: JSONEncoder().encode(record)) as? [String: Any])
        legacy.removeValue(forKey: "readableBlocks")
        let decoded = try JSONDecoder().decode(V2TranscriptionRecord.self, from: JSONSerialization.data(withJSONObject: legacy))
        XCTAssertNil(decoded.readableBlocks)
        XCTAssertEqual(V2TranscriptionReading.time(3_661), "1:01:01")
        XCTAssertEqual(V2TranscriptionReading.time(.infinity), "--:--")
    }

    private func directory() throws -> URL {
        let url = FileManager.default.temporaryDirectory.appendingPathComponent("transcription-test-\(UUID())")
        try FileManager.default.createDirectory(at: url, withIntermediateDirectories: true)
        addTeardownBlock { try? FileManager.default.removeItem(at: url) }
        return url
    }

    private func audio(in directory: URL, seconds: Double = 2,
                       sampleRate: Double = 48_000, channels: AVAudioChannelCount = 2) throws -> URL {
        let url = directory.appendingPathComponent("test.wav")
        let format = try XCTUnwrap(AVAudioFormat(standardFormatWithSampleRate: sampleRate, channels: channels))
        let file = try AVAudioFile(forWriting: url, settings: format.settings)
        let frames = AVAudioFrameCount(seconds * sampleRate)
        let buffer = try XCTUnwrap(AVAudioPCMBuffer(pcmFormat: format, frameCapacity: frames))
        buffer.frameLength = frames
        let samples = try XCTUnwrap(buffer.floatChannelData)
        for channel in 0..<Int(channels) {
            for frame in 0..<Int(frames) { samples[channel][frame] = Float(sin(Double(frame) * 440 * 2 * .pi / sampleRate)) * 0.25 }
        }
        try file.write(from: buffer)
        return url
    }

    func testStereoFileProducesNonemptyMonoPCMAndResumesAtCheckpoint() async throws {
        let url = try audio(in: directory())
        let reader = try V2TranscriptionPCMReader(url: url, maximumBytes: 32_000)
        let firstData = try await reader.next()
        let secondData = try await reader.next()
        let first = try XCTUnwrap(firstData)
        let second = try XCTUnwrap(secondData)
        let remaining = try await reader.next()
        XCTAssertEqual(first.count, 32_000)
        XCTAssertEqual(second.count, 32_000)
        XCTAssertNil(remaining)
        XCTAssertTrue(first.contains { $0 != 0 })
        let resumed = try V2TranscriptionPCMReader(url: url, startingAt: 1, maximumBytes: 32_000)
        let tailData = try await resumed.next()
        let tail = try XCTUnwrap(tailData)
        XCTAssertEqual(tail.count, 32_000)
        let duration = await resumed.duration
        XCTAssertEqual(duration, 2, accuracy: 0.001)
    }

    func testCloudSecondChunkFailureKeepsFirstAndRetrySendsOnlyRemainder() async throws {
        let root = try directory()
        let store = V2TranscriptionStore(directory: root.appendingPathComponent("library"))
        let imported = try await store.importMedia(from: audio(in: root), source: .audio)
        var calls = 0
        do {
            try await V2TranscriptionProcessor.transcribeFunASR(imported, audioURL: store.mediaURL(for: imported),
                store: store, key: "synthetic-test", maximumBytes: 32_000, transcribeChunk: { _, _ in
                    calls += 1
                    if calls == 2 { throw URLError(.networkConnectionLost) }
                    return "第一段"
                })
            XCTFail("Second request must fail")
        } catch { XCTAssertTrue(error is URLError) }
        let saved = try XCTUnwrap(store.record(imported.id))
        XCTAssertEqual(saved.provider, .funASR)
        XCTAssertEqual(saved.transcript, "第一段")
        XCTAssertEqual(saved.segments.last?.end, 1)
        var retryCalls = 0
        try await V2TranscriptionProcessor.transcribeFunASR(saved, audioURL: store.mediaURL(for: saved),
            store: store, key: "synthetic-test", maximumBytes: 32_000, transcribeChunk: { pcm, _ in
                retryCalls += 1
                XCTAssertEqual(pcm.count, 32_000)
                return "第二段"
            })
        XCTAssertEqual(retryCalls, 1)
        XCTAssertEqual(store.record(imported.id)?.transcript, "第一段\n第二段")
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.mediaURL(for: imported).path))
    }

    func testChangingProviderFailurePreservesPreviousTranscriptAndSummary() async throws {
        let root = try directory()
        let store = V2TranscriptionStore(directory: root.appendingPathComponent("library"))
        var record = try await store.importMedia(from: audio(in: root), source: .audio)
        record.provider = .apple
        record.segments = [.init(start: 0, end: 1, text: "先前已保存的文字")]
        record.transcript = "先前已保存的文字"; record.summary = "先前摘要"
        try store.update(record)
        do {
            try await V2TranscriptionProcessor.transcribeFunASR(record, audioURL: store.mediaURL(for: record),
                store: store, key: "synthetic-test", transcribeChunk: { _, _ in throw URLError(.notConnectedToInternet) })
            XCTFail("Expected offline failure")
        } catch { XCTAssertTrue(error is URLError) }
        let retained = try XCTUnwrap(store.record(record.id))
        XCTAssertEqual(retained.provider, .apple)
        XCTAssertEqual(retained.transcript, record.transcript)
        XCTAssertEqual(retained.summary, record.summary)
        XCTAssertEqual(retained.segments, record.segments)
    }

    func testSilentCloudChunkDoesNotPreventFollowingSpeechOrLoseCheckpoint() async throws {
        let root = try directory()
        let store = V2TranscriptionStore(directory: root.appendingPathComponent("library"))
        let record = try await store.importMedia(from: audio(in: root), source: .audio)
        var calls = 0
        try await V2TranscriptionProcessor.transcribeFunASR(record, audioURL: store.mediaURL(for: record),
            store: store, key: "synthetic-test", maximumBytes: 32_000, transcribeChunk: { _, _ in
                calls += 1
                if calls == 1 { throw V2RecordedSpeechClient.Failure.empty }
                return "后段有人说话"
            })
        let saved = try XCTUnwrap(store.record(record.id))
        XCTAssertEqual(calls, 2)
        XCTAssertEqual(saved.segments.count, 2)
        XCTAssertEqual(saved.segments.last?.end, 2)
        XCTAssertTrue(saved.transcript.contains("后段有人说话"))
    }

    func testSilentPrefixThenFailureDoesNotEraseOtherProviderText() async throws {
        let root = try directory()
        let store = V2TranscriptionStore(directory: root.appendingPathComponent("library"))
        var record = try await store.importMedia(from: audio(in: root), source: .audio)
        record.provider = .apple; record.transcript = "苹果已保存的文字"; record.summary = "原有摘要"
        record.segments = [.init(start: 0, end: 1, text: record.transcript)]
        try store.update(record)
        var calls = 0
        do {
            try await V2TranscriptionProcessor.transcribeFunASR(record, audioURL: store.mediaURL(for: record),
                store: store, key: "synthetic-test", maximumBytes: 32_000, transcribeChunk: { _, _ in
                    calls += 1
                    if calls == 1 { throw V2RecordedSpeechClient.Failure.empty }
                    throw URLError(.networkConnectionLost)
                })
            XCTFail("Expected second request failure")
        } catch { XCTAssertTrue(error is URLError) }
        XCTAssertEqual(store.record(record.id)?.transcript, record.transcript)
        XCTAssertEqual(store.record(record.id)?.summary, record.summary)
        XCTAssertEqual(store.record(record.id)?.provider, .apple)
    }

    func testAllEmptyCloudAttemptCanRetryFromBeginning() async throws {
        let root = try directory()
        let store = V2TranscriptionStore(directory: root.appendingPathComponent("library"))
        let record = try await store.importMedia(from: audio(in: root), source: .audio)
        do {
            try await V2TranscriptionProcessor.transcribeFunASR(record, audioURL: store.mediaURL(for: record),
                store: store, key: "synthetic-test", maximumBytes: 32_000, transcribeChunk: { _, _ in "" })
            XCTFail("Expected no speech failure")
        } catch { XCTAssertTrue(error is V2TranscriptionProcessingError) }
        let saved = try XCTUnwrap(store.record(record.id))
        var calls = 0
        try await V2TranscriptionProcessor.transcribeFunASR(saved, audioURL: store.mediaURL(for: saved),
            store: store, key: "synthetic-test", maximumBytes: 32_000, transcribeChunk: { _, _ in
                calls += 1; return "重新识别的文字"
            })
        XCTAssertEqual(calls, 2)
        XCTAssertTrue(store.record(record.id)?.transcript.contains("重新识别") == true)
    }

    func testFiveMinuteChunkLimitAndShortRemainder() async throws {
        let url = try audio(in: directory(), seconds: 301, sampleRate: 16_000, channels: 1)
        let reader = try V2TranscriptionPCMReader(url: url)
        let first = try await reader.next()
        let tail = try await reader.next()
        let end = try await reader.next()
        XCTAssertEqual(first?.count, V2RecordedSpeechClient.maximumPCMBytes)
        XCTAssertEqual(tail?.count, 32_000)
        XCTAssertNil(end)
    }

    func testCancelledRequestCannotPersistLateResponse() async throws {
        let root = try directory()
        let store = V2TranscriptionStore(directory: root.appendingPathComponent("library"))
        let record = try await store.importMedia(from: audio(in: root), source: .audio)
        let (responses, continuation) = AsyncStream<String>.makeStream()
        var requested = false
        let work = Task {
            try await V2TranscriptionProcessor.transcribeFunASR(record, audioURL: store.mediaURL(for: record),
                store: store, key: "synthetic-test", transcribeChunk: { _, _ in
                    requested = true
                    for await value in responses { return value }
                    return "迟到的结果"
                })
        }
        for _ in 0..<200 where !requested { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(requested)
        work.cancel(); continuation.yield("迟到的结果"); continuation.finish()
        do { try await work.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertEqual(store.record(record.id)?.transcript, "")
        XCTAssertEqual(store.record(record.id)?.segments, [])
    }

    func testCancelledDeletionCannotRecreateRecordOrMedia() async throws {
        let root = try directory()
        let store = V2TranscriptionStore(directory: root.appendingPathComponent("library"))
        let record = try await store.importMedia(from: audio(in: root), source: .audio)
        let mediaURL = store.mediaURL(for: record)
        let (responses, continuation) = AsyncStream<String>.makeStream()
        var requested = false
        let work = Task {
            try await V2TranscriptionProcessor.transcribeFunASR(record, audioURL: mediaURL,
                store: store, key: "synthetic-test", transcribeChunk: { _, _ in
                    requested = true
                    for await value in responses { return value }
                    return "迟到的结果"
                })
        }
        for _ in 0..<200 where !requested { try await Task.sleep(for: .milliseconds(10)) }
        XCTAssertTrue(requested)
        work.cancel(); try store.delete(record.id)
        continuation.yield("迟到的结果"); continuation.finish()
        do { try await work.value; XCTFail("Expected cancellation") }
        catch { XCTAssertTrue(error is CancellationError) }
        XCTAssertNil(store.record(record.id))
        XCTAssertFalse(FileManager.default.fileExists(atPath: mediaURL.path))
    }

    func testAppleInputIsConvertedToCompatibleFormatWithoutDeletingOriginal() async throws {
        guard #available(iOS 26.0, macOS 26.0, *) else { throw XCTSkip("iOS/macOS 26 required") }
        let url = try audio(in: directory())
        let format = try XCTUnwrap(AVAudioFormat(commonFormat: .pcmFormatInt16, sampleRate: 16_000, channels: 1, interleaved: true))
        let input = V2TranscriptionAppleInput(reader: try V2TranscriptionAppleReader(url: url, format: format))
        var frames: AVAudioFrameCount = 0
        for try await value in input {
            let buffer = value.buffer
            XCTAssertEqual(buffer.format, format)
            XCTAssertNotNil(buffer.int16ChannelData)
            frames += buffer.frameLength
        }
        XCTAssertEqual(Double(frames) / format.sampleRate, 2, accuracy: 0.005)
        XCTAssertTrue(FileManager.default.fileExists(atPath: url.path))
        let resumed = V2TranscriptionAppleInput(reader: try V2TranscriptionAppleReader(url: url,
            format: format, startingAt: 1))
        var remaining: AVAudioFrameCount = 0
        for try await value in resumed { remaining += value.buffer.frameLength }
        XCTAssertEqual(Double(remaining) / format.sampleRate, 1, accuracy: 0.005)
    }

    func testInterruptedOperationDuringPauseUsesPauseMessage() {
        let interrupted = NSError(domain: AVFoundationErrorDomain, code: -11847,
            userInfo: [NSLocalizedDescriptionKey: "Operation Interrupted"])
        let message = V2TranscriptionProcessor.failureMessage(interrupted, stage: "正在提取视频音轨…", cancelled: true)
        XCTAssertTrue(message.contains("已暂停"))
        XCTAssertFalse(message.contains("Operation Interrupted"))
        let failure = V2TranscriptionProcessor.failureMessage(interrupted, stage: "正在提取视频音轨…", cancelled: false)
        XCTAssertTrue(failure.contains("音轨"))
        XCTAssertFalse(failure.contains("Operation Interrupted"))
    }

    func testSystemFailureRetainsStageAndErrorCodeWithoutLeakingPayload() {
        let error = NSError(domain: AVFoundationErrorDomain, code: -11847,
            userInfo: [NSLocalizedDescriptionKey: "secret-token /private/user-recording.mov"])
        let message = V2TranscriptionProcessor.failureMessage(error, stage: "正在提取视频音轨…", cancelled: false)
        XCTAssertTrue(message.contains("音轨"))
        XCTAssertTrue(message.contains("AVFoundationErrorDomain"))
        XCTAssertTrue(message.contains("-11847"))
        XCTAssertFalse(message.contains("secret-token"))
        XCTAssertFalse(message.contains("/private/"))
    }

    func testFailureDiagnosisSurvivesRestartAndExcludesPrivatePayload() throws {
        let library = try directory()
        let store = V2TranscriptionStore(directory: library)
        let record = V2TranscriptionRecord(title: "private-title", source: .video,
            mediaFileName: "private-file.mov", provider: .apple, status: .processing,
            transcript: "private-transcript", summary: "private-summary", processingStage: .recognition)
        let underlying = NSError(domain: NSOSStatusErrorDomain, code: -50,
            userInfo: [NSLocalizedDescriptionKey: "secret-token /private/media.mov"])
        let system = NSError(domain: AVFoundationErrorDomain, code: -11847,
            userInfo: [NSUnderlyingErrorKey: underlying, NSLocalizedFailureReasonErrorKey: "private-response"])
        var failure = V2TranscriptionProcessor.failedRecord(record,
            error: V2TranscriptionStageError(stage: .formatConversion, underlying: system),
            provider: .funASR, cancelled: false)
        XCTAssertEqual(failure.processingStage, .formatConversion, "The actual operation overrides the outer recognition phase")
        XCTAssertEqual(failure.provider, .apple, "Failure must not replace the saved transcript's provider")
        let details = try XCTUnwrap(failure.diagnosticDetails)
        XCTAssertTrue(details.contains("funASR")); XCTAssertTrue(details.contains("video"))
        XCTAssertTrue(details.contains("AVFoundationErrorDomain (-11847)"))
        XCTAssertTrue(details.contains("NSOSStatusErrorDomain (-50)"))
        for privateValue in ["private-title", "private-file", "private-transcript", "private-summary", "secret-token", "/private/", "private-response"] {
            XCTAssertFalse(details.contains(privateValue))
        }
        let savedAt = Date(timeIntervalSince1970: 1_792_556_000)
        failure.updatedAt = savedAt
        try store.update(failure, at: savedAt)
        let reopened = try XCTUnwrap(V2TranscriptionStore(directory: library).record(record.id))
        XCTAssertEqual(reopened, failure)
    }

    func testLegacyRecordDecodesWithoutDiagnosticFields() throws {
        let record = V2TranscriptionRecord(title: "旧记录", source: .audio, mediaFileName: "old.wav", transcript: "已保存")
        let data = try JSONEncoder().encode(record)
        let decoded = try JSONDecoder().decode(V2TranscriptionRecord.self, from: data)
        XCTAssertNil(decoded.processingStage); XCTAssertNil(decoded.diagnosticDetails)
        XCTAssertEqual(decoded.transcript, record.transcript)
    }

    func testMissingSourceIsIdentifiedBeforePreparingModel() async throws {
        let store = V2TranscriptionStore(directory: try directory())
        let record = V2TranscriptionRecord(title: "missing", source: .video, mediaFileName: "missing.mov")
        try store.update(record)
        var phases: [String] = []
        do {
            try await V2TranscriptionProcessor.transcribe(record, store: store, provider: .apple) { phases.append($0) }
            XCTFail("Expected missing file")
        } catch {
            XCTAssertEqual((error as? V2TranscriptionStageError)?.stage, .sourceRead)
            XCTAssertEqual(store.record(record.id)?.processingStage, .sourceRead)
            XCTAssertFalse(phases.contains { $0.contains("模型") })
        }
    }

    func testInvalidVideoAndAudioReportDifferentFailingOperations() async throws {
        let file = try directory().appendingPathComponent("invalid.mov")
        try Data("invalid media".utf8).write(to: file)
        do {
            _ = try await V2TranscriptionAudioFile.prepare(file, source: .video)
            XCTFail("Invalid video must fail")
        } catch { XCTAssertEqual((error as? V2TranscriptionStageError)?.stage, .videoAudioInspection) }
        do {
            _ = try V2TranscriptionPCMReader(url: file)
            XCTFail("Invalid audio must fail")
        } catch { XCTAssertEqual((error as? V2TranscriptionStageError)?.stage, .audioRead) }
        XCTAssertEqual(try Data(contentsOf: file), Data("invalid media".utf8))
    }

    func testRetryClearsDiagnosisButRetainsCheckpointWhileAwaitingRecognition() async throws {
        let root = try directory()
        let store = V2TranscriptionStore(directory: root.appendingPathComponent("library"))
        var record = try await store.importMedia(from: audio(in: root), source: .audio)
        record.provider = .funASR; record.status = .failed
        record.transcript = "首段"; record.segments = [.init(start: 0, end: 1, text: "首段")]
        record.diagnosticDetails = "old diagnosis"; record.errorMessage = "old error"
        record.processingStage = .recognition
        try store.update(record)
        try await V2TranscriptionProcessor.transcribeFunASR(record, audioURL: store.mediaURL(for: record),
            store: store, key: "synthetic-test", maximumBytes: 32_000, transcribeChunk: { _, _ in
                let waiting = try XCTUnwrap(store.record(record.id))
                XCTAssertEqual(waiting.processingStage, .recognition)
                XCTAssertNil(waiting.diagnosticDetails); XCTAssertNil(waiting.errorMessage)
                XCTAssertEqual(waiting.transcript, "首段")
                return "后段"
            })
        XCTAssertEqual(store.record(record.id)?.transcript, "首段\n后段")
    }

    func testPhotoImportHasReadableTitleAndInterruptedRecordSurvivesRestart() async throws {
        let root = try directory()
        let source = try audio(in: root)
        let photo = root.appendingPathComponent("picked-video-\(UUID()).wav")
        try FileManager.default.copyItem(at: source, to: photo)
        let library = root.appendingPathComponent("library")
        let store = V2TranscriptionStore(directory: library)
        var record = try await store.importMedia(from: photo, source: .video)
        XCTAssertEqual(record.title, "相册视频")
        record.status = .processing; record.transcript = "已保存的文字"
        record.processingStage = .videoAudioExtraction
        try store.update(record)
        let restored = V2TranscriptionStore(directory: library)
        XCTAssertEqual(restored.record(record.id)?.status, .failed)
        XCTAssertEqual(restored.record(record.id)?.transcript, "已保存的文字")
        XCTAssertEqual(restored.record(record.id)?.processingStage, .videoAudioExtraction)
        XCTAssertTrue(restored.record(record.id)?.diagnosticDetails?.contains("videoAudioExtraction") == true)
        XCTAssertTrue(restored.record(record.id)?.errorMessage?.contains("音轨提取") == true)
        XCTAssertTrue(FileManager.default.fileExists(atPath: restored.mediaURL(for: record).path))
    }

    /// Opt-in local media: exercise the production failure path on simulators without a speech model.
    func testLocalVideoModelUnavailablePersistsFailureAndCanRetry() async throws {
        guard let path = ProcessInfo.processInfo.environment["TOUGH_TRIAL_TRANSCRIPTION_TEST_MEDIA"] else {
            throw XCTSkip("Provide a local test video path")
        }
        guard #available(iOS 26.0, macOS 26.0, *) else { throw XCTSkip("iOS/macOS 26 required") }
        guard !SpeechTranscriber.isAvailable else { throw XCTSkip("This check targets runtimes without SpeechTranscriber") }
        let library = try directory()
        let store = V2TranscriptionStore(directory: library)
        var record = try await store.importMedia(from: URL(fileURLWithPath: path), source: .video)
        let original = try Data(contentsOf: store.mediaURL(for: record))
        for _ in 0..<2 {
            do {
                try await V2TranscriptionProcessor.transcribe(record, store: store, provider: .apple) { _ in }
                XCTFail("Unavailable runtime must report a failure")
            } catch {
                let current = try XCTUnwrap(store.record(record.id))
                let failed = V2TranscriptionProcessor.failedRecord(current, error: error, provider: .apple, cancelled: false)
                XCTAssertEqual(failed.processingStage, .modelPreparation)
                XCTAssertEqual(failed.status, .failed)
                XCTAssertFalse(try XCTUnwrap(failed.diagnosticDetails).isEmpty)
                try store.update(failed)
                record = try XCTUnwrap(V2TranscriptionStore(directory: library).record(record.id))
                XCTAssertEqual(record, failed)
                XCTAssertEqual(try Data(contentsOf: store.mediaURL(for: record)), original)
                XCTAssertTrue(record.transcript.isEmpty)
            }
        }
    }

    func testSyntheticVideoImportExtractsAndReadsCompleteAudio() async throws {
        guard let path = ProcessInfo.processInfo.environment["TOUGH_TRIAL_TRANSCRIPTION_TEST_MEDIA"] else {
            throw XCTSkip("Provide a synthetic local test video path")
        }
        let store = V2TranscriptionStore(directory: try directory())
        let record = try await store.importMedia(from: URL(fileURLWithPath: path), source: .video)
        let original = store.mediaURL(for: record)
        let extracted = try await V2TranscriptionAudioFile.prepare(original, source: .video)
        defer { try? FileManager.default.removeItem(at: extracted) }
        XCTAssertNotEqual(extracted, original)
        let file = try AVAudioFile(forReading: extracted)
        let duration = Double(file.length) / file.processingFormat.sampleRate
        XCTAssertGreaterThan(duration, 1)
        let reader = try V2TranscriptionPCMReader(url: extracted, maximumBytes: 32_000)
        var bytes = 0
        var containsAudio = false
        while let data = try await reader.next() {
            XCTAssertFalse(data.isEmpty)
            XCTAssertLessThanOrEqual(data.count, 32_000)
            bytes += data.count
            containsAudio = containsAudio || data.contains { $0 != 0 }
        }
        XCTAssertTrue(containsAudio)
        XCTAssertEqual(Double(bytes) / 32_000, duration, accuracy: 0.005)
        let afterEnd = try await reader.next()
        XCTAssertNil(afterEnd)
        XCTAssertTrue(FileManager.default.fileExists(atPath: original.path))
        XCTAssertEqual(store.record(record.id)?.status, .draft)
    }

    /// Opt-in: the saved prefix must survive retry, while later timestamps remain absolute.
    func testAppleRetryKeepsSavedPrefixAndContinuesAfterCheckpoint() async throws {
        guard let path = ProcessInfo.processInfo.environment["TOUGH_TRIAL_TRANSCRIPTION_TEST_MEDIA"] else {
            throw XCTSkip("Provide a synthetic local test recording path")
        }
        guard #available(iOS 26.0, macOS 26.0, *), SpeechTranscriber.isAvailable else {
            throw XCTSkip("Apple model unavailable; no recognition success claimed")
        }
        let library = try directory()
        let store = V2TranscriptionStore(directory: library)
        let url = URL(fileURLWithPath: path)
        var record = try await store.importMedia(from: url, source: url.pathExtension == "mp4" ? .video : .audio)
        let prefix = V2TranscriptionSegment(start: 0, end: 1, text: "已保存的首段。")
        record.provider = .apple
        record.status = .failed
        record.errorMessage = "上次转录失败"
        record.segments = [prefix]
        record.transcript = prefix.text
        try store.update(record)
        try await V2TranscriptionProcessor.transcribe(record, store: store, provider: .apple)
        let saved = try XCTUnwrap(store.record(record.id))
        XCTAssertEqual(saved.segments.first, prefix)
        XCTAssertGreaterThan(saved.segments.count, 1)
        XCTAssertTrue(saved.transcript.hasPrefix(prefix.text))
        XCTAssertTrue(saved.segments.dropFirst().allSatisfy { $0.start >= prefix.end })
        let duration = try XCTUnwrap(saved.duration)
        XCTAssertLessThanOrEqual(try XCTUnwrap(saved.segments.last).end, duration + 0.02)
        XCTAssertTrue(saved.transcript.contains("开会"))
        XCTAssertNil(saved.errorMessage)
        let reopened = V2TranscriptionStore(directory: library)
        XCTAssertEqual(reopened.record(record.id)?.transcript, saved.transcript)
        XCTAssertEqual(reopened.record(record.id)?.segments, saved.segments)
    }

    /// Opt-in: synthetic local media only. Does not load credentials or call FunASR/AI.
    func testFixedMediaThroughProductionApplePipeline() async throws {
        let fixture = Bundle.main.bundleIdentifier == "com.skyliu.toughtrial.transcriptioncheck"
            ? Bundle.main.url(forResource: "mandarin", withExtension: "mp4")?.path : nil
        guard let path = ProcessInfo.processInfo.environment["TOUGH_TRIAL_TRANSCRIPTION_TEST_MEDIA"] ?? fixture else {
            throw XCTSkip("Provide a synthetic local test audio/video path")
        }
        guard #available(iOS 26.0, macOS 26.0, *) else { throw XCTSkip("iOS/macOS 26 required") }
        guard SpeechTranscriber.isAvailable else {
            throw XCTSkip("Apple SpeechTranscriber is unavailable on this runtime; no recognition success claimed")
        }
        let library = try directory()
        let store = V2TranscriptionStore(directory: library)
        let url = URL(fileURLWithPath: path)
        let record = try await store.importMedia(from: url, source: url.pathExtension == "mp4" ? .video : .audio)
        var stages: [String] = []
        try await V2TranscriptionProcessor.transcribe(record, store: store, provider: .apple) {
            stages.append($0)
            FileHandle.standardError.write(Data(("TRANSCRIPTION_TEST_STAGE \($0)\n").utf8))
        }
        let saved = try XCTUnwrap(store.record(record.id))
        XCTAssertTrue(saved.transcript.contains("明天下午"), saved.transcript)
        XCTAssertTrue(saved.transcript.contains("开会"), saved.transcript)
        XCTAssertFalse(saved.segments.isEmpty)
        XCTAssertGreaterThan(saved.duration ?? 0, 1)
        XCTAssertTrue(stages.contains { $0.contains("本机识别") })
        XCTAssertTrue(FileManager.default.fileExists(atPath: store.mediaURL(for: record).path))
        let reopened = V2TranscriptionStore(directory: library)
        let persisted = try XCTUnwrap(reopened.record(record.id))
        XCTAssertEqual(persisted.provider, .apple)
        XCTAssertEqual(persisted.transcript, saved.transcript)
        XCTAssertEqual(persisted.segments, saved.segments)
        XCTAssertEqual(persisted.duration, saved.duration)
        XCTAssertEqual(try Data(contentsOf: reopened.mediaURL(for: persisted)), try Data(contentsOf: url))
    }
}
