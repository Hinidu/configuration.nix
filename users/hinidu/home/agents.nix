# What Claude Code background sessions are doing, at a glance: a second xmobar
# line with short names and a conky side panel (M-a in xmonad) with the full
# names and the questions the sessions wait to have answered.
{ config, osConfig, pkgs, ... }:

let
  colors = osConfig.solarized.colors;
  # conky's text would take a "#" as a comment start, so the jq filters get
  # colors without it
  hex = color: pkgs.lib.removePrefix "#" color;
  # The session of the focused window is marked green, like the current
  # workspace on the main line
  jqColorArgs = "--arg bodyColor ${hex colors.body} --arg focusColor ${hex colors.green}";

  # Screen, dpi and the sizes of both xmobar lines: modules/display.nix
  display = osConfig.display;
  bars = display.bars;

  # jq filters; bar.jq and panel.jq import the shared sessions.jq
  filters = ./agents;

  # `claude agents` for the current directory, used by the fish `ca` function
  # and by agents-focus-window (M-s <number>), so that every agent view gets
  # the same settings. Project settings aren't inherited from parent folders,
  # so under ~/work the VK proxy settings and MCP servers are passed
  # explicitly; `claude agents` hands them to every session it dispatches.
  # claude.nix declares those files only on the work laptop, and elsewhere the
  # script has no ~/work case at all
  claudeDir = config.programs.claude-code.configDir;
  workSettings = "${claudeDir}/vk-proxy-settings.json";
  workMcpConfig = "${claudeDir}/vk-mcp.json";
  declared = file: config.home.file ? ${file};
  workCase = ''
    if [[ "$PWD/" == "$HOME/work/"* ]]; then
        agent_options+=(--settings ${workSettings})
        ${pkgs.lib.optionalString (declared workMcpConfig) "agent_options+=(--mcp-config ${workMcpConfig})"}
    fi
  '';
  claudeAgentsHere = pkgs.writeShellApplication {
    name = "claude-agents-here";
    # claude comes from the system PATH
    text = ''
      agent_options=()
      ${pkgs.lib.optionalString (declared workSettings) workCase}
      exec claude agents --cwd . "''${agent_options[@]}" "$@"
    '';
  };

  # `claude-on personal <number>`: continues a background session on the
  # personal subscription once the VK proxy's daily limit is spent (`claude-on
  # work <number>` takes it back to the proxy); M-s p/w <number> in xmonad.
  # A session remembers the flags it was dispatched with (respawnFlags in its
  # job's state.json), so reopening it from agent view would go to the proxy
  # again; instead it's resumed with `claude --bg --resume` with the same flags,
  # the proxy settings dropped or added. The transcript is shared by both
  # accounts.
  claudeOn = pkgs.writeShellApplication {
    name = "claude-on";
    # claude comes from the system PATH
    runtimeInputs = [ readStates ] ++ (with pkgs; [ coreutils jq libnotify ]);
    text = ''
      # Run from an xmonad hotkey there's no terminal to read: the result and
      # errors go to a notification too, like agents-focus-window's
      notify() {
        if [[ ! -t 2 ]]; then
          notify-send --expire-time=4000 "Агенты" "$1"
        fi
      }
      fail() {
        echo "claude-on: $1" >&2
        notify "$1"
        exit 1
      }

      usage="usage: claude-on personal|work <номер на панели агентов | id сессии>"
      [[ $# -eq 2 ]] || fail "$usage"
      account=$1
      requested_session=$2
      case $account in
        personal) account_title="личную подписку" ;;
        work) account_title="корпоративный прокси" ;;
        *) fail "$usage" ;;
      esac

      # A number is the one on the agents bar and panel, as M-s <number> takes
      # it; anything else is the id `claude agents` shows (or the full session
      # id, which starts with it)
      if [[ $requested_session =~ ^[1-9]$ ]]; then
        job_id=$(agents-read-states ${filters}/select.jq \
          --argjson number "$requested_session" --slurpfile projects ${projects} | cut -f1)
        [[ -n $job_id ]] || fail "Нет сессии с номером $requested_session"
      else
        job_id=''${requested_session:0:8}
      fi
      state_file="${claudeDir}/jobs/$job_id/state.json"
      [[ -r $state_file ]] || fail "Нет фоновой сессии $requested_session ($state_file)"

      fields=$(jq -r '
        def required($field): .[$field] // error("no \($field)");
        [required("sessionId"), required("cwd"), required("state"), .name // ""] | @tsv
      ' "$state_file" 2>&1) || fail "$state_file: $fields"
      IFS=$'\t' read -r session_id session_cwd session_state session_name <<< "$fields"
      display_name=''${session_name:-$job_id}
      saved_flags=$(jq -c '.respawnFlags // error("no respawnFlags")' "$state_file" 2>&1) \
        || fail "$state_file: $saved_flags"
      mapfile -t dispatch_flags < <(jq -r '.[]' <<< "$saved_flags")

      # The proxy settings come back only for work, the rest stays as dispatched.
      # A copy (see below) would get a name of its own: it keeps the old one
      launch_flags=()
      if [[ $account == work ]]; then
        launch_flags+=(--settings ${workSettings})
      fi
      if [[ -n $session_name ]]; then
        launch_flags+=(--name "$session_name")
      fi
      for ((flag_index = 0; flag_index < ''${#dispatch_flags[@]}; flag_index++)); do
        flag=''${dispatch_flags[flag_index]}
        if [[ $flag == --settings ]]; then
          flag_index=$((flag_index + 1))
        elif [[ $flag != --settings=* ]]; then
          launch_flags+=("$flag")
        fi
      done

      # A session still alive (waiting at the limit) would be resumed as a copy
      case $session_state in
        done | stopped | failed) ;;
        *) stop_output=$(claude stop "$job_id" 2>&1) || fail "claude stop $job_id: $stop_output" ;;
      esac

      list_jobs() { find "$jobs_dir" -mindepth 1 -maxdepth 1 -type d -printf '%f\n' | sort; }
      jobs_dir="${claudeDir}/jobs"
      jobs_before=$(list_jobs)

      cd "$session_cwd"
      resume_output=$(claude --bg --resume "$session_id" "''${launch_flags[@]}" 2>&1) \
        || fail "claude --bg --resume $session_id: $resume_output"
      echo "$resume_output"

      # A session the daemon still holds, even a finished one, isn't resumed
      # under its own ID: a copy with the whole conversation starts under a new
      # one, and the old session would stay on the agents bar. So the old one
      # goes once there's exactly one new session in its directory (its
      # transcript stays in ~/.claude/projects); no new one means it was
      # resumed in place
      mapfile -t new_jobs < <(comm -13 <(echo "$jobs_before") <(list_jobs))
      copy_jobs=()
      for new_job in "''${new_jobs[@]}"; do
        # The daemon may not have written it yet
        for _ in $(seq 30); do
          [[ -s $jobs_dir/$new_job/state.json ]] && break
          sleep 0.1
        done
        new_cwd=$(jq -r '.cwd // empty' "$jobs_dir/$new_job/state.json" 2>/dev/null || true)
        if [[ $new_cwd == "$session_cwd" ]]; then
          copy_jobs+=("$new_job")
        fi
      done
      case ''${#copy_jobs[@]} in
        0) ;;
        1)
          remove_output=$(claude rm "$job_id" 2>&1) \
            || fail "«$display_name» переведена на $account_title как ''${copy_jobs[0]}, но claude rm $job_id не удалось: $remove_output"
          ;;
        *) fail "«$display_name» переведена на $account_title, но новых сессий в $session_cwd несколько (''${copy_jobs[*]}): старую $job_id удали сам" ;;
      esac
      notify "«$display_name» переведена на $account_title"
    '';
  };

  readStates = pkgs.writeShellApplication {
    name = "agents-read-states";
    runtimeInputs = with pkgs; [ coreutils gnugrep jq xdotool ];
    text = builtins.readFile ./agents/read-states.sh;
  };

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
  # Below both xmobar lines down to the bottom of the screen; conky counts the
  # position from the screen top, xmonad sets no work area
  panelTop = bars.main.height + bars.agents.height;
  # The text area's top in conky's units, rounded up: conky can't hit every
  # real pixel, and a panel a pixel too high covers the bottom row of the
  # agents bar, where the focused session is underlined
  panelGapY = builtins.ceil ((panelTop + panelMarginReal) * 96.0 / xDpi);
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

  # Which session each line of the shown text belongs to, one number (or an
  # empty line) per line, for a click on the panel to find its session
  panelRows = "\${XDG_RUNTIME_DIR:?}/agents-panel-rows";

  # The panel's text. conky cuts an exec command at about 255 characters, and
  # with the store paths and all the arguments this one is longer, so conky
  # gets only the short path of this script. panel.jq puts the session number
  # and a tab in front of every line; they go to $panelRows, written whole
  # before it replaces the old one, the rest of the line goes to conky. A line
  # without a tab is read-states' own message about unreadable files.
  panelText = pkgs.writeShellScript "agents-panel-text" ''
    set -euo pipefail
    rows=${panelRows}
    ${pkgs.lib.getExe readStates} ${filters}/panel.jq \
      --argjson columns ${toString panelColumns} \
      --argjson columnWidth ${toString panelColumnWidth} \
      --argjson gotoOrigin ${toString panelGotoOrigin} \
      --argjson iconShift ${toString panelIconShift} \
      ${jqColorArgs} \
      | ${pkgs.lib.getExe pkgs.gawk} -v rows="$rows.new" '{
          tab = index($0, "\t")
          print (tab ? substr($0, 1, tab - 1) : "") > rows
          print (tab ? substr($0, tab + 1) : $0)
        }'
    mv "$rows.new" "$rows"
  '';

  # A click on the panel, y pixels from the top of its window: prints the
  # number of the session on that line, nothing if the line isn't a session's
  # (the header, a gap, below the text) or the panel hasn't shown anything yet
  panelSession = pkgs.writeShellApplication {
    name = "agents-panel-session";
    runtimeInputs = with pkgs; [ coreutils gnused ];
    text = ''
      y=$1
      rows=${panelRows}
      [[ -r $rows ]] || exit 0
      (( y >= ${toString panelMarginReal} )) || exit 0
      line=$(( (y - ${toString panelMarginReal}) / ${toString panelLineHeight} + 1 ))
      sed -n "''${line}p" "$rows"
    '';
  };

  # Which xmonad workspace a session's window goes to, by its directory
  projects = pkgs.writeText "agents-projects.json" (builtins.toJSON osConfig.desktop.projects);

  # M-s <number> in xmonad: the window of the session with that number, or a
  # new one (on the workspace of the session's project)
  focusWindow = pkgs.writeShellApplication {
    name = "agents-focus-window";
    # kitty comes from the system PATH
    runtimeInputs = [ readStates claudeAgentsHere ] ++ (with pkgs; [ xdotool libnotify util-linux ]);
    text = "filters=${filters}\nprojects=${projects}\n" + builtins.readFile ./agents/focus-window.sh;
  };

  panelConfig = "${config.xdg.configHome}/conky/agents-panel.conf";

  # Started by xmonad, toggled with M-a. conky reserves the space itself
  # (a panel window with struts), so xmonad moves the windows aside on every
  # workspace while it runs. The wallpaper fills only what the bars and the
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
  # claude-on only where the VK proxy settings it switches are declared
  home.packages = [ agentsPanel claudeAgentsHere focusWindow panelSession ]
    ++ pkgs.lib.optional (declared workSettings) claudeOn;

  # Started by xmonad as a second status bar, right below the main one
  xdg.configFile."xmobar/agents.xmobarrc".text = ''
    Config { font = "FiraCode Nerd Font ${toString bars.agents.font}"
           , dpi = ${toString xDpi}
           -- The highlight background like the side panel: sets both apart from
           -- the main line and the windows
           , bgColor = "${colors.backgroundHighlight}"
           , fgColor = "${colors.emphasis}"
           -- Height, left/right margins, top margin = the main bar's height, bottom margin
           , position = TopHM ${toString bars.agents.height} 0 0 ${toString bars.main.height} 0
           , lowerOnStart = False
           , hideOnStart = False
           , allDesktops = True
           , overrideRedirect = False
           , persistent = False
           , border = NoBorder
           -- Every 2 seconds; the daemon updates the job states itself
           , commands = [ Run Com "${pkgs.lib.getExe readStates}" ["${filters}/bar.jq", "--arg", "bodyColor", "${hex colors.body}", "--arg", "focusColor", "${hex colors.green}", "--argjson", "underlineWidth", "${toString bars.underlineWidth}"] "agents" 20 ]
           , sepChar = "%"
           , alignSep = "}{"
           , template = " %agents% }{ "
           }
  '';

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
