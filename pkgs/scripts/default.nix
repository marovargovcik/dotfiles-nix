# The desktop's scripts: the bar's blocks and menus, caffeine, the clipboard
# menu. Each keeps its ../lib next to it and finds its tools on a PATH prefixed
# here; the rest of PATH stays.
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
  systemd,
  glib,
  bluez,
  udisks,
  jq,
  fzf,
  fuzzel,
  foot,
  tmux,
  file,
  wl-clipboard,
  cliphist,
  chafa,
}:
stdenvNoCC.mkDerivation {
  pname = "desktop-scripts";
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
    for f in $out/bin/*; do
      wrapProgram "$f" --prefix PATH : ${
        lib.makeBinPath [
          coreutils
          findutils
          gnugrep
          gnused
          gawk
          procps
          util-linux
          systemd
          glib
          bluez
          udisks
          jq
          fzf
          fuzzel
          foot
          tmux
          file
          wl-clipboard
          cliphist
          chafa
        ]
      }
    done
  '';

  meta.platforms = lib.platforms.linux;
}
