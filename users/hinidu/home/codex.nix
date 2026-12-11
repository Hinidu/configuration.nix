{ lib, ... }:

{
  programs.codex = {
    enable = true;
    # Installed system-wide. The CLI owns its writable config.toml (model and trust).
    package = null;
    # Reuse the personal working agreements with client-neutral examples.
    context = lib.replaceStrings
      [ "/home/hinidu/.claude/jobs/<id>/tmp/dialog.png" "$CLAUDE_JOB_DIR" "EnterWorktree, " ]
      [ "/tmp/dialog.png" "$TMPDIR" "" ]
      (builtins.readFile ./claude/CLAUDE.md) + ''

      ## Review

      I delegate implementation to agents, including small changes. I personally
      review all code that goes to production. I may use one-off helper scripts
      without reviewing them. I primarily use Zed to explore code and review diffs.
    '';
  };
}
