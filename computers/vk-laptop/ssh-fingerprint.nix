# Every use of the SSH key in ssh-agent asks for a finger on the reader
# (fprintd in default.nix). A key enters the agent unlocked, and any process
# that reaches the agent's socket could otherwise sign with it, a Codex
# session or a hijacked npm package among them.
#
# AddKeysToAgent confirm marks the key so that ssh-agent runs SSH_ASKPASS
# (with SSH_ASKPASS_PROMPT=confirm) before each signature; the script below
# answers with fprintd-verify, and a dunst notification says which command
# asks for the key (found by its connection to the agent's socket). Any other askpass request (a passphrase) goes to the usual
# x11-ssh-askpass dialog. A key added before this took effect stays
# unconfirmed until it is re-added: `ssh-add -D`.
{ lib, pkgs, ... }:
let
  passphraseAskpass = "${pkgs.x11_ssh_askpass}/libexec/x11-ssh-askpass";

  fingerprintAskpass = pkgs.writeShellApplication {
    name = "ssh-askpass-fingerprint";
    runtimeInputs = with pkgs; [ coreutils fprintd gawk gnugrep iproute2 libnotify ];
    text = ''
      if [ "''${SSH_ASKPASS_PROMPT:-}" != confirm ]; then
        exec ${passphraseAskpass} "$@"
      fi

      agentSocket="''${XDG_RUNTIME_DIR:-/run/user/$(id -u)}/ssh-agent"

      # The processes connected to the agent's socket right now: ssh-agent
      # asks while the requesting client waits on its connection. `ss` lists
      # the agent's end with the inode of the client's end, and the client's
      # end with its process
      agentClients() {
        ss -xpn | awk -v socket="$agentSocket" '
          $5 == socket { clientInodes[$8] = 1; next }
          { lines[$6] = $0 }
          END {
            for (inode in clientInodes) {
              if (match(lines[inode], /pid=[0-9]+/)) {
                print substr(lines[inode], RSTART + 4, RLENGTH - 4)
              }
            }
          }'
      }

      # A client with the processes that started it, e.g. ssh <- git push <-
      # bash <- codex. A process can rewrite its command line, so this tells
      # who asks in the usual case, it doesn't prove it
      processChain() {
        local pid=$1 depth=0 command
        while [ "$pid" -gt 1 ] && [ "$depth" -lt 5 ] && [ -r "/proc/$pid/cmdline" ]; do
          command=$(tr '\0' ' ' < "/proc/$pid/cmdline" | cut -c 1-100)
          if [ "$depth" -eq 0 ]; then echo "$command"; else echo "← $command"; fi
          pid=$(awk '/^PPid:/ { print $2 }' "/proc/$pid/status")
          depth=$((depth + 1))
        done
      }

      requesters=""
      for clientPid in $(agentClients); do
        requesters+="$(processChain "$clientPid")"$'\n\n'
      done

      # Translate OpenSSH's labels, preserving the key and any extra details.
      prompt="''${1:-}"
      prompt="''${prompt/#Allow use of key /Разрешить использование ключа }"
      prompt="''${prompt/$'\nKey fingerprint '/$'\nОтпечаток ключа '}"
      if [ -z "$requesters" ]; then
        requesters=$'Неизвестный процесс\n\n'
      fi

      # A missing notification daemon mustn't stop the check itself.
      notification=$(notify-send --print-id --urgency=critical \
        --app-name=ssh-agent "SSH: приложите палец к сканеру" \
        "$requesters$prompt") || notification=""

      # Allowed only on an explicit match; no match, a timeout or a busy
      # reader (sudo or the screen locker using it) deny the signature
      if timeout 30 fprintd-verify 2>&1 | grep -q "Verify result: verify-match"; then
        result=allowed
        message="Использование SSH-ключа разрешено"
      else
        result=denied
        message="Использование SSH-ключа запрещено"
      fi

      notify-send ''${notification:+--replace-id="$notification"} --expire-time=3000 \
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
