import Foundation
import CoreGraphics

enum SnapshotDestination: Sendable { case capturePreferences, clipboard, saveFolder }

enum CaptureMode: String, CaseIterable, Sendable {
    case snapshot, screenRecording

    var title: String {
        switch self {
        case .snapshot: "Snapshot"
        case .screenRecording: "Screen Recording"
        }
    }

    func supports(_ region: CaptureRegion) -> Bool {
        self == .snapshot || region != .scrolling
    }
}

enum CaptureRegion: String, CaseIterable, Sendable {
    case area, fullscreen, window, scrolling
    var title: String {
        switch self {
        case .area: "Area"
        case .fullscreen: "Fullscreen"
        case .window: "Window"
        case .scrolling: "Scrolling"
        }
    }
}

/// Geometry crossing module interfaces is always global AppKit screen points (bottom-left origin).
enum CaptureTarget: Equatable, Sendable {
    case display(id: UInt32)
    case area(displayID: UInt32, rect: CGRect)
    case window(id: UInt32)
}

struct CaptureDisplay: Identifiable, Sendable {
    let id: UInt32
    let name: String
    let frame: CGRect
    let scale: CGFloat
}

struct CaptureWindow: Identifiable, Sendable {
    let id: UInt32
    let title: String
    let applicationName: String
    let frame: CGRect
    var processID: Int32? = nil
}

struct CaptureCatalog: Sendable {
    let displays: [CaptureDisplay]
    let windows: [CaptureWindow]
}

struct ScreenshotOptions: Sendable {
    var includeShadow = true
    var showsCursor = false
}

enum RecordingResolution: String, CaseIterable, Sendable {
    case hd1080, native
}

enum RecordingFrameRate: Int, CaseIterable, Sendable {
    case fps30 = 30, fps60 = 60, fps120 = 120
}

enum RecordingQuality: String, CaseIterable, Sendable {
    case balanced, largerFile = "larger-file", native, smallerFile = "smaller-file"

    var title: String {
        switch self {
        case .balanced: "Balanced"
        case .largerFile: "Larger file"
        case .native: "Native"
        case .smallerFile: "Smaller file"
        }
    }
}

struct RecordingOptions: Sendable {
    var systemAudio = false
    var microphone = false
    var showsCursor = true
    var resolution: RecordingResolution = .native
    var frameRate: RecordingFrameRate = .fps30
    var quality: RecordingQuality = .balanced
}

enum RecordingToggle: CaseIterable, Sendable {
    case microphone, systemAudio, pointer

    var option: WritableKeyPath<RecordingOptions, Bool> {
        switch self {
        case .microphone: \.microphone
        case .systemAudio: \.systemAudio
        case .pointer: \.showsCursor
        }
    }
}

struct RecordingResult: Sendable {
    let url: URL
    let duration: TimeInterval
    let width: Int
    let height: Int
}

/// Owned BGRA8 bytes, top-to-bottom, with explicit stride. Never contains borrowed CVPixelBuffer storage.
struct PixelFrame: Sendable {
    let data: Data
    let width: Int
    let height: Int
    let bytesPerRow: Int
}

enum ArtifactKind: String, Sendable { case image, video }

struct CaptureArtifact: Identifiable, Sendable {
    let id: UUID
    var url: URL
    let kind: ArtifactKind
    let width: Int
    let height: Int
    var duration: TimeInterval = 0
    var isSaved = false
    var isPartial = false
}
