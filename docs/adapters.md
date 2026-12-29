# Adapters

Each adapter type is an off-by-default toggle, `services.paperclip.adapters.<type>.enable`. Enabling one adds it
to the instance allowlist (`PAPERCLIP_ADAPTERS_FILE`) and puts its `package` on the unit `PATH`. Every type not
enabled is disabled, and the UI cannot re-enable it (`403 settings_operator_managed`).

| Toggle | Default `package` | Engine | Notes |
|---|---|---|---|
| `claude_local` | `pkgs.claude-code` (unfree) | ACP, `cli` fallback | |
| `codex_local` | `pkgs.codex` | ACP, `cli` fallback | |
| `gemini_local` | `pkgs.gemini-cli` | ACP (`gemini --acp`) | lags upstream |
| `kimi_local` | `null` | ACP (`kimi acp`) | bring your own `package` |
| `grok_local` | `null` | CLI | bring your own `package` |
| `opencode_local` | `pkgs.opencode` | CLI | nixpkgs 2.x; Paperclip qualifies 1.18.x; [local models](#local-models-ollama) |
| `pi_local` | `pkgs.pi-coding-agent` | CLI | |
| `cursor` | `pkgs.cursor-cli` (unfree), wrapped to add `bin/agent` | CLI | adapter runs `agent`; nixpkgs ships `cursor-agent` |
| `cursor_cloud`, `openclaw_gateway`, `process`, `http` | no `package` option | n/a | enable only allows the type |

Unfree: `claude-code` and `cursor-cli` need your `allowUnfreePredicate` (see the [README](../README.md#install)).

## Stale nixpkgs versions and `package` overrides

nixpkgs often lags the CLIs Paperclip expects. Override per adapter:

<!-- eval: adapter-override -->
```nix
{ pkgs, ... }:
{
  services.paperclip.adapters = {
    gemini_local = { enable = true; package = pkgs.gemini-cli; }; # or your own newer build
    kimi_local = { enable = true; package = pkgs.hello; };        # placeholder: your kimi CLI derivation
  };
}
```

- **gemini:** nixpkgs marks `gemini-cli` for removal and prints a deprecation warning (Google is replacing it
  with Antigravity CLI). It still works for now; expect the package to change or disappear from nixpkgs.
- **opencode:** nixpkgs ships 2.x; Paperclip is qualified on 1.18.x. Pin an older build if runs misbehave.
- **claude:** the Claude Agent SDK bundled in Paperclip targets Claude Code 2.1.257; see the model gate below.

## Local models (Ollama)

Enable OpenCode and Ollama; nothing else to configure:

<!-- eval: opencode-ollama -->
```nix
{
  services.ollama.enable = true;
  services.paperclip.adapters.opencode_local.enable = true;
}
```

The module then sets `OPENCODE_CONFIG_CONTENT` on the unit, pointing OpenCode at Ollama's `/v1` endpoint
(`services.ollama.host`/`port`; a wildcard host becomes `127.0.0.1`). In **Add Agent → OpenCode**, pick an
`ollama/<model>` entry from the model dropdown. Models you `ollama pull` later show up too; the adapter caches
discovery briefly. To use your own OpenCode provider config instead, set
`services.paperclip.environment.OPENCODE_CONFIG_CONTENT`.

No AI connection is needed. The package patches the UI so an OpenCode model outside the managed providers
(`anthropic`, `openai`, `google`, `openrouter`, `xai`) hides the Connection field and saves without a binding;
runs then use the unit environment ([#31](https://github.com/lcleveland/snow-agency/issues/31)). Any agent can
therefore use the host's Ollama. Don't pick a "Local endpoint" connection for these models: it rewrites the model to
`paperclip/<model>`, which the test rejects. After a rebuild, clear the site data in the browser, because `/assets`
is cached as immutable under unchanged file names.

The adapter was written for OpenCode 1.18, but the module ships the newest nixpkgs OpenCode (2.x). The package
patches the adapter for 2.x: `run --standalone` replaces the removed `--dir` (the working directory comes from
`cwd`/`PWD`), and a variant is sent as `--model provider/model#variant`. `--standalone` gives each run a private
server instead of a shared per-user one that would keep the first run's config
([#32](https://github.com/lcleveland/snow-agency/issues/32)).

Ollama serves its default context (observed 32K) regardless of the model's maximum. If agents lose track of long
tasks, raise it with `services.ollama.environmentVariables.OLLAMA_CONTEXT_LENGTH = "65536";`. With that set, `ollama ps`
reports `CONTEXT 65536` (#21).

OpenCode sizes its window from the model's native maximum (from `/api/show`, often 256K to 1M), not from what Ollama
serves. If it did that, OpenCode would never compact, and a long run would fill Ollama's window and fail with
`output-limit` ("Response still truncated after two output token limit continuations"). So the module puts a wrapper
named `opencode` on the unit `PATH`. Each time it runs, it sets `limit.context` on every pulled model to the context
Ollama serves: the loaded runner's (`/api/ps`), else the model's `num_ctx`, else `OLLAMA_CONTEXT_LENGTH`. The value
never exceeds the model's maximum. Set `OLLAMA_CONTEXT_LENGTH` so the value is known before a model loads. A
`limit` you put in `OPENCODE_CONFIG_CONTENT` yourself takes precedence. If Ollama is down, OpenCode runs unchanged.

### Web search

OpenCode has a built-in `websearch` tool that any model can call, local ones included. Pick its provider:

<!-- eval: opencode-websearch -->
```nix
{
  services.paperclip.adapters.opencode_local = { enable = true; webSearch = "exa"; };
}
```

This adds `websearch.provider` to `OPENCODE_CONFIG_CONTENT`, so runs never stop at OpenCode's provider prompt.
`exa` works without a key, but it is rate limited. For higher limits, put the provider's key (`EXA_API_KEY`,
`TAVILY_API_KEY`, `FIRECRAWL_API_KEY`, `PARALLEL_API_KEY`, `TINYFISH_API_KEY`) in a file listed in
`services.paperclip.environmentFiles`. Tavily also runs without a key, but in testing it returned HTTP 429 at once.
`random` rotates among available providers when one is rate limited. Search queries go to the provider you pick,
so they leave the host even when the model is local.

## Engines: ACP default, `cli` fallback

claude and codex run through ACP by default. The ACP shims run the `claude` / `codex` from the unit `PATH`, so
the Nix-pinned CLI is used either way. The module cannot change engines.

- If an ACP run fails, set `"engine": "cli"` in that agent's adapterConfig.
- **Newest models:** upstream rejects claude models newer than the SDK's bundled Claude Code 2.1.257 on ACP.
  The package patches that check out, because the ACP shim runs the nixpkgs `claude`, not the bundled one
  ([#29](https://github.com/lcleveland/snow-agency/issues/29)). If nixpkgs `claude` is older than a model needs,
  the error comes from `claude` itself; override `adapters.claude_local.package` with a newer one.
- **Tested** ([#21](https://github.com/lcleveland/snow-agency/issues/21)): claude-code 2.1.347 with `claude-opus-5-5`
  on ACP and `cli`. codex and gemini are not tested on a real host.

## Logins

Provider keys go in `environmentFiles` (every agent sees them; per-adapter files add no isolation).

| CLI | How |
|---|---|
| claude | API key, or `setup-token` from the UI |
| codex | Paperclip per-agent secrets, or device login from the UI (`--device-auth`; lands in the agent's `CODEX_HOME`) |
| grok | device login from the UI (`--device-auth`) |
| gemini, cursor | **API key preferred**; else one-time `sudo -u paperclip -H <cli> login` |
| kimi | one-time `sudo -u paperclip -H kimi login` |

## grok and kimi

Neither is packaged. Enabling them without a `package` fails evaluation. nixpkgs `grok-cli` (superagent-ai) is
**not** xAI's Grok Build; do not use it as `grok_local.package`.

## GitHub Copilot (`paperclip_runner`)

```nix
services.paperclip.adapters.paperclip_runner.enable = true;
```

Copilot runs on Paperclip's own runner lane with the Copilot build Paperclip pins (1.0.88 at this release), not
nixpkgs `github-copilot-cli`. Sign in by saving a Copilot token connection in the agent's settings.

- **Host-wide change:** the toggle sets `programs.nix-ld.enable = true`. `paperclip-runnerd` and the pinned Copilot
  binary are generic glibc executables, and their digests are checked, so they cannot be patched. With nix-ld any
  generic Linux binary on the host runs, including ones agents download.
- The package always carries the Copilot closure (~330 MB), whether or not the toggle is on.
- Not yet verified under the unit's hardening (`NoNewPrivileges`, no capabilities) ([#42](https://github.com/lcleveland/snow-agency/issues/42)).

## Headless browser

```nix
services.paperclip.browser.enable = true;   # browser.port defaults to 8931
```

`paperclip-browser.service` runs one headless Chromium behind Playwright MCP at `http://127.0.0.1:8931/mcp`, for
web apps with no API. It runs as `paperclip` with one persistent profile in `/var/lib/paperclip/browser`, so
sign-ins survive restarts. End users set up nothing. This is not Claude in Chrome: that needs a `/login` Claude
account and a signed-in Chrome extension, and reaches a person's own browser.

**Give an agent the browser:** in Paperclip, add a remote MCP connection with URL
`http://127.0.0.1:8931/mcp` and no auth, then assign it to the agents that need it, like any other MCP
connection. Paperclip allows loopback MCP URLs only when `exposure = "private"`. It is a service, not a local
stdio connection, because Paperclip starts a stdio server for each tool call, which would lose the open page.

**Sign in to a site** (once, and again when its session expires):

1. `sudo paperclip-browser-login` (optional port argument, default 9222). It stops the browser service, then
   opens the profile headless with DevTools on `127.0.0.1`. Agent browser calls fail until you finish.
2. From your PC: `ssh -L 9222:127.0.0.1:9222 <host>`, open `chrome://inspect`, add `localhost:9222` under
   Configure, click **inspect** on the tab, and sign in there. MFA works as usual.
3. Ctrl-C. The cookies stay in the profile and the service starts again.

Use a dedicated service account with the least rights the agent needs.

- **One browser for every assigned agent.** They share tabs and sessions, so two agents using it at once can
  step on each other's pages.
- **No auth on the port.** Any local user, and any agent whether assigned or not, can reach `127.0.0.1:8931` and
  drive the signed-in browser, or read the profile (see [trust model](trust-model.md)). Assigning the connection
  controls which agents see the tools, not who can reach the port.

## Unsupported

- The community `copilot_local` adapter: third-party code; use `paperclip_runner` above.
- Non-local environment drivers (ssh, sandbox, plugin).
- `acpx_local` is a retired tombstone upstream; there is no toggle.

## Disabling a type

Disabling only hides the type from agent creation. Existing agents keep the type, but its CLI leaves the unit
`PATH`. **Reassign those agents to another adapter first**, then disable.
