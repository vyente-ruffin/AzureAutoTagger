# AzureAutoTagger

Puts four tags on new and changed Azure resources: who made it, when, who changed it last, and when.

Example: someone makes a storage account at 18:04 UTC. A few minutes later it carries:

| Tag | Example value |
|---|---|
| `CreatedBy` | `ana@contoso.com` |
| `CreatedOn` | `2026-12-22T18:04:00Z` |
| `LastModifiedBy` | `Ana Diaz` |
| `LastModifiedOn` | `2026-12-22T18:04:07Z` |

[![Deploy to Azure](https://aka.ms/deploytoazurebutton)](https://portal.azure.com/#create/Microsoft.Template/uri/https%3A%2F%2Fraw.githubusercontent.com%2Fvyente-ruffin%2FAzureAutoTagger%2Fmain%2Fazuredeploy.json)

## Who

Anyone who runs an Azure subscription and wants to see who made what.

## What

One template and one zip of code. Deploy them once per subscription. From then on, new and changed resources in that subscription get the four tags.

## Why

Azure does not write the maker's name on a resource. With these tags, the answer is on the resource itself.

## Where

- Code: this repo.
- In Azure: one resource group (`rg-autotagger` unless you pick another name) in the subscription you deploy to.

## How

1. You deploy the template: with the button above, or with one command.
2. Azure Event Grid tells the tagger about every successful change in the subscription.
3. The `AutoTagger` function writes `LastModifiedBy` and `LastModifiedOn`.
4. Every 5 minutes the `CreatedTagger` function asks Azure which resources were made, and writes `CreatedBy` and `CreatedOn` on the ones that lack them.

## Diagram

![How a resource gets its tags](images/autotagger-architecture.png)

Icons: [Azure architecture icons](https://learn.microsoft.com/azure/architecture/icons/). Editable source: [images/autotagger-architecture.svg](images/autotagger-architecture.svg). The facts as text: [images/autotagger-architecture.mmd](images/autotagger-architecture.mmd).

---

## Tutorial: your first deploy

You need the Azure CLI, signed in (`az login`), on the subscription you want.

1. **Check the subscription.** Run the three checks in [What the subscription needs first](#what-the-subscription-needs-first).
2. **Deploy.**

   ```bash
   az deployment sub create --name autotagger --location centralus --template-uri https://raw.githubusercontent.com/vyente-ruffin/AzureAutoTagger/main/azuredeploy.json
   ```

3. **Wait 10 minutes.** The tagger's new permissions can take that long to start working.
4. **Make something.** Example: a storage account in any resource group.
5. **Look at its tags** after a few minutes (allow 15):

   ```bash
   az resource show --ids <the resource's ID> --query tags
   ```

   You should see the four tags from the table at the top.

Want this done for you with a PASS or FAIL at the end? See [Prove it works](#prove-it-works).

## How-to guides

### Deploy with the button

1. Click **Deploy to Azure** at the top of this page.
2. Pick the subscription and a region.
3. Leave the other boxes as they are. Click **Review + create**, then **Create**.

### Deploy from the command line

From the link (nothing to download):

```bash
az deployment sub create --name autotagger --location centralus --template-uri https://raw.githubusercontent.com/vyente-ruffin/AzureAutoTagger/main/azuredeploy.json
```

From a copy of this repo on your machine:

```bash
az deployment sub create --name autotagger --location centralus --template-file azuredeploy.json
```

To pick your own resource group name, add `--parameters resourceGroupName=rg-my-tagger`. Use a group that holds only the tagger: the deploy sets that group's tags, and the uninstall script deletes the whole group.

Running the same deploy again is safe. It changes nothing that is already right.

### Prove it works

This script deploys the tagger into a new resource group, makes two test storage accounts, checks every tag, deploys a second time, and removes everything it made. It refuses to start if the group it would use already exists, or if the subscription already has a tagger. It prints PASS or FAIL for each check. It takes 40 to 60 minutes. It needs PowerShell 7.4 or newer and the Azure CLI.

```bash
pwsh ./scripts/prove.ps1 -Location centralus
```

If a check fails, nothing is removed, so you can look.

### See what the tagger did

In the Azure portal: open the function app, then **Application Insights**, then **Logs**, and run:

```kusto
traces
| where timestamp > ago(1h)
| where message has "AutoTagger" or message has "CreatedTagger"
| project timestamp, message
| order by timestamp desc
```

Example line: `AutoTagger: tagged. LastModifiedBy=Ana Diaz LastModifiedOn=2026-12-22T18:04:07Z ...`

### Remove it

```bash
pwsh ./scripts/uninstall.ps1 -ResourceGroupName rg-autotagger
```

This removes the tagger's five role assignments and its resource group. Tags already written on your resources stay.

- The script stops if the group is not the tagger's. If the group holds anything else, it lists it and asks first.
- If you deleted the group by hand instead, the tagger's two role assignments on the subscription stay behind. They show as "Identity not found" under **Access control (IAM)** on the subscription. Remove them there.

### Change what gets tagged

1. Edit the lists at the top of [src/Modules/TagRules/TagRules.psm1](src/Modules/TagRules/TagRules.psm1). Example: add a resource type to `IncludedTypes`.
2. If you changed the list of skipped operations, make the same change to `skippedOperations` in [azuredeploy.json](azuredeploy.json).
3. Run the tests, rebuild the zip, and run the checks:

   ```bash
   pwsh ./scripts/run-tests.ps1
   ```

   ```bash
   pwsh ./scripts/build-package.ps1
   ```

   ```bash
   pwsh ./scripts/check-package.ps1
   ```

   ```bash
   pwsh ./scripts/check-template.ps1
   ```

4. Open a pull request. GitHub runs the tests and the two checks. Red means do not merge.
5. After the merge, deploy again the same way you did the first time.

### Use your own copy of this repo

The button and the code link point at `vyente-ruffin/AzureAutoTagger`, branch `main`. In your own copy:

- Change the button link in this file to your repo.
- Change `fallbackPackageUri` in `azuredeploy.json` to your repo.

When you deploy from a link (`--template-uri` or the button), the template uses the zip that sits next to it, so the first change is enough for that route.

---

## Reference

### The four tags

| Tag | What it holds | Where it comes from | Written |
|---|---|---|---|
| `CreatedBy` | Who made the resource. A person: their sign-in name (email). An app: `App ID <id>`. | Azure's change record for the resource | Once. Never replaced. |
| `CreatedOn` | When it was made, in UTC. Example: `2026-12-22T18:04:00Z` | Azure's change record | Once. Never replaced. |
| `LastModifiedBy` | Who changed it last. A person: their name, or their email if the event has no name. An app: `App ID <id>`. | The Event Grid event | On every change |
| `LastModifiedOn` | When that change happened, in UTC | The Event Grid event's own time | On every change |

### Rules

- Tags you already have are kept. Example: a resource with `keep=me` still has `keep=me` after the tagger runs.
- Only the [resource types below](#resource-types-that-get-tags) get tags. Resource groups themselves do not.
- Whoever made the change is named, however they got their access. Example: a person whose access comes through a group is named the same as a person with their own role.
- The tagger's own tag writes do not count as a change.
- Machine noise is skipped. Example: a backup job or a patch run does not change `LastModifiedBy`. The full list is `SkippedOperations` in [TagRules.psm1](src/Modules/TagRules/TagRules.psm1).
- If two events arrive out of order, the newer one wins. `LastModifiedOn` never goes back.
- If Azure's record does not name who made a resource, `CreatedOn` is written and `CreatedBy` is left off. The tagger never guesses.
- If a resource is at its tag limit (50, or 15 for an Automation account), the tagger writes nothing on it and logs a warning.
- If a tag write fails, the run shows as failed in the logs. Event Grid tries a failed event again for up to 60 minutes.

### Resource types that get tags

| | | |
|---|---|---|
| Virtual machines | Virtual machine scale sets | Storage accounts |
| SQL servers | SQL databases (not `master`) | Key vaults |
| Virtual networks | Network security groups | Public IP addresses |
| Load balancers | Application gateways | Traffic Manager profiles |
| Web and function apps | App Service plans | Kubernetes clusters (AKS) |
| Log Analytics workspaces | Cosmos DB accounts | App Configuration stores |
| Event Hubs namespaces | Service Bus namespaces | Relay namespaces |
| Redis caches | Search services | SignalR services |
| Data factories | Logic apps | Machine Learning workspaces |
| Application Insights | Automation accounts | Recovery Services vaults |

The exact type names are `IncludedTypes` in [TagRules.psm1](src/Modules/TagRules/TagRules.psm1). A SQL server's `master` database is left out because Azure allows no tags on it.

### What the subscription needs first

1. **Rights to make resources and to assign roles.** Example: Owner, or Contributor plus Role Based Access Control Administrator.
2. **No Event Grid system topic for the subscription yet.** Azure allows one per subscription. This must print nothing:

   ```bash
   az eventgrid system-topic list --query "[?topicType=='Microsoft.Resources.Subscriptions'].{name:name, group:resourceGroup}" -o table
   ```

3. **A region that has Flex Consumption.** This lists them:

   ```bash
   az functionapp list-flexconsumption-locations --query "sort_by(@, &name)[].name" -o tsv
   ```

Two more things that are fine in most subscriptions:

- **Resource providers.** Azure registers the providers named in the template during the deploy, as long as you hold Contributor or Owner. `Microsoft.ResourceGraph` is not in the template, because the tagger only asks it questions. So check that this prints `Registered`:

  ```bash
  az provider show --namespace Microsoft.ResourceGraph --query registrationState -o tsv
  ```

  If it does not: `az provider register --namespace Microsoft.ResourceGraph`.
- **Storage that the app can reach.** Some company subscriptions have a policy that turns off public network access on every storage account. There, the function app cannot reach its own storage and the deploy fails at the code step with a 403 error. This build does not add a private network. Ask for an exception for the tagger's resource group, or use another subscription.

### What the deploy makes

Everything sits in the tagger's resource group. `<id>` is a short code made from the subscription and the group name.

| What | Name | What it is for |
|---|---|---|
| Resource group | `rg-autotagger` | Holds everything below |
| Managed identity | `id-autotagger-<id>` | The tagger's sign-in. No passwords or keys. |
| Role on the subscription: Reader | | Lets the tagger read Azure's change records |
| Role on the subscription: Tag Contributor | | Lets the tagger write tags, and nothing else |
| Storage account | `sttag<id>` | Holds the code zip and the app's own state. Keys are turned off. |
| 3 roles on that storage account | | Let the app use its storage as the identity |
| Log Analytics workspace | `log-autotagger-<id>` | Keeps the logs for 30 days |
| Application Insights | `appi-autotagger-<id>` | Where you read the logs |
| Flex Consumption plan | `plan-autotagger-<id>` | Runs only when there is work |
| Function app | `func-autotagger-<id>` | Runs `AutoTagger` and `CreatedTagger` on PowerShell 7.6 |
| Event Grid system topic | `evgt-autotagger-<id>` | Hears every successful change in the subscription |
| Event subscription | `evgs-autotagger` | Sends those changes to `AutoTagger` |

### Template settings

| Setting | Default | What it does |
|---|---|---|
| `resourceGroupName` | `rg-autotagger` | A resource group for the tagger and nothing else. Made if missing. |
| `location` | The deploy's region | Region for everything. Must have Flex Consumption. |
| `packageUri` | empty | Link to the code zip. Empty means: the zip next to the template, or the one on `main` when you deploy from a local file. |

### Files in this repo

| File | What it is |
|---|---|
| [azuredeploy.json](azuredeploy.json) | The one template |
| [released-package.zip](released-package.zip) | The code the template puts in the function app: `src/` plus the Azure PowerShell modules |
| [src/Modules/TagRules/TagRules.psm1](src/Modules/TagRules/TagRules.psm1) | All the tagging rules |
| [src/AutoTagger/](src/AutoTagger/) | The function that runs on each change |
| [src/CreatedTagger/](src/CreatedTagger/) | The function that runs every 5 minutes |
| [tests/](tests/) | Tests for the rules. They use a pretend Azure, so they need no sign-in. |
| [scripts/run-tests.ps1](scripts/run-tests.ps1) | Runs the tests |
| [scripts/build-package.ps1](scripts/build-package.ps1) | Builds the zip |
| [scripts/check-package.ps1](scripts/check-package.ps1) | Fails if the zip and `src/` differ |
| [scripts/check-template.ps1](scripts/check-template.ps1) | Fails if the template and the code disagree |
| [scripts/prove.ps1](scripts/prove.ps1) | Deploys, checks every tag in real Azure, removes |
| [scripts/uninstall.ps1](scripts/uninstall.ps1) | Removes the tagger |
| [.github/workflows/checks.yml](.github/workflows/checks.yml) | Runs the tests and checks on every pull request |
| [ledger.md](ledger.md) | Every change to this project, and why |

---

## Explanation

### Why two functions

An event says who changed a resource. It does not say whether that change made the resource. Azure's change records do: each one is marked Create, Update or Delete. So the creator comes from the change records, on a 5-minute timer, and the last change comes from the event.

### Why wait 10 minutes after a deploy

A new role assignment can take up to 10 minutes to work. Events that arrive before then fail, and Event Grid tries them again for up to 60 minutes.

### Why the Azure modules ride inside the zip

On Flex Consumption the app does not download PowerShell modules for you. So the three it needs are packed into the zip, at fixed versions listed in [scripts/modules.psd1](scripts/modules.psd1).

### Why `CreatedBy` and `LastModifiedBy` can look different for the same person

`CreatedBy` comes from the change record, which holds the sign-in name (email). `LastModifiedBy` comes from the event, which usually holds the display name. Example: `ana@contoso.com` and `Ana Diaz`.

### Limits

- `CreatedTagger` looks back 24 hours. A resource made more than 24 hours before the tagger's first run gets `LastModifiedBy` and `LastModifiedOn` at its next change, but no `Created` tags.
- One copy per subscription, because Azure allows one Event Grid system topic per subscription.
- Times are kept to the second. If two people change one resource in the same second, either one may be the one recorded.
- A resource that refuses tag writes (example: one with a read-only lock) makes the 5-minute run show as failed until the resource is 24 hours old. Other resources are still tagged.
- No private network. See [What the subscription needs first](#what-the-subscription-needs-first).

## Sources (Microsoft Learn)

| Choice | Source |
|---|---|
| Subscription events, and what an event holds | [Azure subscription as an Event Grid source](https://learn.microsoft.com/azure/event-grid/event-schema-subscriptions) |
| One system topic per source | [System topics in Event Grid](https://learn.microsoft.com/azure/event-grid/system-topics) |
| Leaving events out with filters, and the 25-value limit | [Event filtering](https://learn.microsoft.com/azure/event-grid/event-filtering) |
| Retries of failed events | [Event Grid delivery and retry](https://learn.microsoft.com/azure/event-grid/delivery-and-retry) |
| Change records with Create, Update, Delete and who did it | [Get resource changes](https://learn.microsoft.com/azure/governance/resource-graph/changes/get-resource-changes) |
| Reading more than 1,000 records | [Working with large data sets in Resource Graph](https://learn.microsoft.com/azure/governance/resource-graph/concepts/work-with-data) |
| The hosting plan | [Flex Consumption plan](https://learn.microsoft.com/azure/azure-functions/flex-consumption-plan) |
| Regions with Flex Consumption | [View currently supported regions](https://learn.microsoft.com/azure/azure-functions/flex-consumption-how-to#view-currently-supported-regions) |
| The function app in a template, and the code zip | [Automate resource deployment for Azure Functions](https://learn.microsoft.com/azure/azure-functions/functions-infrastructure-as-code) |
| Zip layout | [Zip deployment for Azure Functions](https://learn.microsoft.com/azure/azure-functions/deployment-zip-push) |
| PowerShell functions and their modules | [PowerShell developer guide](https://learn.microsoft.com/azure/azure-functions/functions-reference-powershell) |
| The 5-minute timer | [Timer trigger](https://learn.microsoft.com/azure/azure-functions/functions-bindings-timer) |
| Storage without keys | [Connecting to host storage with an identity](https://learn.microsoft.com/azure/azure-functions/functions-reference#connecting-to-host-storage-with-an-identity) |
| Storage behind a private network | [Restrict your storage account to a virtual network](https://learn.microsoft.com/azure/azure-functions/configure-networking-how-to#restrict-your-storage-account-to-a-virtual-network) |
| A template that deploys to a subscription | [Subscription deployments](https://learn.microsoft.com/azure/azure-resource-manager/templates/deploy-to-subscription) |
| The button | [Deploy to Azure button](https://learn.microsoft.com/azure/azure-resource-manager/templates/deploy-to-azure-button) |
| Which resource providers a deploy registers for you | [Azure resource providers and types](https://learn.microsoft.com/azure/azure-resource-manager/management/resource-providers-and-types#register-resource-provider) |
| Role assignment names built from scope, identity and role | [Troubleshoot Azure RBAC: Azure role assignments](https://learn.microsoft.com/azure/role-based-access-control/troubleshooting#azure-role-assignments) |
| Role assignments stay behind when an identity is deleted | [Managed identity best practices: maintenance](https://learn.microsoft.com/entra/identity/managed-identities-azure-resources/managed-identity-best-practice-recommendations#maintenance) |
| The `master` database cannot hold tags | [Tag support: Microsoft.Sql](https://learn.microsoft.com/azure/azure-resource-manager/management/tag-support#microsoftsql) |
| Role assignments in a template | [Assign Azure roles using templates](https://learn.microsoft.com/azure/role-based-access-control/role-assignments-template) |
| The 10-minute wait | [Troubleshoot Azure RBAC](https://learn.microsoft.com/azure/role-based-access-control/troubleshooting) |
| Tag limits | [Tag limitations](https://learn.microsoft.com/azure/azure-resource-manager/management/tag-resources#limitations) |

Ledger: [ledger.md](ledger.md)
