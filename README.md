# IRSPEEDY · macOS

Private Flutter client, macOS 13 or later. [Release builds](https://github.com/iransearch/IRSPEEDY-MAC/releases)
contain a universal Intel and Apple Silicon app and the corresponding source
for the independently executed Throne 1.5.0 core adaptation.

## Installation

Download the official DMG directly in Safari on the Mac. Open the signed
DMG and drag IRSPEEDY into Applications. If you launch from
the image or Downloads, choose **نصب و اجرا** to copy and open the verified
app in Applications. An existing app is never overwritten. For manual
installation, quit the temporary copy with Command-Q and open the installed
one. You can postpone installation to use system proxy mode.

If Finder refuses to open the app on the first launch, eject the old disk
image. A downloader can mark a valid app as prohibited by App Sandbox before
the first instruction runs. Download the matching universal ZIP directly in
Safari from the same GitHub release. Move the previous copy out of Applications
after quitting it, then use Finder to extract the archive and install the new
copy. Keep Gatekeeper enabled. A blocked download cannot repair itself.
Each release verifies both standalone copies and their notarization tickets.

Sign in with an IRSPEEDY account. Choose a country or smart selection. Password storage in
the macOS Keychain is opt-in. The account is rechecked every 30 minutes.

- Full tunnel registers a signed background daemon on first use. Approve
  IRSPEEDY in System Settings → General → Login Items & Extensions, then
  reconnect. The tunnel stops on disconnect, expiry or client exit. There is
  no kill switch. Check scoped DNS, IPv6 and network transitions on real Macs.
- System proxy covers applications that use the macOS proxy settings. It
  refuses to replace an active third-party proxy. A network change can end
  the session. Only an explicit user action can start another session.
  Pool recovery is limited to the currently running connection.
  The installed app uses the same approved background service for both
  modes. The proxy engine still runs as the signed-in user. Only a verified
  loopback listener owned by the app's signed child can be selected. The
  service restores matching settings on disconnect, user switch or client
  exit. A separate system-owned record supports recovery after a crash.
  A changed service requires fresh registration. If an enabled service is
  unreachable, the app attempts a single repair before starting a session.
  A temporary launch, or an explicitly chosen temporary connection after a
  failed preflight, uses the user-mode helper. macOS may prompt in that mode.
  Neither helper receives or stores the Mac password.

## Desktop controls

- The Flutter window opens at 420 × 700. Use the theme icon on the sign-in
  screen to switch between light and dark. Secondary-click it to follow macOS.
  After sign-in use the three-dot menu in Settings to change appearance.
  Change your password from its own settings row. The renewal link remains
  available on the sign-in screen after expiry.
  Closing the window hides it. Reopen it from the Dock or menu bar. Quit or
  disconnect explicitly to end the connection.
- The server list has separate VPN and RESIDENTIAL tabs. Choose a method
  using the gear, then روش‌های اتصال. The split-tunnel page scans for apps
  each time it opens. Turn on split tunnelling to edit the list.
  Confirm changes on the method page.
  During a connection, click the rocket for sharing, access checks and
  traffic totals. The side tab also opens the traffic counters.
- Automatic selection interleaves normal countries, skips failed rows and
  preserves the first measured working profile in each country. Residential
  connections require a selection with a successful test. The subscription meter blocks new sessions
  after exhaustion without terminating an existing connection solely for usage.
- The list shows measured HTTP 204 latency through the selected pool. A
  primary and backup HTTPS destination share four seconds. If the first
  response takes under a second, ranking tries a second sample on that
  connection. A failed retry or a new connection preserves the first sample.
  The smart choice also considers variation and recent failures. Two or
  more consecutive failures pause a link for 30, 120, then 300 seconds.
  Health history stays in memory and clears on logout or network loss.
  Active pools favor stable routes with passive monitoring and dial failover.
- A session samples the selector in memory every two seconds (ten when the
  display is off). Untested reserve members are explored separately. Only
  after 20 continuous seconds of exhaustion can two failed TLS pairs,
  a conclusive 32 KiB sweep and physical internet checks authorize replacing
  the main pool. A working member or live reply vetoes replacement. Recovery
  uses Microsoft, Cloudflare and Google endpoints. Device checks bind to
  Ethernet or Wi-Fi outside the tunnel and skip recovery on uncertain paths.
  The new generation must pass a data check before the eight-second proof
  expires. Replacements retain the host TUN, DNS, policy and shared listener,
  rotate private loopback credentials, and retire stale main connections.
  Retry delays increase from 60 seconds to ten minutes. Sleep, network
  changes, logout and manual disconnect invalidate outstanding work.
- The displayed exit address and IANA zone are sampled together from
  ipwho.is over the main pool. A subsequent connection may exit elsewhere.
  Changing the Mac time zone is a separate, confirmed, system-wide action.
  The signed daemon restores the original zone on disconnect or user switch
  and checks its private journal on restart. A manual change takes precedence.
- The access panel checks TLS handshakes with Google, YouTube, Instagram and
  Telegram through the same primary pool. It does not check login, media
  playback or messaging. Local traffic totals group identified apps by display
  name and aggregate unknown owners. Only names, byte counts and the start
  time of the counting period persist. Imported usage has no recorded start
  time until the first reset.
  The left drawer shows downloads, uploads and totals since the last reset,
  including direct routes observed by the core. Internal probes are excluded.
  The VPN session meter remains separate. Click a heading to sort, the reset
  arrow to confirm clearing, or press Escape to dismiss. Statistics are saved
  locally every ten seconds and at teardown. Counters opened in a previous
  release keep their totals, which excluded tracked direct traffic.
- Login can retry resolution using HTTPS DNS on a pre-send failure. Redirects
  and ambiguous writes never trigger a second credential submission. Renewal
  uses a validated shop link on the sign-in screen after expiry.

## Connection settings

- Full tunnel supports selecting .app bundles and individual executables,
  including folder selection and filtered bulk selection (128 items). Recognized unselected processes
  connect directly. Unknown owners and shared WebKit helpers stay on VPN.
  Moving an app requires reselecting it. Game mode turns off app selection
  and connects ordinary traffic directly. Review both modes before enabling.
- Protected destinations and the separate Smart IP pool take precedence over
  split rules. An enabled Smart IP list without usable members rejects its
  matched domains. Explicit direct destinations are inactive in app mode.
  Eight Shield categories use embedded, version-pinned data. Rules cannot
  identify every encrypted name or separate services behind a shared IP.
- Per-session LAN proxy sharing uses a generated password and accepts local TCP
  connections on the selected private subnet only. It can be enabled and
  disabled during a session. The QR contains temporary credentials. Use a trusted network.
  The credentials are visible only during the session and transport to the
  proxy is not encrypted by the app. Connection recovery stays off while sharing.
- For direct sharing, enable Internet Sharing in macOS, wait for discovery,
  choose the sharing bridge and use full tunnel. The app routes captured
  bridge flows through the primary pool. The flow count cannot prove that
  other flows, NAT, DNS or IPv6 follow the same path. Verify with a second
  device and turn off Internet Sharing in macOS after use.
- Account maintenance queues a password change and requests a fresh login.
  Automatic checks use the public GitHub release API at startup and every
  30 minutes. If a public request fails, an existing authenticated GitHub CLI
  can retry it. Each new version is offered once per session when the server
  list is idle. Both download and installation require approval.
  The updater verifies digest, publisher, bundle, all slices, version and
  Gatekeeper, then swaps writable Applications installs after quit.
  For manual installation, download from GitHub Releases and use Finder.
  No GitHub access token is distributed with the app.

Before wider distribution, verify login, a real subscription, both network
modes, interrupted connections, disconnect, expiry, logout, network restoration,
and cold launch from Applications on each architecture. CI checks the binaries,
runs automated tests and verifies the signed image. Device testing is separate.

## Development

See [project rules](AGENTS.md), [code graph](docs/codegraph/overview.md),
[Windows reference](windows/README.md), [feature audit in Persian](docs/mac-features.fa.md) and [Throne notices](core/NOTICE.txt).
The runner is generated from a pinned Flutter SDK during CI. Use the same
toolchain as [.github/workflows/macos-release.yml](.github/workflows/macos-release.yml).
On macOS run `bash ci/bootstrap.sh` once in a fresh checkout, then
`flutter pub get`, `flutter analyze` and `flutter test`. For an official
release use the reviewed main push. Version and build must both increase.

## Release credentials

GitHub Actions uses MACOS_CERTIFICATE_P12_BASE64, MACOS_CERTIFICATE_PASSWORD,
APPLE_TEAM_ID, APPLE_ID, APPLE_APP_SPECIFIC_PASSWORD and IRSPEEDY_API_CONFIG.
The last value is JSON with IRSPEEDY_SERVER_KEY and IRSPEEDY_REQUEST_ID.
Values are never printed or checked into the repository. The client
configuration is compiled into the release app. Never store server privileges
in that configuration.

Only the signed and stapled DMG, SHA256SUMS and matching Throne source archive
are distributed. The private release links require GitHub repository access.
Use workflow_dispatch to retry an unpublished version after fixing an external
problem. A changed source tree requires a fresh version.

Official builds require a separate IRSPEEDY_CRASHRELAY_DSN Actions secret for
macOS. Use an ingest-only DSN from CrashRelay API 1.0.5 or later. Anyone can
extract it from the distributed binary. Never use a read, administrative or
server signing key. A local build without this setting sends no reports.

Official builds report errors automatically from startup, including after an
upgrade. Earlier local reporting preferences no longer apply. The app reports fixed categories for
unexpected Flutter, async, login, service startup and connection failures.
Each event includes the time, app version and build, and a random event ID.
Reports omit account details, server addresses, exception text and device
identifiers.
