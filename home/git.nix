# git, its pager, GitHub, lazygit, ssh.
{
  programs.git = {
    enable = true;
    lfs.enable = true;
    settings = {
      user = {
        name = "Marek Vargovčík";
        email = "vargovcik.marek@gmail.com";
      };
      init.defaultBranch = "main";
      push.autoSetupRemote = true;
      diff.colorMoved = "default";
      merge.conflictstyle = "diff3";
    };
  };

  programs.delta = {
    enable = true;
    enableGitIntegration = true;
    options = {
      navigate = true;
      side-by-side = true;
    };
  };

  # git reaches GitHub over HTTPS with gh as its credential helper; one
  # `gh auth login` logs in both.
  programs.gh = {
    enable = true;
    gitCredentialHelper.enable = true;
    settings = {
      git_protocol = "https";
      prompt = "enabled";
      aliases.co = "pr checkout";
    };
  };

  programs.lazygit = {
    enable = true;
    settings.os.editPreset = "nvim";
  };

  programs.ssh = {
    enable = true;
    enableDefaultConfig = false;
    # For destinations other than GitHub: a key per destination, each named in
    # its own Host block; IdentitiesOnly keeps ssh from offering every key in
    # the agent to every server.
    settings = {
      "*" = {
        AddKeysToAgent = "yes";
        IdentitiesOnly = "yes";
      };
    };
  };
}
