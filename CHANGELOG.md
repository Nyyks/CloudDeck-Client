# Changelog

All notable changes are recorded here, following [Keep a Changelog](https://keepachangelog.com/).

## [Unreleased]

### Added
- **Host bundles for CloudDeck Pro (Fedora 45).** The Pro plans run Fedora 45, and every host
  bundle so far was built on Fedora 43, so `install.sh` refused it there. CI now builds Sunshine
  once per Fedora version in `host/sunshine-patches/FEDORA_VERSIONS` (43 and 45; GCC 15 on 45,
  like upstream's package). Each release, and the daily Sunshine watch, attaches a bundle per
  Sunshine and Fedora version; the host updater already picks the one for its Fedora version.

### Changed
- `install.sh` checks the VM's Fedora version against the bundle's (`-fc<version>-` in its name)
  instead of requiring 43, and names the file to download if they differ.
- Install steps: pick the bundle by Sunshine and Fedora version, and remove older downloads
  first. Every release so far had a bundle of the same name, so a new download could end up as
  `…(1).tar.gz` while the install commands picked up the old file.
- Host builds link against the Fedora release's original packages, not its updates, so they
  run on every CloudDeck image of that Fedora version. A build against the Fedora 45 updates
  needed Qt 6.12, which the Pro image doesn't have yet.

### Fixed
- `install.sh` reused an installed release folder of the same name without unpacking, so a
  rebuilt bundle (same Sunshine version and patches) kept the old build. A rebuild now goes into
  its own folder. A build the VM lacks libraries for is removed again instead of left behind.

## [1.3.1] - 2026-12-15
Host fix: the patched Sunshine now starts on CloudDeck VMs, so the microphone and the other
host features work. The clients are unchanged since 1.2.2. Hosts on 1.3.0 that run on their
own build's Sunshine version update themselves. A host that runs a build for another Sunshine
version (mismatch ignored at install) needs one manual install of this release's bundle.

### Fixed
- Host, system-wide install: the patched Sunshine (2026.914) hung at startup and never
  served, so the health check fell back to stock Sunshine (no microphone). It was waiting
  for an answer to a screen-sharing prompt from the XDG portal, which it tries even when KMS
  capture works. The launcher now passes `capture=kms` (`capture=kwin` per-user, as before),
  unless `sunshine.conf` or `~/.config/clouddeck-client/sunshine-capture` chooses a method.
- CI: the host bundle job failed on 1.3.0 tags (relative paths in `make-bundle.sh`). The 1.3.0
  bundle was built afterwards by the Sunshine watch.
- Host builds: patches that don't apply cleanly are retried with fuzz 2, not 3. Fuzz 3 could
  apply a hunk in the wrong place.

## [1.3.0] - 2026-12-15
Host side for CloudDeck plans without root, self-updating host builds, and a host build for
every new Sunshine release. The clients are unchanged since 1.2.2. Not yet verified on a VM by
the owner. Hosts on 1.2.2 or older need one manual install of this release's bundle; after that
it updates itself.

### Added
- **Host install without root** (docs/host-setup.md, ADR-0014). For CloudDeck plans without
  sudo, `./install.sh` (no `sudo`) installs the host side for the desktop user only, in
  `~/.local/share/clouddeck-client`, with user units for the agent and the updater. Microphone,
  clipboard, display matching and the network test work; USB passthrough needs the
  system-wide install. Without root Sunshine can't use KMS capture, so the patched build
  captures through KWin there.
- **Host updates install themselves.** A timer on the VM (5 minutes after boot, then every
  6 hours) installs the newest host bundle for the VM's Sunshine version from the releases.
  It never interrupts a stream: during one, the update takes over at the next VM start and is
  checked then. Desktop notifications on the VM when an update was installed or failed, or
  when the VM's Sunshine has no host build yet. `--no-auto-update` (or `auto_update=0`)
  makes it notify only.
- CI builds a host bundle for **every new Sunshine release** (`sunshine-watch.yml`, daily) and
  attaches it to the latest release, so one is ready when CloudDeck's image updates. If our
  patches no longer apply or build, it opens an issue. Patches that only need fuzz to apply
  are applied with fuzz, and the CloudDeck unit tests then run as well.

### Changed
- Version mismatch on install: `install.sh` still prints the error, then asks whether to
  install anyway (`--ignore-version-mismatch` without a terminal). If you say yes, the
  launcher runs the patched build on that exact Sunshine version; another image update brings
  back the automatic fallback to stock.
- The post-install health check also fails, and falls back to stock, when the patched
  Sunshine serves but found no working capture method or encoder.
- The patched Sunshine finds its assets relative to its release folder (like upstream's
  AppImage), so the same build runs from `/var/opt` and from the home directory.
- `install.sh --no-restart` now also leaves a running host agent alone; the new one starts
  with the next boot.

## [1.2.2] - 2026-11-18
System shortcuts on the Raspberry Pi and on Chromebooks. Verified by the owner on a Pi and a
Chromebook.

### Fixed
- Raspberry Pi .deb: Win, Alt+Tab and the other system shortcuts stayed with the desktop in every
  mode. Raspberry Pi OS's labwc doesn't offer the Wayland protocol that SDL's keyboard grab uses,
  so the grab did nothing. On such desktops the stream now reads the keyboards directly
  (`/dev/input`) while it has the keyboard. That needs the `input` group, and the default Pi user
  is in it. The grab lets go on focus loss, when the menu opens and when capture is off, and also
  if the stream stops taking keys (docs/keyboard-capture.md).
- Android on Chromebooks: a maximized stream window never went fullscreen, because ChromeOS app
  windows count as multi-window. ChromeOS only hands its shortcuts to fullscreen apps, so the
  stream now asks for fullscreen.
- Android: after an Alt+Tab that Android kept for itself, Alt could stay held on the CloudDeck.
  Modifiers are now released there when the stream loses focus.

### Added
- Android: **Ctrl+Tab stands in for Alt+Tab** (docs/keyboard-capture.md). Android before 16 QPR1
  keeps the first Alt+Tab for itself (on a Chromebook it opens ChromeOS's window switcher), and no
  app can change that. Keep Ctrl held and tap Tab to move through the CloudDeck's windows. Change
  it under Settings → Devices → Keyboard: Ctrl+Tab (default), Alt+` or Off. The Search key always
  stays with ChromeOS.

## [1.2.1] - 2026-11-10
Bugfix: the in-stream menu on the Raspberry Pi .deb. Verified by the owner on the Pi.

### Fixed
- Raspberry Pi .deb and other native-Wayland desktops: no in-stream menu button, and the shortcut
  (Ctrl+Alt+Shift+O) and Select+L1+R1+B did nothing. The overlay only knew how to stack windows
  on Windows and X11. On wlr-layer-shell desktops (Raspberry Pi OS's labwc, Wayfire, sway, KDE),
  the button and menu are now overlay surfaces above the stream. On GNOME the shortcut opens the
  menu as a window. The desktop on-screen controller stays unavailable on native Wayland
  (ADR-0009, "Native Wayland").
- CI: the linuxdeploy downloads retry. A network failure there failed the first v1.2.0 run.

## [1.2.0] - 2026-11-09
Android TV, system shortcuts and Linux packages, after the owner's weekend test of 1.1.1. The owner
tested the Windows zip, the Android APK and the Raspberry Pi .deb.

### Added
- System shortcuts on desktop (docs/keyboard-capture.md): *Send Win, Alt+Tab and other system
  shortcuts to the CloudDeck* has three modes.
  - **Never** (default).
  - **While the stream window is active**: also with the mouse released and in windowed mode.
  - **Always while streaming**: on Windows, also while another window on the PC is active.
    Linux can't take keys from other windows, so there it works like *While the stream window is active*.
  - In the in-stream menu: a **System keys** tile (on or off for this stream, like
    Ctrl+Alt+Shift+K) and the mode choice in *Display, mouse and keyboard*.
- Linux .deb packages, installing a `clouddeck-client` command and a menu entry:
  - **Raspberry Pi OS Trixie (64-bit)**: a native build against Raspberry Pi OS's own libraries,
    including Raspberry Pi's FFmpeg. This gives the Pi 5 hardware HEVC decoding.
  - **Generic x86_64** (Debian, Ubuntu, Mint…): the AppImage's contents under `/opt`.
  - Both install next to stock Moonlight.

### Changed
- The Raspberry Pi download is the Trixie .deb instead of the arm64 AppImage.
- Android APK also contains 32-bit ARM and x86 code (about 4 MB bigger).
- Saved settings that used the old *In fullscreen* system-shortcut mode now read as *While the
  stream window is active*.

### Fixed
- Android TV: the APK didn't install ("App not installed"). Most TVs run a 32-bit system,
  and the APK had only 64-bit native code.
- Raspberry Pi 5: "No functioning hardware accelerated video decoder was detected". The AppImage's
  upstream FFmpeg has no decoder for the Pi 5's HEVC block; the .deb uses Raspberry Pi's.
  The black stream and the green-tinted UI afterwards are expected to go with it (native Mesa,
  Qt and SDL instead of bundled ones). To be confirmed on a Pi 5.
- Linux: the sign-in wasn't remembered where no keychain (Secret Service) runs, e.g. on
  Raspberry Pi OS. The session token now goes to a file only you can read
  (`~/.config/CloudDeck-Client/secrets/`). Your password is still never stored.

## [1.1.1] - 2026-11-06

### Fixed
- Desktop: the in-stream menu button was missing in windowed mode while the stream held the mouse
  (1.1.0 only kept it in fullscreen). It's now shown in every mode, dimmed while the mouse is
  captured, and shown afresh when switching between windowed and fullscreen.

## [1.1.0] - 2026-11-06
Polish and fixes after the first stable release, tested by the owner. Downloads: Windows MSI and zip,
Linux AppImage (x86_64 and aarch64 for the Raspberry Pi), Android APK, and the VM host bundle.

### Added
- Resolution and display-mode quick picks on the desktop home screen, next to the mic chip. On Android,
  the stream tile on Home opens a resolution picker. Both are also in the in-stream menu, as before.
- About page (desktop: the link under Sign out; Android: a card on the Account page). It shows the
  version, an update check against GitHub releases, and links to GitHub and Buy me a coffee.
  The update check only works while the repository's releases are public.

### Changed
- Settings are grouped: a **Controls** page holds Keyboard & mouse, Gamepad and USB as tabs. The desktop
  General page hides its advanced options behind "Show advanced settings…".
- Windows MSI installs per user into `%LOCALAPPDATA%\Programs\CloudDeck Client` and no longer needs
  admin rights. It bundles the VC++ runtime and adds no firewall rule (the client only connects out).
  Uninstall the 1.0.0 MSI, which was per-machine, before installing this one.
- Android app name is "CloudDeck Client" (no "(Debug)").
- Desktop: the settings gear in the top right of the home screen is gone (Settings is in the sidebar).
- Desktop: the in-stream menu button also shows in fullscreen while the pointer is captured, dimmed.
- Android APK is named `CloudDeckClient-<version>-android.apk`.
- README rewritten with a feature overview. The user guide is reorganised and matches the current pages and menus.
- Multiple monitors stay one wide VM screen. Separate outputs (Phase 4b, VM kernel arguments) are
  not planned for now (ADR-0007 amendment 2).

### Fixed
- Connect could hang on "Waiting for network address" when the local DNS cache lags behind CloudDeck.
  After 15 seconds, the clients connect to the public IP that the CloudDeck API reports. The host is
  still checked by its unique ID and pinned certificate.
- Connect could wait forever when CloudDeck hadn't reported a public IP yet. It now gives up after 60 seconds.

## [1.0.0] - 2026-11-05
First stable release: every phase of the brief is implemented. Windows is verified by the owner;
Android was tested by the owner, and the fixes made after that test were checked on an emulator
against a local Sunshine. Linux, multiple monitors and the Raspberry Pi build are not verified yet
(see docs/STATUS.md).

### Added
- Resolution in the in-stream menu: desktop restarts the stream in place at the new size; Android
  reconnects at it. Also an on-screen controller tile in the Android menu.
- Raspberry Pi / ARM64 Linux AppImage (CI: `linux-arm64.yml`; locally: `tools/build-linux-arm64.sh`). Not verified on a Pi yet.
- Controller as mouse (docs/controller-mouse.md): Select+L1+R1+A switches a controller between gamepad
  and mouse, a menu tile does it for all controllers, and controllers can start as a mouse. Desktop and Android.
- One settings menu: Moonlight's streaming settings are part of the CloudDeck settings (ADR-0013 amendment);
  new Mouse & keyboard page on desktop; Moonlight's list is the Stream page on Android.
- Tidier in-stream menus with quick toggle tiles on desktop and Android (ADR-0009 rev. 3).
- New home screen (ADR-0013, Phase 7): sidebar pages, a round Connect button and tiles, at least
  48 px touch targets and visible focus rings; works with D-pad, gamepad and TV remote on desktop and
  Android. (A second "Launcher" layout was tried and removed at the owner's request.)
  - Desktop has headless QML navigation tests with screenshots.
- Host install (`host/install/`): patched Sunshine with an automatic fallback to stock,
  plus the Go host agent as a system unit. The CloudDeck default app list is kept.
- Microphone passthrough (protocol v1, docs/protocol-extensions.md): desktop and Android
  capture, plus host Sunshine patch 0001. Verified on Windows.
- USB passthrough (ADR-0006): agent tunnel (Sunshine patch 0002) and vhci attach.
  - Windows uses usbipd-win (verified).
  - Linux uses a pkexec helper on usbip-host (tested with fake kernels only).
- Multiple monitors as one wide stream, and fitting the VM's resolution to the stream window
  (follows resizes and fullscreen toggles with an in-place stream restart)
  (ADR-0007). The agent switches KWin's mode for the stream and restores it afterwards.
  Fit to window is verified on Windows. Multiple monitors are not verified yet.
- `host/tools/display-test.sh`: a 15-second, self-reverting check of KWin custom modes.
- Two-way text clipboard sync during streams (ADR-0008), through the agent and Plasma's Klipper.
  On by default. Verified on Windows.
- In-stream menu on desktop (ADR-0009): a round CloudDeck button at the top centre or Ctrl+Alt+Shift+O
  opens a panel with display, mouse mode, audio and mic settings, live USB device switching,
  reconnect, disconnect, and shutting down the VM.
- Auto-reconnect on desktop (ADR-0010): network drops reconnect in place (5 attempts), restoring
  clipboard sync and USB devices.
- Network test with recommended settings and a low-bandwidth preset (ADR-0011).
- Configurable Ctrl+Alt+Shift shortcuts on desktop (ADR-0012).
- Controller remapping profiles on desktop and Android (docs/controller-profiles.md) and a live Xbox/Nintendo
  layout switch in the in-stream menus.
- On-screen controller button style (Xbox or PlayStation) and saved layouts on Android.
- On-screen controller on desktop too (docs/on-screen-controller.md), for touchscreen devices.
- Full on-screen keyboard on Android and desktop (docs/on-screen-keyboard.md); gamepad combos
  Select+L1+R1+Y (keyboard) and Select+L1+R1+B (CloudDeck menu).
- In-stream menu on Android: a CloudDeck button or Back opens mic mute, stats, keyboard,
  disconnect and shut down (ADR-0009).
- The official CloudDeck mark as the app icon and the menu button (private use; see THIRD_PARTY_NOTICES).

### Fixed
- Android: disconnecting from a stream crashed the app. moonlight-common-c's connection cleanup
  asserted on the microphone lock, which lives for the whole process; it is now exempt from that
  check (debug builds abort on it; reproduced and verified against a local Sunshine on an emulator).
- The CloudDeck's desktop now switches to the stream resolution for every stream on desktop and
  Android, not only with "Fit to window", so e.g. a 1280×720 handheld no longer gets a scaled
  1920×1080 desktop (ADR-0007 amendment).
- Windows: the .msi failed when run directly ("Could not write value DesktopShortcutInstallState");
  it now creates the desktop shortcut by default.
- Android: opening the Stream settings crashed the app (Moonlight preferences that others depend on were
  removed without detaching them).
- Start and connect timed out when the host was already known under a new VM IP.
- HTTP/2 errors with the CloudFront API endpoint (desktop now uses HTTP/1.1).
- A second stream in the same client run hung on "Loading app list", then failed with
  "app not found".

## [0.1.0] - 2026-11-04
Phase 1 MVP. Verified end-to-end on Windows and Android against the real CloudDeck VM.
### Changed
- Own version number (0.1.0) from `client-desktop/app/version.txt`, shared by all clients.
  CI checks that release tags match it.
### Planned
- Phase 6 (controllers: extended support, remapping, on-screen controller) added to the scope.

## [0.1.0-alpha.1] - 2026-11-04
### Added
- Phase 1: moonlight-qt v6.2.0, moonlight-android v12.2, and moonlight-common-c imported as
  subtrees. Both clients build the shared `common/`.
- CI matrix: Windows MSI + portable zip, Linux AppImage, Android APK; tags publish a release.
- Rebrand for side-by-side installs (ADR-0005).
- CloudDeck integration on desktop and Android: sign-in (refresh token in the OS keychain),
  VM card with Start/Stop/Restart, one-click start-and-connect, automatic pairing via the
  portal, optional auto-stop. Unit tests on both platforms share fixtures.
- Docs: architecture, building, user guide.
- Repository skeleton, GPL-3.0 license, gitleaks pre-commit hook.
- Phase 0 docs: brief, feasibility draft, reverse-engineered CloudDeck portal API, ADRs 0001–0003.
- Read-only host inventory script (`host/install/inventory.sh`).
- Phase 0 completed: host inventory, live-verified portal API (auth, refresh, start/stop timings),
  upstream port-allowlist finding, ADR-0004 (agent tunnel over Sunshine HTTPS).
### Fixed
- `inventory.sh` now redacts `Bearer`/`Basic` tokens and URL token parameters, and skips the
  multi-hundred-KB rpm-ostree image metadata.
