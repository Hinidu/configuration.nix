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
  withIcon = color: codePoint:
    "<span font='FiraCode Nerd Font 13' foreground='${color}'>"
    + "${glyph codePoint}</span>   ${notificationText}";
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
        # Transparent gaps between notifications require a compositor.
        separator_height = 1;
        font = "Sans 10";
        max_icon_size = 32;
      };
      urgency_low = notificationStyle colors.secondary;
      urgency_normal = notificationStyle colors.cyan;
      urgency_critical = notificationStyle colors.red;

      # Home Manager sorts rules by name. Keep them after [global].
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
             , commands = [ Run Uptime ["--template", "<fc=#2AA198>${glyph "f011"}</fc> <days>:<hours>:<minutes>"] 600
                          -- One bar per core; underlined so idle (empty) cores still show their slot
                          , Run MultiCpu [ "--template", "<fc=#B58900>${glyph "f2db"}</fc> <box type=Bottom color=${colors.secondary}><vbar0><vbar1><vbar2><vbar3><vbar4><vbar5><vbar6><vbar7></box>"
                                         , "--Low", "20"
                                         , "--High", "50"
                                         , "--normal", "#B58900"
                                         , "--high", "#DC322F"
                                         ] 10
                          -- Above the core count (8) means processes are queuing up
                          , Run Load [ "--template", "<fn=1><load1></fn>"
                                     , "--ddigits", "1"
                                     , "--Low", "4"
                                     , "--High", "8"
                                     , "--normal", "#B58900"
                                     , "--high", "#DC322F"
                                     ] 50
                          -- A low frequency under load means thermal throttling
                          , Run CpuFreq ["--template", "<fn=1><avg>G</fn>", "--ddigits", "1"] 50
                          -- The hungriest processes, to know whom to calm down when the laptop chokes;
                          -- CPU is per core like in top, so 100 means one core fully busy
                          , Run TopProc [ "--template", "<fc=${colors.secondary}>(</fc><both1><fc=${colors.secondary}>)</fc>"
                                        , "--High", "50"
                                        , "--high", "#DC322F"
                                        ] 20
                          , Run TopMem [ "--template", "<fc=${colors.secondary}>(</fc><both1><fc=${colors.secondary}>)</fc>"
                                       -- Percent of total RAM
                                       , "--High", "20"
                                       , "--high", "#DC322F"
                                       ] 20
                          , Run CoreTemp ["-t", "<fc=#B58900>${glyph "f2c9"}</fc> <core0>°"] 60
                          , Run Memory [ "--template", "<fc=#D33682>${glyph "efc5"}</fc> <usedratio>%"
                                       , "--Low", "50"
                                       , "--High", "80"
                                       , "--normal", "#B58900"
                                       , "--high", "#DC322F"
                                       ] 10
                          -- Heavy swapping is the usual reason the laptop barely breathes
                          , Run Swap [ "--template", "<fc=#D33682>${glyph "f0ec"}</fc> <usedratio>%"
                                     , "--Low", "10"
                                     , "--High", "50"
                                     , "--normal", "#B58900"
                                     , "--high", "#DC322F"
                                     ] 50
                          -- Orange like the Wi-Fi it sticks to
                          , Run DynNetwork ["-t", "<fc=${colors.orange}>${glyph "f063"}</fc> <rx> <fc=${colors.orange}>${glyph "f062"}</fc> <tx>"] 10
                          , Run Wireless "${devices.wifiInterface}" ["-t", "<fc=#CB4B16>${glyph "f1eb"} <essid></fc>"] 60
                          , Run DiskU [("/", "<fc=#DC322F>${glyph "f0a0"}</fc> <usedp>%")] [] 100
                          , Run Alsa "default" "Master" [ "--template", "<status> <volume>%"
                                                        , "--"
                                                        , "--alsactl=${pkgs.alsa-utils}/bin/alsactl"
                                                        , "-O", "${glyph "f028"}"
                                                        , "-o", "${glyph "f026"}"
                                                        , "-C", "#268bd2"
                                                        , "-c", "#DC322F"
                                                        ]
                          , Run Battery [ "--template", "<acstatus> <left>% (<timeleft>)"
                                        , "--Low", "10"
                                        , "--High", "80"
                                        , "--low", "#DC322F"
                                        , "--normal", "#B58900"
                                        , "--high", "#859900"
                                        , "--"
                                        , "-O", "<fc=#268bd2>${glyph "f1e6"}</fc>"
                                        , "-i", "<fc=#268bd2>${glyph "f1e6"}</fc>"
                                        , "-o", "<fc=#268bd2>${glyph "f242"}</fc>"
                                        , "-A", "10"
                                        -- xmobar defaults to AC/online and silently
                                        -- treats a missing file as being on battery
                                        , "-f", "${devices.acAdapter}/online"
                                        , "-a", "${lowBatteryAction}"
                                        ] 50
                          , Run Date "<fc=#CB4B16>${glyph "f017"} %a %d.%m %H:%M</fc>" "date" 100
                          , Run WeatherX "UMKK" [${skyIconPairs}]
                                                [ "--template", "<fc=${colors.cyan}><skyConditionS></fc> <tempC>°"
                                                , "--Low", "10"
                                                , "--High", "20"
                                                , "--low", "#268BD2"
                                                , "--normal", "#B58900"
                                                , "--high", "#DC322F"
                                                ] 600
                          , Run Kbd [("us", "US"), ("ru", "RU")]
                          , Run XMonadLog
                          ]
             , sepChar = "%"
             , alignSep = "}{"
             -- Two spaces between widgets; details without an icon of their own
             -- (load, frequency, top processes, traffic) stick to their widget with one
             , template = " <fc=#6c71c4><fn=2>${glyph "f313"}</fn></fc> %XMonadLog% }{ <fn=1>%uptime%</fn>  %multicpu% %load% %cpufreq% %top%  %coretemp%  %memory% %topmem%  %swap%  %${devices.wifiInterface}wi% %dynnetwork%  %disku%  %alsa:default:Master%  %battery%  %date%  %UMKK%  <fc=#859900>${glyph "f11c"} %kbd%</fc> "
             }
    '';
  };
}
