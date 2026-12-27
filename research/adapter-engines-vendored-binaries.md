# Adapter engines and vendored binaries

Research for [#8](https://github.com/lcleveland/snow-agency/issues/8) (map: [#1](https://github.com/lcleveland/snow-agency/issues/1); context: [#4](https://github.com/lcleveland/snow-agency/issues/4)).

The question: for each official adapter, which engine runs by default, which binaries does it spawn, how is each path found, and can the module force each one onto a Nix store path? Where it can't, does the vendored binary run on stock NixOS?

## Sources and snapshot

Checked on 2026-12-27 against the built release in the Nix store, `paperclip-node-modules-2026.1221.0` (`paperclipai@2026.1221.0`, built by the FOD from #4). Below, `NM/` means that output's `node_modules/`. All facts come from the shipped `dist/*.js`. Loaders come from `readelf -l` / `readelf -d` and `file`. No vendored binary was executed.

Package versions in the tree:

| Package | Version | Where |
|---|---|---|
| `@agentclientprotocol/claude-agent-acp` | 0.73.0 | `NM/` and `NM/@paperclipai/server/node_modules/` |
| `@agentclientprotocol/codex-acp` | 1.13.1 (top level), 1.6.2 (server-nested) | |
| `@anthropic-ai/claude-agent-sdk` | 0.3.257 (Claude Code 2.1.257, top level), 0.3.328 (Claude Code 2.1.328, server-nested) | `package.json` `claudeCodeVersion` |
| `@openai/codex` + `-linux-x64` | 0.156.1 (top level), 0.177.4 (server-nested) | |
| `@github/copilot-linux-x64` | 1.0.88 | |
| `opencode-ai` / `opencode-linux-x64` | 1.18.34 | |
| `acpx` | 0.22.0 | under `adapter-utils` and `server` |

## Two ACP lanes

The ticket's "ACP engine" turned out to be two different code paths:

1. **Adapter ACP engine** (`NM/@paperclipai/adapter-utils/dist/acpx-engine/`). Used when `claude_local`, `codex_local`, `gemini_local` or `kimi_local` runs with `engine` unset or `"acp"`. It runs in the Paperclip server process through the `acpx` library.
2. **Runner ACPX lane** (adapter type `paperclip_runner`, `provider: "acpx"`). The server starts the Rust daemon `paperclip-runnerd`, which launches digest-pinned providers: claude, codex, grok, pi, cursor, copilot, kimi, antigravity (`NM/@paperclipai/server/dist/vendor/paperclip-runner/drivers/acpx/`). **Copilot exists only here.** No local adapter type for copilot exists (`server/dist/adapters/builtin-adapter-types.js`).

The old `acpx_local` adapter is retired and always fails (`server/dist/adapters/registry.js`, `acpxLocalAdapter`).

### Facts that decide the answer

- **Default engine is ACP** for claude, codex, gemini and kimi. `normalizeEngine()` returns `acp` when `config.engine` is unset (`adapter-<x>-local/dist/server/acp.js`). If ACP is unavailable, the run fails with `adapter_engine_unavailable`. It never falls back to CLI on its own ("Engine availability must never change the agent's execution or permission contract", `adapter-claude-local/dist/server/acp.js`).
- **The adapter ACP engine filters the host env through an allowlist.** `projectAcpxInheritedHostEnvironment()` passes only `PATH`, `HOME`, locale, TMP, XDG, proxy and CA variables, plus a few provider auth keys (`adapter-utils/dist/acpx-engine/execute.js`, `ACPX_INHERITED_HOST_ENV_KEYS` and `ACPX_INHERITED_PROVIDER_ENV_KEYS`). **`CLAUDE_CODE_EXECUTABLE` and `CODEX_PATH` are not on it.** If they are set in the systemd unit, they never reach `claude-agent-acp` or `codex-acp`. Only `PATH` and the per-agent `adapterConfig.env` get through.
- **CLI lanes inherit the whole server env.** `runChildProcess()` merges `sanitizeInheritedPaperclipEnv(process.env)` with the adapter env. `resolveCommandPath()` then looks up a bare command on `PATH`, or uses a command with a `/` as given (`adapter-utils/dist/server-utils.js`). If the command is missing, spawn fails with ENOENT.
- **Built-in ACP commands for claude and codex** are found by `findAncestorBin(packageRootDir, "claude-agent-acp" | "codex-acp")`. It walks up from the adapter package's real path to the first `node_modules/.bin/<name>`, which is `NM/.bin/` in our tree, and falls back to the bare name on `PATH` (`acpx-engine/execute.js`, `resolveBuiltInAgentCommand`). gemini is always `gemini --acp` and kimi is always `kimi acp`, both through `PATH`. The engine always passes an override to the `acpx` registry, so acpx's `npx -y @agentclientprotocol/...` fallback is never used.
- **`claude-agent-acp` → `claude`:** `claudeCliPath()` returns `process.env.CLAUDE_CODE_EXECUTABLE`, or `require.resolve("@anthropic-ai/claude-agent-sdk-linux-x64/claude")` (or the `-musl` variant when Node itself is musl). If neither exists, it throws "Claude native binary not found … set CLAUDE_CODE_EXECUTABLE" (`claude-agent-acp/dist/acp-agent.js`).
- **`codex-acp` → `codex`:** the session path uses `CODEX_PATH`. When that is unset, it runs `node @openai/codex/bin/codex.js app-server`, and `codex.js` execs `@openai/codex-linux-x64/vendor/x86_64-unknown-linux-musl/bin/codex` (`codex-acp/dist/index.js` `startCodexConnection`; `@openai/codex/bin/codex.js`).
- **The runner lane pins by digest, not by path.** `installation-integrity.js` hard-codes the claude (`0.3.328`, `sha256:a982d380…`) and codex (`0.177.4`, `sha256:3a06dba7…`) executables. It then sets `CLAUDE_CODE_EXECUTABLE` / `CODEX_PATH` itself, to a `/proc/<pid>/fd/N` handle of the verified file. Both digests match the files in our tree. Copilot is bound by `COPILOT_CLOSURE_SHA256` (`copilot-installation.js`). opencode refuses "ambient PATH or PAPERCLIP_OPENCODE_COMMAND fallback" (`cli/opencode-proxy-command.js`). cursor, pi, kimi and antigravity closures are downloaded into an OS-user cache and checked against pinned hashes (`cursor-distributions.json`, `pi-node-pins.js`, `provider-assets-root.js`). grok must sit at `/opt/paperclip/providers/grok/1.0.13/grok`, digest-checked. **The module cannot put a Nix binary in any of these slots.**
- **The runner daemon** comes from `dist/vendor/paperclip-runner/bin/linux-x64/paperclip-runnerd`. The override is host env `PAPERCLIP_RUNNER_BINARY`, which must be an absolute path. If the configured path is not accessible, the server **silently falls back** to the vendored daemon ("Preserve the existing fallback", `server/dist/services/native-runtime/native-codex-runner.js`).
- **Copilot is never materialized in our build.** The server's `postinstall` (`install-copilot-assets.mjs`) copies the digest-checked binary into `@paperclipai/server/provider-assets/copilot/`. The FOD runs `npm install --ignore-scripts`, so that directory doesn't exist. The copilot lane therefore fails with "Install the verified Copilot runtime beside the admitted sidecar."
- **`NM/.bin/opencode` is a stub.** It is a shell script that prints "opencode-ai's postinstall script was not run" and fails, again because of `--ignore-scripts`. `opencode_local` never uses it, because it resolves `opencode` on `PATH`.

### Vendored ELF loaders

| Binary (under `NM/`) | Loader | Stock NixOS, no nix-ld |
|---|---|---|
| `@anthropic-ai/claude-agent-sdk-linux-x64/claude` (both copies) | glibc `/lib64/ld-linux-x86-64.so.2` | **No** |
| `@github/copilot-linux-x64/copilot` | glibc (also needs `libstdc++`, `libgcc_s`) | **No** |
| `opencode-linux-x64{,-baseline}/bin/opencode` | glibc | **No** |
| `@paperclipai/server/dist/vendor/paperclip-runner/bin/{,linux-x64/}paperclip-runnerd` | glibc | **No** |
| `@openai/codex-linux-x64/vendor/…-musl/bin/codex`, `codex-code-mode-host` (both copies) | static-pie (musl) | **Yes** |
| `…/codex-resources/bwrap`, `…/codex-path/rg` | static-pie | Yes |
| `…/codex-resources/zsh/bin/zsh`, `…/voice/bin/codex-voice-host` | glibc | No (codex helpers only) |
| `@cursor/sdk-linux-x64/bin/{cursorsandbox,rg}` | static | Yes (used by `cursor_cloud` only) |

"No" means exec fails. On a stock NixOS host, `/lib64/ld-linux-x86-64.so.2` is NixOS's stub-ld, which prints an explanatory error and exits, so the failure is loud. **With nix-ld enabled, all of these would run, silently bypassing the Nix pin.**

## Per-adapter tables

"Override knob" lists only knobs that actually reach the spawn. **host env** = systemd `Environment=`. **agent config** = per-agent `adapterConfig`, stored in the DB and editable in the UI, so the module cannot set it declaratively.

### claude_local

| Lane | Default? | Binary spawned | Path resolution | Override knob | Vendored loader | Runs w/o nix-ld |
|---|---|---|---|---|---|---|
| ACP | **yes** | `node NM/.bin/claude-agent-acp` (0.73.0, JS) | `findAncestorBin` → `NM/.bin`, else `PATH` | agent config `agentCommand` / `acpAgentCommand` | n/a (JS; `#!/usr/bin/env node` → Nix node on `PATH`; needs Node ≥24.11) | yes |
| ACP | yes | → `claude` (Claude Code 2.1.257 from SDK 0.3.257) | `CLAUDE_CODE_EXECUTABLE`, else `require.resolve` of `@anthropic-ai/claude-agent-sdk-linux-x64/claude` | agent config `env.CLAUDE_CODE_EXECUTABLE`. **Host env is dropped by the allowlist.** | glibc | **no** |
| CLI (`engine: "cli"`) | no | `claude` | `config.command` (default `claude`) on `PATH`, or absolute | host `PATH`; agent config `command` | none vendored | yes with Nix `claude-code` |

Note: unless agent config `env.CLAUDE_CODE_EXECUTABLE` is set, the ACP lane rejects models that need a newer Claude Code than the bundled 2.1.257 (`localClaudeAcpVersionMismatch`).

### codex_local

| Lane | Default? | Binary spawned | Path resolution | Override knob | Vendored loader | Runs w/o nix-ld |
|---|---|---|---|---|---|---|
| ACP | **yes** | `node NM/.bin/codex-acp` (1.13.1, JS) | `findAncestorBin` → `NM/.bin`, else `PATH` | agent config `agentCommand` / `acpAgentCommand` | n/a | yes |
| ACP | yes | → `node @openai/codex/bin/codex.js app-server` → vendored `codex` 0.156.1 | `CODEX_PATH`, else bundled `codex.js` → `@openai/codex-linux-x64/vendor/x86_64-unknown-linux-musl/bin/codex` | agent config `env.CODEX_PATH`. **Host env is dropped.** | static-pie (musl) | **yes: silent bypass of the Nix pin** |
| CLI | no | `codex` | `config.command` (default `codex`), `PATH` | host `PATH`; agent config `command` | none | yes with Nix `codex` |

### cursor (cursor-local)

| Lane | Default? | Binary spawned | Path resolution | Override knob | Vendored loader | Runs w/o nix-ld |
|---|---|---|---|---|---|---|
| CLI only | yes | `agent` | `config.command` (default `agent`), `PATH` | host `PATH`; agent config `command` (nixpkgs ships `cursor-agent`, see #3) | none vendored | yes with Nix `cursor-cli` |

(`cursor_cloud` is a different adapter. It runs `@cursor/sdk` in-process against Cursor's cloud, and the SDK's vendored helpers are static.)

### gemini_local

| Lane | Default? | Binary spawned | Path resolution | Override knob | Vendored loader | Runs w/o nix-ld |
|---|---|---|---|---|---|---|
| ACP | **yes** | `gemini --acp` | bare name through `PATH` (the ACP `PATH` is on the allowlist) | host `PATH`; agent config `command` (becomes `<command> --acp`) or `agentCommand` | none vendored | yes with Nix `gemini-cli` |
| CLI | no | `gemini` | `config.command`, `PATH` | same | none | yes |

### grok_local

| Lane | Default? | Binary spawned | Path resolution | Override knob | Vendored loader | Runs w/o nix-ld |
|---|---|---|---|---|---|---|
| CLI only | yes | `grok` | `config.command` (default `grok`), `PATH` | host `PATH`; agent config `command` | none vendored | yes if a Nix `grok` exists |

(Grok over ACP exists only in the runner lane, as a digest-pinned `/opt/paperclip/providers/grok/1.0.13/grok`.)

### kimi_local

| Lane | Default? | Binary spawned | Path resolution | Override knob | Vendored loader | Runs w/o nix-ld |
|---|---|---|---|---|---|---|
| ACP | **yes** | `kimi acp` | `PATH` | host `PATH`; agent config `command` (becomes `<command> acp`) or `agentCommand` | none vendored | yes with a Nix `kimi` |
| CLI | no | `kimi` | `config.command`, `PATH` | same | none | yes |

### opencode_local

| Lane | Default? | Binary spawned | Path resolution | Override knob | Vendored loader | Runs w/o nix-ld |
|---|---|---|---|---|---|---|
| CLI only | yes | `opencode` | `config.command` (default `opencode`), `PATH`. Model discovery also reads host `PAPERCLIP_OPENCODE_COMMAND`. | host `PATH`, host `PAPERCLIP_OPENCODE_COMMAND` (discovery only); agent config `command` | not used. `NM/.bin/opencode` is a failing stub, and the real `opencode-linux-x64` binary (glibc) is only for the runner lane. | yes with Nix `opencode` |

### pi_local

| Lane | Default? | Binary spawned | Path resolution | Override knob | Vendored loader | Runs w/o nix-ld |
|---|---|---|---|---|---|---|
| CLI only | yes | `pi` | `config.command` (default `pi`), `PATH`. Model discovery also reads host `PAPERCLIP_PI_COMMAND`. | host `PATH`, host `PAPERCLIP_PI_COMMAND`; agent config `command` | none vendored | yes with a Nix `pi` |

### hermes_local

| Lane | Default? | Binary spawned | Path resolution | Override knob | Vendored loader | Runs w/o nix-ld |
|---|---|---|---|---|---|---|
| CLI only | yes | `hermes chat …` | `config.hermesCommand` ‖ `config.command` ‖ `hermes` on `PATH` (`hermes-paperclip-adapter/dist/server/execute.js`) | host `PATH`; agent config `hermesCommand` / `command` | none vendored | yes with the Hermes flake package |

### Runner ACPX lane (`paperclip_runner`, `provider: "acpx"`)

| Step | Binary spawned | Path resolution | Override knob | Vendored loader | Runs w/o nix-ld |
|---|---|---|---|---|---|
| daemon | `paperclip-runnerd` | host `PAPERCLIP_RUNNER_BINARY` (absolute), else vendored `dist/vendor/paperclip-runner/bin/linux-x64/` | host `PAPERCLIP_RUNNER_BINARY`. **It falls back silently** if the path is not accessible. | glibc | **no** |
| claude | `claude-agent-acp` → `claude` 2.1.328 | server-nested packages, digest `a982d380…` | none (the runner sets `CLAUDE_CODE_EXECUTABLE` to an fd itself) | glibc | **no** |
| codex | `codex-acp` 1.6.2 → `codex` 0.177.4 | server-nested, digest `3a06dba7…` | none (the runner sets `CODEX_PATH`) | static-pie | yes, but the vendored binary is used, not Nix |
| opencode | `opencode` 1.18.34 | runner-owned binding; it refuses `PATH` and `PAPERCLIP_OPENCODE_COMMAND` | none | glibc | **no** |
| cursor / pi / kimi / antigravity | downloaded closures (cursor CLI tarball, Node 24.21.0 for pi, …) | OS-user cache, hash-pinned; not in the store | none | not inspected (not in the store) | unknown; not Nix-pinnable either way |
| grok | `grok` 1.0.13 | fixed `/opt/paperclip/providers/grok/1.0.13/grok`, digest-checked | none | n/a (not shipped) | n/a |

### copilot

| Lane | Default? | Binary spawned | Path resolution | Override knob | Vendored loader | Runs w/o nix-ld |
|---|---|---|---|---|---|---|
| runner ACPX only (`acpxAgent: "copilot"`) | n/a | `copilot` 1.0.88 (`@github/copilot-linux-x64`, digest `0059754c…`, matches the file) | the server `postinstall` materializes it into `@paperclipai/server/provider-assets/copilot/linux-x64` plus a closure manifest. **This is absent in our build** (`--ignore-scripts`). | none (closure SHA pin) | glibc | **no**, and it fails earlier because the assets are missing |

## Recommendation

**Pin through `PATH`. Delete the vendored agent binaries in the FOD. Leave the runner lane unsupported.**

1. **Service `PATH` is the single pin.** For each enabled adapter, the module puts that adapter's Nix CLI (`lib.getExe`) on the service's `PATH`: `claude-code`, `codex`, `cursor-cli`, `gemini-cli`, `opencode`, `hermes`, and the kimi, pi and grok packages if they exist. `PATH` reaches every CLI lane and passes the ACP allowlist, so gemini and kimi ACP are pinned too. Don't rely on `CLAUDE_CODE_EXECUTABLE` or `CODEX_PATH` in the unit: the ACP engine drops them.
2. **The FOD build strips the bypass binaries and adds shims.** This needs no store references, so it stays a valid FOD. After `npm install --ignore-scripts`:
   - Delete every `@anthropic-ai/claude-agent-sdk-linux-x64/claude`, every `@openai/codex-linux-x64/vendor/`, `@github/copilot-linux-x64/copilot`, and `opencode-linux-x64*/bin/opencode`. This covers both the top-level and server-nested copies.
   - Replace `NM/.bin/claude-agent-acp` and `NM/.bin/codex-acp` with `#!/bin/sh` shims. Each shim sets `CLAUDE_CODE_EXECUTABLE` / `CODEX_PATH` from `command -v claude` / `command -v codex`, prints a clear error and exits 127 if the CLI is not on `PATH`, and then runs `node <pkg>/dist/index.js`. `findAncestorBin` picks the shim, and the variable is set inside the child, after the allowlist.
   - Result: the default ACP lanes use the Nix CLI. Any path that would have used a vendored binary now fails loudly ("Claude native binary not found", `Missing optional dependency @openai/codex-linux-x64`, a runner digest failure), **even with nix-ld enabled**. This also removes about 1.9 GB (measured) and the vendored proprietary executables from the output. The JS SDK is still proprietary, so `meta.license` stays `[ mit unfree ]`.
3. **Runner lane and copilot: unsupported for MVP, and failing loudly.** Everything here is digest-pinned to vendored artifacts or downloads, so no Nix path can be substituted. On stock NixOS, `paperclip-runnerd` is glibc and stub-ld rejects it. After step 2, the claude, codex, copilot and opencode providers also fail their digest checks. The module should document `paperclip_runner` as unsupported and must not set `PAPERCLIP_RUNNER_BINARY`, because of its silent fallback. Optionally also delete `paperclip-runnerd` in the FOD, after checking that the server boots without it.
4. **Guardrails:**
   - Add an `assertion` that each enabled adapter has a package.
   - Add a build-time check that fails if any ELF with an `/lib64/ld-linux` interpreter, or any `codex` binary, remains under `@anthropic-ai`, `@openai`, `@github` or `opencode-linux-*`.
   - Document that per-agent `adapterConfig` (`command`, `agentCommand`, `env.*`) is operator-controlled in the UI and can point outside the Nix pin by choice. The module cannot lock it.

### Open risks to check in a prototype

- **Version coupling.** `claude-agent-acp` 0.73.0 was built against Claude Code 2.1.257, and nixpkgs `claude-code` is 2.1.358 (#3). `codex-acp` 1.13.1 was built against codex 0.156.1, and nixpkgs `codex` is 0.180.0. The SDK and app-server protocols are usually backward compatible, but this is unverified. A run must be tested end to end.
- **Model gate.** With the shim, the claude ACP model gate still compares against the bundled 2.1.257 (it reads only agent config `env.CLAUDE_CODE_EXECUTABLE`), so it may wrongly reject new models. The workaround is agent config `env.CLAUDE_CODE_EXECUTABLE` or `engine: "cli"`.
- **FOD hash.** Steps 2 and 3 change the FOD output hash, and `update.sh` must apply them before hashing.
- **Not inspected:** the cursor, pi, kimi and antigravity runner downloads are not in the store, so they were not checked.
