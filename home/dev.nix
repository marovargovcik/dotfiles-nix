# Nothing for development is global: a project brings its runtimes, build tools
# and language servers in its flake's devShell, which direnv loads on cd
# (`use flake` in its .envrc; programs.direnv in shell.nix). Binaries a project
# downloads itself (wheels, npm prebuilds) run through nix-ld (../hosts/common).
{
  # `sbt --client` starts a server per project that otherwise never exits; one
  # per worktree fills RAM and swap. sbt itself comes from the devShell.
  home.file.".sbt/1.0/global.sbt".source = ./sbt/global.sbt;
}
