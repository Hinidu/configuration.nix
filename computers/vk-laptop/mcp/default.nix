{ lib, pkgs, ... }:

let
  packages = import ./packages.nix { inherit pkgs; };
  nodeServer = name:
    "${packages.node}/node_modules/.bin/${name}-mcp-server";

  # Allow only reviewed reads. New tools stay disabled on upgrade.
  servers = {
    jira = {
      command = nodeServer "jira";
      entry = "mcp-jira";
      token = "JIRA_TOKEN";
      env.JIRA_URL = "https://jira.vk.team";
      tools = [
        "get_issue"
        "get_issue_comments"
        "get_issue_confluence_mentions"
        "get_issue_transitions"
        "get_project_issues"
        "get_user_info"
        "get_fields"
        "list_issue_attachments"
        "search_issues"
        "search_issues_page"
      ];
    };
    confluence = {
      command = nodeServer "confluence";
      entry = "mcp-confluence";
      token = "CONFLUENCE_TOKEN";
      env = {
        CONFLUENCE_URL = "https://confluence.vk.team";
        CONFLUENCE_EMAIL = "-";
      };
      tools = [
        "confluence_advanced_search"
        "confluence_cql_search"
        "confluence_get_current_user"
        "confluence_get_footer_comments"
        "confluence_get_inline_comments"
        "confluence_get_page"
        "confluence_get_page_source"
        "confluence_get_page_versions"
        "confluence_list_attachments"
        "confluence_list_spaces"
        "confluence_read_attachment_text"
        "confluence_search_pages"
        "confluence_search_users"
      ];
    };
    gitlab = {
      command = nodeServer "gitlab";
      entry = "mcp-gitlab";
      token = "GITLAB_TOKEN";
      env = {
        GITLAB_URL = "https://gitlab.corp.mail.ru";
        GITLAB_UPLOAD_ALLOWED_DIRS = "[]";
      };
      tools = [
        "get_branch_diff"
        "get_commits"
        "get_job_log"
        "get_merge_request"
        "get_merge_request_approvals"
        "get_merge_request_dependencies"
        "get_merge_request_discussions"
        "get_merge_request_note"
        "get_pipeline"
        "get_pipeline_jobs"
        "get_pipelines"
        "get_project_info"
        "get_repository_file_raw"
        "list_merge_requests_page"
        "search_users"
      ];
    };
    yt = {
      command = "${packages.yt}/bin/mcp_yt_server";
      entry = "ytsaurus";
      token = "MCP_YT_TOKEN";
      env = { };
      tools = [
        "check_is_paths_exist"
        "check_permission"
        "common_client_get_table_schema"
        "common_client_read_table"
        "common_client_sample_static_table"
        "common_client_whoami"
        "find"
        "get_account_property"
        "get_attributes_account"
        "get_attributes_account_limits_disk"
        "get_attributes_bundle"
        "get_attributes_pool"
        "list_dir"
      ];
    };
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

  serverConfig = name: server: ''
    [mcp_servers.${name}]
    command = "${lib.getExe (launcher name server)}"
    env_vars = [
      "XDG_RUNTIME_DIR", "DISPLAY", "XAUTHORITY", "DBUS_SESSION_BUS_ADDRESS"
    ]
    startup_timeout_sec = 90
    enabled_tools = ${builtins.toJSON server.tools}
    [mcp_servers.${name}.env]
    MCP_OTEL_ENABLED = "false"
    ${lib.concatStringsSep "\n" (lib.mapAttrsToList
      (key: value: "${key} = ${builtins.toJSON value}") server.env)}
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
    (lib.concatStringsSep "\n" (lib.mapAttrsToList serverConfig servers));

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
