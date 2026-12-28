# Hermes

`adapters.hermes_local.enable = true` puts `hermes` (hermes-agent `minimal`, from the flake input) on the unit
`PATH`. The module writes no Hermes `config.yaml`; model and provider are per-agent adapterConfig, keys come from
`environmentFiles`.

Package notes:

- Minimum hermes-agent tag `v2026.7.1` if you follow your own input; calendar tags `v2026.*` are older than
  `v0.21.6` … `v1.1.1`. See the [README](../README.md#following-hermes-agent).
- `hermes --version` prints `v0.0.0`. The tag in `flake.lock` is the real version.
- The `minimal` closure is about 1.7 GiB and mostly builds locally (no binary cache).

## State

- One shared home for all agents: `HOME=/var/lib/paperclip`, `HERMES_HOME=/var/lib/paperclip/.hermes`. They must
  match (Paperclip reads `~/.hermes/config.yaml` to detect models).
- **Never share upstream `services.hermes-agent`'s state dir** with this instance.
- A per-agent `HERMES_HOME` (adapterConfig `env`) is possible but advanced: model detection still reads the shared
  home.
- **`$HERMES_HOME/.env` is loaded with override and silently wins** over the unit environment and adapterConfig
  `env`. Keep it empty unless you mean it.
- OAuth providers (`nous`, `openai-codex`) need a one-time device login as the service user:
  `sudo -u paperclip -H hermes login`. The home stays writable for token refresh.
- Disable lazy installs. Create `/var/lib/paperclip/.hermes/config.yaml` (owned by `paperclip`) with:

  ```yaml
  security:
    allow_lazy_installs: false
  ```

## Provider check without a TTY

Hermes exits 1 without a TTY until a provider is configured. Since the module writes no `config.yaml`, set
`OPENAI_BASE_URL` to the same URL as `--base-url`. This only passes the check; `extraArgs` select the endpoint.

- Preferred: per agent, `"env": { "OPENAI_BASE_URL": "…" }` next to `extraArgs` (as below).
- Service-wide: `environment` or a line in an `environmentFiles` file.

`-q` on a real TTY starts interactive mode. The adapter runs without a TTY, so that is fine.

## Local endpoint (Ollama, keyless)

Per-agent adapterConfig:

<!-- eval: hermes-local-json -->
```json
{
  "model": "qwen3.6:35b",
  "quiet": true,
  "env": { "OPENAI_BASE_URL": "http://127.0.0.1:11434/v1" },
  "extraArgs": ["--provider", "custom", "--base-url", "http://127.0.0.1:11434/v1"]
}
```

- `"quiet": true` (`-Q`) is required: without it the adapter cannot capture the session id, so `--resume` never works.
- The adapterConfig `provider` field cannot select `custom` (it is dropped silently). `extraArgs` come last, and the
  last `--provider` wins.
- Alternative: `extraArgs: ["--provider", "custom"]` plus `env.CUSTOM_BASE_URL`. `OPENAI_BASE_URL` alone does not
  select the endpoint.
- Keyless endpoints need no key.

**Keyed endpoint:** put both in an `environmentFiles` file, with `OPENAI_BASE_URL` exactly equal to the endpoint URL
in `--base-url`. Never pass `--api-key` (it shows in `ps`).

```sh
OPENAI_API_KEY=sk-...
OPENAI_BASE_URL=https://llm.example.com/v1
```

**Model requirements:** OpenAI-style `tool_calls`, and at least 64,000 tokens of context (Hermes refuses to start
below that). vLLM and llama.cpp need their tool-parser flags.

**Context size (Ollama):** Hermes computes `num_ctx` but sends it as `options` to Ollama's OpenAI-compatible `/v1`
endpoint, which ignores it. Ollama then serves its own default (observed: 32K), below Hermes's 64K floor. Raise it
with `OLLAMA_CONTEXT_LENGTH` (example below; affects every model) or pin one model with a derived model:

```sh
printf 'FROM qwen3.6:35b\nPARAMETER num_ctx 65536\n' > Modelfile
ollama create qwen3.6:35b-64k -f Modelfile
```

`services.ollama` is yours to configure; the module never touches it. Example:

<!-- eval: ollama -->
```nix
{ pkgs, ... }:
{
  services.ollama = {
    enable = true;
    package = pkgs.ollama;               # or ollama-cuda / ollama-rocm / ollama-vulkan
    loadModels = [ "qwen3.6:35b" ];
    environmentVariables = {
      OLLAMA_CONTEXT_LENGTH = "65536";   # Hermes floor is 64000
      OLLAMA_KEEP_ALIVE = "24h";
    };
  };
  services.paperclip.adapters.hermes_local.enable = true;
}
```

## Write confinement

Hermes adapters run with `--yolo`, so the agent can write anywhere the unit can. Pair it with:

- `HERMES_WRITE_SAFE_ROOT`: confines `write_file` and `patch` (not the terminal tool);
- no `ReadWritePaths` beyond what agents need.

<!-- eval: hermes-env -->
```nix
{
  services.paperclip.environment = {
    HERMES_WRITE_SAFE_ROOT = "/var/lib/paperclip/instances/default/workspaces";
    OPENAI_BASE_URL = "http://127.0.0.1:11434/v1"; # service-wide alternative to per-agent env
  };
}
```

Agent workspaces live in `instances/default/workspaces/<agent>`, project checkouts in `instances/default/projects/`.

## `hermes_gateway`

Run upstream's `services.hermes-agent` (its own module and state) and enable `adapters.hermes_gateway`. It has no
other options. Per agent, set `apiBaseUrl` (e.g. `http://127.0.0.1:8642`) and `apiKey` (Hermes `API_SERVER_KEY`)
in adapterConfig; there is no env fallback.

## Expected cosmetic warnings

- `No LLM API keys found` at startup with a keyless local endpoint.
- `provider=auto` in run logs even when `extraArgs` select `custom`.
