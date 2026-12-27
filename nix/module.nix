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
    agent-jwt-secret = { file = cfg.auth.agentJwtSecretFile; var = "PAPERCLIP_AGENT_JWT_SECRET"; };
  };
  presentCredentials = lib.filterAttrs (_: c: c.file != null) credentials;

  start = pkgs.writeShellScript "paperclip-start" ''
    set -eu
    ${lib.concatStrings (lib.mapAttrsToList (name: c: ''
      ${c.var}=$(< "$CREDENTIALS_DIRECTORY/${name}")
      export ${c.var}
    '') presentCredentials)}
    ${lib.optionalString (cfg.auth.agentJwtSecretFile == null) ''
      f=${secretsDir}/agent-jwt-secret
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

  # Adapter toggles: type -> `package` option (null = the type has no CLI, so no option).
  adapterPkg = default: text: lib.mkOption {
    type = lib.types.nullOr lib.types.package;
    inherit default;
    defaultText = lib.literalExpression text;
    description = "CLI put on the unit `PATH`.";
  };
  # nixpkgs ships `cursor-agent`; the adapter's default command is `agent`.
  cursorAgent = pkgs.symlinkJoin {
    name = "cursor-agent";
    paths = [ pkgs.cursor-cli ];
    postBuild = "ln -s cursor-agent $out/bin/agent";
  };
  adapterTypes = {
    claude_local = adapterPkg pkgs.claude-code "pkgs.claude-code";
    codex_local = adapterPkg pkgs.codex "pkgs.codex";
    gemini_local = adapterPkg pkgs.gemini-cli "pkgs.gemini-cli";
    kimi_local = adapterPkg null "null";
    grok_local = adapterPkg null "null";
    opencode_local = adapterPkg pkgs.opencode "pkgs.opencode";
    pi_local = adapterPkg pkgs.pi-coding-agent "pkgs.pi-coding-agent";
    cursor = adapterPkg cursorAgent "pkgs.cursor-cli wrapped to expose bin/agent";
    hermes_local = adapterPkg null "null"; # placeholder: the Hermes ticket sets the hermes-agent default
    cursor_cloud = null;
    hermes_gateway = null;
    openclaw_gateway = null;
    process = null;
    http = null;
  };
  enabledAdapters = lib.filterAttrs (_: a: a.enable) cfg.adapters;
  nullPackageAdapters = lib.attrNames (lib.filterAttrs (_: a: a ? package && a.package == null) enabledAdapters);
  adaptersFile = pkgs.writeText "paperclip-adapters.json"
    (builtins.toJSON (lib.mapAttrsToList (type: _: { adapterType = type; enabled = true; }) enabledAdapters));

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
    adapters = lib.mapAttrs (type: package:
      { enable = lib.mkEnableOption "the `${type}` adapter (adds it to the allowlist and its CLI to `PATH`)"; }
      // lib.optionalAttrs (package != null) { inherit package; }) adapterTypes;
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
      {
        assertion = nullPackageAdapters == [ ];
        message = "services.paperclip.adapters: enabled adapters need a package: ${lib.concatMapStringsSep ", " (t: "adapters.${t}.package") nullPackageAdapters}.";
      }
    ];

    warnings = lib.optional (badRwPaths != [ ])
      "services.paperclip: ReadWritePaths includes ${lib.concatStringsSep ", " badRwPaths}; every agent can write there (see docs/trust-model.md).";

    services.paperclip.environment = lib.mapAttrs (_: lib.mkDefault) {
      DATABASE_POOL_MAX = "10";
      DATABASE_DEDICATED_CONNECTION_MAX = "8";
    };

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
      path = [ cfg.package.nodejs pkgs.git ]
        ++ lib.filter (p: p != null) (lib.mapAttrsToList (_: a: a.package or null) enabledAdapters);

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
        PAPERCLIP_ADAPTERS_FILE = "${adaptersFile}";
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
