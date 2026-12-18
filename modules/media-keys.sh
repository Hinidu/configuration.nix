# Serialize key repeats so an older reading cannot replace a newer one.
exec 9>"${XDG_RUNTIME_DIR:?}/media-keys.lock"
flock 9

case "${1-}" in
  brightness-down) reading=$(brightnessctl -m set 10%-) ;;
  brightness-up)   reading=$(brightnessctl -m set +10%) ;;
  volume-down)     pamixer -d 5 ;;
  volume-up)       pamixer -i 5 ;;
  mute)            pamixer -t ;;
  *) echo "Unknown media key: ${1-}" >&2; exit 2 ;;
esac

if [[ $1 == brightness-* ]]; then
  IFS=, read -r _ _ _ percent _ <<< "$reading"
  level=${percent%\%}
  title="Яркость"
else
  level=$(pamixer --get-volume)
  muted=$(pamixer --get-mute)
  case "$muted" in
    true)  title="Звук выключен" ;;
    false) title="Громкость" ;;
    *) echo "Invalid pamixer mute state: $muted" >&2; exit 1 ;;
  esac
fi

if [[ ! $level =~ ^[0-9]+$ ]]; then
  echo "Invalid level for $1: $level" >&2
  exit 1
fi

exec notify-send --app-name=media-keys --transient --expire-time=1300 \
  --hint=int:value:"$level" "$title"
