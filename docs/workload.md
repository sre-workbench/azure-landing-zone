# App and private database

```mermaid
flowchart LR
  V((One allowed address)) -->|HTTPS| E[Container Apps]
  E -->|incident register, TLS 5432| P[(PostgreSQL 18, private)]
  E -.->|asks for a token| I[Managed identity]
  I -.->|short-lived token instead of a password| P
  E -->|logs| L[Log Analytics]
```

| Part | Choice |
| --- | --- |
| App | Container Apps, 0.25 vCPU, one copy, image by sha256 digest from this repository's pipeline |
| Database | PostgreSQL Flexible Server, 2 vCores, inside the data network, backups for 7 days |
| Sign-in | Entra ID only. Password sign-in is off, so no database password exists anywhere |
| Logs | Log Analytics, 30 days, at most 0.5 GB per day |

## Decisions

- **Two health checks, one meaning each.** The platform only looks at `/healthz`. With the database down, the app keeps
  running and shows a clear message, instead of being restarted again and again. `/readyz` is for monitoring.
- **Image by digest.** A tag can be moved to another image, a digest cannot. The script looks up the digest that the
  pipeline published for the current app code.
- **The database lives in the network** instead of behind a private endpoint. Both are private. This needs no extra
  paid part, and the traffic rules of the data network apply.

- **No burstable database size.** The small burstable size (B1ms) was the first choice, and Azure still listed it for
  this region, but refused to create it. Microsoft's region table shows no burstable sizes here. The smallest General
  Purpose size costs more per hour, so the lab only runs during a session. The script tries a few equal sizes, because
  a size on the list is no promise that there is room.

## Known limits

- The app is administrator of its own small server, because it creates its table itself. With more apps, each would
  get a limited database role.
- One copy, one zone, no standby database. Good enough for a lab, not for a company that depends on it.
- The app has no user accounts. That is why only one address may open it.

## Tests in Azure

`scripts/workload.sh test` stores an incident, restarts the app, checks that the incident is still there, and closes
it. It also checks that the database is closed to the outside, that the app holds no secrets, that the running image is
the tested one, and that Azure is the same as the code.
