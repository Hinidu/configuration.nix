{ config, osConfig, pkgs, ... }:

let
  colors = osConfig.solarized.colors;
  display = osConfig.display;
  devices = osConfig.devices;
  bar = display.bars.main;

  notificationStyle = frameColor: {
    background = colors.background;
    foreground = colors.emphasis;
    frame_color = frameColor;
  };

  # Nerd Font glyph by its hex code point (BMP only)
  glyph = codePoint: builtins.fromJSON ''"\u${codePoint}"'';

  notificationText = "<b>%s</b>\\n%b";
  notificationIcon = color: codePoint:
    "<span font='FiraCode Nerd Font 13' foreground='${color}'>"
    + "${glyph codePoint}</span>   ";
  withIcon = color: codePoint:
    notificationIcon color codePoint + notificationText;
  indicator = summary: color: codePoint: {
    appname = "media-keys";
    inherit summary;
    set_stack_tag = "media-keys";
    history_ignore = true;
    highlight = color;
    frame_color = color;
    format = notificationIcon color codePoint + "  <b>%s</b>   %n%%";
  };
  scriptNotification = summary: color: codePoint: {
    appname = "notify-send";
    inherit summary;
    format = withIcon color codePoint;
  };

  # Weather sky conditions reported by METAR stations -> Nerd Font weather icons
  skyIcons = {
    "clear" = glyph "e30d";
    "sunny" = glyph "e30d";
    "fair" = glyph "e30d";
    "mostly clear" = glyph "e30d";
    "mostly sunny" = glyph "e30d";
    "partly sunny" = glyph "e302";
    "partly cloudy" = glyph "e302";
    "mostly cloudy" = glyph "e312";
    "cloudy" = glyph "e312";
    "overcast" = glyph "e312";
    "considerable cloudiness" = glyph "e312";
    "obscured" = glyph "e313";
  };
  skyIconPairs = builtins.concatStringsSep ", " (
    pkgs.lib.mapAttrsToList (condition: icon: ''("${condition}", "${icon}")'') skyIcons
  );

  icon = color: codePoint: "<fc=${color}>${glyph codePoint}</fc>";
  cores = builtins.concatStringsSep "" (
    pkgs.lib.genList (core: "<vbar${toString core}>") 8
  );
  cpuBars = "<box type=Bottom color=${colors.secondary}>${cores}</box>";
  clockColor =
    if osConfig.solarized.variant == "dark"
    then colors.base2 else colors.base02;
  # -T clips the whole field. Pad after the name so even "X" stays
  # next to its value, and only the name can be cut short.
  processField = value: width:
    let
      padding = pkgs.lib.replicate width " ";
      template = "${value} <name1>" + builtins.concatStringsSep "" padding;
    in
    ''"-t", "${template}", "-T", "${toString width}"'';

  separator = " <fc=${colors.secondary}>│</fc> ";
  groups = builtins.concatStringsSep separator [
    "<fn=1>%uptime% </fn>%multicpu% <fn=1>%top% </fn>%coretemp%"
    "%memory% <fn=1>%topmem%  %swap%  %disku%</fn>"
    "%${devices.wifiInterface}wi% <fn=1>%dynnetwork%</fn>"
    "%alsa:default:Master%  %battery%"
    "%UMKK% %date%"
    "${glyph "f11c"}  %kbd%"
  ];
  logo = "<fn=2>${icon colors.violet "f313"}</fn>";

  lowBatteryAction = pkgs.writeShellScript "xmobar-low-battery" ''
    # A fixed replace id keeps a single notification instead of one per refresh.
    # xmobar runs this on every refresh while discharging, and never on AC, so
    # the timeout (longer than the refresh) makes it vanish after plugging in.
    exec ${pkgs.libnotify}/bin/notify-send --urgency=critical --replace-id=4242 \
      --expire-time=15000 \
      "Батарея почти разряжена" "Пора подключить зарядку"
  '';
in
{
  # Notification daemon, needed for notify-send (low battery warning and others)
  services.dunst = {
    enable = true;
    settings = {
      global = {
        # Dunst scales these sizes with Xft.dpi on X11.
        width = 370;
        offset = "(16, 39)";
        padding = 13;
        horizontal_padding = 17;
        corner_radius = 10;
        frame_width = 1;
        progress_bar_height = 8;
        progress_bar_max_width = 334;
        progress_bar_corner_radius = 4;
        # Transparent gaps between notifications require a compositor.
        separator_height = 1;
        font = "Sans 10";
        max_icon_size = 32;
      };
      urgency_low = notificationStyle colors.secondary;
      urgency_normal = notificationStyle colors.cyan;
      urgency_critical = notificationStyle colors.red;

      # Home Manager sorts rules by name. Keep them after [global].
      # Sort after urgency_normal so its frame color does not override ours.
      visualBrightness = indicator "Яркость" colors.yellow "f185";
      visualVolume = indicator "Громкость" colors.blue "f028";
      visualMuted = indicator "Звук выключен" colors.red "f026";
      lowBattery = scriptNotification "Батарея почти разряжена"
        colors.red "f244";
      recording = scriptNotification "Запись экрана" colors.cyan "f03d";
      wallpaper = scriptNotification "Обои *сохранены" colors.blue "f03e";
      panel = scriptNotification "Codex" colors.orange "f120";
      updates = scriptNotification "Доступны обновления MCP"
        colors.green "f019";
      updateError = scriptNotification "Проверка MCP не завершена"
        colors.orange "f071";
      ssh = {
        appname = "ssh-agent";
        format = withIcon colors.yellow "f084";
      };
    };
  };

  programs.xmobar = {
    enable = true;

    # Even at full opacity, xmobar 0.50 reads the wallpaper pixmap for
    # pseudo-transparency. If feh frees it mid-draw, BadDrawable kills the bar.
    package = pkgs.haskell.lib.disableCabalFlag
      pkgs.haskellPackages.xmobar "with_xrender";

    # Solarized (modules/solarized.nix); xmonad feeds workspaces via the _XMONAD_LOG property
    extraConfig = ''
      Config { font = "FiraCode Nerd Font ${toString bar.font}"
             -- <fn=1> for secondary details, to save space on the bar;
             -- <fn=2> for the NixOS logo, a glyph so that it scales with dpi
             , additionalFonts = ["FiraCode Nerd Font 7", "FiraCode Nerd Font 12"]
             , dpi = ${toString display.dpi}
             , bgColor = "${colors.background}"
             , fgColor = "${colors.emphasis}"
             -- Automatic height ignores dpi and clips the text, so set it explicitly
             , position = TopH ${toString bar.height}
             , lowerOnStart = False
             , hideOnStart = False
             , allDesktops = True
             , overrideRedirect = False
             , persistent = False
             , border = NoBorder
             , commands =
               [ Run Uptime
                   [ "-t", "${glyph "f011"} <days>:<hours>:<minutes>"
                   , "-m", "2", "-c", "0"
                   ] 600
               -- Keep the baseline visible even when all cores are idle.
               , Run MultiCpu
                   [ "-t", "${icon colors.yellow "f2db"} ${cpuBars}"
                   , "-L", "20", "-H", "50"
                   , "-n", "${colors.yellow}", "-h", "${colors.red}"
                   ] 10
               -- CPU is per core, TopMem compares RSS to summed process RSS.
               , Run TopProc
                   [ ${processField "<cpu1>%" 19}
                   , "-H", "50", "-h", "${colors.red}"
                   ] 20
               , Run TopMem
                   [ ${processField "<mem1>" 20}
                   , "-H", "20", "-h", "${colors.red}"
                   ] 20
               , Run CoreTemp ["-t", "${glyph "f2c9"} <core0>°", "-m", "2"] 60
               , Run Memory
                   [ "-t", "${icon colors.magenta "efc5"} <usedratio>%"
                   , "-p", "3", "-L", "50", "-H", "80"
                   , "-n", "${colors.yellow}", "-h", "${colors.red}"
                   ] 10
               , Run Swap
                   [ "-t", "${glyph "f0ec"}<usedratio>%"
                   , "-p", "3", "-L", "10", "-H", "50"
                   , "-n", "${colors.yellow}", "-h", "${colors.red}"
                   ] 50
               , Run DiskU [("/", "${glyph "f0a0"}<usedp>%")] ["-p", "3"] 100
               -- Minimum widths keep large transfer rates intact.
               , Run DynNetwork
                   [ "-t", "↓<rx> ↑<tx>", "-m", "6", "-a", "r" ] 10
               , Run Wireless "${devices.wifiInterface}"
                   [ "-t", "${icon colors.orange "f1eb"}  <essid>"
                   , "-w", "10", "-a", "r"
                   ] 60
               , Run Alsa "default" "Master"
                   [ "-t", "<status>  <volume>%", "-p", "3"
                   , "--", "--alsactl=${pkgs.alsa-utils}/bin/alsactl"
                   , "-O", "${glyph "f028"}", "-o", "${glyph "f026"}"
                   , "-C", "${colors.blue}", "-c", "${colors.red}"
                   ]
               , Run Battery
                   [ "-t", "<acstatus> <left>% <fn=1>(<timeleft>)</fn>"
                   , "-p", "3", "-L", "10", "-H", "80"
                   , "-l", "${colors.red}", "-n", "${colors.yellow}"
                   , "-h", "${colors.green}"
                   , "--"
                   , "-O", "${glyph "f1e6"}", "-i", "${glyph "f1e6"}"
                   , "-o", "${glyph "f242"}", "-A", "10"
                   -- Missing AC/online makes xmobar assume battery power.
                   , "-f", "${devices.acAdapter}/online"
                   , "-a", "${lowBatteryAction}"
                   ] 50
               , Run Date
                   "<fn=1>%a %d.%m</fn>  <fc=${clockColor}>%H:%M</fc>"
                   "date" 100
               , Run WeatherX "UMKK" [${skyIconPairs}]
                   [ "-t", "<fc=${colors.cyan}><skyConditionS></fc> <tempC>°"
                   , "-m", "3", "-L", "10", "-H", "20"
                   , "-l", "${colors.blue}", "-n", "${colors.yellow}"
                   , "-h", "${colors.red}"
                   ] 600
               , Run Kbd [("us", "US"), ("ru", "RU")]
               , Run XMonadLog
               ]
             , sepChar = "%"
             , alignSep = "}{"
             , template = " ${logo}  %XMonadLog% }{ ${groups} "
             }
    '';
  };
}
