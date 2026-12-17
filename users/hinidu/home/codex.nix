{ config, lib, ... }:

let
  gta = config.programs.fish.shellAliases.gta or null;
in
{
  programs.codex = {
    enable = true;
    # Installed system-wide. The CLI owns its writable config.toml (model and trust).
    package = null;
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

    context = builtins.readFile ./AGENTS.md + ''

      ## Review

      I delegate implementation to agents, including small changes. I personally
      review all code that goes to production. I may use one-off helper scripts
      without reviewing them. I primarily use Zed to explore code and review diffs.

      Never open or focus Zed without my explicit request for this review.
      Show small diffs in chat. For larger diffs, summarize the changes and
      use the built-in user-input request to offer "Открыть в Zed" and
      "Показать в чате". If unavailable, ask in chat. Wait for my choice.
      Ask for commit approval separately after showing the diff.

      When I choose Zed or ask for it directly, open Uncommitted Changes
      in a separate window for each repository, including changed submodules.
      Reuse the matching window or run `zeditor --new <repo-root>`.
      On X11, use `xdotool` to activate the target Zed window and verify
      focus before sending keys. Open the command palette with Ctrl+Shift+P,
      type `git diff` and press Enter. Verify that ProjectDiff is active
      in that workspace. Avoid temporary copies and `zeditor --diff` here.
      If automation fails, tell me how to run `git: diff` manually.
    '' + lib.optionalString (gta != null) ''

      ## Git trunk

      Run `gta` as `${gta}` in a standalone command.
      For authenticated operations, request one-time host execution
      (`require_escalated`) and show the exact command for approval.
      Let the tool handle authentication. Never read or print its token.
    '';
  };
}
