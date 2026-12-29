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
    script_torrent_done_enabled = true;
    script_torrent_done_filename = lib.getExe completionNotify;
    rpc_enabled = true;
    rpc_bind_address = "127.0.0.1";
    rpc_whitelist_enabled = true;
    rpc_whitelist = "127.0.0.1,::1";
    port_forwarding_enabled = false;
  };
  completionNotify = pkgs.writeShellApplication {
    name = "transmission-done-notify";
    runtimeInputs = with pkgs; [
      gnused
      libnotify
    ];
    text = ''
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
  home.packages = [ pkgs.transmission_4 ];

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
