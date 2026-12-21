{ config, osConfig, ... }:

let
  inherit (osConfig.solarized) colors;
  inherit (osConfig.display) dpi pixels;
  px = points: "${toString (pixels points)}px";
  theme = "solarized-launcher";
in
{
  programs.rofi = {
    enable = true;
    inherit theme;
    font = "FiraCode Nerd Font 10";
    terminal = "kitty";
    modes = [ "drun" ];
    extraConfig = {
      inherit dpi;
      show-icons = true;
      icon-theme = config.gtk.iconTheme.name;
      drun.display-name = "Приложения";
      drun-display-format = "{name}";
    };
  };

  xdg.dataFile."rofi/themes/${theme}.rasi".text = ''
    * {
      background-color: transparent;
      text-color: ${colors.emphasis};
      border-color: ${colors.secondary};
      spacing: 0px;
    }
    window {
      width: ${px 355};
      background-color: ${colors.backgroundHighlight};
      border: ${px 1};
      padding: ${px 6};
    }
    mainbox {
      children: [ inputbar, message, listview ];
      spacing: ${px 5};
    }
    inputbar {
      children: [ prompt, entry ];
      padding: ${px 2} ${px 4} ${px 6};
      border: 0px 0px ${px 1};
      spacing: ${px 12};
    }
    prompt { text-color: ${colors.green}; }
    entry {
      placeholder: "Поиск…";
      placeholder-color: ${colors.body};
    }
    listview { lines: 8; }
    element {
      padding: ${px 5.5} ${px 6};
      spacing: ${px 8};
      border: 0px 0px 0px ${px 1.7};
      border-color: transparent;
    }
    element selected {
      border-color: ${colors.green};
      background-color: ${colors.selected};
      text-color: ${colors.contrast};
    }
    element-icon { size: ${px 15.5}; }
    element-text {
      text-color: inherit;
      vertical-align: 0.5;
    }
  '';
}
