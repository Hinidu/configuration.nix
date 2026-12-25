{ config, lib, pkgs, ... }:

{
  # Keep JDK 21 off PATH so legacy Gradle builds can still use JDK 11.
  environment.variables.JAVA21_HOME = pkgs.jdk21.home;

  environment.systemPackages = with pkgs; [
    amneziawg-go
    amneziawg-tools
    android-tools
    awscli2
    beam.packages.erlang_27.elixir_1_17
    binutils
    blender
    bubblewrap
    clang
    clang-tools
    cmake
    (callPackage ../packages/codex.nix { })
    csharp-ls
    curl
    dmenu
    dnsutils
    dotnetCorePackages.sdk_10_0
    elixir-ls
    elmPackages.elm
    erlang_27
    exiftool
    f2fs-tools
    f3
    ffmpeg
    file
    fish
    # Libraries importable from ghc/ghci. Don't add xmonad here: its vanilla
    # binary would shadow the configured one in PATH.
    (haskellPackages.ghcWithPackages (hsPkgs: [ hsPkgs.random ]))
    git
    git-filter-repo
    gitleaks
    gnumake
    htop
    imagemagick
    inetutils
    jq
    lldb
    lshw
    lua5_1
    luit
    neovim
    nil
    nixpkgs-fmt
    nodejs
    ntfs3g
    openssl
    p7zip
    pamixer
    pandoc
    (callPackage ../packages/perfetto.nix { })
    pinentry-curses
    poppler-utils
    protobuf
    (python3.withPackages (
      ps: with ps; [
        aiohttp
        boto3
        paramiko
        pandas
        matplotlib
        duckdb
        jinja2
        kubernetes
        pyarrow
        pymupdf
        pytest
        pyyaml
        requests
        tree-sitter
        tree-sitter-language-pack
        whatthepatch
        xlrd
      ]
    ))
    qrencode
    rclone
    redis
    ripgrep
    roslyn-ls
    ruby
    scc
    ssm-session-manager-plugin
    terraform
    typescript
    unrar
    unzip
    usbutils
    uv
    wget
    woeusb-ng
    xmessage
    xray
    zip
  ];

  programs.amnezia-vpn.enable = true;

  programs.fish.enable = true;
  programs.gnupg.agent = {
    enable = true;
  };
  programs.ssh.startAgent = true;
  # A key added to the agent (AddKeysToAgent in users/hinidu/home/ssh.nix)
  # stays unlocked for any process that reaches its socket; drop it after an
  # hour, then the next use asks for the passphrase again. A host with a
  # fingerprint reader confirms each use instead
  # (computers/vk-laptop/ssh-fingerprint.nix)
  programs.ssh.agentTimeout = lib.mkDefault "1h";

  programs.nix-ld.enable = true;
  programs.nix-ld.libraries = with pkgs; [
    stdenv.cc.cc
    zlib
    icu
    openssl
    libcap
    attr
    util-linux
  ];

  services.udev.extraRules = ''
    SUBSYSTEM=="usb", ATTR{idVendor}=="18d1", ATTR{idProduct}=="4ee2", MODE="0600", OWNER="hinidu"
  '';

  services.unclutter.enable = true;

  virtualisation.docker.enable = true;
  # Builds leave stopped containers, images and build cache behind, which
  # took ~100G before this was turned on; whatever was used in the last week
  # stays, so the current project doesn't pull and rebuild everything again
  virtualisation.docker.autoPrune = {
    enable = true;
    flags = [ "--all" "--filter" "until=168h" ];
  };
}
