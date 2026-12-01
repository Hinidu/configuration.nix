{ lib, osConfig, ... }:

let
  # The VK Search trunk is only worked on from the work laptop
  onWorkLaptop = osConfig.networking.hostName == "vk-laptop";
in
# Functions with secrets (e.g. ansible-playbook) stay unmanaged in
# ~/.config/fish/functions, so they never end up in this repo.
{
  programs.fish = {
    enable = true;
    # gta: git wrapper for the VK Search trunk (srch/trunk/soap). It finds
    # the PAT itself via trunk-api.token in <repo>/.git/gta/config, which
    # points to ~/.config/gta/token (hidden from agents, see claude.nix)
    shellAliases = lib.mkIf onWorkLaptop {
      gta = "$HOME/work/soap/tools/gta";
    };
    functions.ca = {
      wraps = "claude agents";
      description = "claude agents for the current directory";
      # The ~/work settings are added by claude-agents-here (agents.nix)
      body = ''
        claude-agents-here $argv
      '';
    };
  };
}
