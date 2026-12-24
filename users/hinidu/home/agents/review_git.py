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


def ensure_idle(repo):
    for marker in ("MERGE_HEAD", "CHERRY_PICK_HEAD", "REVERT_HEAD",
                   "rebase-apply", "rebase-merge", "sequencer"):
        path = git(repo, "rev-parse", "--path-format=absolute",
                   "--git-path", marker)
        if Path(path).exists():
            raise ValueError(f"Git operation in progress: {marker}")


def create_commit(repo, paths, messages):
    # Run from the repository root with literal paths, even for names
    # containing Git pathspec metacharacters.
    ensure_idle(repo)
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


def checkout(repo):
    ensure_idle(repo)
    if git(repo, "status", "--porcelain", "--untracked-files=normal"):
        raise ValueError("Preparation requires a clean checkout and index")
    branch = git(repo, "symbolic-ref", "HEAD")
    upstream = git(repo, "rev-parse", "@{upstream}")
    git(repo, "merge-base", "--is-ancestor", upstream, "HEAD")
    return branch, upstream, git(repo, "rev-parse", "HEAD")


def delta(repo, revision):
    # Compare path bytes, modes and both blob IDs, including binary changes.
    return subprocess.check_output([
        "git", "-C", repo, "diff-tree", "--no-commit-id", "-r", "-z",
        "--no-renames", "--raw", "--no-abbrev", revision + "^", revision,
    ])


def replay(repo, branch, head, parent, revision):
    if git(repo, "for-each-ref", "--contains", revision, "refs/remotes"):
        raise ValueError(f"Already published on another branch: {revision}")
    headers = git(repo, "cat-file", "commit", revision).split("\n\n", 1)[0]
    if "\ngpgsig" in headers:
        raise ValueError(f"Cannot preserve the signature of {revision}")
    result = git(repo, "replay", "--ref-action=print", "--ref=" + branch,
                 "--onto=" + parent, revision + "^!").split()
    if (len(result) != 4 or result[:2] != ["update", branch]
            or result[3] != head):
        raise ValueError(f"Unexpected replay result for {revision}: {result}")
    replacement = result[2]
    def metadata(commit):
        raw = git(repo, "cat-file", "commit", commit)
        headers, message = raw.split("\n\n", 1)
        author = next(line for line in headers.splitlines()
                      if line.startswith("author "))
        return author, message

    if metadata(revision) != metadata(replacement):
        raise ValueError(f"Reordering changes metadata of {revision}")
    if (git(repo, "show", "-s", "--format=%P", replacement) != parent
            or delta(repo, revision) != delta(repo, replacement)):
        raise ValueError(f"Reordering changes the diff of {revision}")
    return replacement


def plan(repo, snapshot, approved, registered):
    branch, upstream, head = snapshot
    commits = git(repo, "rev-list", "--reverse", upstream + ".." + head)
    history = commits.splitlines()
    if git(repo, "rev-list", "--merges", upstream + ".." + head):
        raise ValueError("Cannot reorder merges")
    # Feature reviews stay open across pushes. Only a published prefix
    # may be skipped, and it must belong to the current upstream.
    unpublished = set(history)
    for index, revision in enumerate(approved):
        if revision in unpublished:
            approved = approved[index:]
            break
        git(repo, "merge-base", "--is-ancestor", revision, upstream)
    else:
        raise ValueError("No unpublished session commits")
    selected = set(approved)
    if [sha for sha in history if sha in selected] != approved:
        raise ValueError("Reviewed commits differ from unpublished history")
    if history[:len(approved)] == approved:
        return head, {}
    if unknown := set(history) - registered:
        raise ValueError(f"Unregistered local commits: {sorted(unknown)}")

    ordered = approved + [sha for sha in history if sha not in selected]
    replacements = {}
    parent = upstream
    for original, revision in zip(history, ordered, strict=True):
        if replacements or original != revision:
            parent = replay(repo, branch, head, parent, revision)
            replacements[revision] = parent
        else:
            parent = revision
    if git(repo, "rev-parse", parent + "^{tree}") != git(
        repo, "rev-parse", head + "^{tree}"
    ):
        raise ValueError("Reordering changes the final tree")
    return parent, replacements
