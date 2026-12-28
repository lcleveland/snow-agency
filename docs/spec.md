# snow-agency MVP implementation spec

Status: locked for the MVP. This file compiles decisions from the closed tickets of the map ([#1](https://github.com/lcleveland/snow-agency/issues/1)). It makes no new decisions. Gaps found while compiling were decided in [Spec gaps found while compiling](https://github.com/lcleveland/snow-agency/issues/22).

Source tickets (cited below by short name):

| Short name | Ticket |
|---|---|
| Runtime contract | [Paperclip runtime contract (#2)](https://github.com/lcleveland/snow-agency/issues/2) |
| Adapter CLIs | [Official adapter CLIs on Nix (#3)](https://github.com/lcleveland/snow-agency/issues/3) |
| Packaging | [Packaging strategy for Paperclip (#4)](https://github.com/lcleveland/snow-agency/issues/4), revised by Service user |
| Database | [Database provisioning (#5)](https://github.com/lcleveland/snow-agency/issues/5) |
| Service user | [Service user and credentials model (#6)](https://github.com/lcleveland/snow-agency/issues/6) |
| Hermes wiring | [Hermes wiring (#7)](https://github.com/lcleveland/snow-agency/issues/7) |
| Engines | [Adapter engines and vendored binaries (#8)](https://github.com/lcleveland/snow-agency/issues/8) |
| Hermes local | [Hermes with a local model endpoint (#9)](https://github.com/lcleveland/snow-agency/issues/9) |
| Isolation | [Agent run isolation for MVP (#10)](https://github.com/lcleveland/snow-agency/issues/10) |
| Flake | [Flake outputs, grok/kimi packaging and update automation (#11)](https://github.com/lcleveland/snow-agency/issues/11) |

Where tickets conflict, the later resolution wins. Packaging was revised by Service user, which adopted pruning and shims and dropped `CLAUDE_CODE_EXECUTABLE` on the unit.

## Overview and destination

Sources: [map #1](https://github.com/lcleveland/snow-agency/issues/1).

- A public flake exporting a Paperclip package and a `services.paperclip` NixOS module.
- Runs Paperclip (`paperclipai/paperclip`, Node 24) as a system service in `authenticated` (default, admin provisioned automatically) or `local_trusted` mode.
- Every supported official adapter is an off-by-default toggle. `hermes_local` is proven end to end on a local model.
- Verification is manual (the checklist below). No VM tests.
- Platform: `x86_64-linux` only.

## Flake outputs and consumption

Sources: [Flake (#11)](https://github.com/lcleveland/snow-agency/issues/11).

Repo layout: `flake.nix`, `nix/package.nix`, `nix/package.json`, `nix/package-lock.json`, `nix/module.nix`, `update.sh`.

Inputs:

- `nixpkgs`: `github:NixOS/nixpkgs/nixos-unstable` (needs node ≥ 24.11). It only affects this flake's own `packages`; consumers follow their own. ([Spec gaps found while compiling](https://github.com/lcleveland/snow-agency/issues/22))
- `hermes-agent` = `github:NousResearch/hermes-agent/<release tag>` with `inputs.nixpkgs.follows = "nixpkgs"` (kept). Pinned to release tags only. Minimum tag: `v2026.7.1`, the first with `packages.<system>.minimal`. Calendar tags `v2026.*` predate `v0.21.6`…`v1.1.1` despite sorting higher. ([Hermes integration (#18)](https://github.com/lcleveland/snow-agency/issues/18))

Outputs (nothing else; no devShell, checks or formatter for the MVP):

| Output | Value |
|---|---|
| `packages.x86_64-linux.paperclip`, `.default` | `nix/package.nix`, built from nixpkgs imported with `config.allowUnfreePredicate = p: lib.getName p == "paperclip"` so `nix build` and `nix flake check` work |
| `overlays.default` | `final: _: { paperclip = final.callPackage ./nix/package.nix {}; }` |
| `nixosModules.paperclip`, `.default` | `nix/module.nix`, applied with the patchelf-fixed Hermes `minimal` (see [Hermes](#hermes)) |

Consumption rules:

- The module's `package` default is `pkgs.callPackage ./nix/package.nix {}` (consumer's pkgs), not `self.packages`. The module does not add the overlay. The consumer's unfree policy therefore applies.
- The README shows `nixpkgs.config.allowUnfreePredicate` admitting `"paperclip"` (plus `"claude-code"` and `"cursor-cli"` if those adapters are enabled).
- Consumers may set `hermes-agent.inputs.nixpkgs.follows`. They should follow `hermes-agent` only at or above the documented minimum tag.
- No binary cache.

## Package

Sources: [Packaging (#4)](https://github.com/lcleveland/snow-agency/issues/4), revised by [Service user (#6)](https://github.com/lcleveland/snow-agency/issues/6); [Engines (#8)](https://github.com/lcleveland/snow-agency/issues/8); [Flake (#11)](https://github.com/lcleveland/snow-agency/issues/11). Reference: [prototype `fod.nix`](https://github.com/lcleveland/snow-agency/blob/prototype/packaging/pkgs/paperclip/fod.nix).

Two derivations in `nix/package.nix`: a fixed-output `node_modules` (FOD) and a thin wrapper derivation.

FOD (`paperclip-node-modules`):

- `src`: `nix/package.json` (a wrapper depending on `paperclipai@<ver>`) and the committed `nix/package-lock.json`.
- npm: a hash-pinned npm tarball (`fetchurl`), run on `pkgs.nodejs_24` from the consumer's nixpkgs. Node may drift with the consumer; npm cannot. Drift shows as a loud hash mismatch.
- Build: `npm install --ignore-scripts --no-audit --no-fund --no-save` against the lockfile, `HOME=$TMPDIR`, `npm_config_cache=$TMPDIR/cache`; remove `node_modules/.package-lock.json`. `npm ci` / `buildNpmPackage` is not used: it rejects the published release (bundled `@agentclientprotocol/sdk` 1.4.0 vs declared `^1.9.0`).
- Prune (before the output is hashed), every copy, top level and nested under `@paperclipai/server/node_modules`:
  - `@anthropic-ai/claude-agent-sdk-linux-x64/claude`
  - `@openai/codex-linux-x64/vendor/`
  - `@github/copilot-linux-x64/copilot`
  - `opencode-linux-x64*/bin/opencode`
  - `paperclip-runnerd` is **kept** (dropping it is out of scope).
- Shims: replace `node_modules/.bin/claude-agent-acp` and `node_modules/.bin/codex-acp` with `#!/bin/sh` scripts. No store references (the output stays a valid FOD). Each shim:
  - resolves the CLI with `command -v claude` / `command -v codex`;
  - if missing, prints a clear error to stderr and exits 127;
  - exports `CLAUDE_CODE_EXECUTABLE` / `CODEX_PATH` to that path;
  - `exec node <path relative to the shim>/@agentclientprotocol/<pkg>/dist/index.js "$@"` (`node` comes from the service `PATH`).
- `dontPatchShebangs = true; dontFixup = true;`
- Output: `$out/node_modules` (Node resolves deps from the realpath, so the directory must be named `node_modules`).
- `outputHashMode = "recursive"`, `outputHashAlgo = "sha256"`, one hash (x86_64-linux).

Wrapper derivation (`paperclip`):

- `version` from `nix/package.json` via `lib.importJSON`.
- `$out/lib/paperclip/node_modules` → symlink to the FOD.
- `$out/bin/paperclip-server` → `node …/@paperclipai/server/dist/index.js`; `$out/bin/paperclipai` → `node …/paperclipai/dist/index.js` (as in the prototype).
- `passthru.deps` = the FOD.
- `meta.license = [ lib.licenses.mit lib.licenses.unfree ]` (the JS Claude Agent SDK stays proprietary). Consumers need `allowUnfree` or a predicate.
- `meta.platforms = [ "x86_64-linux" ]`.

## update.sh behavior

Sources: [Packaging (#4)](https://github.com/lcleveland/snow-agency/issues/4), [Service user (#6)](https://github.com/lcleveland/snow-agency/issues/6), [Hermes wiring (#7)](https://github.com/lcleveland/snow-agency/issues/7), [Flake (#11)](https://github.com/lcleveland/snow-agency/issues/11).

`./update.sh <version>`:

1. Refuse `beta`, `canary` and `nightly` versions.
2. Set the `paperclipai` dependency in `nix/package.json` to `<version>`.
3. Regenerate `nix/package-lock.json` with a real `npm install --ignore-scripts` using the pinned npm (not `--package-lock-only`, which yields extraneous and `resolved`-less entries).
4. Set the FOD hash to `lib.fakeHash`, build, take the hash from the mismatch, write it back. The prune and shims are part of the FOD, so they are applied before hashing.
5. Rebuild with `--check` (reproducibility).
6. Fail if any ELF with a `/lib64/ld-linux*` interpreter, or any `codex` binary, remains under `@anthropic-ai`, `@openai`, `@github` or `opencode-linux-*`.
7. Print bundled-vs-nixpkgs version pairs: the Claude Agent SDK's `claudeCodeVersion` vs nixpkgs `claude-code`, bundled `@openai/codex` vs nixpkgs `codex`.
8. Grep the pinned Hermes source for `HERMES_EPHEMERAL_SYSTEM_PROMPT`; fail if absent. Bumping Paperclip means bumping the `hermes-agent` tag too.

Post-MVP (out of scope): a scheduled job that opens an issue on a new stable release.

## Module options

Sources: [Service user (#6)](https://github.com/lcleveland/snow-agency/issues/6), [Database (#5)](https://github.com/lcleveland/snow-agency/issues/5), [Hermes wiring (#7)](https://github.com/lcleveland/snow-agency/issues/7), [Flake (#11)](https://github.com/lcleveland/snow-agency/issues/11).

All under `services.paperclip`. File options take absolute path strings outside the store (never a Nix path literal, which would copy the secret into the store).

| Option | Type | Default | Description |
|---|---|---|---|
| `enable` | bool | `false` | Run the service. |
| `package` | package | `pkgs.callPackage ./nix/package.nix {}` | Paperclip package, built with the consumer's pkgs. Must expose `passthru.deps` and `passthru.nodejs`. |
| `host` | str | `"127.0.0.1"` | Listen address. `HOST`; `PAPERCLIP_BIND` is derived from it (`loopback`, `lan` for `0.0.0.0`/`::`, else `custom`). Upstream binds IPv4 only: `::1` binds 127.0.0.1, `::` binds 0.0.0.0. ([#15](https://github.com/lcleveland/snow-agency/issues/15)) |
| `port` | port | `3100` | `PORT`. |
| `deploymentMode` | enum `local_trusted`, `authenticated` | `"authenticated"` | `PAPERCLIP_DEPLOYMENT_MODE`. No `publicUrl` is derived: on loopback the auth base URL comes from the request. ([#25](https://github.com/lcleveland/snow-agency/issues/25)) |
| `exposure` | enum `private`, `public` | `"private"` | `PAPERCLIP_DEPLOYMENT_EXPOSURE`. |
| `publicUrl` | null or str | `null` | `PAPERCLIP_PUBLIC_URL`. Required for `public`. |
| `auth.secretFile` | null or path | `null` | File holding `BETTER_AUTH_SECRET` (LoadCredential). |
| `auth.agentJwtSecretFile` | null or path | `null` | File holding `PAPERCLIP_AGENT_JWT_SECRET` (LoadCredential). When `null`, a secret is generated once into `/var/lib/paperclip/instances/default/secrets/` (mode 0600) and reused. |
| `auth.disableSignUp` | bool | `true` | `PAPERCLIP_AUTH_DISABLE_SIGN_UP`. The admin is provisioned, so sign-up stays off. ([#25](https://github.com/lcleveland/snow-agency/issues/25)) |
| `auth.admin.email` | str | `"admin@paperclip.local"` | Admin that `paperclip-admin.service` creates and makes instance admin (authenticated mode). |
| `auth.admin.name` | null or str | `null` | Display name; `null` means the email. |
| `auth.admin.passwordFile` | null or path | `null` | Initial admin password (LoadCredential `admin-password`), used only at creation. Not under `/nix/store`. When `null`, generated into `/var/lib/paperclip/instances/default/secrets/admin-password` (0600, `O_EXCL`, reused). |
| `environmentFiles` | list of path | `[]` | systemd `EnvironmentFile=`s. Provider keys go here. |
| `environment` | attrs of str | module defaults via `mkDefault` | Generic env passthrough, e.g. `PAPERCLIP_DB_BACKUP_ENABLED = "false"`, `HERMES_WRITE_SAFE_ROOT`. |
| `database.createLocally` | bool | `true` | Provision a local PostgreSQL DB with peer auth. |
| `database.name` | str | `"paperclip"` | Local DB name. Must equal `database.user` in local mode (asserted; nixpkgs `ensureDBOwnership` only grants a database named after the role). Unused in external mode. ([#16](https://github.com/lcleveland/snow-agency/issues/16)) |
| `database.user` | str | `"paperclip"` | Local DB role. Must equal the system user. |
| `database.urlFile` | null or path | `null` | External mode: file holding `DATABASE_URL` (LoadCredential). No plain `url` option. |
| `adapters.<type>.enable` | bool | `false` | Add `<type>` to the adapter allowlist (and its CLI to `PATH`). |
| `adapters.<type>.package` | null or package | see [Adapter toggles](#adapter-toggles) | CLI put on the unit `PATH`. Only on types with a CLI. |

`environment` module defaults (`mkDefault`): `DATABASE_POOL_MAX = "10"`, `DATABASE_DEDICATED_CONNECTION_MAX = "8"`.

There is no option for `master.key`, `config.json`, `workspaceDir`, the system user name, or the Hermes `config.yaml`.

`hermes_gateway` has no options beyond `enable`. Its `apiBaseUrl` (e.g. `http://127.0.0.1:8642`) and `apiKey` (Hermes `API_SERVER_KEY`) are per-agent adapterConfig stored in the DB. The adapter has no env fallback, and the server ignores the adapters-file `defaultEnv`, so they are documented as per-agent settings only. ([Spec gaps found while compiling](https://github.com/lcleveland/snow-agency/issues/22))

## systemd unit

Sources: [Service user (#6)](https://github.com/lcleveland/snow-agency/issues/6), [Runtime contract (#2)](https://github.com/lcleveland/snow-agency/issues/2), [Database (#5)](https://github.com/lcleveland/snow-agency/issues/5), [Isolation (#10)](https://github.com/lcleveland/snow-agency/issues/10).

User and state:

- System user and group `paperclip` (also the local DB role).
- `StateDirectory=paperclip`, `StateDirectoryMode=0700`, `UMask=0077`, `WorkingDirectory=/var/lib/paperclip`.
- The server generates `instances/default/secrets/master.key` itself.
- No `config.json`; `PAPERCLIP_CONFIG` is not set (a missing config is treated as null by the server).

Environment (fixed by the module unless noted):

| Var | Value |
|---|---|
| `HOME`, `PAPERCLIP_HOME` | `/var/lib/paperclip` |
| `PAPERCLIP_INSTANCE_ID` | `default` |
| `PAPERCLIP_DEPLOYMENT_MODE` | `deploymentMode` |
| `PAPERCLIP_DEPLOYMENT_EXPOSURE` | `exposure` |
| `HOST`, `PAPERCLIP_BIND` | from `host` (`loopback` for a loopback address). Check the non-loopback mapping against `network-bind` at the pinned version. |
| `PORT` | `port` |
| `PAPERCLIP_PUBLIC_URL` | `publicUrl`, if set |
| `PAPERCLIP_AUTH_DISABLE_SIGN_UP` | `auth.disableSignUp` |
| `PAPERCLIP_MIGRATION_AUTO_APPLY` | `true` |
| `DATABASE_URL` | local: `postgres:///<name>`; external: exported by the wrapper from the credential |
| `PGHOST`, `PGUSER` | local only: `/run/postgresql`, `<user>` (the bundled postgres.js reads the socket from `PGHOST`; [#16](https://github.com/lcleveland/snow-agency/issues/16)) |
| `PAPERCLIP_PG_DUMP_PATH` | local: `${config.services.postgresql.package}/bin/pg_dump`. External: `lib.mkDefault "${pkgs.postgresql_19 or pkgs.postgresql}/bin/pg_dump"` (newest major when the consumer's nixpkgs has it, else the default; [#16](https://github.com/lcleveland/snow-agency/issues/16)) (a newer pg_dump dumps older servers; override via `environment`; backup-lib falls back to its JS dumper on failure). ([Spec gaps found while compiling](https://github.com/lcleveland/snow-agency/issues/22)) |
| `PAPERCLIP_ADAPTERS_FILE` | store path of the generated adapters JSON (always set) |
| `HERMES_HOME` | `/var/lib/paperclip/.hermes` (see [Hermes](#hermes)) |
| `DATABASE_POOL_MAX`, `DATABASE_DEDICATED_CONNECTION_MAX` | `10`, `8` via `environment` (`mkDefault`) |
| everything in `environment` | as given |

`PATH` (`systemd.services.paperclip.path`): NixOS default service path (includes `systemd` for `systemd-notify`), the Node used by the package (the ACP shims `exec node`), `pkgs.git` (always; workspace services call git, as nixpkgs gitea does), `pkgs.python3Minimal` (always; browser sign-in for the claude, codex and grok CLIs spawns a stdlib-only Python PTY bridge, [#26](https://github.com/lcleveland/snow-agency/issues/27)), and the `package` of each enabled adapter. ([Spec gaps found while compiling](https://github.com/lcleveland/snow-agency/issues/22))

`ExecStart`: a `writeShellScript` that exports each present credential from `$CREDENTIALS_DIRECTORY`, then `exec node <package.deps>/node_modules/@paperclipai/server/dist/index.js` (the FOD path, as `bin/paperclip-server` uses; through the `lib/paperclip/node_modules` symlink the server's main-module guard fails and it exits 0 without starting) ([#15](https://github.com/lcleveland/snow-agency/issues/15)):

| Credential (`LoadCredential=`) | Source option | Exported as |
|---|---|---|
| `database-url` | `database.urlFile` | `DATABASE_URL` |
| `auth-secret` | `auth.secretFile` | `BETTER_AUTH_SECRET` |
| `agent-jwt-secret` | `auth.agentJwtSecretFile` (else the generated file in `secrets/`) | `PAPERCLIP_AGENT_JWT_SECRET` |

`EnvironmentFile=` each entry of `environmentFiles`.

Service settings:

- `Type=notify`, `NotifyAccess=all` (readiness via `execFile("systemd-notify", ["--ready"])`).
- `Restart=on-failure`, `KillMode=mixed`, `TimeoutStopSec=300`, `TasksMax=2048`.
- `after` + `wants` `network-online.target`. Local DB: also `requires` + `after` `postgresql.target`.

Hardening **on**: `ProtectSystem=strict`, `ProtectHome=true`, `PrivateTmp=true`, `PrivateDevices=true`, `NoNewPrivileges=true`, `CapabilityBoundingSet=` (empty), `AmbientCapabilities=` (empty), `ProtectKernelTunables`, `ProtectKernelModules`, `ProtectKernelLogs`, `ProtectControlGroups`, `ProtectClock`, `RestrictSUIDSGID`, `LockPersonality`, `RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK`.

Hardening **off** (deliberately unset): `MemoryDenyWriteExecute` (V8 JIT), `SystemCallFilter`, `RestrictNamespaces`, `PrivateUsers` (agent sandboxes need namespaces).

Writes outside `/var/lib/paperclip` need operator-set `ReadWritePaths` (see [Assertions and warnings](#assertions-and-warnings)).

`paperclip-admin.service` (authenticated mode only; see [Credentials and admin bootstrap](#credentials-and-admin-bootstrap)): `Type=oneshot`, no `RemainAfterExit`, `Before=` and `PartOf=paperclip.service`, `WantedBy=paperclip.service`; the server's `after`/`wants`/`requires`, environment (plus `PAPERCLIP_ADMIN_EMAIL`, `PAPERCLIP_ADMIN_NAME`, and, without `passwordFile`, `PAPERCLIP_ADMIN_PASSWORD_FILE` + `PAPERCLIP_ADMIN_PASSWORD_GENERATE=1`), `EnvironmentFile`, user, state dir and hardening. `LoadCredential`: the server's plus `admin-password` when `auth.admin.passwordFile` is set. `ExecStart`: the same credential exports as the server's wrapper, then `node nix/provision-admin.mjs <package.deps>/node_modules/@paperclipai/server/dist`.

## Database

Sources: [Database (#5)](https://github.com/lcleveland/snow-agency/issues/5), [Runtime contract (#2)](https://github.com/lcleveland/snow-agency/issues/2).

Local mode (`database.createLocally = true`, default):

- `services.postgresql.enable = true`; `ensureDatabases = [ name ]`; `ensureUsers = [{ name = user; ensureDBOwnership = true; }]`.
- Peer auth over `/run/postgresql`, no password. `DATABASE_URL = postgres:///<name>` with `PGHOST=/run/postgresql` and `PGUSER=<user>`. The form `postgres://<user>@/<name>?host=…` crashes the server (Node's URL parser rejects userinfo with an empty host, and postgres.js ignores `?host=`). pg_dump (libpq) inherits the same env. ([#16](https://github.com/lcleveland/snow-agency/issues/16))
- The module never sets `services.postgresql.package`. It asserts PG ≥ 15 (migrations use `NULLS NOT DISTINCT`) and never forces a major version on an existing cluster.
- `max_connections` is not touched.

External mode (`createLocally = false`):

- `database.urlFile` is required (asserted), loaded via `LoadCredential`, exported as `DATABASE_URL` by the wrapper.
- No PostgreSQL ordering dependency is added.

Both modes:

- `PAPERCLIP_MIGRATION_AUTO_APPLY=true`; migrations run on every start and cannot be reversed.
- `pg_trgm` and `fuzzystrmatch` are created by the migrations (trusted contrib; the DB owner can create them).
- Pool: `DATABASE_POOL_MAX=10`, `DATABASE_DEDICATED_CONNECTION_MAX=8` (`mkDefault`; upstream's default worst case is ~90 connections).
- Built-in backup stays at upstream defaults (on, hourly, 7 days) in `instances/default/data/backups/` under the StateDirectory. Disable with `environment.PAPERCLIP_DB_BACKUP_ENABLED = "false"`.
- Embedded Postgres is never used.

## Adapter toggles

Sources: [Service user (#6)](https://github.com/lcleveland/snow-agency/issues/6), [Engines (#8)](https://github.com/lcleveland/snow-agency/issues/8), [Adapter CLIs (#3)](https://github.com/lcleveland/snow-agency/issues/3), [Flake (#11)](https://github.com/lcleveland/snow-agency/issues/11), [Runtime contract (#2)](https://github.com/lcleveland/snow-agency/issues/2).

The module always writes `PAPERCLIP_ADAPTERS_FILE`, a JSON array of `{"adapterType": "<type>", "enabled": true}` for each enabled toggle (`[]` if none). The schema is strict; the key is `adapterType`. Every type not listed is disabled, including no-CLI types (`process`, `http`, `cursor_cloud`, `openclaw_gateway`, …). The UI cannot re-enable them (`403 settings_operator_managed`).

| Toggle (`adapters.<type>`) | Default `package` | Engine | Notes |
|---|---|---|---|
| `claude_local` | `pkgs.claude-code` (unfree) | ACP (default), `cli` fallback | ACP spawns `.bin/claude-agent-acp` shim → `claude` on `PATH` |
| `codex_local` | `pkgs.codex` | ACP (default), `cli` fallback | shim → `codex` on `PATH` |
| `gemini_local` | `pkgs.gemini-cli` | ACP (`gemini --acp`) | nixpkgs lags upstream; override `package` if needed |
| `kimi_local` | `null` | ACP (`kimi acp`) | not packaged; assertion requires the operator's `package` |
| `grok_local` | `null` | CLI | not packaged; assertion; nixpkgs `grok-cli` is a different project |
| `opencode_local` | `pkgs.opencode` | CLI | nixpkgs 2.x vs Paperclip-qualified 1.18.x; override if needed |
| `pi_local` | `pkgs.pi-coding-agent` | CLI | |
| `cursor` | nixpkgs `cursor-cli` (unfree) wrapped to expose `bin/agent` | CLI | adapter default command is `agent`; nixpkgs ships `cursor-agent` |
| `hermes_local` | `inputs.hermes-agent.packages.x86_64-linux.minimal` (patchelf-fixed, see [Hermes](#hermes)) | CLI | see [Hermes](#hermes) |
| `cursor_cloud`, `hermes_gateway`, `openclaw_gateway`, `process`, `http` | (no `package` option) | n/a | enable only adds the type to the list |

Rules:

- No toggle for `paperclip_runner` or copilot (unsupported on NixOS: digest-pinned glibc runner lane; copilot assets are not materialized under `--ignore-scripts`).
- No toggle for the retired `acpx_local` tombstone (it always fails with `acpx_local_retired`). ([Spec gaps found while compiling](https://github.com/lcleveland/snow-agency/issues/22))
- The module never sets `PAPERCLIP_RUNNER_BINARY` (silent fallback to the vendored daemon) and asserts that `environment` sets neither it nor `PAPERCLIP_ADAPTERS`.
- The module cannot change engines. Upstream ACP stays the default; `engine: "cli"` is the documented per-agent fallback. ACP counts as supported only after the skew run in the checklist passes.
- The package patches out upstream's ACP newest-model gate (`localClaudeAcpVersionMismatch` returns `null`, `substituteInPlace --replace-fail` in the FOD). The gate compares the model against the SDK's bundled Claude Code 2.1.257, but our shim runs nixpkgs `claude`, so on this package it only produced false rejections. The gate already skips remote targets. Trade-off: if nixpkgs `claude` ever lags a model's minimum, `claude` itself reports the error. ([#29](https://github.com/lcleveland/snow-agency/issues/29))
- The module does not set `CLAUDE_CODE_EXECUTABLE` or `CODEX_PATH` on the unit (the ACP env allowlist drops them).
- Disabling a toggle only hides the type from creation; existing agents keep it. Docs: reassign those agents first.
- Per-agent `adapterConfig` (`command`, `agentCommand`, `env.*`) is editable in the UI and can point outside the Nix pin. The module cannot lock it.

## Hermes

Sources: [Hermes wiring (#7)](https://github.com/lcleveland/snow-agency/issues/7), [Hermes local (#9)](https://github.com/lcleveland/snow-agency/issues/9), [Flake (#11)](https://github.com/lcleveland/snow-agency/issues/11), [Isolation (#10)](https://github.com/lcleveland/snow-agency/issues/10).

- Package: flake input `hermes-agent`, package `minimal` (not `default`, which is "full"), pinned by release tag, `inputs.nixpkgs.follows`. No self-packaging, no cache, except one narrow override: unless patchelf is exactly 0.19.2, `minimal` is built with Hermes's `pmPackages` rebuilt using a no-op patchelf patch (upstream `nix/pm-packages.nix` applies NixOS/patchelf@59acc3d, which only fits 0.19.2: it is already in ≥ 0.19.3 and fails on older versions, [#24](https://github.com/lcleveland/snow-agency/issues/24)); on 0.19.2, upstream `minimal` unchanged. Dropped once upstream gates the patch on patchelf version. The minimum tag is `v2026.7.1` (first with `packages.<system>.minimal`; `HERMES_EPHEMERAL_SYSTEM_PROMPT` is present since `v2026.3.12`); the docs state it. `hermes --version` reports `v0.0.0`, so don't rely on it. An override below the minimum fails only at run time. ([Hermes integration (#18)](https://github.com/lcleveland/snow-agency/issues/18))
- `hermes_local` enable puts `hermes` on the unit `PATH`. The adapter's default command is the bare name. `hermesCommand` is a per-agent override only; the module does not default it.
- State: `HOME=/var/lib/paperclip`, `HERMES_HOME=/var/lib/paperclip/.hermes`, one home for all agents. They must match (`detect-model.js` reads `homedir()/.hermes/config.yaml`). Per-agent `HERMES_HOME` is documented as advanced only. Never share upstream `services.hermes-agent`'s state dir.
- The module writes no `config.yaml`.
- Provider keys come from `environmentFiles`; model and provider are per-agent adapterConfig.
- `services.ollama` is not touched by the module.
- Without a TTY, Hermes refuses to run until a provider is configured (`_first_run_setup_guard`). With the module's config-less `HERMES_HOME`, set `OPENAI_BASE_URL` (same URL as `--base-url`): preferably per-agent `adapterConfig.env.OPENAI_BASE_URL` next to `extraArgs`, or service-wide via `environment`/`environmentFiles`. It only satisfies the check; `extraArgs` still select the endpoint. The module sets nothing. ([Hermes integration (#18)](https://github.com/lcleveland/snow-agency/issues/18))
- `hermes_gateway`: URL plus key pointer only (see [Module options](#module-options)). Docs point to upstream `services.hermes-agent`; we don't wrap it.

Local endpoint, per-agent adapterConfig (keyless Ollama):

```json
{
  "model": "qwen3.6:35b",
  "extraArgs": ["--provider", "custom", "--base-url", "http://127.0.0.1:11434/v1"],
  "quiet": true,
  "env": { "OPENAI_BASE_URL": "http://127.0.0.1:11434/v1" }
}
```

- `quiet` is required: without `-Q` Hermes prints `Session: …`, which the adapter's session regex doesn't match, so `--resume` never works. ([Hermes integration (#18)](https://github.com/lcleveland/snow-agency/issues/18))

- The adapterConfig `provider` field cannot select `custom` (allowlist drops it silently). `extraArgs` comes last; the last `--provider` wins.
- Env alternative: `extraArgs: ["--provider","custom"]` + `env.CUSTOM_BASE_URL`. `OPENAI_BASE_URL` alone does not select the endpoint.
- Keyless endpoints need no key (Hermes uses `no-key-required`). Keyed endpoint: `OPENAI_API_KEY` plus `OPENAI_BASE_URL` exactly equal to the endpoint URL, in an environment file. Never `--api-key` (visible in argv).
- Model needs OpenAI-style `tool_calls` and ≥ 64,000 tokens of context (Hermes raises at startup below that). vLLM/llama.cpp need tool-parser flags.
- Ollama: Hermes sends `options.num_ctx` (from `/api/show`) to `/v1`, which ignores it; Ollama serves its default (observed 32K, below Hermes's 64K floor). Raise it with `OLLAMA_CONTEXT_LENGTH` or a derived model (`PARAMETER num_ctx 65536`, `ollama create <name>-64k`). ([#28](https://github.com/lcleveland/snow-agency/issues/28))

Docs example (not module code):

```nix
services.ollama = {
  enable = true;
  package = pkgs.ollama-cuda;            # or ollama-rocm / ollama-vulkan / ollama
  loadModels = [ "qwen3.6:35b" ];
  environmentVariables = {
    OLLAMA_CONTEXT_LENGTH = "65536";     # Hermes floor is 64000
    OLLAMA_KEEP_ALIVE = "24h";
  };
};
```

## Credentials and admin bootstrap

Sources: [Service user (#6)](https://github.com/lcleveland/snow-agency/issues/6), [Runtime contract (#2)](https://github.com/lcleveland/snow-agency/issues/2), [Adapter CLIs (#3)](https://github.com/lcleveland/snow-agency/issues/3).

Secrets:

- `BETTER_AUTH_SECRET` (authenticated mode) via `auth.secretFile`; `PAPERCLIP_AGENT_JWT_SECRET` (always needed, or agents get no API key) via `auth.agentJwtSecretFile` or generated. Both through `LoadCredential` + the ExecStart wrapper.
- Provider keys in `environmentFiles` (per-adapter files would add no isolation; every agent sees them).
- Codex: Paperclip per-agent secrets or a device login.
- UI-driven logins: claude `setup-token`, codex and grok `--device-auth`.
- One-time logins as the service user: gemini, cursor, kimi, hermes (nous): `sudo -u paperclip -H <cli> login`. Docs prefer API keys for gemini and cursor.

Admin bootstrap (automatic in `authenticated` mode; [#25](https://github.com/lcleveland/snow-agency/issues/25)):

- `paperclip-admin.service` runs before the server, so the port is closed while it works (no claim race, and the server creates no board-claim challenge and logs no claim URL). It:
  1. applies pending migrations (as the server's auto-apply does);
  2. creates `auth.admin.email` if missing, through its own better-auth instance with sign-up enabled (the server's flag is untouched), with the password from the `admin-password` credential or the generated file;
  3. if the user is not an instance admin: no admins → `claimFirstInstanceAdmin`; `local-board` the only admin → upstream board claim (local-board loses admin, the user owns every company; logged); otherwise `promoteInstanceAdmin`. Never demotes anyone.
- Idempotent and additive. The password is set only at creation (rotate in the UI); an email change adds an admin and keeps the old one; sessions are never invalidated.
- The password never appears in argv, env or logs. The script exits non-zero on any error.
- Fail-open: the server only `Wants` the unit, so it starts even if provisioning fails.
- The script imports internal dist modules of the pinned package; upgrades can break it (a VM test is advised, post-MVP).
- `local_trusted`: no login; only processes running as `paperclip` can use the board (the UI returns 403 to everyone else). Warned, not asserted.
- `paperclip-cli`: a root-only wrapper (in `environment.systemPackages`) that runs the package's `paperclipai` CLI as `paperclip` with the unit's environment and credentials. In authenticated mode its API commands need a login or a board key.
- `paperclip-cli` sets `PAPERCLIP_CONFIG` to a secret-free store `config.json` used **only by the CLI**: `$meta {version: 1, updatedAt, source: "configure"}`, `database.mode = "postgres"`, `logging.mode = "file"`, `server.deploymentMode = "authenticated"`, `exposure = "private"`. It exports `DATABASE_URL` and `PAPERCLIP_PUBLIC_URL` (env wins over the file) and runs via `runuser -u paperclip` (peer auth). The server still runs without a config.json. `bootstrap-ceo` writes to the DB directly. ([Spec gaps found while compiling](https://github.com/lcleveland/snow-agency/issues/22))
- Manual fallback: a host that ran `local_trusted` with `local-board` as the only admin and no provisioning logs a one-time `BOARD CLAIM REQUIRED … /board-claim/<token>?code=<code>` URL to the journal (`/api/bootstrap/claim` returns 409 there); or `paperclip-cli auth bootstrap-ceo --force` prints an invite URL.

## Assertions and warnings

Sources: [Service user (#6)](https://github.com/lcleveland/snow-agency/issues/6), [Database (#5)](https://github.com/lcleveland/snow-agency/issues/5), [Isolation (#10)](https://github.com/lcleveland/snow-agency/issues/10), [Flake (#11)](https://github.com/lcleveland/snow-agency/issues/11).

Assertions (evaluation fails):

1. `deploymentMode == "local_trusted"` ⇒ `host` is a loopback address.
2. `exposure == "public"` ⇒ `publicUrl != null`.
3. `database.createLocally` ⇒ `database.user == "paperclip"` (system user equals DB user, for peer auth), and `database.name == database.user` (nixpkgs `ensureDBOwnership`).
4. `!database.createLocally` ⇒ `database.urlFile != null`.
5. `database.createLocally` ⇒ `services.postgresql.package` version ≥ 15. Message advises setting the package; the module never sets it.
6. For every enabled adapter that has a `package` option: `package != null` (covers `grok_local` and `kimi_local`).
7. `environment` sets neither `PAPERCLIP_ADAPTERS` nor `PAPERCLIP_RUNNER_BINARY`.
8. File options (`auth.secretFile`, `auth.agentJwtSecretFile`, `database.urlFile`, `environmentFiles`, `auth.admin.passwordFile`) are not Nix path literals.
9. `auth.admin.passwordFile` is not under `/nix/store`.

Warnings (`warnings`, evaluation continues):

1. `systemd.services.paperclip.serviceConfig.ReadWritePaths` includes `/`, `/etc`, `/home`, `/root` or `/run`.
2. `deploymentMode == "local_trusted"`: only processes running as `paperclip` can use the board; the UI returns 403 for everyone else.

Not asserted: `authenticated` ⇒ `auth.secretFile != null`. The server uses `BETTER_AUTH_SECRET ?? PAPERCLIP_AGENT_JWT_SECRET`, and the latter is always present. Docs: losing the state dir regenerates secrets and invalidates sessions. ([Spec gaps found while compiling](https://github.com/lcleveland/snow-agency/issues/22))

## Trust model and docs outline

Sources: all tickets; trust model from [Isolation (#10)](https://github.com/lcleveland/snow-agency/issues/10) (risk accepted by the owner).

Files and required content:

`README.md`

- What it is; x86_64-linux only; no binary cache (every consumer builds the FOD from the npm registry).
- Flake input snippet, `nixosModules.default` import, `allowUnfreePredicate` for `paperclip` (+ `claude-code`, `cursor-cli` when enabled).
- Minimal example (authenticated by default, nothing else to run) and how to read the generated admin password; `authenticated` + `public` example with `auth.secretFile`, `publicUrl`.
- Options reference (the table above).
- Following `hermes-agent` only at or above the minimum tag.
- npm/Node drift: a consumer nixpkgs with a different Node can cause a loud FOD hash mismatch; what to do.
- Out of scope list; no reverse proxy/TLS/firewall shipped (exposure is the operator's job).

`docs/trust-model.md` (every item required):

- One instance-wide trust domain: every agent runs as `paperclip` and can read the DB, `master.key`, every provider key and every workspace. Full blast radius stated plainly.
- yolo and skip-permissions are the adapter defaults.
- Egress is unrestricted. Hermes checks GitHub for updates.
- Use dedicated, spend-capped provider keys.
- Never add `paperclip` to the `docker` group. Never give it `ReadWritePaths` on home or secret paths.
- Run one instance per trust domain.
- Admin provisioning runs before the port opens (closes the first-admin claim race); fail-open if it fails; it depends on internal Paperclip APIs; the generated admin password is readable by every agent; the journal's board-claim URL (manual fallback) is usable by anyone who can read the journal. Without `auth.secretFile`, sessions are signed with the agent JWT secret.
- Disabled adapters are not a security boundary (types are hidden, code still ships; existing agents keep the type).
- Per-agent `adapterConfig` (`command`, `agentCommand`, `env`) can bypass the Nix pin by operator choice.
- Unit hardening summary, and which settings are off and why.
- `HERMES_WRITE_SAFE_ROOT` is opt-in via `environment`; it guards `write_file`/`patch` only, not the terminal tool.
- Only the `local` environment driver is supported; bwrap `workspace_run` is hidden on NixOS.
- Post-MVP: per-agent users, sandbox driver, egress allowlisting (`IPAddressAllow`/`IPAddressDeny`).

`docs/adapters.md`

- Toggle table (above), unfree adapters, stale nixpkgs versions and `package` overrides.
- ACP default; `engine: "cli"` fallback; upstream's newest-claude-model gate is patched out because the ACP shim runs nixpkgs `claude` ([#29](https://github.com/lcleveland/snow-agency/issues/29)).
- Logins per CLI; API keys preferred for gemini and cursor.
- grok/kimi: bring your own `package`; nixpkgs `grok-cli` (superagent-ai) is not xAI's Grok Build.
- Unsupported: copilot, `paperclip_runner`, non-local environment drivers.
- Disabling a type: reassign its agents first.

`docs/hermes.md`

- Shared `HERMES_HOME`, never share upstream `services.hermes-agent` state; per-agent `HERMES_HOME` is advanced.
- `$HERMES_HOME/.env` loads with override and silently wins.
- OAuth providers (nous, openai-codex) need a one-time device login as the service user; the home stays writable.
- Set `security.allow_lazy_installs: false`.
- `--yolo` can write anywhere: pair with `HERMES_WRITE_SAFE_ROOT` and `ReadWritePaths`.
- Local endpoint adapterConfig, keyed-endpoint env pair, model requirements, `num_ctx` pinning, `services.ollama` example.
- `hermes_gateway` with upstream `services.hermes-agent`.
- Expected cosmetic warnings ("No LLM API keys found", `provider=auto` in run logs).

`docs/operations.md` (upgrade, backup, database)

- Back up the DB and `instances/default/secrets/master.key` together, before every upgrade. Migrations are irreversible; rollback means restoring a backup.
- Built-in backup defaults and how to disable.
- PG major upgrades belong to the operator.
- No transaction-mode pgbouncer (advisory xact locks, LISTEN/NOTIFY).
- External role must own its DB, or `pg_trgm`/`fuzzystrmatch` must already exist.
- GC old store paths after upgrades.
- Repos outside the StateDirectory need `ReadWritePaths`, `git safe.directory` and `paperclip` ownership.
- Admin bootstrap: what `paperclip-admin` does, reading the generated password, fail-open, upgrades, manual fallback (board-claim URL, `bootstrap-ceo`), and `paperclip-cli`.

## MVP acceptance checklist

Sources: [map #1, Not yet specified](https://github.com/lcleveland/snow-agency/issues/1), [Hermes local (#9)](https://github.com/lcleveland/snow-agency/issues/9) section 5, [Engines (#8)](https://github.com/lcleveland/snow-agency/issues/8), [Packaging (#4)](https://github.com/lcleveland/snow-agency/issues/4).

Run on a real x86_64 NixOS host with the module enabled, default `authenticated` mode, local DB, and the adapters under test enabled. Record each result in the build ticket. `U` = `systemctl show paperclip -p MainPID --value`.

1. **Build reproduces.** `nix build .#paperclip` then `nix build .#paperclip.deps --rebuild` succeeds (same hash).
2. **`--ignore-scripts` gaps.** List packages with install scripts and judge each:
   `find $(nix build --print-out-paths .#paperclip.deps)/node_modules -name package.json -not -path '*/test*' -print0 | xargs -0 jq -r 'select(.scripts.install or .scripts.postinstall or .scripts.preinstall) | .name' | sort -u`
3. **Boots with an empty adapter list.** No adapters enabled; `cat` the `PAPERCLIP_ADAPTERS_FILE` path from `systemctl show paperclip -p Environment` → `[]`; `curl -fsS http://127.0.0.1:3100/api/health` → 200.
4. **systemd-notify readiness.** `time systemctl restart paperclip` returns only once ready; then `/api/health` → 200 immediately; `systemctl show paperclip -p Type,ActiveState,SubState` → `notify active running`; `journalctl -u paperclip -b | grep -i 'notification'` shows no rejected-PID messages.
5. **Peer-auth socket URL.** With `DATABASE_URL=postgres:///paperclip`, `PGHOST=/run/postgresql` and `PGUSER=paperclip`, step 3 passes.
6. **Fresh DB, all migrations.** On a fresh role-owned DB (PG 15, the asserted floor): first start applies all migrations; `sudo -u postgres psql paperclip -c '\dx'` lists `pg_trgm` and `fuzzystrmatch`.
7. **`hermes chat -q` without a TTY.** `systemd-run --wait --pipe -p User=paperclip -p Environment=HOME=/var/lib/paperclip -p Environment=HERMES_HOME=/var/lib/paperclip/.hermes -p Environment=OPENAI_BASE_URL=http://127.0.0.1:11434/v1 <hermes> chat -q 'reply ok' -m <model> --provider custom --base-url http://127.0.0.1:11434/v1 </dev/null` exits 0.
8. **Hermes `minimal` closure size.** `nix path-info -Sh <hermes store path from the unit PATH>`; record it in the README. Measured for v1.1.1 (patchelf-fixed): 1.7 GiB. ([Hermes integration (#18)](https://github.com/lcleveland/snow-agency/issues/18))
9. **hermes_local end to end on a local model.** Create a `hermes_local` agent with the [local endpoint adapterConfig](#hermes) and a ≥ 64K-context tool-capable model; assign a task needing a tool call (write a file in its workspace). Pass when:
   - the task completes and the file exists;
   - `ollama ps` CONTEXT shows the expected size (from `OLLAMA_CONTEXT_LENGTH` or a derived model; Hermes' `options.num_ctx` is ignored on `/v1`) with no memory blowup;
   - the run log has no OpenRouter fallback and no "No LLM provider configured";
   - first-turn latency fits within `timeoutSec`.
10. **ACP vs CLI skew, claude and codex.** For each, run a task with the default ACP engine and again with `engine: "cli"`. During each run: `readlink /proc/$(pgrep -n -x claude)/exe` (resp. `codex`) is the nixpkgs store path. Both lanes complete.
11. **Newest claude model on ACP.** With a model newer than the SDK's bundled Claude Code 2.1.257 supports (e.g. `claude-opus-5-5`), a task on the default ACP engine completes, and `readlink /proc/$(pgrep -n -x claude)/exe` is the nixpkgs store path ([#29](https://github.com/lcleveland/snow-agency/issues/29)).
12. **Codex login reaches per-agent `CODEX_HOME`.** Do the UI device login for a codex agent; `ls /var/lib/paperclip/instances/default/companies/*/agents/*/codex-home/auth.json` shows the file for that agent.
13. **nixpkgs gemini supports `--acp`.** `<gemini> --help | grep -- --acp`; a `gemini_local` task completes on the default ACP engine.
14. **Codex sandbox under the unit.** A codex task that runs a shell command succeeds under `NoNewPrivileges=true` and an empty capability set (no bwrap/namespace errors in the run log).
15. **Admin provisioning.** After the first `nixos-rebuild switch`: `systemctl show paperclip-admin -p Result` → `success`; `journalctl -u paperclip-admin -b` shows the user created and made admin, and no password; `journalctl -u paperclip -b | grep -c 'BOARD CLAIM'` → 0; signing in on `http://127.0.0.1:3100` with `sudo cat /var/lib/paperclip/instances/default/secrets/admin-password` works. `systemctl restart paperclip` re-runs provisioning first with no change. `sudo paperclip-cli auth bootstrap-ceo` still passes config-schema validation and prints an invite URL.

## Out of scope

Sources: [map #1](https://github.com/lcleveland/snow-agency/issues/1).

- NixOS VM tests.
- Shipped reverse proxy, TLS or firewall config.
- Building on community packaging (reference only).
- Non-NixOS installs (Docker, nix-darwin, home-manager).
- Post-MVP isolation: per-agent Unix users, Paperclip's sandbox driver, egress allowlisting.
- aarch64-linux.
- A module-written Hermes `config.yaml`.
- Scheduled update job.
- Dropping `paperclip-runnerd` from the FOD.
- Non-local environment drivers (ssh, sandbox, plugin); Copilot and `paperclip_runner` on NixOS.
- Packaging grok or kimi.
- Managing `services.ollama` or wrapping `services.hermes-agent`.
