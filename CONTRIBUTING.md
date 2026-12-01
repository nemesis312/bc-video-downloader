# Contributing

## Report a bug

Include steps to reproduce, your macOS version, the output of `yt-dlp --version` and the error shown in the app. Redact account information, private or signed links, destination paths, and all session data. Keep cookies and downloaded media out of issues and pull requests.

## Make a change

1. Build with `bash build.sh` and run `bash test.sh`.
2. Verify the behavior you changed. Include a screenshot for visible UI changes.
3. Open a pull request with a short summary and the checks you ran.

## Manual checks

- Launch **Video References.app** and confirm that the link, format and destination controls are visible.
- Save a video you have permission to download. Check the media and the original-link shortcut, then save it again and check **Already saved**.
- Save the same video in the other mode. Verify that both references are present.
- Cancel while a video is downloading or being converted. Verify that no partial folder remains.
- Relaunch and check the destination is remembered. For sign-in changes, retry with a session you control.

To run the optional live test, which downloads both modes to a temporary folder and removes them afterwards, pass an authorized public video URL:

```sh
bash test.sh --live 'https://www.youtube.com/watch?v=VIDEO_ID'
```

The live test requires network access and installed yt-dlp and FFmpeg tools. Keep generated bundles and build output local.
