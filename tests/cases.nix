# Each case: config = module config merged over a base with enable = true; check = config -> [ result ].
# Expected values are literals from docs/spec.md, not recomputed from the module.
{ lib, is, eq, asserts, clean, warns, hermesMinimal, hermesWithPatchelf }:
let
  svc = c: c.systemd.services.paperclip;
  sc = c: (svc c).serviceConfig;
  env = c: (svc c).environment;
  script = c: builtins.readFile (sc c).ExecStart; # builds the tiny wrapper (IFD)
  contains = msg: needle: hay: is "${msg}: '${needle}' not found" (lib.hasInfix needle hay);
  adaptersJson = c: builtins.readFile (env c).PAPERCLIP_ADAPTERS_FILE;
  lacks = msg: needle: hay: is "${msg}: '${needle}' should be absent" (!lib.hasInfix needle hay);
  cliPkg = c: lib.findFirst (p: lib.getName p == "paperclip-cli") null c.environment.systemPackages;
  cli = c: builtins.readFile "${cliPkg c}/bin/paperclip-cli";
  cliConfig = c: builtins.fromJSON (builtins.readFile
    (builtins.head (builtins.match ".*PAPERCLIP_CONFIG=([^ ;'\n]+).*" (cli c))));
  # Body of the fenced block right after `<!-- eval: name -->` in a doc, minus the fence's language line.
  docBlock = file: name:
    let block = lib.elemAt (lib.splitString "```" (lib.elemAt (lib.splitString "<!-- eval: ${name} -->" (builtins.readFile file)) 1)) 1;
    in lib.concatStringsSep "\n" (lib.drop 1 (lib.splitString "\n" block));
  docModule = file: name: import (builtins.toFile "${name}.nix" (docBlock file name));
  drvPaths = c: map (p: p.drvPath) (svc c).path; # forces each package, incl. the unfree check
in
{
  defaults = {
    config = { };
    check = c: [
      (clean c)
      (eq "warnings" [ ] c.warnings)
      (eq "system user" true c.users.users.paperclip.isSystemUser)
      (eq "user group" "paperclip" c.users.users.paperclip.group)
      (is "group exists" (c.users.groups ? paperclip))
      (eq "User" "paperclip" (sc c).User)
      (eq "Group" "paperclip" (sc c).Group)
      (eq "StateDirectory" "paperclip" (sc c).StateDirectory)
      (eq "StateDirectoryMode" "0700" (sc c).StateDirectoryMode)
      (eq "UMask" "0077" (sc c).UMask)
      (eq "WorkingDirectory" "/var/lib/paperclip" (sc c).WorkingDirectory)
      (eq "EnvironmentFile" [ "/run/secrets/paperclip.env" ] (sc c).EnvironmentFile)
      (eq "LoadCredential" [ ] (sc c).LoadCredential)
      (eq "env" {
        HOME = "/var/lib/paperclip";
        PAPERCLIP_HOME = "/var/lib/paperclip";
        HERMES_HOME = "/var/lib/paperclip/.hermes";
        PAPERCLIP_INSTANCE_ID = "default";
        PAPERCLIP_DEPLOYMENT_MODE = "local_trusted";
        PAPERCLIP_DEPLOYMENT_EXPOSURE = "private";
        HOST = "127.0.0.1";
        PAPERCLIP_BIND = "loopback";
        PORT = "3100";
        PAPERCLIP_MIGRATION_AUTO_APPLY = "true";
        PAPERCLIP_AUTH_DISABLE_SIGN_UP = "false";
        DATABASE_POOL_MAX = "10";
        DATABASE_DEDICATED_CONNECTION_MAX = "8";
        DATABASE_URL = "postgres:///paperclip";
        PGHOST = "/run/postgresql";
        PGUSER = "paperclip";
        PAPERCLIP_PG_DUMP_PATH = "${c.services.postgresql.package}/bin/pg_dump";
      } (removeAttrs (env c) [ "PATH" "LOCALE_ARCHIVE" "TZDIR" "PAPERCLIP_ADAPTERS_FILE" ]))
      (is "no PAPERCLIP_CONFIG" (!(env c) ? PAPERCLIP_CONFIG))
      (is "git on PATH" (lib.any (p: lib.getName p == "git") (svc c).path))
      (is "node on PATH" (lib.any (p: lib.getName p == "nodejs") (svc c).path))
      (contains "systemd (systemd-notify) on PATH" "systemd" (env c).PATH)
      # unit
      (eq "Type" "notify" (sc c).Type)
      (eq "NotifyAccess" "all" (sc c).NotifyAccess)
      (eq "Restart" "on-failure" (sc c).Restart)
      (eq "KillMode" "mixed" (sc c).KillMode)
      (eq "TimeoutStopSec" 300 (sc c).TimeoutStopSec)
      (eq "TasksMax" 2048 (sc c).TasksMax)
      (is "after network-online" (lib.elem "network-online.target" (svc c).after))
      (is "wants network-online" (lib.elem "network-online.target" (svc c).wants))
      (is "wantedBy multi-user" (lib.elem "multi-user.target" (svc c).wantedBy))
      # hardening on
      (eq "hardening on" {
        ProtectSystem = "strict"; ProtectHome = true; PrivateTmp = true; PrivateDevices = true;
        NoNewPrivileges = true; CapabilityBoundingSet = ""; AmbientCapabilities = "";
        ProtectKernelTunables = true; ProtectKernelModules = true; ProtectKernelLogs = true;
        ProtectControlGroups = true; ProtectClock = true; RestrictSUIDSGID = true; LockPersonality = true;
        RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" "AF_NETLINK" ];
      } (lib.getAttrs [
        "ProtectSystem" "ProtectHome" "PrivateTmp" "PrivateDevices" "NoNewPrivileges" "CapabilityBoundingSet"
        "AmbientCapabilities" "ProtectKernelTunables" "ProtectKernelModules" "ProtectKernelLogs"
        "ProtectControlGroups" "ProtectClock" "RestrictSUIDSGID" "LockPersonality" "RestrictAddressFamilies"
      ] (sc c)))
      # hardening off
      (eq "hardening off" [ ] (lib.attrNames (lib.getAttrs
        (lib.filter (k: (sc c) ? ${k}) [ "MemoryDenyWriteExecute" "SystemCallFilter" "RestrictNamespaces" "PrivateUsers" ])
        (sc c))))
      # ExecStart wrapper
      (contains "execs server" "exec node /nix/store/" (script c))
      (contains "server entry is the FOD realpath (isMainModule)" "-paperclip-node-modules-" (script c))
      (contains "server entry" "/node_modules/@paperclipai/server/dist/index.js" (script c))
      (contains "generates jwt secret" "/var/lib/paperclip/instances/default/secrets/agent-jwt-secret" (script c))
      (contains "secret written under umask 077" "umask 077" (script c))
      (contains "exports jwt secret" "export PAPERCLIP_AGENT_JWT_SECRET" (script c))
      (lacks "no credential read" "CREDENTIALS_DIRECTORY" (script c))
      (lacks "bootstrap never automatic" "bootstrap" (script c))
      # paperclip-cli
      (is "paperclip-cli installed" (cliPkg c != null))
      (contains "cli refuses non-root" "id -u" (cli c))
      (contains "cli runs as paperclip" "runuser -m -u paperclip" (cli c))
      (contains "cli runs paperclipai" "/bin/paperclipai" (cli c))
      (contains "cli has unit env" "PAPERCLIP_INSTANCE_ID=default" (cli c))
      (contains "cli sources environmentFiles" "/run/secrets/paperclip.env" (cli c))
      (contains "cli reads generated jwt secret" "/var/lib/paperclip/instances/default/secrets/agent-jwt-secret" (cli c))
      (lacks "cli never generates secrets" "/dev/urandom" (cli c))
      (eq "cli config.json" {
        "$meta" = { version = 1; updatedAt = "1970-01-01T00:00:00.000Z"; source = "configure"; };
        database.mode = "postgres";
        logging.mode = "file";
        server = { deploymentMode = "authenticated"; exposure = "private"; };
      } (cliConfig c))
    ];
  };

  authenticated = {
    config.services.paperclip = {
      deploymentMode = "authenticated";
      auth = { secretFile = "/run/secrets/auth"; disableSignUp = true; };
      publicUrl = "https://pc.example";
    };
    check = c: [
      (clean c)
      (eq "LoadCredential" [ "auth-secret:/run/secrets/auth" ] (sc c).LoadCredential)
      (contains "reads auth credential" ''$CREDENTIALS_DIRECTORY/auth-secret'' (script c))
      (contains "exports auth secret" "export BETTER_AUTH_SECRET" (script c))
      (eq "PAPERCLIP_AUTH_DISABLE_SIGN_UP" "true" (env c).PAPERCLIP_AUTH_DISABLE_SIGN_UP)
      (contains "cli reads auth secret file" "/run/secrets/auth" (cli c))
      (contains "cli exports auth secret" "export BETTER_AUTH_SECRET" (cli c))
      (contains "cli exports public url" "PAPERCLIP_PUBLIC_URL=https://pc.example" (cli c))
    ];
  };

  jwtSecretFile = {
    config.services.paperclip.auth.agentJwtSecretFile = "/run/secrets/jwt";
    check = c: [
      (clean c)
      (eq "LoadCredential" [ "agent-jwt-secret:/run/secrets/jwt" ] (sc c).LoadCredential)
      (contains "reads credential" ''$CREDENTIALS_DIRECTORY/agent-jwt-secret'' (script c))
      (contains "exports jwt secret" "export PAPERCLIP_AGENT_JWT_SECRET" (script c))
      (lacks "no generation" "/dev/urandom" (script c))
    ];
  };

  options = {
    config.services.paperclip = {
      port = 4000;
      publicUrl = "https://pc.example";
      environment = { DATABASE_POOL_MAX = "20"; PAPERCLIP_DB_BACKUP_ENABLED = "false"; };
    };
    check = c: [
      (clean c)
      (eq "PORT" "4000" (env c).PORT)
      (eq "PAPERCLIP_PUBLIC_URL" "https://pc.example" (env c).PAPERCLIP_PUBLIC_URL)
      (eq "pool override" "20" (env c).DATABASE_POOL_MAX)
      (eq "pool default kept" "8" (env c).DATABASE_DEDICATED_CONNECTION_MAX)
      (eq "passthrough" "false" (env c).PAPERCLIP_DB_BACKUP_ENABLED)
    ];
  };

  bindLan = {
    config.services.paperclip = { deploymentMode = "authenticated"; host = "0.0.0.0"; };
    check = c: [ (clean c) (eq "PAPERCLIP_BIND" "lan" (env c).PAPERCLIP_BIND) (eq "HOST" "0.0.0.0" (env c).HOST) ];
  };
  bindCustom = {
    config.services.paperclip = { deploymentMode = "authenticated"; host = "10.0.0.5"; };
    check = c: [ (clean c) (eq "PAPERCLIP_BIND" "custom" (env c).PAPERCLIP_BIND) ];
  };
  bindLocalhost = {
    config.services.paperclip.host = "localhost";
    check = c: [ (clean c) (eq "PAPERCLIP_BIND" "loopback" (env c).PAPERCLIP_BIND) ];
  };

  # Database, local mode (defaults)
  dbLocal = {
    config = { };
    check = c: [
      (clean c)
      (eq "postgresql enabled" true c.services.postgresql.enable)
      (eq "ensureDatabases" [ "paperclip" ] c.services.postgresql.ensureDatabases)
      (eq "ensureUsers" [ { name = "paperclip"; ensureDBOwnership = true; } ]
        (map (u: { inherit (u) name ensureDBOwnership; }) c.services.postgresql.ensureUsers))
      (is "after postgresql.target" (lib.elem "postgresql.target" (svc c).after))
      (is "requires postgresql.target" (lib.elem "postgresql.target" (svc c).requires))
      (eq "no database-url credential" [ ] (sc c).LoadCredential)
      (lacks "no DATABASE_URL in wrapper" "DATABASE_URL" (script c))
      (is "max_connections untouched" (!(c.services.postgresql.settings ? max_connections)))
      (contains "cli exports unit DATABASE_URL" "DATABASE_URL=postgres:///paperclip" (cli c))
    ];
  };
  # nixpkgs ensureDBOwnership only works when the DB is named after the role.
  dbLocalName = {
    config.services.paperclip.database.name = "pc";
    check = c: [ (asserts ".*database.name to equal database.user.*" c) ];
  };
  # Package is the operator's choice; the module follows it.
  dbLocalPg16 = {
    config = { pkgs, ... }: { services.postgresql.package = pkgs.postgresql_16; };
    check = c: [
      (clean c)
      (contains "pg_dump from services.postgresql.package" "-postgresql-16." (env c).PAPERCLIP_PG_DUMP_PATH)
    ];
  };
  dbExternal = {
    config.services.paperclip.database = { createLocally = false; urlFile = "/run/secrets/db-url"; };
    check = c: [
      (clean c)
      (eq "postgresql not enabled" false c.services.postgresql.enable)
      (is "no DATABASE_URL in env" (!(env c) ? DATABASE_URL))
      (is "not after postgresql.target" (!lib.elem "postgresql.target" (svc c).after))
      (eq "requires" [ ] (svc c).requires)
      (eq "LoadCredential" [ "database-url:/run/secrets/db-url" ] (sc c).LoadCredential)
      (contains "reads credential" ''DATABASE_URL=$(< "$CREDENTIALS_DIRECTORY/database-url")'' (script c))
      (contains "exports DATABASE_URL" "export DATABASE_URL" (script c))
      (contains "newest pg_dump" "-postgresql-19." (env c).PAPERCLIP_PG_DUMP_PATH)
      (contains "cli reads database-url file" "DATABASE_URL=$(< /run/secrets/db-url)" (cli c))
    ];
  };
  dbExternalPgDumpOverride = {
    config.services.paperclip = {
      database = { createLocally = false; urlFile = "/run/secrets/db-url"; };
      environment.PAPERCLIP_PG_DUMP_PATH = "/opt/pg_dump";
    };
    check = c: [ (clean c) (eq "override" "/opt/pg_dump" (env c).PAPERCLIP_PG_DUMP_PATH) ];
  };
  # Assertion 3
  dbLocalUser = {
    config.services.paperclip.database.user = "other";
    check = c: [ (asserts ".*createLocally.*user.*paperclip.*" c) ];
  };
  # Assertion 4
  dbExternalNeedsUrlFile = {
    config.services.paperclip.database.createLocally = false;
    check = c: [ (asserts ".*createLocally = false.*urlFile.*" c) ];
  };
  # Assertion 5 (postgresql_14 is gone from nixpkgs; fake its version)
  dbLocalOldPg = {
    config = { pkgs, ... }: { services.postgresql.package = pkgs.postgresql_15 // { version = "14.9"; }; };
    check = c: [ (asserts ".*PostgreSQL >= 15.*Set services.postgresql.package.*" c) ];
  };
  # Local pg_dump is fixed (not mkDefault) but `environment` still overrides it.
  dbLocalPgDumpOverride = {
    config.services.paperclip.environment.PAPERCLIP_PG_DUMP_PATH = "/opt/pg_dump";
    check = c: [ (clean c) (eq "override" "/opt/pg_dump" (env c).PAPERCLIP_PG_DUMP_PATH) ];
  };
  # File options reject Nix path literals (absolute literals here, so nothing needs to exist).
  pathLiteralSecretFile = {
    config.services.paperclip.auth.secretFile = /run/secrets/auth;
    check = c: [ (asserts ".*auth.secretFile must be absolute path strings.*not Nix path literals.*" c) ];
  };
  pathLiteralJwtAndUrl = {
    config.services.paperclip = {
      auth.agentJwtSecretFile = /run/secrets/jwt;
      database = { createLocally = false; urlFile = /run/secrets/db-url; };
    };
    check = c: [ (asserts ".*auth.agentJwtSecretFile, services.paperclip.database.urlFile must be.*" c) ];
  };
  pathLiteralEnvironmentFiles = {
    config.services.paperclip.environmentFiles = [ /run/secrets/extra.env ];
    check = c: [ (asserts ".*environmentFiles must be absolute path strings.*" c) ];
  };

  # Assertion 1
  localTrustedNonLoopback = {
    config.services.paperclip.host = "0.0.0.0";
    check = c: [ (asserts ".*local_trusted.*loopback.*" c) ];
  };
  # Assertion 2
  publicNeedsUrl = {
    config.services.paperclip = { deploymentMode = "authenticated"; exposure = "public"; };
    check = c: [ (asserts ".*public.*publicUrl.*" c) ];
  };
  # Assertion 7
  noAdaptersEnv = {
    config.services.paperclip.environment.PAPERCLIP_ADAPTERS = "[]";
    check = c: [ (asserts ".*PAPERCLIP_ADAPTERS.*" c) ];
  };
  noRunnerEnv = {
    config.services.paperclip.environment.PAPERCLIP_RUNNER_BINARY = "/bin/x";
    check = c: [ (asserts ".*PAPERCLIP_RUNNER_BINARY.*" c) ];
  };
  # Warning 1
  rwPathsWarn = {
    config.systemd.services.paperclip.serviceConfig.ReadWritePaths = [ "/srv/repos" "-/home/" ];
    check = c: [ (clean c) (warns ".*ReadWritePaths.*/home.*" c) ];
  };
  rwPathsOk = {
    config.systemd.services.paperclip.serviceConfig.ReadWritePaths = "/srv/repos /var/lib/other";
    check = c: [ (eq "warnings" [ ] c.warnings) ];
  };

  # Adapter toggles
  adaptersNone = {
    config = { };
    check = c: [
      (eq "adapters file" "[]" (adaptersJson c))
      (is "no adapter CLI on PATH" (lib.all (p: !lib.elem (lib.getName p) [ "claude-code" "codex" "gemini-cli" ]) (svc c).path))
      (eq "no engine overrides" [ ] (lib.filter (k: (env c) ? ${k}) [ "CLAUDE_CODE_EXECUTABLE" "CODEX_PATH" "PAPERCLIP_RUNNER_BINARY" ]))
      (eq "no unsupported toggles" [ ] (lib.filter (k: c.services.paperclip.adapters ? ${k}) [ "paperclip_runner" "copilot" "copilot_local" "acpx_local" ]))
      (eq "no package on no-CLI types" [ ] (lib.filter (k: c.services.paperclip.adapters.${k} ? package)
        [ "cursor_cloud" "hermes_gateway" "openclaw_gateway" "process" "http" ]))
      (eq "package defaults" {
        codex_local = "codex"; gemini_local = "gemini-cli";
        opencode_local = "opencode"; pi_local = "pi-coding-agent";
      } (lib.mapAttrs (_: a: lib.getName a.package) (lib.getAttrs
        [ "codex_local" "gemini_local" "opencode_local" "pi_local" ] c.services.paperclip.adapters)))
      (eq "null defaults" [ null null ] (map (k: c.services.paperclip.adapters.${k}.package) [ "kimi_local" "grok_local" ]))
    ];
  };
  adaptersSome = {
    config = {
      nixpkgs.config = lib.mkForce { allowUnfreePredicate = p: lib.elem (lib.getName p) [ "paperclip" "claude-code" "cursor-cli" ]; };
      services.paperclip.adapters = {
        claude_local.enable = true; codex_local.enable = true; gemini_local.enable = true;
        cursor.enable = true; process.enable = true; hermes_gateway.enable = true;
      };
    };
    check = c: [
      (clean c)
      (eq "adapters file" (map (t: { adapterType = t; enabled = true; })
        [ "claude_local" "codex_local" "cursor" "gemini_local" "hermes_gateway" "process" ])
        (lib.sort (a: b: a.adapterType < b.adapterType) (builtins.fromJSON (adaptersJson c))))
      (is "CLIs on PATH" (lib.all (n: lib.any (p: lib.getName p == n) (svc c).path) [ "claude-code" "codex" "gemini-cli" ]))
      (is "node still on PATH" (lib.any (p: lib.getName p == "nodejs") (svc c).path))
      (is "cursor exposes bin/agent" (lib.any (p: builtins.pathExists "${p}/bin/agent") (svc c).path))
      (eq "no engine overrides" [ ] (lib.filter (k: (env c) ? ${k}) [ "CLAUDE_CODE_EXECUTABLE" "CODEX_PATH" "PAPERCLIP_RUNNER_BINARY" ]))
    ];
  };
  # Assertion 6
  adapterNullPackage = {
    config.services.paperclip.adapters = { grok_local.enable = true; kimi_local.enable = true; };
    check = c: [ (asserts ".*grok_local.*" c) (asserts ".*kimi_local.*" c) ];
  };
  adapterOperatorPackage = {
    config = { pkgs, ... }: { services.paperclip.adapters.kimi_local = { enable = true; package = pkgs.hello; }; };
    check = c: [ (clean c) (is "operator package on PATH" (lib.any (p: lib.getName p == "hello") (svc c).path)) ];
  };
  # Hermes
  hermesLocal = {
    config.services.paperclip.adapters.hermes_local.enable = true;
    check = c: [
      (clean c)
      # patchelf in our nixpkgs is not 0.19.2, so the default is minimal rebuilt with a no-op patchelf patch
      (eq "hermes_local default package is a hermes minimal" (lib.getName hermesMinimal) (lib.getName c.services.paperclip.adapters.hermes_local.package))
      (is "hermes_local default package is not upstream minimal" (hermesMinimal.drvPath != c.services.paperclip.adapters.hermes_local.package.drvPath))
      (is "hermes package on PATH" (lib.elem c.services.paperclip.adapters.hermes_local.package.drvPath (map (p: p.drvPath) (svc c).path)))
      (eq "HERMES_HOME" "/var/lib/paperclip/.hermes" (env c).HERMES_HOME)
      (eq "ollama untouched" false c.services.ollama.enable)
      (eq "adapters file" [ { adapterType = "hermes_local"; enabled = true; } ] (builtins.fromJSON (adaptersJson c)))
    ];
  };
  # Upstream's patchelf patch only applies to 0.19.2; every other version gets the no-op override (#24).
  hermesPatchelfGate = {
    config = { };
    check = _: [
      (is "patchelf 0.15.2: override" ((hermesWithPatchelf "0.15.2").drvPath != hermesMinimal.drvPath))
      (eq "patchelf 0.19.2: upstream minimal" hermesMinimal.drvPath (hermesWithPatchelf "0.19.2").drvPath)
      (is "patchelf 0.19.3: override" ((hermesWithPatchelf "0.19.3").drvPath != hermesMinimal.drvPath))
    ];
  };
  # Docs examples (README.md, docs/*.md): evaluated verbatim from the markdown.
  docLocalTrusted = {
    config = docModule ../README.md "local-trusted";
    check = c: [ (clean c) (eq "mode" "local_trusted" (env c).PAPERCLIP_DEPLOYMENT_MODE) (is "builds codex" (drvPaths c != [ ])) ];
  };
  docAuthenticated = {
    config = docModule ../README.md "authenticated";
    check = c: [
      (clean c)
      (eq "bind" "lan" (env c).PAPERCLIP_BIND)
      (eq "public url" "https://paperclip.example.com" (env c).PAPERCLIP_PUBLIC_URL)
      (eq "LoadCredential" [ "auth-secret:/run/secrets/paperclip-auth-secret" ] (sc c).LoadCredential)
    ];
  };
  docUnfree = {
    config = { lib, ... }@args: lib.mkMerge [
      (docModule ../README.md "unfree" args)
      { services.paperclip.adapters = { claude_local.enable = true; cursor.enable = true; }; }
    ];
    check = c: [ (clean c) (is "unfree CLIs evaluate" (builtins.length (drvPaths c) > 2)) ];
  };
  docAdapterOverride = {
    config = docModule ../docs/adapters.md "adapter-override";
    check = c: [ (clean c) (is "kimi package on PATH" (lib.any (p: lib.getName p == "hello") (svc c).path)) ];
  };
  docOllama = {
    config = docModule ../docs/hermes.md "ollama";
    check = c: [
      (clean c)
      (eq "ollama on" true c.services.ollama.enable)
      (eq "ctx" "65536" c.systemd.services.ollama.environment.OLLAMA_CONTEXT_LENGTH)
      (is "builds" (drvPaths c != [ ] && c.systemd.services.ollama.serviceConfig.ExecStart != ""))
    ];
  };
  docHermesEnv = {
    config = docModule ../docs/hermes.md "hermes-env";
    check = c: [ (clean c) (eq "safe root" "/var/lib/paperclip/instances/default/workspaces" (env c).HERMES_WRITE_SAFE_ROOT) ];
  };
  docHermesJson = {
    config = { };
    check = _: let j = builtins.fromJSON (docBlock ../docs/hermes.md "hermes-local-json"); in [
      (eq "quiet" true j.quiet)
      (eq "base url matches" (lib.last j.extraArgs) j.env.OPENAI_BASE_URL)
    ];
  };
  docExternalDb = {
    config = docModule ../docs/operations.md "external-db";
    check = c: [
      (clean c)
      (eq "LoadCredential" [ "database-url:/run/secrets/paperclip-db-url" ] (sc c).LoadCredential)
      (eq "no local postgres" false c.services.postgresql.enable)
    ];
  };
}
