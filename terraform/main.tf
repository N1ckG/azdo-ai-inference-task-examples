terraform {
  required_version = ">= 1.5.0"

  required_providers {
    azurerm = {
      source  = "hashicorp/azurerm"
      version = "~> 4.0"
    }
  }
}

provider "azurerm" {
  features {
    key_vault {
      purge_soft_delete_on_destroy    = true
      recover_soft_deleted_key_vaults = true
    }
  }
  use_oidc = true
}

data "azurerm_client_config" "current" {}

data "azurerm_resource_group" "rg" {
  name = var.resource_group_name
}

# --------------------------------------------------------------------------
# Observability
# --------------------------------------------------------------------------

resource "azurerm_log_analytics_workspace" "law" {
  name                = "law-dotnetapp"
  location            = data.azurerm_resource_group.rg.location
  resource_group_name = data.azurerm_resource_group.rg.name
  sku                 = "PerGB2018"
  retention_in_days   = 30
}

resource "azurerm_application_insights" "ai" {
  name                = "ai-dotnetapp"
  location            = data.azurerm_resource_group.rg.location
  resource_group_name = data.azurerm_resource_group.rg.name
  workspace_id        = azurerm_log_analytics_workspace.law.id
  application_type    = "web"
}

# --------------------------------------------------------------------------
# Container Registry
# --------------------------------------------------------------------------

resource "azurerm_container_registry" "acr" {
  name                = var.acr_name
  location            = data.azurerm_resource_group.rg.location
  resource_group_name = data.azurerm_resource_group.rg.name
  sku                 = "Basic"
  admin_enabled       = false
}

# --------------------------------------------------------------------------
# Container App
# --------------------------------------------------------------------------

resource "azurerm_container_app_environment" "env" {
  name                       = "cae-dotnetapp"
  location                   = data.azurerm_resource_group.rg.location
  resource_group_name        = data.azurerm_resource_group.rg.name
  log_analytics_workspace_id = azurerm_log_analytics_workspace.law.id
}

resource "azurerm_user_assigned_identity" "app_identity" {
  name                = "id-dotnetapp-app"
  location            = data.azurerm_resource_group.rg.location
  resource_group_name = data.azurerm_resource_group.rg.name
}

resource "azurerm_role_assignment" "acr_pull" {
  scope                = azurerm_container_registry.acr.id
  role_definition_name = "AcrPull"
  principal_id         = azurerm_user_assigned_identity.app_identity.principal_id
}

resource "azurerm_container_app" "app" {
  name                         = var.container_app_name
  container_app_environment_id = azurerm_container_app_environment.env.id
  resource_group_name          = data.azurerm_resource_group.rg.name
  revision_mode                = "Single"

  identity {
    type         = "UserAssigned"
    identity_ids = [azurerm_user_assigned_identity.app_identity.id]
  }

  registry {
    server   = azurerm_container_registry.acr.login_server
    identity = azurerm_user_assigned_identity.app_identity.id
  }

  ingress {
    external_enabled = true
    target_port      = 8080
    traffic_weight {
      percentage      = 100
      latest_revision = true
    }
  }

  template {
    min_replicas = 1
    max_replicas = 3

    container {
      name   = "dotnetapp"
      image  = "mcr.microsoft.com/dotnet/samples:aspnetapp"
      cpu    = 0.5
      memory = "1Gi"

      env {
        name  = "APPLICATIONINSIGHTS_CONNECTION_STRING"
        value = azurerm_application_insights.ai.connection_string
      }

      liveness_probe {
        path      = "/health"
        port      = 8080
        transport = "HTTP"
      }
    }
  }

  depends_on = [azurerm_role_assignment.acr_pull]
}

# --------------------------------------------------------------------------
# Logic App — HTTP trigger → POST to AzDO pipeline API
#
# The Action Group and Alert Rule are created as post-deploy az CLI steps
# in pipelines/infra.yml (after the Logic App callback URL is known).
# --------------------------------------------------------------------------

resource "azurerm_logic_app_workflow" "trigger" {
  name                = "logic-dotnetapp-alert-trigger"
  location            = data.azurerm_resource_group.rg.location
  resource_group_name = data.azurerm_resource_group.rg.name
}

resource "azurerm_logic_app_trigger_http_request" "alert" {
  name         = "When-alert-fires"
  logic_app_id = azurerm_logic_app_workflow.trigger.id
  schema       = "{}"
}

resource "azurerm_logic_app_action_http" "trigger_pipeline" {
  name         = "Trigger-AI-Fix-Pipeline"
  logic_app_id = azurerm_logic_app_workflow.trigger.id
  method       = "POST"
  uri          = "${var.azdo_org_url}/${var.azdo_project}/_apis/pipelines/${var.ai_fix_pipeline_id}/runs?api-version=7.1"

  headers = {
    Authorization = "Basic ${base64encode(":${var.azdo_pat}")}"
    Content-Type  = "application/json"
  }

  body = jsonencode({
    resources = {
      repositories = {
        self = {
          refName = "refs/heads/main"
        }
      }
    }
  })

}
