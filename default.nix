{ pkgs ? import <nixpkgs> { } }: {
  paperclip = pkgs.callPackage ./pkgs/paperclip { };
  paperclip-fod = pkgs.callPackage ./pkgs/paperclip/fod.nix { };
}
