# Operations

State lives in `/var/lib/paperclip` (mode 0700, owned by `paperclip`). The instance root is
`/var/lib/paperclip/instances/default`.

## Upgrades and backups

**Before every upgrade, back up the database and `instances/default/secrets/master.key` together.** Migrations
apply automatically on start and cannot be reversed; rollback means restoring both from the same backup. A DB
without its `master.key` cannot decrypt stored secrets.

```sh
sudo -u paperclip pg_dump -Fc paperclip > paperclip.dump     # local DB
sudo cp /var/lib/paperclip/instances/default/secrets/master.key master.key
```

Losing the state dir also regenerates the generated agent JWT secret, which invalidates sessions.
Set `auth.secretFile` / `auth.agentJwtSecretFile` to keep them outside it.

- **Built-in backup** stays at upstream defaults: on, hourly, 7 days kept, in
  `instances/default/data/backups/`. Disable with `environment.PAPERCLIP_DB_BACKUP_ENABLED = "false"`.
- **GC old store paths** after upgrades (`nix-collect-garbage --delete-older-than 14d`); each upgrade adds a full
  `node_modules`.

## Database

Local (default): `services.postgresql` with peer auth over `/run/postgresql`. The unit gets
`DATABASE_URL=postgres:///<name>` with `PGHOST=/run/postgresql` and `PGUSER=<user>`. `database.name` must equal
`database.user`, which must be `paperclip`.

- The module never sets `services.postgresql.package`; it asserts PostgreSQL ≥ 15. **Major upgrades are yours**
  (dump/restore or `pg_upgrade`), as with any NixOS PostgreSQL.
- Backups use the cluster's own `pg_dump`.

External:

<!-- eval: external-db -->
```nix
{
  services.paperclip.database = {
    createLocally = false;
    urlFile = "/run/secrets/paperclip-db-url"; # one line: postgres://user:pass@db.example.com:5432/paperclip
  };
}
```

- The role must **own its database**, or `pg_trgm` and `fuzzystrmatch` must already exist in it.
- **No transaction-mode pgbouncer.** Paperclip uses advisory transaction locks and `LISTEN`/`NOTIFY`; use session
  mode or connect directly.
- Pool defaults (`DATABASE_POOL_MAX=10`, `DATABASE_DEDICATED_CONNECTION_MAX=8`) bound connections; raise via
  `environment` if your server allows.
- `pg_dump` for built-in backups defaults to `postgresql_19` (or `pkgs.postgresql` if your nixpkgs lacks it).
  pg_dump refuses servers newer than itself; for a newer server set `environment.PAPERCLIP_PG_DUMP_PATH`.
  On failure the backup falls back to a slower JS dumper.

## Repos outside the state dir

To let agents work on a checkout elsewhere (say `/srv/repos/app`):

- add it to `systemd.services.paperclip.serviceConfig.ReadWritePaths` (never home or secret paths; see the
  [trust model](trust-model.md));
- `chown -R paperclip:paperclip` it;
- mark it safe for git: `sudo -u paperclip -H git config --global --add safe.directory /srv/repos/app`.

## Admin bootstrap

In `authenticated` mode (the default) the admin is created for you. `paperclip-admin.service`, a oneshot
running as `paperclip` with the server's environment, credentials and hardening, runs **before** the server
(`paperclip.service` pulls it in), so the port is not open yet. It:

1. applies pending migrations;
2. creates the user `auth.admin.email` if it does not exist, with the initial password;
3. makes that user an instance admin, additively:
   - no admin yet: it claims the first admin;
   - `local-board` is the only admin (the instance ran `local_trusted` before): it runs upstream's board claim,
     so `local-board` stops being an instance admin and the user owns every company. Logged to the journal.
     Switching back to `local_trusted` re-seeds `local-board`;
   - other admins exist: it promotes the user and keeps them. It never demotes anyone.

It is idempotent and never changes an existing password; rotate passwords in the UI. Changing `auth.admin.email`
adds a second admin and keeps the old one (remove it in the UI). Sessions are never invalidated.

The initial password comes from `auth.admin.passwordFile` (LoadCredential) if set. Otherwise it is generated
once into `instances/default/secrets/admin-password` (0600, never overwritten) and reused; it is never printed:

```sh
sudo cat /var/lib/paperclip/instances/default/secrets/admin-password
journalctl -u paperclip-admin -b      # what provisioning did
```

There is no Nix-side password recovery: if you lose the password after changing it in the UI, set a new
`auth.admin.email` to get a fresh admin.

**Fail-open.** If provisioning fails, the server still starts, without the admin; check
`systemctl status paperclip-admin`. Sign-up is off by default (`auth.disableSignUp = true`), so nobody else can
register in the meantime.

The script calls internal APIs of the pinned Paperclip build. Nix pins them, but a Paperclip upgrade can break
them; check `paperclip-admin` after every upgrade.

Manual fallback (provisioning failed, or you turned sign-up on and seeded admins yourself):

- A host that ran `local_trusted` and has `local-board` as its only admin makes the server log a one-time
  `BOARD CLAIM REQUIRED … /board-claim/<token>?code=<code>` URL (`journalctl -u paperclip`). Open it while signed in,
  promptly: anyone who can read the journal can use it. `/api/bootstrap/claim` returns 409 there.
- `sudo paperclip-cli auth bootstrap-ceo [--force]` prints an invite URL.

`local_trusted` has no login; only processes running as `paperclip` (e.g. `sudo paperclip-cli`) can use the board,
and the web UI returns 403 for everyone else. The module warns when you select it. In `authenticated` mode,
`paperclip-cli` API commands need a login or a board key.

## `paperclip-cli`

A root-only wrapper on the system `PATH` that runs Paperclip's `paperclipai` CLI as `paperclip`, with the unit's
environment, `environmentFiles` and credentials. It points the CLI at a secret-free config file of its own; the
server itself runs without one.

```sh
sudo paperclip-cli --help
sudo paperclip-cli auth bootstrap-ceo
```

`environmentFiles` are sourced as shell, so keep them to plain `KEY=value` lines.

## Impermanence

On a host whose root is wiped at boot, persist `services.paperclip.persistedPaths`: `/var/lib/paperclip`
(instance config, generated secrets, backups, agent workspaces) and, with the local database, the PostgreSQL
data dir. The module only reports the list; wire it into your persistence setup:

```nix
environment.persistence."/persist".directories = config.services.paperclip.persistedPaths;
```

If `/var` is mounted `noexec`, agent tools that run binaries from `$HOME` (`/var/lib/paperclip`) can fail. A
bind mount from an exec-capable `/persist` avoids this.

## Costs (Audit → Costs)

- A flat monthly seat or plan fee goes in **Subscriptions → View details → Edit price**.
- Browser-login Claude runs are recorded at $0 by default. If your Claude account bills all usage at API rates
  (usage-based Enterprise), set `services.paperclip.claudeUsageBilled = true;`. New runs then record Claude Code's
  reported cost (a list-price estimate) as subscription usage charges, which count toward budgets. Leave it off
  for Pro/Max, or for seats that include usage before extra usage, where it overstates spend
  ([#36](https://github.com/lcleveland/snow-agency/issues/36)).
