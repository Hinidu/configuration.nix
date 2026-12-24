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
      without reviewing them. Use Neovim with Fugitive for review by default.

      In a Codex session, run `agents-review add <repo-root>` before editing
      each repository, including changed submodules. Register additional
      repositories as you discover them. The command uses CODEX_THREAD_ID.
      Run review commands separately. If the sandbox blocks access to the
      desktop or the runtime directory, request host access for that command.

      When ready for review, run `agents-review show`. It opens or updates
      Fugitive in the background. Leave focus where it is. Summarize the
      changes and proposed commits in chat. After corrections, run show again.
      If the viewer is unavailable, show the diff in chat. Ask for approval
      before committing unless we agreed on a separate feature branch.

      After the last approved commit in each repository, run
      `agents-review finish <repo-root>`. On a separate feature branch, keep
      the review through development. Before merging, run
      `agents-review show --base <target> <repo-root>` for each branch.
      Repeat after new commits to update the reviewed revisions. Review
      starts at the oldest commit. Backspace shows the whole branch.
      Plain show reopens the recorded reviews. To return to uncommitted
      changes, run `agents-review show --status <repo-root>`. Finish after
      the approved merge. Never discard unsaved changes to close a review.

      Only use Zed on my explicit request for this review.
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
