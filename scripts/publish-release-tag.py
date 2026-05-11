"""
Reads the categorization JSON from the AI response, creates a git tag, and writes release notes.

Expected JSON structure:
{
  "newVersion": "v1.2.3",
  "bumpType": "minor",
  "summary": "...",
  "sections": { "breaking": [...], "features": [...], "fixes": [...], "other": [...] },
  "markdown": "# Release v1.2.3\n\n..."
}
"""
import json
import os
import re
import subprocess
import sys

response_file = os.environ.get("RESPONSE_FILE", "")
build_id = os.environ.get("BUILD_BUILDID", "0")

if not response_file or not os.path.exists(response_file):
    print(f"ERROR: RESPONSE_FILE not set or not found: {response_file}", file=sys.stderr)
    sys.exit(1)

with open(response_file) as f:
    raw = f.read().strip()

json_match = re.search(r"```json\s*(.*?)\s*```", raw, re.DOTALL)
if json_match:
    data = json.loads(json_match.group(1))
else:
    data = json.loads(raw)

new_version = data.get("newVersion", "")
if not new_version.startswith("v"):
    new_version = f"v{new_version}"

bump_type = data.get("bumpType", "patch")
markdown = data.get("markdown", f"# {new_version}\n\nNo release notes generated.")
summary = data.get("summary", "")

print(f"New version: {new_version} ({bump_type})")
print(f"Summary: {summary}")

subprocess.run(["git", "config", "user.email", "azure-pipelines@noreply.com"], check=True)
subprocess.run(["git", "config", "user.name", "Azure Pipelines"], check=True)
subprocess.run(["git", "tag", "-a", new_version, "-m", f"Release {new_version}: {summary}"], check=True)
subprocess.run(["git", "push", "origin", new_version], check=True)

notes_file = "/tmp/release-notes.md"
with open(notes_file, "w") as f:
    f.write(markdown)

safe_version = new_version.replace("\n", "").replace("\r", "")[:50]
safe_summary = summary.replace("\n", " ").replace("\r", "")[:200]
safe_bump = bump_type.replace("\n", "").replace("\r", "")[:20]

print(f"##vso[task.setvariable variable=releaseVersion]{safe_version}")
print(f"##vso[task.setvariable variable=releaseSummary]{safe_summary}")
print(f"##vso[task.setvariable variable=releaseBumpType]{safe_bump}")
print(f"##vso[task.setvariable variable=notesFile]{notes_file}")
print(f"Tag pushed: {new_version}")
