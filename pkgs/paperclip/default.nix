# DEAD END: npm ci/buildNpmPackage rejects the release (bundled @agentclientprotocol/sdk 1.4.0 vs declared ^1.9.0) -> ENOTCACHED. See fod.nix.
# Prototype: Paperclip from the npm release + a committed lockfile.
{ lib, buildNpmPackage, nodejs_24, makeWrapper }:
buildNpmPackage {
  pname = "paperclip";
  version = "2026.1221.0";
  src = ./.;
  nodejs = nodejs_24;
  npmDepsHash = "sha256-OcClRq2jd36DoraykSWrkBvnv+6aXtzjcd4Dt1e+vps=";
  npmFlags = [ "--ignore-scripts" ]; # opencode-ai's postinstall fails on NixOS (EBADPLATFORM)
  dontNpmBuild = true;
  nativeBuildInputs = [ makeWrapper ];
  installPhase = ''
    runHook preInstall
    mkdir -p $out/lib/paperclip $out/bin
    cp -r node_modules package.json $out/lib/paperclip/
    makeWrapper ${nodejs_24}/bin/node $out/bin/paperclip-server \
      --add-flags $out/lib/paperclip/node_modules/@paperclipai/server/dist/index.js
    makeWrapper ${nodejs_24}/bin/node $out/bin/paperclipai \
      --add-flags $out/lib/paperclip/node_modules/paperclipai/dist/index.js
    runHook postInstall
  '';
}
