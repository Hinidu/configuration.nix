{ lib, pkgs, ... }:

let
  codex = pkgs.callPackage ../../packages/codex.nix { };
  tokenFile = "$HOME/.config/vk-ai-proxy/token";

  saveToken = pkgs.writeShellApplication {
    name = "codex-proxy-token";
    runtimeInputs = [ pkgs.coreutils ];
    text = ''
      umask 077
      file="${tokenFile}"
      IFS= read -rs -p "VK AI Proxy token: " token </dev/tty
      echo >&2
      if [[ -z "$token" || "$token" == *[[:space:]]* ]]; then
        echo "Expected a token without whitespace" >&2
        exit 1
      fi
      mkdir -p "''${file%/*}"
      pending=$(mktemp "$file.XXXXXXXX")
      trap 'rm -f "$pending"' EXIT
      printf '%s\n' "$token" > "$pending"
      mv -T "$pending" "$file"
    '';
  };

  # Keep the original release tree intact for the shared app server.
  launch = pkgs.writeShellApplication {
    name = "codex";
    text = ''
      file="${tokenFile}"
      if [[ ! -r "$file" ]]; then
        echo "Run codex-proxy-token to configure VK AI Proxy" >&2
        exit 1
      fi
      token=$(<"$file")
      if [[ -z "$token" || "$token" == *[[:space:]]* ]]; then
        echo "Invalid token. Run codex-proxy-token" >&2
        exit 1
      fi
      export VK_AI_PROXY_TOKEN="$token"
      # Trust the One-cloud MCP issuer in Codex without changing system roots.
      export CODEX_CA_CERTIFICATE=${./mcp/one-cloud-root.pem}
      exec ${lib.getExe codex} "$@"
    '';
  };
in
{
  environment.systemPackages = [ (lib.hiPrio launch) saveToken ];

  # Use ChatGPT authentication alongside the proxy's separate token.
  environment.etc."codex/config.toml".text = lib.mkBefore ''
    model_provider = "vk"
    model_providers.vk.name = "VK AI Proxy"
    model_providers.vk.base_url = "https://ai-proxy.vk.team/direct/codex/v1"
    model_providers.vk.wire_api = "responses"
    model_providers.vk.requires_openai_auth = true
    model_providers.vk.env_http_headers.X-Proxy-Token = "VK_AI_PROXY_TOKEN"
    shell_environment_policy.exclude = ["VK_AI_PROXY_TOKEN"]
  '';
}
