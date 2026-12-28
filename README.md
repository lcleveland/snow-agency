# snow-agency

Run [Paperclip](https://github.com/paperclipai/paperclip) AI agent companies on NixOS.

A flake with a `paperclip` package and a `services.paperclip` NixOS module. Paperclip runs as a hardened
system service in `authenticated` mode (default; the admin account is created for you) or `local_trusted` mode, with PostgreSQL (local or external) and
off-by-default toggles for each supported agent adapter.

- **Platform:** `x86_64-linux` only.
- **No binary cache.** Every consumer builds the `node_modules` fixed-output derivation from the npm registry,
  and most Hermes paths build locally too.
- **Read [the trust model](docs/trust-model.md) before enabling any adapter.** Every agent can read every secret
  on the instance.

More docs: [adapters](docs/adapters.md), [Hermes](docs/hermes.md), [operations](docs/operations.md).

## Install

```nix
# flake.nix
{
  inputs = {
    nixpkgs.url = "github:NixOS/nixpkgs/nixos-unstable"; # Node >= 24.11
    snow-agency.url = "github:lcleveland/snow-agency";
  };
  outputs = { nixpkgs, snow-agency, ... }: {
    nixosConfigurations.myhost = nixpkgs.lib.nixosSystem {
      system = "x86_64-linux";
      modules = [ snow-agency.nixosModules.default ./configuration.nix ];
    };
  };
}
```

The package is built with your `pkgs`, so your unfree policy applies. Paperclip is unfree (it bundles the
proprietary Claude Agent SDK); `claude-code` and `cursor-cli` are unfree too if you enable those adapters:

<!-- eval: unfree -->
```nix
{ lib, ... }:
{
  nixpkgs.config.allowUnfreePredicate = pkg:
    builtins.elem (lib.getName pkg) [ "paperclip" "claude-code" "cursor-cli" ];
}
```

### Following `hermes-agent`

The flake pins `hermes-agent` to a release tag, with `inputs.nixpkgs.follows = "nixpkgs"`. You may follow your own:

```nix
inputs = {
  hermes-agent.url = "github:NousResearch/hermes-agent/v1.1.1"; # a release tag >= v2026.7.1
  hermes-agent.inputs.nixpkgs.follows = "nixpkgs";
  snow-agency.inputs.hermes-agent.follows = "hermes-agent";
};
```

- **Minimum tag: `v2026.7.1`**, the first release with `packages.<system>.minimal`. Older tags have no
  `minimal`, so enabling `hermes_local` fails to evaluate. Use release tags only.
- Calendar tags `v2026.*` are **older** than `v0.21.6` … `v1.1.1`, even though they sort higher.
- `hermes --version` prints `v0.0.0`; check the tag in your `flake.lock`, not the binary.
- Hermes `minimal` is built with a narrow `patchelf` override unless nixpkgs' `patchelf` is exactly 0.19.2
  (upstream applies a patch that only fits 0.19.2: newer versions already contain it, older ones reject it). Closure size is about 1.7 GiB.

## Examples

Minimal: loopback only, local PostgreSQL, `authenticated` with an admin account created before the server
starts. Nothing else to run:

<!-- eval: minimal -->
```nix
{
  services.paperclip = {
    enable = true;
    environmentFiles = [ "/run/secrets/paperclip.env" ]; # provider API keys, KEY=value lines
    adapters.codex_local.enable = true;
  };
}
```

Open `http://127.0.0.1:3100` and sign in as `admin@paperclip.local` with the generated password:

```sh
sudo cat /var/lib/paperclip/instances/default/secrets/admin-password
```

Change the password in the UI afterwards; the module sets it only when it creates the account. To choose the
email or initial password, set `auth.admin.email` / `auth.admin.passwordFile` (see
[operations](docs/operations.md#admin-bootstrap)).

The listener can also face a LAN or a reverse proxy you provide:

<!-- eval: authenticated -->
```nix
{
  services.paperclip = {
    enable = true;
    host = "0.0.0.0";
    exposure = "public";
    publicUrl = "https://paperclip.example.com";
    auth.secretFile = "/run/secrets/paperclip-auth-secret"; # absolute string, never a Nix path literal
    environmentFiles = [ "/run/secrets/paperclip.env" ];
  };
}
```

`deploymentMode = "local_trusted"` (no login) is still available but warned: only processes running as
`paperclip`, such as `sudo paperclip-cli`, can use the board; the web UI returns 403 for everyone else.

## Options

All under `services.paperclip`. File options take absolute path **strings** outside the store; a Nix path
literal would copy the secret into the world-readable store.

| Option | Default | Description |
|---|---|---|
| `enable` | `false` | Run the service. |
| `package` | `pkgs.callPackage ./nix/package.nix {}` | Paperclip, built with your pkgs. An override must expose `passthru.deps` and `passthru.nodejs`. |
| `host` | `"127.0.0.1"` | `HOST`. `PAPERCLIP_BIND` is derived: `loopback`, `lan` (`0.0.0.0`/`::`), else `custom`. IPv4 only: `::1` binds 127.0.0.1, `::` binds 0.0.0.0. |
| `port` | `3100` | `PORT`. |
| `deploymentMode` | `"authenticated"` | `authenticated` (provisions `auth.admin` before the server starts) or `local_trusted` (requires a loopback `host`; warned, the UI returns 403). |
| `exposure` | `"private"` | `private` or `public`. |
| `publicUrl` | `null` | `PAPERCLIP_PUBLIC_URL`. Required for `public`. |
| `auth.secretFile` | `null` | File holding `BETTER_AUTH_SECRET`. Falls back to the agent JWT secret when unset. |
| `auth.agentJwtSecretFile` | `null` | File holding `PAPERCLIP_AGENT_JWT_SECRET`. When `null`, generated once into `/var/lib/paperclip/instances/default/secrets/` (0600). |
| `auth.disableSignUp` | `true` | `PAPERCLIP_AUTH_DISABLE_SIGN_UP`. The admin is provisioned, so sign-up stays off. |
| `auth.admin.email` | `"admin@paperclip.local"` | Admin created and made instance admin before the server starts (authenticated). Changing it adds an admin; the old one is kept. |
| `auth.admin.name` | `null` | Display name; `null` means the email. |
| `auth.admin.passwordFile` | `null` | File holding the initial password (LoadCredential; not under `/nix/store`). Used only at creation. When `null`, generated into `/var/lib/paperclip/instances/default/secrets/admin-password` (0600). |
| `environmentFiles` | `[]` | systemd `EnvironmentFile=`s. Provider keys go here. |
| `environment` | module defaults | Extra unit env; overrides the module's values. Cannot set `PAPERCLIP_ADAPTERS` or `PAPERCLIP_RUNNER_BINARY`. |
| `database.createLocally` | `true` | Local PostgreSQL with peer auth. |
| `database.name` | `"paperclip"` | Local DB name. Must equal `database.user`. Unused for external DBs. |
| `database.user` | `"paperclip"` | Local DB role. Must be `paperclip` (the system user). |
| `database.urlFile` | `null` | External DB: file holding `DATABASE_URL`. Required when `createLocally = false`. |
| `adapters.<type>.enable` | `false` | Allow the adapter type and put its CLI on the unit `PATH`. |
| `adapters.<type>.package` | per type | The CLI. See [adapters](docs/adapters.md). |

Module defaults in `environment` (`mkDefault`): `DATABASE_POOL_MAX = "10"`, `DATABASE_DEDICATED_CONNECTION_MAX = "8"`,
`PAPERCLIP_PG_DUMP_PATH` (see [operations](docs/operations.md#database)).

## npm and Node drift

The FOD runs a hash-pinned npm on `nodejs_24` from **your** nixpkgs. If your Node differs enough to change the
installed tree, the build fails loudly with a hash mismatch (`specified: … got: …`). It never builds silently
wrong. To fix it:

- build against this flake's pinned nixpkgs (`snow-agency.packages.x86_64-linux.paperclip` as `package`), or
- move your nixpkgs closer to this flake's lock, or
- open an issue with both hashes and your nixpkgs revision.

## Not included

- Reverse proxy, TLS and firewall rules. Exposure is the operator's job; the module opens no ports.
- NixOS VM tests, aarch64-linux, non-NixOS installs (Docker, nix-darwin, home-manager).
- Per-agent Unix users, Paperclip's sandbox driver, egress allowlisting (see the [trust model](docs/trust-model.md)).
- A module-written Hermes `config.yaml`; managing `services.ollama`; wrapping upstream `services.hermes-agent`.
- Packaging grok or kimi; copilot, `paperclip_runner` and non-local environment drivers.
- A scheduled update job. Maintainers bump with `./update.sh <version>`.
