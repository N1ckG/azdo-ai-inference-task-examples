"""
Assembles the optimizer publish prompt after the proposal branch has been pushed.
Strips YAML frontmatter and substitutes {{variables}} in the template.
Writes to /tmp/optimizer-publish-assembled.txt.
"""
import re
import os

PROMPT_TEMPLATE = "prompts/workflow-optimizer-publish.md"
OUTPUT_FILE = "/tmp/optimizer-publish-assembled.txt"

with open(PROMPT_TEMPLATE) as f:
    content = f.read()
content = re.sub(r"^---\n.*?\n---\n", "", content, flags=re.DOTALL)

report_file = os.environ.get("REPORT_FILE", "/tmp/optimizer-report.md")
try:
    with open(report_file) as f:
        report_markdown = f.read()
except FileNotFoundError:
    report_markdown = "(report not available)"

subs = {
    "branchName": os.environ.get("BRANCH_NAME", ""),
    "repositoryName": os.environ.get("REPOSITORY_NAME", ""),
    "repositoryId": os.environ.get("REPOSITORY_ID", os.environ.get("REPOSITORY_NAME", "")),
    "buildId": os.environ.get("BUILD_ID", ""),
    "projectName": os.environ.get("PROJECT_NAME", ""),
    "branchSummary": os.environ.get("BRANCH_SUMMARY", ""),
    "reportMarkdown": report_markdown,
}

for k, v in subs.items():
    content = content.replace("{{" + k + "}}", v)

with open(OUTPUT_FILE, "w") as f:
    f.write(content)

print(f"Optimizer publish prompt assembled: {len(content)} chars")
print(f"  Branch: {subs['branchName']}")
print(f"  Repository: {subs['repositoryName']}")
