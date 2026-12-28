{
  description = "Paperclip package and services.paperclip NixOS module";

  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable"; # needs node >= 24.11
    # Minimum hermes-agent tag: v2026.7.1, the first release whose flake has packages.<system>.minimal.
    # HERMES_EPHEMERAL_SYSTEM_PROMPT is in every release tag (since v2026.3.12). Release order:
    # v2026.3.12 .. v2026.9.24, then v0.21.6 .. v1.1.1 (calendar tags are older despite sorting higher).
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
      hermes = import ./nix/hermes.nix { inherit lib hermes-agent; };
    in
    {
      packages.x86_64-linux = rec {
        paperclip = pkgs.callPackage ./nix/package.nix { };
        default = paperclip;
      };
      overlays.default = final: _: { paperclip = final.callPackage ./nix/package.nix { }; };
      nixosModules = rec {
        paperclip = lib.modules.importApply ./nix/module.nix { inherit hermes; };
        default = paperclip;
      };
    };
}
