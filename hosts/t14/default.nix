# System level for the T14: its disk, firmware, sleep, fingerprint reader and
# panel. Everything else: ../common. Its part of the sway session: ./home.nix.
{
  config,
  inputs,
  pkgs,
  ...
}:
{
  imports = [
    ../common
    inputs.disko.nixosModules.disko
    ./disko.nix
    ./deepseek-gateway.nix
    ./hardware-configuration.nix
    # TLP, Intel microcode and GPU, ThinkPad ACPI.
    inputs.nixos-hardware.nixosModules.lenovo-thinkpad-t14
    # Gen 2 Intel is Tiger Lake; nixos-hardware has no profile of its own for it.
    "${inputs.nixos-hardware}/common/cpu/intel/tiger-lake"
  ];

  system.stateVersion = "26.11";

  networking.hostName = "t14";

  home-manager.users.maro.imports = [ ./home.nix ];

  boot = {
    loader = {
      grub = {
        enable = true;
        efiSupport = true;
        device = "nodev";
        configurationLimit = 10;
      };
      efi.canTouchEfiVariables = true;
    };
    # S3; needs BIOS Config → Power → Sleep State → Linux.
    kernelParams = [ "mem_sleep_default=deep" ];
  };

  services.btrfs.autoScrub = {
    enable = true;
    interval = "monthly";
    fileSystems = [ "/" ];
  };

  services.udev.extraRules = ''
    # Bluetooth keyboard and mouse wake the laptop, lid closed too. Adapter only:
    # wakeup on the usb3 root hub wakes on any plug event.
    ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="8087", ATTR{idProduct}=="0026", ATTR{power/wakeup}="enabled"
  '';

  # logind decides when (lid, idle); swayidle locks and reports idle. The power
  # key only locks.
  services.logind.settings.Login = {
    HandleLidSwitch = "suspend-then-hibernate";
    HandleLidSwitchExternalPower = "suspend-then-hibernate";
    HandlePowerKey = "lock";
    HandleSuspendKey = "suspend-then-hibernate";
    IdleAction = "suspend-then-hibernate";
    IdleActionSec = "5min";
  };
  systemd.sleep.settings.Sleep = {
    SuspendState = "mem";
    HibernateDelaySec = "8h";
  };

  # Fingerprint at the lock screen only: Enter on an empty prompt, then touch
  # the reader. A right password unlocks at once; a wrong one fails at once.
  services.fprintd.enable = true;
  security.pam.services =
    let
      fprintd = config.security.pam.services.swaylock.rules.auth.fprintd.order;
    in
    {
      login.fprintAuth = false;
      greetd.fprintAuth = false; # its auth is login's, which unlocks the keyring
      sudo.fprintAuth = false;
      su.fprintAuth = false;
      polkit-1.fprintAuth = false;
      swaylock.rules.auth = {
        password = {
          order = fprintd - 20;
          control = "sufficient";
          modulePath = config.security.pam.pam_unixModulePath;
          settings.nodelay = true;
        };
        # Anything typed but wrong stops here; only an empty prompt reaches the reader.
        empty-password = {
          order = fprintd - 10;
          control = "requisite";
          modulePath = "${pkgs.pam}/lib/security/pam_exec.so";
          args = [
            "quiet"
            "expose_authtok"
            "${pkgs.writeShellScript "pam-authtok-empty" ''
              [ -z "$(${pkgs.coreutils}/bin/tr -d '\000')" ]
            ''}"
          ];
        };
      };
    };

  # Hibernates at 2%; the bar turns yellow at 15% and red at 5% (./home.nix).
  services.upower = {
    enable = true;
    percentageLow = 15;
    percentageCritical = 5;
    percentageAction = 2;
    criticalPowerAction = "Hibernate";
  };

  # RGB subpixel antialiasing and full hinting; grayscale and slight hinting
  # look soft on the 1080p panel.
  fonts.fontconfig = {
    subpixel.rgba = "rgb";
    hinting.style = "full";
  };
}
