# Text of the conky side panel: every visible session with its full name and,
# for the ones waiting for you, the question. $columns is the panel width in
# characters, $columnWidth the width of one in conky's units, $gotoOrigin
# where ${goto} puts column 0, $iconShift how much to raise a line around an
# icon (see agents.nix); $bodyColor and $focusColor are hex without "#", from
# modules/solarized.nix.
import "sessions" as sessions;

def maxQuestionLines: 6;

# "$" starts a conky variable
def escape: gsub("\\$"; "$$");
def color($hex): "${color \($hex)}\(.)${color}";
# Names get the panel's default (emphasized) color, the rest is body text
def questionColor: color("#\($bodyColor)");
def ageColor: color("#\($bodyColor)");

def numberColor: color("#\($bodyColor)");
# Icons get a bigger font: they are wider than the two columns they used to
# take, so they are put between the columns, and the text after one is moved
# back to its column. A column may be fractional.
def toColumn($column): "${goto \($gotoOrigin + $column * $columnWidth | round)}";
def icon: "${voffset \(-$iconShift)}${font2}\(.)${font}${voffset \(-$iconShift)}";
# The session of the focused window, colored like the current workspace on the
# bar: a green stripe along all its lines in the panel's left margin and a
# green name. The stripe is pulled into the margin by its own width so that the
# text stays in place; offsets are in conky's units (real pixels / 2.08), the
# glyph is 0.6 em = 8 of them.
def focusStripe: "${offset -6}" + ("▎" | color("#\($focusColor)")) + "${offset -2}";

# Under the name, after the number and the icon
def indent: "    ";

def maxTaskLines: 3;

# Material Design icons of Nerd Font (beyond the BMP, which jq can't escape):
# a console window for a background shell, a calendar with a clock for a
# cron job; not hourglasses, which already mean "working"
def shellIcon: [983437] | implode;
def cronIcon: [983280] | implode;

# The schedule of a cron job: when a one-shot one fires ("13.11 06:43"), how
# often a recurring one does ("Every 5 minutes", as CronCreate tells it)
def cronWhen:
  if .recurring then .schedule
  else .nextRunAt | strflocaltime("%d.%m %H:%M")
  end;

# Lines of one thing the session waits for: an icon, then the text wrapped
# under it, at most $maxLines of them. Not "$icon": a parameter named so is
# also a local "icon" filter and would hide the def above.
def waitLines($glyph; $text; $maxLines):
  ($text | sessions::wrap($columns - 6)) as $lines
  | $lines[0:$maxLines]
  | if ($lines | length) > $maxLines then .[-1] += "…" else . end
  | to_entries
  | map(if .key == 0 then toColumn(3.5) + ($glyph | icon | color("#268BD2")) + toColumn(6) else indent + "  " end
        + (.value | escape | questionColor));

# What a finished session that will wake up by itself waits for: its
# background shells, with how long they run (a stuck loop shows itself by a
# big number) and their description, or the command when there is none; and
# its cron jobs with their schedule and the start of the prompt
def waitingLines:
  if has("commands") then
    [.commands[] | waitLines(shellIcon; .; maxTaskLines)[]]
  elif .state != "scheduled" then []
  else
    [ .fan[]? | select(.doneAt == null)
      | (.startedAt / 1000 | sessions::ageText) as $age
      | $ARGS.named.taskDescriptions[.id] as $description
      | if $description then
          waitLines(shellIcon; "\($age) · \($description)"; maxTaskLines)
        else waitLines(shellIcon; "\($age) · $ \(.label // .kind)" | sessions::truncate($columns - 6); 1)
        end
      | .[] ]
    + [ ($ARGS.named.sessionCrons[.daemonShort] // [])[]
        | waitLines(cronIcon; "\(cronWhen) · \(.prompt)"; 2)[] ]
  end;

# $number is what M-s <number> in xmonad jumps to
def render($number):
  sessions::stateStyle as $style
  | (if has("focused") then .focused else sessions::isFocused end) as $focused
  | (sessions::sessionName | sessions::wrap($columns - 4)
     | map(escape | if $focused then color("#\($focusColor)") else . end)) as $nameLines
  | ((.needs // "") | sessions::wrap($columns - 4)) as $questionLines
  | [ ("\($number)" | numberColor) + toColumn(1.5) + ($style.icon | icon | color($style.color)) + toColumn(4) + $nameLines[0] ]
    + ($nameLines[1:] | map(indent + .))
    + ($questionLines[0:maxQuestionLines] | map(indent + (escape | questionColor)))
    + (if ($questionLines | length) > maxQuestionLines then [indent + ("…" | questionColor)] else [] end)
    + waitingLines
    + [ indent + ([
          (if $style.known then empty else .state | tostring | escape end),
          ((.since // sessions::stateSince) | sessions::ageText)
        ] | join(" · ") | ageColor) ]
  | if $focused then map(focusStripe + .) else . end;

def count($state): map(select(.state == $state)) | length;

# Every line starts with the number of its session and a tab, or just a tab
# for the header and the blank lines: agents-panel-text keeps the numbers for
# a click on a line to find its session and gives conky the rest
def ofSession($number): map("\($number)\t" + .);
def ofNoSession: map("\t" + .);

(if type == "object" then .sessions else sessions::visibleSessions end)
| ([ "${font1}Агенты${font}${alignr}"
     + ([ (("" | icon) + " \(count("blocked"))" | color("#DC322F")),
          (("" | icon) + " \(count("working"))" | color("#B58900")),
          (("" | icon) + " \(count("scheduled"))" | color("#268BD2")),
          (("" | icon) + " \(count("done"))" | color("#859900")) ] | join("  ")),
     "" ] | ofNoSession)
  + (if length == 0 then ["агенты отдыхают" | ageColor] | ofNoSession
     else to_entries
       | map((.key + 1) as $number | (.value | render($number) | ofSession($number)) + ([""] | ofNoSession))
       | add
     end)
| join("\n")
