# Network

```mermaid
flowchart LR
  I((Internet)) -->|HTTPS| A
  subgraph hub
    S[shared services]
  end
  subgraph app
    A[Container Apps]
  end
  subgraph data
    P[(PostgreSQL)]
  end
  A -->|5432 only| P
  hub --- app
  hub --- data
```

| Network | Used for | May receive | May send |
| --- | --- | --- | --- |
| hub | Shared services, empty for now | nothing | nothing |
| app | Container Apps | load balancer checks | database port, HTTPS |
| data | PostgreSQL | database port from app | storage (backups), Entra ID (sign-in) |

Everything else is refused in both directions. Azure's default rules would allow all traffic between linked networks.

## Decisions

- **Region: France Central.** The first choice, Sweden Central, had no room for new Container Apps environments in
  December 2026. A test in other EU regions, with the same kind of private network, showed that France Central had.
  The region is one variable, also used by the guardrail, so the move was a rebuild from code.
- **No Azure Firewall.** It would cost far more than the rest of the lab. A company would put one in the hub and send
  all traffic between networks through it. Here app and data have a direct link, limited to one port.
- **Outgoing HTTPS from app is open.** Container images come from a registry without an Azure service tag. A firewall
  could limit this to names instead of ports.
- **Public visitors do not pass the app network's rules.** Container Apps receives them on its own address, so access
  is limited in the app's ingress settings.
