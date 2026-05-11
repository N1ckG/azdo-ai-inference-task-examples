"""
Reads prompts/release-notes-categorize.md, strips YAML frontmatter, substitutes {{variables}}.
Reads commit log and changed files from /tmp/commits.txt and /tmp/changed-files.txt.
Writes assembled prompt to /tmp/release-notes-assembled.txt.
"""
import re
import os

PROMPT_TEMPLATE = "prompts/release-notes-categorize.md"
COMMITS_FILE = "/tmp/commits.txt"
CHANGED_FILES_FILE = "/tmp/changed-files.txt"
OUTPUT_FILE = "/tmp/release-notes-assembled.txt"

with open(PROMPT_TEMPLATE) as f:
    content = f.read()
content = re.sub(r"^---\n.*?\n---\n", "", content, flags=re.DOTALL)

try:
    with open(COMMITS_FILE) as f:
        commit_log = f.read().strip() or "(no commits)"
except FileNotFoundError:
    commit_log = "(no commits)"

try:
    with open(CHANGED_FILES_FILE) as f:
        changed_files = f.read().strip() or "(no changed files)"
except FileNotFoundError:
    changed_files = "(no changed files)"

subs = {
    "lastTag": os.environ.get("LAST_TAG", "v0.0.0"),
    "commitLog": commit_log,
    "changedFiles": changed_files,
    "repositoryName": os.environ.get("REPOSITORY_NAME", ""),
    "buildId": os.environ.get("BUILD_ID", ""),
}

for k, v in subs.items():
    content = content.replace("{{" + k + "}}", v)

with open(OUTPUT_FILE, "w") as f:
    f.write(content)

print(f"Prompt assembled: {len(content)} chars")
print(f"  Last tag: {subs['lastTag']}")
print(f"  Commits: {len([l for l in commit_log.splitlines() if l.strip()])}")
