# NixOS on a ThinkPad T14 Gen 2

The whole machine is this flake: `nixosConfigurations.t14` builds the system
and, through Home Manager, every program's configuration. This README covers
only what Nix can't carry: firmware, the install, and the manual steps after it.

**Target:** ThinkPad T14 Gen 2 (Intel i5-1145G7, 16 GB, 256 GB NVMe), NixOS
26.11, GRUB, btrfs, Sway, NetworkManager, PipeWire. Hostname `t14`, user `maro`.

| Path | Holds |
|---|---|
| `flake.nix` | inputs, the `t14` system, the scripts as packages, the repo's devShell |
| `hosts/common/` | system on every machine: session, services, network, audio, OOM, nix-ld |
| `hosts/t14/` | this laptop: disk layout (disko), boot, sleep and hibernate, fingerprint; its screens, lid, touchpad and battery in the session (`home.nix`) |
| `home/` | user on every machine: sway and its services, shell, git, tmux, Neovim, agents; the files those modules read |
| `pkgs/tt/` | tt, agent sessions in tmux, with its tests |
| `pkgs/scripts/` | the bar's blocks and menus, caffeine, the clipboard menu, with their tests |

---

## 0. BIOS (F1 at the Lenovo splash)

- **Security → Secure Boot → Disabled.**
- **Config → Power → Sleep State → Linux** — exposes S3 (`deep`).

## 1. Install — DESTRUCTIVE

Write the [NixOS minimal ISO](https://channels.nixos.org/nixos-26.11/latest-nixos-minimal-x86_64-linux.iso)
to a USB stick and boot it in UEFI mode:

```sh
sudo dd if=latest-nixos-minimal-x86_64-linux.iso of=/dev/<stick> bs=4M status=progress oflag=sync
```

Get online: a cable or phone tethering just works; for Wi-Fi:

```sh
sudo systemctl start wpa_supplicant
wpa_cli                       # add_network, set_network 0 ssid "<name>", set_network 0 psk "<key>", enable_network 0
```

`<host>` is a directory in `hosts/`. A new machine starts as a copy of an
existing one, with its disk in `disko.nix`, plus an entry in `flake.nix`.

```sh
sudo -i
export NIX_CONFIG='experimental-features = nix-command flakes'
nix-shell -p git
git clone https://github.com/marovargovcik/dotfiles-nix /tmp/dotfiles-nix
cd /tmp/dotfiles-nix

lsblk                         # the disk hosts/<host>/disko.nix names gets erased
nix run github:nix-community/disko/latest -- --mode destroy,format,mount hosts/<host>/disko.nix
nixos-generate-config --root /mnt --no-filesystems --show-hardware-config > hosts/<host>/hardware-configuration.nix
git add hosts/<host>/hardware-configuration.nix

nixos-install --flake .#<host>  # asks for root's password
nixos-enter --root /mnt -c 'passwd maro'

mkdir -p /mnt/home/maro/projects
cp -r /tmp/dotfiles-nix /mnt/home/maro/projects/dotfiles-nix
nixos-enter --root /mnt -c 'chown -R maro:users /home/maro/projects'
reboot
```

## 2. First boot

Log in as `maro` at tuigreet; sway starts. Wi-Fi, if not joined already: `nmtui`
(bar click). Commit the hardware configuration the install generated, and push
once gh is logged in (§3):

```sh
cd ~/projects/dotfiles-nix
git commit -m "<host>: hardware configuration" hosts/<host>/hardware-configuration.nix
git push
```

Every change after that, system or user:

```sh
sudo nixos-rebuild switch --flake ~/projects/dotfiles-nix#<host>
```

Flakes see tracked files only: `git add` a new file before rebuilding.

## 3. Manual steps

Secrets and logins, which stay out of the Nix store:

- 1Password: sign in. A new SSH destination gets its own key and a Host block
  in `home/git.nix`.

- WireGuard: import each tunnel from 1Password into NetworkManager, then
  delete the file; nmtui's *Activate a connection* turns it on and off.

  ```sh
  nmcli connection import type wireguard file <name>.conf
  nmcli connection modify <name> connection.autoconnect no
  rm <name>.conf
  ```

- `gh auth login -s read:packages` (HTTPS) — logs in gh and, through it, git and Podman for ghcr.io.

- `claude` and `codex login`. Codex asks to trust tt's hooks, and each repo;
  trust both.

- `fprintd-enroll` — fingerprint at the lock screen: Enter on an empty prompt,
  then touch the reader.

- On the T14, provision the system credential for the DeepSeek gateway, then
  opt in through tt's role settings in [home/claude/CLAUDE.md](home/claude/CLAUDE.md).
  Any local process that can connect to the gateway can use your DeepSeek API quota.

  ```sh
  sudo install -d -m 0700 /etc/credstore.encrypted
  sudo bash -o pipefail -c 'umask 077; systemd-ask-password "DeepSeek API key" |
    systemd-creds encrypt --name=deepseek - /etc/credstore.encrypted/deepseek'
  sudo systemctl restart deepseek-gateway.service
  ```

Add an app to the launcher:

```sh
mkdir -p ~/.config/fuzzel/applications
ln -s /etc/profiles/per-user/maro/share/applications/<app>.desktop ~/.config/fuzzel/applications/
# or, for system packages (1Password, Firefox):
ln -s /run/current-system/sw/share/applications/<app>.desktop ~/.config/fuzzel/applications/
```

A repo's CLAUDE.md reaches Codex as AGENTS.md: `ln -s CLAUDE.md AGENTS.md`.

## 4. Projects

Nothing for development is installed globally (`home/dev.nix`). A project's
runtimes, build tools and language servers come from its own `flake.nix`
devShell; direnv loads it on `cd`:

```sh
echo "use flake" > .envrc && direnv allow
```

Its committed `.nvim.lua` starts the servers in Neovim opened there; `:trust`
it when Neovim asks.

This repo works the same way: its lint and test tools are in `flake.nix`'s
devShell. Once: `lefthook install`. Then `bats pkgs/*/test home/lf/test` and
`nix fmt`.

## 5. Rollback

Every rebuild is a generation, system and Home Manager together; the boot menu
lists the last 10. Boot an older one, or `sudo nixos-rebuild switch --rollback`.

## 6. Audit on a rebuilt machine

```sh
cat /sys/power/mem_sleep                          # s2idle [deep]; else BIOS §0
grep -o 'resume=[^ ]*' /proc/cmdline              # the swap partition, for hibernate
loginctl suspend-then-hibernate                   # sleeps; after 8h hibernates; session back on wake
cat /sys/bus/usb/devices/3-10/power/wakeup        # enabled: Bluetooth keyboard and mouse wake it
systemctl --failed; systemctl --user --failed     # 0 loaded units listed
systemctl --user status sway-session.target swayidle mako cliphist polkit-gnome caffeine-agents --no-pager | grep -c 'active (running)'
pgrep -a swayidle                                 # must contain 'idlehint'
resolvectl status | grep -A1 'Global' | grep 1.1.1.1
nmcli general                                     # connected
upower -d | grep -E 'percentage|critical-action'  # … Hibernate
lpstat -p; lpoptions -p Brother_DCP-1610W_series | grep -o 'brlaser[^ ]*'
nmcli -f NAME,TYPE connection | grep wireguard
systemctl is-active firewall
fc-match -v sans | grep -E 'hintstyle|rgba'       # hintstyle: 3, rgba: 1
# OOM: each window an app-*.scope, each tmux pane a run-*.scope under tt.slice;
# oomctl lists user-1000.slice (60%, 20s) and -.slice as monitored.
systemd-cgls --user --no-pager | grep -E 'tt.slice|app-.*scope|tmux.service'
oomctl
# A memory hog in a spare tmux pane: oomd kills that pane only, the other panes
# and the server stay, and oomd-notify says what went.
nix shell nixpkgs#stress-ng -c stress-ng --vm 1 --vm-bytes 110% --vm-keep
podman info --format '{{.Host.Security.Rootless}}'   # true
ls $XDG_RUNTIME_DIR/podman/podman.sock
```

## 7. Maintenance

```sh
cd ~/projects/dotfiles-nix && nix flake update                 # newer nixpkgs, Home Manager, disko, nixos-hardware
sudo nixos-rebuild switch --flake ~/projects/dotfiles-nix#t14
git commit -am "flake: update"
fwupdmgr refresh && fwupdmgr get-updates          # firmware; fwupdmgr update to apply
```

Generations older than 30 days are garbage-collected weekly.
