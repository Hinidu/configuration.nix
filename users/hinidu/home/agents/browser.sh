# The Home Manager wrapper sets driver and client to their store paths.
if [[ ${1:-} == --help ]]; then
  cat <<'HELP'
agents-browser login [URL]  Open Chrome for manual login. Close it when done.
agents-browser [URL]        Read one command per line until quit or EOF.

open URL                Navigate to an HTTP(S) page
snapshot [selector]     Show the accessibility tree
screenshot [selector]   Save a private PNG and print its absolute path
click selector          Click a Playwright locator, e.g. text=Next
fill ["selector","text"]
press key               Press a key, e.g. Enter
wait selector           Wait for a visible element
eval expression         Evaluate JavaScript in the current page
tabs                    List open tabs
tab number              Select a tab (numbered from 1)
quit                    Close the browser
HELP
  exit 0
fi

login=false
if [[ ${1:-} == login ]]; then
  login=true
  shift
fi
if (( $# > 1 )) || [[ $# == 1 && ! $1 =~ ^https?://.+ ]]; then
  echo "Expected a single HTTP(S) URL. See agents-browser --help." >&2
  exit 1
fi

umask 077
profile="${XDG_DATA_HOME:-$HOME/.local/share}/agents-browser"
if [[ -L $profile ]]; then
  echo "Refusing a symlink as the agents-browser profile." >&2
  exit 1
fi
mkdir -p "$profile"
# Chrome can forward a second invocation to the running browser. Keep
# manual login and automation mutually exclusive even before Chrome starts.
exec 9<"$profile"
if ! flock -n 9; then
  echo "The agents-browser profile is busy. Retry after it closes." >&2
  exit 1
fi

# Crash reports, mimeapps.list and font caches ignore --user-data-dir.
export XDG_CONFIG_HOME="$profile/config"
export XDG_DATA_HOME="$profile/share"
export XDG_CACHE_HOME="$profile/cache"
unset CHROME_CONFIG_HOME

chrome=$(command -v google-chrome-stable)
if "$login"; then
  "$chrome" --user-data-dir="$profile" --disable-sync --no-first-run \
    --no-default-browser-check --disable-background-mode "${1:-about:blank}"
else
  unset DISPLAY WAYLAND_DISPLAY XAUTHORITY
  exec node "$client" "$driver" "$chrome" "$profile" "$@"
fi
