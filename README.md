# Azure DevOps AI Inference Task Examples

Example Azure DevOps pipelines and a small .NET application for demonstrating AI-assisted delivery workflows with the `AIInference@1` and `AIAgentInference@1` custom tasks.

## What is included

- `src/DotnetApp`: sample .NET API used by the CI/CD demo
- `pipelines`: Azure Pipelines YAML for CI, CD, infrastructure, AI fix, release notes, and workflow optimization
- `prompts`: prompt templates consumed by the pipelines
- `scripts`: helper scripts that assemble prompts, apply generated changes, and publish release metadata
- `terraform`: infrastructure for Azure Container Apps, monitoring, and the alert flow that triggers the AI fix pipeline
- `setup.sh`: bootstrap script that creates the Azure DevOps project, service connections, repos, pipeline definitions, and Terraform variables

## Prerequisites

- Azure CLI with an active login: `az login`
- Azure DevOps CLI extension: `az extension add --name azure-devops`
- `git`, `jq`, and `bash`
- An Azure subscription where you can create resource groups, managed identities, role assignments, Azure Container Registry, Container Apps, Logic Apps, and monitoring resources
- An Azure DevOps organization
- An Azure AI Services or Azure OpenAI resource with a deployed chat model, for example `gpt-4o`
- The custom Azure DevOps extension from `azdo-ai-inference-task` installed in your organization

## Shared setup

Create a local `.env` file with an Azure DevOps PAT that can push to repos and create pipeline definitions:

```bash
AZDO_PAT=your-azure-devops-pat
```

Run the setup script:

```bash
./setup.sh \
  --subscription-id <azure-subscription-id> \
  --azdo-org-url https://dev.azure.com/<your-organization> \
  --azdo-project dotnet-app \
  --ai-services-name <azure-ai-services-resource-name> \
  --ai-services-rg <azure-ai-services-resource-group>
```

The script creates two Azure DevOps repos, `dotnet-app-src` and `dotnet-app-infra`, and pushes this example content to both so the pipeline YAML paths resolve in each repo.

After setup, replace any remaining `your-organization` pipeline defaults with your Azure DevOps organization name when running pipelines manually.

## Flow 1: Release Notes

This flow turns commit history into structured release notes, creates a Git tag, and publishes the notes to the Azure DevOps project wiki.

Pipeline: `Release-Notes`

Uses:

- `prompts/release-notes-categorize.md`
- `prompts/release-notes-publish.md`
- `scripts/assemble-release-notes-prompt.py`
- `scripts/publish-release-tag.py`
- `scripts/assemble-wiki-publish-prompt.py`
- `AIAgentInference@1` with Azure DevOps wiki MCP tools

Before running:

1. Make sure the repo has at least one commit after the latest Git tag. If there is no tag yet, the pipeline compares from the first commit.
2. Make sure checkout has `persistCredentials: true`, which is already configured in `pipelines/release-notes.yml`, so the pipeline can push tags.
3. Confirm the `genericServiceConnection`, `modelDeploymentName`, and `azdoOrgName` parameters match your environment.

Run:

1. Queue `Release-Notes`.
2. Review the generated tag in the repo.
3. Review the generated wiki page under `Releases/<version>`.

## Flow 2: Self-Healing App

This flow deploys the sample .NET API, intentionally deploys a broken version, lets Azure Monitor detect the failure, and triggers an AI-assisted fix pipeline that creates a pull request and work item in Azure DevOps.

Pipelines: `Infra`, `CI`, `CD`, `CI-Broken`, `CD-Broken`, `AI-Fix`

Uses:

- `src/DotnetApp`
- `terraform`
- `prompts/ai-fix-analysis.md`
- `prompts/ai-fix-create-pr.md`
- `scripts/inject-bug.py`
- `scripts/assemble-ai-fix-prompt.py`
- `scripts/apply-ai-fix.py`
- `scripts/assemble-pr-creation-prompt.py`
- `AIAgentInference@1` with Azure DevOps repository and work item MCP tools

Before running:

1. In Azure DevOps, add `AZDO_PAT` as a secret variable on the `Infra` pipeline.
2. Make sure the `sc-dotnetapp-wif` ARM service connection and `sc-dotnetapp-openai` Generic service connection exist. The setup script creates both.
3. Note the `acrName` printed by `setup.sh`, or read it from `terraform/terraform.auto.tfvars`.

Run:

1. Queue `Infra` to deploy Azure resources and wire the monitor alert to `AI-Fix`.
2. Queue `CI` with `acrName=<generated-acr-name>`.
3. Queue `CD` with `acrName=<generated-acr-name>`.
4. Verify the healthy app with `curl https://<fqdn>/api/data`.
5. Queue `CI-Broken` with `acrName=<generated-acr-name>`.
6. Queue `CD-Broken` with `acrName=<generated-acr-name>` and `appFqdn=<fqdn>`.
7. Wait 5-10 minutes for Azure Monitor to trigger `AI-Fix`.
8. Review the generated pull request and work item.

## Flow 3: Workflow Optimizer

This flow inspects pipeline YAML, prompt files, package metadata, and recent Azure DevOps pipeline logs, then proposes simplifications as a branch, pull request, and wiki report.

Pipeline: `Workflow-Optimizer`

Uses:

- `prompts/workflow-optimizer-analyze.md`
- `prompts/workflow-optimizer-publish.md`
- `scripts/fetch-workflow-context.py`
- `scripts/assemble-optimizer-prompt.py`
- `scripts/apply-optimizer-output.py`
- `scripts/assemble-optimizer-publish-prompt.py`
- `AIAgentInference@1` with Azure DevOps pipeline, repository, and wiki MCP tools

Before running:

1. Run a few demo pipelines first so the optimizer has pipeline history and logs to inspect.
2. Confirm `genericServiceConnection`, `modelDeploymentName`, and `azdoOrgName` match your environment.
3. Make sure the build service can create branches and pull requests in the repo. `setup.sh` attempts to grant these permissions.

Run:

1. Queue `Workflow-Optimizer`.
2. Review the generated optimizer branch.
3. Review the generated pull request.
4. Review the wiki report under `Workflow Optimizer/<buildId>`.

## Security notes

- Do not commit `.env`, `terraform/terraform.auto.tfvars`, Terraform state, PATs, service connection secrets, or Azure OpenAI keys.
- Prefer the Generic service connection created by `setup.sh` for Azure OpenAI credentials instead of putting keys directly in pipeline YAML.
