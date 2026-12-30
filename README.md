<p align="center">
  <img src="assets/appshot.png" width="100" height="100" alt="AppShot logo">
</p>

<h1 align="center">AppShot for Orca</h1>

<p align="center">
  Press both <kbd>⌘</kbd> keys to attach the frontmost Mac window to your Orca chat.<br>
  <strong>You review the draft and decide when to send.</strong>
</p>

<p align="center">
  <a href="#install">Install</a> ·
  <a href="#capture-a-window">Capture a window</a> ·
  <a href="#chat-destinations">Chat destinations</a> ·
  <a href="#privacy">Privacy</a> ·
  <a href="#troubleshooting">Troubleshooting</a>
</p>

<p align="center">
  <img src="assets/quick-start.gif" width="840" alt="An illustrated demo of pressing both Command keys to capture a weekly traffic chart, then typing a question alongside the screenshot in an unsent Orca draft.">
  <br>
  <sub>Illustrated walkthrough with sample data. The question is typed by the user.</sub>
</p>

## Install

You’ll need **macOS 14.2 or later**, **Orca 1.4.300 or later**, the Orca CLI and Apple’s Xcode Command Line Tools. If the Swift compiler is missing, run `xcode-select --install`.

1. Run the following command in Terminal to install the latest tagged release from GitHub.

   ```sh
   orca plugin install Cemvegas/appshot-for-orca --json
   ```

2. For a local installation instead, extract the [release archive](https://github.com/Cemvegas/appshot-for-orca/releases/latest) and run `orca plugin install . --json` in the folder containing `orca-plugin.json`. Choose one installation method to avoid running two shortcut listeners.
3. Review the access request. If you trust the code, run the approval command printed by Orca. AppShot runs a [Node.js worker](src/worker.mjs) with your account’s access and compiles its [Swift helper](native/Pencere.swift) locally on first use.
4. Open **AppShot for Orca** in the sidebar. Click **Request permissions** if prompted, grant access in **System Settings → Privacy & Security**, then click **Refresh**.
5. The shortcut starts automatically when Orca loads AppShot. If the panel shows **Off**, click **Enable shortcut** to turn it on. Use **Test capture** to check a red and blue sample window without touching your clipboard or draft.

| macOS permission | What it enables |
| --- | --- |
| Screen & System Audio Recording | Capturing the frontmost window with the global shortcut. AppShot captures a still image and records no audio. |
| Accessibility | Identifying the selected chat, focusing its message box and pasting the screenshot. |

## Capture a window

1. Select a chat in Orca. The default destination is **Selected chat**.
2. Bring the window you want to share to the front. Press and release **left ⌘ and right ⌘ together**. On compact keyboards, set **Global shortcut** to <kbd>⌃</kbd> + <kbd>⌥</kbd> + <kbd>⌘</kbd>.
3. Check the thumbnail in the draft. Add your question, remove the attachment or capture another window.

**Prefer a picker?** Click **Choose window** or press <kbd>⌘</kbd> + <kbd>⌥</kbd> + <kbd>⇧</kbd> + <kbd>P</kbd>. The macOS picker lets you select one window and skips text extraction.

You can close the sidebar. The shortcut stays active until you quit Orca or disable AppShot. When you reopen Orca, the shortcut starts again automatically.

To keep the shortcut off across restarts, choose **Disable shortcut** in the sidebar, the command palette or the Mac menu bar. Choose **Enable shortcut** to turn it back on.

### Capture feedback

A green check means AppShot confirmed the attachment in your draft. A blue clipboard means **Clipboard only** succeeded. Warnings explain what to do next and disappear automatically. If delivery is uncertain, check the draft before pasting again.

Under **Notifications**, choose **All** (default), **Errors only** or **Off**. **Last capture** in the sidebar shows the latest result and time even when notifications are off. Cancelling the picker or text preview and running **Test capture** leave that result unchanged.

## Chat destinations

| Destination | Where the screenshot goes |
| --- | --- |
| **Selected chat** | The chat selected when you start capturing. If a file tab is active, AppShot tries to restore the most recent open chat in that tab group. |
| **Automatic** | A recently active chat, or a new agent tab after 60 seconds without detected chat activity. |
| **New agent tab** | A fresh draft. Consecutive captures within 60 seconds can share that draft. |
| **Clipboard only** | A PNG on the clipboard. Orca stays in the background if you’re using another app. |

Opening a new tab requires Orca’s default ⌘⌥T shortcut and a default agent that opens a chat.

## Privacy

- **Clipboard.** Each capture replaces the clipboard contents. Clipboard managers may retain copies.
- **Storage.** AppShot keeps no screenshot archive and makes no network requests. Orca can store pasted attachments on disk, even before you send a message.
- **Window text.** **Preview window text** is off by default. When enabled for shortcut captures, it can include offscreen information. Review the text before choosing **Include text**. Approved text appears below the screenshot in the same PNG.
- **Chat selection.** AppShot uses macOS Accessibility and reads tab layout data from Orca’s local `profile-state.db` in read-only mode. It uses tab and session identifiers to check the destination. If layout data is unavailable, **Selected chat** can use a stable window, selected tab and message box.
- **Local files.** The compiled helper, cached settings, listener state and latest delivery result are under `~/Library/Caches/local.pencere/`. The `last-capture.json` file holds only the latest outcome code and timestamp. The separate `last-result` file holds one diagnostic status code. AppShot remembers your choice to disable the shortcut using an empty file at `~/Library/Application Support/local.pencere/shortcut-disabled`. The internal plugin ID remains `pencere` for compatibility.

## Troubleshooting

| Symptom | What to try |
| --- | --- |
| The shortcut does nothing | Click **Refresh** in the sidebar. If the shortcut is **Off**, click **Enable shortcut**. Check permissions and try **Test capture**. |
| The listener stopped unexpectedly | AppShot retries after 1, 3 and 10 seconds. If all three attempts fail, choose **Enable shortcut** to try again. |
| AppShot says it couldn’t attach the screenshot | If AppShot suggests ⌘V and the screenshot is still on the clipboard, paste in the intended chat. If the clipboard changed, capture the window again. |
| AppShot can’t confirm the attachment | Check the draft for a thumbnail before pasting again. AppShot never retries the paste command automatically. |
| Orca can’t open a new agent tab | Check the ⌘⌥T binding or use **Selected chat**. |

AppShot is designed for one Orca profile and one tab group. It recognizes English and Turkish message boxes. Changes to Orca’s accessibility tree or internal layout format can affect automatic pasting.

## Development

Run the following checks from the plugin directory on macOS.

```sh
orca plugin types . --json
orca plugin validate . --json
orca plugin test . --json
orca plugin check . --json
bash tests/run.sh --retry

swiftc -swift-version 5 native/Pencere.swift -o /tmp/AppShot-test
/tmp/AppShot-test unit
/tmp/AppShot-test test
```

When reporting a problem, include your macOS and Orca versions, the destination mode, the capture method and the latest result code. Remove private data from any screenshots.

## License

[MIT](LICENSE) © 2026 Cemvegas

AppShot for Orca is an independent community plugin.
