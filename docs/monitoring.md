# Alerts

Four alerts, by email. The first question for each one was: would somebody have to do something now?

| Alert | Fires when | Looks at |
| --- | --- | --- |
| register-database-unreachable | the app runs, but does not reach its database: 3 failed checks in 5 minutes | the app's own check |
| register-silent | no checks for 15 minutes: the app is stopped, or its logs do not arrive | the app's own check |
| register-database-server-down | the database server says that it is down | platform metric |
| register-restarts | more than 2 restarts of one copy | platform metric |

## Decisions

- **The app checks itself.** Only one address may open the app, so a test from outside is not possible. Every 30
  seconds each process asks the database for an answer, the same way as for a visitor, and logs one line.
- **The signal of the database server is not enough.** It says that the server is healthy, also when nobody can reach
  it. The planned failure shows this difference.
- **The silent alert waits 15 minutes.** Logs arrive minutes late. A shorter time gives false alarms, and people learn
  to ignore those.
- **Bicep and a deployment stack.** The rest of this repository uses OpenTofu. This part shows the tool of Azure
  itself. A stack knows which resources belong together, so removing it leaves nothing behind.
- **No address in the code.** The script asks for the email address and only gives it to Azure.

## OpenTofu and Bicep, side by side

| | OpenTofu | Bicep |
| --- | --- | --- |
| Memory of what was made | own state file, here encrypted with a key in Key Vault | in Azure itself |
| Plan | exact, can be saved and approved | what-if, an estimate that can show noise |
| Unit tests without a cloud | built in, with mocks | not built in, compile and lint only |
| Outside Azure | many providers | a few extensions |

## The planned failure

`scripts/drill.sh start` adds one wrong traffic rule: the app network may no longer reach the database port. The script
measures when users notice, when the alert fires, and after the repair when users can work again. The repair goes
through the normal way: the pipeline shows the difference with the code, a person approves, and the rule is gone.

The result: [postmortem of 24 December 2026](postmortems/2026-12-24-database-unreachable.md).

## Guards against changes outside the code

The planned failure showed that nothing warned about the change itself. Two guards fill that gap. Both are free and
stay on, also when the app and the database are removed.

| | Alert in Azure | Comparison in GitHub |
| --- | --- | --- |
| What it sees | somebody adds, changes or removes one traffic rule by hand | every difference between Azure and the code of the network |
| How fast | minutes | once a day, or when you start it |
| Email from | Azure Monitor | GitHub, because the run fails |
| Rights it needs | none, it reads the activity log | the identity that can only read |

- **Why not only one of them?** The alert is fast, but only knows single rules. The comparison sees everything, but
  only once a day.
- **No false alarm for approved changes.** The pipeline writes a whole rule set at once. That is another operation in
  the activity log than one rule changed in the portal or on the command line.
- **They report and repair nothing.** A person first finds out who made the change and why. The workflow `deploy` puts
  it back, after approval.
- **Known limit.** Somebody who writes a whole rule set by hand is only seen by the daily comparison. Only the network is
  compared, because the reading identity has no rights anywhere else.

`scripts/watch.sh try` proves both. It adds a harmless rule by hand to an empty network, waits for the alert, lets GitHub
compare, and removes the rule.
