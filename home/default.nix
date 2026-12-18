# User level for maro: programs, their settings and the session's services.
{ config, pkgs, ... }:
{
  imports = [
    ./shell.nix
    ./git.nix
    ./desktop.nix
    ./tmux.nix
    ./neovim.nix
    ./agents.nix
    ./dev.nix
  ];

  home = {
    username = "maro";
    homeDirectory = "/home/maro";
    stateVersion = "26.11";

    packages = with pkgs; [
      (callPackage ../pkgs/scripts { })
      (callPackage ../pkgs/tt { })
      curl
      jq
      unzip
      unrar
      lsof
      fd
      ripgrep
      wiremix
      bluetui
      podman-compose
      podman-tui
    ];
  };

  xdg.userDirs =
    let
      home = config.home.homeDirectory;
    in
    {
      enable = true;
      createDirectories = true;
      desktop = "${home}/desktop";
      download = "${home}/downloads";
      documents = "${home}/documents";
      music = "${home}/music";
      pictures = "${home}/pictures";
      videos = "${home}/videos";
      templates = "${home}/templates";
      publicShare = "${home}/public";
    };

  # Font rendering is system-wide (fonts.fontconfig in ../hosts/t14).
  fonts.fontconfig.enable = false;

  # Apps and websites that ask get "dark".
  dconf.settings."org/gnome/desktop/interface".color-scheme = "prefer-dark";

  # The agent behind SSH_AUTH_SOCK; keys load on first use (AddKeysToAgent).
  services.ssh-agent.enable = true;
}
