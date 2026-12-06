<p align="center"><img src="Assets/AppIcon.png" width="128" alt="Video References app icon"></p>
<h1 align="center">Video References</h1>
<p align="center">Save a video or its audio to a folder on your Mac.</p>

Paste a direct video link, pick a folder, and save a playable reference with a Finder shortcut back to the source. Video References is a native SwiftUI app that uses [yt-dlp](https://github.com/yt-dlp/yt-dlp) and [FFmpeg](https://ffmpeg.org/).

## Build and run

You’ll need **macOS 14 or later**, **Swift 6** (Xcode or Command Line Tools), and **Homebrew**.

```sh
brew install yt-dlp ffmpeg
git clone https://github.com/nemesis312/bc-video-downloader.git
cd bc-video-downloader
bash build.sh
open "Video References.app"
```

The build creates an ad-hoc signed app bundle for the Mac’s current architecture. Quit the app before reopening a rebuilt copy. Keep yt-dlp current if a supported site changes.

## Save a reference

1. Paste an HTTP(S) link to a single video you have permission to download.
2. Choose **Video (MP4)**, **Audio (M4A)** or **Audio (MP3, VBR V0)** and pick a destination. The app remembers your last folder.
3. Click **Save Reference**. Use **Cancel** to stop the download and remove its temporary files, or **Open Saved Folder** when it finishes.

Video prefers H.264 and AAC when the site offers them for QuickTime compatibility. The progress bar can restart for a second stream and becomes indeterminate while FFmpeg finishes. A multi-video playlist is rejected. A direct video link with a playlist parameter is treated as one video.

The saved folder has a stable name based on the source and mode, and contains `media.mp4`, `media.m4a` or `media.mp3` plus `Original video.webloc`. Saving the same video and mode to the same destination shows **Already saved**. You can save every mode without a conflict.

### Browser sign-in

For videos you’re authorized to access, open **Browser sign-in** and choose **Chrome** or **Firefox**. Use **Open Link in…** to confirm the video is available in that browser. Chrome may ask for macOS Keychain access. With **Browser** set to **None**, you can select a Netscape-format cookies file. The app uses a temporary copy and removes it before publishing a completed download. Session choices last until you quit the app.

Video References supports public or authorized content available through yt-dlp. It does not bypass DRM or paywalls.

## Tests and contributing

Run `bash test.sh` for offline tests with a local downloader stub. See [CONTRIBUTING.md](CONTRIBUTING.md) for the optional live test and UI checks. The project is licensed under the [MIT License](LICENSE).
