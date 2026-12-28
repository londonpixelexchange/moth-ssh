# Architecture and validation

## Interactive client

The Moth Xcode scheme uses src/live.rs through a separate streaming C ABI.
Each tab owns one transport handle. A worker thread owns a Tokio runtime,
the selected transport and its input and output channels. The UI requests a
maximum of four 16 KiB chunks per poll. The output queue holds 16 events.
The 64-entry input queue accepts at most 64 KiB per event. Saturation stops
the session. Closing a handle signals cancellation and drops pending input.
On foreground return, SSH queues a keepalive without blocking input. If recovery is
enabled, the tab can reopen a dropped connection with the same host pins.
It discards queued keystrokes and skips the original startup command.
Automatic recovery requires an exact tmux session name. A plain shell
requires an explicit restart. Mosh handles UDP roaming
and Eternal Terminal uses its own replay protocol while the app is running.
Telnet uses a separate plaintext connection without SSH authentication.

The app imports the adjacent SwiftTerm package with iOS caret styling.
UIKit handles display and input. Terminal feeds execute on the main thread.
Server clipboard writes require per-session permission. Opening a web link
requires a tap and destination review.

SwiftTerm attaches OSC 8 targets only to printed cells. A terminal retains up
to 8,192 distinct targets and 4 MiB of UTF-8 payloads, including parameters,
with a 16 KiB limit per target. The memory used by the lookup table and cells
is additional. At capacity the terminal checks for unused targets at most
once every 30 seconds. Text still prints when a new target cannot be stored.
History checkpoints keep their references when a terminal resets. The shared
16-bit identifier space is finite. Released identifiers are never reassigned
to a new destination while the process is running.

The interactive client verifies SHA256 host fingerprints before user
authentication. The route contains up to four jumps and a final server. Only
the first address opens a local socket. Each subsequent SSH handshake runs
inside a direct-tcpip channel on the preceding authenticated connection.
There is no direct retry on failure. Each node has its own policy, fingerprint
and credential. Discovery withholds credentials from the first unverified
node and all remaining nodes. Accepting a fingerprint restarts the route.
Only the destination opens a terminal. A mismatched pin terminates the connection. The initial
algorithm list supports Ed25519 and ML-DSA-44/Ed25519 host keys. User keys
also include ECDSA, RSA with SHA-512 signatures and ML-DSA-87/P384,
with a separate password path under the first two policies. Only the
standalone interoperability probe below enforces its fixed command and
output checks. The earlier embedded peer remains a development fixture.

Each saved host stores metadata and a public fingerprint. Saved hosts
reference identities by UUID. Legacy and passphrase keys keep their OpenSSH
file encryption in the device-only Keychain. Keychain-only keys are available
while the device is unlocked. Biometric keys use a separate passcode-bound
Keychain item restricted to the current biometric enrolment. The reconnect
route stores the identity ID and requests fresh access for a new connection.
Private exports are always passphrase encrypted. Tab connection details
can be restored after relaunch. They omit credentials
and commands. The SSH reconnect option retains authentication material in
memory while the tab can reconnect. Each retry checks the same pinned route.
Background execution is never assumed.

The local development configuration defaults to the mosh-rs client feature and feeds rendered screen changes into
SwiftTerm. Eternal Terminal uses a separate framed TCP connection with a
bounded encrypted send history and the protocol 6 challenge exchange. Both
use pinned SSH to bootstrap the remote helper. Neither persists transport
secrets or replays a previous bootstrap on relaunch. Telnet does not use SSH
credentials or SSH forwarding.

## Upstream Mosh integration

The iOS release archive uses `--no-default-features --features upstream-mosh`.
Each worker owns a C++ Mosh 1.4.0 transport and terminal, using the numeric
peer of the authenticated SSH socket. The adapter renders server frames,
repaints on resume and requests an upstream UDP port change when returning
to the foreground or when the active network changes. The original socket
remains available if a replacement cannot be opened. Each
session uses the upstream adaptive prediction engine on a copy of the
server frame. Only individual printable ASCII bytes and DEL are eligible.
Control sequences, multi-byte writes, resize and resume reset predictions.
The engine waits for evidence of server echo before displaying predictions.
It cannot know in advance about every remote change to terminal echo.

On Apple Silicon with Xcode, CMake 3.31, Rust targets for macOS, iOS and iOS Simulator,
and a local mosh-server, run `bash tests/upstream-mosh.sh "$out" "$UDID"`
with an empty absolute scratch directory and a booted iPhone simulator.
The script verifies pinned Mosh, Protobuf, protoc and Abseil archives.
It builds Protobuf Lite from the same release as the generator, using
the bundled utf8_range and pinned Abseil sources. It then builds all
three libraries, links Swift probes and exercises concurrent sessions,
adaptive echo, correction, hidden input, UDP recovery and close retries.
Native tests cover invalid fragments, terminal messages and grid sizes.
A silent loopback endpoint checks the full startup timeout and cancellation
while input or display channels close with queued updates.
The generated notices are confined to the output directory.
Append `--interop` to run the OpenSSH policy checks on macOS and the
simulator, then verify jump hosts and rekeying with the simulator route
probe. These checks use temporary keys and loopback servers.

When a tab closes, the worker discards queued UI input and continues
ticking the Mosh shutdown handshake for up to 350 ms within its 400 ms
cancellation budget. A network outage can still prevent the remote peer
from receiving the close.

The embedded client evaluates its assertion conditions in all builds.
Failed checks unwind through the C++ bridge and end the affected session.
A failed socket close is never retried. CommonCrypto setup failures release
partially constructed contexts. The build checks Mosh objects for direct
references to process exit, abort and assertion handlers. This check excludes
generated messages and Protobuf Lite, which retain their own assertions.
It cannot detect indirect termination, resource exhaustion or memory faults.

Preserve `scripts/mosh-core.sh`, `scripts/mosh-failures.py`, the bridge,
the matching source archives, licences and COPYING.iOS with the corresponding
source. Check background and network handoff on a physical device. Repeat the encryption inventory and notices
check against the final linked application when changing backends.

## Transport decision

Continue prototyping with Russh 0.67.1. Cargo resolved this stable release
with aws-lc-rs 1.20.0 and aws-lc-sys 0.48.0. Use Cargo.lock with --locked.
Disable defaults and select aws-lc-rs, cipher-aes-gcm, kex-mlkem, key-mldsa,
key-ecdsa, key-rsa and key-encryption. AWS-LC supplies part of the cryptography. The dependency
graph also includes ml-kem, ssh-key and ml-dsa.

The [OpenSSH release notes](https://www.openssh.org/releasenotes.html)
describe the composite signature format. Revalidate wire and private key
formats on each upgrade.

| Policy | Key exchange | Host and user, checked separately |
| --- | --- | --- |
| Automatic | ML-KEM hybrid first, then Curve25519 | Composite or Ed25519 |
| Require PQ key exchange | ML-KEM hybrid only | Composite or Ed25519 |
| Require PQ authentication | ML-KEM hybrid only | Composite only |

Hybrid means mlkem768x25519-sha256, classical exchange means
curve25519-sha256 and composite means ssh-mldsa44-ed25519. A trusted
out-of-band public key must match exactly. The initial check compares key
material independently of comments. Russh's default rekey check rejects
changes. The negotiated names callback checks policy again after each
exchange and ignores shared secret bytes. A single signed public key request
identifies the user algorithm on success. No password fallback or trust on
first use. Other hybrid suites, certificates and additional authentication
methods remain outside the probe.

## Binding and execution

Swift lends NUL-terminated buffers and owns the result. Rust retains no
pointers across calls. The synchronous C ABI returns stage codes and
algorithm flags only. The driver uses a public fixture passphrase and
clears its mutable key buffer on return. This cannot guarantee erasure of
library copies. Never supply real credentials. The network deadline is 15
seconds and the output check accepts at most 8 KiB. Private key decoding
precedes the deadline and assumes trusted fixtures.

For the app, use a shared Rust runtime and independent cancellable session
handles with bounded queues and backpressure. Separate the byte stream,
resize events and connection status from the terminal. Parse off the UI
thread and deliver coalesced screen changes to UIKit. Discard unacknowledged
input on disconnect. Keep Keychain access and biometric authorisation behind
a credential provider. Reassess [UniFFI Swift bindings](https://mozilla.github.io/uniffi-rs/latest/swift/overview.html)
for async ownership and cancellation once that interface exists. Measure
buffer copies before choosing a binding for streaming data.

## Terminal reuse

Desktop snapshot 318e79f09a0e5470e5b5afe9ea0ffde4d8431201 contains a
modified SwiftTerm package. Its Swift sources type-checked together against
the ARM64 iOS simulator SDK in Swift 5 mode, with warnings including deprecated
UIKit trait handling. The manifest currently specifies macOS 13.
This check establishes source compatibility only.

* Share EscapeSequenceParser, Terminal, BufferSet, BufferLine, CircularList,
  CharData, UnicodeWidthData, Colors, KittyKeyboard and ShellIntegration.
  Preserve Moth's changes and tests in a single versioned package.
* Start with the existing Apple and iOS views. Mac/MetalTerminalRenderer
  imports AppKit. Separate glyph layout and draw commands from macOS view,
  font and event handling before considering renderer reuse.
* Audit SixelDcsHandler and KittyGraphics for decoded size, storage and
  filesystem access before enabling images. Gate clipboard and hyperlink
  actions in a platform delegate.
* Keep the desktop PTY broker, LocalProcess, AppKit window management and
  TerminalProtocols drag handling outside the shared core. Extract value
  types and codecs from Configuration, Profiles, Recording, Asciicast and
  TimeTravel separately from AppKit, persistence and export UI.
* The mobile build includes four unmodified Wumpus Mono Pro faces.
  See DISTRIBUTION.md and Wumpus-Licence.txt for their separate terms.

First add explicit iOS package support and parity tests in a shared extraction.
Run recorded byte streams through both builds and compare cells, cursor,
scrollback and replies. No desktop changes are needed for transport validation.

## Evidence and limits

Xcode 27.3 linked both ARM64 XCFramework slices with deployment target 17.0.
This provisional floor supports modern UIKit trait APIs. Reassess device
coverage and test the oldest runtime before committing to it.

The macOS driver and iOS 27.2 simulator each passed ten cases against
OpenSSH 10.6p2. Four successful cases covered composite authentication under
strict and automatic policies, hybrid exchange with Ed25519, and classical
fallback. Six rejections covered a wrong passphrase, classical user under
strict policy, wrong host pin, unauthorised identity, classical host under
strict policy and classical-only exchange under hybrid policy.

On 27 December 2026 the Cargo.lock snapshot with SHA-256
`629cd3f2977005d287b86c64bc11627c20df2c2123106540fb2be0e82903f748`
was checked against [RustSec](https://github.com/RustSec/advisory-db/tree/3efcfee55d810116c8a14adfd04077b56cf006b0).
All 61 non-withdrawn package/version matches fell within patched or
unaffected ranges. This covers both iOS feature sets. It excludes native
C++ sources and does not detect unpublished issues. Repeat the review
when the lockfile changes and before distribution.

The simulator route probe passed server-initiated rekeying both directly
and through two jump hosts. The destination forced a new exchange during
96 KiB of output. The probe checked the payload and sent input on the same
channel after receiving the exchange event.

The native build uses Mosh 1.4.0, Protobuf Lite 37.1, Abseil 20250814.1
and AWS-LC 5.16.0 through aws-lc-sys 0.48.0. The upstream advisory
review on 27 December 2026 found no applicable published issue in these
versions. Check the native dependencies separately from the Rust lockfile.
SwiftTerm is a modified snapshot. Run tests/terminal-security.sh against
the shared source when updating the snapshot.

The device handoff check compares the remote shell PID and verifies input
before and after switching from Wi-Fi to mobile data. A simulator UDP relay
tests recovery from dropped traffic independently. Neither check measures
battery life. Measure sustained workloads and background location recording
on physical devices separately from idle memory and power samples.
