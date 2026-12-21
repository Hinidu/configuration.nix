{ config, pkgs, ... }:

{
  imports = [
    ./agents.nix
    ./appearance.nix
    ./codex.nix
    ./fish.nix
    ./git.nix
    ./kitty.nix
    ./mime-apps.nix
    ./mpv.nix
    ./neovim.nix
    ./package-managers.nix
    ./rbw.nix
    ./rofi.nix
    ./ssh.nix
    ./terraform.nix
    ./vifm.nix
    ./wallpapers.nix
    ./xmobar.nix
    ./zed.nix
  ];

  # Self-updating binaries that must stay writable outside the Nix store,
  # e.g. mcc (one-cloud CLI), which replaces itself on launch.
  home.sessionPath = [ "$HOME/.local/bin" ];

  home.stateVersion = "26.05";
}
