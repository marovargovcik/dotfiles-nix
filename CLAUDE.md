# Project Guidelines

## README.md

- Self-contained: never mention another project or the session that prompted a
  change.
- Add packages and commands plainly. Comment only where a non-obvious choice
  would otherwise be undone.
- Shortest version: one plain-English line saying what does what, then the
  commands. No "why not X" asides, no caveats about tool internals.
- Cover only what Nix can't carry: firmware, partitioning, the install, manual
  steps. Don't repeat what a module or a file it reads already declares
  (packages, services, config values); point at the module and put the "why"
  as a comment there.
- Configuration lives in NixOS modules (`hosts/`) and Home Manager modules
  (`home/`); the files they read sit next to them (Lua, tmux config, agent
  instructions). `pkgs/` holds the scripts, each with its tests.
- What every machine gets goes in `hosts/common/` and `home/`; what depends on
  one machine's hardware or desk (disk, sleep, screens, battery, touchpad) goes
  in `hosts/<name>/`, its session part in `hosts/<name>/home.nix`.

## Ways of working

- Each change is built on its own branch in a worktree. No pull requests.
- Done: committed on the branch, and `nix flake check` passes; when `pkgs/tt`
  changed, `bats pkgs/tt/test` too.
- Integrating: in the main checkout, rebase the branch onto main, run the
  checks again, fast-forward main (no merge commits), push main, then archive
  the worktree (the branch stays).
- Planning: no tracker; the work is split and planned in the session.
