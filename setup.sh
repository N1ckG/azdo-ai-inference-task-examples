#!/usr/bin/env bash
set -euo pipefail

###############################################################################
# Bootstrap script for the dotnet-app self-healing demo
#
# Creates all prerequisites so the pipelines can run immediately:
#   1. Resource groups (infra + tfstate)
#   2. Terraform state storage
#   3. AzDO project + repositories
#   4. User-Assigned Managed Identity + role assignments
#   5. WIF service connection (via REST API)
#   6. Federated identity credential
#   7. Generic service connection for AI Services (reuses existing endpoint)
#   8. Authorize service connections for all pipelines
#   9. Grant build service repo write + work item permissions
#  10. Push code to both AzDO repos
#  11. Create 6 pipeline definitions
#  12. Write terraform.auto.tfvars
#  13. Summary
###############################################################################

RED='\033[0;31m'
GREEN='\033[0;32m'
YELLOW='\033[1;33m'
NC='\033[0m'

log()   { echo -e "${GREEN}[INFO]${NC}  $*" >&2; }
warn()  { echo -e "${YELLOW}[WARN]${NC}  $*" >&2; }
error() { echo -e "${RED}[ERROR]${NC} $*" >&2; }

trap_handler() {
  local exit_code=$?
  if [[ $exit_code -ne 0 ]]; then
    error "Script failed at line $1 with exit code $exit_code"
    error "Re-run with 'bash -x setup.sh ...' for detailed output."
  fi
}
trap 'trap_handler $LINENO' EXIT

# --- Argument parsing -------------------------------------------------------

SUBSCRIPTION_ID=""
AZDO_ORG_URL="https://dev.azure.com/your-organization"
AZDO_PROJECT="dotnet-app"
LOCATION="eastus2"
AI_SERVICES_NAME=""
AI_SERVICES_RG=""

usage() {
  cat <<EOF
Usage: $0 --subscription-id <sub> [options]

Required:
  --subscription-id         Azure subscription ID

Optional:
  --azdo-org-url            Azure DevOps org URL (default: https://dev.azure.com/your-organization)
  --azdo-project            Azure DevOps project name (default: dotnet-app)
  --location                Azure region (default: eastus2)
  --ai-services-name        Existing AI Services resource name (auto-detected if omitted)
  --ai-services-rg          Resource group of AI Services (auto-detected if omitted)
  -h, --help                Show this help
EOF
  exit 1
}

while [[ $# -gt 0 ]]; do
  case $1 in
    --subscription-id)   SUBSCRIPTION_ID="$2"; shift 2 ;;
    --azdo-org-url)      AZDO_ORG_URL="$2"; shift 2 ;;
    --azdo-project)      AZDO_PROJECT="$2"; shift 2 ;;
    --location)          LOCATION="$2"; shift 2 ;;
    --ai-services-name)  AI_SERVICES_NAME="$2"; shift 2 ;;
    --ai-services-rg)    AI_SERVICES_RG="$2"; shift 2 ;;
    -h|--help)           usage ;;
    *) error "Unknown argument: $1"; usage ;;
  esac
done

[[ -z "$SUBSCRIPTION_ID" ]] && { error "--subscription-id is required"; usage; }

# Derived values
AZDO_ORG_NAME="${AZDO_ORG_URL%/}"
AZDO_ORG_NAME="${AZDO_ORG_NAME##*/}"
RG_NAME="rg-dotnetapp"
RG_TFSTATE="rg-dotnetapp-tfstate"
STORAGE_TFSTATE="stdotnetapptfstate"
UAMI_NAME="id-dotnetapp-pipeline"
SC_WIF="sc-dotnetapp-wif"
SC_OPENAI="sc-dotnetapp-openai"
SRC_REPO="dotnet-app-src"
INFRA_REPO="dotnet-app-infra"
# ACR names must be 5-50 alphanumeric chars, globally unique
ACR_NAME="acrdotnetapp$(echo "$SUBSCRIPTION_ID" | tr -d '-' | cut -c1-8)"

SCRIPT_DIR="$(cd "$(dirname "$0")" && pwd)"
SRC_DIR="$SCRIPT_DIR"

# --- Phase 0: Prerequisites -------------------------------------------------

check_prerequisites() {
  log "Phase 0: Checking prerequisites..."

  for cmd in az jq git; do
    if ! command -v "$cmd" &>/dev/null; then
      error "'$cmd' is not installed"
      exit 1
    fi
  done

  if ! az account show &>/dev/null; then
    error "Not logged in to Azure. Run 'az login' first."
    exit 1
  fi

  az account set --subscription "$SUBSCRIPTION_ID"
  log "  Using subscription: $SUBSCRIPTION_ID"

  if ! az extension show --name azure-devops &>/dev/null; then
    log "  Installing azure-devops CLI extension..."
    az extension add --name azure-devops --yes
  fi

  az devops configure --defaults "organization=$AZDO_ORG_URL" "project=$AZDO_PROJECT"
  log "  Prerequisites OK"
}

# --- Phase 1: Resource groups -----------------------------------------------

create_resource_groups() {
  log "Phase 1: Creating resource groups..."

  az group create --name "$RG_NAME" --location "$LOCATION" --output none
  log "  Infra RG: $RG_NAME"

  az group create --name "$RG_TFSTATE" --location "$LOCATION" --output none
  log "  State RG: $RG_TFSTATE"
}

# --- Phase 2: Terraform state storage ---------------------------------------

create_state_storage() {
  log "Phase 2: Creating Terraform state storage..."

  if az storage account show --name "$STORAGE_TFSTATE" --resource-group "$RG_TFSTATE" &>/dev/null; then
    log "  Storage account '$STORAGE_TFSTATE' already exists"
  else
    az storage account create \
      --name "$STORAGE_TFSTATE" \
      --resource-group "$RG_TFSTATE" \
      --location "$LOCATION" \
      --sku Standard_LRS \
      --min-tls-version TLS1_2 \
      --output none
    log "  Created storage account: $STORAGE_TFSTATE"
  fi

  az storage container create \
    --name tfstate \
    --account-name "$STORAGE_TFSTATE" \
    --auth-mode login \
    --output none 2>/dev/null || true

  STORAGE_ACCOUNT_ID=$(az storage account show \
    --name "$STORAGE_TFSTATE" \
    --resource-group "$RG_TFSTATE" \
    --query id -o tsv)

  log "  Blob container: tfstate"
}

# --- Phase 3: AzDO project and repos ----------------------------------------

create_azdo_project_and_repos() {
  log "Phase 3: Creating AzDO project and repositories..."

  AZDO_TOKEN=$(az account get-access-token \
    --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken -o tsv)

  # Create project (idempotent)
  az devops project create \
    --name "$AZDO_PROJECT" \
    --visibility private \
    --output none 2>/dev/null || true

  AZDO_PROJECT_ID=$(az devops project show --project "$AZDO_PROJECT" --query id -o tsv)
  log "  Project: $AZDO_PROJECT (ID: $AZDO_PROJECT_ID)"

  # Create repos
  for REPO in "$SRC_REPO" "$INFRA_REPO"; do
    az repos create --name "$REPO" --project "$AZDO_PROJECT" --output none 2>/dev/null || true
    log "  Repo: $REPO"
  done
}

# --- Phase 4: User Assigned Managed Identity --------------------------------

create_uami() {
  log "Phase 4: Creating User Assigned Managed Identity..."

  if az identity show --name "$UAMI_NAME" --resource-group "$RG_TFSTATE" &>/dev/null; then
    log "  UAMI '$UAMI_NAME' already exists"
  else
    az identity create \
      --name "$UAMI_NAME" \
      --resource-group "$RG_TFSTATE" \
      --location "$LOCATION" \
      --output none
    log "  Created UAMI: $UAMI_NAME"
  fi

  UAMI_CLIENT_ID=$(az identity show \
    --name "$UAMI_NAME" --resource-group "$RG_TFSTATE" --query clientId -o tsv)
  UAMI_PRINCIPAL_ID=$(az identity show \
    --name "$UAMI_NAME" --resource-group "$RG_TFSTATE" --query principalId -o tsv)
  TENANT_ID=$(az identity show \
    --name "$UAMI_NAME" --resource-group "$RG_TFSTATE" --query tenantId -o tsv)

  log "  Client ID:    $UAMI_CLIENT_ID"
  log "  Principal ID: $UAMI_PRINCIPAL_ID"
}

# --- Phase 5: Role assignments ----------------------------------------------

create_role_assignments() {
  log "Phase 5: Creating role assignments..."

  az role assignment create \
    --assignee-object-id "$UAMI_PRINCIPAL_ID" \
    --assignee-principal-type ServicePrincipal \
    --role Contributor \
    --scope "/subscriptions/$SUBSCRIPTION_ID" \
    --output none 2>/dev/null || true
  log "  Contributor on subscription"

  az role assignment create \
    --assignee-object-id "$UAMI_PRINCIPAL_ID" \
    --assignee-principal-type ServicePrincipal \
    --role "User Access Administrator" \
    --scope "/subscriptions/$SUBSCRIPTION_ID/resourceGroups/$RG_NAME" \
    --output none 2>/dev/null || true
  log "  User Access Administrator on $RG_NAME"

  az role assignment create \
    --assignee-object-id "$UAMI_PRINCIPAL_ID" \
    --assignee-principal-type ServicePrincipal \
    --role "Storage Blob Data Contributor" \
    --scope "$STORAGE_ACCOUNT_ID" \
    --output none 2>/dev/null || true
  log "  Storage Blob Data Contributor on $STORAGE_TFSTATE"
}

# --- Phase 6: WIF service connection (REST API) -----------------------------

create_wif_service_connection() {
  log "Phase 6: Creating WIF service connection..."

  local AZDO_TOKEN
  AZDO_TOKEN=$(az account get-access-token \
    --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken -o tsv)

  local EXISTING_COUNT
  EXISTING_COUNT=$(curl -s -u ":${AZDO_TOKEN}" \
    "${AZDO_ORG_URL}/${AZDO_PROJECT}/_apis/serviceendpoint/endpoints?endpointNames=${SC_WIF}&api-version=7.1" \
    | jq -r '.count')

  if [[ "$EXISTING_COUNT" -gt 0 ]]; then
    log "  Service connection '$SC_WIF' already exists"
    local SC_RESPONSE
    SC_RESPONSE=$(curl -s -u ":${AZDO_TOKEN}" \
      "${AZDO_ORG_URL}/${AZDO_PROJECT}/_apis/serviceendpoint/endpoints?endpointNames=${SC_WIF}&api-version=7.1" \
      | jq '.value[0]')
    SC_ID=$(echo "$SC_RESPONSE" | jq -r '.id')
    WIF_ISSUER=$(echo "$SC_RESPONSE" | jq -r '.authorization.parameters.workloadIdentityFederationIssuer')
    WIF_SUBJECT=$(echo "$SC_RESPONSE" | jq -r '.authorization.parameters.workloadIdentityFederationSubject')
  else
    local SUB_NAME
    SUB_NAME=$(az account show --query name -o tsv)

    local SC_BODY
    SC_BODY=$(jq -n \
      --arg name "$SC_WIF" \
      --arg subId "$SUBSCRIPTION_ID" \
      --arg subName "$SUB_NAME" \
      --arg tenantId "$TENANT_ID" \
      --arg clientId "$UAMI_CLIENT_ID" \
      --arg projectId "$AZDO_PROJECT_ID" \
      --arg projectName "$AZDO_PROJECT" \
      '{
        name: $name,
        type: "AzureRM",
        url: "https://management.azure.com/",
        data: {
          subscriptionId: $subId,
          subscriptionName: $subName,
          environment: "AzureCloud",
          scopeLevel: "Subscription",
          creationMode: "Manual"
        },
        authorization: {
          scheme: "WorkloadIdentityFederation",
          parameters: {
            tenantid: $tenantId,
            serviceprincipalid: $clientId
          }
        },
        serviceEndpointProjectReferences: [{
          projectReference: { id: $projectId, name: $projectName },
          name: $name
        }]
      }')

    local SC_RESPONSE
    SC_RESPONSE=$(curl -s -X POST -u ":${AZDO_TOKEN}" \
      -H "Content-Type: application/json" \
      -d "$SC_BODY" \
      "${AZDO_ORG_URL}/_apis/serviceendpoint/endpoints?api-version=7.1")

    SC_ID=$(echo "$SC_RESPONSE" | jq -r '.id')

    if [[ -z "$SC_ID" || "$SC_ID" == "null" ]]; then
      error "Failed to create service connection:"
      echo "$SC_RESPONSE" | jq . >&2
      exit 1
    fi

    WIF_ISSUER=$(echo "$SC_RESPONSE" | jq -r '.authorization.parameters.workloadIdentityFederationIssuer')
    WIF_SUBJECT=$(echo "$SC_RESPONSE" | jq -r '.authorization.parameters.workloadIdentityFederationSubject')
    log "  Created service connection: $SC_WIF (ID: $SC_ID)"
  fi

  log "  Issuer:  $WIF_ISSUER"
  log "  Subject: $WIF_SUBJECT"
}

# --- Phase 7: Federated identity credential ---------------------------------

create_federated_credential() {
  log "Phase 7: Creating federated identity credential..."

  local FIC_NAME="fic-${SC_WIF}"

  if az identity federated-credential show \
    --name "$FIC_NAME" \
    --identity-name "$UAMI_NAME" \
    --resource-group "$RG_TFSTATE" &>/dev/null; then
    log "  Federated credential '$FIC_NAME' already exists"
  else
    az identity federated-credential create \
      --name "$FIC_NAME" \
      --identity-name "$UAMI_NAME" \
      --resource-group "$RG_TFSTATE" \
      --issuer "$WIF_ISSUER" \
      --subject "$WIF_SUBJECT" \
      --audiences "api://AzureADTokenExchange" \
      --output none
    log "  Created federated credential: $FIC_NAME"
  fi
}

# --- Phase 8: Generic service connection for AI Services --------------------

create_generic_service_connection() {
  log "Phase 8: Creating generic service connection for AI Services..."

  local AZDO_TOKEN
  AZDO_TOKEN=$(az account get-access-token \
    --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken -o tsv)

  # Auto-detect existing AI Services if not specified
  if [[ -z "$AI_SERVICES_NAME" ]]; then
    AI_SERVICES_NAME=$(az cognitiveservices account list \
      --subscription "$SUBSCRIPTION_ID" \
      --query "[?kind=='AIServices' || kind=='OpenAI'][0].name" -o tsv 2>/dev/null || true)
    AI_SERVICES_RG=$(az cognitiveservices account list \
      --subscription "$SUBSCRIPTION_ID" \
      --query "[?kind=='AIServices' || kind=='OpenAI'][0].resourceGroup" -o tsv 2>/dev/null || true)
  fi

  local AI_ENDPOINT=""
  local API_KEY=""

  if [[ -n "$AI_SERVICES_NAME" && -n "$AI_SERVICES_RG" ]]; then
    AI_ENDPOINT=$(az cognitiveservices account show \
      --name "$AI_SERVICES_NAME" \
      --resource-group "$AI_SERVICES_RG" \
      --query properties.endpoint -o tsv 2>/dev/null || true)
    API_KEY=$(az cognitiveservices account keys list \
      --name "$AI_SERVICES_NAME" \
      --resource-group "$AI_SERVICES_RG" \
      --query key1 -o tsv 2>/dev/null || true)
    log "  Using AI Services: $AI_SERVICES_NAME ($AI_SERVICES_RG)"
  fi

  if [[ -z "$AI_ENDPOINT" ]]; then
    AI_ENDPOINT="https://placeholder.openai.azure.com/"
    API_KEY="placeholder-update-after-infra-deploy"
    warn "  Could not find AI Services — using placeholder. Update '$SC_OPENAI' manually."
  fi

  local EXISTING_COUNT
  EXISTING_COUNT=$(curl -s -u ":${AZDO_TOKEN}" \
    "${AZDO_ORG_URL}/${AZDO_PROJECT}/_apis/serviceendpoint/endpoints?endpointNames=${SC_OPENAI}&api-version=7.1" \
    | jq -r '.count')

  if [[ "$EXISTING_COUNT" -gt 0 ]]; then
    log "  Generic service connection '$SC_OPENAI' already exists"
    GENERIC_SC_ID=$(curl -s -u ":${AZDO_TOKEN}" \
      "${AZDO_ORG_URL}/${AZDO_PROJECT}/_apis/serviceendpoint/endpoints?endpointNames=${SC_OPENAI}&api-version=7.1" \
      | jq -r '.value[0].id')
  else
    local GENERIC_SC_BODY
    GENERIC_SC_BODY=$(jq -n \
      --arg name "$SC_OPENAI" \
      --arg url "$AI_ENDPOINT" \
      --arg key "$API_KEY" \
      --arg projectId "$AZDO_PROJECT_ID" \
      --arg projectName "$AZDO_PROJECT" \
      '{
        name: $name,
        type: "generic",
        url: $url,
        authorization: {
          scheme: "Token",
          parameters: { apitoken: $key }
        },
        serviceEndpointProjectReferences: [{
          projectReference: { id: $projectId, name: $projectName },
          name: $name
        }]
      }')

    local GENERIC_SC_RESPONSE
    GENERIC_SC_RESPONSE=$(curl -s -X POST -u ":${AZDO_TOKEN}" \
      -H "Content-Type: application/json" \
      -d "$GENERIC_SC_BODY" \
      "${AZDO_ORG_URL}/_apis/serviceendpoint/endpoints?api-version=7.1")

    GENERIC_SC_ID=$(echo "$GENERIC_SC_RESPONSE" | jq -r '.id')

    if [[ -z "$GENERIC_SC_ID" || "$GENERIC_SC_ID" == "null" ]]; then
      error "Failed to create generic service connection:"
      echo "$GENERIC_SC_RESPONSE" | jq . >&2
      exit 1
    fi

    log "  Created generic service connection: $SC_OPENAI (ID: $GENERIC_SC_ID)"
  fi
}

# --- Phase 9: Authorize service connections ---------------------------------

authorize_service_connections() {
  log "Phase 9: Authorizing service connections for all pipelines..."

  local AZDO_TOKEN
  AZDO_TOKEN=$(az account get-access-token \
    --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken -o tsv)

  for SC_PAIR in "${SC_WIF}:${SC_ID}" "${SC_OPENAI}:${GENERIC_SC_ID}"; do
    local NAME="${SC_PAIR%%:*}"
    local ID="${SC_PAIR##*:}"

    curl -s -X PATCH -u ":${AZDO_TOKEN}" \
      -H "Content-Type: application/json" \
      -d "[{\"resource\":{\"id\":\"${ID}\",\"type\":\"endpoint\"},\"allPipelines\":{\"authorized\":true}}]" \
      "${AZDO_ORG_URL}/${AZDO_PROJECT}/_apis/pipelines/pipelinepermissions?api-version=7.1-preview.1" \
      > /dev/null

    log "  Authorized '$NAME' for all pipelines"
  done
}

# --- Phase 10: Add UAMI to AzDO org (for MCP to create work items) ----------

add_uami_to_azdo_org() {
  log "Phase 10: Adding managed identity to Azure DevOps organization..."

  local AZDO_TOKEN
  AZDO_TOKEN=$(az account get-access-token \
    --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken -o tsv)

  local VSAEX_URL="${AZDO_ORG_URL/dev.azure.com/vsaex.dev.azure.com}"

  local ENTITLEMENT_BODY
  ENTITLEMENT_BODY=$(jq -n \
    --arg principalId "$UAMI_PRINCIPAL_ID" \
    '{
      accessLevel: { accountLicenseType: "stakeholder" },
      servicePrincipal: {
        originId: $principalId,
        origin: "aad",
        subjectKind: "servicePrincipal"
      }
    }')

  local ENTITLEMENT_RESPONSE
  ENTITLEMENT_RESPONSE=$(curl -s -X POST -u ":${AZDO_TOKEN}" \
    -H "Content-Type: application/json" \
    -d "$ENTITLEMENT_BODY" \
    "${VSAEX_URL}/_apis/serviceprincipalentitlements?api-version=7.1-preview.1")

  local IS_SUCCESS
  IS_SUCCESS=$(echo "$ENTITLEMENT_RESPONSE" | jq -r '.isSuccess')

  if [[ "$IS_SUCCESS" == "true" ]]; then
    log "  Added UAMI to AzDO org with Stakeholder access"
  else
    local ERROR_MSG
    ERROR_MSG=$(echo "$ENTITLEMENT_RESPONSE" | jq -r '.operationResult.errors[0].value // ""')
    if [[ "$ERROR_MSG" == *"already"* ]]; then
      log "  UAMI already has AzDO org access"
    else
      warn "  Could not add UAMI to AzDO org — work item creation via MCP may fail"
    fi
  fi

  # Make UAMI a project Contributor
  local SP_AZDO_ID
  SP_AZDO_ID=$(echo "$ENTITLEMENT_RESPONSE" | jq -r \
    '.servicePrincipalEntitlement.id // .operationResult.servicePrincipalId // empty')

  if [[ -n "$SP_AZDO_ID" ]]; then
    curl -s -X PATCH -u ":${AZDO_TOKEN}" \
      -H "Content-Type: application/json-patch+json" \
      -d "[{\"from\":\"\",\"op\":\"add\",\"path\":\"/projectEntitlements\",\"value\":{\"projectRef\":{\"id\":\"${AZDO_PROJECT_ID}\"},\"group\":{\"groupType\":\"projectContributor\"}}}]" \
      "${VSAEX_URL}/_apis/serviceprincipalentitlements/${SP_AZDO_ID}?api-version=7.1-preview.1" \
      > /dev/null
    log "  Made UAMI a project Contributor in '$AZDO_PROJECT'"
  fi
}

# --- Phase 11: Grant build service repo write permission --------------------

grant_build_service_permissions() {
  log "Phase 11: Granting build service write permissions..."

  local AZDO_TOKEN
  AZDO_TOKEN=$(az account get-access-token \
    --resource 499b84ac-1321-427f-aa17-267ca6975798 --query accessToken -o tsv)

  # Git Repositories security namespace
  local GIT_NS_ID="2e9eb7ed-3c0a-47d4-87c1-0ffdd275fd87"

  # Get build service descriptor
  local VSSPS_URL="${AZDO_ORG_URL/dev.azure.com/vssps.dev.azure.com}"
  local BUILD_SERVICE_NAME="${AZDO_PROJECT} Build Service (${AZDO_ORG_NAME})"

  local BUILD_SERVICE_DESCRIPTOR
  BUILD_SERVICE_DESCRIPTOR=$(curl -s -G -u ":${AZDO_TOKEN}" \
    --data-urlencode "searchFilter=General" \
    --data-urlencode "filterValue=${BUILD_SERVICE_NAME}" \
    --data-urlencode "api-version=7.1" \
    "${VSSPS_URL}/_apis/identities" \
    | jq -r '.value[0].subjectDescriptor // empty')

  if [[ -z "$BUILD_SERVICE_DESCRIPTOR" ]]; then
    warn "  Could not find Build Service identity — repo write permission not granted"
    warn "  MANUAL STEP: Grant 'Contribute' and 'Create branch' to '$BUILD_SERVICE_NAME'"
    warn "  in Project Settings → Repos → dotnet-app-src → Security"
    return
  fi

  # Grant Contribute (4) + CreateBranch (16) + PullRequestContribute (16384) on the repo
  local SRC_REPO_ID
  SRC_REPO_ID=$(az repos show \
    --repository "$SRC_REPO" \
    --project "$AZDO_PROJECT" \
    --query id -o tsv 2>/dev/null || true)

  if [[ -n "$SRC_REPO_ID" ]]; then
    local TOKEN="repoV2/${AZDO_PROJECT_ID}/${SRC_REPO_ID}"

    curl -s -X POST -u ":${AZDO_TOKEN}" \
      -H "Content-Type: application/json" \
      -d "{\"token\":\"${TOKEN}\",\"merge\":true,\"accessControlEntries\":[{\"descriptor\":\"${BUILD_SERVICE_DESCRIPTOR}\",\"allow\":16436,\"deny\":0}]}" \
      "${AZDO_ORG_URL}/_apis/accesscontrolentries/${GIT_NS_ID}?api-version=7.1" \
      > /dev/null

    log "  Granted Contribute+CreateBranch+CreateTag+PullRequestContribute to Build Service on $SRC_REPO"
  fi

  # Grant work item edit permission
  # Namespace: 83e28ad4-2d72-4ceb-97b0-c7726d5502c3 (Work Item Tracking)
  warn "  MANUAL STEP (if work item linking fails): In Project Settings → Boards → Area Paths"
  warn "  → Security → '$BUILD_SERVICE_NAME' → set 'Edit work items in this node' to Allow"
}

# --- Phase 12: Push code to AzDO repos -------------------------------------

push_code_to_azdo() {
  log "Phase 12: Pushing code to Azure DevOps repositories..."

  # Read PAT from .env
  local ENV_FILE
  ENV_FILE="$SCRIPT_DIR/.env"
  if [[ ! -f "$ENV_FILE" ]]; then
    ENV_FILE="$(find "$SCRIPT_DIR/.." -name ".env" -maxdepth 3 2>/dev/null | head -1)"
  fi

  if [[ -z "$ENV_FILE" || ! -f "$ENV_FILE" ]]; then
    warn "  Could not find .env file with AZDO_PAT"
    warn "  MANUAL STEP: Push code to AzDO repos manually"
    return
  fi

  local PAT
  PAT=$(grep "^AZDO_PAT=" "$ENV_FILE" | cut -d= -f2- | tr -d '"' | tr -d "'")

  if [[ -z "$PAT" ]]; then
    warn "  AZDO_PAT not found in .env — skipping push"
    return
  fi

  local ENCODED_PAT
  ENCODED_PAT=$(printf ":%s" "$PAT" | base64)

  # Push dotnet-app-src
  local SRC_URL="https://dev.azure.com/${AZDO_ORG_NAME}/${AZDO_PROJECT}/_git/${SRC_REPO}"
  log "  Pushing $SRC_REPO..."

  (
    cd "$SRC_DIR"
    if ! git rev-parse --is-inside-work-tree &>/dev/null; then
      git init
      git add .
      git commit -m "Initial commit: dotnet-app self-healing demo"
    fi
    GIT_TERMINAL_PROMPT=0 git \
      -c "http.extraHeader=Authorization: Basic ${ENCODED_PAT}" \
      push "$SRC_URL" HEAD:refs/heads/main --force 2>&1 | \
      sed "s/${PAT}/***PAT***/g"
  )
  log "  Pushed: $SRC_REPO"

  # Push dotnet-app-infra
  local INFRA_URL="https://dev.azure.com/${AZDO_ORG_NAME}/${AZDO_PROJECT}/_git/${INFRA_REPO}"
  log "  Pushing $INFRA_REPO..."

  (
    cd "$SCRIPT_DIR"
    if ! git rev-parse --is-inside-work-tree &>/dev/null; then
      git init
      git add .
      git commit -m "Initial commit: dotnet-app infra (Terraform + setup)"
    fi
    GIT_TERMINAL_PROMPT=0 git \
      -c "http.extraHeader=Authorization: Basic ${ENCODED_PAT}" \
      push "$INFRA_URL" HEAD:refs/heads/main --force 2>&1 | \
      sed "s/${PAT}/***PAT***/g"
  )
  log "  Pushed: $INFRA_REPO"
}

# --- Helper: create or return existing pipeline ID -------------------------

create_or_get_pipeline() {
  local NAME="$1"
  local REPO="$2"
  local YML="$3"

  local EXISTING_ID
  EXISTING_ID=$(az pipelines list \
    --name "$NAME" \
    --project "$AZDO_PROJECT" \
    --query '[0].id' -o tsv 2>/dev/null || true)

  if [[ -n "$EXISTING_ID" ]]; then
    log "  Pipeline '$NAME' already exists (ID: $EXISTING_ID)"
    echo "$EXISTING_ID"
  else
    local NEW_ID
    NEW_ID=$(az pipelines create \
      --name "$NAME" \
      --repository "$REPO" \
      --repository-type tfsgit \
      --branch main \
      --yml-path "$YML" \
      --project "$AZDO_PROJECT" \
      --skip-first-run true \
      --query id -o tsv)
    log "  Created pipeline: $NAME (ID: $NEW_ID)"
    echo "$NEW_ID"
  fi
}

# --- Phase 13: Create pipelines ---------------------------------------------

create_pipelines() {
  log "Phase 13: Creating pipeline definitions..."

  INFRA_PIPELINE_ID=$(create_or_get_pipeline   "Infra"      "$INFRA_REPO" "pipelines/infra.yml")
  CI_PIPELINE_ID=$(create_or_get_pipeline       "CI"         "$SRC_REPO"  "pipelines/ci.yml")
  CD_PIPELINE_ID=$(create_or_get_pipeline       "CD"         "$SRC_REPO"  "pipelines/cd.yml")
  CI_BROKEN_ID=$(create_or_get_pipeline         "CI-Broken"  "$SRC_REPO"  "pipelines/ci-broken.yml")
  CD_BROKEN_ID=$(create_or_get_pipeline         "CD-Broken"  "$SRC_REPO"  "pipelines/cd-broken.yml")
  AI_FIX_PIPELINE_ID=$(create_or_get_pipeline   "AI-Fix"     "$SRC_REPO"  "pipelines/ai-fix.yml")

  RELEASE_NOTES_PIPELINE_ID=$(create_or_get_pipeline  "Release-Notes"      "$SRC_REPO" "pipelines/release-notes.yml")
  OPTIMIZER_PIPELINE_ID=$(create_or_get_pipeline       "Workflow-Optimizer" "$SRC_REPO" "pipelines/workflow-optimizer.yml")

  # Ensure a project wiki exists for the release-notes and optimizer flows to publish to
  local WIKI_ID
  WIKI_ID=$(az devops wiki list \
    --project "$AZDO_PROJECT" \
    --org "$AZDO_ORG_URL" \
    --query "[?type=='projectWiki'].id" -o tsv 2>/dev/null || true)
  if [[ -z "$WIKI_ID" ]]; then
    az devops wiki create \
      --type projectwiki \
      --project "$AZDO_PROJECT" \
      --org "$AZDO_ORG_URL" > /dev/null
    log "  Created project wiki for $AZDO_PROJECT"
  else
    log "  Project wiki already exists (ID: $WIKI_ID)"
  fi
}

# --- Phase 14: Write terraform.auto.tfvars ----------------------------------

write_tfvars() {
  log "Phase 14: Writing terraform.auto.tfvars..."

  local TFVARS_FILE="$SCRIPT_DIR/terraform/terraform.auto.tfvars"

  cat > "$TFVARS_FILE" <<TFEOF
resource_group_name = "${RG_NAME}"
location            = "${LOCATION}"
acr_name            = "${ACR_NAME}"
azdo_org_url        = "${AZDO_ORG_URL}"
azdo_project        = "${AZDO_PROJECT}"
ai_fix_pipeline_id  = ${AI_FIX_PIPELINE_ID}
TFEOF

  log "  Written: $TFVARS_FILE"
  warn "  SECURITY: Add azdo_pat = \"<your-pat>\" to terraform.auto.tfvars before running Infra pipeline"
  warn "  (file is in .gitignore and will not be committed)"
}

# --- Phase 15: Summary -------------------------------------------------------

print_summary() {
  echo ""
  echo -e "${GREEN}============================================================================${NC}"
  echo -e "${GREEN}  Setup Complete — dotnet-app self-healing demo${NC}"
  echo -e "${GREEN}============================================================================${NC}"
  echo ""
  echo "  Resources created:"
  echo "    Azure RGs:     $RG_NAME, $RG_TFSTATE"
  echo "    UAMI:          $UAMI_NAME"
  echo "    WIF SC:        $SC_WIF"
  echo "    OpenAI SC:     $SC_OPENAI"
  echo "    ACR name:      $ACR_NAME"
  echo ""
  echo "  AzDO project '$AZDO_PROJECT' pipelines:"
  echo "    Infra          (infra.yml)                    ID: ${INFRA_PIPELINE_ID:-?}"
  echo "    CI             (ci.yml)                       ID: ${CI_PIPELINE_ID:-?}"
  echo "    CD             (cd.yml)                       ID: ${CD_PIPELINE_ID:-?}"
  echo "    CI-Broken      (ci-broken.yml)                ID: ${CI_BROKEN_ID:-?}"
  echo "    CD-Broken      (cd-broken.yml)                ID: ${CD_BROKEN_ID:-?}"
  echo "    AI-Fix         (ai-fix.yml)                   ID: ${AI_FIX_PIPELINE_ID:-?}"
  echo "    Release-Notes       (release-notes.yml)            ID: ${RELEASE_NOTES_PIPELINE_ID:-?}"
  echo "    Workflow-Optimizer  (workflow-optimizer.yml)        ID: ${OPTIMIZER_PIPELINE_ID:-?}"
  echo ""
  echo "  Run order:"
  echo "    1. Add 'azdo_pat = \"<pat>\"' to dotnet-app-infra/terraform/terraform.auto.tfvars"
  echo "    2. Add 'AZDO_PAT' as a secret pipeline variable on the Infra pipeline"
  echo "    3. Run Infra pipeline → deploys Azure resources + wires up monitor alert"
  echo "    4. Run CI (acrName=$ACR_NAME) → builds working image"
  echo "    5. Run CD (acrName=$ACR_NAME) → deploys working image"
  echo "    6. Verify: curl https://<fqdn>/api/data → should return items"
  echo "    7. Run CI-Broken → builds broken image"
  echo "    8. Run CD-Broken (appFqdn=<fqdn>) → deploys broken + generates traffic"
  echo "    9. Wait 5-10 min → Azure Monitor alert fires → Logic App triggers AI-Fix"
  echo "   10. AI-Fix pipeline creates PR + work item in AzDO"
  echo ""
  echo -e "${YELLOW}  Manual steps (if build service identity lookup failed):${NC}"
  echo -e "${YELLOW}  - Grant build service Contribute+CreateBranch+PullRequestContribute on $SRC_REPO${NC}"
  echo -e "${YELLOW}    Project Settings → Repos → $SRC_REPO → Security → '<project> Build Service'${NC}"
  echo -e "${YELLOW}  - Grant build service work item edit permission (if MCP work item linking fails)${NC}"
  echo -e "${YELLOW}    Project Settings → Boards → Area Paths → Security → '<project> Build Service'${NC}"
  echo ""
  echo -e "${GREEN}============================================================================${NC}"
}

# --- Main -------------------------------------------------------------------

check_prerequisites
create_resource_groups
create_state_storage
create_azdo_project_and_repos
create_uami
create_role_assignments
create_wif_service_connection
create_federated_credential
create_generic_service_connection
authorize_service_connections
add_uami_to_azdo_org
grant_build_service_permissions
push_code_to_azdo
create_pipelines
write_tfvars
print_summary
