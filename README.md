# azure-landing-zone

A small Azure landing zone, built only from code with OpenTofu. Work in progress.

| Part | Status |
| --- | --- |
| Management groups, guardrails, budget | [code](platform), [rules](docs/guardrails.md) |
| Hub and spoke network | [code](network), [design](docs/network.md) |
| Incident register (app and image) | [code](app), tested in the pipeline with a real PostgreSQL |
| Pipeline: checks and image | [workflow](.github/workflows/ci.yml) |
| Pipeline: plan, approval, apply without stored passwords | planned |
| Private database and Container Apps | [code](workload), [design](docs/workload.md) |
| Monitoring in Bicep, planned failure and postmortem | planned |

## Use

    scripts/platform.sh up      # guardrails and budget: shows the plan and asks first
    scripts/network.sh up       # networks and traffic rules
    scripts/network.sh test     # compares Azure with the code
    scripts/network.sh down     # the same for platform.sh
    scripts/workload.sh up      # app and database: costs money while it runs
    scripts/workload.sh down    # removes them and proves that nothing is left

The first two parts cost nothing while they are idle. State is stored in Azure Storage (Entra ID only) and encrypted with
a key in Key Vault. The code is tested without Azure with `tofu test` in each folder.

## The app

A small incident register: a web page and an API that store incidents with an ITIL priority (impact x urgency).

- No database password. In Azure it signs in with a managed identity and a token that ends by itself.
- `/healthz` says that the process runs, `/readyz` that the database answers. A database fault does not restart the app.
- Runs without root and with a read-only file system.

    docker build -t incident-register app
