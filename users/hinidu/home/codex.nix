{ config, lib, ... }:

let
  gta = config.programs.fish.shellAliases.gta or null;
in
{
  programs.codex = {
    enable = true;
    # Installed system-wide. The CLI owns its writable config.toml (model and trust).
    package = null;
    # Match Claude's Git and Nix exceptions for standalone commands.
    rules.development = ''
      prefix_rule(
          pattern = ["git", ["add", "commit", "fetch", "pull", "push"]],
          decision = "allow",
      )
      prefix_rule(pattern = ["nix"], decision = "allow")
      prefix_rule(pattern = ["nixos-rebuild", "dry-build"], decision = "allow")
    '';
    rules.gta = lib.mkIf (gta != null) ''
      prefix_rule(pattern = [${builtins.toJSON gta}], decision = "prompt")
    '';

    # Reuse the personal working agreements with client-neutral examples.
    context = lib.replaceStrings
      [ "/home/hinidu/.claude/jobs/<id>/tmp/dialog.png" "$CLAUDE_JOB_DIR" "EnterWorktree, " ]
      [ "/tmp/dialog.png" "$TMPDIR" "" ]
      (builtins.readFile ./claude/CLAUDE.md) + ''

      ## Review

      I delegate implementation to agents, including small changes. I personally
      review all code that goes to production. I may use one-off helper scripts
      without reviewing them. I primarily use Zed to explore code and review diffs.
    '' + lib.optionalString (gta != null) ''

      ## Git trunk

      Run `gta` as `${gta}` in a standalone command.
      For authenticated operations, request one-time host execution
      (`require_escalated`) and show the exact command for approval.
      Let the tool handle authentication. Never read or print its token.
    '';
  };
}
