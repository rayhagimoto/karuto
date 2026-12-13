import Testing
import Foundation
@testable import Karuto

@MainActor
struct CLITests {
    @Test func parsesExplicitTargetsAndOptions() throws {
        let request = try KarutoCLI.parse(["--area", "2", "-200", "50", "100", "80", "--output", "/tmp/out.png", "--cursor"], recording: false)
        #expect(request.target == .area(displayID: 2, rect: CGRect(x: -200, y: 50, width: 100, height: 80)))
        #expect(request.cursor)
        let recording = try KarutoCLI.parse(["--window", "42", "--duration", "1.5", "--output", "/tmp/out.mp4", "--native"], recording: true)
        #expect(recording.target == .window(id: 42))
        #expect(recording.duration == 1.5)
        #expect(recording.videoBitrate == nil)
        #expect(recording.frameRate == nil)
    }

    @Test func recordingAcceptsBitratesInBitsPerSecondAndDecimalUnits() throws {
        let target = ["--window", "42", "--output", "/tmp/recording.mp4"]
        let recording = target + ["--duration", "1"]
        for (value, bitsPerSecond) in [("8000000", 8_000_000), ("8000k", 8_000_000), ("8000K", 8_000_000),
                                       ("8M", 8_000_000), ("2.5M", 2_500_000), ("1.001M", 1_001_000)] {
            let request = try KarutoCLI.parse(recording + ["--bitrate", value, "--fps", "60"], recording: true)
            #expect(request.videoBitrate == bitsPerSecond)
            #expect(request.frameRate == .fps60)
        }
        for flags in [["--bitrate"], ["--bitrate", "0"], ["--bitrate", "-1M"], ["--bitrate", "inf"],
                      ["--bitrate", "8Mbps"], ["--bitrate", "8M", "--bitrate", "4M"], ["--fit-1080p"]] {
            #expect(throws: KarutoCLI.Failure.self) { try KarutoCLI.parse(recording + flags, recording: true) }
        }
        #expect(throws: KarutoCLI.Failure.self) { try KarutoCLI.parse(target + ["--bitrate", "8M"], recording: false) }
    }
    @Test func recordingFrameRateIsValidated() throws {
        let target = ["--window", "42", "--output", "/tmp/recording.mp4"]
        let recording = target + ["--duration", "1"]
        for rate in RecordingFrameRate.allCases {
            let request = try KarutoCLI.parse(recording + ["--fps", String(rate.rawValue)], recording: true)
            #expect(request.frameRate == rate)
        }
        for flags in [["--fps"], ["--fps", "0"], ["--fps", "90"], ["--fps", "fast"], ["--fps", "60", "--fps", "120"]] {
            #expect(throws: KarutoCLI.Failure.self) { try KarutoCLI.parse(recording + flags, recording: true) }
        }
        #expect(throws: KarutoCLI.Failure.self) { try KarutoCLI.parse(target + ["--fps", "60"], recording: false) }
    }

    @Test func rejectsInvalidOrAmbiguousRequests() {
        for args in [["--display", "1", "--window", "2", "--output", "/tmp/a"], ["--display", "0", "--output", "/tmp/a"], ["--area", "1", "0", "0", "nan", "5", "--output", "/tmp/a"], ["--display", "1"]] {
            #expect(throws: KarutoCLI.Failure.self) { try KarutoCLI.parse(args, recording: false) }
        }
        #expect(throws: KarutoCLI.Failure.self) { try KarutoCLI.parse(["--display", "1", "--duration", "0", "--output", "/tmp/a"], recording: true) }
    }
}
