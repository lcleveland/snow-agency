{ config, lib, pkgs, ... }:
let
  cfg = config.services.paperclip;
  db = cfg.database;
  pg = config.services.postgresql;
  stateDir = "/var/lib/paperclip";
  ollama = config.services.ollama;
  ollamaHost = if lib.elem ollama.host [ "" "0.0.0.0" "::" "[::]" ] then "127.0.0.1"
    else if lib.hasInfix ":" ollama.host && !lib.hasPrefix "[" ollama.host then "[${ollama.host}]" else ollama.host;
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
    database-url = { file = if db.createLocally then null else db.urlFile; var = "DATABASE_URL"; };
    agent-jwt-secret = { file = cfg.auth.agentJwtSecretFile; var = "PAPERCLIP_AGENT_JWT_SECRET"; };
  };
  presentCredentials = lib.filterAttrs (_: c: c.file != null) credentials;
  # src: credential name -> shell word for the file to read.
  exportCredentials = src: lib.concatStrings (lib.mapAttrsToList (name: c: ''
    ${c.var}=$(< ${src name c})
    export ${c.var}
  '') presentCredentials);
  generatedJwtSecret = "${secretsDir}/agent-jwt-secret";
  provisionAdmin = cfg.deploymentMode == "authenticated";
  adminCredentials = credentials // lib.optionalAttrs (cfg.auth.admin.passwordFile != null) {
    admin-password = { file = cfg.auth.admin.passwordFile; };
  };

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
    # shortcut: sourced as shell, so quoting, `$` expansion and line continuations differ from systemd's
    # EnvironmentFile parser; fine for plain KEY=value lines, parse like systemd if users need more.
    # (No `-` optional-file prefix to handle: types.path rejects it.)
    ${lib.concatMapStrings (f: ". ${lib.escapeShellArg f}\n") cfg.environmentFiles}
    set +a
    ${exportCredentials (_: c: lib.escapeShellArg c.file)}
    ${lib.optionalString (cfg.auth.agentJwtSecretFile == null) ''
      if [ -s ${lib.escapeShellArg generatedJwtSecret} ]; then
        PAPERCLIP_AGENT_JWT_SECRET=$(< ${lib.escapeShellArg generatedJwtSecret})
        export PAPERCLIP_AGENT_JWT_SECRET
      fi
    ''}
    export PAPERCLIP_CONFIG=${cliConfig}
    # -m keeps the env built above; runuser keeps peer auth working for the local DB.
    exec ${pkgs.util-linux}/bin/runuser -m -u paperclip -- ${cfg.package}/bin/paperclipai "$@"
  '';

  # Unit-side env setup shared by the server and paperclip-admin, so both see the same secrets.
  unitEnv = ''
    set -eu
    ${exportCredentials (name: _: ''"$CREDENTIALS_DIRECTORY/${name}"'')}
    ${lib.optionalString (cfg.auth.agentJwtSecretFile == null) ''
      f=${lib.escapeShellArg generatedJwtSecret}
      if [ ! -s "$f" ]; then
        mkdir -p ${lib.escapeShellArg secretsDir}
        (umask 077; head -c 48 /dev/urandom | base64 -w0 > "$f.tmp" && mv "$f.tmp" "$f")
      fi
      PAPERCLIP_AGENT_JWT_SECRET=$(< "$f")
      export PAPERCLIP_AGENT_JWT_SECRET
    ''}
  '';
  serverDist = "${cfg.package.deps}/node_modules/@paperclipai/server/dist";

  start = pkgs.writeShellScript "paperclip-start" ''
    ${unitEnv}
    # Realpath, not lib/paperclip/node_modules: the server only starts when argv[1] equals its own realpath.
    exec node ${serverDist}/index.js
  '';

  provision = pkgs.writeShellScript "paperclip-admin" ''
    ${unitEnv}
    ${lib.optionalString (cfg.auth.admin.passwordFile != null) ''
      PAPERCLIP_ADMIN_PASSWORD_FILE="$CREDENTIALS_DIRECTORY/admin-password"
      export PAPERCLIP_ADMIN_PASSWORD_FILE
    ''}
    exec node ${./provision-admin.mjs} ${serverDist}
  '';

  # Adapter toggles: type -> `package` option (null = the type has no CLI, so no option).
  adapterPkg = default: defaultText: lib.mkOption {
    type = lib.types.nullOr lib.types.package;
    inherit default;
    defaultText = lib.literalExpression defaultText;
    description = "CLI put on the unit `PATH`.";
  };
  # nixpkgs ships `cursor-agent`; the adapter's default command is `agent`.
  cursorCliAgent = pkgs.symlinkJoin {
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
    cursor = adapterPkg cursorCliAgent "pkgs.cursor-cli wrapped to expose bin/agent";
    cursor_cloud = null;
    paperclip_runner = null; # GitHub Copilot and other runner providers; needs nix-ld (#42)
    openclaw_gateway = null;
    process = null;
    http = null;
  };
  enabledAdapters = lib.filterAttrs (_: a: a.enable) cfg.adapters;
  # OpenCode on Ollama: wrap `opencode` so each run sees the context Ollama serves, not the model's native max.
  opencodeOllamaLimits = pkg: pkgs.writeTextFile {
    name = "opencode-ollama-limits";
    destination = "/bin/opencode";
    executable = true;
    text = ''
      #!${pkgs.runtimeShell}
      OLLAMA_URL=${lib.escapeShellArg "http://${ollamaHost}:${toString ollama.port}"}
      OLLAMA_DEFAULT_CONTEXT=${lib.escapeShellArg (ollama.environmentVariables.OLLAMA_CONTEXT_LENGTH or "")}
      OPENCODE_BIN=${lib.getExe' pkg "opencode"}
      PATH=${lib.makeBinPath [ pkgs.curl pkgs.jq ]}:$PATH
      source ${./opencode-ollama-limits.sh}
    '';
  };
  # Inline OpenCode config; only OpenCode reads it.
  opencodeConfig = lib.optionalAttrs cfg.adapters.opencode_local.enable (
    # Ollama provider so Add Agent lists every pulled model as ollama/<name>.
    lib.optionalAttrs ollama.enable {
      provider.ollama = {
        npm = "@ai-sdk/openai-compatible";
        name = "Ollama";
        options.baseURL = "http://${ollamaHost}:${toString ollama.port}/v1";
      };
    } // lib.optionalAttrs (cfg.adapters.opencode_local.webSearch != null) {
      websearch.provider = cfg.adapters.opencode_local.webSearch;
    });
  adapterPath = type: a: if type == "opencode_local" && ollama.enable && a.package != null then opencodeOllamaLimits a.package else a.package or null;
  nullPackageAdapters = lib.attrNames (lib.filterAttrs (_: a: a ? package && a.package == null) enabledAdapters);
  adaptersFile = pkgs.writeText "paperclip-adapters.json"
    (builtins.toJSON (lib.mapAttrsToList (type: _: { adapterType = type; enabled = true; }) enabledAdapters));

  # File options given as Nix path literals (types.path accepts them; interpolating copies them to the store).
  pathLiteralOptions = map (o: "services.paperclip.${o.name}") (lib.filter (o: lib.any builtins.isPath o.values) [
    { name = "auth.secretFile"; values = [ cfg.auth.secretFile ]; }
    { name = "auth.agentJwtSecretFile"; values = [ cfg.auth.agentJwtSecretFile ]; }
    { name = "database.urlFile"; values = [ db.urlFile ]; }
    { name = "environmentFiles"; values = cfg.environmentFiles; }
    { name = "auth.admin.passwordFile"; values = [ cfg.auth.admin.passwordFile ]; }
  ]);

  # Headless browser: one long-running Playwright MCP (Paperclip's stdio connections respawn per tool call,
  # which would lose the page), on the full Chromium of its own Playwright, with one persistent profile.
  browserProfile = "${stateDir}/browser";
  browserChrome = ''chrome=$(echo ${pkgs.playwright-driver.browsers-chromium}/chromium-*/chrome-linux*/chrome)'';
  browserStart = pkgs.writeShellScript "paperclip-browser-start" ''
    ${browserChrome}
    # Env, not --user-data-dir: the nixpkgs wrapper forces isolated mode (no profile) unless this var is set.
    export PLAYWRIGHT_MCP_USER_DATA_DIR=${browserProfile}
    exec ${lib.getExe cfg.browser.package} --headless --executable-path "$chrome" --shared-browser-context \
      --host 127.0.0.1 --port ${toString cfg.browser.port} --output-dir ${stateDir}/browser-output
  '';
  # Root-only: stops the service (one Chrome per profile), opens the profile with DevTools on loopback for
  # signing in through chrome://inspect, and starts the service again on exit.
  browserLogin = pkgs.writeShellScriptBin "paperclip-browser-login" ''
    set -eu
    if [ "$(id -u)" -ne 0 ]; then echo "paperclip-browser-login: must be run as root" >&2; exit 1; fi
    port=''${1:-9222}
    ${browserChrome}
    systemctl stop paperclip-browser.service
    trap 'systemctl start paperclip-browser.service' EXIT
    echo "Browser MCP stopped. Profile ${browserProfile}, DevTools on 127.0.0.1:$port (any local user can reach it while this runs)."
    echo "From your PC: ssh -L $port:127.0.0.1:$port <this host>, then chrome://inspect, Configure -> localhost:$port, inspect the tab."
    echo "Sign in, then Ctrl-C to start the browser MCP again."
    ${pkgs.util-linux}/bin/runuser -u paperclip -- env HOME=${stateDir} "$chrome" --headless=new --no-first-run \
      --user-data-dir=${browserProfile} --remote-debugging-address=127.0.0.1 --remote-debugging-port="$port" about:blank || true
  '';

  # Shared by the server and the browser unit.
  # Off on purpose: MemoryDenyWriteExecute (V8 JIT), SystemCallFilter,
  # RestrictNamespaces, PrivateUsers (agent sandboxes need namespaces).
  hardening = {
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
      description = "The Paperclip package (built with the consumer's nixpkgs). An override must expose `passthru.deps` (the node_modules FOD) and `passthru.nodejs`.";
    };
    host = lib.mkOption {
      type = lib.types.str;
      default = "127.0.0.1";
      description = "Listen address (`HOST`). `PAPERCLIP_BIND` is derived from it. Upstream binds IPv4 only: any loopback host (incl. `::1`) binds 127.0.0.1 and `::` binds 0.0.0.0; other addresses or hostnames are passed to listen as-is.";
    };
    port = lib.mkOption {
      type = lib.types.port;
      default = 3100;
      description = "Listen port (`PORT`).";
    };
    deploymentMode = lib.mkOption {
      type = lib.types.enum [ "local_trusted" "authenticated" ];
      default = "authenticated";
      description = "`PAPERCLIP_DEPLOYMENT_MODE`. `authenticated` provisions the admin (`auth.admin`) before the server starts. `local_trusted` requires a loopback `host` and only lets processes running as `paperclip` use the board (warned).";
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
    claudeUsageBilled = lib.mkEnableOption ''
      recording Claude Code's reported cost for browser-login (subscription) Claude runs as subscription
      usage charges, which count toward budgets. Only correct when the Claude account bills all usage at API
      list rates (usage-based Enterprise); on Pro/Max or seats with included usage it overstates spend (#36)'';
    persistedPaths = lib.mkOption {
      type = lib.types.listOf lib.types.str;
      readOnly = true;
      default = [ stateDir ] ++ lib.optional db.createLocally pg.dataDir;
      defaultText = lib.literalExpression ''[ "/var/lib/paperclip" ] ++ lib.optional database.createLocally config.services.postgresql.dataDir'';
      description = "State to keep across reboots on an ephemeral root (impermanence). Read-only; the module does not set up persistence, so add this list to your persistence directories.";
    };
    auth.disableSignUp = lib.mkOption {
      type = lib.types.bool;
      default = true;
      description = "`PAPERCLIP_AUTH_DISABLE_SIGN_UP`. The admin is provisioned by `paperclip-admin.service`, so sign-up is off by default.";
    };
    auth.admin = {
      email = lib.mkOption {
        type = lib.types.str;
        default = "admin@paperclip.local";
        description = "Email (login) of the admin that `paperclip-admin.service` creates and makes instance admin before the server starts (authenticated mode). Changing it adds a new admin; the old one is kept.";
      };
      name = lib.mkOption {
        type = lib.types.nullOr lib.types.str;
        default = null;
        description = "Display name of the admin. Null means the email.";
      };
      passwordFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = ''
          Absolute path (a string, not a Nix path literal, not under /nix/store) of a file holding the admin's
          initial password, loaded with LoadCredential. Used only when the admin user is created; later changes
          go through the UI. When null, a password is generated once into `${secretsDir}/admin-password`
          (mode 0600); read it with `sudo cat`.
        '';
      };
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
    database = {
      createLocally = lib.mkOption {
        type = lib.types.bool;
        default = true;
        description = "Provision a local PostgreSQL DB with peer auth.";
      };
      name = lib.mkOption {
        type = lib.types.str;
        default = "paperclip";
        description = "Local DB name. Must equal `database.user` in local mode (nixpkgs `ensureDBOwnership`); unused in external mode.";
      };
      user = lib.mkOption {
        type = lib.types.str;
        default = "paperclip";
        description = "Local DB role. Must equal the system user.";
      };
      urlFile = lib.mkOption {
        type = lib.types.nullOr lib.types.path;
        default = null;
        description = "External mode: absolute path of a file holding `DATABASE_URL`, loaded with LoadCredential.";
      };
    };
    environmentFiles = lib.mkOption {
      type = lib.types.listOf lib.types.path;
      default = [ ];
      description = "systemd `EnvironmentFile=`s, e.g. for provider keys or `DATABASE_URL`.";
    };
    adapters = lib.mapAttrs (type: package:
      { enable = lib.mkEnableOption "the `${type}` adapter (adds it to the allowlist and its CLI to `PATH`)"; }
      // lib.optionalAttrs (package != null) { inherit package; }
      // lib.optionalAttrs (type == "opencode_local") {
        webSearch = lib.mkOption {
          type = lib.types.nullOr (lib.types.enum [ "exa" "firecrawl" "parallel" "tavily" "tinyfish" "random" ]);
          default = null;
          example = "exa";
          description = ''
            Provider for OpenCode's built-in `websearch` tool, for every model including local ones. `exa`
            works without a key (rate limited); put `<PROVIDER>_API_KEY` (e.g. `EXA_API_KEY`) in
            `environmentFiles` for higher limits. null leaves OpenCode's default.'';
        };
      }) adapterTypes;
    browser = {
      enable = lib.mkEnableOption ''
        `paperclip-browser.service`: a headless Chromium behind Playwright MCP at
        `http://127.0.0.1:<browser.port>/mcp`, with one persistent profile in `${browserProfile}`. Add it in
        Paperclip as a remote MCP connection and assign it per agent. Also adds the root-only
        `paperclip-browser-login` for signing in to sites'';
      package = lib.mkPackageOption pkgs "playwright-mcp" { };
      port = lib.mkOption {
        type = lib.types.port;
        default = 8931;
        description = "Loopback port of the browser MCP. Any local user can reach it (no auth).";
      };
    };
    environment = lib.mkOption {
      type = lib.types.attrsOf lib.types.str;
      default = { };
      example = { PAPERCLIP_DB_BACKUP_ENABLED = "false"; };
      description = "Extra environment for the unit. Overrides the module's values.";
    };
  };

  config = lib.mkIf cfg.enable {
    # paperclip-runnerd and the pinned Copilot binary are generic glibc executables (#42).
    programs.nix-ld.enable = lib.mkIf cfg.adapters.paperclip_runner.enable true;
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
      {
        assertion = db.createLocally -> db.user == "paperclip";
        message = "services.paperclip: database.createLocally requires database.user = \"paperclip\" (peer auth maps the system user to the DB role), got \"${db.user}\".";
      }
      {
        assertion = db.createLocally -> db.name == db.user;
        message = "services.paperclip: database.createLocally requires database.name to equal database.user (nixpkgs ensureDBOwnership only grants a database named after the role), got \"${db.name}\".";
      }
      {
        assertion = !db.createLocally -> db.urlFile != null;
        message = "services.paperclip: database.createLocally = false requires database.urlFile.";
      }
      {
        assertion = db.createLocally -> lib.versionAtLeast pg.package.version "15";
        message = "services.paperclip: the local database needs PostgreSQL >= 15 (migrations use NULLS NOT DISTINCT), but services.postgresql.package is ${pg.package.version}. Set services.postgresql.package (and migrate the cluster); this module never sets it.";
      }
      {
        assertion = pathLiteralOptions == [ ];
        message = "services.paperclip: ${lib.concatStringsSep ", " pathLiteralOptions} must be absolute path strings (\"/run/secrets/x\"), not Nix path literals, which copy the secret into the world-readable store.";
      }
      {
        assertion = cfg.auth.admin.passwordFile == null || !lib.hasPrefix "${builtins.storeDir}/" (toString cfg.auth.admin.passwordFile);
        message = "services.paperclip: auth.admin.passwordFile must not be under ${builtins.storeDir}/ (the store is world-readable).";
      }
    ];

    warnings = lib.optional (badRwPaths != [ ])
      "services.paperclip: ReadWritePaths includes ${lib.concatStringsSep ", " badRwPaths}; every agent can write there (see docs/trust-model.md)."
      ++ lib.optional (cfg.deploymentMode == "local_trusted")
      "services.paperclip: deploymentMode = \"local_trusted\" only lets processes running as paperclip (e.g. paperclip-cli) use the board; the web UI returns 403 for everyone else. Use \"authenticated\" (the default) for browser access.";

    services.paperclip.environment = lib.mapAttrs (_: lib.mkDefault) ({
      DATABASE_POOL_MAX = "10";
      DATABASE_DEDICATED_CONNECTION_MAX = "8";
      # A newer pg_dump dumps older servers; backup-lib falls back to its JS dumper on failure.
      # External: newest major if the consumer's nixpkgs has it (pg_dump refuses newer servers), else the default.
      # shortcut: newest major named by hand, bump to _20 when nixpkgs adds it.
    } // lib.optionalAttrs (!db.createLocally) {
      PAPERCLIP_PG_DUMP_PATH = "${pkgs.postgresql_19 or pkgs.postgresql}/bin/pg_dump";
    } // lib.optionalAttrs cfg.claudeUsageBilled {
      PAPERCLIP_CLAUDE_USAGE_BILLED = "1";
    } // lib.optionalAttrs (opencodeConfig != { }) {
      OPENCODE_CONFIG_CONTENT = builtins.toJSON opencodeConfig;
    });

    services.postgresql = lib.mkIf db.createLocally {
      enable = true;
      ensureDatabases = [ db.name ];
      ensureUsers = [{ name = db.user; ensureDBOwnership = true; }];
    };

    environment.systemPackages = [ cli ] ++ lib.optional cfg.browser.enable browserLogin;

    users.users.paperclip = {
      isSystemUser = true;
      group = "paperclip";
      home = stateDir;
    };
    users.groups.paperclip = { };

    systemd.services.paperclip = {
      description = "Paperclip";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ] ++ lib.optional db.createLocally "postgresql.target";
      wants = [ "network-online.target" ];
      requires = lib.optional db.createLocally "postgresql.target";
      # python3Minimal: browser sign-in (Connect a model) spawns `python3 -u -c <pty bridge>`; stdlib only.
      # curl, jq: the bundled Paperclip skills call the API with them (#34).
      path = [ cfg.package.nodejs pkgs.git pkgs.python3Minimal pkgs.curl pkgs.jq ]
        ++ lib.filter (p: p != null) (lib.mapAttrsToList adapterPath enabledAdapters);

      environment = {
        HOME = stateDir;
        SHELL = "${pkgs.bash}/bin/bash"; # agent shell tools read $SHELL; systemd sets it to the user's nologin (#33)
        PAPERCLIP_HOME = stateDir;
        PAPERCLIP_INSTANCE_ID = "default";
        PAPERCLIP_DEPLOYMENT_MODE = cfg.deploymentMode;
        PAPERCLIP_DEPLOYMENT_EXPOSURE = cfg.exposure;
        HOST = cfg.host;
        PAPERCLIP_BIND = bindMode;
        PORT = toString cfg.port;
        PAPERCLIP_MIGRATION_AUTO_APPLY = "true";
        PAPERCLIP_AUTH_DISABLE_SIGN_UP = lib.boolToString cfg.auth.disableSignUp;
        PAPERCLIP_ADAPTERS_FILE = "${adaptersFile}";
      } // lib.optionalAttrs db.createLocally {
        # Socket via PGHOST/PGUSER: Node's URL parser rejects userinfo with an empty host, and postgres.js ignores ?host=.
        # shortcut: assumes the default socket dir; derive from unix_socket_directories if an operator changes it.
        DATABASE_URL = "postgres:///${db.name}";
        PGHOST = "/run/postgresql";
        PGUSER = db.user;
        PAPERCLIP_PG_DUMP_PATH = "${pg.package}/bin/pg_dump"; # fixed here; mkDefault only for external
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
      } // hardening;
    };

    # Not tied to paperclip.service: restarting the server keeps the browser and its open pages.
    systemd.services.paperclip-browser = lib.mkIf cfg.browser.enable {
      description = "Paperclip headless browser (Playwright MCP)";
      wantedBy = [ "multi-user.target" ];
      after = [ "network-online.target" ];
      wants = [ "network-online.target" ];
      environment.HOME = stateDir;
      serviceConfig = {
        ExecStart = browserStart;
        User = "paperclip";
        Group = "paperclip";
        StateDirectory = "paperclip";
        StateDirectoryMode = "0700";
        WorkingDirectory = stateDir;
        UMask = "0077";
        Restart = "on-failure";
      } // hardening;
    };

    # Seeds the admin before the port opens (no claim race, no claim URL). Fail-open: the server
    # only Wants it, so it still starts if provisioning fails.
    systemd.services.paperclip-admin = lib.mkIf provisionAdmin (let server = config.systemd.services.paperclip; in {
      description = "Paperclip admin provisioning";
      wantedBy = [ "paperclip.service" ];
      before = [ "paperclip.service" ];
      partOf = [ "paperclip.service" ];
      inherit (server) after wants requires;
      path = [ cfg.package.nodejs ];
      # Same env as the server (incl. operator overrides); NixOS sets PATH etc. per unit.
      environment = removeAttrs server.environment [ "PATH" "LOCALE_ARCHIVE" "TZDIR" ] // {
        PAPERCLIP_ADMIN_EMAIL = cfg.auth.admin.email;
        PAPERCLIP_ADMIN_NAME = if cfg.auth.admin.name == null then cfg.auth.admin.email else cfg.auth.admin.name;
      } // lib.optionalAttrs (cfg.auth.admin.passwordFile == null) {
        PAPERCLIP_ADMIN_PASSWORD_FILE = "${secretsDir}/admin-password";
        PAPERCLIP_ADMIN_PASSWORD_GENERATE = "1";
      };
      # Same user, state dir, credentials and hardening as the server.
      serviceConfig = removeAttrs server.serviceConfig [ "Type" "NotifyAccess" "ExecStart" "Restart" "KillMode" "TimeoutStopSec" ] // {
        Type = "oneshot";
        ExecStart = provision;
        LoadCredential = lib.mapAttrsToList (name: c: "${name}:${c.file}") (lib.filterAttrs (_: c: c.file != null) adminCredentials);
      };
    });
  };
}
