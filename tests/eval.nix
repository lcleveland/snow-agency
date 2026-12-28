# Module eval tests: each case evaluates a throwaway nixosSystem and lists failed checks.
# Run: tests/eval.sh   (new files must be `git add`ed; getFlake only sees tracked files)
let
  flake = builtins.getFlake (toString ../.);
  inherit (flake.inputs.nixpkgs) lib;

  eval = cfg: (lib.nixosSystem {
    system = "x86_64-linux";
    modules = [
      flake.nixosModules.default
      {
        boot.loader.grub.enable = false;
        fileSystems."/" = { device = "none"; fsType = "tmpfs"; };
        system.stateVersion = "25.11";
        nixpkgs.config.allowUnfreePredicate = p: lib.getName p == "paperclip";
        services.paperclip.enable = true;
        services.paperclip.environmentFiles = [ "/run/secrets/paperclip.env" ];
      }
      cfg
    ];
  }).config;

  failedAssertions = c: map (a: a.message) (lib.filter (a: !a.assertion) c.assertions);
  hasMatch = re: msgs: lib.any (m: builtins.match re m != null) msgs;
  # check: [ { ok = bool; msg = str; } ]
  is = msg: ok: { inherit ok msg; };
  eq = msg: expected: actual: is "${msg}: expected ${builtins.toJSON expected}, got ${builtins.toJSON actual}" (expected == actual);
  asserts = re: c: is "assertion matching '${re}' should fail; failed: ${builtins.toJSON (failedAssertions c)}" (hasMatch re (failedAssertions c));
  clean = c: is "no failed assertions, got ${builtins.toJSON (failedAssertions c)}" (failedAssertions c == [ ]);
  warns = re: c: is "warning matching '${re}' expected; got ${builtins.toJSON c.warnings}" (hasMatch re c.warnings);

  cases = import ./cases.nix {
    inherit lib is eq asserts clean warns;
    hermesMinimal = flake.inputs.hermes-agent.packages.x86_64-linux.minimal; # spec default, independent of the module
    # nix/hermes.nix with the patchelf version faked to v
    hermesWithPatchelf = v:
      let hp = flake.inputs.hermes-agent.inputs.nixpkgs.legacyPackages.x86_64-linux;
      in import ../nix/hermes.nix { inherit lib; inherit (flake.inputs) hermes-agent; hp = hp // { patchelf = hp.patchelf // { version = v; }; }; };
  };

  run = name: case:
    let c = eval case.config;
    in map (r: "${name}: ${r.msg}") (lib.filter (r: !r.ok) (case.check c));
in
lib.concatLines (lib.flatten (lib.mapAttrsToList run cases))
