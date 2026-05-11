variable "resource_group_name" {
  type        = string
  description = "Resource group for all dotnet-app resources"
}

variable "location" {
  type        = string
  default     = "eastus2"
  description = "Azure region"
}

variable "acr_name" {
  type        = string
  description = "Azure Container Registry name (globally unique, alphanumeric)"
}

variable "container_app_name" {
  type        = string
  default     = "ca-dotnetapp"
  description = "Container App name"
}

variable "azdo_org_url" {
  type        = string
  description = "Azure DevOps organization URL (e.g. https://dev.azure.com/myorg)"
}

variable "azdo_project" {
  type        = string
  default     = "dotnet-app"
  description = "Azure DevOps project name"
}

variable "ai_fix_pipeline_id" {
  type        = number
  default     = 0
  description = "Pipeline ID of the AI-Fix pipeline (set by setup.sh after pipeline creation)"
}

variable "azdo_pat" {
  type        = string
  sensitive   = true
  default     = ""
  description = "Azure DevOps PAT for the Logic App to trigger pipelines"
}
