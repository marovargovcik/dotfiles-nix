# git, its pager, GitHub, lazygit, ssh.
{ pkgs, ... }:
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

  # Podman logs in to ghcr.io with gh's token.
  xdg.configFile."containers/auth.json".text = builtins.toJSON {
    credHelpers."ghcr.io" = "gh";
  };
  home.packages = [
    (pkgs.writeShellApplication {
      name = "docker-credential-gh";
      runtimeInputs = [
        pkgs.gh
        pkgs.jq
      ];
      text = ''
        [ "''${1-}" = get ] || { echo "read-only: use gh auth login" >&2; exit 1; }
        read -r server || true
        # This exact message means "no login", so public images still pull.
        token=$(gh auth token --hostname github.com 2>/dev/null) ||
          { echo "credentials not found in native keychain"; exit 1; }
        jq -n --arg s "$server" --arg t "$token" \
          '{ServerURL: $s, Username: "gh", Secret: $t}'
      '';
    })
  ];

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
