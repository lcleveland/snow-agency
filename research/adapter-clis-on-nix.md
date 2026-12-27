# Official Paperclip adapter CLIs on Nix

Research for [#3](https://github.com/lcleveland/snow-agency/issues/3) (map: [#1](https://github.com/lcleveland/snow-agency/issues/1)).

The question: for each built-in Paperclip adapter, which CLI or service does it drive, is that CLI packaged for Nix, and what auth does a headless system service have to provide?

## Sources and snapshot

All facts below were checked on 2026-12-27 against these sources:

- Paperclip `master` at [`002f41d`](https://github.com/paperclipai/paperclip/tree/002f41d01a4f43ea52b208be77ed658030fef7a6). Short form `PC/` = `https://github.com/paperclipai/paperclip/blob/002f41d01a4f43ea52b208be77ed658030fef7a6/`.
  - Registry: `PC/server/src/adapters/registry.ts`
  - Built-in type list: `PC/server/src/adapters/builtin-adapter-types.ts`
  - Each adapter's config doc, in `PC/packages/adapters/<name>/src/index.ts` (`agentConfigurationDoc`)
- nixpkgs `nixpkgs-unstable` at [`dc6ea02`](https://github.com/NixOS/nixpkgs/tree/dc6ea0273c338051f4e9a3cbfc6f6525e1a04aa0). Versions come from `nix eval github:NixOS/nixpkgs/nixpkgs-unstable#<attr>.version`, and the upstream repo and binary name from `.meta.homepage`/`.meta.mainProgram` and `pkgs/by-name/*/<attr>/package.nix`.
- Latest upstream versions come from the npm registry (`registry.npmjs.org/<pkg>/latest`) and GitHub releases.
- Hermes flake: [NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent) `main` at `21bd16a`, files `flake.nix`, `nix/packages.nix`, `nix/nixosModules.nix` and `nix/overlays.nix`.

## How Paperclip picks the command

Source: `PC/server/src/adapters/registry.ts`, functions `readConfiguredCommand` and `buildNpmRuntimeCommandSpec`.

- Most local adapters read `adapterConfig.command` and fall back to a default bare name, which is resolved on `PATH`.
- `buildNpmRuntimeCommandSpec(config, fallback, npmPackage)` adds a self-install line (`if ! command -v X; then <npm install>; fi`). It does this only when the command is the default bare name. Setting `command` to an absolute path (any `/`) turns the self-install off.
  - **For Nix:** point `command` at a store path, or put the package on the service's `PATH`.
- Adapters with `installCommand: null` never self-install: cursor, grok_local, hermes_local, and the gateways.

## Table

Columns:

- **Cmd configurable:** the adapter-config key that overrides the default command.
- **nixpkgs-unstable:** the attribute and its version.
- **Upstream latest:** checked on 2026-12-27.

| Adapter type | Drives (default cmd) | Cmd configurable | Self-install pkg (npm) | Auth a headless service must provide | nixpkgs-unstable | Upstream latest | Notes |
|---|---|---|---|---|---|---|---|
| `claude_local` | Claude Code, `claude` | `command`; ACP: `agentCommand` | `@anthropic-ai/claude-code` | `ANTHROPIC_API_KEY`, **or** `CLAUDE_CODE_OAUTH_TOKEN` (a long-lived subscription token from `claude setup-token`; Paperclip's UI runs this as a "submitted browser code" login), or Bedrock/Vertex/`ANTHROPIC_BASE_URL`+`ANTHROPIC_AUTH_TOKEN`. The config dir is `CLAUDE_CONFIG_DIR`; Paperclip sets a managed one unless the operator overrides it. | `claude-code` 2.1.358, **unfree**, prebuilt binary | 2.1.358 (npm) | Current. The ACP lane also needs `@agentclientprotocol/claude-agent-acp` and Node ≥24.11 (`registry.ts` `acp.prerequisites`). That package is not in nixpkgs. |
| `codex_local` | OpenAI Codex, `codex` | `command`; ACP: `agentCommand` | `@openai/codex` | `OPENAI_API_KEY`/`CODEX_API_KEY`, **or** ChatGPT login from `codex login --device-auth`, which writes `auth.json` in `CODEX_HOME`. Paperclip gives each agent a managed `CODEX_HOME` under `~/.paperclip/instances/<id>/companies/<c>/agents/<a>/codex-home/`. It stores an empty `OPENAI_API_KEY` override by default so the host key does not leak in. | `codex` 0.180.0 (Rust, from source) | 0.180.0 | Current. `paperclip_runner` pins `@openai/codex@0.177.4` (`registry.ts`). |
| `cursor` (cursor-local) | Cursor CLI, `agent` | `command` | none (`curl https://cursor.com/install \| bash` for sandboxes) | `CURSOR_API_KEY`, or a prior `agent login` (browser) stored under `~/.cursor` | `cursor-cli` 0-unstable-2026-12-15, **unfree**, prebuilt | vendor CDN | **Name mismatch:** nixpkgs only ships `bin/cursor-agent`, but the adapter defaults to `agent`. Set `command` to `${pkgs.cursor-cli}/bin/cursor-agent`. The remote resolver accepts both names (`cursor-local/src/server/remote-command.ts`). |
| `cursor_cloud` | Cursor Cloud Agents API (no host process) | n/a | n/a | `env.CURSOR_API_KEY` (required) | n/a | n/a | Pure HTTP; nothing to package. |
| `gemini_local` | Gemini CLI, `gemini` | `command`; ACP: `agentCommand` (default `gemini --acp`) | `@google/gemini-cli` | `GEMINI_API_KEY` / `GOOGLE_API_KEY`, or Vertex (`GOOGLE_GENAI_USE_*`), or a local `gemini` Google login in `~/.gemini` | `gemini-cli` **0.47.0** | **0.74.1** | **nixpkgs lags well behind** (27 minor versions). The adapter sets a headless-safe browser/terminal env so runs don't block on browser auth (`gemini-local/src/index.ts`). |
| `grok_local` | xAI **Grok Build** CLI, `grok` ([xai-org/grok-build](https://github.com/xai-org/grok-build), Apache-2.0, Rust) | `command` | none (`installCommand: null`) | `XAI_API_KEY`, **or** subscription login `grok login --device-auth`, which writes `auth.json` in `GROK_HOME` (default `~/.grok`). Local runs fall back to the host `~/.grok` login (`grok-local/src/index.ts`). | **none.** nixpkgs `grok-cli` 0.0.33 is the *community* [superagent-ai/grok-cli](https://github.com/superagent-ai/grok-cli), not the official tool. | no GitHub releases; installer is `curl -fsSL https://x.ai/cli/install.sh \| bash` ([docs.x.ai/build](https://docs.x.ai/build/overview)) | Needs our own derivation, or an operator-supplied `command`. Don't let `pkgs.grok-cli` satisfy this toggle by accident. |
| `kimi_local` | Kimi Code CLI, `kimi` ([MoonshotAI/kimi-code](https://github.com/MoonshotAI/kimi-code), MIT, TS) | `command` | `@moonshot-ai/kimi-code` | `kimi login` (**OAuth device flow**), providers in Kimi's `config.toml`, **or** the env pair `KIMI_MODEL_NAME` + `KIMI_MODEL_API_KEY`. The home is `KIMI_CODE_HOME` (default `~/.kimi-code`). | **none** | 2.11.1 (npm) | Needs our own derivation (npm `buildNpmPackage`), or a writable npm prefix for self-install. |
| `opencode_local` | OpenCode, `opencode` | `command` | `opencode-ai` | Provider keys in env (`ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `OPENROUTER_API_KEY`, `GEMINI_API_KEY`/`GOOGLE_GENERATIVE_AI_API_KEY`, …) or `opencode auth login` stored under XDG data. The adapter rewrites `XDG_CONFIG_HOME`/`XDG_DATA_HOME`/`XDG_CACHE_HOME`/`XDG_STATE_HOME` per run (`opencode-local/src/server/`). | `opencode` 2.6.7 (from [anomalyco/opencode](https://github.com/anomalyco/opencode) v2.6.7) | GitHub v2.6.7; npm `opencode-ai` `latest` = 1.19.6 | **Version-line skew:** Paperclip's runner qualifies OpenCode **1.18.34** (`PC/server/src/services/native-runtime/provider-profile.ts`), and npm `latest` is still 1.x. nixpkgs ships 2.x. `opencode-ai`'s install script is the known `EBADPLATFORM` failure on NixOS (map #1 notes). |
| `pi_local` | Pi coding agent, `pi` | `command` | `@mariozechner/pi-coding-agent` | Provider API keys in env (e.g. `ANTHROPIC_API_KEY`, `XAI_API_KEY`, OpenRouter), plus the config dir `PI_CODING_AGENT_DIR`, which Paperclip sets to a managed dir | `pi-coding-agent` 1.11.0 (from [earendil-works/pi](https://github.com/earendil-works/pi)) | `@earendil-works/pi-coding-agent` 1.12.0 | **Paperclip self-installs a stale package name:** `@mariozechner/pi-coding-agent` stopped at 0.73.1 (May 2026), and upstream moved to `@earendil-works/*`. With the nixpkgs build there is no self-install and the version is current. |
| `hermes_local` | Hermes Agent, `hermes` ([NousResearch/hermes-agent](https://github.com/NousResearch/hermes-agent)) | `hermesCommand` (then `command`) (`hermes/src/server/execute.ts` `resolveHermesCommand`) | none | LLM keys in `~/.hermes/.env`, i.e. `$HERMES_HOME/.env` (`OPENROUTER_API_KEY`, `ANTHROPIC_API_KEY`, `OPENAI_API_KEY`, `ZAI_API_KEY`, `KIMI_API_KEY`, `MINIMAX_API_KEY`, …), or an OAuth provider (`nous`, `openai-codex`) set up interactively. Optional task bridge: `PAPERCLIP_API_URL` + `PAPERCLIP_BRIDGE_API_KEY`. | **none in nixpkgs.** **Upstream flake** has `packages.{default(=full),minimal,messaging,tui,web,…}`, `overlays.default` (→ `pkgs.hermes-agent`), `nixosModules` (`services.hermes-agent`) and `homeManagerModules` | release v1.1.1 (2026-12-24) | Use the upstream flake package. Its NixOS module runs the *gateway* with `HOME = stateDir` and `HERMES_HOME = stateDir/.hermes`, and takes secrets via `environmentFiles`. For Paperclip to share that state, the Paperclip service needs `HERMES_HOME` pointed there, plus group access. The doc also needs a CLI that supports `HERMES_EPHEMERAL_SYSTEM_PROMPT`. |
| `hermes_gateway` | Hermes API server over HTTP/SSE (no host process) | n/a (`apiBaseUrl`, e.g. `http://127.0.0.1:8642`) | n/a | `apiKey` = Hermes `API_SERVER_KEY` (sent as Bearer). `paperclipApiUrl` must be reachable from Hermes. | via the Hermes flake's `services.hermes-agent` | as above | Pairs naturally with upstream `services.hermes-agent`. |
| `openclaw_gateway` | OpenClaw gateway over WebSocket (no host process) | n/a (`url` ws/wss) | n/a | `authToken` or headers `x-openclaw-token`/`x-openclaw-auth`. Device pairing (`autoPairOnFirstConnect`, default true). | `openclaw` 2026.10.5 | 2026.12.22 (npm) | nixpkgs is ~2 months behind. Only needed if we also run the gateway locally, which is out of scope for an adapter toggle. |
| `paperclip_runner` | `paperclip-runnerd` (managed providers) or pinned `codex@0.177.4` / `opencode-ai@1.18.34` | `command` | as listed | Provider-specific; can verify `ANTHROPIC_API_KEY`/`XAI_API_KEY` | `codex` (version differs from the pin) | — | Newer native-runner path. Its exact pins rarely match nixpkgs. |
| `process` | Any shell command | `command` | — | Whatever the command needs | — | — | Generic; the operator owns `PATH`. |
| `http` | Webhook | — | — | Operator headers | — | — | Nothing to package. |
| `headless` | No process (pull-only agent API key) | — | — | Paperclip agent API key | — | — | Registered in `registry.ts`, but not in `BUILTIN_ADAPTER_TYPES`. |
| `acpx_local` | Retired tombstone | — | — | — | — | — | Fails with a message; migrate to `claude_local`/`codex_local` with `engine="acp"`. |

### Packaging status at a glance

- **In nixpkgs and current:**
  - `claude-code` (unfree)
  - `codex`
  - `pi-coding-agent`
  - `cursor-cli` (unfree; binary name is `cursor-agent`)
- **In nixpkgs, but stale or skewed:**
  - `gemini-cli`: 0.47 vs 0.74
  - `openclaw`: Oct vs Dec
  - `opencode`: 2.x vs Paperclip's qualified 1.18.x
- **Not in nixpkgs:**
  - Grok Build: nixpkgs `grok-cli` is a different project.
  - Kimi Code.
  - Hermes Agent: covered by its upstream flake.
- **No CLI needed:** `cursor_cloud`, `hermes_gateway`, `openclaw_gateway`, `http`, `headless`.

## Headless-service pitfalls

1. **OAuth/device-login-only paths need a one-time interactive step.** Paperclip can drive these through its UI login panel (`loginCapability` in `registry.ts`): Claude `setup-token`, Codex and Grok `--device-auth`. Kimi `kimi login`, Cursor `agent login`, Gemini Google login and Hermes `nous`/`openai-codex` have no such capability. The operator has to run them as the service user with the right `HOME`, e.g. `sudo -u paperclip -H …`. For unattended setups, prefer the API-key env path:
   - Claude: `ANTHROPIC_API_KEY` or `CLAUDE_CODE_OAUTH_TOKEN`
   - Codex: `OPENAI_API_KEY`
   - Gemini: `GEMINI_API_KEY`
   - Grok: `XAI_API_KEY`
   - Kimi: `KIMI_MODEL_NAME`+`KIMI_MODEL_API_KEY`
   - Cursor: `CURSOR_API_KEY`
   - Hermes: keys in `$HERMES_HOME/.env`
2. **HOME-dependent state everywhere.** Skill listing reads `HOME` for claude, cursor, gemini, kimi, opencode and pi (`skillListingEnvKeys` in `registry.ts`). Per-CLI state:
   - `~/.claude` / `CLAUDE_CONFIG_DIR`
   - `~/.codex` / `CODEX_HOME`
   - `~/.cursor`
   - `~/.gemini`
   - `~/.grok` / `GROK_HOME`
   - `~/.kimi-code` / `KIMI_CODE_HOME`
   - XDG dirs for opencode
   - `PI_CODING_AGENT_DIR`
   - `~/.hermes` / `HERMES_HOME`
   - Paperclip's own `~/.paperclip/instances/…`

   A `DynamicUser=` unit or `ProtectHome=` without a persistent, writable `HOME` (e.g. `StateDirectory` + `HOME=/var/lib/paperclip`) breaks logins and managed homes.
3. **Self-install writes into a global npm prefix at runtime.** On NixOS that prefix is read-only or absent, and `opencode-ai`'s postinstall fails with `EBADPLATFORM`. The module should put the Nix packages on `PATH` or set `command` to absolute store paths. That also turns off self-install (`buildNpmRuntimeCommandSpec`).
4. **Unfree packages.** `claude-code` and `cursor-cli` need `allowUnfree` or an `allowUnfreePredicate` in the consumer's nixpkgs. A public module should keep them off by default and document the predicate.
5. **Name and project traps.**
   - The Cursor binary is `cursor-agent` in nixpkgs, not `agent`.
   - nixpkgs `grok-cli` is not xAI's Grok Build.
   - Pi's npm scope moved to `@earendil-works`.
6. **Env leakage across agents.** Codex deliberately blanks `OPENAI_API_KEY` per agent. Keys set on the systemd unit are inherited by every adapter's child process. Prefer per-agent `adapterConfig.env` or secrets over unit-wide `Environment=` for provider keys.
7. **Hermes split state.** Upstream `services.hermes-agent` owns `stateDir/.hermes` as user `hermes`. A Paperclip service running `hermes_local` as a different user needs:
   - `HERMES_HOME` pointed at that dir, plus group membership. Upstream has `container.hostUsers`/`addToSystemPackages` for this sharing.
   - Or its own separate `HERMES_HOME`.

   This decision belongs to the Hermes ticket (#6/#7).

## Implications for the module (input to #6/#7)

- Each toggle `services.paperclip.adapters.<name>.enable` (default false) should do two things:
  - add `package` to the unit's `PATH`, with a default from nixpkgs where one exists;
  - expose `package` as an option so operators can override stale versions (gemini, opencode).
- We need our own derivations, or a `package = null` "bring your own `command`" mode, for **Grok Build** and **Kimi Code**. Hermes comes from the upstream flake as an input.
- Provide `environmentFile` for secrets, and a persistent `HOME`/`StateDirectory`, so interactive logins can be run once as the service user.
