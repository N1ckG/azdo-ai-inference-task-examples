"""
Reads prompts/ai-fix-analysis.md, strips YAML frontmatter, substitutes {{variables}}.
Reads all .cs source files and error logs from App Insights query.
Writes assembled prompt to /tmp/ai-fix-assembled.txt.
"""
import re
import os
import glob
import json

PROMPT_TEMPLATE = "prompts/ai-fix-analysis.md"
ERROR_LOG_FILE = "/tmp/error-logs.json"
OUTPUT_FILE = "/tmp/ai-fix-assembled.txt"

# Read template and strip YAML frontmatter
with open(PROMPT_TEMPLATE) as f:
    content = f.read()
content = re.sub(r"^---\n.*?\n---\n", "", content, flags=re.DOTALL)

# Read error logs from App Insights query result
try:
    with open(ERROR_LOG_FILE) as f:
        error_data = json.load(f)
    rows = error_data.get("tables", [{}])[0].get("rows", [])
    columns = error_data.get("tables", [{}])[0].get("columns", [])
    col_names = [c.get("name", str(i)) for i, c in enumerate(columns)]
    # Format as list of dicts
    formatted = [dict(zip(col_names, row)) for row in rows]
    error_log = json.dumps(formatted, indent=2, default=str)[:5000]
except Exception as e:
    error_log = f"(could not read error logs: {e})"

# Read all .cs source files
source_files = {}
for cs_file in sorted(glob.glob("src/DotnetApp/**/*.cs", recursive=True)):
    with open(cs_file) as f:
        source_files[cs_file] = f.read()

source_code_block = ""
for path, code in source_files.items():
    source_code_block += f"\n### {path}\n```csharp\n{code}\n```\n"

subs = {
    "errorLog": error_log,
    "sourceCode": source_code_block,
    "repositoryName": os.environ.get("REPOSITORY_NAME", ""),
    "buildId": os.environ.get("BUILD_ID", ""),
    "projectName": os.environ.get("PROJECT_NAME", ""),
}

for k, v in subs.items():
    content = content.replace("{{" + k + "}}", v)

with open(OUTPUT_FILE, "w") as f:
    f.write(content)

print(f"Prompt assembled: {len(content)} chars, {len(source_files)} source file(s)")
