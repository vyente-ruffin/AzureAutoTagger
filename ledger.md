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
