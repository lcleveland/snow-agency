{
  description = "Paperclip package and services.paperclip NixOS module";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable"; # needs node >= 24.11
    hermes-agent = {
      url = "github:NousResearch/hermes-agent/v1.1.1"; # release tags only
      inputs.nixpkgs.follows = "nixpkgs";
    };
  };

  outputs = { self, nixpkgs, hermes-agent, ... }:
    let
      inherit (nixpkgs) lib;
      pkgs = import nixpkgs {
        system = "x86_64-linux";
        config.allowUnfreePredicate = p: lib.getName p == "paperclip";
      };
    in
    {
      packages.x86_64-linux = rec {
        paperclip = pkgs.callPackage ./nix/package.nix { };
        default = paperclip;
      };
      overlays.default = final: _: { paperclip = final.callPackage ./nix/package.nix { }; };
      nixosModules = rec {
        paperclip = lib.modules.importApply ./nix/module.nix { inherit hermes-agent; };
        default = paperclip;
      };
    };
}
