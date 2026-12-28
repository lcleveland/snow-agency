# Trust model

**One Paperclip instance is one trust domain.** Treat every agent as able to do anything the `paperclip`
user can do, and treat a compromised or misbehaving agent as a compromised instance.

## Blast radius

Every agent runs as the system user `paperclip`, in the same unit, with the same environment. Any agent can:

- read and write the whole database (all companies, agents, issues, secrets stored in Paperclip);
- read `/var/lib/paperclip/instances/default/secrets/master.key`, which decrypts Paperclip's stored secrets;
- read every provider key in `environmentFiles` and every credential the unit loads (`BETTER_AUTH_SECRET`,
  `PAPERCLIP_AGENT_JWT_SECRET`, `DATABASE_URL`), so it can mint agent tokens and forge sessions;
- read and write every other agent's workspace, CLI login and Hermes home;
- run arbitrary commands and reach any network host.

## Defaults that widen it

- **yolo / skip-permissions are the adapter defaults.** Agents run tools without asking. They share the server's `PATH` (node, git, a minimal python3, the enabled adapter CLIs); interpreters are not a boundary, the unit sandbox is.
- **Egress is unrestricted.** Agents can send anything they read anywhere. Hermes checks GitHub for updates.
- **Disabled adapters are not a security boundary.** Disabling hides the type from agent creation; its code still
  ships in the package, and existing agents keep the type.
- **Per-agent `adapterConfig` can bypass the Nix pin.** `command`, `agentCommand` and `env` are editable in the UI
  and can point at any binary or set any variable. That is an operator choice the module cannot lock.

## What you should do

- Use **dedicated, spend-capped provider keys** for each instance. Assume they can leak.
- **Run one instance per trust domain** (one host or VM each, since the module runs one instance per host).
  Do not mix companies or people who must not see each other's data.
- **Never add `paperclip` to the `docker` group** (that is root on the host).
- **Never give the unit `ReadWritePaths` on home or secret paths.** The module warns on `/`, `/etc`, `/home`,
  `/root` and `/run`.
- Keep `local_trusted` on loopback (asserted), and put `authenticated` behind your own TLS and firewall.

## Admin account

- In `authenticated` mode the admin is provisioned **before the port opens**, so no local user can race to claim
  the first admin (`/api/bootstrap/claim`) or the board. `paperclip-cli auth bootstrap-ceo` alone does not close
  that window: it only creates an invite, which the claim endpoint ignores.
- **Fail-open:** if `paperclip-admin` fails, the server still starts without an admin. Sign-up is off by default,
  so nobody can register, but on a multi-user host an instance with no admin and sign-up turned on is open to the
  first local user.
- The provisioning script uses internal Paperclip APIs, pinned by Nix; an upgrade can break it (see
  [operations](operations.md#admin-bootstrap)).
- The generated password sits in `instances/default/secrets/admin-password`; like `master.key`, every agent can
  read it. Change it in the UI after the first login (the module never rewrites it).
- Without `auth.secretFile`, sessions are signed with the agent JWT secret, which every agent can read anyway.
- The board-claim URL (manual fallback for former `local_trusted` hosts) is in the journal; anyone who can read the
  journal can claim the board with it. Use it promptly.

## Unit hardening

On: `ProtectSystem=strict`, `ProtectHome=true`, `PrivateTmp`, `PrivateDevices`, `NoNewPrivileges`, empty
`CapabilityBoundingSet` and `AmbientCapabilities`, `ProtectKernelTunables`, `ProtectKernelModules`,
`ProtectKernelLogs`, `ProtectControlGroups`, `ProtectClock`, `RestrictSUIDSGID`, `LockPersonality`,
`RestrictAddressFamilies=AF_UNIX AF_INET AF_INET6 AF_NETLINK`, `UMask=0077`, state dir mode `0700`.
Writes outside `/var/lib/paperclip` need operator-set `ReadWritePaths`.

Off on purpose:

| Setting | Why |
|---|---|
| `MemoryDenyWriteExecute` | Breaks the V8 JIT (Node). |
| `SystemCallFilter` | Agents run arbitrary toolchains; a filter breaks them unpredictably. |
| `RestrictNamespaces`, `PrivateUsers` | Agent sandboxes (e.g. codex) need user namespaces. |

Hardening protects the **host** from the unit. It does nothing between agents inside the unit.

## Narrower guards

- **`HERMES_WRITE_SAFE_ROOT`** is opt-in via `environment`. It confines Hermes' `write_file` and `patch` tools
  only; the terminal tool can still write anywhere the unit can. See [Hermes](hermes.md).
- **Only the `local` environment driver is supported.** Non-local drivers (ssh, sandbox, plugin) are unsupported,
  and the bwrap `workspace_run` option is hidden on NixOS.

## Post-MVP

Not in this release: per-agent Unix users, Paperclip's sandbox driver, and egress allowlisting
(`IPAddressAllow` / `IPAddressDeny`).
