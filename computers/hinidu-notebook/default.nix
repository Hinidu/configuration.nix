{ config, pkgs, ... }:

{
  imports =
    [ ./hardware-configuration.nix
      ../../modules/devices.nix
      ../../modules/display.nix
      ../../modules/env.nix
      ../../modules/i18n.nix
      ../../modules/misc.nix
      ../../modules/projects.nix
      ../../modules/screen-lock.nix
      ../../modules/secure-boot.nix
      ../../modules/solarized.nix
      ../../modules/standard-packages.nix
      ../../modules/xserver.nix
      ../../users/hinidu
    ];

  # Older generated hardware configurations don't set it
  nixpkgs.hostPlatform = "x86_64-linux";

  # The boot loader is lanzaboote from modules/secure-boot.nix
  boot.loader.efi.canTouchEfiVariables = true;

  #fileSystems."/".options = ["defaults" "noatime" "discard" "inline_xattr"];
  #fileSystems."/boot".options = ["defaults" "noatime" "discard"];

  # "light" for working on the balcony or by the window in direct sunlight
  solarized.variant = "dark";

  # 3300x2200 on 293 mm: about 286 real dpi, scaled down to keep more on screen
  display = {
    dpi = 200;
    height = 2200;
  };

  screenLock.idleMinutes = 60;

  devices = {
    wifiInterface = "wlo1";
    acAdapter = "AC0";
  };

  desktop.codexPanel = true;

  # xmonad workspaces, M-1… in this order (modules/projects.nix)
  desktop.projects = [
    { name = "im"; }
    { name = "web"; }
    {
      name = "work";
      directory = "~/sources";
      agentDirectories = [ "~/sources/ricochet" "~/sources/pubg" "~/sources/ricochet_terraform" ];
    }
    {
      name = "sys";
      directory = "/etc/nixos";
      agentDirectories = [ "/etc/nixos" "~/vpn" ];
    }
    {
      name = "home";
      agentDirectories = [ "~/board_games" "~/smm" ];
    }
  ];

  # Also the name of this host in flake.nix: nixos-rebuild picks it by hostname
  networking.hostName = "hinidu-notebook";
  networking.useDHCP = false;
  networking.interfaces.${config.devices.wifiInterface}.useDHCP = true;
  networking.wireless = {
    enable = true;

    userControlled = true;

    secretsFile = "/etc/nixos/wifi-secrets.env";

    networks = {
      platto_5g = {
        priority = 9;
        pskRaw = "ext:psk_home";
      };

      platto_vpn_5g = {
        priority = 8;
        pskRaw = "ext:psk_home";
      };

      "iPhone (Pavel)" = {
        priority = 10;
        pskRaw = "ext:psk_iphone";
      };
    };
  };

  systemd.services.wpa_supplicant.serviceConfig.BindReadOnlyPaths = [ "/etc/nixos/wifi-secrets.env" ];

  # mDNS/DNS-SD: resolve *.local names (e.g. the MacBook) and discover LAN
  # services; the module also opens UDP 5353 in the firewall
  services.avahi = {
    enable = true;
    nssmdns4 = true;
  };

  boot.supportedFilesystems = ["exfat"];

  # The release this machine was installed with; never change it on an upgrade
  system.stateVersion = "21.11";
}
