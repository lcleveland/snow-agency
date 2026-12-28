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
  `node_modules` and possibly a new Hermes closure.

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

Nothing is created automatically.

| Mode | First admin |
|---|---|
| `local_trusted` | No login; loopback only. |
| `authenticated` + `private` | The first browser user to sign in claims admin. Keep the instance unreachable by others until then, then set `auth.disableSignUp = true`. |
| `authenticated` + `public` | `sudo paperclip-cli auth bootstrap-ceo` prints an invite URL. |

Switching `local_trusted` → `authenticated` logs a one-time `/board-claim/<token>?code=<code>` URL to the journal
(`journalctl -u paperclip`).

## `paperclip-cli`

A root-only wrapper on the system `PATH` that runs Paperclip's `paperclipai` CLI as `paperclip`, with the unit's
environment, `environmentFiles` and credentials. It points the CLI at a secret-free config file of its own; the
server itself runs without one.

```sh
sudo paperclip-cli --help
sudo paperclip-cli auth bootstrap-ceo
```

`environmentFiles` are sourced as shell, so keep them to plain `KEY=value` lines.
