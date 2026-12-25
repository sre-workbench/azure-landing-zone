# Deploying from GitHub

```mermaid
flowchart LR
  M[Change on main] --> P[Plan<br/>identity that can only read]
  P --> A{Approval<br/>by a person}
  A -->|yes| D[Apply exactly this plan<br/>identity that can change the network]
  D --> C[Check: Azure is the same as the code]
```

There are no stored passwords. For each run GitHub gives a signed statement: this repository, this branch or this
environment. Azure trusts only two of those statements, and gives back a token that ends by itself.

| Identity | Can sign in from | Network group | State |
| --- | --- | --- | --- |
| plan | `main` of this repository | Reader | read one file |
| apply | environment `azure-network`, so after approval | Network Contributor | read and write one file |

## Decisions

- **Permanent numbers in the trust.** The statement holds the numbers of the owner and the repository, not only their
  names. Somebody who takes over an old name cannot use this trust.
- **One file in a shared container.** A condition on the role leaves only the state of the network. The
  condition is built from the actions the role really has, because Azure refuses any other. Each run first proves
  that the state of another part is refused.
- **The approved plan is what runs.** The second job applies the plan file of the first, after comparing its sha256.
  When Azure changed in the meantime, OpenTofu refuses the old plan.
- **The plan file is encrypted** with a key in Key Vault, because files of a public pipeline can be downloaded.
- **Logs show names only.** OpenTofu's own output is never printed. Errors are shown without IDs and addresses.

## The same from Azure DevOps

Many companies use Azure DevOps, so the network can also be deployed from there: [azure-pipelines.yml](../azure-pipelines.yml),
set up by [scripts/devops.sh](../scripts/devops.sh). It uses the same two identities, the same rights and the same state.

| | GitHub | Azure DevOps |
| --- | --- | --- |
| Who proves the run | GitHub, for this branch or environment | Azure DevOps, for one service connection |
| Password stored | none | none |
| Approval stands on | the environment | the service connection that can change the network |
| Names of the state storage | GitHub secrets | secret variables in a variable group |
| Code | this repository | a copy in Azure Repos, sent from the laptop |

- **Approval on the connection, not in the file.** Somebody who changes the pipeline file still cannot use the connection
  without approval.
- **One pipeline only.** Both connections, the variables and the environment are open to this pipeline and no other.
- **Not a second way in that stays open.** `scripts/devops.sh off` removes the trust, the connections and the variables.
  GitHub stays the normal route.
- **Tested with a real change.** `scripts/devops.sh try` adds a harmless rule by hand. The pipeline must show it in the plan,
  wait for approval and remove it.

The plan that waits for approval, with only names in it:

![Azure DevOps shows one change: update the network security group of the shared network](images/devops-plan.png)

The same run after the approval:

![Three green stages in Azure DevOps: check, plan and apply, with one approval passed](images/devops-stages.png)

## Known limits

- One person approves his own changes. In a team, somebody else must do that.
- Guardrails, identities and the paid part are still started from a laptop. The pipeline cannot change its own rights.
- A person with admin rights on the repository can skip the approval. That is visible in the log.
