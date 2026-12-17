variable "inventory" {}
variable "post_inventory" {
  default = {}
}

locals {
  post_inventory = merge(var.inventory, var.post_inventory)
}

variable "config_git_url" {}
variable "config_version" {}
variable "puppet_conf" {}

variable "sudoer_username" {}

variable "nb_users" {}
variable "software_stack" {}
variable "cloud_provider" {}
variable "cloud_region" {}
variable "domain_name" {}
variable "cluster_name" {}
variable "guest_passwd" {}

variable "public_keys" {}

variable "bastion_tags" {}

resource "tls_private_key" "ssh" {
  algorithm = "ED25519"
}

resource "tls_private_key" "rsa" {
  for_each  = toset([for x, values in var.inventory : values.prefix])
  algorithm = "RSA"
  rsa_bits  = 4096
}

resource "tls_private_key" "ed25519" {
  for_each  = toset([for x, values in var.inventory : values.prefix])
  algorithm = "ED25519"
}

# Keep the identity when a pool VM is destroyed and later recreated.
resource "tls_private_key" "puppet" {
  for_each  = toset([for host in keys(var.inventory) : host if host != local.primary_puppetserver])
  algorithm = "RSA"
  rsa_bits  = 2048
}

resource "random_pet" "guest_passwd" {
  count     = var.guest_passwd != "" ? 0 : 1
  length    = 4
  separator = "."
}

locals {
  guest_passwd = var.guest_passwd != "" ? var.guest_passwd : try(random_pet.guest_passwd[0].id, "")
  public_keys  = [for key in var.public_keys : trimspace(key)]

  all_tags = toset(flatten([for key, values in local.post_inventory : values.tags]))
  tag_ip = { for tag in local.all_tags :
    tag => [for key, values in local.post_inventory : values.local_ip if contains(values.tags, tag)]
  }

  # Only public keys belong in the inventory uploaded to Puppet Server.
  final_inventory = { for host, values in local.post_inventory :
    host => merge(values, {
      hostkeys = {
        rsa     = chomp(tls_private_key.rsa[values.prefix].public_key_openssh)
        ed25519 = chomp(tls_private_key.ed25519[values.prefix].public_key_openssh)
      }
      }, host == local.primary_puppetserver ? {} : {
      puppet_public_key = tls_private_key.puppet[host].public_key_pem
    })
  }

  terraform_data = yamlencode({
    terraform = {
      instances = local.final_inventory
      tag_ip    = local.tag_ip
      data = {
        sudoer_username = var.sudoer_username
        tf_public_key   = chomp(tls_private_key.ssh.public_key_openssh)
        public_keys     = local.public_keys
        cluster_name    = lower(var.cluster_name)
        domain_name     = var.domain_name
        guest_passwd    = local.guest_passwd
        nb_users        = var.nb_users
        bastion_tags    = var.bastion_tags
      }
    }
  })

  terraform_facts = yamlencode({
    software_stack = var.software_stack,
  })

  puppetservers = {
    for host, values in var.inventory : host => try(values.local_ip, "") if contains(values.tags, "puppet")
  }
  # The CA creates its own host key and certificate, shared with its local agent.
  primary_puppetserver = try(keys(local.puppetservers)[0], null)
  puppet_conf = concat(
    local.primary_puppetserver != null ? [
      { key = "server", value = local.primary_puppetserver, section = "main" }
    ] : [],
    [
      { key = "waitforcert", value = "15s", section = "main" },
      { key = "report", value = "true", section = "main" },
      { key = "postrun_command", value = "/opt/puppetlabs/bin/postrun", section = "main" }
    ],
  )

  user_data = {
    for key, values in var.inventory : key =>
    templatefile("${path.module}/puppet.yaml.tftpl",
      {
        cloud_provider      = var.cloud_provider
        cloud_region        = var.cloud_region
        tags                = values.tags
        bastion_tags        = var.bastion_tags
        node_name           = key,
        node_prefix         = values.prefix,
        domain_name         = var.domain_name
        puppetenv_git       = var.config_git_url,
        puppetenv_rev       = var.config_version,
        puppetservers       = local.puppetservers
        is_primary          = key == local.primary_puppetserver
        puppet_private_key  = key == local.primary_puppetserver ? null : tls_private_key.puppet[key].private_key_pem
        puppet_conf         = concat(local.puppet_conf, var.puppet_conf, [{ key = "certname", value = key, section = "main" }])
        sudoer_username     = var.sudoer_username,
        ssh_authorized_keys = local.public_keys
        tf_ssh_public_key   = chomp(tls_private_key.ssh.public_key_openssh)
        terraform_facts     = local.terraform_facts
        upgrade             = values.upgrade
        module_path         = path.module
        user_tf_required    = contains(values.tags, "puppet") || length(setintersection(values.tags, var.bastion_tags)) > 0
        hostkeys = {
          rsa = {
            private = chomp(tls_private_key.rsa[values.prefix].private_key_openssh)
            public  = chomp(tls_private_key.rsa[values.prefix].public_key_openssh)
          }
          ed25519 = {
            private = chomp(tls_private_key.ed25519[values.prefix].private_key_openssh)
            public  = chomp(tls_private_key.ed25519[values.prefix].public_key_openssh)
          }
        }
      }
    )
  }
}

output "user_data" {
  value     = local.user_data
  sensitive = true
}

output "terraform_data" {
  value = local.terraform_data
}

output "terraform_facts" {
  value = local.terraform_facts
}

output "puppetservers" {
  value = { for host, values in local.final_inventory : host => { local_ip = values.local_ip, public_ip = values.public_ip } if contains(values.tags, "puppet") }
}

output "guest_passwd" {
  value = local.guest_passwd
}

output "inventory" {
  value = local.final_inventory
}

output "ssh_key" {
  sensitive = true
  value = {
    public  = try("${chomp(tls_private_key.ssh.public_key_openssh)} tf@localhost", null)
    private = try(tls_private_key.ssh.private_key_pem, null)
  }
}

output "bastions" {
  value = {
    for host, values in local.final_inventory : host => values
    if length(setintersection(values.tags, var.bastion_tags)) > 0 && (!contains(values.tags, "pool"))
  }
}

output "public_instances" {
  value = { for host, values in local.final_inventory : host => values if contains(values.tags, "public") }
}
