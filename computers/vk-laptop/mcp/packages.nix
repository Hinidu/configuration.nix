{ pkgs }:

let
  python = pkgs.python3Packages;
  wheels = builtins.fromJSON (builtins.readFile ./wheels.json);
  wheel = name: dependencies: extra:
    let
      source = wheels.${name};
    in
    python.buildPythonPackage ({
      pname = name;
      inherit (source) version;
      format = "wheel";
      src = pkgs.fetchurl { inherit (source) url hash; };
      inherit dependencies;
    } // extra);

  # The client needs tqdm >= 4.67.3. nixpkgs currently has 4.67.1.
  tqdm = wheel "tqdm" [ ] { };
  client = wheel "ytsaurus-client"
    (with python; [
      argcomplete
      charset-normalizer
      decorator
      distro
      simplejson
      typing-extensions
    ] ++ [ tqdm ])
    {
      # The client and MCP ship different parts of the same yt package.
      postInstall = ''
        cat >> "$out/${pkgs.python3.sitePackages}/yt/__init__.py" <<'PYTHON'
        from pkgutil import extend_path
        __path__ = extend_path(__path__, __name__)
        PYTHON
      '';
    };
  yson = wheel "ytsaurus-yson" [ client ] {
    nativeBuildInputs = [ pkgs.autoPatchelfHook ];
    buildInputs = [ pkgs.stdenv.cc.cc.lib ];
    pythonImportsCheck = [ "yt_yson_bindings" ];
  };
in
{
  node = pkgs.importNpmLock.buildNodeModules {
    npmRoot = ./.;
    inherit (pkgs) nodejs;
    derivationArgs.npmRebuildFlags = [ "--ignore-scripts" ];
  };

  yt = wheel "ytsaurus-mcp" [ client yson python.mcp python.pydantic ] {
    pythonImportsCheck = [ "yt.mcp.bin.mcp_yt_server" ];
  };
}
