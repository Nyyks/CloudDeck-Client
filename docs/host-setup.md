# Host setup (CloudDeck VM)

SSH to the VM is blocked by CloudDeck's upstream filter, so you run these steps
yourself, in a terminal on the VM (Konsole, inside a stream).

## What gets installed

A patched Sunshine, built from the **same version** as the stock one
(2026.914.233613, and every newer Sunshine release as it comes out). It runs *instead of* the stock binary through a launcher.
Current patches:

| Patch | Adds |
|---|---|
| 0001 | Encrypted microphone stream. The first stream with the mic on creates the PipeWire source **CloudDeck Microphone**, which then persists until reboot. Disable with `systemctl --user set-environment CLOUDDECK_MIC=0` followed by a Sunshine restart. |
| 0002 | Tunnel from Sunshine's HTTPS port to the host agent, for paired clients only. |

Plus the **host agent** (`clouddeck-agent.service`; root, or you in a per-user
install). It handles:
- USB passthrough (ADR-0006; system-wide install only);
- switching the display mode during multi-monitor or "fit to window" streams
  (ADR-0007), restored when the stream ends;
- clipboard sync through Plasma's Klipper (ADR-0008);
- the network test (ADR-0011).

Logs: `journalctl -u clouddeck-agent -b` (per-user install: `journalctl --user -u clouddeck-agent -b`).

To check by hand that KWin accepts a wide mode, run `./display-test.sh 3840 1080 60`
(as yourself, not with sudo) in Konsole inside a stream, from the unpacked
bundle. You don't need to install anything first. It switches for 15 seconds
and always switches back.

Nothing in the read-only OS image changes, and stock Sunshine, its config, and
your pairings stay as they are. The full list is in
[host-changes.md](host-changes.md).

**Fail-safes:** the VM stays streamable even if the patched build is broken. The
launcher starts **stock** Sunshine instead when:
- a CloudDeck image update changes the Sunshine version,
- the patched build crash-loops (5 starts in 2 minutes),
- the post-install health check fails (it also fails if the patched build serves
  but found no working capture method or encoder), or
- you disable it by hand (`touch ~/.config/clouddeck-client/sunshine-disabled`).

## Install

1. In Konsole, remove host bundles you downloaded before:
   `rm -rf ~/Downloads/clouddeck-host-*`. A browser saves a new download of the
   same name as `…(1).tar.gz`, and the commands in step 3 would pick up the old one.
2. In the VM's browser (signed in to GitHub), open the repo's **Releases** and
   download `clouddeck-host-*.tar.gz` and its `.sha256` from the latest
   release. The release has a bundle per Sunshine version and Fedora version
   (CloudDeck's standard plans run Fedora 43, Pro plans Fedora 45): take
   `clouddeck-host-<Sunshine version>-…-fc<Fedora version>-x86_64.tar.gz`. This
   shows both versions:
   ```sh
   . /etc/os-release; echo "Sunshine $(rpm -q --qf '%{VERSION}' Sunshine), Fedora $VERSION_ID"
   ```
   `install.sh` refuses a bundle for another Fedora version (`--force` installs
   it anyway, but its Sunshine most likely can't load its libraries there and the
   launcher falls back to stock).
3. In Konsole:
   ```sh
   cd ~/Downloads
   sha256sum -c clouddeck-host-*.tar.gz.sha256
   tar xzf clouddeck-host-*.tar.gz
   cd clouddeck-host-*/
   sudo ./install.sh      # if your CloudDeck plan gives you sudo
   ./install.sh           # if it doesn't: per-user install, see below
   ```
4. About 15 s later Sunshine restarts and **your stream drops**. Reconnect with
   CloudDeck Client.
5. Check the result:
   ```sh
   cat ~/.config/clouddeck-client/last-healthcheck      # "ok ..." expected
   journalctl --user -u app-dev.lizardbyte.app.Sunshine -b | grep clouddeck-client
   ```
   `starting PATCHED Sunshine` means the patched build is active.
   `starting STOCK Sunshine (...)` shows why it fell back.

Rerunning `install.sh` is safe: it only changes what's different. `./install.sh --help`
lists the options.

### Without root (per-user install)

Run `./install.sh` without `sudo` and it installs for you only, without touching
anything outside your home directory:

| | System-wide (`sudo`) | Per-user (no root) |
|---|---|---|
| Files | `/var/opt/clouddeck-client`, `/var/lib/clouddeck-client` | `~/.local/share/clouddeck-client`, `~/.local/state/clouddeck-client` |
| Host agent | system unit, root | user unit (`systemctl --user status clouddeck-agent`) |
| Microphone, clipboard, display matching, network test | yes | yes |
| USB passthrough | yes | **no** (the kernel's `vhci_hcd` needs root) |
| Screen capture | KMS, like stock Sunshine (needs the `cap_sys_admin` file capability, which only root can set) | KWin's screencast protocol. Sunshine registers itself with KWin through a small file in `~/.local/share/applications`; no capability needed |

The launcher passes the capture method to the patched Sunshine: `capture=kms`
system-wide, `capture=kwin` per-user. Left to choose, Sunshine 2026.914 and newer
also try the XDG screencast portal at startup. On a CloudDeck VM that waits for a
"share your screen?" answer nobody can give, and Sunshine never starts serving.
The launcher doesn't pass a method if your
`~/.config/sunshine/sunshine.conf` sets a `capture` method itself. To force another
one, put its name in `~/.config/clouddeck-client/sunshine-capture` (`auto` lets
Sunshine choose). If the patched build can't capture this way, the health check
sees it (Sunshine logs *Unable to find display or encoder*) and switches back to
stock Sunshine, and you get a desktop notification.

If a system-wide install exists, a per-user install refuses to run (use `sudo
./install.sh` to update it). `--force` installs per-user anyway; it then takes over
Sunshine. A later `sudo ./install.sh` takes over from a per-user install and stops
its user units.

### Version mismatch

The patched build should match the VM's Sunshine version exactly. If the bundle is
built for another version, `install.sh` prints an error saying so and asks whether
to install anyway:

```
ERROR: version mismatch: this bundle is built for Sunshine 2026.914.233613, but this CloudDeck has Sunshine 2026.1215.151033.
Install anyway and run this build on Sunshine 2026.1215.151033? [y/N]
```

Answer `y` (or pass `--ignore-version-mismatch`; without a terminal it refuses
unless you pass it) and the launcher runs the patched build on that exact Sunshine
version. The answer is remembered for this build and this version only
(`<release>/ALLOW-STOCK-VERSION`): if CloudDeck's image moves Sunshine again, stock
runs until a matching build is installed. The crash-loop guard and the health check
still apply.

## Updates

`install.sh` also installs `clouddeck-host-update.timer` (a system timer for the
system-wide install, a user timer for the per-user one). A few minutes after boot and
every 6 hours it looks in this repo's releases for the newest host bundle built for
the VM's Sunshine version, and installs it:

- **While you're streaming, an update never interrupts you.** It is installed
  without restarting Sunshine and takes over the next time Sunshine starts (usually
  the next VM start), where the launcher checks that it serves and falls back to
  stock if it doesn't. When nobody is streaming, it switches over right away.
- You get a desktop notification when an update was installed, when one failed,
  and when CloudDeck's image moved to a Sunshine version that has no host build yet.
  CI builds one for every new Sunshine release, usually within a day, and the timer
  installs it as soon as it's there.
- Only bundles from releases are installed (not pre-releases), and never an older
  release than the installed one. A bundle you built yourself (`build-local.sh`)
  isn't replaced automatically; you only get a notification.

```sh
# what the updater did last
cat /var/lib/clouddeck-client/update-status          # per-user: ~/.local/state/clouddeck-client/update-status
# check now / install now (a running stream drops); per-user: without sudo, under ~/.local/share
sudo /var/opt/clouddeck-client/libexec/clouddeck-host-update --check
sudo /var/opt/clouddeck-client/libexec/clouddeck-host-update --now
# notify only, never install automatically (auto_update=1 turns it back on)
echo auto_update=0 | sudo tee /var/lib/clouddeck-client/update.conf
```

`install.sh --no-auto-update` / `--auto-update` set the same thing. To stop the
checks altogether: `sudo systemctl disable --now clouddeck-host-update.timer`
(per-user: `systemctl --user disable --now clouddeck-host-update.timer`).

The updater downloads from GitHub over HTTPS and checks the bundle against its
`.sha256` from the same release before it installs anything.

## Uninstall

```sh
sudo /var/opt/clouddeck-client/uninstall.sh            # back to stock, keep files
sudo /var/opt/clouddeck-client/uninstall.sh --purge    # also delete everything we added
~/.local/share/clouddeck-client/uninstall.sh [--purge] # per-user install (no sudo)
```

## After a CloudDeck image update

If CloudDeck ships a newer Sunshine, the launcher sees the version mismatch and
runs stock Sunshine. Streaming keeps working; only the CloudDeck-Client host
features pause. The host updater installs the bundle for the new version once it
exists. CI (`.github/workflows/sunshine-watch.yml`) builds one for every new
Sunshine release and attaches it to the latest release. If our patches no longer
apply or don't build, it opens an issue instead, and the patch series needs a rebase
(`host/sunshine-patches/`).
