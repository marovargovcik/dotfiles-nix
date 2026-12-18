# The NVMe, partitioned, formatted and mounted by disko (install: README §1).
let
  btrfsOptions = [
    "compress=zstd:3"
    "noatime"
  ];
in
{
  disko.devices.disk.main = {
    type = "disk";
    device = "/dev/nvme0n1";
    content = {
      type = "gpt";
      partitions = {
        ESP = {
          # Each generation's kernel and initrd sit here.
          size = "1G";
          type = "EF00";
          content = {
            type = "filesystem";
            format = "vfat";
            mountpoint = "/boot";
            mountOptions = [ "umask=0077" ];
          };
        };
        swap = {
          # At least RAM, for hibernation.
          size = "20G";
          content = {
            type = "swap";
            resumeDevice = true;
          };
        };
        root = {
          size = "100%";
          content = {
            type = "btrfs";
            extraArgs = [ "-f" ];
            subvolumes = {
              "@" = {
                mountpoint = "/";
                mountOptions = btrfsOptions;
              };
              "@home" = {
                mountpoint = "/home";
                mountOptions = btrfsOptions;
              };
              "@nix" = {
                mountpoint = "/nix";
                mountOptions = btrfsOptions;
              };
              "@var_log" = {
                mountpoint = "/var/log";
                mountOptions = btrfsOptions;
              };
            };
          };
        };
      };
    };
  };
}
