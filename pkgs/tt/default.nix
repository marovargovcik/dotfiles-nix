# tt: agent sessions in tmux, a worktree and a window per task (bin/tt has the
# usage). The parts in lib/tt stay next to bin/, where tt looks for them; its
# tools come first on PATH, the rest of PATH stays for claude, codex and sudo.
{
  lib,
  stdenvNoCC,
  makeWrapper,
  bash,
  coreutils,
  findutils,
  gnugrep,
  gnused,
  gawk,
  procps,
  util-linux,
  tmux,
  git,
  gh,
  fzf,
  jq,
  curl,
  lsof,
  libnotify,
  mako,
  sway,
  foot,
}:
stdenvNoCC.mkDerivation {
  pname = "tt";
  version = "0";

  src = lib.fileset.toSource {
    root = ./.;
    fileset = lib.fileset.unions [
      ./bin
      ./lib
    ];
  };

  nativeBuildInputs = [ makeWrapper ];
  buildInputs = [ bash ];

  installPhase = ''
    runHook preInstall
    mkdir -p $out
    cp -r bin lib $out/
    runHook postInstall
  '';

  postFixup = ''
    wrapProgram $out/bin/tt --prefix PATH : ${
      lib.makeBinPath [
        coreutils
        findutils
        gnugrep
        gnused
        gawk
        procps
        util-linux
        tmux
        git
        gh
        fzf
        jq
        curl
        lsof
        libnotify
        mako
        sway
        foot
      ]
    }
  '';

  meta = {
    mainProgram = "tt";
    platforms = lib.platforms.linux;
  };
}
