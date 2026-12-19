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

  # git reaches GitHub over SSH with ~/.ssh/github (programs.ssh below); gh
  # clones and checks out the same way. gh itself needs `gh auth login`.
  programs.gh = {
    enable = true;
    gitCredentialHelper.enable = false;
    settings = {
      git_protocol = "ssh";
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
    settings = {
      "*" = {
        AddKeysToAgent = "yes";
        IdentityFile = "~/.ssh/id_rsa";
      };
      "github.com" = {
        HostName = "github.com";
        User = "git";
        IdentityFile = "~/.ssh/github";
      };
    };
  };
}
