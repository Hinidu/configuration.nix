{ config, pkgs, ... }:

let
  session = "graphical-session.target";
  weather = pkgs.writeShellScriptBin "desktop-weather" ''
    export WEATHER_X11=${pkgs.libx11}/lib/libX11.so.6
    export WEATHER_SHAPE=${pkgs.libxext}/lib/libXext.so.6
    export WEATHER_BAR=${toString config.display.bars.main.height}
    export WEATHER_AC=/sys/class/power_supply/${config.devices.acAdapter}/online
    exec ${pkgs.python3}/bin/python3 ${./weather.py} "$@"
  '';
in
{
  environment.systemPackages = [ weather ];

  systemd.user.services.desktop-weather = {
    description = "Seasonal effects for XMonad";
    wantedBy = [ session ];
    after = [ session ];
    partOf = [ session ];
    serviceConfig.ExecStart = "${weather}/bin/desktop-weather run";
  };
}
