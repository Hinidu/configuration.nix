{ config, lib, osConfig, ... }:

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
      gta = "${config.home.homeDirectory}/work/soap/tools/gta";
    };
    functions.cn = {
      wraps = "codex";
      description = "Start a new Codex session";
      body = "codex $argv";
    };
    functions.cr = {
      wraps = "codex resume";
      description = "Resume a Codex session";
      body = "codex resume $argv";
    };
  };
}
