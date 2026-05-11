"""
Reads the AI analysis JSON response, applies the suggested fixes to source files,
creates a fix branch, commits, and pushes to origin.

Expected JSON structure:
{
  "rootCause": "Brief description",
  "analysis": "Detailed analysis",
  "fixes": [
    { "file": "relative/path/to/file.cs", "content": "full corrected file content" }
  ]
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

# Extract JSON from markdown code blocks if present
json_match = re.search(r"```json\s*(.*?)\s*```", raw, re.DOTALL)
if json_match:
    fix_data = json.loads(json_match.group(1))
else:
    fix_data = json.loads(raw)

fixes = fix_data.get("fixes", [])
root_cause = fix_data.get("rootCause", "unknown error")

if not fixes:
    print("ERROR: No fixes found in AI response", file=sys.stderr)
    print("Response was:", raw[:500], file=sys.stderr)
    sys.exit(1)

print(f"Root cause: {root_cause}")
print(f"Applying {len(fixes)} fix(es)...")

branch_name = f"fix/ai-error-fix-{build_id}"

subprocess.run(["git", "config", "user.email", "azure-pipelines@noreply.com"], check=True)
subprocess.run(["git", "config", "user.name", "Azure Pipelines"], check=True)
subprocess.run(["git", "checkout", "-b", branch_name], check=True)

for fix in fixes:
    file_path = fix["file"]
    file_content = fix["content"]
    dir_name = os.path.dirname(file_path)
    if dir_name:
        os.makedirs(dir_name, exist_ok=True)
    with open(file_path, "w") as f:
        f.write(file_content)
    subprocess.run(["git", "add", file_path], check=True)
    print(f"  Fixed: {file_path}")

commit_msg = f"fix: AI-generated fix for runtime NullReferenceException [build {build_id}]"
subprocess.run(["git", "commit", "-m", commit_msg], check=True)
subprocess.run(["git", "push", "origin", branch_name], check=True)

# Escape for AzDO variable (newlines not allowed)
safe_root_cause = root_cause.replace("\n", " ").replace("\r", "")[:200]

print(f"##vso[task.setvariable variable=fixBranchName]{branch_name}")
print(f"##vso[task.setvariable variable=rootCause]{safe_root_cause}")
print(f"Fix branch pushed: {branch_name}")
