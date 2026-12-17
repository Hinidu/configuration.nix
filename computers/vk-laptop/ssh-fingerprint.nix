# Every use of the SSH key in ssh-agent asks for a finger on the reader
# (fprintd in default.nix). A key enters the agent unlocked, and any process
# that reaches the agent's socket could otherwise sign with it, a Codex
# session or a hijacked npm package among them.
#
# AddKeysToAgent confirm marks the key so that ssh-agent runs SSH_ASKPASS
# (with SSH_ASKPASS_PROMPT=confirm) before each signature; the script below
# answers with fprintd-verify. The notification describes a likely action
# but never decides whether to sign. Other requests (passphrases) still go
# to x11-ssh-askpass. A key added before this took effect stays
# unconfirmed until it is re-added: `ssh-add -D`.
{ config, lib, pkgs, ... }:
let
  passphraseAskpass = "${pkgs.x11_ssh_askpass}/libexec/x11-ssh-askpass";

  # Compare /proc/PID/exe to the packaged binaries, never to argv[0].
  codex = pkgs.callPackage ../../packages/codex.nix { };
  programs = {
    ssh = "${config.programs.ssh.package}/bin/ssh";
    ssh-keygen = "${config.programs.ssh.package}/bin/ssh-keygen";
    git = "${pkgs.git}/bin/git";
    git-lfs = "${pkgs.git-lfs}/bin/git-lfs";
    kitty = "${pkgs.kitty}/bin/.kitty-wrapped";
    Zed = "${pkgs.zed-editor}/libexec/.zed-editor-wrapped";
    Codex = "${codex}/libexec/codex/bin/codex";
  };

  fingerprintAskpass = pkgs.writeShellApplication {
    name = "ssh-askpass-fingerprint";
    runtimeInputs = with pkgs; [ coreutils fprintd gnugrep libnotify python3 ];
    text = ''
      if [ "''${SSH_ASKPASS_PROMPT:-}" != confirm ]; then
        exec ${passphraseAskpass} "$@"
      fi

      # A missing notification daemon mustn't stop the check itself.
      notification=$(python3 -I ${./ssh-request.py} \
        ${lib.escapeShellArg (builtins.toJSON programs)} \
        "''${1:-}") || notification=""

      # Allowed only on an explicit match; no match, a timeout or a busy
      # reader (sudo or the screen locker using it) deny the signature
      if timeout 30 fprintd-verify 2>&1 |
        grep -q "Verify result: verify-match"; then
        result=allowed
        message="Использование SSH-ключа разрешено"
      else
        result=denied
        message="Использование SSH-ключа запрещено"
      fi

      notify-send ''${notification:+--replace-id="$notification"} \
        --expire-time=3000 \
        --app-name=ssh-agent "$message" || true
      [ "$result" = allowed ]
    '';
  };
in
{
  programs.ssh.askPassword = lib.getExe fingerprintAskpass;
  # Each use is confirmed, so the key may stay in the agent for the whole
  # session instead of asking for the passphrase again every hour
  programs.ssh.agentTimeout = null;

  programs.ssh.knownHosts."gitlab.corp.mail.ru".publicKey =
    "ssh-ed25519 "
    + "AAAAC3NzaC1lZDI1NTE5AAAAINYtR/EUfA77y8Lq8Gs1nivK8n0YxifzcBH1gXsErjJw";

  home-manager.users.hinidu.programs.ssh.settings = {
    "*".AddKeysToAgent = "confirm";
    # One git operation in an LFS repo opens several SSH connections (git
    # itself, git-lfs-authenticate, the pre-push hook), each a signature and a
    # finger. The first connection becomes a master, the next ones run through
    # it without the agent; it lingers 5 minutes after the last of them. Until
    # then any of my processes can reach this host through the master's socket
    # without a finger: the trade-off is scoped to this host only
    "gitlab.corp.mail.ru" = {
      ControlMaster = "auto";
      ControlPath = "\${XDG_RUNTIME_DIR}/ssh-control-%C";
      ControlPersist = "5m";
    };
  };
}
