<p align="center"><img src="Docs/Images/icon.png" width="92" height="92" alt="XTerm Pro"></p>
<h1 align="center">XTerm Pro</h1>
<p align="center">Connect to servers, compare terminals, run commands on multiple hosts and transfer files in one native macOS window.</p>
<p align="center">
  <a href="https://github.com/unsafecoffee/XTermPro/releases/latest"><strong>Download for Mac</strong></a> ·
  <a href="Docs/Guide.en.md">User guide</a> ·
  <a href="README.md">简体中文</a> ·
  <a href="LICENSE">MITNC-1.0</a>
</p>

<picture>
  <source media="(prefers-color-scheme: dark)" srcset="Docs/Images/split-en-dark.png">
  <img src="Docs/Images/split-en-light.png" alt="Two SSH panes showing web-01 and web-02, with a disk usage command ready to send to both hosts" width="100%">
</picture>

[Dark theme](Docs/Images/split-en-dark.png) · [Light theme](Docs/Images/split-en-light.png) · The hosts and terminal output are examples.

## Install

XTerm Pro requires **macOS 14 or later**. Both downloads support Apple Silicon and Intel.

1. Download the [DMG](https://github.com/unsafecoffee/XTermPro/releases/latest/download/XTerm-Pro-universal.dmg) or the [ZIP](https://github.com/unsafecoffee/XTermPro/releases/latest/download/XTerm-Pro-universal.zip).
2. In the download folder, run `shasum -a 256 XTerm-Pro-universal.dmg` and compare the result with the matching entry in [SHA256SUMS.txt](https://github.com/unsafecoffee/XTermPro/releases/latest/download/SHA256SUMS.txt). Substitute the ZIP filename if needed.
3. Mount the DMG or extract the ZIP. Drag **XTerm Pro** to Applications.
4. The app starts in Simplified Chinese. Press `⌘,`, open **通用** (General), and select **English**. Press `⌘T` to try a local shell or `⌘N` to save an SSH session. Verify the host fingerprint over a trusted channel before connecting.

**Existing users**  Starting with v1.0.5, use **XTerm Pro → Check for Updates…** to download and install new versions. Daily checks are optional in Settings → About. An update creates a local encrypted recovery point and replaces only the app bundle. For an earlier version, quit and manually replace `XTerm Pro.app` once. Keep the application support directory.

> **Signing**  In-app updates verify a separate update signature. The app uses an ad hoc signature. It has no Apple Developer ID signature or notarization. macOS may block a downloaded copy. You can build locally using the instructions below without disabling system protections.

## Everyday workflows

| Task | How it works |
| --- | --- |
| Manage a server library | Organize sessions with folders, tags and favorites. Optionally select a shared login by IP or at connection time. Search with `⇧⌘F` or press `⌘L` for a temporary connection to `user@host:22`. |
| Reconnect with a saved password | For saved SSH and SFTP sessions with an individual login, the standard password prompt preselects **Remember password**. After a successful login, the app encrypts the password on this Mac. Change the default under **Settings → Connections**. |
| Open a second shell here | Double-click the top tab to open an independent shell in the same directory. SSH tabs reuse the authenticated connection and can outlive the original tab. |
| Split panes and group tabs | Drop a tab at an edge to split, or in the center to join a group. Drag dividers to resize. Neighbors fill the space when a pane closes. Free layout is also available. |
| Send commands | Open the composer with `⌘E` and check the selected hosts. Choose **Run as jobs** for per-host output, exit codes and elapsed time. Each job starts in the login user's default directory. |
| Transfer files | Drop files onto an SSH terminal. If the shell reports its directory using OSC 7, the upload dialog suggests that path. Otherwise select the destination manually. Press `⌘U` for file management and remote editing. |
| Collect files by time | Open **Files → Dual pane → Filter**. Search by name, regex or time range, include subfolders, and download originals or export timestamped text records. |
| Monitor systems | Enable Linux metrics and alerts per session, inspect logs and recordings, or configure tunnels and encrypted backups. |
| Choose a terminal background | Under **Settings → Terminal & input → Background image**, browse 28 offline wallpapers in Genshin, Childhood, Scenery and Solids, or drop in a local image. |

Nested SSH sessions and containers do not change the host that handles file transfers. Verify the destination before uploading.

## Local data

- The default data directory is `~/Library/Application Support/XTerm Pro`. Saved passwords use an encrypted local store outside macOS Keychain. Automatic decryption is on by default. Anyone who obtains both the store and local key material may be able to read saved passwords. Set a master password on shared devices.
- Logging is enabled by default with 30-day retention. Encryption for new logs and session recording are opt-in. Pause logging when handling sensitive output and turn off synchronized input before entering credentials.
- Plain FTP exposes credentials and contents in transit. Prefer SFTP or certificate-verified FTPS. Keep credentials, session exports and raw logs out of public issues.

## Build from source

Install Xcode or Command Line Tools with Swift 6 and the macOS SDK. SwiftTerm and Sparkle are included in the source tree. Building the app does not require a package download.

```sh
git clone https://github.com/unsafecoffee/XTermPro.git
cd XTermPro
./build.command
open "dist/XTerm Pro.app"
```

The script builds both architectures, bundles the credential helper, icon, guides and license notices, and signs the app locally. Run `Scripts/verify test` for the basic test suite. See [Contributing](CONTRIBUTING.md) for the integration suite and packaging steps.

[User guide](Docs/Guide.en.md) · [Security](SECURITY.md) · [Report a bug](https://github.com/unsafecoffee/XTermPro/issues/new/choose) · [Test report in Chinese](Docs/验收报告.md)

Starting with v1.0.1, XTerm Pro's original code and documentation use the [MIT + NO CLAUDE License (MITNC-1.0)](LICENSE). This source-available license excludes specific parties and therefore falls outside [section 5 of the Open Source Definition](https://opensource.org/osd).

Section 2 excludes Anthropic and its affiliates, people acting on their behalf, and systems such as Claude and Claude Code when operating for their benefit. Independent users may choose their own tools for their own non-Anthropic purposes. Redistributed copies and derivative works must retain the section 2 restrictions.

The original MIT license for [v1.0.0](https://github.com/unsafecoffee/XTermPro/blob/v1.0.0/LICENSE) remains unchanged. SwiftTerm retains its [upstream MIT license](Vendor/SwiftTerm-LICENSE.txt). See [Third-party notices](THIRD_PARTY_NOTICES.md).
