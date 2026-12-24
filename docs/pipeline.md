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

## Known limits

- One person approves his own changes. In a team, somebody else must do that.
- Guardrails, identities and the paid part are still started from a laptop. The pipeline cannot change its own rights.
- A person with admin rights on the repository can skip the approval. That is visible in the log.
