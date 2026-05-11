"""
Gathers static context about agentic workflows in this repository.
Walks pipelines/*.yml and prompts/*.md, pairing them up.
Also collects package/dependency files for Renovate/Dependabot analysis.
Writes /tmp/optimizer-context.json.
"""
import json
import glob
import os
import re

org = os.environ.get("AZDO_ORG_NAME", "")
project = os.environ.get("PROJECT_NAME", "")

agentic_pipelines = []

for yml_path in sorted(glob.glob("pipelines/*.yml")):
    with open(yml_path) as f:
        yml_content = f.read()
    if "AIAgentInference@1" not in yml_content:
        continue

    # Find prompt file references in the YAML
    prompt_refs = re.findall(r"prompts/[\w\-]+\.md", yml_content)
    prompt_files = []
    for ref in sorted(set(prompt_refs)):
        if os.path.exists(ref):
            with open(ref) as f:
                prompt_files.append({"path": ref, "content": f.read()})

    pipeline_name = os.path.splitext(os.path.basename(yml_path))[0]
    agentic_pipelines.append({
        "pipeline_name": pipeline_name,
        "yaml_file": yml_path,
        "yaml_content": yml_content,
        "prompt_files": prompt_files,
    })

# Collect package/dependency files so the optimizer can propose Renovate/Dependabot configs
package_files = []
for pattern in ["src/**/*.csproj", "src/**/packages.config", "tools/*/package.json", "package.json"]:
    for path in glob.glob(pattern, recursive=True):
        try:
            with open(path) as f:
                package_files.append({"path": path, "content": f.read()})
        except Exception:
            pass

context = {
    "organization": org,
    "project": project,
    "agentic_pipelines": agentic_pipelines,
    "package_files": package_files,
}

output_path = "/tmp/optimizer-context.json"
with open(output_path, "w") as f:
    json.dump(context, f, indent=2)

print(f"Workflow context gathered: {len(agentic_pipelines)} agentic pipeline(s), {len(package_files)} package file(s)")
for p in agentic_pipelines:
    print(f"  - {p['pipeline_name']} ({p['yaml_file']}, {len(p['prompt_files'])} prompt(s))")
