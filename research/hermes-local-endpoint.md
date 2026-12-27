# Hermes with a local model endpoint

How Hermes, spawned headlessly by Paperclip's `hermes_local` adapter, talks to a local OpenAI-compatible endpoint (Ollama, llama.cpp, vLLM and similar). Written for the `services.paperclip` module design.

Ticket: lcleveland/snow-agency#9 (map: #1). Builds on the decisions in #7 (Hermes wiring).

## Sources

- **hermes-agent** at tag [`v1.1.1`](https://github.com/NousResearch/hermes-agent/tree/v1.1.1) (commit `4f19896`, 2026-12-24, the latest non-canary release). Links use `https://github.com/NousResearch/hermes-agent/blob/v1.1.1/<path>`.
  - Docs: `apps/docs/content/en/integrations/providers.md` (section "Custom & Self-Hosted LLM Providers"), `apps/docs/content/en/guides/local-ollama-setup.md`, `apps/docs/content/en/reference/environment-variables.md`.
  - Code: `hermes_cli/_parser.py`, `hermes_cli/runtime_provider.py`, `hermes_cli/runtime_provider_backends.py`, `hermes_cli/runtime_provider_custom.py`, `hermes_cli/auth.py`, `hermes_cli/cli_init_mixin.py`, `agent/agent_init.py`, `agent/agent_init_ollama.py`, `agent/model_metadata.py`, `agent/secret_scope.py`, `plugins/model-providers/custom/__init__.py`, `hermes_cli/local_runtime/catalog.json`, `nix/packages.nix`.
- **Paperclip hermes adapter**, `@paperclipai/hermes-paperclip-adapter` 2026.1221.0 (the copy in the packaged node_modules): `dist/server/execute.js`, `dist/server/detect-model.js`, `dist/server/test.js`, `dist/shared/constants.js`. Upstream source: `packages/adapters/hermes` in paperclipai/paperclip.
- **nixpkgs** `nixos/modules/services/misc/ollama.nix` on `nixos-unstable` (last changed in commit `ae98b3f`, 2026-09-08).
- **Ollama library** pages `https://ollama.com/library/<model>` and `/tags`, read 2026-12-27, for capability badges (tools, thinking, vision) and download sizes.

I did not run Hermes or Ollama. Everything here comes from reading docs and code.

## Answer in brief

1. **No `config.yaml` is needed.** `hermes chat` takes a custom endpoint for one launch through `--provider custom --base-url <url>`, plus `-m <model>`. Keyless local servers get a built-in placeholder key. Everything can be set in per-agent adapterConfig: `model`, plus `extraArgs`.
2. **The adapterConfig `provider` field can't do it.** The adapter's provider allowlist has no `custom`, and it ignores values outside that list. Use `extraArgs` instead. Hermes reads only the last `--provider`, so `extraArgs` overrides whatever the adapter infers.
3. **Model requirements.** The model must emit OpenAI-style structured `tool_calls`, and the server must parse them. Hermes refuses to start below a **64,000-token** context window. Good local candidates on Ollama include `qwen3.6`, `qwen3.8`, `qwen3-coder`, `gpt-oss:20b`, `gemma4` and `inkling-2-mini` (details below). Avoid Nous Hermes 3 and 4 chat models; Hermes itself warns that they are not agentic.
4. **The module should not touch `services.ollama`.** It should document an example instead. The endpoint is just a URL, and it may be Ollama, llama.cpp, vLLM, or a server on another host.
5. **The #7 decision stands:** the module writes no `config.yaml`. `config.yaml` is only needed for optional tuning, such as `model.context_length` or `model.ollama_num_ctx`, and that stays an operator choice.

## 1. Selecting the endpoint, model and key

### What the adapter passes

From `execute.js` (`execute()`), the adapter builds this command:

```
hermes chat -q <prompt> [-Q] -m <model> [--provider <p>] [-t ...] [--max-turns N] ... --source tool --yolo [--resume <id>] <extraArgs...>
```

- `-m` is `adapterConfig.model`. If unset, it defaults to `"auto"` (`DEFAULT_MODEL` in `shared/constants.js`).
- `--provider` is passed only when `resolveProvider()` returns something other than `"auto"`. It tries these in order:
  1. `adapterConfig.provider`, but only if it is in `VALID_PROVIDERS`;
  2. `~/.hermes/config.yaml`, read via `homedir()` and only when its `model.default` equals the requested model;
  3. a guess from the model-name prefix (`MODEL_PREFIX_PROVIDER_HINTS`);
  4. `"auto"`.
- `VALID_PROVIDERS` is `auto, openrouter, nous, openai-codex, copilot, copilot-acp, anthropic, huggingface, zai, kimi-coding, minimax, minimax-cn, kilocode`. **It has no `custom`.** If `adapterConfig.provider = "custom"`, the value fails the allowlist check and is silently ignored. The adapter then skips the config read, because an explicit provider was given, and falls back to the prefix guess.
- The prefix guess returns `"auto"` for `qwen`, `llama`, `mistral`, `deepseek` and `gemini`. It returns a cloud provider for `glm-` (zai), `gpt-5` (copilot), `gpt-4`/`o1-`/`o3-`/`o4-` (openai-codex), `claude` (anthropic) and `hermes-` (nous). `gpt-oss:20b` matches no prefix, so it gets `"auto"`.
- `extraArgs` (string array) is appended **after** every flag the adapter adds.
- The child's environment is `process.env`, then `adapterConfig.env` (overriding), then the Paperclip variables.

### What Hermes accepts

From `hermes_cli/_parser.py`, `chat` subparser:

| Flag | Meaning (upstream help text) |
|---|---|
| `-m`, `--model` | Model to use |
| `--provider` | "Inference provider (default: auto). Built-in or a user-defined name from `providers:` in config.yaml." There is no `choices=`, and it is a plain store, so **the last occurrence wins**. |
| `--base-url URL` | "OpenAI-compatible endpoint for --provider custom (e.g. http://127.0.0.1:8000/v1)." |
| `--api-key KEY` | "API key for this launch only; not persisted." |

Provider aliases in `hermes_cli/auth.py` (`_PROVIDER_ALIASES`): `local`, `ollama`, `vllm`, `llamacpp`, `llama.cpp` and `llama-cpp` all map to `custom`. `llamacpp` also has its own rung for Hermes' managed llama.cpp server, so avoid it for an external server.

How the runtime resolves it, in `resolve_runtime_provider()` in `hermes_cli/runtime_provider.py`:

- `--provider custom` plus `--base-url` takes rung 3, `_resolve_direct_alias_runtime()` in `runtime_provider_custom.py`. It looks for a key in this order: explicit `--api-key`; `model.api_key`/`model.key_env`, but only when config.yaml names this same URL; the host-gated environment keys. If none is found, `_custom_runtime()` substitutes **`"no-key-required"`** ("the no-auth placeholder"). **A dummy key is therefore not needed.**
- `--provider custom` with **no** `--base-url` falls through to `_resolve_openrouter_runtime()` in `runtime_provider_backends.py`. Its documented URL precedence is: explicit, then **`CUSTOM_BASE_URL`**, then a trusted `model.base_url`, then `OPENROUTER_BASE_URL`, then the OpenRouter default. On a custom route it also sets the empty key to `"no-key-required"`. So the environment variable `CUSTOM_BASE_URL` works instead of the flag.
- If a bare `custom` request ends up with no endpoint and no key, `_raise_for_credentialless_bare_custom()` raises. The aliases (`ollama`, `vllm`) hit `_raise_if_local_alias_missing_endpoint()` instead, which refuses to fall back to OpenRouter (upstream issue #113703).
- Hermes reads environment variables through `agent/secret_scope.py` `get_secret()`. Outside gateway multiplexing it reads `os.environ`, so values from adapterConfig `env` or a systemd `EnvironmentFile` are seen.

### Environment variables that do **not** select a custom endpoint

- `OPENAI_BASE_URL` "never picks the endpoint" (`_resolve_openrouter_runtime` docstring). The providers doc agrees: it is honored "**only** for the `openai-api` provider". The env-var reference table still calls it "Base URL for custom endpoint", but that is outdated. Its one remaining job on a custom route is to pair with a key (next section).
- `LLM_MODEL` was removed (providers doc, "Legacy env vars").
- `HERMES_INFERENCE_MODEL` is a documented env equivalent of `-m` (`_parser.py` help and the env reference). The adapter always passes `-m`, so it is not needed.
- `HERMES_INFERENCE_PROVIDER` is read only as a fallback when config has no `model.provider` (`cli_init_mixin.py`). Prefer the flag.

### Keys for an endpoint that needs one (vLLM `--api-key`, an authenticated proxy)

- `--api-key` works, but it puts the secret in argv, which other users can read in `ps`. Avoid it.
- Instead, set `OPENAI_API_KEY` together with `OPENAI_BASE_URL` equal to the endpoint URL. `openai_env_key_authoritative_for()` in `runtime_provider.py` sends `OPENAI_API_KEY` to a non-OpenAI host only when that host *exactly* matches `OPENAI_BASE_URL` ("sent only to that URL's exact origin", env reference). Both can live in the module's `environmentFile`.
- A host-derived `<VENDOR>_API_KEY` (from `_host_derived_api_key`) also works for named DNS hosts. It never applies to IPs or `localhost`.

### Recommended per-agent adapterConfig (local Ollama, no key)

```json
{
  "model": "qwen3.6:35b",
  "extraArgs": ["--provider", "custom", "--base-url", "http://127.0.0.1:11434/v1"]
}
```

Equivalent with the endpoint in the environment instead:

```json
{
  "model": "qwen3.6:35b",
  "extraArgs": ["--provider", "custom"],
  "env": { "CUSTOM_BASE_URL": "http://127.0.0.1:11434/v1" }
}
```

I prefer the first form. `--base-url` is documented in `--help`, while `CUSTOM_BASE_URL` is missing from the env reference page and appears only in code. The first form also can't be shadowed by a stray `$HERMES_HOME/.env`, which loads with override (see #7).

Two cosmetic warnings will appear with this setup:

- Paperclip's environment test (`test.js` `checkApiKeys`) reports `warn` "No LLM API keys found in environment". It is a warning, not a failure. Its loopback exemption looks only at `config.yaml`.
- The run log line says `provider=auto [modelInference]` or similar, because the adapter doesn't know about the `extraArgs` override.

## 2. Is `config.yaml` required?

**No.** Each requirement is met without it:

| Need | Without config.yaml |
|---|---|
| Endpoint | `--base-url` or `CUSTOM_BASE_URL` |
| Model | `-m` from `adapterConfig.model` |
| Key | placeholder `no-key-required`, or the `OPENAI_API_KEY`+`OPENAI_BASE_URL` pair |
| Provider | `--provider custom` via `extraArgs` |
| Adapter provider detection | `detectModel()` returns `null` when the file is missing (`detect-model.js`), and the adapter carries on |
| Auxiliary tasks (compression, titles, vision) | `auxiliary.*.provider: "auto"` routes them to the main chat model by default (providers doc, "Even when using … a custom endpoint") |

`config.yaml` is only needed for optional tuning:

- `model.context_length` caps the context window Hermes detects. `model.ollama_num_ctx` overrides it outright. See section 3.
- `providers:` named custom providers, which matter only if `/model custom:<name>:…` switching is wanted. That is interactive-only and irrelevant to headless runs.
- The "matching `model.default` → provider `auto`" adapter path (`resolveProvider` step 3a). It exists to avoid `extraArgs`, at the cost of a module-written file.

So the #7 decision (the module writes no `config.yaml`) stands. The map's fog item "Optional module-written default for Hermes" is unchanged.

## 3. What Hermes needs from the model and server

### Tool calling

Hermes calls tools through OpenAI chat-completions `tools` / `tool_calls`, with `tool_choice: "auto"` as the default (providers doc, vLLM section). Both the model and the server must support this:

- "Models without tool-call support can only chat; they can't take actions" (local-ollama-setup, Step 2).
- If tool calls come back as text, "that's usually the *server*". llama.cpp needs `--jinja`. vLLM needs `--enable-auto-tool-choice --tool-call-parser <parser>`. SGLang needs `--tool-call-parser` (providers doc). Ollama parses tool calls itself for models whose template supports tools; the Ollama library marks those with a **tools** badge.
- Nous Research Hermes 3 and 4 are flagged: "NOT agentic — they lack reliable tool-calling" (`_warn_nonagentic_hermes_model` in `agent/agent_init.py`).

### Context window: a hard floor of 64,000 tokens

- `MINIMUM_CONTEXT_LENGTH = 64_000` (`agent/model_metadata.py`). `_enforce_minimum_context()` in `agent/agent_init.py` **raises at startup** below it. The providers doc says the same: "Smaller windows are rejected at startup."
- The cause is the fixed prompt: Hermes sends the system prompt plus every enabled tool schema on each call (local-ollama-setup, "Slow first response"). `hermes prompt-size` measures it. Trimming toolsets (adapterConfig `toolsets` maps to `-t`) shrinks it.
- **On Ollama:** Ollama's own default context is small. The providers doc table gives 4,096 tokens under 24 GB of VRAM and 32,768 tokens for 24–48 GB. Hermes handles this itself, in `agent/agent_init_ollama.py`:
  - it detects Ollama through `/api/tags`;
  - it reads `/api/show`, taking the Modelfile `num_ctx` if set, else the GGUF's trained maximum;
  - it sends that value as `options.num_ctx` on every request (`plugins/model-providers/custom/__init__.py`).
- **Watch out:** with no Modelfile `num_ctx`, Hermes requests the GGUF maximum, which is 256K–1M on current models. That can allocate a huge KV cache, and server-side `OLLAMA_CONTEXT_LENGTH` doesn't show up in `/api/show`. There are two ways to pin it without config.yaml:
  - Bake `PARAMETER num_ctx 65536` into a derived model (`ollama create <name>-64k -f Modelfile`, local-ollama-setup Step 6) and point `-m` at it.
  - Accept the GGUF max on a machine that can hold it.

  `model.context_length` / `model.ollama_num_ctx` in config.yaml are the in-Hermes caps. The Hermes docs also say "You cannot set context length through the OpenAI-compatible API" (providers doc). That contradicts the `options.num_ctx` code path, so **verify with `ollama ps` (CONTEXT column)** during the acceptance run.
- **On other servers:** llama.cpp needs `-c 64000` or more, *per slot* (`-np` divides it). vLLM uses `--max-model-len`. LM Studio uses `--context-length 64000` (providers doc).

### Latency and timeouts

- `HERMES_API_TIMEOUT` defaults to 1800 s. `HERMES_STREAM_READ_TIMEOUT` is 120 s, but Hermes raises it automatically for local providers (env reference). The adapter's `timeoutSec` default is also 1800 (`DEFAULT_TIMEOUT_SEC`). CPU-only prefill of the fixed prompt can take minutes (local-ollama-setup). Raise `timeoutSec`, or set `OLLAMA_KEEP_ALIVE` so the model isn't reloaded each run.

### Candidate local models

All entries below show the **tools** badge on ollama.com, and all have a trained context well above 64K. "Hermes catalog" means the model is in Hermes' own curated local-agent list (`hermes_cli/local_runtime/catalog.json`, used by its managed llama.cpp runtime).

| Ollama tag | Download (default quant) | Trained ctx (ollama.com) | Hermes signal |
|---|---|---|---|
| `qwen3.6:35b` (MoE, A3B) | 23 GB | 256K | Hermes catalog ("Bigger mixture-of-experts…") |
| `qwen3.6:27b` | 18 GB | 256K | (family in catalog) |
| `qwen3.8:27b` | 18 GB | 256K | Hermes catalog, "Best all-round agent model" |
| `inkling-2-mini` (26B-A5B) | 19 GB | 1M | Hermes catalog (3-bit build "for 16 GB GPUs") |
| `qwen3-coder:30b` (A3B) | 19 GB | 256K | Qwen-Coder named as agentic in Hermes' non-agentic warning |
| `gpt-oss:20b` | 14 GB | 128K | — |
| `gemma4:26b-a4b` / `gemma4:31b` | 16 GB / 19 GB | 128K–256K | `gemma4:31b` is the tool-capable pick in Hermes' Ollama guide |

Download size is not runtime memory: a 64K KV cache comes on top. For the MVP's end-to-end proof, the smallest credible choices are `qwen3.6:35b` (MoE, fast on modest GPUs) or `gpt-oss:20b`. Hermes' own Ollama guide marks `gemma2:*` and `llama3.2:3b` as **unable to call tools**, so don't use them.

## 4. Should the module touch `services.ollama`?

**No.** Leave it to the operator, for these reasons:

- The endpoint is just a URL. It can be Ollama, llama.cpp, vLLM, SGLang, LM Studio, or a GPU box elsewhere on the LAN. Wiring one backend would make the module less generic, and #7 says docs stay provider-generic.
- nixpkgs `services.ollama` choices depend on hardware: `package` (`ollama-cuda`/`-rocm`/`-vulkan`/`-cpu`) and `rocmOverrideGfx`. The module can't pick these for a stranger's machine.
- There is no runtime coupling to manage. `hermes` is spawned per task. A down endpoint fails that run, not the Paperclip service, so no `after=`/`wants=` on `ollama.service` is needed.
- The upstream module already does what an operator needs:
  - `host` (default `127.0.0.1`) and `port` (default `11434`) match the URL in the example;
  - `environmentVariables` takes `OLLAMA_CONTEXT_LENGTH` and `OLLAMA_KEEP_ALIVE`;
  - `loadModels` pre-pulls via the `ollama-model-loader` unit;
  - it runs as `DynamicUser` with `StateDirectory = ollama`.

Docs example to ship (not module code):

```nix
services.ollama = {
  enable = true;
  package = pkgs.ollama-cuda;           # or ollama-rocm / ollama-vulkan / ollama (CPU)
  loadModels = [ "qwen3.6:35b" ];
  environmentVariables = {
    OLLAMA_CONTEXT_LENGTH = "65536";    # Hermes floor is 64000
    OLLAMA_KEEP_ALIVE = "24h";          # avoid reload before each run
  };
};
# Paperclip agent adapterConfig:
#   model = "qwen3.6:35b";
#   extraArgs = [ "--provider" "custom" "--base-url" "http://127.0.0.1:11434/v1" ];
```

## 5. Additions to the acceptance checklist

These are things that reading code can't settle:

- A `hermes_local` run with the adapterConfig above completes a task that needs a tool call (for example, write a file).
- `ollama ps` shows the CONTEXT that is actually allocated: is it `options.num_ctx` from Hermes, or `OLLAMA_CONTEXT_LENGTH`?
- The run log has no OpenRouter fallback and no "No LLM provider configured" error.
- The first-turn latency with the full default toolset fits within `timeoutSec`.

## Open points

- **Model guess vs override.** If the model name starts with a cloud prefix (`glm-…`, `gpt-5…`), the adapter passes a cloud `--provider` *and* the `extraArgs` one. Hermes takes the last one, so this works, but the run log is misleading. An upstream change adding `custom` to `VALID_PROVIDERS` would remove the need for `extraArgs`. That change isn't needed for the MVP.
- **Docs vs code on Ollama context.** As noted in section 3, the docs say the OpenAI-compatible API can't set the context, but the code sends `options.num_ctx`. The acceptance run settles which one holds.
