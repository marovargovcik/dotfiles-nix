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
  (`home/`); the files they read sit next to them (Lua, tmux config, the speaker
  tuning, agent instructions). `pkgs/` holds the scripts, each with its tests.
