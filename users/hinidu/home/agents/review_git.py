"""Git operations shared by review creation and publication."""

from pathlib import Path
import subprocess


def git(repo, *arguments, missing_ok=False):
    result = subprocess.run(
        ["git", "-C", repo, *arguments], text=True, capture_output=True
    )
    if missing_ok and result.returncode == 1:
        return ""
    if result.returncode:
        reason = result.stderr.strip() or result.stdout.strip() or "failed"
        raise ValueError(f"git {' '.join(arguments)} in {repo}: {reason}")
    return result.stdout.removesuffix("\n")


def create_commit(repo, paths, messages):
    # Run from the repository root with literal paths, even for names
    # containing Git pathspec metacharacters.
    names = []
    for path in paths:
        file = Path(path).absolute()
        if file.is_dir() or ".." in file.parts:
            raise ValueError(f"Specify individual files inside {repo}: {path}")
        names.append(str(file.relative_to(repo)))
    if not names:
        raise ValueError("No files specified")
    before = git(repo, "rev-parse", "--verify", "--quiet", "HEAD",
                 missing_ok=True)
    literal = ["--literal-pathspecs"]
    if git(repo, *literal, "diff", "--cached", "--name-only", "--", *names):
        raise ValueError("A selected file already has staged changes")
    untracked = git(repo, *literal, "ls-files", "--others", "-z", "--", *names)
    if untracked:
        new_files = untracked.rstrip("\0").split("\0")
        git(repo, *literal, "add", "-N", "--", *new_files)
    options = [part for message in messages for part in ("-m", message)]
    git(repo, *literal, "commit", "--only", *options, "--", *names)
    revision = git(repo, "rev-parse", "HEAD")
    if git(repo, "show", "-s", "--format=%P", revision) != before:
        raise ValueError("HEAD changed concurrently, inspect git log")
    return revision
