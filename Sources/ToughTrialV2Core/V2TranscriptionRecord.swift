import Foundation

public struct V2TranscriptionReadingBlock: Codable, Equatable, Sendable {
    public var text: String
    public var start: Double?
    public var end: Double?

    public init(text: String, start: Double? = nil, end: Double? = nil) {
        self.text = text; self.start = start; self.end = end
    }
}

public enum V2TranscriptionReading {
    /// Bound each text view/request without inventing timing or changing source words.
    public static func paragraphs(_ text: String, maximumLength: Int = 600,
                                  preferredLength: Int = 160) -> [String] {
        var result: [String] = []
        var current = ""
        let limit = max(1, maximumLength)
        for character in text {
            current.append(character)
            if character == "\n" || current.count >= limit
                || (current.count >= min(preferredLength, limit) && "。！？!?".contains(character)) {
                if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(current) }
                current = ""
            }
        }
        if !current.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty { result.append(current) }
        return result
    }

    public static func sourceBlocks(_ record: V2TranscriptionRecord) -> [V2TranscriptionReadingBlock] {
        if record.segments.isEmpty {
            return paragraphs(record.transcript, maximumLength: 3_000, preferredLength: 2_500).map { .init(text: $0) }
        }
        return record.segments.flatMap { segment in
            let valid = segment.start.isFinite && segment.end.isFinite
                && segment.start >= 0 && segment.end >= segment.start
            return paragraphs(segment.text, maximumLength: 3_000, preferredLength: 2_500).map {
                V2TranscriptionReadingBlock(text: $0, start: valid ? segment.start : nil,
                                           end: valid ? segment.end : nil)
            }
        }
    }

    public static func time(_ seconds: Double) -> String {
        guard seconds.isFinite, seconds >= 0, seconds < Double(Int.max) else { return "--:--" }
        let value = Int(seconds)
        return value >= 3_600
            ? String(format: "%d:%02d:%02d", value / 3_600, value / 60 % 60, value % 60)
            : String(format: "%02d:%02d", value / 60, value % 60)
    }
}

public struct V2TranscriptionSegment: Codable, Equatable, Sendable {
    public var start: Double
    public var end: Double
    public var text: String

    public init(start: Double, end: Double, text: String) {
        self.start = start; self.end = end; self.text = text
    }
}

public struct V2TranscriptionRecord: Identifiable, Codable, Equatable, Sendable {
    public enum Source: String, Codable, Sendable { case audio, video }
    public enum Provider: String, Codable, Sendable { case apple, funASR }
    public enum Status: String, Codable, Sendable { case draft, processing, failed, complete }
    public enum Stage: String, Codable, Sendable {
        case sourceRead, videoAudioInspection, videoAudioExtraction, audioRead
        case formatConversion, modelPreparation, recognition, transcriptSave

        public var title: String {
            switch self {
            case .sourceRead: "原文件读取"
            case .videoAudioInspection: "视频音轨检查"
            case .videoAudioExtraction: "视频音轨提取"
            case .audioRead: "音频读取"
            case .formatConversion: "音频格式转换"
            case .modelPreparation: "语音模型准备"
            case .recognition: "语音识别"
            case .transcriptSave: "文字保存"
            }
        }
    }

    public var id: UUID
    public var title: String
    public var createdAt: Date
    public var updatedAt: Date?
    public var source: Source
    public var provider: Provider?
    public var status: Status
    public var mediaFileName: String
    public var duration: Double?
    public var segments: [V2TranscriptionSegment]
    public var transcript: String
    public var summary: String?
    public var errorMessage: String?
    public var processingStage: Stage?
    public var diagnosticDetails: String?
    public var readableBlocks: [V2TranscriptionReadingBlock]?

    public init(id: UUID = UUID(), title: String, createdAt: Date = .now, source: Source,
                mediaFileName: String, provider: Provider? = nil, status: Status = .draft,
                duration: Double? = nil, segments: [V2TranscriptionSegment] = [],
                transcript: String = "", summary: String? = nil, errorMessage: String? = nil,
                processingStage: Stage? = nil, diagnosticDetails: String? = nil) {
        self.id = id; self.title = title; self.createdAt = createdAt; self.source = source
        self.mediaFileName = mediaFileName; self.provider = provider; self.status = status
        self.updatedAt = nil
        self.duration = duration; self.segments = segments; self.transcript = transcript
        self.summary = summary; self.errorMessage = errorMessage
        self.processingStage = processingStage; self.diagnosticDetails = diagnosticDetails
        self.readableBlocks = nil
    }

    public func matches(_ query: String) -> Bool {
        let value = query.trimmingCharacters(in: .whitespacesAndNewlines)
        return value.isEmpty || [title, summary ?? "", transcript].contains {
            $0.localizedStandardContains(value)
        }
    }

    public var preview: String {
        let value = summary?.trimmingCharacters(in: .whitespacesAndNewlines)
        if let value, !value.isEmpty { return value }
        return transcript
    }
}
