import AVFoundation
import Darwin
import Foundation

private struct TestFailure: LocalizedError {
    let message: String
    var errorDescription: String? { message }
}

private final class ProgressLog: @unchecked Sendable {
    private let lock = NSLock()
    private var values: [DownloadProgress] = []

    func append(_ update: DownloadProgress) { lock.withLock { values.append(update) } }
    func contains(_ update: DownloadProgress) -> Bool { lock.withLock { values.contains(update) } }
}

@main
struct DownloadTests {
    static func main() async {
        do {
            let arguments = Array(CommandLine.arguments.dropFirst())
            if arguments.count == 2, arguments[0] == "--live" {
                try await checkLive(arguments[1])
            } else if arguments.isEmpty {
                try await offline()
            } else {
                throw TestFailure(message: "Usage: bash test.sh [--live VIDEO_URL]")
            }
        } catch {
            FileHandle.standardError.write(Data("FAIL: \(error.localizedDescription)\n".utf8))
            exit(1)
        }
    }

    static func offline() async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let tools = ToolPaths(
            downloader: URL(fileURLWithPath: "Tests/yt-dlp-stub.sh").absoluteURL,
            ffmpeg: URL(fileURLWithPath: "/usr/bin/true")
        )

        try checksForInput(tools)
        try checksForProgress()
        try checksForToolResolution(root, tools: tools)
        try await checksForDownloads(root, tools: tools)
        try await checksForFailures(root, tools: tools)
        try await checkExclusivePublish(root, tools: tools)
        try await checkCancel(root, tools: tools)
        print("PASS: 7 offline groups")
    }

    static func checksForInput(_ tools: ToolPaths) throws {
        for valid in ["https://www.youtube.com/watch?v=abcd&list=efgh", "http://example.org:8080/a%20b",
                      "https://xn--bcher-kva.de/video", "http://[::1]/media", "https://example.org./video"] {
            _ = try VideoLink(valid)
        }
        for invalid in ["", "youtube.com/watch", "file:///etc/hosts", "ftp://example.org/a",
                        "https:///a", "https://", "https://a..b/video", "https://-a.org/video",
                        "https://user:pass@example.org/a", "https://user@example.org/a", "https://@example.org/a",
                        "https://example.org:99999/a", "https://example.org:/a", "https://example.org/a\n--exec", "https://example.org/a b",
                        "https://example.org\\@other.org/a", "--exec=bad"] {
            try expect((try? VideoLink(invalid)) == nil, "Accepted invalid URL: \(invalid.debugDescription)")
        }
        let url = try VideoLink("https://example.org/watch?v=abc&list=xyz&arg=--exec%3Dbad")
        func args(_ mode: MediaMode) -> [String] {
            ReferenceDownload.arguments(link: url, tools: tools, session: [], mode: mode, metadataOnly: false)
        }
        func has(_ flags: [String], _ key: String, _ value: String) -> Bool {
            flags.indices.contains { flags[$0] == key && $0 + 1 < flags.count && flags[$0 + 1] == value }
        }
        try expect(has(args(.mp3), "--audio-format", "mp3") && has(args(.mp3), "--audio-quality", "0") &&
                   has(args(.mp3), "-f", "ba/b") && args(.mp3).contains("-x"), "Wrong MP3 arguments")
        try expect(has(args(.audio), "--audio-format", "m4a") && !args(.audio).contains("mp3"), "Wrong M4A arguments")
        try expect(Set(MediaMode.allCases.map(\.folderSuffix)).count == MediaMode.allCases.count &&
                   MediaMode.audio.folderSuffix == "Audio", "Folder suffixes must be unique and M4A unchanged")
        for mode in MediaMode.allCases {
            for metadata in [true, false] {
                let flags = ReferenceDownload.arguments(link: url, tools: tools, session: [], mode: mode, metadataOnly: metadata)
                try expect(Array(flags.suffix(2)) == ["--", url.url.absoluteString], "The URL must be the final argument after --")
                try expect(flags.contains("--ignore-config") && flags.contains("--no-playlist") &&
                           flags.contains("--no-allow-unplayable-formats") && !flags.contains("--exec"),
                           "Required protection flags missing")
            }
        }
        let bad = VideoIdentity(id: "../📁/a:b\\c", extractor: "../bad/extractor")
        let video = bad.folderName(for: .video)
        let audio = bad.folderName(for: .audio)
        try expect(video.range(of: #"^[A-Za-z0-9_-]+$"#, options: .regularExpression) != nil &&
                   video == bad.folderName(for: .video) && video != audio, "Unsafe/unstable folder name")
        let other = VideoIdentity(id: "../a/b", extractor: bad.extractor)
        let similar = VideoIdentity(id: "../a:b", extractor: bad.extractor)
        try expect(other.folderName(for: .video) != similar.folderName(for: .video), "Sanitization caused collision")
        print("PASS URL, argument boundary, playlist flags, folder sanitization")
    }

    static func checksForProgress() throws {
        for (line, expected) in [
            ("VR_PROGRESS|downloading|25|100|200", DownloadProgress.downloading(0.25)),
            ("VR_PROGRESS|downloading|50|NA|100\r", .downloading(0.5)),
            ("VR_PROGRESS|downloading|150|100|NA", .downloading(1)),
            ("VR_PROGRESS|downloading|1|0|NA", .downloading(nil)),
            ("VR_PROGRESS|downloading|nan|100|NA", .downloading(nil)),
            ("VR_PROGRESS|finished|NA|NA|NA", .downloading(1)),
            ("VR_POSTPROCESS|started", .finishing)
        ] {
            try expect(DownloadProgress.parse(line) == expected, "Incorrect progress parsing: \(line)")
        }
        try expect(DownloadProgress.parse("[download] 25%") == nil, "Non-protocol line treated as progress")
        print("PASS exact/estimated/unknown progress and FFmpeg phase")
    }

    static func checksForToolResolution(_ root: URL, tools: ToolPaths) throws {
        let folder = try directory("tools", under: root)
        do {
            _ = try ToolPaths.resolve(directories: [folder.path])
            throw TestFailure(message: "Missing yt-dlp passed")
        } catch let failure as DownloadError {
            try expect(failure == .missingTool("yt-dlp"), "Wrong missing downloader error")
        }
        try FileManager.default.copyItem(at: tools.downloader, to: folder.appendingPathComponent("yt-dlp"))
        do {
            _ = try ToolPaths.resolve(directories: [folder.path])
            throw TestFailure(message: "Missing ffmpeg passed")
        } catch let failure as DownloadError {
            try expect(failure == .missingTool("ffmpeg"), "Wrong missing FFmpeg error")
        }
        print("PASS missing tools produce separate actionable errors")
    }

    static func checksForDownloads(_ root: URL, tools: ToolPaths) async throws {
        let destination = try directory("downloads", under: root)
        let link = try VideoLink("https://example.org/watch?v=abc&list=xyz")
        let progress = ProgressLog()
        let video = try await ReferenceDownload.save(link, mode: .video, in: destination, tools: tools, onProgress: progress.append)
        let duplicate = try await ReferenceDownload.save(try VideoLink("https://another.example.org/same"), mode: .video,
                                                         in: destination, tools: tools)
        let cookies = root.appendingPathComponent("original.cookies")
        let originalCookies = Data("# Netscape HTTP Cookie File\n".utf8)
        try originalCookies.write(to: cookies)
        let audio = try await ReferenceDownload.save(link, mode: .audio, in: destination, session: .cookies(cookies), tools: tools)
        let mp3 = try await ReferenceDownload.save(link, mode: .mp3, in: destination, tools: tools)
        try expect(!video.alreadySaved && !audio.alreadySaved && duplicate.alreadySaved &&
                   duplicate.folder == video.folder && audio.folder != video.folder, "Duplicate or mode separation failed")
        try expect(Set(try entries(video.folder)) == Set(["media.mp4", "Original video.webloc"]), "Unexpected video files")
        try expect(Set(try entries(audio.folder)) == Set(["media.m4a", "Original video.webloc"]), "Unexpected audio files")
        try expect(Set(try entries(mp3.folder)) == Set(["media.mp3", "Original video.webloc"]), "Unexpected MP3 files")
        try expect(!mp3.alreadySaved && mp3.folder != audio.folder && mp3.folder != video.folder, "MP3 not saved separately")
        let syncDestination = try directory("mp3-sync", under: root)
        let sync = try await ReferenceDownload.save(try VideoLink("https://example.org/mp3sync"), mode: .mp3, in: syncDestination, tools: tools)
        try expect(Set(try entries(sync.folder)) == Set(["media.mp3", "Original video.webloc"]), "MPEG frame sync MP3 rejected")
        try expect(try Data(contentsOf: cookies) == originalCookies, "Original cookies file was changed")
        let shortcut = try Data(contentsOf: video.folder.appendingPathComponent("Original video.webloc"))
        try expect(String(decoding: shortcut, as: UTF8.self).hasPrefix("<?xml"), "Non-XML shortcut")
        try expect(try PropertyListDecoder().decode([String: String].self, from: shortcut)["URL"] == link.url.absoluteString,
                   "Wrong original URL")
        try expect(progress.contains(.preparing) && progress.contains(.downloading(0.25)) &&
                   progress.contains(.finishing), "Missing live progress messages")
        let malicious = try await ReferenceDownload.save(try VideoLink("https://example.org/path"), mode: .video,
                                                         in: destination, tools: tools)
        try expect(malicious.folder.deletingLastPathComponent().path == destination.path &&
                   !malicious.folder.lastPathComponent.contains("."), "Path escaped the destination")
        try expect(try entries(destination).count == 4, "Staging was not cleaned")
        print("PASS MP4/M4A/MP3 publication, duplicate by media identity, original shortcut, cookie isolation")
    }

    static func checksForFailures(_ root: URL, tools: ToolPaths) async throws {
        let destination = try directory("failures", under: root)
        for (endpoint, expected) in [
            ("drm", DownloadError.drm), ("drm-metadata", .drm), ("auth", .signIn), ("rate", .rateLimit),
            ("playlist", .playlist), ("part", .incomplete), ("ytdl", .incomplete), ("empty", .incomplete),
            ("html", .incomplete), ("symlink", .incomplete), ("changed", .changedVideo)
        ] {
            try await expectDownloadError(expected, endpoint: endpoint, destination: destination, tools: tools)
            try expect(try entries(destination).isEmpty, "Leaked files after \(endpoint)")
        }
        for endpoint in ["failed", "live"] {
            do {
                _ = try await ReferenceDownload.save(try VideoLink("https://example.org/\(endpoint)"),
                                                     mode: .video, in: destination, tools: tools)
                throw TestFailure(message: "Saved invalid input \(endpoint)")
            } catch is DownloadError { }
            try expect(try entries(destination).isEmpty, "Leaked files after \(endpoint)")
        }

        let target = destination.appendingPathComponent(VideoIdentity(id: "sample", extractor: "Test").folderName(for: .video))
        try FileManager.default.createSymbolicLink(at: target, withDestinationURL: root)
        try await expectDownloadError(.existingFolder, endpoint: "sample", destination: destination, tools: tools)
        try expect(try entries(destination) == [target.lastPathComponent], "Existing folder collision modified destination")
        print("PASS DRM/auth/rate-limit/playlist, failures, partial/invalid media, symlink collision")
    }

    static func checkExclusivePublish(_ root: URL, tools: ToolPaths) async throws {
        let destination = try directory("concurrent", under: root)
        let link = try VideoLink("https://example.org/slow")
        async let first = ReferenceDownload.save(link, mode: .video, in: destination, tools: tools)
        async let second = ReferenceDownload.save(link, mode: .video, in: destination, tools: tools)
        try await waitFor {
            let folders = try entries(destination)
            return folders.count == 2 && folders.allSatisfy { $0.hasPrefix(".video-") }
        }
        let results = try await [first, second]
        try expect(results[0].folder == results[1].folder && results[0].alreadySaved != results[1].alreadySaved &&
                   (try entries(destination)).count == 1, "Concurrent saves did not publish exactly once")
        print("PASS atomic publication and concurrent duplicate")
    }

    static func checkCancel(_ root: URL, tools: ToolPaths) async throws {
        let destination = try directory("cancel", under: root)
        let request = Task {
            try await ReferenceDownload.save(try VideoLink("https://example.org/cancel"),
                                             mode: .video, in: destination, tools: tools)
        }
        defer { request.cancel() }
        try await waitFor { try childPID(in: destination) != nil }
        guard let pid = try childPID(in: destination) else { throw TestFailure(message: "Missing child PID") }
        request.cancel()
        do {
            _ = try await request.value
            throw TestFailure(message: "Cancelled download was published")
        } catch is CancellationError { }
        try await waitFor { kill(pid, 0) == -1 && errno == ESRCH }
        try expect(try entries(destination).isEmpty, "Cancellation left staging files")
        print("PASS cancellation kills TERM-resistant child and cleans staging")
    }

    static func childPID(in destination: URL) throws -> pid_t? {
        guard let stage = try entries(destination).first else { return nil }
        let file = destination.appendingPathComponent(stage).appendingPathComponent("child.pid")
        guard let raw = try? String(contentsOf: file, encoding: .utf8) else { return nil }
        return pid_t(raw.trimmingCharacters(in: .whitespacesAndNewlines))
    }

    static func checkLive(_ input: String) async throws {
        let root = try temporaryDirectory()
        defer { try? FileManager.default.removeItem(at: root) }
        let link = try VideoLink(input)
        let tools = try ToolPaths.resolve()
        for mode in MediaMode.allCases {
            let reference = try await ReferenceDownload.save(link, mode: mode, in: root, tools: tools)
            let media = reference.folder.appendingPathComponent("media.\(mode.fileExtension)")
            let bytes = try media.resourceValues(forKeys: [.fileSizeKey]).fileSize ?? 0
            try expect(bytes > 0, "Live download is empty")
            let asset = AVURLAsset(url: media)
            let audio = try await asset.loadTracks(withMediaType: .audio)
            let video = try await asset.loadTracks(withMediaType: .video)
            try expect(!audio.isEmpty && video.isEmpty == (mode != .video), "Unexpected media tracks")
            print("PASS live \(mode.label): \(bytes) bytes, \(video.count) video and \(audio.count) audio tracks")
        }
        try expect(try entries(root).count == MediaMode.allCases.count && entries(root).allSatisfy { !$0.hasPrefix(".video-") },
                   "Live test left staged files")
    }

    static func expectDownloadError(_ expected: DownloadError, endpoint: String, destination: URL, tools: ToolPaths) async throws {
        do {
            _ = try await ReferenceDownload.save(try VideoLink("https://example.org/\(endpoint)"),
                                                 mode: .video, in: destination, tools: tools)
            throw TestFailure(message: "Unexpected success for \(endpoint)")
        } catch let failure as DownloadError {
            try expect(failure == expected, "Wrong error for \(endpoint): \(failure.localizedDescription)")
        }
    }

    static func waitFor(_ predicate: () throws -> Bool) async throws {
        for _ in 0..<200 {
            if try predicate() { return }
            try await Task.sleep(for: .milliseconds(20))
        }
        throw TestFailure(message: "Timed out waiting for the process or staging state")
    }

    static func expect(_ condition: @autoclosure () throws -> Bool, _ message: String) throws {
        if try !condition() { throw TestFailure(message: message) }
    }

    static func entries(_ folder: URL) throws -> [String] {
        try FileManager.default.contentsOfDirectory(atPath: folder.path)
    }

    static func directory(_ name: String, under root: URL) throws -> URL {
        let folder = root.appendingPathComponent(name, isDirectory: true)
        try FileManager.default.createDirectory(at: folder, withIntermediateDirectories: false)
        return folder
    }

    static func temporaryDirectory() throws -> URL {
        try directory("VideoReferencesTests-\(UUID().uuidString)", under: FileManager.default.temporaryDirectory)
    }
}
