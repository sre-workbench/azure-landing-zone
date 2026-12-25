# Postmortem: users could not work, while the database was healthy

A planned failure in the lab, on 24 December 2026. There were no real users. The times are measured, not estimated.

| | |
| --- | --- |
| Severity | 1: nobody could use the incident register |
| Duration | 12 minutes and 28 seconds |
| Data lost | none |
| Cause | a traffic rule, added outside the code, that blocked the database port |
| Found by | the app's own check, by email |

## What happened

An extra rule with a high priority was added directly in Azure to the traffic rules of the app network. It refused all
outgoing traffic to port 5432. The app kept running, but could no longer reach its database and showed an error page.

## Timeline

| After | Time (UTC) | What |
| --- | --- | --- |
| 0:00 | 20:23:48 | the wrong rule is added |
| 0:08 | 20:23:56 | users get an error page |
| 2:38 | 20:26:26 | the alert fires, the email arrives |
| 12:27 | 20:36:15 | the pipeline has removed the rule, after a person approved the plan |
| 12:28 | 20:36:16 | users can work again |
| 28:33 | 20:52:21 | the alert closes itself |

## How the cause was found

The test script of the network compares Azure with the code. It showed one difference: a rule in Azure that is not in
the code. The other eleven checks of that script passed. They look for rules that must exist, not for rules that must
not exist.

## What went well

- The alert said what users noticed: "the app runs, but does not reach its database".
- The app was not restarted. Its health check does not touch the database, so a network fault does not cause restarts.
- The repair went the normal way: plan, approval, apply. Nobody had to change anything by hand in Azure.
- The app recovered by itself, one second after the repair was seen.

## What went less well

- **The database server reported itself as healthy the whole time.** An alert on that signal alone would have missed
  this.
- **Nothing warned about the change itself.** The difference with the code was only found because somebody looked.
- **Most of the time went into the repair.** Almost 10 of the 12 minutes were between the alert and the working app:
  finding the cause, starting the pipeline, reading the plan and approving it.
- **The first alert test could not be trusted fully.** Azure now asks to verify a new email address with a code. The
  script said that the address was present, but cannot see whether it is verified.

## Actions

| Action | Why | Status |
| --- | --- | --- |
| Compare Azure with the code every day in the pipeline | finds a change outside the code, also when it breaks nothing yet | done, tested on 25 December 2026 |
| Alert when somebody changes traffic rules outside the pipeline | shortens the search for the cause | done, tested on 25 December 2026 |
| Say in the script that a new address must be verified | an alert that is not delivered is no alert | done |

## The lesson

A healthy server does not mean that users can work. Check what the user needs, from the place where the user's request
is handled.
