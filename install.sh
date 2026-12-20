#!/usr/bin/env bash
# Installs NixOS on the T14 from the minimal ISO, once it's online (README §1):
# wipes the NVMe and lays it out per hosts/t14/disko.nix, installs the t14
# system, sets root's and maro's passwords, and leaves the repo in
# ~maro/projects/dotfiles-nix with the generated hardware configuration staged.
#
#   curl -LO https://raw.githubusercontent.com/marovargovcik/dotfiles-nix/main/install.sh
#   sudo bash install.sh
#
# DOTFILES_REPO and DOTFILES_BRANCH install from elsewhere, such as a git
# bundle in a VM.
set -euo pipefail

repo_url=${DOTFILES_REPO:-https://github.com/marovargovcik/dotfiles-nix}
branch=${DOTFILES_BRANCH:-main}
repo=/tmp/dotfiles-nix
disk=/dev/nvme0n1 # the one hosts/t14/disko.nix names

[ "$(id -u)" = 0 ] || exec sudo bash "$0" "$@"
export NIX_CONFIG="experimental-features = nix-command flakes"
command -v git >/dev/null || exec nix-shell -p git --run "bash $(printf %q "$(realpath "$0")")"

[ -d /sys/firmware/efi ] || {
    echo "Not booted in UEFI mode: GRUB is set up for EFI. Boot the stick as UEFI (F12)." >&2
    exit 1
}
[ -b "$disk" ] || {
    echo "No $disk here; hosts/t14/disko.nix expects it." >&2
    exit 1
}

echo "Everything on this disk will be erased:"
lsblk -o NAME,SIZE,FSTYPE,LABEL,MOUNTPOINTS "$disk"
read -rp "Type 'wipe' to go on: " answer
[ "$answer" = wipe ] || exit 1

# Whatever is still mounted from the disk (the old system, read for its Wi-Fi)
# would stop disko.
for part in "$disk"p*; do
    umount --all-targets --recursive "$part" 2>/dev/null || true
    swapoff "$part" 2>/dev/null || true
done

rm -rf "$repo"
git clone -q -b "$branch" "$repo_url" "$repo"

nix run github:nix-community/disko/latest -- --mode destroy,format,mount --yes-wipe-all-disks \
    "$repo/hosts/t14/disko.nix"

nixos-generate-config --root /mnt --no-filesystems
cp /mnt/etc/nixos/hardware-configuration.nix "$repo/hosts/t14/"
git -C "$repo" add hosts/t14/hardware-configuration.nix

nixos-install --no-root-passwd --flake "$repo#t14"
# Each asked again until set; a typo would otherwise stop the script here.
for user in root maro; do
    echo "Password for $user:"
    until nixos-enter --root /mnt -c "passwd $user"; do :; done
done

mkdir -p /mnt/home/maro/projects
cp -r "$repo" /mnt/home/maro/projects/dotfiles-nix
# Cloned over HTTPS, as the installer has no key; pushed over SSH once the key
# is in place (README §3). Fetches stay on HTTPS: Nix fetches the flake's LFS
# files from this URL, and under sudo it runs as root, which has no SSH key.
[ "$repo_url" = https://github.com/marovargovcik/dotfiles-nix ] &&
    git -C /mnt/home/maro/projects/dotfiles-nix remote set-url --push origin git@github.com:marovargovcik/dotfiles-nix.git
nixos-enter --root /mnt -c 'chown -R maro:users /home/maro/projects'

# Wi-Fi profiles left in /run/wifi by whatever got the installer online: the
# new system joins the same network at first boot.
if compgen -G '/run/wifi/*.nmconnection' >/dev/null; then
    install -d -m 700 /mnt/etc/NetworkManager/system-connections
    install -m 600 /run/wifi/*.nmconnection /mnt/etc/NetworkManager/system-connections/
fi

echo "Installed. Remove the stick and reboot; then README §2."
