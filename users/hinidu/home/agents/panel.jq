# Text of the conky side panel: every visible session with its full name and,
# for the ones waiting for you, the question. $columns is the panel width in
# characters, $columnWidth the width of one in conky's units, $gotoOrigin
# where ${goto} puts column 0, $iconShift how much to raise a line around an
# icon (see agents.nix); $bodyColor and $focusColor are hex without "#", from
# modules/solarized.nix.
import "sessions" as sessions;

def maxQuestionLines: 6;

# Conky expands variables and strips comments including the newline.
def escape: gsub("\\$"; "$$") | gsub("#"; "\\#");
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

# Nerd Font console icon for a background shell.
def shellIcon: [983437] | implode;

# Lines of one thing the session waits for: an icon, then the text wrapped
# under it, at most $maxLines of them. Not "$icon": a parameter named so is
# also a local "icon" filter and would hide the def above.
def waitLines($glyph; $hex; $text; $maxLines):
  ($text | sessions::wrap($columns - 6)) as $lines
  | $lines[0:$maxLines]
  | if ($lines | length) > $maxLines then .[-1] += "…" else . end
  | to_entries
  | map(if .key == 0 then
          toColumn(3.5) + ($glyph | icon | color($hex)) + toColumn(6)
        else indent + "  " end
        + (.value | escape | questionColor));

def waitingLines:
  [.commands[] | waitLines(shellIcon; "#268BD2"; .; maxTaskLines)[]]
  + [.reminders[] | waitLines(""; "#268BD2"; .; maxTaskLines)[]];

def reviewLines:
  [.reviews[]?
   | (if .open then "▶ " else "· " end) + .name
     + (if .count > 0 then " · " + (.count | tostring) else "" end)
     + (if .others == [] then ""
        elif (.others | length) == 1 then ", ещё в сессии " + .others[0]
        else ", ещё в сессиях " + (.others | join(", "))
        end)
   | sessions::wrap($columns - 4)[]
   | indent + (escape | ageColor)];

# Only the first nine sessions have M-s shortcuts in xmonad.
def render($number):
  sessions::stateStyle as $style
  | .focused as $focused
  | (.name | sessions::wrap($columns - 4)
     | map(escape | if $focused then color("#\($focusColor)") else . end)) as $nameLines
  | (if .state == "working" and (.needs // "") != "" then
       waitLines(""; "#DC322F"; .needs; maxQuestionLines)
     else
       (.needs + .warning // "" | sessions::wrap($columns - 4)) as $lines
       | ($lines[:maxQuestionLines] | map(indent + (escape | questionColor)))
         + (if ($lines | length) > maxQuestionLines
            then [indent + ("…" | questionColor)] else [] end)
     end) as $questionLines
  | [ (if $number <= 9 then ($number | tostring | numberColor) else "" end)
      + toColumn(1.5) + ($style.icon | icon | color($style.color))
      + toColumn(4) + $nameLines[0] ]
    + ($nameLines[1:] | map(indent + .))
    + reviewLines
    + $questionLines
    + waitingLines
    + [ indent + ([
          (if $style.known then empty else .state | tostring | escape end),
          (.since | sessions::ageText)
        ] | join(" · ") | ageColor) ]
  | if $focused then map(focusStripe + .) else . end;

def count($state): map(select(.state == $state)) | length;

# Every line starts with the number of its session and a tab, or just a tab
# for the header and the blank lines: codex-panel keeps the numbers for
# a click on a line to find its session and gives conky the rest
def ofSession($number): map("\($number)\t" + .);
def ofNoSession: map("\t" + .);

.sessions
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
