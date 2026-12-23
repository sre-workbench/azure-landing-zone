# azure-landing-zone

A small Azure landing zone, built only from code with OpenTofu. Work in progress.

| Part | Status |
| --- | --- |
| Management groups, guardrails, budget | [code](platform), [rules](docs/guardrails.md) |
| Hub and spoke network | planned |
| App with a private database | planned |
| Pipeline with approval, no stored passwords | planned |
| Monitoring in Bicep, planned failure and postmortem | planned |

## Use

    scripts/platform.sh up      # shows the plan and asks first
    scripts/platform.sh test    # proves what is blocked and what is allowed
    scripts/platform.sh down

This part costs nothing. State is stored in Azure Storage (Entra ID only) and encrypted with a key in Key Vault.
The code is tested without Azure with `tofu test` in `platform/`.
