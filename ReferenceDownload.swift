import CryptoKit
import Darwin
import Foundation

struct VideoLink: Sendable {
    let url: URL

    init(_ input: String) throws {
        let value = input.trimmingCharacters(in: .whitespacesAndNewlines)
        guard let separator = value.range(of: "://"),
              !value[separator.upperBound...].prefix(while: { !"/?#".contains($0) }).hasSuffix(":"),
              !value.contains("\\"),
              !value.unicodeScalars.contains(where: CharacterSet.controlCharacters.contains),
              let url = URL(string: value, encodingInvalidCharacters: false),
              let parts = URLComponents(url: url, resolvingAgainstBaseURL: false),
              ["http", "https"].contains(parts.scheme?.lowercased() ?? ""),
              parts.user == nil, parts.password == nil,
              let host = url.host(percentEncoded: true), Self.validHost(host, bracketed: parts.host?.hasPrefix("[") == true),
              parts.port.map({ (1...65535).contains($0) }) ?? true
        else {
            throw DownloadError.message("Paste a valid HTTP or HTTPS video link without a username or password.")
        }
        self.url = url
    }

    private static func validHost(_ host: String, bracketed: Bool) -> Bool {
        if bracketed {
            var address = in6_addr()
            let literal = host.hasPrefix("[") ? String(host.dropFirst().dropLast()) : host
            return literal.withCString {
                inet_pton(AF_INET6, $0, &address) == 1
            }
        }
        let name = host.hasSuffix(".") ? String(host.dropLast()) : host
        guard !name.isEmpty, name.utf8.count <= 253 else { return false }
        return name.split(separator: ".", omittingEmptySubsequences: false).allSatisfy { label in
            (1...63).contains(label.utf8.count) && label.first != "-" && label.last != "-" &&
                label.utf8.allSatisfy { byte in
                    (48...57).contains(byte) || (65...90).contains(byte) || (97...122).contains(byte) || byte == 45
                }
        }
    }
}

enum MediaMode: String, CaseIterable, Sendable {
    case video, audio, mp3

    var label: String {
        switch self {
        case .video: "Video (MP4)"
        case .audio: "Audio (M4A)"
        case .mp3: "Audio (MP3)"
        }
    }

    var fileExtension: String {
        switch self {
        case .video: "mp4"
        case .audio: "m4a"
        case .mp3: "mp3"
        }
    }

    // `.audio` keeps "Audio" so folders saved by earlier versions remain recognised.
    var folderSuffix: String {
        switch self {
        case .video: "Video"
        case .audio: "Audio"
        case .mp3: "Audio-MP3"
        }
    }

    var arguments: [String] {
        switch self {
        case .video:
            [
                "-f", "bv[vcodec^=avc1]+ba[ext=m4a]/b[vcodec^=avc1][acodec^=mp4a]/bv*+ba/b",
                "--merge-output-format", "mp4", "--remux-video", "mp4"
            ]
        case .audio:
            ["-f", "ba[ext=m4a]/ba/b", "-x", "--audio-format", "m4a", "--audio-quality", "0"]
        case .mp3:
            // Quality 0 is LAME VBR V0 (highest quality).
            ["-f", "ba/b", "-x", "--audio-format", "mp3", "--audio-quality", "0"]
        }
    }
}

enum SessionBrowser: String, CaseIterable, Sendable {
    case chrome, firefox

    var name: String { self == .chrome ? "Chrome" : "Firefox" }
    var bundleIdentifier: String { self == .chrome ? "com.google.Chrome" : "org.mozilla.firefox" }
}

enum BrowserSession: Sendable {
    case none
    case browser(SessionBrowser)
    case cookies(URL)
}

struct SavedReference: Sendable {
    let folder: URL
    var alreadySaved = false
}

enum DownloadError: LocalizedError, Equatable {
    case message(String)
    case missingTool(String)
    case signIn
    case rateLimit
    case drm
    case playlist
    case incomplete
    case existingFolder
    case changedVideo

    var errorDescription: String? {
        switch self {
        case .message(let text): text
        case .missingTool(let name): "Couldn’t find \(name). Run brew install yt-dlp ffmpeg and try again."
        case .signIn: "The site denied access or the browser session couldn’t be read. Confirm the link opens in your browser and retry with an authorized session."
        case .rateLimit: "The site is limiting requests. Wait and try again later."
        case .drm: "Video References can’t download DRM-protected content."
        case .playlist: "Paste a link to a single video instead of a playlist."
        case .incomplete: "The download didn’t produce a complete media file."
        case .existingFolder: "A folder with this name already exists but isn’t a complete reference. Choose another destination."
        case .changedVideo: "The link returned a different video during the download. Open the link and try again."
        }
    }

    static func fromLog(_ log: String) -> Self {
        let text = log.lowercased()
        if text.contains("drm") { return .drm }
        if text.contains("rate limit") || text.contains("too many requests") ||
            text.firstMatch(of: /\b429\b/) != nil { return .rateLimit }
        if ["sign in", "log in", "login", "cookies", "keychain", "authentication", "captcha",
            "members-only", "private video"].contains(where: text.contains) ||
            text.firstMatch(of: /\b(401|403)\b/) != nil { return .signIn }
        return .message("Couldn’t download this video. Check the link, the site’s availability, and your connection.")
    }
}

enum DownloadProgress: Equatable, Sendable {
    case preparing
    case downloading(Double?)
    case finishing

    static func parse(_ line: String) -> Self? {
        let parts = line.trimmingCharacters(in: .newlines).split(separator: "|", omittingEmptySubsequences: false)
        if parts.first == "VR_POSTPROCESS" { return .finishing }
        guard parts.count == 5, parts[0] == "VR_PROGRESS", ["downloading", "finished"].contains(parts[1])
        else { return nil }
        if parts[1] == "finished" { return .downloading(1) }
        let downloaded = Double(parts[2])
        let total = [parts[3], parts[4]].compactMap { Double($0) }.first { $0.isFinite && $0 > 0 }
        guard let downloaded, downloaded.isFinite, downloaded >= 0, let total else {
            return .downloading(nil)
        }
        return .downloading(min(downloaded / total, 1))
    }
}

struct ToolPaths: Sendable {
    let downloader: URL
    let ffmpeg: URL

    static var searchDirectories: [String] {
        let path = ProcessInfo.processInfo.environment["PATH", default: ""]
        return ["/opt/homebrew/bin", "/usr/local/bin"] +
            path.split(separator: ":").map(String.init).filter { $0.hasPrefix("/") } +
            ["/usr/bin", "/bin"]
    }

    static func resolve(directories: [String] = searchDirectories) throws -> Self {
        func executable(_ name: String) throws -> URL {
            let paths = directories.filter { $0.hasPrefix("/") }.map {
                URL(fileURLWithPath: $0, isDirectory: true).appendingPathComponent(name)
            }
            guard let found = paths.first(where: { FileManager.default.isExecutableFile(atPath: $0.path) })
            else { throw DownloadError.missingTool(name) }
            return found
        }
        return try Self(downloader: executable("yt-dlp"), ffmpeg: executable("ffmpeg"))
    }
}

struct VideoIdentity: Decodable, Equatable {
    let id: String
    let extractor: String

    enum CodingKeys: String, CodingKey {
        case id
        case extractor = "extractor_key"
    }

    func folderName(for mode: MediaMode) -> String {
        func slug(_ text: String, limit: Int) -> String {
            let safe = String(decoding: text.utf8.prefix(limit).map { byte in
                switch byte {
                case 48...57, 65...90, 97...122, 45, 95: byte
                default: 45
                }
            }, as: UTF8.self)
            let trimmed = safe.trimmingCharacters(in: CharacterSet(charactersIn: "-_"))
            return trimmed.isEmpty ? "media" : trimmed
        }
        let identityData = Data("\(extractor.utf8.count):\(extractor)\(id)".utf8)
        let hash = SHA256.hash(data: identityData).prefix(8).map { String(format: "%02x", $0) }.joined()
        return "\(slug(extractor, limit: 28))-\(slug(id, limit: 48))-\(hash)-\(mode.folderSuffix)"
    }
}

private struct VideoMetadata: Decodable {
    let type: String?
    let isLive: Bool?
    let drm: Bool?
    let identity: VideoIdentity?

    enum CodingKeys: String, CodingKey {
        case type = "_type"
        case isLive = "is_live"
        case drm = "has_drm"
    }

    init(from decoder: any Decoder) throws {
        let values = try decoder.container(keyedBy: CodingKeys.self)
        type = try values.decodeIfPresent(String.self, forKey: .type)
        isLive = try? values.decode(Bool.self, forKey: .isLive)
        drm = try? values.decode(Bool.self, forKey: .drm)
        identity = try? VideoIdentity(from: decoder)
    }
}

enum ReferenceDownload {
    private static let shortcutName = "Original video.webloc"
    private static let mediaMarker = "VR_MEDIA|"

    static func arguments(
        link: VideoLink, tools: ToolPaths, session: [String], mode: MediaMode, metadataOnly: Bool
    ) -> [String] {
        let common = [
            "--ignore-config", "--no-plugin-dirs", "--no-cache-dir", "--no-color",
            "--no-playlist", "--playlist-items", "1", "--no-ignore-errors", "--no-allow-unplayable-formats",
            "--ffmpeg-location", tools.ffmpeg.path, "--socket-timeout", "20"
        ]
        let phase = metadataOnly ? ["--skip-download", "--flat-playlist", "--dump-single-json"] :
            mode.arguments + [
                "--output", "media.%(ext)s", "--no-overwrites", "--no-simulate",
                "--newline", "--progress", "--progress-delta", "0.2",
                "--progress-template",
                "download:VR_PROGRESS|%(progress.status)s|%(progress.downloaded_bytes)s|%(progress.total_bytes)s|%(progress.total_bytes_estimate)s",
                "--progress-template", "postprocess:VR_POSTPROCESS|%(progress.status)s",
                "--print", "after_move:\(mediaMarker)%(.{id,extractor_key})j"
            ]
        return common + phase + session + ["--", link.url.absoluteString]
    }

    static func save(
        _ link: VideoLink, mode: MediaMode, in destination: URL, session: BrowserSession = .none,
        tools: ToolPaths? = nil,
        onProgress: @escaping @Sendable (DownloadProgress) -> Void = { _ in }
    ) async throws -> SavedReference {
        let cancellation = DownloadCancellation()
        return try await withTaskCancellationHandler {
            try await withCheckedThrowingContinuation { continuation in
                DispatchQueue.global(qos: .userInitiated).async {
                    continuation.resume(with: Result {
                        try performSave(link, mode: mode, in: destination, session: session, tools: tools,
                                        cancellation: cancellation, onProgress: onProgress)
                    })
                }
            }
        } onCancel: {
            cancellation.cancel()
        }
    }

    private static func performSave(
        _ link: VideoLink, mode: MediaMode, in destination: URL, session: BrowserSession,
        tools proposedTools: ToolPaths?, cancellation: DownloadCancellation,
        onProgress: @Sendable (DownloadProgress) -> Void
    ) throws -> SavedReference {
        let files = FileManager.default
        try cancellation.check()
        let tools = try proposedTools ?? ToolPaths.resolve()
        let stage = destination.appendingPathComponent(".video-\(UUID().uuidString)", isDirectory: true)
        try files.createDirectory(at: stage, withIntermediateDirectories: false,
                                  attributes: [.posixPermissions: 0o700])
        defer { try? files.removeItem(at: stage) }

        let sessionFile: URL?
        let sessionArguments: [String]
        switch session {
        case .none:
            sessionFile = nil
            sessionArguments = []
        case .browser(let browser):
            sessionFile = nil
            sessionArguments = ["--cookies-from-browser", browser.rawValue]
        case .cookies(let source):
            let copy = stage.appendingPathComponent("session.cookies")
            let original = source.resolvingSymlinksInPath()
            guard (try? original.resourceValues(forKeys: [.isRegularFileKey]).isRegularFile) == true
            else { throw DownloadError.signIn }
            try files.copyItem(at: original, to: copy)
            try files.setAttributes([.posixPermissions: 0o600], ofItemAtPath: copy.path)
            sessionFile = copy
            sessionArguments = ["--cookies", copy.path]
        }

        onProgress(.preparing)
        var metadata: VideoMetadata?
        var diagnostics = ""
        let decoder = JSONDecoder()
        let status = try ProcessRunner.run(
            tools.downloader,
            arguments: arguments(link: link, tools: tools, session: sessionArguments, mode: mode, metadataOnly: true),
            workingDirectory: stage, cancellation: cancellation
        ) { line in
            if line.hasPrefix("{"), let value = try? decoder.decode(VideoMetadata.self, from: Data(line.utf8)) {
                metadata = value
            } else {
                appendDiagnostic(line, to: &diagnostics)
            }
        }
        if metadata?.drm == true { throw DownloadError.drm }
        guard status == 0 else { throw DownloadError.fromLog(diagnostics) }
        guard let metadata else { throw DownloadError.incomplete }
        if ["playlist", "multi_video"].contains(metadata.type ?? "") { throw DownloadError.playlist }
        if metadata.isLive == true { throw DownloadError.message("This video is live. Try again after the stream ends.") }
        guard let identity = metadata.identity, !identity.id.isEmpty, !identity.extractor.isEmpty else {
            throw DownloadError.incomplete
        }

        let target = destination.appendingPathComponent(identity.folderName(for: mode), isDirectory: true)
        if files.fileExists(atPath: target.path) {
            return try cancellation.publish { try existingReference(at: target, mode: mode) }
        }

        var downloadedIdentity: VideoIdentity?
        diagnostics = ""
        let downloadStatus = try ProcessRunner.run(
            tools.downloader,
            arguments: arguments(link: link, tools: tools, session: sessionArguments, mode: mode, metadataOnly: false),
            workingDirectory: stage, cancellation: cancellation
        ) { line in
            if let update = DownloadProgress.parse(line) {
                onProgress(update)
            } else if line.hasPrefix(mediaMarker) {
                downloadedIdentity = try? decoder.decode(VideoIdentity.self, from: Data(line.dropFirst(mediaMarker.count).utf8))
            } else {
                appendDiagnostic(line, to: &diagnostics)
            }
        }
        guard downloadStatus == 0 else { throw DownloadError.fromLog(diagnostics) }
        guard let downloadedIdentity else { throw DownloadError.incomplete }
        guard identity == downloadedIdentity else { throw DownloadError.changedVideo }
        if let sessionFile, files.fileExists(atPath: sessionFile.path) { try files.removeItem(at: sessionFile) }

        onProgress(.finishing)
        let entries = try files.contentsOfDirectory(atPath: stage.path)
        guard entries == [mediaName(for: mode)], try validMedia(at: stage, mode: mode) else {
            throw DownloadError.incomplete
        }
        let encoder = PropertyListEncoder()
        encoder.outputFormat = .xml
        try encoder.encode(["URL": link.url.absoluteString])
            .write(to: stage.appendingPathComponent(shortcutName), options: .atomic)

        return try cancellation.publish {
            // Same-volume exclusive rename is atomic and leaves existing folders untouched.
            if renamex_np(stage.path, target.path, UInt32(RENAME_EXCL)) == 0 {
                return SavedReference(folder: target)
            }
            let error = errno
            if error == EEXIST { return try existingReference(at: target, mode: mode) }
            throw POSIXError(POSIXErrorCode(rawValue: error) ?? .EIO)
        }
    }

    private static func appendDiagnostic(_ line: String, to log: inout String) {
        // Keep a bounded diagnostic tail for classification. Never show raw output or session data.
        log = String(log.suffix(8192)) + "\n" + String(line.prefix(2048))
    }

    private static func existingReference(at folder: URL, mode: MediaMode) throws -> SavedReference {
        let folderValues = try? folder.resourceValues(forKeys: [.isDirectoryKey, .isSymbolicLinkKey])
        let shortcut = folder.appendingPathComponent(shortcutName)
        guard folderValues?.isDirectory == true, folderValues?.isSymbolicLink == false,
              try validMedia(at: folder, mode: mode),
              let entries = try? FileManager.default.contentsOfDirectory(atPath: folder.path),
              !entries.contains(where: { $0.hasSuffix(".part") || $0.hasSuffix(".ytdl") }),
              let values = try? shortcut.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false, (values.fileSize ?? 0) <= 65_536,
              let data = try? Data(contentsOf: shortcut),
              let info = try? PropertyListDecoder().decode([String: String].self, from: data),
              let url = info["URL"], (try? VideoLink(url)) != nil
        else { throw DownloadError.existingFolder }
        return SavedReference(folder: folder, alreadySaved: true)
    }

    private static func mediaName(for mode: MediaMode) -> String { "media.\(mode.fileExtension)" }

    private static func validMedia(at directory: URL, mode: MediaMode) throws -> Bool {
        let file = directory.appendingPathComponent(mediaName(for: mode))
        guard let values = try? file.resourceValues(forKeys: [.isRegularFileKey, .isSymbolicLinkKey, .fileSizeKey]),
              values.isRegularFile == true, values.isSymbolicLink == false, (values.fileSize ?? 0) >= 12
        else { return false }
        let reader = try FileHandle(forReadingFrom: file)
        defer { try? reader.close() }
        // Reject empty files and HTML error pages by checking the container signature.
        let header = try reader.read(upToCount: 12) ?? Data()
        guard header.count == 12 else { return false }
        switch mode {
        case .video, .audio:
            // MP4 and M4A are ISO base media files.
            return header[4..<8].elementsEqual("ftyp".utf8)
        case .mp3:
            // ID3v2 tag, or an MPEG audio frame sync (11 set bits).
            let bytes = [UInt8](header)
            return bytes[0..<3].elementsEqual("ID3".utf8) || (bytes[0] == 0xFF && bytes[1] & 0xE0 == 0xE0)
        }
    }
}
