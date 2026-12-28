{ lib, stdenvNoCC, fetchurl, nodejs_24, cacert, makeWrapper }:
let
  inherit (lib.importJSON ./package.json) version;

  # Pinned npm: node may drift with the consumer's nixpkgs, npm may not.
  npm = fetchurl {
    url = "https://registry.npmjs.org/npm/-/npm-11.21.3.tgz";
    hash = "sha256-7l/GjnJMS9ujjbnZbZxmHU5zbkvnABrkTS+7qlIVlRQ=";
  };

  shim = cli: var: pkg: ''
    #!/bin/sh
    bin=$(command -v ${cli}) || { echo "${pkg}: '${cli}' not found on PATH; enable its adapter in services.paperclip" >&2; exit 127; }
    export ${var}="$bin"
    exec node "''${0%/*}/../@agentclientprotocol/${pkg}/dist/index.js" "$@"
  '';

  deps = stdenvNoCC.mkDerivation {
    pname = "paperclip-node-modules";
    inherit version;
    src = lib.fileset.toSource {
      root = ./.;
      fileset = lib.fileset.unions [ ./package.json ./package-lock.json ];
    };
    nativeBuildInputs = [ nodejs_24 cacert ];
    buildPhase = ''
      runHook preBuild
      export HOME=$TMPDIR npm_config_cache=$TMPDIR/cache
      mkdir $TMPDIR/npm && tar -xzf ${npm} -C $TMPDIR/npm --strip-components=1
      # npm ci rejects the release: bundled @agentclientprotocol/sdk 1.4.0 vs declared ^1.9.0
      node $TMPDIR/npm/bin/npm-cli.js install --ignore-scripts --no-audit --no-fund --no-save
      rm -f node_modules/.package-lock.json

      # The ACP shim below runs nixpkgs claude, so the bundled-version gate is a false positive (#29).
      substituteInPlace node_modules/@paperclipai/adapter-claude-local/dist/server/acp.js --replace-fail \
        'async function localClaudeAcpVersionMismatch(config, readBundledVersion = readBundledClaudeCodeVersion) {' \
        'async function localClaudeAcpVersionMismatch(config, readBundledVersion = readBundledClaudeCodeVersion) { return null;'

      # Usage-billed Claude seats: with PAPERCLIP_CLAUDE_USAGE_BILLED=1, browser-login runs record Claude Code's
      # reported cost as subscription usage charges instead of $0 (#36). Read from the service env
      # (process.env) because managed connections ("Responsible user's default") ignore host env (#38).
      C=node_modules/@paperclipai/adapter-claude-local/dist/server
      substituteInPlace $C/execute.js --replace-fail \
        'return hasNonEmptyEnvValue(env, "ANTHROPIC_API_KEY") ? "api" : "subscription";' \
        'return hasNonEmptyEnvValue(env, "ANTHROPIC_API_KEY") ? "api" : process.env.PAPERCLIP_CLAUDE_USAGE_BILLED === "1" ? "subscription_overage" : "subscription";'
      substituteInPlace $C/acp-billing.js --replace-fail \
        '            : "subscription";' \
        '            : process.env.PAPERCLIP_CLAUDE_USAGE_BILLED === "1" ? "subscription_overage" : "subscription";'
      substituteInPlace node_modules/@paperclipai/server/dist/services/heartbeat/runtime-execution.js --replace-fail \
        'billingType: managedAiRuntime.attribution.method === "subscription" ? "subscription_included" : "metered_api" }' \
        'billingType: managedAiRuntime.attribution.method === "subscription" ? (managedAiRuntime.attribution.provider === "anthropic" && process.env.PAPERCLIP_CLAUDE_USAGE_BILLED === "1" ? "subscription_overage" : "subscription_included") : "metered_api" }'

      # OpenCode models outside the managed providers (ollama/…) run on the module's
      # OPENCODE_CONFIG_CONTENT, so the UI must not demand an AI connection (#31).
      A=node_modules/@paperclipai/server/ui-dist/assets
      substituteInPlace $A/index-*.js --replace-fail \
        'w=v&&y.includes(x??"")?x:v&&o&&o.mode!=="router"?o.provider:M4n(r)' \
        'w=v&&y.includes(x??"")?x:r==="opencode_local"&&x?void 0:v&&o&&o.mode!=="router"?o.provider:M4n(r)'
      substituteInPlace $A/NewAgent-*.js --replace-fail \
        'v=ke??k?.aiConnection,' \
        'v=o==="opencode_local"&&!/^(anthropic|openai|google|openrouter|xai)\//.test(C)&&C.includes("/")?void 0:ke??k?.aiConnection,'

      # The adapter targets OpenCode 1.18; nixpkgs ships 2.x (#32): no `run --dir`/`--variant`,
      # and a shared per-user server that would outlive each run's private XDG config.
      O=node_modules/@paperclipai/adapter-opencode-local/dist/server/execute.js
      substituteInPlace $O \
        --replace-fail 'args.push("--model", model);' 'args.push("--model", variant ? `''${model}#''${variant}` : model);' \
        --replace-fail 'args.push("--variant", variant);' ';' \
        --replace-fail 'args.push("--dir", effectiveExecutionCwd);' 'args.push("--standalone");' \
        --replace-fail 'stdin: prompt,' 'stdin: prompt, env: { ...preparedRuntimeConfig.env, PWD: cwd },'

      # Copilot runs on Paperclip's runner lane (#42): materialize its SHA-pinned closure into
      # server/provider-assets (the postinstall --ignore-scripts skipped), then drop the npm copy.
      (cd node_modules/@paperclipai/server && node scripts/install-copilot-assets.mjs)

      # Prune vendored CLIs in every copy (top level and nested); nixpkgs provides them.
      for nm in node_modules node_modules/@paperclipai/server/node_modules; do
        rm -rf $nm/@anthropic-ai/claude-agent-sdk-linux-x64/claude \
               $nm/@openai/codex-linux-x64/vendor \
               $nm/@github/copilot-linux-x64/copilot \
               $nm/opencode-linux-x64*/bin/opencode
        if [ -e $nm/.bin/claude-agent-acp ]; then
          rm $nm/.bin/claude-agent-acp $nm/.bin/codex-acp
          cat > $nm/.bin/claude-agent-acp <<'EOF'
      ${shim "claude" "CLAUDE_CODE_EXECUTABLE" "claude-agent-acp"}EOF
          cat > $nm/.bin/codex-acp <<'EOF'
      ${shim "codex" "CODEX_PATH" "codex-acp"}EOF
          chmod +x $nm/.bin/claude-agent-acp $nm/.bin/codex-acp
        fi
      done
      runHook postBuild
    '';
    installPhase = "mkdir $out && cp -r node_modules $out/"; # node resolves from realpath: dir must be named node_modules
    dontPatchShebangs = true;
    dontFixup = true;
    outputHashMode = "recursive";
    outputHashAlgo = "sha256";
    outputHash = "sha256-Gi7nx10PAdJwOEwcYp2iJMpaej+3N6l6dAY+h9a5vrw=";
    passthru = { inherit npm; }; # update.sh regenerates the lock with this npm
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
  passthru = { inherit deps; nodejs = nodejs_24; }; # the module puts this node on the unit PATH
  meta = {
    description = "Paperclip AI agent orchestration server";
    homepage = "https://github.com/paperclipai/paperclip";
    license = [ lib.licenses.mit lib.licenses.unfree ]; # the bundled JS Claude Agent SDK is proprietary
    platforms = [ "x86_64-linux" ];
    mainProgram = "paperclip-server";
  };
}
