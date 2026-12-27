{ config, lib, pkgs, ... }:
let
  cfg = config.services.paperclip;
  stateDir = "/var/lib/paperclip";
  secretsDir = "${stateDir}/instances/default/secrets";

  # Same sets as the server's network-bind.js at the pinned version.
  isLoopback = h: lib.elem (lib.toLower h) [ "127.0.0.1" "localhost" "::1" ];
  bindMode =
    if isLoopback cfg.host then "loopback"
    else if lib.elem cfg.host [ "0.0.0.0" "::" ] then "lan"
    else "custom"; # the server takes the custom bind host from HOST

  # LoadCredential name -> { file (option value, null = absent); var (exported as) }.
  credentials = {
    auth-secret = { file = cfg.auth.secretFile; var = "BETTER_AUTH_SECRET"; };
    agent-jwt-secret = { file = cfg.auth.agentJwtSecretFile; var = "PAPERCLIP_AGENT_JWT_SECRET"; };
  };
  presentCredentials = lib.filterAttrs (_: c: c.file != null) credentials;
  # src: credential name -> shell word for the file to read.
  exportCredentials = src: lib.concatStrings (lib.mapAttrsToList (name: c: ''
    ${c.var}=$(< ${src name c})
    export ${c.var}
  '') presentCredentials);
  generatedJwtSecret = "${secretsDir}/agent-jwt-secret";

  # Secret-free config.json for the CLI only (bootstrap-ceo refuses to run without one); env wins over it.
  cliConfig = pkgs.writeText "paperclip-cli-config.json" (builtins.toJSON {
    "$meta" = { version = 1; updatedAt = "1970-01-01T00:00:00.000Z"; source = "configure"; };
    database.mode = "postgres";
    logging.mode = "file";
    server = { deploymentMode = "authenticated"; exposure = "private"; };
  });

  cli = pkgs.writeShellScriptBin "paperclip-cli" ''
    set -eu
    if [ "$(id -u)" -ne 0 ]; then echo "paperclip-cli: must be run as root" >&2; exit 1; fi
    set -a
    ${lib.toShellVars config.systemd.services.paperclip.environment}
    # shortcut: sourced as shell, which covers plain KEY=value systemd EnvironmentFile lines only.
    ${lib.concatMapStrings (f: ". ${lib.escapeShellArg f}\n") cfg.environmentFiles}
    set +a
    ${exportCredentials (_: c: lib.escapeShellArg c.file)}
    ${lib.optionalString (cfg.auth.agentJwtSecretFile == null) ''
      if [ -s ${generatedJwtSecret} ]; then
        PAPERCLIP_AGENT_JWT_SECRET=$(< ${generatedJwtSecret})
        export PAPERCLIP_AGENT_JWT_SECRET
      fi
    ''}
    export PAPERCLIP_CONFIG=${cliConfig}
    # -m keeps the env built above; runuser keeps peer auth working for the local DB.
    exec ${pkgs.util-linux}/bin/runuser -m -u paperclip -- ${cfg.package}/bin/paperclipai "$@"
  '';

  start = pkgs.writeShellScript "paperclip-start" ''
    set -eu
    ${exportCredentials (name: _: ''"$CREDENTIALS_DIRECTORY/${name}"'')}
    ${lib.optionalString (cfg.auth.agentJwtSecretFile == null) ''
      f=${generatedJwtSecret}
      if [ ! -s "$f" ]; then
        mkdir -p ${secretsDir}
        (umask 077; head -c 48 /dev/urandom | base64 -w0 > "$f.tmp" && mv "$f.tmp" "$f")
      fi
      PAPERCLIP_AGENT_JWT_SECRET=$(< "$f")
      export PAPERCLIP_AGENT_JWT_SECRET
    ''}
    # Realpath, not lib/paperclip/node_modules: the server only starts when argv[1] equals its own realpath.
    exec node ${cfg.package.deps}/node_modules/@paperclipai/server/dist/index.js
  '';

  # Warning 1: ReadWritePaths on sensitive roots.
  rwPaths = map (p: lib.removePrefix "-" p)
    (lib.concatMap (lib.splitString " ") (lib.toList (config.systemd.services.paperclip.serviceConfig.ReadWritePaths or [ ])));
  badRwPaths = lib.filter (p: lib.elem (if p == "/" then p else lib.removeSuffix "/" p) [ "/" "/etc" "/home" "/root" "/run" ]) rwPaths;
in
{
  options.services.paperclip = {
    enable = lib.mkEnableOption "Paperclip";
    package = lib.mkOption {
      type = lib.types.package;
      default = pkgs.callPackage ./package.nix { };
      defaultText = lib.literalExpression "pkgs.callPackage ./package.nix { }";
      description = "The Paperclip package (built with the consumer's nixpkgs).";
    };
    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Listen address (`HOST`). `PAPERCLIP_BIND` is derived from it.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 3100;
      description = "Listen port (`PORT`).";
    };
    deploymentMode = lib.mkOption {
      type = lib.types.enum [ "local_trusted" "authenticated" ];
      default = "local_trusted";
      description = "`PAPERCLIP_DEPLOYMENT_MODE`. `local_trusted` requires a loopback `host`.";
    };
    exposure = lib.mkOption {
      type = lib.types.enum [ "private" "public" ];
      default = "private";
      description = "`PAPERCLIP_DEPLOYMENT_EXPOSURE`.";
    };
    publicUrl = lib.mkOption {
      type = lib.types.nullOr lib.types.str;
      default = null;
      description = "`PAPERCLIP_PUBLIC_URL`. Required when `exposure = \"public\"`.";
    };
    auth.secretFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = "Absolute path (a string, not a Nix path literal) of a file holding `BETTER_AUTH_SECRET`, loaded with LoadCredential.";
    };
    auth.disableSignUp = lib.mkOption {
      type = lib.types.bool;
      default = false;
      description = "`PAPERCLIP_AUTH_DISABLE_SIGN_UP`. Set after the first admin exists.";
    };
    auth.agentJwtSecretFile = lib.mkOption {
      type = lib.types.nullOr lib.types.path;
      default = null;
      description = ''
        Absolute path (a string, not a Nix path literal) of a file holding `PAPERCLIP_AGENT_JWT_SECRET`,
        loaded with LoadCredential. When null, a secret is generated once into
        `${secretsDir}/` (mode 0600) and reused.
      '';
    };
    environmentFiles = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = "systemd `EnvironmentFile=`s, e.g. for provider keys or `DATABASE_URL`.";
    };
    environment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = { PAPERCLIP_DB_BACKUP_ENABLED = "false"; };
      description = "Extra environment for the unit. Overrides the module's values.";
    };
  };

  config = lib.mkIf cfg.enable {
    assertions = [
      {
        assertion = cfg.deploymentMode == "local_trusted" -> isLoopback cfg.host;
        message = "services.paperclip: deploymentMode = \"local_trusted\" requires a loopback host (127.0.0.1, localhost or ::1), got \"${cfg.host}\".";
      }
      {
        assertion = cfg.exposure == "public" -> cfg.publicUrl != null;
        message = "services.paperclip: exposure = \"public\" requires publicUrl.";
      }
      {
        assertion = !(cfg.environment ? PAPERCLIP_ADAPTERS || cfg.environment ? PAPERCLIP_RUNNER_BINARY);
        message = "services.paperclip.environment must not set PAPERCLIP_ADAPTERS or PAPERCLIP_RUNNER_BINARY (use the adapter toggles).";
      }
    ];

    warnings = lib.optional (badRwPaths != [ ])
      "services.paperclip: ReadWritePaths includes ${lib.concatStringsSep ", " badRwPaths}; every agent can write there (see docs/trust-model.md).";

    services.paperclip.environment = lib.mapAttrs (_: lib.mkDefault) {
      DATABASE_POOL_MAX = "10";
      DATABASE_DEDICATED_CONNECTION_MAX = "8";
    };

    environment.systemPackages = [ cli ];

    users.users.paperclip = {
      isSystemUser = true;
      group = "paperclip";
      home = stateDir;
    };
    users.groups.paperclip = { };

    systemd.services.paperclip = {
      description = "Paperclip";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      path = [ cfg.package.nodejs pkgs.git ];

      environment = {
        HOME = stateDir;
        PAPERCLIP_HOME = stateDir;
        PAPERCLIP_INSTANCE_ID = "default";
        PAPERCLIP_DEPLOYMENT_MODE = cfg.deploymentMode;
        PAPERCLIP_DEPLOYMENT_EXPOSURE = cfg.exposure;
        HOST = cfg.host;
        PAPERCLIP_BIND = bindMode;
        PORT = toString cfg.port;
        PAPERCLIP_MIGRATION_AUTO_APPLY = "true";
        PAPERCLIP_AUTH_DISABLE_SIGN_UP = lib.boolToString cfg.auth.disableSignUp;
      } // lib.optionalAttrs (cfg.publicUrl != null) {
        PAPERCLIP_PUBLIC_URL = cfg.publicUrl;
      } // cfg.environment;

      serviceConfig = {
        Type = "notify";
        NotifyAccess = "all";
        ExecStart = start;
        User = "paperclip";
        Group = "paperclip";
        StateDirectory = "paperclip";
        StateDirectoryMode = "0700";
        WorkingDirectory = stateDir;
        UMask = "0077";
        LoadCredential = lib.mapAttrsToList (name: c: "${name}:${c.file}") presentCredentials;
        EnvironmentFile = cfg.environmentFiles;
        Restart = "on-failure";
        KillMode = "mixed";
        TimeoutStopSec = 300;
        TasksMax = 2048;

        # Off on purpose: MemoryDenyWriteExecute (V8 JIT), SystemCallFilter,
        # RestrictNamespaces, PrivateUsers (agent sandboxes need namespaces).
        ProtectSystem = "strict";
        ProtectHome = true;
        PrivateTmp = true;
        PrivateDevices = true;
        NoNewPrivileges = true;
        CapabilityBoundingSet = "";
        AmbientCapabilities = "";
        ProtectKernelTunables = true;
        ProtectKernelModules = true;
        ProtectKernelLogs = true;
        ProtectControlGroups = true;
        ProtectClock = true;
        RestrictSUIDSGID = true;
        LockPersonality = true;
        RestrictAddressFamilies = [ "AF_UNIX" "AF_INET" "AF_INET6" "AF_NETLINK" ];
      };
    };
  };
}
