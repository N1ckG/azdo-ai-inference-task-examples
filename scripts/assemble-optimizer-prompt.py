"""
Reads prompts/workflow-optimizer-analyze.md, strips YAML frontmatter, substitutes {{variables}}.
Reads workflow context from /tmp/optimizer-context.json.
Writes assembled prompt to /tmp/optimizer-assembled.txt.
"""
import re
import os
import json

PROMPT_TEMPLATE = "prompts/workflow-optimizer-analyze.md"
CONTEXT_FILE = "/tmp/optimizer-context.json"
OUTPUT_FILE = "/tmp/optimizer-assembled.txt"

with open(PROMPT_TEMPLATE) as f:
    content = f.read()
content = re.sub(r"^---\n.*?\n---\n", "", content, flags=re.DOTALL)

with open(CONTEXT_FILE) as f:
    context = json.load(f)

lines = []
lines.append(f"Organization: {context.get('organization', '')}")
lines.append(f"Project: {context.get('project', '')}")
lines.append("")

for pipeline in context.get("agentic_pipelines", []):
    lines.append(f"### Pipeline: {pipeline['pipeline_name']} ({pipeline['yaml_file']})")
    lines.append("")
    lines.append("**Pipeline YAML:**")
    lines.append("```yaml")
    lines.append(pipeline["yaml_content"].strip())
    lines.append("```")
    for prompt in pipeline.get("prompt_files", []):
        lines.append("")
        lines.append(f"**Prompt file — {prompt['path']}:**")
        lines.append("```markdown")
        lines.append(prompt["content"].strip())
        lines.append("```")
    lines.append("")

if context.get("package_files"):
    lines.append("### Package and dependency files (for Renovate/Dependabot analysis)")
    lines.append("")
    for pkg in context["package_files"]:
        lines.append(f"**{pkg['path']}:**")
        lines.append("```")
        lines.append(pkg["content"].strip()[:3000])
        lines.append("```")
        lines.append("")

workflows_context = "\n".join(lines)

subs = {
    "workflowsContext": workflows_context,
    "repositoryName": os.environ.get("REPOSITORY_NAME", ""),
    "projectName": os.environ.get("PROJECT_NAME", ""),
    "buildId": os.environ.get("BUILD_ID", ""),
}

for k, v in subs.items():
    content = content.replace("{{" + k + "}}", v)

with open(OUTPUT_FILE, "w") as f:
    f.write(content)

print(f"Optimizer prompt assembled: {len(content)} chars")
