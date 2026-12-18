{
  description = "NixOS on a ThinkPad T14 Gen 2";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    home-manager = {
      url = "github:nix-community/home-manager/release-26.11";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    disko = {
      url = "github:nix-community/disko";
      inputs.nixpkgs.follows = "nixpkgs";
    };
    nixos-hardware.url = "github:NixOS/nixos-hardware";
  };

  outputs =
    {
      nixpkgs,
      home-manager,
      disko,
      nixos-hardware,
      ...
    }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      nixosConfigurations.t14 = nixpkgs.lib.nixosSystem {
        inherit system;
        modules = [
          disko.nixosModules.disko
          nixos-hardware.nixosModules.lenovo-thinkpad-t14
          # Gen 2 Intel is Tiger Lake; nixos-hardware has no profile of its own for it.
          "${nixos-hardware}/common/cpu/intel/tiger-lake"
          ./hosts/t14
          home-manager.nixosModules.home-manager
          {
            home-manager = {
              useGlobalPkgs = true;
              useUserPackages = true;
              backupFileExtension = "pre-hm";
              users.maro = ./home;
            };
          }
        ];
      };

      # The scripts on their own: nix build .#tt, nix run .#tt -- up.
      packages.${system} = {
        tt = pkgs.callPackage ./pkgs/tt { };
        desktop-scripts = pkgs.callPackage ./pkgs/scripts { };
      };

      # This repo's lint and test tools; lefthook.yml runs them. `nix develop`,
      # or direnv with the .envrc. A project brings its own the same way.
      devShells.${system}.default = pkgs.mkShellNoCC {
        packages = with pkgs; [
          lefthook
          shellcheck
          shfmt
          rumdl
          yamlfmt
          gitleaks
          typos
          taplo
          stylua
          selene
          editorconfig-checker
          actionlint
          zizmor
          jq
          nixfmt
          (bats.withLibraries (p: [
            p.bats-support
            p.bats-assert
          ]))
          # tt's tests drive a real tmux server and git repos.
          tmux
          git
        ];
      };

      formatter.${system} = pkgs.nixfmt-tree;
    };
}
