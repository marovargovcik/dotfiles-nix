# bash and the tools in it: prompt, cd, fzf, ls/cat, lf.
{ pkgs, ... }:
{
  programs.bash = {
    enable = true;
    historySize = 100000;
    historyFileSize = 200000;
    historyControl = [ "ignoreboth" ];
    shellOptions = [ "histappend" ];
    sessionVariables.HISTTIMEFORMAT = "%F %T ";
    shellAliases = {
      ls = "eza";
      ll = "eza -lh";
      la = "eza -lha";
      lt = "eza --tree";
      cat = "bat";
      lg = "lazygit";
    };
    initExtra = ''
      # A tmux server started from a folder deleted later starts every new pane
      # there, whatever -c says.
      if [ ! -d "$PWD" ] || ! pwd -P >/dev/null 2>&1; then
          echo "bash: started in a folder that no longer exists, so in ~ instead. If this is a tmux pane, the tmux server's folder may be gone: tmux kill-server, then tt up." >&2
          cd ~ 2>/dev/null || true
      fi

      set -o vi

      # lf, then cd to where it was left.
      lf() {
          local tmp dir
          tmp=$(mktemp)
          command lf -last-dir-path="$tmp" "$@"
          if [ -f "$tmp" ]; then
              dir=$(command cat "$tmp")
              rm -f "$tmp"
              [ -d "$dir" ] && [ "$dir" != "$PWD" ] && { cd "$dir" || return; }
          fi
      }
    '';
  };

  programs.starship.enable = true;

  # Replaces cd itself.
  programs.zoxide = {
    enable = true;
    options = [
      "--cmd"
      "cd"
    ];
  };

  # Catppuccin mocha (github.com/catppuccin/fzf), like foot and tmux. In
  # FZF_DEFAULT_OPTS, so fzf run by scripts (tt's pickers) gets them too.
  programs.fzf = {
    enable = true;
    colors = {
      "bg+" = "#313244";
      bg = "#1E1E2E";
      spinner = "#F5E0DC";
      hl = "#F38BA8";
      fg = "#CDD6F4";
      header = "#F38BA8";
      info = "#CBA6F7";
      pointer = "#F5E0DC";
      marker = "#B4BEFE";
      "fg+" = "#CDD6F4";
      prompt = "#CBA6F7";
      "hl+" = "#F38BA8";
      selected-bg = "#45475A";
      border = "#6C7086";
      label = "#CDD6F4";
    };
  };

  programs.eza = {
    enable = true;
    enableBashIntegration = false; # the aliases above
  };
  programs.bat.enable = true;

  # A project's tools come from its flake's devShell, loaded on cd.
  programs.direnv = {
    enable = true;
    nix-direnv.enable = true;
  };

  programs.lf = {
    enable = true;
    settings = {
      icons = false;
      drawbox = false;
      ratios = "1:2";
      info = "size";
      timefmt = "2006-01-02 15:04";
      cleaner = "true";
    };
    previewer.source = pkgs.writeShellScript "lf-preview" ''
      PATH=${
        pkgs.lib.makeBinPath (
          with pkgs;
          [
            file
            chafa
            poppler-utils
            bat
          ]
        )
      }:$PATH
      ${builtins.readFile ./lf/preview}
    '';
    keybindings = {
      h = "updir";
      l = "open";
      g = "top";
      G = "bottom";
      H = "high";
      M = "middle";
      L = "low";
      J = "half-down";
      K = "half-up";
      gh = "cd ~";
      gc = "cd ~/.config";
      gd = "cd ~/projects/dotfiles-nix";
      "<delete>" = "delete";
      x = "cut";
      y = "copy";
      p = "paste";
      r = "rename";
      a = "push %mkdir<space>";
      e = ''$$EDITOR "$f"'';
      q = "quit";
    };
  };
}
