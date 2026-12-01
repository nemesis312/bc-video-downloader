import AppKit
import SwiftUI

@main
struct VideoReferencesApp: App {
    var body: some Scene {
        Window("Video References", id: "references") {
            ReferencesView()
        }
        .windowResizability(.contentSize)
    }
}

private struct ReferencesView: View {
    @AppStorage("destinationPath") private var destinationPath = ""
    @FocusState private var linkFocused: Bool
    @State private var link = ""
    @State private var mode = MediaMode.video
    @State private var browser: SessionBrowser?
    @State private var cookies: URL?
    @State private var optionsExpanded = false
    @State private var linkError: String?
    @State private var error: String?
    @State private var saved: SavedReference?
    @State private var progress = DownloadProgress.preparing
    @State private var cancelled = false
    @State private var cancelling = false
    @State private var work: Task<Void, Never>?

    var body: some View {
        VStack(alignment: .leading, spacing: 22) {
            VStack(alignment: .leading, spacing: 6) {
                Text("Video References")
                    .font(.largeTitle.weight(.semibold))
                    .accessibilityAddTraits(.isHeader)
                Text("Save a video or its audio to a folder on your Mac.")
                    .foregroundStyle(.secondary)
            }

            VStack(alignment: .leading, spacing: 16) {
                VStack(alignment: .leading, spacing: 6) {
                    Text("Video link").font(.headline)
                    TextField("https://www.youtube.com/watch?v=…", text: $link)
                        .accessibilityLabel("Video link")
                        .textFieldStyle(.roundedBorder)
                        .focused($linkFocused)
                        .onChange(of: link) { _, _ in linkError = nil }
                    if let linkError { Text(linkError).foregroundStyle(.red) }
                }

                Picker("Format", selection: $mode) {
                    ForEach(MediaMode.allCases, id: \.self) { mode in
                        Text(mode.label).tag(mode)
                    }
                }
                .pickerStyle(.segmented)

                VStack(alignment: .leading, spacing: 6) {
                    Text("Save to").font(.headline)
                    HStack(spacing: 10) {
                        Image(systemName: "folder").accessibilityHidden(true)
                        Text(destinationPath.isEmpty ? "Choose a destination folder" : destinationPath)
                            .lineLimit(2)
                            .truncationMode(.middle)
                            .help(destinationPath)
                            .frame(maxWidth: .infinity, alignment: .leading)
                        Button("Choose Folder…", action: chooseDestination)
                    }
                }

                signInOptions
            }
            .disabled(work != nil)

            Divider()
            resultControls
        }
        .controlSize(.large)
        .padding(28)
        .frame(width: 540)
        .onAppear { linkFocused = true }
        .onDisappear { work?.cancel() }
    }

    private var signInOptions: some View {
        DisclosureGroup("Browser sign-in", isExpanded: $optionsExpanded) {
            VStack(alignment: .leading, spacing: 10) {
                Text("Use an existing session for a video you’re authorized to access.")
                    .foregroundStyle(.secondary)
                HStack {
                    Picker("Browser", selection: $browser) {
                        Text("None").tag(nil as SessionBrowser?)
                        ForEach(SessionBrowser.allCases, id: \.self) { browser in
                            Text(browser.name).tag(Optional(browser))
                        }
                    }
                    .fixedSize()
                    .onChange(of: browser) { _, selection in
                        if selection != nil { cookies = nil }
                    }
                    if let browser {
                        Button("Open Link in \(browser.name)") { openLink(in: browser) }
                            .disabled((try? VideoLink(link)) == nil)
                    }
                }
                if browser == nil {
                    HStack {
                        Button("Choose Cookies File…", action: chooseCookies)
                        if let cookies {
                            Text(cookies.lastPathComponent).lineLimit(1).truncationMode(.middle)
                            Button("Remove") { self.cookies = nil }
                        }
                    }
                }
            }
            .padding(.top, 8)
        }
    }

    private var resultControls: some View {
        VStack(alignment: .leading, spacing: 12) {
            if let error {
                Label(error, systemImage: "exclamationmark.circle")
                    .foregroundStyle(.red)
                    .textSelection(.enabled)
                    .fixedSize(horizontal: false, vertical: true)
            }
            if let saved {
                Label(saved.alreadySaved ? "Already saved" : "Saved", systemImage: "checkmark.circle")
            } else if cancelled {
                Text("Cancelled").foregroundStyle(.secondary)
            }
            HStack(spacing: 12) {
                if work != nil {
                    progressView.frame(maxWidth: .infinity)
                    Button("Cancel", action: cancel)
                        .keyboardShortcut(.cancelAction)
                        .disabled(cancelling)
                } else {
                    if let saved {
                        Button("Open Saved Folder") { NSWorkspace.shared.open(saved.folder) }
                    }
                    Spacer()
                    Button("Save Reference", action: save)
                        .buttonStyle(.borderedProminent)
                        .keyboardShortcut(.defaultAction)
                        .disabled(link.trimmingCharacters(in: .whitespacesAndNewlines).isEmpty)
                }
            }
        }
    }

    @ViewBuilder private var progressView: some View {
        if cancelling {
            ProgressView("Cancelling…")
        } else {
            switch progress {
            case .preparing:
                ProgressView("Preparing…")
            case .downloading(let fraction):
                if let fraction {
                    ProgressView(value: fraction) {
                        Text("Downloading…")
                    } currentValueLabel: {
                        Text(fraction, format: .percent.precision(.fractionLength(0)))
                    }
                } else {
                    ProgressView("Downloading…")
                }
            case .finishing:
                ProgressView("Finishing…")
            }
        }
    }

    private func chooseDestination() {
        let panel = NSOpenPanel()
        panel.title = "Choose a destination folder"
        panel.prompt = "Choose"
        panel.canChooseFiles = false
        panel.canChooseDirectories = true
        panel.canCreateDirectories = true
        if !destinationPath.isEmpty {
            panel.directoryURL = URL(fileURLWithPath: destinationPath, isDirectory: true)
        }
        if panel.runModal() == .OK, let folder = panel.url { destinationPath = folder.path }
    }

    private func chooseCookies() {
        let panel = NSOpenPanel()
        panel.title = "Choose a Netscape cookies file"
        panel.prompt = "Choose"
        if panel.runModal() == .OK { cookies = panel.url }
    }

    private func openLink(in browser: SessionBrowser) {
        guard let url = try? VideoLink(link).url else { return }
        guard let application = NSWorkspace.shared.urlForApplication(withBundleIdentifier: browser.bundleIdentifier) else {
            error = "\(browser.name) isn’t installed."
            return
        }
        Task {
            do {
                _ = try await NSWorkspace.shared.open([url], withApplicationAt: application, configuration: .init())
            } catch {
                self.error = "Couldn’t open \(browser.name)."
            }
        }
    }

    private func save() {
        saved = nil
        error = nil
        linkError = nil
        cancelled = false
        let request: VideoLink
        do {
            request = try VideoLink(link)
        } catch {
            linkError = error.localizedDescription
            linkFocused = true
            return
        }
        if destinationPath.isEmpty { chooseDestination() }
        guard !destinationPath.isEmpty else { return }

        let destination = URL(fileURLWithPath: destinationPath, isDirectory: true)
        let selectedMode = mode
        let session = browser.map(BrowserSession.browser) ?? cookies.map(BrowserSession.cookies) ?? .none
        let updates = AsyncStream<DownloadProgress>.makeStream(bufferingPolicy: .bufferingNewest(1))
        progress = .preparing
        work = Task {
            let monitor = Task { for await update in updates.stream { progress = update } }
            defer {
                updates.continuation.finish()
                monitor.cancel()
                work = nil
                cancelling = false
            }
            do {
                saved = try await ReferenceDownload.save(request, mode: selectedMode, in: destination, session: session) {
                    updates.continuation.yield($0)
                }
            } catch is CancellationError {
                cancelled = true
            } catch DownloadError.signIn {
                optionsExpanded = true
                error = DownloadError.signIn.localizedDescription
            } catch {
                self.error = error.localizedDescription
            }
        }
    }

    private func cancel() {
        cancelling = true
        work?.cancel()
    }
}
