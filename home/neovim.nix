# Neovim: plugins and treesitter parsers from nixpkgs (pinned by flake.lock),
# language servers on its PATH; the config itself is ./nvim.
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
      nvim-lspconfig
      nvim-metals
      fzf-lua
      diffview-nvim
      nvim-web-devicons # diffview's file icons
    ];

    # On nvim's PATH only. Python's ruff comes from each project's .venv
    # (init.lua); metals and the JDK from the project's devShell, which nvim is
    # started inside (nvim-metals runs the metals on PATH).
    extraPackages = with pkgs; [
      typescript-language-server
      typescript
      oxlint
      oxfmt
      basedpyright
      fzf
      fd
      ripgrep
    ];

    initLua = builtins.readFile ./nvim/init.lua;
  };

  xdg.configFile."nvim/lua/statusline.lua".source = ./nvim/lua/statusline.lua;
}
