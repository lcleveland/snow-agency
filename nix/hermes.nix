# Hermes `minimal` for hermes_local, built with the nixpkgs hermes itself uses (ours via follows), not the host's pkgs.
# hp: that package set; overridable so tests can fake the patchelf version.
{ lib, hermes-agent, hp ? hermes-agent.inputs.nixpkgs.legacyPackages.x86_64-linux }:
let
  minimal = hermes-agent.packages.x86_64-linux.minimal;
  # nix/pm-packages.nix patches patchelf with NixOS/patchelf@59acc3d, which only applies to 0.19.2
  # (>= 0.19.3 already has it, older versions reject it). Elsewhere, make patchelf.overrideAttrs a no-op.
  patchelf = hp.patchelf // { overrideAttrs = _: hp.patchelf; };
  pmPackages = lib.filterAttrs (_: lib.isDerivation) (hp.callPackage "${hermes-agent}/nix/pm-packages.nix" { inherit patchelf; });
in
# shortcut: overrides hermes internals, drop once upstream gates the patchelf patch on patchelf version.
if hp.patchelf.version != "0.19.2" then minimal.override { inherit pmPackages; } else minimal
