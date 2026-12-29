# XTerm Pro User Guide

## First connection

XTerm Pro runs on macOS 14 or later. The initial language is Simplified Chinese. In `⌘,` open 通用 (General), select English, choose your theme and click 完成 (Done). The sidebar manages sessions. The top bar switches between terminals, files, monitoring, logs and settings.

### Save or discard settings

Switching categories in the sidebar keeps your edits together. Click **Done** to save them or **×** in the upper-right corner to discard them immediately. Both return to your previous page and keep existing connections open. Press `⌘Q` to quit XTerm Pro.

Manual backups, restores, cache cleanup and changes saved in separate session or credential editors take effect independently. Closing Settings does not undo them.

In **Settings → About**, choose **Project license** for MITNC-1.0 or **Third-party licenses** for the SwiftTerm and Sparkle notices. All three are available offline.

### Check for updates

Starting with v1.0.5, choose **XTerm Pro → Check for Updates…** or **Settings → About → Check Now**. Earlier versions need one manual upgrade. Run the app from Applications.

Daily checks are off by default. If enabled, the app checks the public GitHub release at most once every 24 hours while running and unlocked. It only notifies you. Checking requires no login and sends no sessions, passwords or logs.

Disconnect terminals and tunnels, save edits and let transfers, batch commands and backups finish. Choose **Update…** and confirm the download. After signature verification, choose **Install and Restart** or **Later**. Later cancels this installation. You can check again when ready.

Only the application bundle is replaced. Servers, credentials, master password, settings, custom backgrounds, history, transfers and logs stay in their original locations. Confirming the download creates an encrypted recovery point. If that fails, the update stops. Open **Settings → Backup & restore → Recovery points** and look for a file starting with BeforeUpdate. It contains sessions, credentials, portable preferences and command history. It needs the original local library for decryption. To move to another Mac, make a separate password-protected backup.

### Try the local shell

Press `⌘T` for a local zsh login shell. Run `echo hello`. This terminal runs on your Mac.

Hold `⌘` and scroll with the mouse wheel or two fingers on the trackpad to temporarily resize the text in the pane under the pointer. Release `⌘` to scroll through terminal history or navigate the current file in Vim or less. You can also use `⌘=` and `⌘-`. Press `⌘0` in a zoomed pane to restore its configured font size.

### Choose a background

Open **Settings → Terminal & input → Background image** to browse 28 offline wallpapers. Choose from **Genshin** (8 individual portraits), **Childhood** (4), **Scenery** (8) and **Solids** (8). Browsing a category keeps your current selection. Click a thumbnail to preview it, then click **Done** to apply it to terminals and the start page. Click **×** to discard changes. Settings reopens on the category of your selected wallpaper.

Solid colors use the exact color shown on each swatch and the corresponding light or dark terminal text palette. The app theme stays the same. Choose **Default** to return to the background configured in **Text & colors**.

Choose a local image or drop it onto the card. After trying a built-in background, select **My image** to return to your last import. XTerm Pro keeps one local copy on this Mac. Changes to this copy, including removal, take effect when you click **Done**. Your original stays intact.

For illustrations, scenery and imported pictures, adjust opacity beside the preview. Choose **Fill** to cover the pane, **Fit** to show the entire image, or **Stretch** to match the pane’s proportions. Switching to a solid preserves these settings.

### Connect to a server

Press `⌘N` to create a session. Enter a name, host and port, select SSH and a login method, then save and connect. Verify the first host fingerprint with your administrator over a trusted channel. Cancel if the identity is uncertain.

Press `⌘L` for a temporary SSH session. Enter a host, `user@host`, `host:port` or `user@host:port`. Use brackets around IPv6 addresses with a port. A quick connection only enters the session tree when explicitly saved.

### Reuse one login

Shared credentials are optional. You can always sign in individually. If you have no shared credentials, Quick Connect and the password dialog show no credential menu.

To reuse an account, choose **Session → Shared credentials**. To avoid typing its password again, enable **Remember password**, enter the password and save. **Saved password** confirms storage. The linked count refers to saved sessions that reference this account.

- **Set default** preselects a credential for new SSH and SFTP sessions. Existing sessions keep their settings. Edit a saved session to link it. Future password changes apply to linked sessions on their next login.
- In **Quick Connect** (`⌘L`), enter `192.0.2.10` or `root@192.0.2.10:22`. An explicit username can match the default. A different username takes precedence. Confirm the destination before using a global default. Use the key menu to select a credential for this connection or choose **Individual login**.
- To limit automatic selection to trusted IP addresses, expand **Auto-select by IP (optional)** in the credential editor. Enter addresses or networks such as `192.0.2.10, 192.0.2.128/25`. Quick Connect uses a matching account without a separate account confirmation. The most specific IPv4 or IPv6 range wins. Hostnames, SSH aliases and FTP do not trigger IP rules.
- The standard password prompt starts with manual input. When a saved password is available, select it from the menu to use it once. For a different SSH username, **Reconnect** starts a fresh connection with that account. The saved session stays unchanged.

Always verify the host fingerprint on first connection. One-time codes and private-key passphrases retain their own prompts.

## Sessions and accounts

### Find hosts quickly

Press `⇧⌘F` to search names, addresses, tags and notes. Separate words with spaces to require all terms. Double-click to connect. Drag folders or sessions to reorganize them. Right-click for IP copy, editing and duplication.

Hold Command to select several sessions. In bulk edit, tick only the fields you intend to change. Changing the shared credential replaces individual login settings. Review the number of affected hosts first.

### Authentication

Choose password, key file, SSH Agent, keyboard-interactive or automatic authentication. Enter one-time codes for each challenge. The system OpenSSH client may apply your local SSH configuration or host aliases. The app saves credentials outside macOS Keychain.

### Remember or forget a password

Open a saved SSH or SFTP session with an individual login from the sidebar. The standard password prompt preselects **Remember password**. After successful authentication, XTerm Pro encrypts the password on this Mac. Reopen the same session from the sidebar to reuse it, even after quitting the app. Passwords typed only into an earlier version’s login prompt must be entered once more.

- Clear the checkbox for a single login. To change the default, open **Settings → Connections → Remember passwords by default**. Turning it off keeps existing passwords.
- To forget a password, right-click the session, choose **Edit session → Connection**, clear **Remember password** and save. You can also enter a replacement here.
- For Quick Connect, select **Save session and remember password** to add the session to the sidebar. Saving a shared password requires an explicit selection and applies to every linked session. Manage it under **Session → Shared credentials**.
- Canceled or unsuccessful logins do not save the entered password. The switch does not apply to fingerprints, one-time codes, key passphrases or custom interactive challenges. To remember a key passphrase, change the session or shared identity settings.

If a required credential or key is missing after migration, relink it before connecting. Keep passwords out of command text, labels, snippets and notes.

### Connection policy

Keepalive and reconnect have separate settings. Keepalive defaults to 30 seconds. Automatic retries are off initially. Check authentication or host identity errors manually. The default limit is four concurrent login attempts.

## Tabs and layouts

Press `⌘D` for side by side, `⇧⌘D` for stacked panes or `⇧⌘0` for one pane. You can also drag a tab directly. Docking is the default. A blue preview shows the result before you release the mouse.

- **Split.** Drop a tab near the left, right, top or bottom edge of a terminal. Move to the outside edge of the workspace to span multiple panes.
- **Group tabs.** Drop a tab in another pane's center or tab strip. Each group has its own active tab. The pane count at the top opens a menu of all tabs.
- **Resize.** Drag a divider and release to resize. Double-click it to balance the two sides. Double-click empty space on a tab strip or use its zoom button to maximize or restore the pane. Drag the empty space to move its active tab.
- **Close.** Click × to close a tab. Its group shows another tab if available. When the last tab leaves, a neighbor takes the space. A single remaining group expands to fill the workspace.

To keep a log above two terminals, drag the log tab to the top edge, then drag one of the bottom tabs to the right edge of the bottom pane. With three terminals, **Split → Tile all** creates the same arrangement.

Press `Esc` to cancel a drag. Use the undo arrow to reverse a layout change within the window. Drag a tab to another window or out of the window to carry its live session and scrollback with it. Undoing a layout change cannot reopen a closed session.

### Arrange panes freely

Turn off **Docked panes** or select **Split → Free layout**. Drag a pane title to move it or the bottom-right grip to resize it. Panes can overlap or leave gaps. Enable **Snap floating panes** to split at an edge or swap in the center. Hold `⌥` to suspend snapping. Enabling docking again tiles the visible panes.

### Open another shell in the same directory

Double-click a **tab label**. A new tab opens on its right. For example, after `cd /var/log` in the original tab, run `pwd` in the new one to see `/var/log`. Each shell can change directories and run commands independently. The new tab keeps the name, color and text size. Running programs stay in the original shell and commands are never replayed.

Local tabs launch another zsh. SSH tabs reuse the authenticated connection without saving or re-entering a password. Closing either tab leaves the other running. Losing the connection affects all tabs sharing it. Right-click and choose **Open separate connection** for an independent login.

The server must allow additional SSH channels. XTerm Pro uses the shell's directory report or tries a separate directory query on Linux. If the path remains unknown, return to an idle prompt on the original host and confirm the directory query. Canceling the query or losing access to that directory will never silently open the home folder. Nested logins, elevated shells and containers cannot be duplicated.

Drag a tab along the tab bar. A blue line marks the insertion point. Drop it in the empty space to the right of the last tab to move it to the end. If the tabs overflow, pause at either edge while dragging to reveal hidden tabs one by one. Press `Esc` to cancel. Reordering tabs within one group keeps the active session and pane layout unchanged.

When closing an active tab, select **Remember this choice** and click **Disconnect & close** to skip future single-tab prompts on this Mac. Click **Cancel** or press `Esc` to keep the session open and leave the preference unchanged. To restore the prompt, turn on **Settings → General → Confirm before closing a single tab** and click **Done**. Closing a group, closing a window and quitting the app still follow **Confirm before closing active sessions**.

To compare two shells, start in single-pane view, double-click a top tab and drag the new tab to the right edge of the terminal. The original stays on the left and the duplicate opens on the right. Drag a tab outside the window to open it in a separate window. Right-click to rename, pin, change color or close a group of tabs.

In Terminal, click **Toggle sidebar** next to the window controls or press `⌘B` to hide or show the sidebar. The XTerm Pro title sits above the search box when the sidebar is open and returns to the top bar when it is closed.

### Copy and paste

Selection copies by default. Right-click pastes. Hold Shift and right-click for the context menu. Under Terminal & input, adjust mouse behavior, scrollback, cursor, highlight terms and UTF-8 or GBK encoding. Press `⌘F` to find text.

**Double-click selection**　Double-click any part of `/home/storage/log`, including a slash, to select the entire path. The default rule also selects `192.0.2.8:22`, `12:34:56` and `服务：正常` as individual units, even across soft wraps. Drag to select just part of the text.

Under **Settings → Terminal & input → Double-click selection**, edit the regular expression and try it on sample text. Each preview item is one match. Sample text is never saved. For example, use `\w+` to select just `storage` inside the path above. Click **Done** to apply the rule to open terminals. The reset button next to **Pattern** restores the default. When the rule is off or no match covers the click, the terminal uses its original word selection.

Review multi-line pastes before sending. Inserting multiple lines without execution requires bracketed paste support on the target.

### Find commands by prefix

At a shell prompt, type `ss` and press `PageUp` to find an earlier command starting with `ss`. Repeat to go back further. `PageDown` moves toward newer matches. On compact Mac keyboards use `Fn ↑` and `Fn ↓`. Hold `Shift` with either page key to scroll regular terminal output, or use the mouse wheel.

**In the terminal** the running program receives the page keys. Vim handles its own paging. Your local or remote shell controls history search, cursor placement and what happens after the newest match. XTerm Pro leaves server configuration files untouched.

**In the composer** press `⌘E` and enter a prefix. `PageUp` and `PageDown` use the text before the cursor to search single-line commands recorded on this Mac for the current host. An empty prefix matches all such commands. Moving past the newest match restores your draft. Browsing sends nothing. The ordinary up and down arrows still browse the full history.

If the shell has no prefix bindings, you can run the matching pair below in that session. These bindings last for the current shell only.

**Bash (Readline)**

`bind '"\e[5~": history-search-backward'`

`bind '"\e[6~": history-search-forward'`

**Zsh (ZLE)**

`bindkey '^[[5~' history-beginning-search-backward`

`bindkey '^[[6~' history-beginning-search-forward`

### Workspaces

Use Session → Workspaces to save the layout. Docked layouts remember tab order, selection in each pane and divider ratios. Free layouts remember relative positions, sizes, stacking order and snapping. Startup can show the home page, a local shell, restored tabs or restored connections. Restoring a layout does not resume remote processes, temporary shell state or synchronized typing.

## Broadcast and jobs

### Choose targets

Press `⌘E` for the composer. Choose the current session, selected sessions, visible panes, current window, a folder or all connected sessions. Local and remote terminals have separate selections. Review the count, markers and list of targets.

New connections are excluded from existing selections. Reconnecting a target requires a new selection. By default, sending resets the selection to the current session.

### Try a read-only job

Select two connected SSH tabs and enter `hostname`. Interactive mode sends text to the existing terminals. Sent means the input was delivered. To see separate output, errors, exit codes and durations, choose Run independently from the composer menu.

Independent jobs start as the original login user in the default directory. They do not inherit interactive `cd`, nested SSH, privilege changes or temporary variables. Timeout defaults to 30 seconds. After a cancellation or timeout, verify remote state before retrying.

### Keyboard input

Enter sends the current line. Shift and Enter insert a line break. `⌘↩` sends all lines. Up and Down recall history. Esc returns to the terminal. The menu controls text-only mode, retention and automatic tiling.

Synchronized typing sends keystrokes as you type. Check every terminal is at a normal prompt first. Turn it off before entering secrets. The app pauses on recognized authentication prompts and full-screen programs. Custom prompts may be missed and previously transmitted input cannot be recalled.

## Files and folders

### Drop on a terminal

Drag files or folders from Finder. Review the actual file endpoint and remote folder before starting. The default uses the current directory reported through OSC 7. You can set a fixed folder or always ask in File transfer settings.

Without a directory report, choose Read current directory at an idle prompt. Review the query before sending it. It needs `pwd`, `od`, `tr` and `sed`. You can also browse or enter an absolute path. No shell startup files are changed.

Nested SSH, switched users and containers do not redirect the app’s file connection, tunnels or monitoring. Open a separate session to manage the second machine. After leaving a nested shell, verify the original host and user before confirming your return.

### File manager

Press `⌘U`. Choose dual panes, a bottom panel or a side panel. Drag local items to the remote pane to upload. Drag back to download. Transfer buttons, clipboard and Finder drops are also available.

File-to-terminal and terminal-to-file following are separate options. The former sends a directory change at a recognized idle prompt. The latter needs reliable shell reports. File operations use the displayed path.

### Find files around an incident

1. Open **Files → Dual pane**. Choose the receiving folder on the left. In the remote pane open the directory, click **Filter** and enter a filename fragment. Use `.*` for a regular expression such as `^app.*\.log`. Enable **Subfolders** to include nested paths. The sliders button also lets you include the same path on other connected sessions, up to 16 in total.
2. Choose **Automatic**. Enter a time and the number of minutes before and after it, or select a start and end time. Both endpoint seconds count. The default window is five minutes each way. Files match when the timestamp or time interval in the name overlaps the window. A date alone covers the whole day.
3. For active files without dates in their names, enable **Sample undated files**. Choose **File contents** to use sampling regardless of the name. **Modified** uses the file's modification time. Check **Uncertain** for missing timestamps or unavailable samples. Estimates assume that the records are in order. For out-of-order or recently rotated logs, refresh and download originals by name.
4. Use Command or Shift to select files. Download to the left pane or drag them into Finder. The app preserves relative paths and separates hosts. Built-in downloads rename duplicates. With a time window active, **Export range** streams matching text records and their continuation lines to separate `.filtered.log` files. Archives, binary files and files without matches are skipped. Download archives intact.

Local time is the default. Under the sliders, enter a zone such as `UTC`, `+08:00` or `Asia/Shanghai`. Explicit record offsets take precedence. Common calendar dates, compact timestamps and Unix seconds or milliseconds are recognized. A custom format can look like `dd/MM/yyyy HH:mm:ss,SSS`.

Opening the filter or typing does not scan the server. Each press of **Filter** reads the remote directory again, including new archives and changes to active files. A search examines up to 50,000 entries. Per session the search visits up to 512 directories, 32 levels deep, and samples up to 32 files at 8 KiB per end. The line limit is 2 MiB.

The default export reads every line up to the file size at the start of the transfer. For chronological logs, open the sliders and enable **Speed up ordered log exports** before applying the filter. The app locates the time range in SFTP text files of at least 8 MiB and keeps whole records and continuation lines. Ambiguous or out-of-order samples trigger a full read. Sampling cannot detect every inversion, so leave this option off for merged or unordered logs. FTP, FTPS and small files use the full read.

After a failed built-in download or export, reconnect to the original host and retry from the queue. Only unfinished files are read again. Completed outputs stay in place and the time window and relative paths are preserved. Up to 50,000 outstanding files are retained in memory. Run a new search after cancelling, removing a task or quitting.

### Multiple machines

Under Files → Batch, select connected sessions or a group. Offline hosts require additional confirmation. For a shared remote path, choose a local folder for per-host download directories. Review each result and retry failed tasks separately.

## Transfer protocols

### Select a protocol

SSH can reuse the login for SFTP. Standalone SFTP sessions are available. FTP sends credentials and contents in cleartext. Prefer SFTP or certificate-verified FTPS if supported. Explicit and implicit FTPS are available.

Legacy SCP transfers bytes through system SCP. It still requires SFTP for metadata, directories and staging. Use SFTP for special paths, pause and resume.

For Zmodem select Send or Receive in the SSH terminal menu or file panel. The app calls remote rz or sz on a dedicated SSH channel. No local installation is needed. Each task handles a regular file under 4 GiB and protects existing files. Manually typing rz or sz does not activate this feature.

### Track progress

The queue shows speed, progress, estimated time and outcome. Replace, skip or rename conflicts. Folders merge their contents. Normal transfers reject symbolic links and special files. Split very large folders into smaller jobs of up to 50,000 entries each.

Integrity checks are on by default. When server-side SHA-256 is unavailable, verification can require another download. Zmodem reports frame-level checks. Interrupted transfers can leave hidden `.xtp-….part` files. Retry the original task with verification enabled to resume when supported. SCP and Zmodem have different capabilities.

## Remote editing

### Review changes

Select a regular UTF-8 text file up to 4 MiB. The built-in editor includes line numbers, highlighting, search and replace. Review the diff before uploading.

Backups are enabled by default. Check the original folder for the timestamped `.bak-` copy. Staged changes are read back and checked. When remote contents have changed, save the draft locally and reconcile it with a fresh version.

### External editor

An external editor uses a local temporary copy. Automatic upload watches for saves. When diff preview is enabled, confirmation is still required. Save and close the external file before closing its draft. Unused copies after a crash can be removed in Storage. Temporary copies may contain plaintext.

### File actions

Right-click to inspect, rename, copy a path or adjust permissions. Some features need remote utilities and appropriate privileges. Remote deletion bypasses the Mac Trash. Keep a separate backup for files with extended attributes, special ACLs or hard links.

## Snippets and history

Press `⇧⌘P` to search, reorder, edit or favorite snippets. Organize them using paths such as `System/Disk`. Some commands require specific Linux utilities. Assign a session scope for host-specific actions.

Choose compose, preview or direct execution. Review imported scripts and check exported files for confidential information.

### Define arguments

Use `tail -n ${lines} /var/log/system.log` and choose lines in the parameters tab. Set 20 as the default with options `20,50,100`. Adapt the path to your system. Arguments are individually shell-quoted. Do not add another layer of quotes.

Built-ins include `${IP}`, `${HOST}`, `${USER}` and `${NAME}`. Preview expands values per target. Compose uses the active session. Line-by-line mode runs an independent SSH job with complete commands, optional delays and stop-on-error.

### History

Press `⌘Y` to filter, recall and edit. Defaults are 2,000 entries and 180 days. Only recognized commands are captured. Full-screen programs and custom shells may limit recognition.

## Logs and replay

### Privacy

Logs are on by default with 30-day retention. Recording and encrypted logging are separate opt-ins. Override logging per session or pause from the terminal status bar. History has its own switch.

Filtering misses some sensitive content. Pause recording before displaying secrets. The clipboard, external editor cache and remote shell history are managed separately.

### Review and export

Filter by host, IP, user and time, then use text or regular-expression search. Export LOG, TXT, HTML, JSON or replay files. Protect exported copies. Encrypt new logs writes only the internal encrypted format for new segments. Existing files are unchanged. ZIP archives created before cleanup are managed separately.

### Replay

Enable recording before the session you want to review. Replay displays sanitized output lines with playback speed, seeking and idle skipping. It never executes commands. It cannot reproduce every cursor movement, full-screen program or redacted value.

## Monitoring and tunnels

Monitoring is off by default. Enable globally or for one session. Linux probes use the existing SSH connection every 10 seconds by default. No additional XTerm Pro agent is needed. Restricted accounts and other operating systems may lack some readings.

Check the status bar, side panel or Monitoring overview. Rate counters require successive samples. The most recent 360 samples per connection stay in memory. Allow system notifications for threshold alerts. GPU readings depend on hardware and tools.

### Inventory

Maintain vendor, model, serial, location, management address and custom asset fields. Run manual collection from an authorized SSH session and review differences before saving.

### SSH tunnels

Use Session → SSH tunnels for local, remote and dynamic SOCKS5 forwarding. Confirm endpoints and ports before starting. The default bind address is loopback. Stop unused tunnels. Closing their SSH connection also interrupts forwarding.

## Lock and backups

### Three passwords

Automatic decryption is the default. Local encrypted credentials and the device key are separate files in the app data folder. Access to both may reveal saved passwords. Choose a master password under Security for stronger at-rest protection.

The master password unlocks the vault, the app password locks the interface and the backup password protects exported archives. Use `⌃⌘L` once locking is configured. Sleep, screen lock, inactivity and keeping connections are configurable. Touch ID requires compatible hardware and cannot replace the initial master password.

### Move to another Mac

In Backup & restore select the desired sessions, groups, credentials, keys, scripts, preferences, shortcuts, history or logs. Ordinary backups omit passwords and private keys by default. Accounts, keys, history and logs require backup encryption. Unencrypted archives can contain addresses, inventory and scripts.

On the other Mac open the backup, unlock it and review the differences. Choose merge or replace and review the selected categories. The app creates a local recovery point first. Recheck accounts, keys and startup settings before connecting. Verify server identity separately.

### Schedules and sync

Automatic checks require an open and unlocked app. Options include daily, weekly, monthly, after changes and at version change. Protected automatic backups require a configured backup password. iCloud and custom locations exchange configuration snapshots for review. Addresses, notes and asset details are readable. Choose a trusted directory.

## Shortcuts and support

### Defaults

`⌘N` New session   `⌘L` Quick connect   `⇧⌘F` Search sessions   `⌘T` Local shell

`⌘D` Side by side   `⇧⌘D` Stacked   `⇧⌘0` Single pane   `⌘W` Close tab

`⌘U` Files   `⌘E` Composer   `⌘Y` History   `⇧⌘P` Snippets   `⌘,` Settings

Keyboard settings allow customization. Global summon and lock are optional. Change a shortcut if macOS or another app already uses it.

### Troubleshooting

Check protocol, port, username and referenced credentials. Ask an administrator to verify any changed fingerprint. For FTPS, check the hostname and certificate chain. If SSH works but file browsing fails, check SFTP subsystem access and folder permissions.

Data is under `~/Library/Application Support/XTerm Pro` by default. Open it from Storage. Keep the vault, device key and log metadata together. Use Backup & restore to migrate. Move the app to Applications before enabling login startup. Closing the last window can keep sessions alive if background mode is enabled.
