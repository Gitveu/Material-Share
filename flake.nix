{
  description = "Material Share — cross-platform Quick Share client with Material 3 Expressive UI";

  inputs.nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable";

  outputs =
    { self, nixpkgs }:
    let
      system = "x86_64-linux";
      pkgs = nixpkgs.legacyPackages.${system};
      inherit (nixpkgs) lib;
      material-share = pkgs.callPackage ./nix/package.nix { };
    in
    {
      packages.${system} = {
        inherit material-share;
        default = material-share;
      };

      apps.${system} = {
        material-share = {
          type = "app";
          program = lib.getExe material-share;
          meta = material-share.meta;
        };
        default = self.apps.${system}.material-share;
      };

      overlays = {
        material-share = final: _prev: {
          material-share = final.callPackage ./nix/package.nix { };
        };
        default = self.overlays.material-share;
      };

      nixosModules = {
        material-share = import ./nix/module.nix;
        default = self.nixosModules.material-share;
      };

      formatter.${system} = pkgs.nixfmt-tree;
    };
}
