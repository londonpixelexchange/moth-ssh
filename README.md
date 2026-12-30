# Moth SSH

Native iPhone and iPad terminal prototype. The Moth scheme uses the adjacent
moth-app checkout for the SwiftTerm package, Wumpus Mono Pro faces and Nerd
Font symbols. Use Moth 0.41.0 or later for SwiftTerm terminal query filtering
and counters. Remote sessions accept direct Kitty graphics data and disallow regular
files, temporary files and local shared memory as image sources.
The app connects directly to an SSH server and requests an
interactive xterm-256color PTY. Use trusted test environments during development.

Open Appearance & input → Privacy policy to read the policy offline.

## Quick Connect

Moth opens on Servers. Tap a saved server to connect or Quick Connect for
a one-off session. To keep the details, enter the host and username, then
choose Save Host and confirm Save. You can do this before connecting.
Passwords and one-off key files are excluded. If sign-in fails, tap Quick Connect
beside the error to edit the connection details and try again. Back returns to Servers.
Changing the host, SSH port, username or protocol in Quick Connect clears the
key selection and startup command inherited from a saved server or restored tab.
The saved server stays unchanged. Select a running session under Open tabs to resume it.
Exiting a shell closes its tab and returns to the previous tab or Servers.
Enable Keep tabs open after shell exit in Appearance & input to read the
last output until you close the tab. Connection failures stay visible. Touch and hold a tab to close it. The keyboard
button opens the keyboard editor. Use the gear for Appearance & input
and SSH keys. Switch between grid and list in the sort and filter menu.

Discover Servers includes SSH services advertised via Bonjour, DNS lookup
for a single hostname, OpenSSH config import and router device lists.
Allow Local Network access for Bonjour. For router lists, export UTF-8 CSV
with an IP address column and an optional hostname column. Commas and
semicolons are supported. The file limit is 512 KiB and up to 512 unique
addresses are shown. A DNS or router result does not verify SSH availability.
Review the address and port before saving and verify the host fingerprint
on first connection.

Enter an address, port and username. Supply a password, use a one-off OpenSSH
key file or select a local identity under SSH keys. Generate or import Ed25519,
ECDSA (P-256, P-384 or P-521), RSA (3072 or 4096 bits for generation),
ML-DSA-44/Ed25519 or ML-DSA-87/P384 keys. Server support varies.
Choose Key length for ECDSA or RSA. Compare the full SHA-256 fingerprint
in SSH keys for verification. To add a key to a server, sign in
over SSH, open the session menu, choose Install public key and confirm the
account and fingerprint. Verify a new login before closing the original tab.

Choose protection for each new or imported key. Face ID or Touch ID is
selected by default. The biometric setting requires the current enrolment
to unlock a private key for login, reconnection or export. Changing enrolment
can invalidate access. Keep an encrypted backup. If biometrics are unavailable,
explicitly select Keychain only or Passphrase.

Keychain only allows use while the device is unlocked. Passphrase retains
OpenSSH file encryption inside Keychain. Existing keys keep their passphrases.
For imports, enter the original file passphrase separately if needed. Private
exports always use a passphrase. Only public keys can be copied.
Enter a trusted SHA256 host fingerprint or compare the fingerprint displayed
on first connection with an independent trusted copy. A mismatch ends the
attempt before authentication.

### Protocols

Select a protocol in Quick Connect or the server editor.

- SSH supports direct connections and jump hosts. Each connection sends
  keepalives after 30 seconds of inactivity by default. Choose Off or an
  interval between 10 and 300 seconds.
- Telnet opens a plain TCP stream on port 23 by default. Moth negotiates
  terminal type and size. Enter login details at the server prompt. Everything
  on this connection is visible to the network.
- Mosh uses the verified SSH connection to start mosh-server and switches to
  UDP for the terminal. The server must allow UDP, normally ports 60000–61000.
- Eternal Terminal uses SSH to launch etterminal and connects to etserver on
  a separate TCP port, 2022 by default. Use a challenge-capable server such
  as 7.1.1. The client supports terminal sessions and in-process catch-up.
  Legacy handshakes and history resets are rejected.

### Session titles and shell integration

Tap the session title to name the current tab. A name overrides the shell title
(OSC 0/2). Clear the name and disable Terminal title to show the connection
name instead. The panel shows the remote endpoint, reported directory (OSC 7),
program status (OSC 7501) and up to 30 recent commands with their exit codes
when the shell emits OSC 133. These details are supplied by the remote program.
The directory is display-only. Moth does not install shell hooks.

Tap a plain web address or an OSC 8 link to review its destination before
opening it. Addresses can wrap across terminal rows. Mouse
reporting takes precedence. OSC 21 controls terminal colours. The following
permissions start off and can be enabled from the session title panel.

- Allow server to copy to clipboard accepts UTF-8 text from the focused terminal
  (OSC 52 and OSC 5522 text/plain, up to 256 KiB). Clipboard reads are blocked.
- Server notifications allows local alerts from OSC 777 and OSC 99 title/body
  messages. Delivery depends on system permissions and the session receiving
  output. Notifications are rate-limited per connection.

Verified SSH routes remember these choices by account, endpoint and host
fingerprints. Other connections use temporary permission scopes.

### Terminal fingerprint resistance

**Limit terminal fingerprinting** is on by default, including for Quick
Connect and older saved servers. Edit a saved server to set the default for
future connections. Tap the session title and open **Terminal queries** to
change it for the current session or see counts of allowed, standardised
and blocked queries. These counts stay in memory and contain no reply data.

With protection enabled, programs get a standard palette and contrasting
black and white colours based on the background brightness (OSC 4, 10–12
and 21). This changes replies only. Pixel size queries (CSI 14, 15 and 16 t)
go unanswered. Screen checksum requests are always blocked.

Programs can still read the character grid and cursor position. Text width,
response timing and supported features can still identify a terminal.
Some image viewers may fall back to approximate sizing.

### Session recovery

Moth keeps the existing SSH connection across app switches. With keepalives
enabled it also requests TCP keepalives and briefly drains pending terminal
traffic in the background. iOS can suspend the app or close its sockets.

SSH opens a normal shell by default. Moth only starts tmux when explicitly
enabled under Use tmux or requested in an initial command. With Use tmux
enabled, leave the name blank for separate sessions or enter a shared name.
Explicit tmux names take priority
over initial commands. Mosh and Eternal Terminal support named sessions too.

Reconnect on return retains verified SSH credentials in memory for that tab.
After transport loss it only reattaches to the exact tmux session. It never
creates a replacement during recovery. Plain SSH requires choosing New shell
after a drop. This clears the old terminal and skips any initial command.
Turn off Reconnect on return to avoid retaining credentials. Disconnecting
stops retries. Close a remote tmux shell with exit when finished.

Connection locations in the session menu is off by default. When enabled,
Moth requests When In Use access. Recording starts in the foreground
with an active SSH connection and can continue in the background.
It stops when the last SSH tab disconnects, permission is revoked or
recording is disabled. The history
contains the latest 100 approximate locations, server names and times.
It stays on this device. You can clear it in the same menu.
Clearing history also discards the in-memory location samples and ignores
readings taken before the clear. Each SSH session ignores readings from
before it connected. Recording stays enabled until you turn it off.
Location updates may help during app switches and consume additional battery. A network change
or iOS termination can still end a connection.

Restore tabs on launch is under Appearance & input. It stores connection
metadata for previously connected tabs in a protected local file. Sign in
again after termination. Passwords, keys, terminal contents, initial commands
and live protocol state are excluded. A remote tmux session can outlive the app.

The terminal back arrow opens Saved servers while the shell keeps running.
Tap the session under Open tabs to return, or select another server to open it in a new tab.
Disconnect in the session menu and Close tab both end the connection immediately.

Use the session menu for new tabs, scrollback search, negotiated connection
details, host saving and appearance. Changing the theme from a tab affects
that tab only. Choose Default to follow the app theme set from Servers, or
choose Follow system appearance to switch between Moth Dark and Moth Light.
Set a theme in the saved server editor for future connections.

Saving is explicit and includes host metadata, optional group,
favourite, security policy, verified fingerprint if present, icon, theme,
identity reference and optional initial command. Keep secrets out of commands.
After the server accepts the PTY and shell, the command runs once.
Choose Skip command before connecting for a plain shell.
Discover Servers remembers up to 20 successful direct Quick Connect endpoints
(host, port and protocol). Clear history or turn off Remember recent connections
to remove these entries. Saved servers keep separate connection histories. A network recovery
within a session does not add another login. Saved hosts use an
iOS protected file. No credential or terminal history is saved to that file.
No iCloud synchronisation or background connection guarantee is provided.

On Servers, choose + → New folder to create an empty folder. Use the folder’s
+ to add a server, or drag a server onto its heading. Tap the heading to fold
or expand its contents. Search temporarily reveals matching servers. Choose
Rename from the folder’s ellipsis menu, or Delete to remove an empty folder.

Open Saved servers from the session menu. Grid and list views share filters
for favourites, recent connections, active sessions and folders. Tap a connected
server to return to its tab. Choose Open in new tab for another connection.
Tap a saved server to connect. Moth asks for any missing credentials and
requires approval for an unknown host key. Choose SSH keys in the server
editor to assign a device key or switch back to password authentication.
The server editor can also assign a keyboard profile to a host.
Choose App icon in Appearance & input to change the Home Screen icon.
Select Default to restore the original icon.

Appearance & input → Scrollback lines sets the history limit for each
terminal, including open tabs. The default is 10,000 lines above the visible
screen. Unlimited grows in memory as output arrives. Long-running sessions
can exhaust the device’s available memory. Off clears scrollback. Reducing the limit discards older lines
immediately. Raising it only retains more output from that point onward.

Under Appearance & input → Bell, enable the visual border, sound or app
icon count independently. The visual border is on by default.
Choose Style → Full-screen flash for a brief tint across the app window,
including the Moth keyboard. Choose a Moth
sound and volume, then use Preview Bell without changing the badge. Silent
mode silences the sound. The badge counts terminal bells across sessions
while Moth can process their output. It clears on returning to the app or
with Clear Bell Badge. Rapid bells count separately but share feedback.

When a terminal program requests mouse reporting, a tap sends a left click
at the touched cell. Hold a word to select it and drag to extend the
selection, including in mouse mode. Outside mouse mode, double-tap a word
or triple-tap a row. Use the selection menu or the session menu to copy.
Hold a blank cell or use the session menu to paste. Moth asks before
pasting text containing a line break, including a final Return. It respects
bracketed paste mode and sends the paste in a single write. Control codes
other than tabs and line breaks are replaced with visible characters.

Server badges use a reviewed list of system symbol names. The Home Screen
shortcut preview and PNG use a server initial in place of system symbols.

Drag a server onto a folder heading to move it or onto a server to place
it before the destination in manual order. Use the filter menu to change
sorting. The server menu includes duplication, copying the address and the
last 30 successful connection times. Clear history removes those timestamps.

In Quick Connect or the saved server editor, open Jump hosts. Add up to four
jumps in connection order, starting with the server your device can reach.
Tap each row to set its address, user, port, key and security policy. You can
also copy a saved server with its existing route. Copies are independent.
Use Edit to reorder jumps. Enter passwords or passphrases in Quick Connect.
Verify each fingerprint against a trusted copy before accepting it. Each
jump must permit TCP forwarding to the next address. Only the destination
receives a shell and initial command.

Choose Servers > + > Import SSH config to review a UTF-8 OpenSSH file.
The importer resolves named aliases, HostName, User, Port and wildcard
defaults, including exclusions. IdentityFile names are hints for choosing
a local identity. Include and Match are skipped with a warning. Commands
are never run. ProxyJump accepts aliases, user@host:port, bracketed IPv6 and
comma-separated routes. ProxyCommand, loops and ambiguous nested routes
are blocked. Check resolved destinations
before selecting them. A batch is saved together and existing names are skipped.
The maximum file size is 512 KiB with up to 500 named hosts.

Long-press a saved host for Add to Home Screen. The Open SSH Host action
in Shortcuts connects to the saved host immediately, just like tapping it in
Servers. Moth still prompts for any missing credentials and host verification.
Any saved initial command runs after sign-in.
Only the host identifier is used for routing. Export the icon to Files to
reuse it when adding the shortcut. New SSH Connection opens a fresh tab.

Appearance & input includes a live cursor preview, shapes, animation timing
and solid or gradient colours. Open Keyboards to duplicate profiles, swap
keys and customise layout, shortcuts and keycaps. Preview input stays local.
Choose a profile from the globe menu or Appearance & input within a tab to
change that tab’s keyboard. Default follows the profile selected from Servers.
New installations start with Everyday, a tall QWERTY keyboard with a wide
Space bar, icon modifiers and punctuation on the Symbols layer. Choose
**+ Everyday** in the keyboard management menu to create a fresh copy.
The Symbols layer keeps the digits and puts slash on S and underscore on N.
On this layer, Shift with apostrophe gives a double quote, Shift with
equals gives plus, and Shift with a digit gives its usual symbol.

Use the arrows above the keyboard preview or ⌘Z and ⇧⌘Z to undo and redo
up to 64 edits in the current draft. Switching keyboards clears the history.
The menu beside the keyboard name also imports and exports individual
keyboards as JSON files. Export includes the current edits, alternate
symbols, saved base layouts, appearance and shortcuts. Macros stay on the
device. Import opens a new draft. Review it in the preview and tap Save
to keep it, or Cancel to leave the saved keyboards unchanged.
Edits to a profile apply wherever it is used. Duplicate it first for a separate layout.
Flick up for an alternate character or enable Hold for alternate symbol in Typing. Double-tap Shift for Caps Lock.
Slide across Space to send arrow keys. Slide from Shift, Ctrl or Alt to a
key to apply the modifier in one gesture. Alt with Left or Right sends
Escape followed by b or f for shell word navigation. Typing controls key previews, cursor
speed, haptics and repeat delay and rate. Double-tap Ctrl or Alt to lock it,
then tap again to release.
In Layout, choose Letters to change the keyboard grid. Choose Symbols to
rearrange the characters shown on the #+= layer without moving the letters.
The corner hints and flick-up gestures use those same characters. Both layers
share their key widths and controls. Edit key lets you assign one symbol
directly. Reset key positions in Symbols restores the default assignments.
Drag one key onto another or tap the two keys in sequence. Swap keys
exchanges their positions. Move shifts neighbouring keys to make room at the
destination. Use Edit key to adjust the selected key’s width from 0.8× to 12×,
including Space. Keys share the available row width. Add keys inserts after
the selection. Each row holds 1–16 keys. Remove selected key deletes one key.
Add row inserts a preset or a single key below the selected row. Use the
up and down arrows to reposition it. Remove row previews the keys before
deleting them. A layout can have 1–9 rows, plus optional shortcut strips.
Widths and flick symbols travel with the keys. Each base layout keeps its own
changes. Reset key positions restores the original rows and removes added keys.
Use the arrow menu to change just the order of the four directions.
Split mode separates the two halves on wide screens.
Shortcuts can insert single-line text macros. Macros with Return prompt for
confirmation. Macros live in local preferences and must not contain secrets.
Keyboard labels use the system font. Open the globe menu and choose Shortcuts
to switch the F1–F12, navigation, modifier and custom shortcut rows on or off
for the current keyboard. Choose Key labels for text or symbols. The keyboard
editor offers the same controls under Shortcuts. Swipe horizontally for more
keys. In landscape on iPhone, extra keys share a single strip. Dedicated rows
temporarily hide matching keys from the custom strip. The globe menu selects QWERTY,
QWERTZ, AZERTY, Dvorak, Colemak or the
system keyboard. Tap Shift, Ctrl or Alt for the next key, or slide from a
modifier to a key and lift to send the combination. For example, slide from
Ctrl to C, or Shift to 9 for an opening parenthesis. Sliding onto Return
never submits a command. Flick up on /, -, comma or period for ?, _, < or >.
The symbol layer
includes parentheses. Hold characters, Space, arrows or backspace to repeat. Hold for alternate symbol takes precedence on keys with alternates. Enable extra
terminal keys for Home, End, Page Up, Page Down, Delete, Insert and F1 to F12.

## Backup and restore

Open Servers → gear → Backup & restore. Choose a unique passphrase of
at least 12 characters, confirm it and save the encrypted .mothbackup
file in Files. Keep the passphrase separately. Moth cannot recover it.

Backups contain servers, jump routes, host key pins, initial commands,
folders and their collapsed state, favourites, badge images, keyboard
profiles and macros, key names and fingerprints, and display and input
preferences. Treat commands and macros as sensitive. Connection passwords,
key passphrases, recent connections, location history, scrollback contents,
open tabs and permission grants are excluded.

Private keys are optional. Unlock biometric keys when prompted. The
backup passphrase protects every included key outside the device. Keep
the original passphrases for passphrase-protected keys as well.

Choose Restore backup, select the file and enter the backup passphrase.
Only restore trusted files. Check the servers, commands and macros before
confirming. Restore merges servers and keyboards, keeping existing entries.
Existing folders retain their collapsed state. Enable Appearance & input
to apply the saved theme, font, cursor, bell, scrollback limit, server
presentation, shell exit preference and active keyboard. A smaller history
limit can discard older lines in live sessions.

Moth matches existing SSH keys by fingerprint and protection method.
Enable Include private keys
during restore to add missing keys from the backup. Original key protection
is retained. Passphrase-protected keys require the original key passphrase
and biometric keys require biometric enrolment on the new device. Reassign
missing keys in the server and jump host editors before connecting.

Version 1 files use AES-256-GCM with a random nonce. The header includes
a format identifier and 16-byte random salt. PBKDF2-HMAC-SHA256 derives the
key with 600,000 iterations. The header is authenticated. Files are limited
to 32 MiB. The backup process does not upload the file or connect to servers.

## Terminal fonts

Appearance & input > Terminal font selects Wumpus Mono Pro (default),
System Mono, JetBrains Mono, IBM Plex Mono or Monaspace Neon, Argon, Xenon, Radon and
Krypton. Keyboard labels have their own setting. Each family provides regular,
italic, bold and bold italic faces, with the existing Nerd symbol fallback.

Demo/Fonts contains the unmodified static faces and copyright and licence
notices for these additional families under the SIL Open Font License 1.1.

- [JetBrains Mono](https://github.com/JetBrains/JetBrainsMono/tree/19371302b95d218af43299bce79ddbddd0bc364d/fonts/ttf)
- [IBM Plex Mono](https://github.com/IBM/plex), from the desktop resources
- [Monaspace](https://github.com/githubnext/monaspace/tree/f31794b6e9e65698a062262e2f826f679dcb7070/fonts/Static%20Fonts)

## Build the iOS release

Use an Apple Silicon Mac, full Xcode, Rust with the iOS target, Python 3.11
or later and CMake 3.31. The source distribution includes the required
parts of the desktop project beside the mobile project. Keep the two
directories together. From the extracted MothSSH directory run

```sh
shasum -a 256 -c SHA256SUMS
cd moth-ssh
rustup target add aarch64-apple-ios
cargo fetch --locked --target aarch64-apple-ios
work=$(mktemp -d)
bash scripts/archive.sh "$work/release"
```

The result is an unsigned device archive at `$work/release/Moth.xcarchive`.
For local signing, set DEVELOPMENT_TEAM to a team with a matching signing
identity and provisioning profile before running the archive script.
Signing keys and profiles are not part of the source distribution.

The archive uses original Mosh 1.4.0. It builds the C++ client, disables
the default Rust Mosh backend and generates matching notices. The release
link map and packaged notices are checked together. The native sources
come from the included sources/native archives when present. The build
fetches the pinned protoc tool and any absent native archives and checks
their SHA-256 hashes. The matching Rust crate sources are included in
sources/rust for reference. Cargo uses its own registry cache populated
by the fetch command.

From a pair of Git checkouts, run
`python3 -B scripts/source-package.py "$work/release/native" "$work/source.tar.gz"`
to assemble the corresponding source, including the local SwiftTerm changes.
The script reads working files, so build and package the same revision
without intervening edits.

## Build the development app

To build the local framework, set CARGO_TARGET_DIR to an absolute scratch
directory and run `bash tests/package-demo.sh "$PWD/MothSSH.xcframework"`
with a fresh output path. Select the Moth scheme in Xcode. A physical device
also requires a development team and signing profile.

After changing dependencies, run `python3 -B scripts/notices.py` with
the locked Rust packages available locally. Review the licence texts in
Demo/SoftwareNotices.json alongside the separate font and theme notices.

The theme catalogue is derived from desktop Moth. Regenerate with
`python3 -B scripts/themes.py` after desktop palette changes. The bundled
font and theme notices are separate from the application source licence.

The independent command-line driver tests OpenSSH over IPv4 loopback.
Use disposable fixtures only.

## Reproduce

Use Apple silicon, full Xcode, Rust 1.92, Python 3 and OpenSSH 10.6p2 with
sshd and ssh-keygen on PATH. Select Xcode with DEVELOPER_DIR if needed.
Run as an ordinary user. UDID identifies a booted ARM64 iOS simulator.

```sh
rustup target add aarch64-apple-ios aarch64-apple-ios-sim
out="$(mktemp -d)"
bash tests/build.sh "$out"
"$out/identities-host"
xcrun simctl spawn "$UDID" "$out/identities-iphonesimulator"
python3 -B tests/interop.py "$out/probe"
python3 -B tests/interop.py xcrun simctl spawn "$UDID" "$out/iphonesimulator"
```

The output directory holds Cargo intermediates, MothSSH.xcframework and
two executables per target. The identity tests use temporary keys for all
eight key types, check passphrase changes and verify that failed imports
clear the output buffers. Use a fresh directory per build. These debug
binaries can contain build paths. Keep them local.

Each run creates temporary keys and unprivileged loopback servers.
Only fixture keys are authorised. Forwarding and user RC files are disabled.
The server forces a fixed input check and terminal size query.

An `ok` line reports three flags in order, hybrid exchange, composite host
key and composite user key. Success requires a shell on an allocated PTY,
a completed client-requested rekey, a resize from 80 by 24 to 101 by 37,
correct terminal output and zero exit status. Negative cases expect a
particular failure stage. An unexpected outcome fails the suite.

| Code | Stage |
| --- | --- |
| 1 | Arguments, policy or public key |
| 2 | Identity decoding or passphrase |
| 3 | User key excluded by policy |
| 4 | Connection, exchange or host verification |
| 5 | User authentication |
| 6, 7 | Channel or PTY, shell request |
| 8, 9, 10 | Rekey, resize or input, output validation |
| 11, 12, 13 | Runtime creation, network deadline, caught panic |

See [Architecture and validation](ARCHITECTURE.md) for evidence and remaining work.


## Additional checks

With Python 3.11 or newer and a populated Cargo registry cache, run
`python3 -B tests/locked-sources.py` to verify the cached crates.io archives
against Cargo.lock and compare unpacked source files with those archives.
The check runs offline for both iOS dependency graphs. Advisory review and
the checksums for the separate native Mosh sources are independent.

The upstream build checks each native archive against its target and input
hashes. Rebuild the affected slices after changing the bridge or build
scripts. Run `python3 -B tests/native-stamp.py` with a temporary directory
in `MOTH_SCRATCH` to test the consistency checks offline. The stamp detects
stale or mixed build outputs and does not authenticate the build producer.

Run `bash tests/terminal-security.sh "$UDID"` with a booted disposable
iOS simulator and an absolute temporary directory in `MOTH_SCRATCH`.
The runner copies the shared SwiftTerm sources and selected regression suites
into that directory. It also tests UIKit image limits, direct Kitty graphics
and window resize requests. Remove the temporary directory after the run.

To test one and two jumps, per-host discovery and refusal paths, run the
following after building the framework above. These fixtures only permit
forwarding between the selected loopback ports and prohibit jump shells.
The direct and two-jump cases test both client and server rekey requests.

```sh
xcrun --sdk iphonesimulator swiftc -sdk "$(xcrun --sdk iphonesimulator --show-sdk-path)" \
  -target arm64-apple-ios17.0-simulator -I include Demo/Servers.swift Demo/Route.swift \
  tests/RouteTests.swift "$out/MothSSH.xcframework/ios-arm64-simulator/libmoth_ssh.a" -o "$out/routeprobe"
python3 -B tests/jumps.py "$UDID" "$out/routeprobe"
```

The simulator route probe also supports the protocol tests. Run
python3 -B tests/protocols.py "$UDID" "$out/routeprobe" "$ET_BIN" with
mosh-server and tmux on PATH and the etserver and etterminal executables
in ET_BIN. The Eternal Terminal check interrupts the stream during a command.
On a disposable simulator with a Debug app installed, run
python3 -B tests/recovery.py "$UDID" to interrupt SSH while backgrounded and
verify reconnection to the same explicitly enabled tmux pane. Add --flapping
to verify that intermittent connections share a limit of three automatic
reattachments in the two minutes after foregrounding. Add --plain
to check a normal shell through delayed replies and a dropped connection.
The fixture verifies cursor reports before and after backgrounding and
checks that a dropped transport does not trigger a replacement shell.
With --plain, set MOTH_RECOVERY_VAULT to keychain or passphrase to import
a disposable identity, authenticate with it and check the exact initial
command without executing it. The keychain case also checks encrypted
export and reimport, rollback after a failed library write, and repeated
restore with a remapped identity before login.
For repeated SSH background cycles, set MOTH_RECOVERY_CYCLES and
MOTH_BACKGROUND_SECONDS in the environment with --plain. Each cycle checks
the original shell PID and a fresh terminal response. This test restarts the app.

On Apple Silicon, set MOTH_SCRATCH to a temporary directory and run
`bash tests/scrollback-profile.sh "$UDID"` with a booted test simulator.
It checks one long wrapped line and 100,000 rows of output with bounded and
growing history. Both history modes inject output between search batches
and compare the result with a fresh scan. These workloads report elapsed
time, longest search slice and changes in peak resident memory. A separate
workload interleaves six terminals with plain, coloured and wide text.
It closes a middle session, checks the surviving histories and measures
heap usage after closing all six. All measurements are simulator results.

To check the native Mosh client in the app, use CMake 3.31, a local
`mosh-server`, a fresh scratch directory and a disposable booted simulator.
This replaces the simulator's test app, switches to Settings and returns
to the same session.

```sh
export MOTH_SCRATCH="$out" MOTH_DERIVED_DATA="$out/DerivedData"
bash tests/upstream-app.sh
xcrun simctl install "$UDID" "$MOTH_DERIVED_DATA/Build/Products/Debug-iphonesimulator/Moth.app"
python3 -B tests/protocols.py "$UDID" "" "" MoshApp
```

The UDP relay drops traffic twice and changes the port facing the server.
The fixture checks for a waiting state, a fresh frame in the terminal
and a one-byte response from the same session after each outage. It also
checks that the client changes its UDP source port on foregrounding.
Set MOTH_MOSH_CYCLES to 1–4 to repeat the pair of outages on one session.
MOTH_MOSH_BACKGROUND_SECONDS sets the background outage to 10–60 seconds.

Run python3 -B tests/locales.py --mac-resources ../moth-app/Moth/Resources
--bundle "$APP" to compare the packaged translations with all three source
catalogues. To verify the display name, discovery and background settings,
terminal palettes, symbol names, iPhone and iPad icon declarations, bundled
fonts and their licences, run
`python3 -B tests/resources.py --mac-resources ../moth-app/Moth/Resources --bundle "$APP"`.
Run `python3 -B scripts/notices.py --check` to compare software notices with
locally cached dependencies without rewriting the source file.

Run python3 -B tests/library-models.py to check keyboard layouts, SSH
config parsing, the server library and session history with disposable data.

With a Debug build installed in a disposable simulator, run
`python3 -B tests/simulator.py "$UDID"`. This restarts the simulator app
and gives it a one-use identity for a real shell running as the current
Mac user. The listener accepts one loopback connection. The shell starts
in a temporary directory with no startup files or history persistence.
It can access files available to the current user. End the session before
removing the test device. The script exits after the session closes or
the test timeout expires.

## Licence

Moth SSH is free software under the [GNU GPL version 3 or later](LICENSE).
It comes without warranty. An [additional permission](APP-STORE-EXCEPTION.md)
covers distribution through app stores and beta services for the code
identified there. Third-party components and assets retain their own terms.
