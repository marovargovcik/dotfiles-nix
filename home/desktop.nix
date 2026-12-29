# The sway session: window manager, bar, terminal, launcher, notifications,
# lock and idle, clipboard history, polkit agent, file dialogs. A host's
# screens, lid, touchpad and battery: its home.nix (../hosts/t14/home.nix).
{
  config,
  lib,
  pkgs,
  ...
}:
let
  mod = "Mod4";
  swaylock = lib.getExe config.programs.swaylock.package;
  scripts = pkgs.callPackage ../pkgs/scripts { };
  font = "Hack Nerd Font";
in
{
  wayland.windowManager.sway = {
    enable = true;
    package = null; # the system's (programs.sway)
    checkConfig = false; # needs the package
    # Hands the session's environment to systemd and starts sway-session.target,
    # which starts the services below. All of it: greetd sourced ~/.profile
    # for sway, and the tmux server (tmux.nix) passes it on to every pane.
    systemd = {
      enable = true;
      variables = [ "--all" ];
    };

    config = {
      modifier = mod;
      terminal = "foot";
      # Launcher lists only the .desktop files in ~/.config/fuzzel/applications.
      menu = "env XDG_DATA_HOME=$HOME/.config/fuzzel XDG_DATA_DIRS=$HOME/.config/fuzzel fuzzel";

      output = {
        "*".bg = "${./wallpaper.png} fill";
      };

      input = {
        "type:keyboard" = {
          xkb_layout = "us,sk";
          xkb_variant = ",qwerty";
        };
      };

      # sway's own defaults where Home Manager's differ.
      fonts = {
        names = [ "monospace" ];
        size = 10.0;
      };
      focus = {
        wrapping = "yes";
        newWindow = "urgent";
      };

      floating.modifier = mod;
      window.commands = [
        # Clipboard history: fzf with a preview pane, in foot for its sixels.
        {
          criteria.app_id = "^clip-menu$";
          command = "floating enable";
        }
        # File dialogs: lf in foot, started by the desktop portal.
        {
          criteria.app_id = "^filechooser$";
          command = "floating enable, resize set 1100 700";
        }
        # Picker opened over a fullscreen app (lf-fullscreen-wrapper.sh).
        {
          criteria.app_id = "^filechooser-fullscreen$";
          command = "fullscreen enable, focus";
        }
      ];

      keybindings =
        let
          dirs = {
            h = "left";
            j = "down";
            k = "up";
            l = "right";
            Left = "left";
            Down = "down";
            Up = "up";
            Right = "right";
          };
          workspaces = map toString (lib.range 1 5);
        in
        lib.mergeAttrsList [
          (lib.mapAttrs' (key: dir: lib.nameValuePair "${mod}+${key}" "focus ${dir}") dirs)
          (lib.mapAttrs' (key: dir: lib.nameValuePair "${mod}+Shift+${key}" "move ${dir}") dirs)
          (lib.listToAttrs (map (ws: lib.nameValuePair "${mod}+${ws}" "workspace number ${ws}") workspaces))
          (lib.listToAttrs (
            map (
              ws: lib.nameValuePair "${mod}+Shift+${ws}" "move container to workspace number ${ws}"
            ) workspaces
          ))
          {
            "${mod}+Return" = "exec foot";
            "${mod}+d" = "exec ${config.wayland.windowManager.sway.config.menu}";
            "${mod}+Shift+q" = "kill";
            "${mod}+Shift+r" = "reload";
            "${mod}+Shift+e" =
              "exec swaynag -t warning -m 'You pressed the exit shortcut. Do you really want to exit sway? This will end your Wayland session.' -B 'Yes, exit sway' 'swaymsg exit'";
            "--release Mod1+Shift_L" = "exec swaymsg input type:keyboard xkb_switch_layout next";

            "${mod}+b" = "exec firefox";
            "${mod}+v" = "splitv";
            "${mod}+s" = "layout stacking";
            "${mod}+w" = "layout tabbed";
            "${mod}+e" = "layout toggle split";
            "${mod}+f" = "fullscreen";
            "${mod}+Shift+space" = "floating toggle";
            "${mod}+space" = "focus mode_toggle";
            "${mod}+a" = "focus parent";
            "${mod}+Shift+minus" = "move scratchpad";
            "${mod}+minus" = "scratchpad show";
            "${mod}+r" = "mode resize";

            "--locked XF86AudioMute" = "exec wpctl set-mute @DEFAULT_AUDIO_SINK@ toggle";
            "--locked XF86AudioLowerVolume" = "exec wpctl set-volume @DEFAULT_AUDIO_SINK@ 5%-";
            "--locked XF86AudioRaiseVolume" = "exec wpctl set-volume -l 1.0 @DEFAULT_AUDIO_SINK@ 5%+";
            "--locked XF86AudioMicMute" = "exec wpctl set-mute @DEFAULT_AUDIO_SOURCE@ toggle";
            "--locked XF86MonBrightnessDown" = "exec brightnessctl set 5%-";
            "--locked XF86MonBrightnessUp" = "exec brightnessctl set 5%+";
            # Drag a region, or click a window or a screen; escape cancels. Saved to
            # the pictures folder and copied.
            Print = "exec ${lib.getExe pkgs.sway-contrib.grimshot} --notify savecopy anything";
            # foot opens at its size, so sway centers it as it is.
            "${mod}+c" = "exec foot -a clip-menu -w 1300x700 clip-menu";
          }
        ];

      modes.resize = {
        h = "resize shrink width 10px";
        j = "resize grow height 10px";
        k = "resize shrink height 10px";
        l = "resize grow width 10px";
        Left = "resize shrink width 10px";
        Down = "resize grow height 10px";
        Up = "resize shrink height 10px";
        Right = "resize grow width 10px";
        Return = "mode default";
        Escape = "mode default";
      };

      startup = [
        # Moves each new window's process into an app-*.scope of its own; left
        # in sway's session scope, systemd-oomd could only kill the whole
        # desktop.
        { command = lib.getExe pkgs.sway-assign-cgroups; }
      ];

      bars = [
        {
          position = "top";
          fonts = {
            names = [ font ];
            size = 11.0;
          };
          statusCommand = "${lib.getExe config.programs.i3status-rust.package} ~/.config/i3status-rust/config-top.toml";
          colors = {
            statusline = "#ffffff";
            background = "#323232";
            inactiveWorkspace = {
              border = "#32323200";
              background = "#32323200";
              text = "#5c5c5c";
            };
          };
        }
      ];
    };
  };

  home.packages = with pkgs; [
    brightnessctl
    wl-clipboard
    libnotify
    vlc
  ];

  # Polling policy: nothing forks on a timer faster than once a minute. Blocks
  # that can react to events do (udev signal, D-Bus, netlink, inotify); the
  # intervals that remain are safety nets. Signals in use: 8 USB (udev rule in
  # ../hosts/common), 9 caffeine, 10 torrents (torrents.nix). The order is the
  # bar's left to right; a host adds its hardware's blocks (battery,
  # backlight) between the two groups.
  programs.i3status-rust = {
    enable = true;
    bars.top = {
      theme = "gruvbox-dark";
      icons = "material-nf";
      blocks = lib.mkMerge [
        (lib.mkOrder 900 [
          {
            block = "custom";
            command = "usb-status";
            json = true;
            hide_when_empty = true;
            interval = 300;
            signal = 8;
            format = " $text ";
            click = [
              {
                button = "left";
                cmd = "usb-menu";
              }
            ];
          }
          {
            block = "custom";
            command = "bt-status";
            persistent = true;
            format = " $text ";
            click = [
              {
                button = "left";
                cmd = "foot bluetui";
              }
            ];
          }
          {
            block = "net";
            format = " $icon {$ssid|$device} ";
            inactive_format = " $icon -- ";
            interval = 5;
            click = [
              {
                button = "left";
                cmd = "foot nmtui";
              }
            ];
          }
        ])
        (lib.mkOrder 1100 [
          # No keyboard-backlight block: reading that LED is an ACPI call and
          # nothing signals its changes, so showing it means polling.
          {
            block = "keyboard_layout";
            driver = "sway";
            format = "$layout";
            mappings = {
              "English (US)" = "US";
              "Slovak (QWERTY)" = "SK";
            };
          }
          {
            block = "sound";
            driver = "pulseaudio";
            format = "$icon {$volume.eng(w:2)|—}";
            max_vol = 100;
            click = [
              {
                button = "left";
                cmd = "foot wiremix";
              }
            ];
          }
          {
            block = "custom";
            command = "echo '󰌾'";
            interval = "once";
            format = " $text ";
            click = [
              {
                button = "left";
                cmd = "1password --toggle";
              }
            ];
          }
          # The interval only ticks the minutes left; caffeine-menu signals on change.
          {
            block = "custom";
            command = "caffeine-status";
            json = true;
            interval = 60;
            signal = 9;
            format = " $text ";
            click = [
              {
                button = "left";
                cmd = "caffeine-menu";
              }
            ];
          }
          {
            block = "time";
            format = " $timestamp.datetime(f:'%d %b %Y %H:%M') ";
            interval = 60;
          }
          {
            block = "custom";
            command = "echo '󰐥'";
            interval = "once";
            format = " $text ";
            click = [
              {
                button = "left";
                cmd = "power-menu";
              }
            ];
          }
        ])
      ];
    };
  };

  programs.foot = {
    enable = true;
    settings = {
      main.font = "${font}:size=11";
      # Catppuccin mocha (github.com/catppuccin/foot), the same flavour as the
      # tmux theme and fzf.
      colors-dark = {
        cursor = "11111b f5e0dc";
        foreground = "cdd6f4";
        background = "1e1e2e";
        regular0 = "45475a";
        regular1 = "f38ba8";
        regular2 = "a6e3a1";
        regular3 = "f9e2af";
        regular4 = "89b4fa";
        regular5 = "f5c2e7";
        regular6 = "94e2d5";
        regular7 = "bac2de";
        bright0 = "585b70";
        bright1 = "f38ba8";
        bright2 = "a6e3a1";
        bright3 = "f9e2af";
        bright4 = "89b4fa";
        bright5 = "f5c2e7";
        bright6 = "94e2d5";
        bright7 = "a6adc8";
        "16" = "fab387";
        "17" = "f5e0dc";
        selection-foreground = "cdd6f4";
        selection-background = "414356";
        search-box-no-match = "11111b f38ba8";
        search-box-match = "cdd6f4 313244";
        jump-labels = "11111b fab387";
        urls = "89b4fa";
      };
    };
  };

  # Apps in the launcher (wayland.windowManager.sway.config.menu).
  # The system's own entries: osConfig's firefox package isn't the installed one.
  xdg.configFile."fuzzel/applications/firefox.desktop".source =
    config.lib.file.mkOutOfStoreSymlink "/run/current-system/sw/share/applications/firefox.desktop";
  xdg.configFile."fuzzel/applications/vlc.desktop".source =
    "${pkgs.vlc}/share/applications/vlc.desktop";

  # gnome-keyring can't create login.keyring in a missing directory, and a
  # fresh home has none: 1Password's 2FA then never saves.
  home.activation.keyrings = lib.hm.dag.entryAfter [ "writeBoundary" ] ''
    run mkdir -m 700 -p "$HOME/.local/share/keyrings"
  '';

  programs.fuzzel = {
    enable = true;
    settings.main = {
      icons-enabled = "no";
      # sway points XDG_DATA_* at ~/.config/fuzzel; launched apps get the defaults back.
      launch-prefix = "env -u XDG_DATA_HOME -u XDG_DATA_DIRS";
    };
  };

  services.mako = {
    enable = true;
    settings = {
      font = "${font} 11";
      # Wide enough that tt's "session: task — ⚠ waiting on you" stays on one line.
      width = 400;
    };
  };

  programs.swaylock = {
    enable = true;
    settings = {
      daemonize = true;
      color = "000000";
      # The indicator shows at once, so a locked screen after resume is
      # distinguishable from a powered-off one.
      indicator-idle-visible = true;
      show-keyboard-layout = true;
    };
  };

  # Lock at 300s and report the session idle to logind; logind owns suspend.
  # Without idlehint a wayland session never reports idle and IdleAction never
  # fires. The lock event is logind's: the power key and `loginctl lock-session`.
  services.swayidle = {
    enable = true;
    extraArgs = [
      "-w"
      "idlehint"
      "300"
    ];
    timeouts = [
      {
        timeout = 300;
        command = swaylock;
      }
    ];
    events = {
      lock = swaylock;
      before-sleep = swaylock;
      after-resume = ''swaymsg "output * power on"'';
    };
  };

  services.cliphist.enable = true;
  services.polkit-gnome.enable = true;

  # Holds off sleep while an agent or a busy program in a terminal is working;
  # caffeine-status shows it.
  systemd.user.services.caffeine-agents = {
    Unit = {
      Description = "Inhibit sleep while agents work";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = "${scripts}/bin/caffeine-agents";
      Restart = "on-failure";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # systemd-oomd kills silently; this says what went. Its log line names the
  # cgroup: an app-*.scope is a window, a run-*.scope under tt.slice a tmux pane.
  systemd.user.services.oomd-notify = {
    Unit = {
      Description = "Notify when systemd-oomd kills something";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
    };
    Service = {
      ExecStart = lib.getExe (
        pkgs.writeShellApplication {
          name = "oomd-notify";
          runtimeInputs = with pkgs; [
            systemd
            libnotify
          ];
          # Reading oomd's log needs the systemd-journal group (../hosts/common).
          text = ''
            journalctl --follow --lines=0 --output=cat --unit=systemd-oomd |
                while read -r line; do
                    case $line in
                    Killed\ *)
                        cgroup=''${line#Killed }
                        cgroup=''${cgroup%% *}
                        notify-send --urgency=critical "Out of memory: killed" "''${cgroup##*/}"
                        ;;
                    esac
                done
          '';
        }
      );
      Restart = "on-failure";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  # File dialogs: lf in foot.
  xdg.configFile."xdg-desktop-portal-termfilechooser/config".text =
    let
      wrapper = pkgs.writeShellApplication {
        name = "lf-fullscreen-wrapper";
        runtimeInputs = with pkgs; [
          jq
          foot
        ];
        # swaymsg: the system's sway; lf-wrapper.sh: the portal puts it on PATH.
        text = builtins.readFile ./filechooser/lf-fullscreen-wrapper.sh;
        bashOptions = [ ];
      };
    in
    lib.generators.toINI { } {
      filechooser = {
        cmd = lib.getExe wrapper;
        default_dir = "$HOME";
        # The app id is what the sway config floats.
        env = "TERMCMD=foot --app-id filechooser";
        open_mode = "suggested";
        save_mode = "suggested";
      };
    };
}
