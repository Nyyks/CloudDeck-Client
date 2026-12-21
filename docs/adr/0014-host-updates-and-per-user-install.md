# ADR-0014: Per-user host install, version-mismatch override and host self-update

- Status: Accepted (implemented; not yet verified by the owner on a VM)
- Date: 2026-12-15

## Context
- A new CloudDeck plan gives users no root on the VM. The host install needed
  `sudo`: it puts files in `/var/opt` and `/etc`, sets file capabilities on the
  patched Sunshine (KMS capture needs `CAP_SYS_ADMIN`) and runs the agent as root.
- `install.sh` refused a bundle built for another Sunshine version than the VM's,
  and the launcher refused it at every start. The owner wants the error kept, but
  wants to be able to choose to run the build anyway.
- Keeping the host side current was left to the user: after a CloudDeck image
  update moved Sunshine, the host features paused until someone rebased the patches,
  built a bundle and the user installed it by hand.

## Decision
- **Per-user install, chosen by who runs `install.sh`.** Without root it installs
  under `~/.local/share/clouddeck-client` (files) and `~/.local/state/clouddeck-client`
  (state), with user units for the agent and the updater and the same Sunshine
  drop-in. `<base>/MODE` records the mode; the launcher, health check and updater
  find their base from their own location.
- **One Sunshine build for both modes.** `build.sh` sets
  `SUNSHINE_ASSETS_DIR_DEF=./share/sunshine`, the mechanism upstream uses for its
  AppImage: Sunshine finds shaders, web UI and defaults relative to its working
  directory, and the launcher `cd`s into the active release first. Bundles record
  `assets=relative` in `BUILD-INFO`; a per-user install refuses older builds.
- **Capture without root goes through KWin.** Upstream's `kwingrab` uses KWin's
  `zkde_screencast_unstable_v1` and registers itself with KWin through a desktop
  file in `~/.local/share/applications`; it needs no capability. The per-user
  launcher passes `capture=kwin` (unless `sunshine.conf` sets a method, or
  `~/.config/clouddeck-client/sunshine-capture` overrides it), so Sunshine doesn't
  pick the XDG portal, which would ask on screen and block startup. The system-wide
  launcher passes `capture=kms` for the same reason: Sunshine probes the portal even
  when KMS works, and 2026.914 hung there on a CloudDeck VM. The health check
  now also fails when Sunshine serves but logged that it found no display or
  encoder, so a VM where this doesn't work goes back to stock.
- **Agent as the user**, with `-usb=false`: display matching, clipboard and the
  network test work as the desktop user; `usersession` no longer switches
  credentials when it already runs as that user (non-root can't `setgroups`). The
  socket moves to `$XDG_RUNTIME_DIR`; patch 0002 already reads
  `CLOUDDECK_AGENT_SOCKET`, which the launcher sets. USB passthrough stays
  system-only (`vhci_hcd` sysfs writes and `modprobe` need root).
- **Version mismatch: error, then the user's choice.** `install.sh` prints the
  error, then asks (or takes `--ignore-version-mismatch`; non-interactive runs
  refuse without it). Yes writes the VM's Sunshine version to
  `<release>/ALLOW-STOCK-VERSION`; the launcher runs that build on exactly that
  version. Another image update brings back the fallback. Crash-loop guard and
  health check still apply.
- **Host self-update.** `clouddeck-host-update` runs from a timer (5 min after
  boot, then every 6 h): it lists this repo's releases, picks the newest bundle
  named for the VM's Sunshine version (and Fedora version), skipping pre-releases
  and never going back to an older release, verifies its `.sha256` and runs its
  `install.sh --auto`. While a client is connected (Sunshine's last
  `CLIENT CONNECTED`/`DISCONNECTED` log line this boot) it adds `--no-restart`:
  the release is activated for the next Sunshine start, and the launcher then
  schedules `sunshine-healthcheck --verify`. Otherwise it switches over right away.
  Desktop notifications (`notify-send`, or `gdbus` as a fallback) for installed and
  failed updates, and once per Sunshine version that has no bundle yet.
  `update.conf` `auto_update=0` (`install.sh --no-auto-update`) notifies only;
  bundles labelled `dev-*`/`local-*` are never replaced automatically.
- **CI builds a bundle for every new Sunshine release.** `sunshine-watch.yml`
  runs daily and after each Host run. When the latest release has no bundle for
  Sunshine's latest release (optionally its newest pre-release), it calls
  `host.yml` (now reusable, with `sunshine_tag`, `release_tag` and `ref`) from the
  release's own tag and attaches the result. `build.sh` retries a patch that
  doesn't apply with `patch -F2`, then also runs the CloudDeck unit tests and marks
  the build `patches=fuzzy`. A failure opens one issue per Sunshine version; the
  daily check skips that version while the issue is open.
- **One bundle per Fedora version** (amendment, 1.3.2). CloudDeck Pro runs Fedora 45,
  the standard plans 43, and a build links against its Fedora's libraries.
  `host/sunshine-patches/FEDORA_VERSIONS` lists the versions; `host.yml` builds
  Sunshine in a `fedora:<version>` container for each (GCC as upstream's package:
  14 up to 43, 15 from 44), and the watch tracks Sunshine and Fedora version pairs
  (issues name both). Builds link against the release repository only (no
  updates; `dnf distro-sync --repo=fedora` first): CloudDeck images lag behind
  Fedora's updates (the Pro image lacked Qt 6.12). `install.sh` compares the VM's Fedora with the bundle's
  (`-fc<version>-`); the updater already picked bundles by Fedora version. A ref
  without `FEDORA_VERSIONS` (1.3.1 and older) builds only Fedora 43, because its
  `install.sh` refuses any other version.
- No client-side reminder: the host notifies the user on the VM's own desktop,
  which they see while streaming, and installs updates itself.

## Consequences
- Users without root get everything except USB passthrough. Whether KWin capture
  works as well as KMS on CloudDeck's GPU (latency, HDR, cursor) still has to be
  checked on a VM; if it doesn't serve at all, the health check falls back.
- Host updates no longer need the user, unless the patches stop applying; then
  an issue tells the maintainer.
- Release pages can carry several host bundles, one per Sunshine version.
- Auto-update means code from this repo's releases is installed as root on
  system-wide installs. The checksum only guards against corrupt downloads; trust
  rests on the GitHub repository and its releases, as with a manual install. It can
  be turned off (`auto_update=0`, or disabling the timer).
