{ lib, pkgs, ... }:

let
  version = "7.1.0";
  source = pkgs.fetchFromGitHub {
    owner = "obra";
    repo = "superpowers";
    rev = "v${version}";
    hash = "sha256-uAzQlxQtuWLyT1XQqm/NOSzkT5TXpQgWLH+tUWMiXSM=";
  };
  pluginPath = "plugins/superpowers/${version}";
  catalog = pkgs.writeText "marketplace.json" (builtins.toJSON {
    name = "nix";
    plugins = [{
      name = "superpowers";
      source = { source = "local"; path = "./${pluginPath}"; };
    }];
  });
  # Codex discovers installed versions as directories under the cache entry.
  marketplace = pkgs.runCommand "superpowers-codex-${version}" { } ''
    mkdir -p "$out/.agents/plugins" "$out/${pluginPath}"
    cp ${catalog} "$out/.agents/plugins/marketplace.json"
    cd ${source}
    cp -R .codex-plugin assets skills LICENSE README.md "$out/${pluginPath}/"
  '';
in
{
  environment.etc."codex/config.toml".text = lib.mkAfter ''
    [marketplaces.nix]
    source_type = "local"
    source = "${marketplace}"

    [plugins."superpowers@nix"]
    enabled = true
  '';

  home-manager.users.hinidu.home.file.".codex/plugins/cache/nix/superpowers" = {
    source = "${marketplace}/plugins/superpowers";
  };
}
