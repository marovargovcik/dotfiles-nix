# Torrent drop folder: drop a .torrent file into downloads/torrents and it
# downloads into downloads, then pauses when complete. transmission-remote
# controls the daemon on localhost:9091.
{
  config,
  lib,
  pkgs,
  ...
}:
let
  downloadDir = config.xdg.userDirs.download;
  watchDir = "${downloadDir}/torrents";
  # Separate from any other Transmission install, so its settings and resume
  # data don't mix; the daemon rewrites settings.json on exit, so the service
  # reinstalls the declared copy at startup while keeping torrent/resume data.
  stateDir = "${config.xdg.stateHome}/transmission-torrents";
  settingsFile = (pkgs.formats.json { }).generate "transmission-settings.json" {
    watch_dir = watchDir;
    watch_dir_enabled = true;
    download_dir = downloadDir;
    start_added_torrents = true;
    trash_original_torrent_files = false;
    # A zero upload limit turns off piece uploads for leeching; ratio zero
    # then pauses the torrent after completion (on the next 10s rechoke pulse).
    speed_limit_up = 0;
    speed_limit_up_enabled = true;
    ratio_limit = 0;
    ratio_limit_enabled = true;
    script_torrent_added_enabled = true;
    script_torrent_added_filename = lib.getExe torrentAdded;
    script_torrent_done_enabled = true;
    script_torrent_done_filename = lib.getExe completionNotify;
    rpc_enabled = true;
    rpc_bind_address = "127.0.0.1";
    rpc_whitelist_enabled = true;
    rpc_whitelist = "127.0.0.1,::1";
    port_forwarding_enabled = false;
  };
  # Repaints the bar's torrent block (signal 10); a missing bar is not an error.
  refreshBar = pkgs.writeShellApplication {
    name = "transmission-refresh-bar";
    runtimeInputs = with pkgs; [
      coreutils
      procps
    ];
    text = ''
      pkill -RTMIN+10 -u "$(id -u)" -f '^[^ ]*/i3status-rs( |$)' || true
    '';
  };
  # The bar's torrent block: how many torrents are downloading or verifying,
  # nothing when idle or RPC is unreachable. Status 2 is verifying; 4 is
  # downloading (left_until_done 0 with only metadata is still downloading).
  torrentStatus = pkgs.writeShellApplication {
    name = "transmission-status";
    runtimeInputs = with pkgs; [
      coreutils
      jq
      transmission_4
    ];
    text = ''
      output=$(timeout 2 transmission-remote 127.0.0.1:9091 --json --list 2>/dev/null) || exit 0
      count=$(jq -r '
        [.result.torrents[]?
         | select(.status == 2 or
                  (.status == 4 and (.left_until_done > 0 or .size_when_done == 0)))]
        | length' <<<"$output" 2>/dev/null) || exit 0
      if [ "''${count:-0}" -gt 0 ]; then
        printf '\U000F01DA %s\n' "$count"
      fi
    '';
  };
  # The added hook fires before the torrent starts or verifies; let the status
  # settle before repainting.
  torrentAdded = pkgs.writeShellApplication {
    name = "transmission-added-refresh";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      sleep 1
      ${lib.getExe refreshBar}
    '';
  };
  completionNotify = pkgs.writeShellApplication {
    name = "transmission-done-notify";
    runtimeInputs = with pkgs; [
      gnused
      libnotify
    ];
    text = ''
      ${lib.getExe refreshBar}
      name=$(printf '%s' "''${TR_TORRENT_NAME:-Torrent}" |
        sed -e 's/&/\&amp;/g' -e 's/</\&lt;/g' -e 's/>/\&gt;/g')
      notify-send --app-name=Transmission -- "Torrent downloaded" "$name"
    '';
  };
  setup = pkgs.writeShellApplication {
    name = "transmission-torrents-setup";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      install -d -m 700 ${lib.escapeShellArg stateDir} ${lib.escapeShellArg watchDir}
      install -m 600 ${lib.escapeShellArg (toString settingsFile)} ${lib.escapeShellArg "${stateDir}/settings.json"}
    '';
  };
in
{
  home.packages = [
    pkgs.transmission_4
    pkgs.tremc
  ];

  # Between the bar's network and laptop hardware blocks.
  programs.i3status-rust.bars.top.blocks = lib.mkOrder 950 [
    {
      block = "custom";
      command = lib.getExe torrentStatus;
      hide_when_empty = true;
      interval = 60;
      signal = 10;
      format = " $text ";
      click = [
        {
          button = "left";
          cmd = "${lib.getExe pkgs.foot} -e ${lib.getExe pkgs.tremc} -c 127.0.0.1:9091";
        }
      ];
    }
  ];

  systemd.user.services.transmission-torrents = {
    Unit = {
      Description = "Transmission daemon for the torrent drop folder";
      PartOf = [ "graphical-session.target" ];
      After = [ "graphical-session.target" ];
    };
    Service = {
      ExecStartPre = lib.getExe setup;
      ExecStart = "${pkgs.transmission_4}/bin/transmission-daemon --foreground --config-dir ${lib.escapeShellArg stateDir}";
      Restart = "on-failure";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };
}
