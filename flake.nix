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
      # Built here, not in the module: hermes is built with its own nixpkgs input (ours via follows), not the host's pkgs.
      hermes =
        let
          hp = hermes-agent.inputs.nixpkgs.legacyPackages.x86_64-linux; # same set minimal was built with, even if a consumer redirects the follows
          minimal = hermes-agent.packages.x86_64-linux.minimal;
          # No-op patchelf.overrideAttrs: nix/pm-packages.nix's patch is already in patchelf >= 0.19.3.
          patchelf = hp.patchelf // { overrideAttrs = _: hp.patchelf; };
          pmPackages = lib.filterAttrs (_: lib.isDerivation) (hp.callPackage "${hermes-agent}/nix/pm-packages.nix" { inherit patchelf; });
        in
        # shortcut: overrides hermes internals, drop once upstream gates the patchelf patch on patchelf version.
        if lib.versionAtLeast hp.patchelf.version "0.19.3" then minimal.override { inherit pmPackages; } else minimal;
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
