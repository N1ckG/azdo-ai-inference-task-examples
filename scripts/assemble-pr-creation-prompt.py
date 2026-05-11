"""
Assembles the PR creation prompt after the fix branch has been pushed.
Strips YAML frontmatter and substitutes {{variables}} in the template.
Writes to /tmp/ai-fix-pr-assembled.txt.
"""
import re
import os

PROMPT_TEMPLATE = "prompts/ai-fix-create-pr.md"
OUTPUT_FILE = "/tmp/ai-fix-pr-assembled.txt"

with open(PROMPT_TEMPLATE) as f:
    content = f.read()

content = re.sub(r"^---\n.*?\n---\n", "", content, flags=re.DOTALL)

subs = {
    "branchName": os.environ.get("BRANCH_NAME", ""),
    "repositoryName": os.environ.get("REPOSITORY_NAME", ""),
    "repositoryId": os.environ.get("REPOSITORY_ID", os.environ.get("REPOSITORY_NAME", "")),
    "buildId": os.environ.get("BUILD_ID", ""),
    "projectName": os.environ.get("PROJECT_NAME", ""),
    "rootCause": os.environ.get("ROOT_CAUSE", "unknown"),
}

for k, v in subs.items():
    content = content.replace("{{" + k + "}}", v)

with open(OUTPUT_FILE, "w") as f:
    f.write(content)

print(f"PR creation prompt assembled: {len(content)} chars")
print(f"  Branch: {subs['branchName']}")
print(f"  Repository: {subs['repositoryName']}")
