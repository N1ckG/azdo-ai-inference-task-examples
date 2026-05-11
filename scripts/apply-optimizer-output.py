"""
Reads the optimizer JSON response, writes proposed files, creates a branch, commits, and pushes.

Expected JSON structure:
{
  "findings": [...],
  "proposals": {
    "branchSummary": "...",
    "newFiles": [{"path": "...", "content": "..."}],
    "modifiedFiles": [{"path": "...", "content": "..."}],
    "removedFiles": ["..."]
  },
  "report": "..."
}
"""
import json
import os
import re
import subprocess
import sys

response_file = os.environ.get("RESPONSE_FILE", "")
build_id = os.environ.get("BUILD_BUILDID", "0")
notes_path = "/tmp/optimizer-report.md"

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

proposals = data.get("proposals", {})
new_files = proposals.get("newFiles", [])
modified_files = proposals.get("modifiedFiles", [])
removed_files = proposals.get("removedFiles", [])
branch_summary = proposals.get("branchSummary", "workflow optimization")
report = data.get("report", "# Workflow Optimizer Report\n\nNo report generated.")

with open(notes_path, "w") as f:
    f.write(report)

safe_summary = branch_summary.replace("\n", " ").replace("\r", "")[:200]

if not new_files and not modified_files:
    print("No file proposals found — skipping branch creation")
    print(f"##vso[task.setvariable variable=optimizerBranchName]")
    print(f"##vso[task.setvariable variable=reportFile]{notes_path}")
    print(f"##vso[task.setvariable variable=branchSummary]{safe_summary}")
    sys.exit(0)

branch_name = f"optimizer/proposed-{build_id}"

subprocess.run(["git", "config", "user.email", "azure-pipelines@noreply.com"], check=True)
subprocess.run(["git", "config", "user.name", "Azure Pipelines"], check=True)
subprocess.run(["git", "checkout", "-b", branch_name], check=True)

for file_entry in new_files + modified_files:
    file_path = file_entry["path"]
    file_content = file_entry["content"]
    dir_name = os.path.dirname(file_path)
    if dir_name:
        os.makedirs(dir_name, exist_ok=True)
    with open(file_path, "w") as f:
        f.write(file_content)
    subprocess.run(["git", "add", file_path], check=True)
    action = "new" if file_entry in new_files else "modified"
    print(f"  {action}: {file_path}")

if removed_files:
    print(f"  Note: {len(removed_files)} file(s) proposed for removal (not auto-deleted — review in PR):")
    for rf in removed_files:
        print(f"    - {rf}")

commit_msg = f"chore: workflow optimization proposals [build {build_id}]\n\n{branch_summary}"
subprocess.run(["git", "commit", "-m", commit_msg], check=True)
subprocess.run(["git", "push", "origin", branch_name], check=True)

safe_branch = branch_name.replace("\n", "").replace("\r", "")[:100]

print(f"##vso[task.setvariable variable=optimizerBranchName]{safe_branch}")
print(f"##vso[task.setvariable variable=reportFile]{notes_path}")
print(f"##vso[task.setvariable variable=branchSummary]{safe_summary}")
print(f"Proposals pushed to: {branch_name}")
