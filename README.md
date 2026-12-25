# azure-landing-zone

A small Azure landing zone, built only from code with OpenTofu and Bicep: guardrails, separated networks, and a web app
with a private database that has no password. A lab to practise platform work.

```mermaid
flowchart LR
  V(["One allowed<br/>address"]) -->|HTTPS| A["Container<br/>Apps"]
  subgraph app network
    A
  end
  subgraph data network
    P[(PostgreSQL)]
  end
  A -->|5432 only, Entra ID token| P
  G["Azure Policy<br/>guardrails"] -.-> A & P
```

| Part | Status |
| --- | --- |
| Management groups, guardrails, budget | works, tested in Azure: [code](platform), [rules](docs/guardrails.md) |
| Hub and spoke network | works, tested in Azure: [code](network), [design](docs/network.md) |
| Private database and Container Apps | works, tested in Azure, only runs during a session: [code](workload), [design](docs/workload.md) |
| Incident register, the app | works, tested with a real PostgreSQL and in Azure: [code](app) |
| Pipeline: tests, security scans, image | works: [workflow](.github/workflows/ci.yml) |
| Pipeline: plan, approval, apply without stored passwords | for the network: [workflow](.github/workflows/deploy.yml), [design](docs/pipeline.md) |
| The same deployment from Azure DevOps | works, tested in Azure: [pipeline](azure-pipelines.yml), [design](docs/pipeline.md#the-same-from-azure-devops) |
| Email alerts in Bicep | works, tested in Azure: [code](monitoring), [design](docs/monitoring.md) |
| Planned failure | done, users could work again after 12 minutes: [postmortem](docs/postmortems/2026-12-24-database-unreachable.md) |
| Guards against changes outside the code | works, tested in Azure: [daily comparison](.github/workflows/drift.yml), [alert](monitoring/watch.bicep), [design](docs/monitoring.md) |

## What is tested in Azure

The scripts do not stop at "deployed". After each step they check the real result, for example:

- A resource without tags, in another region or with a public address is refused.
- An incident is still there after the app restarts.
- The database cannot be reached from outside, and password sign-in is off.
- Azure is exactly the same as the code.

## Use

    scripts/platform.sh up      # guardrails and budget: shows the plan and asks first
    scripts/network.sh up       # networks and traffic rules
    scripts/network.sh test     # compares Azure with the code
    scripts/network.sh down     # the same for platform.sh
    scripts/pipeline.sh up      # the two identities of the pipeline
    scripts/pipeline.sh off     # the pipeline can no longer sign in
    scripts/devops.sh up        # the same deployment from Azure DevOps; "try" proves it, "off" removes it
    scripts/workload.sh up      # app and database: costs money while it runs
    scripts/monitoring.sh up    # email alerts, needs a running app
    scripts/drill.sh start      # a planned failure, measures the alert
    scripts/watch.sh up         # permanent and free: an email when somebody changes a traffic rule by hand
    scripts/watch.sh try        # proves the alert and the daily comparison with a harmless rule
    scripts/workload.sh down    # removes app, database and their alerts, and proves that nothing is left

The first two parts cost nothing while they are idle. The scripts expect a storage account and a Key Vault for the
state, which are not part of this repository. State is reached with Entra ID only and is encrypted with a key in
Key Vault. The code is also tested without Azure, with `tofu test` in each folder.

## The app

A small incident register: a web page and an API that store incidents with an ITIL priority (impact x urgency).

![The incident register, running in Azure with example incidents](docs/images/incident-register.png)

- No database password. In Azure it signs in with a managed identity and a token that ends by itself.
- `/healthz` says that the process runs, `/readyz` that the database answers. A database fault does not restart the app.
- Runs without root. The pipeline also starts it with a read-only file system.

      docker build -t incident-register app

## Security

See [SECURITY.md](SECURITY.md). Licence: [MIT](LICENSE).
