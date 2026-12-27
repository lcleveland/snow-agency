# Prototype B: node_modules as a fixed-output derivation (npm ci with network, hash-pinned).
{ lib, stdenvNoCC, nodejs_24, cacert, makeWrapper }:
let
  version = "2026.1221.0";
  deps = stdenvNoCC.mkDerivation {
    pname = "paperclip-node-modules";
    inherit version;
    src = lib.fileset.toSource { root = ./.; fileset = lib.fileset.unions [ ./package.json ./package-lock.json ]; };
    nativeBuildInputs = [ nodejs_24 cacert ];
    buildPhase = ''
      export HOME=$TMPDIR npm_config_cache=$TMPDIR/cache
      npm install --ignore-scripts --no-audit --no-fund --no-save  # npm ci rejects the release: bundled @agentclientprotocol/sdk 1.4.0 vs declared ^1.9.0
      rm -rf node_modules/.package-lock.json
    '';
    installPhase = "mkdir $out && cp -r node_modules $out/"; # node resolves from realpath: dir must be named node_modules
    dontFixup = true;
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = "sha256-ZaJr6udoXxXkdvt9Bw49gUoI748GBfAVFnDIXKAK2u0=";
  };
in
stdenvNoCC.mkDerivation {
  pname = "paperclip";
  inherit version;
  dontUnpack = true;
  nativeBuildInputs = [ makeWrapper ];
  installPhase = ''
    mkdir -p $out/bin $out/lib/paperclip
    ln -s ${deps}/node_modules $out/lib/paperclip/node_modules
    makeWrapper ${nodejs_24}/bin/node $out/bin/paperclip-server \
      --add-flags ${deps}/node_modules/@paperclipai/server/dist/index.js
    makeWrapper ${nodejs_24}/bin/node $out/bin/paperclipai \
      --add-flags ${deps}/node_modules/paperclipai/dist/index.js
  '';
  passthru = { inherit deps; };
}
