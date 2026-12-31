{
  description = "NixOS on a ThinkPad T14 Gen 2";

  inputs = {
    # home/wallpaper.png is in Git LFS; without this the flake gets its pointer.
    self.lfs = true;
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-26.11";
    # Only claude-code comes from here; the release branch lags behind the CLI
    # version that new models need.
    nixpkgs-unstable.url = "github:NixOS/nixpkgs/nixos-unstable";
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
    { nixpkgs, ... }@inputs:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
    in
    {
      # A host per machine: hosts/<name> imports hosts/common and adds its
      # hardware. inputs reach the modules for nixos-hardware, disko and Home
      # Manager.
      nixosConfigurations.t14 = nixpkgs.lib.nixosSystem {
        inherit system;
        specialArgs = { inherit inputs; };
        modules = [ ./hosts/t14 ];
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
