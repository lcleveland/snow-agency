# Stub: options and the service are filled in by later tickets.
{ lib, pkgs, ... }:
{
  options.services.paperclip = {
    enable = lib.mkEnableOption "Paperclip";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./package.nix { };
      defaultText = lib.literalExpression "pkgs.callPackage ./package.nix { }";
      description = "The Paperclip package (built with the consumer's nixpkgs).";
    };
  };
}
