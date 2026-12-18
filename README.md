# NixOS on a ThinkPad T14 Gen 2

The whole machine is this flake: `nixosConfigurations.t14` builds the system
and, through Home Manager, every program's configuration. This README covers
only what Nix can't carry: firmware, the install, and the manual steps after it.

**Target:** ThinkPad T14 Gen 2 (Intel i5-1145G7, 16 GB, 256 GB NVMe), NixOS
26.11, GRUB, btrfs, Sway, NetworkManager, PipeWire. Hostname `t14`, user `maro`.

| Path | Holds |
|---|---|
| `flake.nix` | inputs, the `t14` system, the scripts as packages, the repo's devShell |
| `hosts/t14/` | system: disk layout (disko), boot, services, PAM, network, power, OOM; the speaker tuning |
| `home/` | user: sway and its services, shell, git, tmux, Neovim, agents; the files those modules read |
| `pkgs/tt/` | tt, agent sessions in tmux, with its tests |
| `pkgs/scripts/` | the bar's blocks and menus, caffeine, the clipboard menu, with their tests |

---

## 0. BIOS (F1 at the Lenovo splash)

- **Security → Secure Boot → Disabled.**
- **Config → Power → Sleep State → Linux** — exposes S3 (`deep`).
- Boot the NixOS minimal ISO: F12 → USB.

## 1. Install — DESTRUCTIVE

disko partitions, formats and mounts the NVMe as `hosts/t14/disko.nix`
describes (ESP, 20G swap for hibernation, btrfs with `@`, `@home`, `@nix`,
`@var_log`).

```sh
sudo -i
nix-shell -p git
git clone https://github.com/marovargovcik/dotfiles-nix /tmp/dotfiles-nix

nix --experimental-features "nix-command flakes" run github:nix-community/disko/latest -- \
  --mode destroy,format,mount /tmp/dotfiles-nix/hosts/t14/disko.nix

nixos-generate-config --root /mnt --no-filesystems
cp /mnt/etc/nixos/hardware-configuration.nix /tmp/dotfiles-nix/hosts/t14/
git -C /tmp/dotfiles-nix add hosts/t14/hardware-configuration.nix

nixos-install --flake /tmp/dotfiles-nix#t14          # asks for root's password at the end
nixos-enter --root /mnt -c 'passwd maro'
cp -r /tmp/dotfiles-nix /mnt/home/maro/dotfiles-nix
nixos-enter --root /mnt -c 'chown -R maro:users /home/maro/dotfiles-nix'
reboot
```

## 2. First boot

Log in as `maro` at tuigreet; sway starts. Connect Wi-Fi with `nmtui` (bar
click), then commit the hardware configuration the install generated:

```sh
cd ~/dotfiles-nix
git commit -m "t14: hardware configuration" hosts/t14/hardware-configuration.nix
```

Every change after that, system or user:

```sh
sudo nixos-rebuild switch --flake ~/dotfiles-nix#t14
```

Flakes see tracked files only: `git add` a new file before rebuilding.

## 3. Manual steps

Secrets and logins, which stay out of the Nix store:

- 1Password: sign in. SSH keys → `~/.ssh/github`, `~/.ssh/id_rsa` (0600).
- WireGuard: import each tunnel from 1Password into NetworkManager, then
  delete the file; nmtui's *Activate a connection* turns it on and off.

  ```sh
  nmcli connection import type wireguard file <name>.conf
  nmcli connection modify <name> connection.autoconnect no
  rm <name>.conf
  ```

- `gh auth login` — git takes its GitHub token from gh.
- `claude` and `codex login`. Codex asks to trust tt's hooks, and each repo;
  trust both.
- `fprintd-enroll` — fingerprint at the lock screen: Enter on an empty prompt,
  then touch the reader.
- Wallpaper → `~/.local/share/backgrounds/wallhaven-mlyx18_2560x1440.png`.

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
devShell; direnv loads it on `cd`, and Neovim started there finds them:

```sh
echo "use flake" > .envrc && direnv allow
```

This repo works the same way: its lint and test tools are in `flake.nix`'s
devShell. Once: `lefthook install`. Then `bats pkgs/*/test home/lf/test` and
`nix fmt`.

## 5. Sleep and hibernate

logind decides when (lid, idle); swayidle locks and reports idle; the power
menu runs `loginctl suspend-then-hibernate`. Verify in this order:

```sh
cat /sys/power/mem_sleep                    # s2idle [deep]
grep -o 'resume=[^ ]*' /proc/cmdline
sudo sh -c 'echo disk > /sys/power/state'   # raw hibernate → power on → session back?
loginctl suspend-then-hibernate             # the real thing
cat /sys/bus/usb/devices/3-10/power/wakeup  # enabled: Bluetooth keyboard and mouse wake it
```

## 6. Speakers: Dolby tuning

`hosts/t14/pipewire/30-speaker-dolby.{conf,irs}` restore Lenovo's Windows speaker tuning
as a filter chain on the Speaker sink. Keep **Speaker** as the output, not
"Dolby-Balanced (speaker filter)".

To regenerate (new machine type or driver update), with
[speaker-tuning-to-easyeffects](https://github.com/antoinecellerier/speaker-tuning-to-easyeffects):

```sh
nix shell nixpkgs#innoextract nixpkgs#lilv nixpkgs#uv nixpkgs#python3   # exit at the end
git clone --depth 1 https://github.com/antoinecellerier/speaker-tuning-to-easyeffects /tmp/st
cd /tmp/st && uv venv && uv pip install numpy scipy
.venv/bin/python tools/fetch_driver/get_lenovo_dax_xml.py        # 20W1 → n35a612w.exe
.venv/bin/python dolby_to_pipewire.py --no-activate --output-dir out
cp out/Dolby_Balanced.irs ~/dotfiles-nix/hosts/t14/pipewire/30-speaker-dolby.irs
# hosts/t14 swaps this placeholder path for the .irs in the store.
sed "s#/tmp/st/out/Dolby_Balanced.irs#/home/maro/.config/pipewire/pipewire.conf.d/30-speaker-dolby.irs#" \
  out/Dolby_Balanced.conf > ~/dotfiles-nix/hosts/t14/pipewire/30-speaker-dolby.conf
sudo nixos-rebuild switch --flake ~/dotfiles-nix#t14
systemctl --user restart pipewire wireplumber
.venv/bin/python dolby_to_pipewire.py --doctor                   # 0 FAIL
cd && rm -rf /tmp/st && exit
```

## 7. Rollback

Every rebuild is a generation, system and Home Manager together; the boot menu
lists the last 10. Boot an older one, or `sudo nixos-rebuild switch --rollback`.

## 8. Audit on a rebuilt machine

```sh
cat /sys/power/mem_sleep                          # s2idle [deep]
systemctl --failed; systemctl --user --failed     # 0 loaded units listed
systemctl --user status sway-session.target swayidle mako cliphist polkit-gnome caffeine-agents --no-pager | grep -c 'active (running)'
pgrep -a swayidle                                 # must contain 'idlehint'
resolvectl status | grep -A1 'Global' | grep 1.1.1.1
nmcli general                                     # connected
upower -d | grep -E 'percentage|critical-action'  # … Hibernate
lpstat -p; lpoptions -p Brother_DCP-1610W_series | grep -o 'brlaser[^ ]*'
nmcli -f NAME,TYPE connection | grep wireguard
systemctl is-active firewall
wpctl status | grep -A3 Filters                  # Dolby_Balanced_smart_filter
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

## 9. Maintenance

```sh
cd ~/dotfiles-nix && nix flake update                 # newer nixpkgs, Home Manager, disko, nixos-hardware
sudo nixos-rebuild switch --flake ~/dotfiles-nix#t14
git commit -am "flake: update"
fwupdmgr refresh && fwupdmgr get-updates          # firmware; fwupdmgr update to apply
```

Generations older than 30 days are garbage-collected weekly.
