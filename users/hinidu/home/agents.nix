{ config, osConfig, pkgs, ... }:

let
  colors = osConfig.solarized.colors;
  # conky's text would take a "#" as a comment start, so the jq filters get
  # colors without it
  hex = color: pkgs.lib.removePrefix "#" color;
  # The session of the focused window is marked green, like the current
  # workspace on the main line
  jqColorArgs = "--arg bodyColor ${hex colors.body} --arg focusColor ${hex colors.green}";

  display = osConfig.display;
  bars = display.bars;

  filters = ./agents;

  xDpi = display.dpi;
  # conky multiplies every size and gap by Xft.dpi / 96 (but not a font's
  # pixelsize), so real pixels are divided back
  conkyPixels = realPixels: builtins.floor (realPixels * 96.0 / xDpi + 0.5);

  # The font of the main xmobar line
  panelFontPixels = display.pixels bars.main.font;
  # Lines are wrapped by panel.jq; FiraCode glyphs are 0.6 em wide, so the
  # text area is exactly this many characters wide
  panelColumns = 34;
  panelTextWidth = builtins.ceil (panelColumns * panelFontPixels * 0.6);
  # Icons are a third bigger than the text: at the text size they are smaller
  # than its capitals
  panelIconPixels = builtins.floor (panelFontPixels * 1.3 + 0.5);
  # 16 px at 200 dpi
  panelMargin = display.pixels 5.75;
  # What conky makes of a value in its units: each one is scaled and rounded
  # to real pixels separately
  conkyRealPixels = units: builtins.floor (units * xDpi / 96.0 + 0.5);
  panelMarginReal = conkyRealPixels (conkyPixels panelMargin);
  # Conky measures the text origin from the screen top. Round up so the
  # panel starts below xmobar, including its workspace underline.
  panelGapY =
    builtins.ceil ((bars.main.height + panelMarginReal) * 96.0 / xDpi);
  panelTextHeight = display.height - (conkyRealPixels panelGapY + panelMarginReal);
  # For panel.jq to put the icons and the text after them on their columns with
  # ''${goto}, which counts from the window edge, not the text area: one
  # character and the margin in conky's units
  panelColumnWidth = panelFontPixels * 0.6 * 96.0 / xDpi;
  panelGotoOrigin = conkyPixels panelMargin;
  # conky lowers the rest of a line to the baseline of its biggest font, so
  # panel.jq raises the line back by this much before and after an icon: half
  # of the extra ascent of the icon font each time (FiraCode's ascent is 1.1 em)
  panelIconShift = conkyPixels ((panelIconPixels - panelFontPixels) * 1.1 / 2);

  # Every line of the panel is as high as the main font, whatever fonts it
  # mixes (the icon shifts above keep it so): the ascent plus the descent of
  # FiraCode (1800 and 600 of 1950 units in its hhea table), each rounded up
  # by FreeType. The text starts right below the margin.
  panelLineHeight = builtins.ceil (panelFontPixels * 1800 / 1950.0)
    + builtins.ceil (panelFontPixels * 600 / 1950.0);

  # conky caps an exec command at 255 characters, so pass it a short script.
  panelArgs = ''
    --argjson columns ${toString panelColumns} \
    --argjson columnWidth ${toString panelColumnWidth} \
    --argjson gotoOrigin ${toString panelGotoOrigin} \
    --argjson iconShift ${toString panelIconShift} \
    ${jqColorArgs}'';
  agentsPython = pkgs.python3.withPackages (packages: [
    packages.websocket-client
  ]);
  browser = pkgs.writeShellApplication {
    name = "agents-browser";
    runtimeInputs = with pkgs; [ coreutils google-chrome nodejs util-linux ];
    text = ''
      driver=${pkgs.playwright-driver}
      client=${./agents/browser.cjs}
    '' + builtins.readFile ./agents/browser.sh;
  };
  review = pkgs.writeShellApplication {
    name = "agents-review";
    runtimeInputs = [ pkgs.git ];
    text = ''exec ${agentsPython}/bin/python3 ${filters}/review.py "$@"'';
  };
  schedule = pkgs.writeShellApplication {
    name = "agents-schedule";
    runtimeInputs = [ pkgs.systemd ];
    text = ''
      # The user manager's PATH omits tools such as mcc. Keep the system
      # Codex wrapper ahead of locally installed programs.
      export PATH="$PATH:/run/current-system/sw/bin:$HOME/.local/bin"
      exec ${agentsPython}/bin/python3 ${filters}/agent_schedule.py "$@"
    '';
  };
  codexPanel = pkgs.writeShellApplication {
    name = "codex-panel";
    runtimeInputs = with pkgs; [ jq xdotool libnotify ];
    text = ''exec ${agentsPython}/bin/python3 ${filters}/codex-panel.py "$@"'';
  };
  panelText = pkgs.writeShellScript "codex-panel-text" ''
    exec ${pkgs.lib.getExe codexPanel} render ${filters} ${panelArgs}
  '';

  # A click on the panel, y pixels from the top of its window: prints the
  # number of the session on that line, nothing if the line isn't a session's
  # (the header, a gap, below the text) or the panel hasn't shown anything yet
  panelSession = pkgs.writeShellApplication {
    name = "agents-panel-session";
    text = ''
      y=$1
      (( y >= ${toString panelMarginReal} )) || exit 0
      line=$(( (y - ${toString panelMarginReal}) / ${toString panelLineHeight} + 1 ))
      exec ${pkgs.lib.getExe codexPanel} row "$line"
    '';
  };

  # Which xmonad workspace a session's window goes to, by its directory
  projects = pkgs.writeText "agents-projects.json" (builtins.toJSON osConfig.desktop.projects);

  # M-s <number> in xmonad: the window of the session with that number, or a
  # new one (on the workspace of the session's project)
  focusWindow = pkgs.writeShellApplication {
    name = "agents-focus-window";
    text = ''exec ${pkgs.lib.getExe codexPanel} focus ${projects} "$1"'';
  };

  panelConfig = "${config.xdg.configHome}/conky/agents-panel.conf";

  # Started by xmonad, toggled with M-a. conky reserves the space itself
  # (a panel window with struts), so xmonad moves the windows aside on every
  # workspace while it runs. The wallpaper fills only what the bar and the
  # panel leave visible (wallpapers.nix), so it is fitted again once the panel's
  # window has come or gone: conky takes a moment for either.
  agentsPanel = pkgs.writeShellApplication {
    name = "agents-panel";
    # wallpaper comes from PATH (wallpapers.nix)
    runtimeInputs = with pkgs; [ conky procps xdotool xprop ];
    text = ''
      panel_command="conky -c ${panelConfig}"
      is_running() { pgrep -u "$(id -u)" -f "$panel_command" > /dev/null; }

      # hidden, shown (with the space reserved), or mapping: conky reserves
      # the space a moment after its window appears
      panel_state() {
        local window
        # Both fail when there's no window (any more): it's hidden then
        window=$(xdotool search --onlyvisible --name '^agents-panel$' | head -n 1 || true)
        if [[ -z $window ]]; then
          echo hidden
        elif [[ $(xprop -id "$window" _NET_WM_STRUT_PARTIAL 2>/dev/null || true) == *=* ]]; then
          echo shown
        else
          echo mapping
        fi
      }

      # Waits up to 3 s for the panel to be shown or hidden
      refit_wallpaper() {
        local expected="$1"
        for _ in $(seq 30); do
          [[ $(panel_state) == "$expected" ]] && break
          sleep 0.1
        done
        wallpaper refresh
      }
      start() { $panel_command --daemonize > /dev/null; refit_wallpaper shown; }
      stop() { pkill -u "$(id -u)" -f "$panel_command"; refit_wallpaper hidden; }

      case "''${1:-}" in
        start) is_running || start ;;
        toggle) if is_running; then stop; else start; fi ;;
        *) echo "usage: agents-panel start|toggle" >&2; exit 1 ;;
      esac
    '';
  };
in
{
  home.packages = [
    agentsPanel
    browser
    focusWindow
    panelSession
    review
    schedule
  ];

  systemd.user.services.agents-schedule = {
    Unit = {
      Description = "Deliver due messages to local Codex sessions";
      ConditionPathExists =
        "${config.xdg.stateHome}/agents-schedule/tasks.sqlite3";
    };
    Service = {
      Type = "oneshot";
      ExecStart = "${pkgs.lib.getExe schedule} dispatch";
    };
  };

  # A slow check must neither delay reminders nor overlap its next tick.
  systemd.user.services."agents-monitor@" = {
    Unit.Description = "Check local Codex monitor %i";
    Service = {
      Type = "oneshot";
      ExecStart = "${pkgs.lib.getExe schedule} check %i";
      TimeoutStartSec = "11min";
    };
  };

  # One wall-clock timer for all sessions. On login or wake the dispatcher
  # checks every overdue task, even if systemd coalesced many elapsed minutes.
  systemd.user.timers.agents-schedule = {
    Unit.Description = "Check local Codex schedules every minute";
    Timer = {
      OnCalendar = "*-*-* *:*:00";
      AccuracySec = "1s";
      Persistent = true;
    };
    Install.WantedBy = [ "timers.target" ];
  };

  xdg.configFile."conky/agents-panel.conf".text = ''
    conky.config = {
      out_to_x = true,
      out_to_console = false,
      own_window = true,
      own_window_type = 'panel',
      own_window_class = 'AgentsPanel',
      own_window_title = 'agents-panel',
      own_window_colour = '${hex colors.backgroundHighlight}',
      alignment = 'top_left',
      -- The gaps and sizes are of the text area, so the window itself gets
      -- to the screen edge with the margin
      gap_x = ${toString (conkyPixels panelMargin)},
      gap_y = ${toString panelGapY},
      minimum_width = ${toString (conkyPixels panelTextWidth)},
      maximum_width = ${toString (conkyPixels panelTextWidth)},
      minimum_height = ${toString (conkyPixels panelTextHeight)},
      border_inner_margin = ${toString (conkyPixels panelMargin)},
      border_width = 0,
      -- 1 by default, it would move the window past the margins by 2 px
      border_outer_margin = 0,
      use_xft = true,
      font = 'FiraCode Nerd Font:pixelsize=${toString panelFontPixels}',
      -- The panel header
      font1 = 'FiraCode Nerd Font:bold:pixelsize=${toString panelFontPixels}',
      -- Icons
      font2 = 'FiraCode Nerd Font:pixelsize=${toString panelIconPixels}',
      default_color = '${hex colors.emphasis}',
      draw_borders = false,
      draw_shades = false,
      draw_outline = false,
      double_buffer = true,
      update_interval = 2,
      text_buffer_size = 32768,
    }

    conky.text = [[
    ''${execpi 2 ${panelText}}
    ]]
  '';
}
