{ lib, pkgs, ... }:

let
  packages = import ./packages.nix { inherit pkgs; };
  nodeServer = name:
    "${packages.node}/node_modules/.bin/${name}-mcp-server";

  localServers = {
    jira = {
      command = nodeServer "jira";
      entry = "mcp-jira";
      token = "JIRA_TOKEN";
      env.JIRA_URL = "https://jira.vk.team";
    };
    confluence = {
      command = nodeServer "confluence";
      entry = "mcp-confluence";
      token = "CONFLUENCE_TOKEN";
      env = {
        CONFLUENCE_URL = "https://confluence.vk.team";
        CONFLUENCE_EMAIL = "-";
      };
    };
    gitlab = {
      command = nodeServer "gitlab";
      entry = "mcp-gitlab";
      token = "GITLAB_TOKEN";
      env = {
        GITLAB_URL = "https://gitlab.corp.mail.ru";
        GITLAB_UPLOAD_ALLOWED_DIRS = "[]";
      };
    };
    yt = {
      command = "${packages.yt}/bin/mcp_yt_server";
      entry = "ytsaurus";
      token = "MCP_YT_TOKEN";
      env = { };
    };
  };

  remoteServers = {
    discovery-portal =
      "https://discovery-portal.vk.team/_discovery-portal-mcp/mcp";
    docs-vk-team = "https://mcp.aiflow.vk.team/mcp/rag-docs";
    nova = "https://one.vk.team/_agw/mcp-gateway/mcp";
    one-cloud = "https://mcp.cloud.vk.team/mcp";
    vkworkspace-assistant = "https://assistant.mail.ru/mcp/";
  };

  # Serialize vault unlocks when Codex starts several servers at once.
  # Run outside the checkout to avoid loading a project's .env.
  launcher = name: server: pkgs.writeShellApplication {
    name = "mcp-${name}";
    runtimeInputs = [ pkgs.rbw pkgs.util-linux ];
    text = ''
      cd ${pkgs.emptyDirectory}
      unset VK_AI_PROXY_TOKEN
      token=$(flock --close "$XDG_RUNTIME_DIR/mcp-rbw.lock" \
        rbw get ${server.entry} </dev/null)
      if [[ -z "$token" || "$token" == *[[:space:]]* ]]; then
        echo "Invalid Bitwarden token for ${server.entry}" >&2
        exit 1
      fi
      export ${server.token}="$token"
      exec ${server.command}
    '';
  };

  approvalMode = "writes";

  localServerConfig = name: server: ''
    [mcp_servers.${name}]
    command = "${lib.getExe (launcher name server)}"
    env_vars = [
      "XDG_RUNTIME_DIR", "DISPLAY", "XAUTHORITY", "DBUS_SESSION_BUS_ADDRESS"
    ]
    startup_timeout_sec = 90
    default_tools_approval_mode = ${builtins.toJSON approvalMode}
    [mcp_servers.${name}.env]
    MCP_OTEL_ENABLED = "false"
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList
      (key: value: "${key} = ${builtins.toJSON value}") server.env)}
  '';

  remoteServerConfig = name: url: ''
    [mcp_servers.${name}]
    url = ${builtins.toJSON url}
    default_tools_approval_mode = ${builtins.toJSON approvalMode}
  '';

  checker = pkgs.writeShellApplication {
    name = "check-mcp-updates";
    runtimeInputs = [ pkgs.python3 pkgs.libnotify ];
    text = ''
      exec python3 ${./check-updates.py} ${./package.json} ${./wheels.json}
    '';
  };
in
{
  environment.etc."codex/config.toml".text = lib.mkAfter
    (lib.concatStringsSep "\n" (
      lib.mapAttrsToList localServerConfig localServers
      ++ lib.mapAttrsToList remoteServerConfig remoteServers
    ));

  systemd.user.services.check-mcp-updates = {
    description = "Check for new work MCP releases";
    serviceConfig = {
      Type = "oneshot";
      ExecStart = lib.getExe checker;
    };
  };

  systemd.user.timers.check-mcp-updates = {
    wantedBy = [ "timers.target" ];
    timerConfig = {
      OnCalendar = "Mon..Fri *-*-* 11:00:00";
      AccuracySec = "1s";
    };
  };
}
