# Nerd Font icon and Solarized color of a state (hand, hourglass, clock, check). An unknown state gets a
# warning sign and is shown with its name instead of being guessed.
def stateStyle:
  if .state == "blocked" then { icon: "\uf256", color: "#DC322F", known: true }
  elif .state == "working" then { icon: "\uf252", color: "#B58900", known: true }
  elif .state == "scheduled" then { icon: "\uf017", color: "#268BD2", known: true }
  elif .state == "done" then { icon: "\uf00c", color: "#859900", known: true }
  else { icon: "\uf071", color: "#CB4B16", known: false }
  end;

# "5 мин", "3 ч", "2 д"
def ageText:
  (now - .) as $seconds
  | if $seconds < 60 then "только что"
    elif $seconds < 3600 then "\($seconds / 60 | floor) мин"
    elif $seconds < 86400 then "\($seconds / 3600 | floor) ч"
    else "\($seconds / 86400 | floor) д"
    end;

# Word wrap into an array of lines no longer than $width; a word longer than
# the line is cut into pieces
def wrap($width):
  split("\n")
  | map(
      reduce (split(" ")[] | select(length > 0)) as $word ([];
        if length > 0 and (.[-1] | length) + 1 + ($word | length) <= $width
        then .[-1] += " " + $word
        else . + [$word]
        end)
      | map(. as $line | [range(0; $line | length; $width) | $line[.:. + $width]])
      | add // [])
  | add // [];
