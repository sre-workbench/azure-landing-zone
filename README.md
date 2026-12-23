# azure-landing-zone

A small Azure landing zone, built only from code with OpenTofu. Work in progress.

| Part | Status |
| --- | --- |
| Management groups, guardrails, budget | [code](platform), [rules](docs/guardrails.md) |
| Hub and spoke network | [code](network), [design](docs/network.md) |
| App with a private database | planned |
| Pipeline with approval, no stored passwords | planned |
| Monitoring in Bicep, planned failure and postmortem | planned |

## Use

    scripts/platform.sh up      # guardrails and budget: shows the plan and asks first
    scripts/network.sh up       # networks and traffic rules
    scripts/network.sh test     # compares Azure with the code
    scripts/network.sh down     # the same for platform.sh

These two parts cost nothing while they are idle. State is stored in Azure Storage (Entra ID only) and encrypted with
a key in Key Vault. The code is tested without Azure with `tofu test` in each folder.
