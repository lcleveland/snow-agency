# Each case: config = module config merged over a base with enable = true; check = config -> [ result ].
# Expected values are literals from docs/spec.md, not recomputed from the module.
{ lib, is, eq, asserts, clean, warns }:
let
  svc = c: c.systemd.services.paperclip;
  sc = c: (svc c).serviceConfig;
  env = c: (svc c).environment;
  script = c: builtins.readFile (sc c).ExecStart; # builds the tiny wrapper (IFD)
  contains = msg: needle: hay: is "${msg}: '${needle}' not found" (lib.hasInfix needle hay);
  lacks = msg: needle: hay: is "${msg}: '${needle}' should be absent" (!lib.hasInfix needle hay);
  cliPkg = c: lib.findFirst (p: lib.getName p == "paperclip-cli") null c.environment.systemPackages;
  cli = c: builtins.readFile "${cliPkg c}/bin/paperclip-cli";
  cliConfig = c: builtins.fromJSON (builtins.readFile
    (builtins.head (builtins.match ".*PAPERCLIP_CONFIG=([^ ;'\n]+).*" (cli c))));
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
      } (removeAttrs (env c) [ "PATH" "LOCALE_ARCHIVE" "TZDIR" ]))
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
      environment.DATABASE_URL = "postgres://u@/db?host=/run/postgresql";
    };
    check = c: [
      (clean c)
      (eq "LoadCredential" [ "auth-secret:/run/secrets/auth" ] (sc c).LoadCredential)
      (contains "reads auth credential" ''$CREDENTIALS_DIRECTORY/auth-secret'' (script c))
      (contains "exports auth secret" "export BETTER_AUTH_SECRET" (script c))
      (eq "PAPERCLIP_AUTH_DISABLE_SIGN_UP" "true" (env c).PAPERCLIP_AUTH_DISABLE_SIGN_UP)
      (contains "cli reads auth secret file" "/run/secrets/auth" (cli c))
      (contains "cli exports auth secret" "export BETTER_AUTH_SECRET" (cli c))
      (contains "cli exports unit DATABASE_URL" "DATABASE_URL='postgres://u@/db?host=/run/postgresql'" (cli c))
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
}
