# Ledger: AzureAutoTagger

### 2026-12-22
- **Change:** Rebuilt AzureAutoTagger from a clean start. The old repos were used only as the description of what it does.
- **Why:** V wants to take this repo, point it at a new Azure subscription, deploy once, and have the tagger work there. Both ways to deploy must stay: the portal button and the command line. Keep it simple, and use only what Microsoft Learn says is supported today.
- **How:** One template, one zip of code, two functions. The ten choices V approved, each with its reason:
  1. **Creator from Azure's change records, last change from the event.** An event does not say whether a write made the resource; a change record is marked Create. Source: [Get resource changes](https://learn.microsoft.com/azure/governance/resource-graph/changes/get-resource-changes).
  2. **Four tags:** `CreatedBy`, `CreatedOn`, `LastModifiedBy`, `LastModifiedOn`. Example: `CreatedBy=ana@contoso.com`.
  3. **Times in UTC.** `LastModifiedOn` is the event's own time, `CreatedOn` is the change record's time. Example: `2026-12-22T18:04:00Z`.
  4. **The subscription must not already have an Event Grid system topic for itself.** Azure allows one. The README says how to check. Source: [System topics](https://learn.microsoft.com/azure/event-grid/system-topics).
  5. **Resource groups themselves are not tagged in this build.** 30 resource types are.
  6. **Names and emails stay in the tags.** That is the point of the tool.
  7. **One repo.** The function code moved in here from `AzureAutoTaggerFunction`. That repo is left alone.
  8. **No container.** A zip is enough.
  9. **Logs go through the function host** to Application Insights on a Log Analytics workspace. No extra logging parts.
  10. **Resource group `rg-autotagger` by default.**
- **How (choices made while building):**
  - Hosting is Flex Consumption on PowerShell 7.6. The three Azure PowerShell modules ride inside the zip at fixed versions, because Flex Consumption does not download them. Source: [PowerShell developer guide](https://learn.microsoft.com/azure/azure-functions/functions-reference-powershell).
  - The tagger signs in as a user-assigned managed identity. It holds Reader and Tag Contributor on the subscription. Storage keys are turned off; the app reaches its storage as the identity (three roles on the storage account).
  - Role assignment names are fixed by a formula, so a second deploy makes no doubles.
  - Event Grid leaves out the tagger's own tag writes and 17 noisy operations before they reach the code. The code checks the same list again. A check keeps the two lists equal.
  - The resource type is read from the resource ID. No extra call to Azure.
  - `CreatedTagger` asks only for resources that still lack a Created tag, newest Create record per resource, 24 hours back, in pages of 1,000. Source: [Working with large data sets](https://learn.microsoft.com/azure/governance/resource-graph/concepts/work-with-data).
  - When Azure's record does not name a creator ("System", "Unspecified" or empty), only `CreatedOn` is written. Created tags are never replaced.
  - App IDs are written as `App ID <id>` in lower case. Tag values are cut at 256 characters.
  - Tag limit is checked first: 50, or 15 for an Automation account. At the limit the tagger logs a warning and writes nothing. Source: [Tag limitations](https://learn.microsoft.com/azure/azure-resource-manager/management/tag-resources#limitations).
  - A failed sign-in or a failed tag write fails the run, so it shows in the logs and Event Grid tries again.
  - The template takes the code zip from next to itself when deployed from a link, and from `main` on GitHub when deployed from a local file. A `packageUri` setting overrides both.
  - Removed: `eventgridfunction.json`, `rbac.json` and the old deploy workflow. The one template replaces them.
- **Where:** `azuredeploy.json`, `released-package.zip`, `src/`, `tests/`, `scripts/`, `.github/workflows/checks.yml`, `README.md`, `images/autotagger-architecture.*`. Branch `rebuild`.

### 2026-12-22
- **Change:** Recorded what is proven and what is not, at the end of the build day.
- **Why:** Nothing is called done without script output that shows PASS or FAIL.
- **How:**
  - PASS: 54 of 54 rule tests (`scripts/run-tests.ps1`). They cover: same event twice, older event after newer, no Create record, "Unspecified" creator, event with no caller type, event with no name or ID, unlisted resource type, failed tag write, resource at its tag limit.
  - PASS: 14 of 14 deliberate breaks in the rules were caught by those tests (run on a scratch copy).
  - PASS: `scripts/check-package.ps1` and `scripts/check-template.ps1`.
  - PASS: Azure accepted the full template in the lab subscription (`az deployment sub validate`).
  - PASS: A lab deploy of the template without the code step and the event hookup made the resource group, the identity, all five role assignments, the storage account, the logs, the plan, the function app and the system topic (130 seconds).
  - PASS: The same lab deploy a second time: still five role assignments, seven resources, one system topic. Nothing doubled (70 seconds).
  - FAIL: Putting the code in the lab function app. The lab subscription has a policy that turns off public network access on every storage account, so the app cannot reach its own storage (403). This is the case the README lists under "What the subscription needs first".
  - NOT RUN YET: the full proof (`scripts/prove.ps1`): code running on Flex Consumption, a real event reaching `AutoTagger`, the timer, the four tags on a real resource, and the deploy from the GitHub link. It needs a subscription where storage can be reached, and the branch on GitHub.
  - NOT RUN YET: the GitHub checks, because the branch is not on GitHub yet.
- **Where:** Lab resource groups `rg-autotagger-20261222` and `rg-autotagger-test-20261222` (to be removed after the proof).

### 2026-12-22
- **Change:** Applied what an independent review found. The review was a second agent that only reads the work and tries to break it. Its verdict on the first build was "not ready".
- **Why:** It found real defects that the 54 tests did not catch. Each one could make a deploy in a new subscription fail, or put a wrong tag on a resource.
- **How:**
  - **People whose access comes through a group are now tagged.** The old script skipped every event whose `principalType` was not User, ServicePrincipal or ManagedIdentity, and the first build copied that rule. A person who gets access from a group shows up as `Group`, so that person never got `LastModifiedBy`. Now the caller is read from the event's name, email or app ID, and the event is skipped only when all three are missing. This is a change from how the old script behaved. Reading, not proven on a real event: Learn does not describe the event's `evidence` block; its field names match a role assignment's, where `principalType` can be `Group`. Source: [Understand Azure role assignments](https://learn.microsoft.com/azure/role-based-access-control/role-assignments#role-assignment).
  - **A SQL server's `master` database is left out**, in the event function, the timer function and the timer's query. Azure allows no tags on it, so every 5-minute run would have shown as failed for a day after a SQL server was made. Source: [Tag support: Microsoft.Sql](https://learn.microsoft.com/azure/azure-resource-manager/management/tag-support#microsoftsql).
  - **A resource that already has a tag named `Keys` or `Count` is handled.** Before, a tag named `Keys` let `CreatedBy` be replaced and let an older event win; a tag named `Count` made the tagger think the resource was full.
  - **Role assignment names are now built from the scope, the identity's own ID and the role**, as Microsoft recommends. Before, they were built from the identity's name. After someone deleted the tagger's resource group by hand, a new deploy would have tried to change the old role assignments, which Azure refuses. The two subscription-level role assignments moved into a nested step named `autotagger-roles-<location>` so the identity's ID is known when the names are made. Sources: [Troubleshoot Azure RBAC](https://learn.microsoft.com/azure/role-based-access-control/troubleshooting#azure-role-assignments), [Managed identity best practices](https://learn.microsoft.com/entra/identity/managed-identities-azure-resources/managed-identity-best-practice-recommendations#maintenance).
  - **`scripts/uninstall.ps1` is safer.** It removes only the tagger identity's role assignments, shows how many resources the group holds, and with `-Yes` refuses a group that holds anything that is not the tagger's.
  - **`scripts/prove.ps1` is safer.** It refuses to start if either of its two resource groups already exists, or if the subscription already has an Event Grid system topic for itself. It can no longer remove a tagger that is in use.
  - **`scripts/check-template.ps1` is stricter.** The two event filters must be exactly "not in" with the right values. Before, it only checked that a filter existed.
  - **`scripts/check-package.ps1` is stricter.** Each Azure module in the zip must have its manifest file.
  - **Tests:** 65 (was 54). New ones: access through a group, the `master` database, tags named `Keys`, `Count` and `Values`, one tag write for a repeated event, and the shape of the timer's query.
  - **Not changed, written down as limits in the README:** two changes to one resource in the same second can be recorded in either order; a resource that refuses tag writes makes the 5-minute run show as failed until the resource is a day old. Kept as approved: five role assignments, though Storage Blob Data Owner already covers Storage Blob Data Contributor.
  - **Known gap in the proof:** check 4 shows that the tagger does not set itself off again. It does not show which of the two guards did the stopping (the Event Grid filter or the code).
- **Where:** `src/Modules/TagRules/TagRules.psm1`, `tests/`, `azuredeploy.json`, `scripts/uninstall.ps1`, `scripts/prove.ps1`, `scripts/check-template.ps1`, `scripts/check-package.ps1`, `README.md`, `released-package.zip` (rebuilt).

### 2026-12-22
- **Change:** Recorded what is proven and what is not, after the review changes.
- **Why:** Nothing is called done without script output that shows PASS or FAIL.
- **How:**
  - PASS: 65 of 65 rule tests (`scripts/run-tests.ps1`).
  - PASS: 9 of 9 new deliberate breaks in the rules were caught by the tests (run on a scratch copy). Example: putting the `Group` skip back made a test fail.
  - PASS: `scripts/check-package.ps1` (it failed first, because the zip was older than the code; it passed after `scripts/build-package.ps1`).
  - PASS: `scripts/check-template.ps1`. Three templates broken on purpose each gave FAIL: wrong filter operator, wrong filter value, one skipped operation missing.
  - PASS: Azure accepted the full new template in the lab subscription (`az deployment sub validate`), and accepted the proof script's own argument lists.
  - PASS: A lab deploy of the new template without the code step and the event hookup: 102 seconds, five role assignments, seven resources.
  - PASS: The same lab deploy a second time: 70 seconds, still five role assignments, seven resources, one system topic. Nothing doubled.
  - PASS: Deleted the tagger's resource group by hand, then deployed again: 69 seconds, a new identity, five role assignments for it. The two subscription-level role assignments of the deleted identity stayed behind, as the README says they will, and were removed by hand.
  - PASS: `scripts/uninstall.ps1 -Yes` ran for real twice in the lab. Each time it removed five role assignments and the resource group.
  - PASS: The timer's real query, all 30 types, run against the lab's Resource Graph: 1 second, 27 rows for 24 hours, with the columns the code reads. With a small page size it returned a "next page" token.
  - FAIL (unchanged): Putting the code in the lab function app. The lab has a policy that turns off public network access on every storage account, so the app cannot reach its own storage. This is the storage case in the README under "What the subscription needs first".
  - NOT RUN YET: the full proof (`scripts/prove.ps1`), PASS checks 0 to 4, 13 and 14: code running on Flex Consumption, the Azure modules loading there, a real event reaching `AutoTagger`, the timer, the four tags on a real resource, and the deploy from the GitHub link. It needs a subscription where a storage account can stay reachable.
  - NOT PROVEN, first places to look if a full deploy fails: the code step runs right after the storage role assignments, which can take minutes to work (possible 403 on a first deploy); the event hookup is made right after the code step, with no wait.
  - Lab left clean: both resource groups, every role assignment and the deployment records made for these checks are removed.
- **Where:** Lab subscription, central US. Nothing from these checks is left there.

### 2026-12-22
- **Change:** Three more checks, run just before the branch went to GitHub.
- **Why:** The entry above lists the timer query as PASS, but that run used the query text from before the `master` database line was added. The refusal paths of two scripts had also never run.
- **How:**
  - PASS: The timer's query as it ships now (with the `master` line), run against the lab's Resource Graph: 1 second, 21 rows for 24 hours, same five columns. With a 14-day window and a page size of 5 it returned a "next page" token.
  - PASS: 7 of 7 runs of `scripts/uninstall.ps1` and `scripts/prove.ps1` against a stand-in for the Azure CLI that changes nothing and records every call. Uninstall refused a group that holds another resource and a group not marked as the tagger's, with no delete call made. The proof refused to start when its group already existed and when the subscription already had a system topic, with nothing created.
  - PASS: Every version of every file in this branch's commits was searched for private details (subscription, tenant and app IDs, names, addresses). None found. The only IDs are made-up test values, Microsoft's public role IDs, and the IDs inside Microsoft's icon files.
- **Where:** Lab subscription (read-only query); a scratch folder for the stand-in CLI. No file in the repo changed.
