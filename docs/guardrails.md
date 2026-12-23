# Guardrails

| Rule | Why | Whole subscription | Landing zone |
| --- | --- | --- | --- |
| Only one region | Data stays where it was agreed | reported | blocked |
| No public IP addresses | Nothing is exposed by accident | reported | blocked |
| PostgreSQL without public access | The database is only reachable from the app network | reported | blocked |
| Storage without public access | No anonymous reading of files | reported | blocked |
| Tags `env` and `owner` | Every resource has an owner and a purpose | reported | blocked |

Only policies maintained by Microsoft are used, grouped in one initiative.

## Why report first, then block

A rule that starts by blocking can break work that already runs. The initiative is therefore assigned twice:
once for the whole subscription in report-only mode, and once per landing zone resource group in blocking mode.

## Known limits

- One subscription. A company would give platform and workloads their own subscriptions, and assign the blocking
  rules to a management group instead of resource groups.
- Container Apps creates its own managed resource group for its load balancer and address. The blocking rules do
  not reach that group; it is visible in the report.
- A budget sends mail. It does not stop resources.
- After the subscription moves to another management group, Azure can need up to 30 minutes before a rule from the
  new group may be used in it. The first run can stop with "out of scope"; running `up` again continues.
- Some regions refuse new customers before any policy is checked, so a region test there proves nothing.
