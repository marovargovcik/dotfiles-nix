# Neovim: editor plugins and treesitter parsers from nixpkgs (pinned by
# flake.lock); the config itself is ./nvim. Language servers and their setup
# belong to each project: its devShell puts the servers on PATH and its
# committed .nvim.lua (exrc, init.lua) starts them.
{ pkgs, ... }:
{
  programs.neovim = {
    enable = true;
    defaultEditor = true;
    viAlias = true;
    vimAlias = true;

    plugins = with pkgs.vimPlugins; [
      (nvim-treesitter.withPlugins (p: [
        p.python
        p.javascript
        p.typescript
        p.html
        p.css
        p.scala
      ]))
      fzf-lua
      diffview-nvim
      nvim-web-devicons # diffview's file icons
    ];

    # On nvim's PATH only: fzf-lua's finders.
    extraPackages = with pkgs; [
      fzf
      fd
      ripgrep
    ];

    initLua = builtins.readFile ./nvim/init.lua;
  };

  xdg.configFile."nvim/lua/statusline.lua".source = ./nvim/lua/statusline.lua;
}
