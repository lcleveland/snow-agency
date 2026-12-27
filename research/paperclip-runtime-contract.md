# Paperclip runtime contract

What a Paperclip server needs from its host to run as a long-lived system service. Written for designing a `services.paperclip` NixOS module.

Ticket: lcleveland/snow-agency#2 (map: #1).

## Sources

All claims come from the `paperclipai/paperclip` repo at `main` commit
[`002f41d`](https://github.com/paperclipai/paperclip/tree/002f41d01a4f43ea52b208be77ed658030fef7a6) (2026-12-27). The latest release tag is `v2026.1221.0`. Paths below are relative to the repo root. Links use `https://github.com/paperclipai/paperclip/blob/002f41d01a4f43ea52b208be77ed658030fef7a6/<path>`.

Docs pages read (the repo's `docs/` tree is published at https://docs.paperclip.ing):

- `docs/deploy/environment-variables.md`
- `docs/deploy/deployment-modes.md`
- `docs/deploy/database.md`
- `docs/adapters/overview.md`

Code read:

- Config: `server/src/config.ts`, `server/src/config-file.ts`, `server/src/paths.ts`, `server/src/home-paths.ts`, `packages/shared/src/home-paths.ts`, `packages/shared/src/config-schema.ts`, `packages/shared/src/network-bind.ts`
- Startup: `server/src/index.ts`
- Auth: `server/src/auth/better-auth.ts`, `server/src/agent-auth-jwt.ts`, `server/src/board-claim.ts`, `server/src/first-admin-claim.ts`, `server/src/routes/access.ts`
- CLI: `cli/src/index.ts`, `cli/src/commands/{run,onboard,doctor,env,auth-bootstrap-ceo}.ts`, `cli/src/services/service-manager.ts`
- Secrets: `server/src/secrets/local-encrypted-provider.ts`, `server/src/services/decision-signing.ts`, `server/src/services/tool-content-guards.ts`
- Adapters: `server/src/adapters/{registry,builtin-adapter-types}.ts`, `server/src/services/adapter-{settings,registry-config,registry-bootstrap,plugin-store}.ts`, `packages/adapters/*/src/server/execute.ts`, `packages/adapter-utils/src/server-utils.ts`
- Prior art: `Dockerfile`, `scripts/docker-entrypoint.sh`, `docker/docker-compose.yml`, `docker/quadlet/*.container`

I did not run any of this code. Everything here comes from reading it.

## 1. Entrypoints: server vs CLI

There are two ways to start the server.

| Entrypoint | What it does | Fit for a system service |
|---|---|---|
| `node <server>/dist/index.js` (`@paperclipai/server`; `"start": "node dist/index.js"` in `server/package.json`) | Runs `startServer()` when run as the main module (`server/src/index.ts`, `isMainModule`). Reads env vars and an optional config file. Does not need a config file. | **Best fit.** The official Docker image does this: `CMD ["node", "server/dist-runtime/index.mjs"]` (`Dockerfile`). |
| `paperclipai run` (CLI package `paperclipai`, `cli/src/commands/run.ts`) | Creates `$PAPERCLIP_HOME/instances/<id>`, loads `<config dir>/.env`, **exits 1 if there is no config file and stdin is not a TTY** (unless `--yes`, which runs onboard). Then runs `doctor --repair --yes`, then imports `@paperclipai/server` and calls `startServer()`. With authenticated mode and embedded Postgres, it also prints a bootstrap CEO invite. | Workable, but it needs a config file. Its doctor repair step writes `.env` into the config dir. Upstream's own user unit uses it (see below). |

Upstream's generated systemd **user** unit (`renderSystemdUnit` in `cli/src/services/service-manager.ts`):

```ini
[Service]
Type=notify
NotifyAccess=all
KillMode=mixed
ExecStart="<shim>" run --instance "<id>"
Environment="PAPERCLIP_SERVICE_MANAGED=1"
Environment="PAPERCLIP_INSTANCE_ID=<id>"
Environment="PAPERCLIP_HOME=<home>"
WorkingDirectory=%h
Restart=always
RestartSec=5
TimeoutStopSec=300
```

- `PAPERCLIP_SERVICE_MANAGED=1` skips the CLI's "already running under a service manager" guard (`assertForegroundRunAllowed`).
- **sd_notify:** the server sends `READY=1` and `STOPPING=1` by **exec'ing the `systemd-notify` binary** (`server/src/services/systemd-notify.ts`, called at `server/src/index.ts` ~L2323 and ~L2422). If you use `Type=notify`, you must put `systemd` on the service `PATH` and keep `NotifyAccess=all`. Otherwise the unit never becomes ready. `Type=simple` avoids this.
- **Shutdown:** SIGTERM/SIGINT drain runs and close DB pools. Upstream uses `TimeoutStopSec=300`, and compose uses `stop_grace_period: 90s` ("shared 30s adapter-settlement window and final cleanup").
- **Orphans:** agent runs leave orphaned descendants behind (git, CLIs, sh). The Docker image needs `tini` to reap them (`Dockerfile` comment, "~79/h measured"). Under systemd, the service manager reaps them. `KillMode=mixed` plus a `TasksMax` backstop matches upstream (compose uses `pids_limit: 2048`).

## 2. Configuration sources and precedence

### Config file

- Path resolution (`server/src/paths.ts` `resolvePaperclipConfigPath`): `$PAPERCLIP_CONFIG` first. Otherwise the server walks up from **cwd** looking for `.paperclip/config.json`. Otherwise it uses `$PAPERCLIP_HOME/instances/$PAPERCLIP_INSTANCE_ID/config.json`.
  - Set `PAPERCLIP_CONFIG` explicitly, or pick a `WorkingDirectory` with no `.paperclip/` in any ancestor.
- The config file is **optional for the server**. A missing file returns `null`, and schema defaults apply (`server/src/config-file.ts`). An invalid file throws at startup.
- Schema (`packages/shared/src/config-schema.ts`): JSON with the required top-level keys `$meta` (`{version: 1, updatedAt, source: "onboard"|"configure"|"doctor"}`), `database`, `logging` (`mode: "file"|"cloud"` is required), `server`, and `telemetry`. The keys `auth`, `storage`, `secrets`, `llm`, and `updates` are optional. Unknown keys are kept, with a warning.
- Validation rules: `local_trusted` requires `exposure=private` and `bind=loopback`. `authenticated` with `public` requires `auth.baseUrlMode=explicit` and `auth.publicBaseUrl`. `bind=tailnet` is not allowed with public.
- **Schema defaults hardcode `~/.paperclip/instances/default/...` paths.** This covers `database.embeddedPostgresDataDir`, `backup.dir`, `logging.logDir`, `storage.localDisk.baseDir`, and `secrets.localEncrypted.keyFilePath`. These literal defaults apply only when a config file exists but omits those keys. Without a config file, the server uses the `PAPERCLIP_HOME`-aware resolvers in section 3. A generated config should set these paths explicitly or leave them out of every section.

### `.env` files (dotenv, never override real env)

At import of `server/src/config.ts`, the server loads `<dir of config path>/.env` and then `<cwd>/.env`. Both use `override: false`. A systemd `Environment=` value always wins. The CLI's doctor writes `PAPERCLIP_AGENT_JWT_SECRET` into `<config dir>/.env` (`cli/src/config/env.ts` `ensureAgentJwtSecret`).

### Precedence

**Env var > config file > built-in default**, per key (`server/src/config.ts` `loadConfig`). `PAPERCLIP_DEPLOYMENT_MODE` uses the same order (`resolveDeploymentMode`).

## 3. Environment variables a module should own

Defaults come from `server/src/config.ts` unless noted.

### Core

| Var | Default | Notes |
|---|---|---|
| `PAPERCLIP_HOME` | `~/.paperclip` | Root of all state (`packages/shared/src/home-paths.ts`). `~` expands against `os.homedir()`. |
| `PAPERCLIP_INSTANCE_ID` | `default` | Must match `^[a-zA-Z0-9_-]+$`. The instance root is `$PAPERCLIP_HOME/instances/<id>`. |
| `PAPERCLIP_CONFIG` | (resolved, see above) | Absolute path to `config.json`. |
| `PAPERCLIP_DEPLOYMENT_MODE` | `local_trusted` | `local_trusted` or `authenticated`. |
| `PAPERCLIP_DEPLOYMENT_EXPOSURE` | `private` | `private` or `public`. Forced to `private` under `local_trusted`. |
| `PAPERCLIP_BIND` | inferred from `HOST` | `loopback`, `lan`, `tailnet`, or `custom`. `local_trusted` requires `loopback` (`packages/shared/src/network-bind.ts`). |
| `PAPERCLIP_BIND_HOST` | – | Required for `custom`. |
| `HOST` | `127.0.0.1` | Legacy. Docker sets `0.0.0.0`. |
| `PAPERCLIP_TAILNET_BIND_HOST` | – | Otherwise `bind=tailnet` runs `tailscale ip -4` (`detectTailnetBindHost`). |
| `PORT` | `3100` | |
| `SERVE_UI` | `true` | Serves the built UI from the server. |
| `NODE_ENV` | – | Docker sets `production`. |

### Database

| Var | Default | Notes |
|---|---|---|
| `DATABASE_URL` | unset, which selects **embedded Postgres** | If set (or `database.connectionString` in the config file), the server uses external Postgres (`server/src/index.ts` ~L582). Must be `postgres://` or `postgresql://`. |
| `DATABASE_MIGRATION_URL` | = `DATABASE_URL` | Separate URL for running migrations. |
| `DATABASE_POOL_MAX` | 25 | See the connection budget below. |
| `DATABASE_DEDICATED_CONNECTION_MAX` | 24 | |
| `DATABASE_PREPARED_STATEMENTS` | unset | `false` for poolers without named statements. |
| `DATABASE_IDLE_TIMEOUT_SECONDS`, `DATABASE_CONNECT_TIMEOUT_SECONDS`, `DATABASE_CONNECT_ATTEMPT_TIMEOUT_MS`, `DATABASE_MAX_LIFETIME_SECONDS`, `DATABASE_APPLICATION_NAME` | see `docs/deploy/database.md` | Optional tuning. |
| `PAPERCLIP_MIGRATION_AUTO_APPLY` | unset | `true` applies pending migrations without asking. |
| `PAPERCLIP_MIGRATION_PROMPT` | unset | `never` refuses to start when migrations are pending. |
| `PAPERCLIP_DB_BACKUP_ENABLED` | `true` | Built-in periodic `pg_dump`-style backups. |
| `PAPERCLIP_DB_BACKUP_INTERVAL_MINUTES` / `_RETENTION_DAYS` / `_DIR` | 60 / 7 / `<instance>/data/backups` | |

- **Connection budget:** with defaults, one server process can open **up to ~90** Postgres connections: pool 25, 11 private, 2 listeners, and up to 52 dedicated lock connections (`docs/deploy/database.md`, "Connection Pool Settings").
  - NixOS `services.postgresql` defaults to `max_connections = 100`. Either raise it or lower `DATABASE_DEDICATED_CONNECTION_MAX` and `DATABASE_POOL_MAX`.
- **Embedded Postgres** needs the bundled `embedded-postgres` binaries. These failed on NixOS in the earlier smoke test (map notes). For external Postgres, set `DATABASE_URL`. A config file with `database.mode=embedded-postgres` does not block this: the URL wins (`index.ts` checks `startupConfig.databaseUrl` first).
- `authenticated` with `public` **refuses** embedded Postgres (`assertCloudDatabaseContract`).

### Auth and URLs (authenticated mode)

| Var | Default | Notes |
|---|---|---|
| `BETTER_AUTH_SECRET` | – | **Required in authenticated mode.** The server throws without it, or without `PAPERCLIP_AGENT_JWT_SECRET` as a fallback (`server/src/auth/better-auth.ts` ~L285). The compose files mark it `:?must be set`. |
| `PAPERCLIP_AGENT_JWT_SECRET` | falls back to `BETTER_AUTH_SECRET` | Signs short-lived agent JWTs (`server/src/agent-auth-jwt.ts`). TTL is set by `PAPERCLIP_AGENT_JWT_TTL_SECONDS` (default 48h). **Needed in local_trusted too.** Local CLI adapters with `supportsLocalAgentJwt` get `PAPERCLIP_API_KEY` only when a JWT secret exists (`server/src/services/heartbeat/runtime-execution.ts` ~L345). The CLI doctor marks it `required` and repairs it by writing it into `.env` (`cli/src/checks/agent-jwt-secret-check.ts`). |
| `PAPERCLIP_PUBLIC_URL` | – | Public origin. Aliases, checked in this order: `PAPERCLIP_AUTH_PUBLIC_BASE_URL`, `BETTER_AUTH_URL`, `BETTER_AUTH_BASE_URL`, then `PAPERCLIP_PUBLIC_URL`, then config `auth.publicBaseUrl`. Its hostname is added to the allowed hostnames automatically. If set, the base-URL mode becomes `explicit`. |
| `PAPERCLIP_AUTH_BASE_URL_MODE` | `auto` (or `explicit` if a public URL is set) | Must be `explicit` for public exposure. |
| `PAPERCLIP_ALLOWED_HOSTNAMES` | `[]` | Comma-separated hostnames for the private-host guard (authenticated with private exposure). |
| `BETTER_AUTH_TRUSTED_ORIGINS` | derived | Extra comma-separated origins (`server/src/index.ts` ~L941). |
| `PAPERCLIP_AUTH_DISABLE_SIGN_UP` | `false` | `true` disables open sign-up. Set it only after the first admin exists. |
| `PAPERCLIP_API_URL` | derived from listen host and port | Kept as-is if set externally. Injected into agent processes. |

### Other secrets (all auto-generated if absent, persisted under the instance root)

| Var | If unset |
|---|---|
| `PAPERCLIP_SECRETS_MASTER_KEY` / `_FILE` | Key file at `<instance>/secrets/master.key`, created with mode 0600 on first use. **The server rejects a key file with any group or other permission bits** (`(mode & 0o077) !== 0`, `server/src/secrets/local-encrypted-provider.ts`). Format: 32 bytes as base64, 64-char hex, or a raw 32-char string. |
| `PAPERCLIP_DECISION_SIGNING_SECRET` | Generated file `<instance>/secrets/decision-signing.key`. The server enforces ownership by the current uid and safe permissions (`server/src/services/decision-signing.ts`). |
| `PAPERCLIP_TOOL_ACTION_SIGNING_SECRET` | Derived from the secrets master key (`server/src/services/tool-content-guards.ts`). Losing the master key invalidates pending approvals. |
| `PAPERCLIP_SECRETS_PROVIDER` / `_STRICT_MODE` | `local_encrypted`. Strict mode defaults to `true` when authenticated. |

**Backup implication:** `<instance>/secrets/` must be backed up together with the database. Company secrets are encrypted with `master.key`.

### Telemetry and phone-home (opt-outs)

- `PAPERCLIP_TELEMETRY_DISABLED=1` or `DO_NOT_TRACK=1` turns telemetry off (`packages/shared/src/telemetry/config.ts`). Config `telemetry.enabled` defaults to `true`. CI-type env vars (`CI`, `GITHUB_ACTIONS`, ...) also turn it off.
- `PAPERCLIP_ANNOUNCEMENTS_ENABLED=false` stops fetching `https://pages.paperclip.ing/announcements/v1/current.json`.
- `PAPERCLIP_LOG_LEVEL` (default `info`). The server logs to stdout with pino (`server/src/middleware/logger.ts`), so journald works.

### Adapter availability (see section 7)

`PAPERCLIP_ADAPTERS` (inline JSON) or `PAPERCLIP_ADAPTERS_FILE` (path to JSON).

## 4. Directories it writes

The **instance root** is `R = $PAPERCLIP_HOME/instances/$PAPERCLIP_INSTANCE_ID`. Almost all state lives under `R`, at paths joined in code:

| Path | Purpose | Source |
|---|---|---|
| `R/config.json`, `R/.env` | Config and dotenv (default location) | `packages/shared/src/home-paths.ts` |
| `R/db/` | Embedded Postgres data (unused with `DATABASE_URL`) | same |
| `R/secrets/master.key`, `R/secrets/decision-signing.key` | Encryption and signing keys | same, `decision-signing.ts` |
| `R/data/storage/` | Uploaded files (`local_disk` storage provider) | same |
| `R/data/backups/` | Periodic DB backups | same |
| `R/data/run-logs/` (`RUN_LOG_BASE_PATH`), `R/data/provider-traces/`, `R/data/workspace-operation-logs/` | Agent run transcripts and logs | `server/src/services/run-log-store.ts` etc. |
| `R/logs/` | Log dir (config `logging.logDir`) | `home-paths.ts` |
| `R/workspaces/<agentId>/` | Default agent working directories | `server/src/home-paths.ts` `resolveDefaultAgentWorkspaceDir` |
| `R/projects/<company>/<project>/<repo>/` | Managed git checkouts | `resolveManagedProjectWorkspaceDir` |
| `R/isolated-workspaces/`, `R/isolated-repository-sources/`, `R/chat-workspaces/`, `R/replaced-repositories/` | Per-task worktrees and sources | `server/src/services/*` |
| `R/companies/<companyId>/codex-home/` | Managed `CODEX_HOME` per company | `packages/adapters/codex-local/src/server/codex-home.ts` |
| `R/skills/`, `R/runtime-context-assets/`, `R/runtime/`, `R/runtime-services/`, `R/runtime-service-logs/`, `R/telemetry/`, `R/import-transfers/`, `R/ai-local-logins/`, ... | Runtime caches and state | grep of `resolvePaperclipInstanceRoot()` joins |

Outside `R`, but still under `$PAPERCLIP_HOME`: `adapter-settings.json` (UI adapter enable/disable state), `adapter-plugins.json` and `adapter-plugins/` (external adapters), `auth.json`, `context.json`, and `mcp/`.

**Hardcoded to `os.homedir()`, not `PAPERCLIP_HOME`. These matter for the service user's `HOME`:**

- `~/.paperclip/plugins/` is the local plugin scan dir (`server/src/services/plugin-loader.ts` `DEFAULT_LOCAL_PLUGIN_DIR`).
- `~/.paperclip/plugin-data/<company>/<plugin>/` is the plugin local-folder default (`server/src/services/plugin-local-folders.ts`).
- `~/.paperclip-worktrees/` is used unless `PAPERCLIP_WORKTREES_DIR` is set (`server/src/services/workspace-instance-cleanup.ts`).
- Adapter CLI homes: `~/.claude` (or `CLAUDE_CONFIG_DIR`), `~/.codex` (or `CODEX_HOME`, used for quota and model listing), `~/.hermes` (or `HERMES_HOME`), `~/.pi/` (the `pi_local` sessions dir is hardcoded), `~/.config/opencode`, plus each CLI's own login and credential files.

**Takeaway:** set `HOME` to a writable state dir. The Docker image sets `HOME=/paperclip` and `PAPERCLIP_HOME=/paperclip`, which puts the instance root at `/paperclip/instances/default`. A NixOS equivalent is `StateDirectory=paperclip` with `HOME=PAPERCLIP_HOME=/var/lib/paperclip`. Nothing needs to be writable outside `HOME` except Postgres.

## 5. Migrations on upgrade

From `server/src/index.ts` `ensureMigrations`, which runs on every start before serving:

- The server inspects the migration journal. It may repair drifted journal entries, then applies pending migrations.
- `promptApplyMigrations` decides whether to apply:
  - `PAPERCLIP_MIGRATION_AUTO_APPLY=true` means apply.
  - `PAPERCLIP_MIGRATION_PROMPT=never` means refuse and exit.
  - Otherwise, **stdin or stdout not a TTY means apply**. Under systemd, migrations apply automatically on start.
- If it refuses, it throws: "Refusing to start against a stale schema. Run pnpm db:migrate or set PAPERCLIP_MIGRATION_AUTO_APPLY=true."
- Migrations go through `DATABASE_MIGRATION_URL` if set. That role needs DDL rights on the database.
- An upgrade is just a package bump plus a restart. Set `PAPERCLIP_MIGRATION_AUTO_APPLY=true` explicitly so behavior does not depend on TTY detection.
- Rolling back to an older package after migrations ran is not supported by any code path I found. Take a backup before upgrading. The built-in backup job or `paperclipai db:backup` can do it.

## 6. Auth bootstrap (first admin)

`local_trusted`: no login. At startup the server ensures a built-in `local-board` principal (`ensureLocalTrustedBoardPrincipal`, `server/src/index.ts` ~L911). The bind must be loopback.

`authenticated` has three code paths that create the first `instance_admin`:

1. **Browser first-admin claim (authenticated with private exposure only).** `POST /api/bootstrap/claim` (`server/src/routes/access.ts` ~L2728) lets **any signed-in session user** become the first instance admin if none exists. The insert takes a table lock and runs once (`server/src/first-admin-claim.ts`). The UI calls this (`ui/src/api/access.ts`).
   - This needs open sign-up, so `PAPERCLIP_AUTH_DISABLE_SIGN_UP` must be unset or `false`.
   - Risk: whoever signs in first wins. Keep the instance unreachable by others until an admin exists.
2. **Bootstrap CEO invite (any authenticated deployment; the only option for public exposure).** `paperclipai auth bootstrap-ceo [--force] [--expires-hours N] [--base-url URL]` (`cli/src/commands/auth-bootstrap-ceo.ts`).
   - It inserts a `bootstrap_ceo` invite (default 72h expiry, maximum 30 days) directly into the DB and prints `<baseUrl>/invite/pcp_bootstrap_<hex>`. Accepting the invite claims first admin (`routes/access.ts` ~L3855).
   - **It requires a config file** (`readConfig` fails with "Run paperclip onboard first" otherwise). It also requires the config to say `deploymentMode: authenticated`: the env override is not consulted here. The DB URL comes from `DATABASE_URL` or the config.
   - With a config file present, the module can wrap this as an operator command, for example `paperclip-bootstrap-admin` running as the service user with the same env.
   - `paperclipai run` prints this invite automatically, but only for authenticated mode with **embedded** Postgres (`shouldGenerateBootstrapInviteAfterStart`).
3. **Board claim when moving from local_trusted to authenticated.** If the only admin is `local-board`, the server makes a one-time challenge at startup and logs `/board-claim/<token>?code=<code>` (`server/src/board-claim.ts`, banner in `server/src/index.ts` ~L2376). A signed-in user opens the URL to take ownership. The token lives in memory and is regenerated on restart. Under systemd, it shows up in journald.

**Secrets checklist for authenticated mode:** you must supply `BETTER_AUTH_SECRET`. Set `PAPERCLIP_AGENT_JWT_SECRET` separately, or let it fall back. `PAPERCLIP_PUBLIC_URL` is needed for public exposure, and recommended in general. The rest auto-generate into `R/secrets/`. Deliver the secrets through `EnvironmentFile=` or `LoadCredential=`. Any key file the server reads must be mode 0600 or 0400 and owned by the service uid.

## 7. `onboard` / `doctor` / `run` in a non-interactive service

| Command | Interactive? | Writes | Service use |
|---|---|---|---|
| `onboard` (`cli/src/commands/onboard.ts`) | Wizard. `--yes` accepts quickstart defaults (trusted local loopback unless `--bind`). It reads many `PAPERCLIP_*`/`DATABASE_URL`/`PORT` env vars as defaults (~L180–L350). | `config.json` and `.env` (agent JWT secret) | Not needed if the module generates `config.json` itself or runs env-only. |
| `doctor [--repair] [--yes]` (`cli/src/commands/doctor.ts`) | Can run non-interactively with `--yes`. | With `--repair`: creates `.env` with `PAPERCLIP_AGENT_JWT_SECRET`, secrets key, storage dir, and log dir. | Optional `ExecStartPre` or manual diagnostic. Checks: config, deployment/auth, agent JWT, secrets, storage, database, LLM, log dir, port, Node runtime. **It needs a config file** (the config check must pass first). |
| `run` | Exits 1 with no config file and no TTY, unless `--yes`. | onboard and doctor side effects | Avoid. Run the server entry directly instead. |
| `env` | No. | none | Prints the deployment env export block. Useful for documentation. |
| `auth bootstrap-ceo` | No. | Invite row in the DB | Operator one-shot (see section 6). |
| `db:backup` | No. | Backup file | Optional timer. |

**Recommended shape** (derived from the above, not stated upstream):

- `ExecStart = node <pkg>/server/dist/index.js` with env vars.
- Generate a minimal `config.json` from Nix and point `PAPERCLIP_CONFIG` at it, so the CLI commands (`doctor`, `auth bootstrap-ceo`, `db:backup`) work against the same instance. Env vars still override it.
- Supply `BETTER_AUTH_SECRET` and `PAPERCLIP_AGENT_JWT_SECRET` through an env file. Do not rely on the doctor writing `.env`.

## 8. Adapters: registry, toggles, binary lookup

### Built-in types

`server/src/adapters/builtin-adapter-types.ts`: `claude_local`, `codex_local`, `gemini_local`, `grok_local`, `kimi_local`, `opencode_local`, `pi_local`, `cursor` (local CLI), `cursor_cloud`, `hermes_local`, `hermes_gateway`, `openclaw_gateway`, `paperclip_runner`, `process`, `http`, and `acpx_local`. `acpx_local` is **retired**: "migrate to claude_local or codex_local with adapterConfig.engine=\"acp\"" (`server/src/adapters/registry.ts`). The internal `headless` type is never listed.

### Operator-managed enable/disable

`PAPERCLIP_ADAPTERS` takes inline JSON, and `PAPERCLIP_ADAPTERS_FILE` takes a path to JSON (`server/src/services/adapter-registry-config.ts`). The schema is an array of entries (`packages/shared/src/validators/adapter-registry.ts`):

```json
[{ "adapterType": "hermes_local", "enabled": true,
   "runtimeImage": "…", "envKeys": ["…"], "allowFqdns": ["…"],
   "probeCommand": ["…"], "defaultEnv": { "K": "V" } }]
```

Only `adapterType` is required. Unknown fields are rejected (strict schema).

- When this env var is set, **every known adapter type not listed, or listed with `enabled: false`, is disabled** (`effectiveDisabledAdapterTypes`, `reconcileAdapterAvailability`).
- Toggling one of these adapters from the UI returns `403 settings_operator_managed`.
- Declaring a type that has no installed adapter **fails startup**.
- **This maps directly to "every official adapter as an off-by-default toggle".** The module emits the list of enabled types.
- Without the env var, the enable/disable state lives in `$PAPERCLIP_HOME/adapter-settings.json` (`{disabledTypes: [...]}`) and can be changed from the UI.

Caveat: "disabled" filters the agent-creation picker and runner selection (`listEnabledServerAdapters`, `agent-runner-selection.ts`). Do not rely on it as a security boundary. The adapter code still ships in the server.

### How each adapter finds its CLI

All local adapters read `adapterConfig.command`. This is a per-agent setting stored in the DB and editable in the UI. If it is empty, the adapter uses a bare default name.

| Type | Default command | Override field | Source |
|---|---|---|---|
| `claude_local` | `claude` | `command` | `packages/adapters/claude-local/src/server/execute.ts` L192 |
| `codex_local` | `codex` | `command` | `codex-local/.../execute.ts` L613 |
| `cursor` | `agent` | `command` | `cursor-local/.../execute.ts` L212 |
| `gemini_local` | `gemini` | `command` | `gemini-local/.../execute.ts` L229 |
| `grok_local` | `grok` | `command` | `grok-local/.../execute.ts` L265 |
| `kimi_local` | `kimi` | `command` | `kimi-local/.../execute.ts` L224 |
| `opencode_local` | `opencode` | `command` | `opencode-local/.../execute.ts` L245. Note that `opencode-ai` is also an npm dependency of `@paperclipai/server`. |
| `pi_local` | `pi` | `command` | `pi-local/.../execute.ts` L247 |
| `hermes_local` | `hermes` | `hermesCommand`, then `command` | `packages/adapters/hermes/src/server/execute.ts` `resolveHermesCommand`. `HERMES_CLI` is in `hermes/src/shared/constants.ts`. |
| `hermes_gateway`, `openclaw_gateway`, `cursor_cloud`, `http` | no host binary (network) | URL in adapterConfig | |
| `process` | arbitrary shell command | adapterConfig | |

Resolution (`packages/adapter-utils/src/server-utils.ts` `resolveCommandPath`, `ensureCommandResolvable`):

- A command containing `/` is used as an absolute path, or resolved against cwd. Otherwise each `PATH` entry is searched. Failure gives `Command not found in PATH: "<cmd>"`.
- The child env is `{ ...process.env, ...agentEnv }`, so **the service's `PATH` is the agent's `PATH`**.
- If `PATH` is empty, a fallback applies: `/usr/local/bin:/opt/homebrew/bin:/usr/local/sbin:/usr/bin:/bin:/usr/sbin:/sbin` (`defaultPathForPlatform`). That is useless on NixOS, so always set `PATH`.
- Auto-install: `getRuntimeCommandSpec` in `server/src/adapters/registry.ts` includes an `npm install` fallback (`buildSandboxNpmInstallCommand`) for claude, codex, gemini, kimi, opencode, and pi. It only applies when the command is the bare default name. It is used for **sandbox/remote execution targets**. I found no host-local auto-install path.

**Module implication:** for each enabled adapter, add its CLI package to the service `path`. The bare default names then resolve with no per-agent config. Absolute store paths in `adapterConfig.command` would break on every upgrade.

Other host tools the adapters call: `git` (workspaces), `bwrap` (only when `filesystemScope` or `networkScope` sandboxing is configured on `claude_local` or `codex_local`; override with `filesystemSandboxCommand`), `ssh` (SSH execution targets), `tailscale` (only for `bind=tailnet` without `PAPERCLIP_TAILNET_BIND_HOST`), and `systemd-notify` (only for `Type=notify`).

## 9. Minimal unit sketch (for discussion, not tested)

```ini
[Service]
User=paperclip
StateDirectory=paperclip
WorkingDirectory=/var/lib/paperclip
Environment=HOME=/var/lib/paperclip PAPERCLIP_HOME=/var/lib/paperclip PAPERCLIP_INSTANCE_ID=default
Environment=PAPERCLIP_CONFIG=/var/lib/paperclip/instances/default/config.json   # or a store path
Environment=NODE_ENV=production PORT=3100 SERVE_UI=true PAPERCLIP_MIGRATION_AUTO_APPLY=true
Environment=PAPERCLIP_DEPLOYMENT_MODE=local_trusted PAPERCLIP_BIND=loopback
Environment=DATABASE_URL=postgresql:///paperclip?host=/run/postgresql
Environment=PAPERCLIP_ADAPTERS_FILE=/nix/store/...-adapters.json
Environment=PAPERCLIP_TELEMETRY_DISABLED=1
EnvironmentFile=/run/secrets/paperclip.env   # BETTER_AUTH_SECRET, PAPERCLIP_AGENT_JWT_SECRET
ExecStart=${node}/bin/node ${paperclip}/lib/node_modules/@paperclipai/server/dist/index.js
Type=simple
KillMode=mixed
TimeoutStopSec=300
Restart=always
RestartSec=5
```

Unverified: whether postgres.js accepts the `host=/run/postgresql` socket form. If it does not, use `postgres://paperclip@localhost/paperclip` with peer/trust auth on TCP.

## Open questions and things not checked

- I read `main` @ `002f41d`, not the `v2026.1221.0` tag. Variable names may differ slightly at the pinned release. Re-check `server/src/config.ts` at the pinned tag when packaging.
- How the published npm `paperclipai` / `@paperclipai/server` tarballs lay out `dist/`. Docker uses `server/dist-runtime/index.mjs` from a monorepo build. This belongs to the packaging ticket.
- Whether disabling an adapter through `PAPERCLIP_ADAPTERS` stops **existing** agents of that type from running, or only hides the type from creation.
- Whether `authenticated` with private exposure on a non-loopback bind is usable without `PAPERCLIP_PUBLIC_URL`. The `auto` base-URL mode suggests yes. Not tested.
