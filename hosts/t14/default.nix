# System level for the T14. User level: ../../home.
{
  config,
  pkgs,
  ...
}:
{
  imports = [
    ./disko.nix
    ./hardware-configuration.nix
  ];

  system.stateVersion = "26.11";

  nixpkgs.config.allowUnfree = true; # 1Password, Claude Code, unrar

  nix = {
    settings = {
      experimental-features = [
        "nix-command"
        "flakes"
      ];
      auto-optimise-store = true;
      trusted-users = [ "@wheel" ];
    };
    gc = {
      automatic = true;
      dates = "weekly";
      options = "--delete-older-than 30d";
    };
  };

  # ---- Boot ----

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
    kernelPackages = pkgs.linuxPackages_latest;
    consoleLogLevel = 3;
    # S3; needs BIOS Config → Power → Sleep State → Linux.
    kernelParams = [ "mem_sleep_default=deep" ];
    tmp.useTmpfs = true;
    supportedFilesystems = [ "ntfs" ];
    # Rootless containers publish ports from 80 up, so a reverse proxy can take :80.
    kernel.sysctl."net.ipv4.ip_unprivileged_port_start" = 80;
  };

  services.btrfs.autoScrub = {
    enable = true;
    interval = "monthly";
    fileSystems = [ "/" ];
  };

  # ---- Hardware (the rest comes from nixos-hardware, see flake.nix) ----

  hardware = {
    enableRedistributableFirmware = true;
    bluetooth = {
      enable = true;
      # Headphone and mouse battery levels, for UPower and the bar.
      settings.General.Experimental = true;
    };
  };

  services.udev.extraRules = ''
    # Bluetooth keyboard and mouse wake the laptop, lid closed too. Adapter only:
    # wakeup on the usb3 root hub wakes on any plug event.
    ACTION=="add", SUBSYSTEM=="usb", ATTR{idVendor}=="8087", ATTR{idProduct}=="0026", ATTR{power/wakeup}="enabled"
    # Repaints the bar's USB block (signal 8) on plug/unplug.
    ACTION=="add|remove", SUBSYSTEM=="block", ENV{ID_BUS}=="usb", RUN+="${pkgs.procps}/bin/pkill -RTMIN+8 -x i3status-rs"
  '';

  # ---- Locale, users ----

  networking.hostName = "t14";
  time.timeZone = "Europe/Bratislava";
  i18n.defaultLocale = "en_US.UTF-8";
  console.keyMap = "us";

  users.users.maro = {
    isNormalUser = true;
    extraGroups = [
      "wheel"
      "video"
      "input"
      "networkmanager" # change connections without a polkit prompt
      "lpadmin" # manage CUPS queues without sudo
      "systemd-journal" # read the whole journal without sudo
    ];
    autoSubUidGidRange = true; # rootless Podman
  };

  # ---- Session ----

  # Login on tty1: tuigreet, which starts sway. greetd sources ~/.profile
  # first, so the session gets Home Manager's variables.
  services.greetd = {
    enable = true;
    settings.default_session = {
      user = "greeter";
      command = "${pkgs.tuigreet}/bin/tuigreet --time --remember --asterisks --cmd sway";
    };
  };

  # sway itself, its PAM service for swaylock, polkit and the portals; its
  # config is Home Manager's (wayland.windowManager.sway).
  programs.sway = {
    enable = true;
    wrapperFeatures.gtk = true;
    extraPackages = [ ];
  };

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

  # Secret service for 1Password's 2FA surviving a lock, unlocked at login.
  services.gnome.gnome-keyring.enable = true;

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

  xdg.portal = {
    enable = true;
    wlr.enable = true;
    extraPortals = with pkgs; [
      xdg-desktop-portal-gtk
      # File dialogs open lf; its config is Home Manager's.
      xdg-desktop-portal-termfilechooser
    ];
    # programs.sway sets the rest (gtk, wlr for screen capture).
    config.sway."org.freedesktop.impl.portal.FileChooser" = "termfilechooser";
  };

  programs.dconf.enable = true;

  # ---- Audio ----

  security.rtkit.enable = true;
  services.pipewire = {
    enable = true;
    alsa.enable = true;
    pulse.enable = true;
    wireplumber.enable = true;
    # Larger buffers against crackle on Bluetooth headphones.
    extraConfig.pipewire."20-quantum"."context.properties" = {
      "default.clock.quantum" = 2048;
      "default.clock.min-quantum" = 1024;
    };
    # Lenovo's Windows speaker tuning as a filter chain on the Speaker sink
    # (README §6).
    configPackages = [
      (pkgs.writeTextDir "share/pipewire/pipewire.conf.d/30-speaker-dolby.conf" (
        builtins.replaceStrings
          [ "/home/maro/.config/pipewire/pipewire.conf.d/30-speaker-dolby.irs" ]
          [ "${./pipewire/30-speaker-dolby.irs}" ]
          (builtins.readFile ./pipewire/30-speaker-dolby.conf)
      ))
    ];
    extraLv2Packages = [ pkgs.lsp-plugins ];
  };

  # ---- Network: NetworkManager (nmtui), resolved ----

  networking = {
    networkmanager.enable = true;
    # The router's DNS stays as fallback.
    nameservers = [
      "1.1.1.1"
      "1.0.0.1"
    ];
    # Inbound default-deny; loopback, replies, ICMP and mDNS (avahi) allowed.
    firewall = {
      enable = true;
      rejectPackets = true;
      # A full WireGuard tunnel fails the strict reverse-path check.
      checkReversePath = "loose";
    };
  };
  services.resolved.enable = true;
  # A laptop is often offline; boot doesn't wait for the network.
  systemd.services.NetworkManager-wait-online.enable = false;

  # ---- Services ----

  services = {
    fwupd.enable = true;
    udisks2.enable = true;
    # TLP: nixos-hardware's laptop profile.

    avahi = {
      enable = true;
      nssmdns4 = true; # .local names (the printer)
      openFirewall = true;
    };

    printing = {
      enable = true;
      drivers = [ pkgs.brlaser ];
    };

    # Hibernates at 2%; the bar turns yellow at 15% and red at 5%.
    upower = {
      enable = true;
      percentageLow = 15;
      percentageCritical = 5;
      percentageAction = 2;
      criticalPowerAction = "Hibernate";
    };
  };

  # systemd-oomd kills the cgroup under the most memory pressure before the
  # machine freezes on swap. In the user's slice each window and each tmux pane
  # is a cgroup of its own (sway-assign-cgroups in ../../home/desktop.nix, the
  # tmux service in ../../home/tmux.nix), so it kills one app or one agent, not
  # the session. oomd-notify (desktop.nix) says what it killed.
  systemd.oomd = {
    enableRootSlice = true;
    enableUserSlices = true;
    # Tighter than NixOS's 30s, so it acts before swap thrashing sets in.
    # Starting points: tune on real sbt and Metals workloads (README §8).
    settings.OOM.DefaultMemoryPressureDurationSec = "20s";
  };
  # Tighter than NixOS's 80%, as above.
  systemd.slices."user-".sliceConfig.ManagedOOMMemoryPressureLimit = "60%";

  # cups-browsed's own queue for it prints nothing; brlaser does.
  hardware.printers.ensurePrinters = [
    {
      name = "Brother_DCP-1610W_series";
      deviceUri = "dnssd://Brother%20DCP-1610W%20series._pdl-datastream._tcp.local/?uuid=e3248000-80ce-11db-8000-202b20b93381";
      model = "drv:///brlaser.drv/br1610.ppd";
    }
  ];

  virtualisation = {
    podman = {
      enable = true;
      # Containers in a compose network reach each other by name.
      defaultNetwork.settings.dns_enabled = true;
    };
    containers.registries.settings.unqualified-search-registries = [ "docker.io" ];
  };
  # Podman's API socket for podman-tui and docker clients, per user, on demand.
  systemd.user.sockets.podman.wantedBy = [ "sockets.target" ];

  programs._1password-gui = {
    enable = true;
    polkitPolicyOwners = [ "maro" ];
  };

  programs.firefox = {
    enable = true;
    # Ask the portal (lf) for file dialogs.
    preferences."widget.use-xdg-desktop-portal.file-picker" = 1;
  };

  fonts = {
    packages = with pkgs; [
      nerd-fonts.hack
      noto-fonts-color-emoji
    ];
    # RGB subpixel antialiasing and full hinting; grayscale and slight hinting
    # look soft on a 1080p panel.
    fontconfig = {
      subpixel.rgba = "rgb";
      hinting.style = "full";
    };
  };

  # Prebuilt binaries a project fetches for itself (a .venv's ruff, pip and uv
  # manylinux wheels, npm prebuilds) expect /lib64/ld-linux and the usual
  # libraries. Add a library here when one says it can't find it.
  programs.nix-ld = {
    enable = true;
    libraries = with pkgs; [
      stdenv.cc.cc.lib
      zlib
      openssl
    ];
  };

  # Root-owned tools; everything else is per user (../../home).
  environment.systemPackages = with pkgs; [
    git
    ntfs3g
    exfatprogs
  ];
}
