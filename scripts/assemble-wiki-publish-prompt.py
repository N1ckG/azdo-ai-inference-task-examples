"""
Assembles a wiki publishing prompt by stripping frontmatter and substituting variables.
Shared by the release-notes and workflow-optimizer flows.

Required env vars:
  PROMPT_TEMPLATE  — path to the prompt template file
  OUTPUT_FILE      — path to write the assembled prompt
  PAGE_TITLE       — wiki page path (e.g. Releases/v1.2.3)
  MARKDOWN_FILE    — path to file containing the markdown body to inject
  PROJECT_NAME     — AzDO project name
  VERSION          — release version string (for {{version}} substitution; defaults to PAGE_TITLE)
"""
import re
import os
import sys

template_path = os.environ.get("PROMPT_TEMPLATE", "")
output_path = os.environ.get("OUTPUT_FILE", "")
page_title = os.environ.get("PAGE_TITLE", "")
markdown_file = os.environ.get("MARKDOWN_FILE", "")
project_name = os.environ.get("PROJECT_NAME", "")
version = os.environ.get("VERSION", page_title)

if not all([template_path, output_path, page_title, markdown_file]):
    print("ERROR: PROMPT_TEMPLATE, OUTPUT_FILE, PAGE_TITLE, MARKDOWN_FILE are all required", file=sys.stderr)
    sys.exit(1)

with open(template_path) as f:
    content = f.read()
content = re.sub(r"^---\n.*?\n---\n", "", content, flags=re.DOTALL)

with open(markdown_file) as f:
    markdown_body = f.read()

subs = {
    "pageTitle": page_title,
    "markdownBody": markdown_body,
    "projectName": project_name,
    "version": version,
}

for k, v in subs.items():
    content = content.replace("{{" + k + "}}", v)

with open(output_path, "w") as f:
    f.write(content)

print(f"Wiki publish prompt assembled: {len(content)} chars → {output_path}")
