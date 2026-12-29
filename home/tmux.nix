# tmux, its theme and plugins; tt (../pkgs/tt) runs the agent sessions.
{ config, pkgs, ... }:
let
  tmux = config.programs.tmux.package;
in
{
  programs.tmux = {
    enable = true;
    # ctrl+b is Claude Code's "background task".
    prefix = "C-Space";
    terminal = "tmux-256color";
    escapeTime = 0;
    # Focus reports from the terminal: Neovim's autoread, and tt's pane-focus-in hook.
    focusEvents = true;
    historyLimit = 50000;
    mouse = false;
    keyMode = "vi";
    clock24 = true; # tmux's default
    # prefix+hjkl to move, HJKL to resize.
    customPaneNavigationAndResize = true;
    resizeAmount = 5;

    plugins = with pkgs.tmuxPlugins; [
      {
        plugin = catppuccin;
        extraConfig = builtins.readFile ./tmux/catppuccin.conf;
      }
      # prefix+e: pick a word, path, URL or line from the pane with fzf; enter
      # copies it, tab inserts it at the prompt. Its default key, Tab, is
      # tmux's own floating pane. Copies like copy mode: OSC 52, not wl-copy.
      {
        plugin = extrakto;
        extraConfig = ''
          set -g @extrakto_key e
          set -g @extrakto_clip_mode tmux_osc52
        '';
      }
    ];

    extraConfig = ''
      # Each pane in a scope of its own under tt.slice, so systemd-oomd kills
      # the one agent or build eating memory, not the server and every pane
      # with it. tt opens panes without a command, so they all get this.
      # The pane's Bash needs programmable completion and vi editing.
      set -g default-command "exec systemd-run --user --scope --quiet --collect --slice=tt.slice ${pkgs.bashInteractive}/bin/bash"
      # The server outlives a sway restart; new panes pick up its sockets.
      set -ga update-environment " WAYLAND_DISPLAY SWAYSOCK I3SOCK"

      ${builtins.readFile ./tmux/tmux.conf}
    '';
  };

  # The server as a user service rather than a child of whichever foot window
  # started it: that window's scope would hold every pane, and closing it or
  # oomd killing it would take all the agents along. `tmux new-session` and
  # `tmux attach` (tt, a terminal) connect to it. It starts after sway has
  # handed systemd the session's environment (desktop.nix), which the panes
  # inherit.
  systemd.user.services.tmux = {
    Unit = {
      Description = "tmux server";
      After = [ "graphical-session.target" ];
    };
    Service = {
      # -D: in the foreground, and it stays up with no sessions.
      ExecStart = "${tmux}/bin/tmux -D";
      ExecStop = "${tmux}/bin/tmux kill-server";
      # A server started in a folder that's later deleted starts every new pane
      # there; tt's sessions start from ~ too.
      WorkingDirectory = "%h";
      Restart = "on-failure";
      # The panes are scopes of their own (above); this is the server alone.
      ManagedOOMPreference = "avoid";
    };
    Install.WantedBy = [ "graphical-session.target" ];
  };

  systemd.user.slices.tt.Unit.Description = "tmux panes, one scope each";
}
