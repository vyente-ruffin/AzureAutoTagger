# AutoTagger: the function that runs on every "resource changed" event.
# Expected values come from the PASS list in ledger.md, not from the code.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-TagRules
}

Describe 'AutoTagger (runs on a "resource changed" event)' {
    BeforeEach {
        Reset-FakeAzure
        Install-FakeAzure
    }

    Context 'When a person changes a storage account' {
        It 'I should see who changed it and when, in UTC' {
            Send-TestEvent (New-TestEvent -Name 'Pat Example' -EventTime '2026-12-22T18:04:07.6117357Z')

            $tags = Get-FakeTags $StorageId
            $tags['LastModifiedBy'] | Should -Be 'Pat Example'
            $tags['LastModifiedOn'] | Should -Be '2026-12-22T18:04:07Z'
        }

        It 'I should see the time in UTC when the event gives another time zone' {
            Send-TestEvent (New-TestEvent -EventTime '2026-12-22T10:04:07-08:00')

            (Get-FakeTags $StorageId)['LastModifiedOn'] | Should -Be '2026-12-22T18:04:07Z'
        }

        It 'I should see the same time when the event time arrives as a date, not as text' {
            $asDate = [datetime]::new(2026, 12, 22, 18, 4, 7, [DateTimeKind]::Utc)
            Send-TestEvent (New-TestEvent -EventTime $asDate)

            (Get-FakeTags $StorageId)['LastModifiedOn'] | Should -Be '2026-12-22T18:04:07Z'
        }

        It 'I should still see every tag that was already there' {
            Set-FakeTags $StorageId @{ keep = 'me'; CreatedBy = 'someone@example.com' }

            Send-TestEvent (New-TestEvent)

            $tags = Get-FakeTags $StorageId
            $tags['keep'] | Should -Be 'me'
            $tags['CreatedBy'] | Should -Be 'someone@example.com'
            $tags.Count | Should -Be 4
        }

        It 'I should not see any Created tag from this function' {
            Send-TestEvent (New-TestEvent)

            $tags = Get-FakeTags $StorageId
            $tags.ContainsKey('CreatedBy') | Should -BeFalse
            $tags.ContainsKey('CreatedOn') | Should -BeFalse
        }

        It 'the tagger should sign in as its own managed identity' {
            Send-TestEvent (New-TestEvent)

            $FakeAzure.SignIns.Count | Should -Be 1
            $FakeAzure.SignIns[0].Identity | Should -BeTrue
            $FakeAzure.SignIns[0].AccountId | Should -Be 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
        }
    }

    Context 'Who is named (name first, then email, then app ID)' {
        It 'I should see <Expected> when the event has <Case>' -ForEach @(
            @{ Case = 'a name, an email and an app ID'; Name = 'Pat Example'; Email = 'pat@example.com'; AppId = '0f1e2d3c-4b5a-6978-8695-a4b3c2d1e0f9'; Expected = 'Pat Example' }
            @{ Case = 'an email and an app ID'; Name = ''; Email = 'pat@example.com'; AppId = '0f1e2d3c-4b5a-6978-8695-a4b3c2d1e0f9'; Expected = 'pat@example.com' }
            @{ Case = 'only an app ID'; Name = ''; Email = ''; AppId = '0f1e2d3c-4b5a-6978-8695-a4b3c2d1e0f9'; Expected = 'App ID 0f1e2d3c-4b5a-6978-8695-a4b3c2d1e0f9' }
            @{ Case = 'only an app ID in capitals'; Name = ''; Email = ''; AppId = '0F1E2D3C-4B5A-6978-8695-A4B3C2D1E0F9'; Expected = 'App ID 0f1e2d3c-4b5a-6978-8695-a4b3c2d1e0f9' }
        ) {
            Send-TestEvent (New-TestEvent -Name $Name -Email $Email -AppId $AppId)

            (Get-FakeTags $StorageId)['LastModifiedBy'] | Should -Be $Expected
        }
    }

    Context 'PASS check 5: when the same event arrives twice' {
        It 'I should see the same tags after the second one' {
            $sameEvent = New-TestEvent -EventTime '2026-12-22T18:04:07.6117357Z'

            Send-TestEvent $sameEvent
            $first = (Get-FakeTags $StorageId).Clone()
            Send-TestEvent $sameEvent
            $second = Get-FakeTags $StorageId

            $second['LastModifiedBy'] | Should -Be $first['LastModifiedBy']
            $second['LastModifiedOn'] | Should -Be $first['LastModifiedOn']
            $second['LastModifiedOn'] | Should -Be '2026-12-22T18:04:07Z'
            $second.Count | Should -Be 2
        }

        It 'I should see one tag write, not two' {
            $sameEvent = New-TestEvent -EventTime '2026-12-22T18:04:07.6117357Z'

            Send-TestEvent $sameEvent
            Send-TestEvent $sameEvent

            $FakeAzure.Writes.Count | Should -Be 1
        }
    }

    Context 'PASS check 6: when an older event arrives after a newer one' {
        It 'I should still see the newer change' {
            Send-TestEvent (New-TestEvent -Name 'Newer Person' -EventTime '2026-12-22T18:10:00Z')
            Send-TestEvent (New-TestEvent -Name 'Older Person' -EventTime '2026-12-22T18:04:07Z')

            $tags = Get-FakeTags $StorageId
            $tags['LastModifiedBy'] | Should -Be 'Newer Person'
            $tags['LastModifiedOn'] | Should -Be '2026-12-22T18:10:00Z'
        }

        It 'I should see a newer event replace an older one' {
            Send-TestEvent (New-TestEvent -Name 'Older Person' -EventTime '2026-12-22T18:04:07Z')
            Send-TestEvent (New-TestEvent -Name 'Newer Person' -EventTime '2026-12-22T18:10:00Z')

            $tags = Get-FakeTags $StorageId
            $tags['LastModifiedBy'] | Should -Be 'Newer Person'
            $tags['LastModifiedOn'] | Should -Be '2026-12-22T18:10:00Z'
        }
    }

    Context 'PASS check 8: when the event does not say what kind of caller it was' {
        It 'I should still see the tags' {
            Send-TestEvent (New-TestEvent -CallerType '')

            (Get-FakeTags $StorageId)['LastModifiedBy'] | Should -Be 'Pat Example'
        }

        # "principalType" describes the role assignment that allowed the change, not the caller.
        # A person whose access comes through a group shows up as 'Group'.
        It 'I should see the tags when the access came through a <_>' -ForEach @('User', 'ServicePrincipal', 'ManagedIdentity', 'Group') {
            Send-TestEvent (New-TestEvent -CallerType $_)

            (Get-FakeTags $StorageId)['LastModifiedBy'] | Should -Be 'Pat Example'
        }
    }

    Context 'PASS check 9: when the event has no name, no email and no app ID' {
        It 'I should see no tags, and a log line that says why' {
            $log = Send-TestEvent (New-TestEvent -Name '' -Email '' -AppId '')

            (Get-FakeTags $StorageId).Count | Should -Be 0
            $FakeAzure.Writes.Count | Should -Be 0
            $log | Should -Match 'no tags written, the event has no name, email or app ID'
        }
    }

    Context 'PASS check 10: when the resource type is not on the list' {
        It 'I should see nothing tagged and nothing failed for <_>' -ForEach @(
            '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-demo/providers/Microsoft.Storage/storageAccounts/stdemo001/blobServices/default/containers/photos'
            '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-demo/providers/Microsoft.Resources/deployments/main'
            '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-demo/providers/Microsoft.Network/routeTables/rt1'
            '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-demo'
        ) {
            { Send-TestEvent (New-TestEvent -ResourceId $_ -Operation 'Microsoft.Example/things/write') } | Should -Not -Throw

            $FakeAzure.Writes.Count | Should -Be 0
            $FakeAzure.Reads.Count | Should -Be 0
        }

        It 'I should see tags on a listed type that sits under another resource' {
            $database = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-demo/providers/Microsoft.Sql/servers/sql1/databases/db1'

            Send-TestEvent (New-TestEvent -ResourceId $database -Operation 'Microsoft.Sql/servers/databases/write')

            (Get-FakeTags $database)['LastModifiedBy'] | Should -Be 'Pat Example'
        }
    }

    Context 'When the resource is a SQL server''s master database (Azure allows no tags on it)' {
        It 'I should see nothing tagged and nothing failed' {
            $master = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-demo/providers/Microsoft.Sql/servers/sql1/databases/master'

            { Send-TestEvent (New-TestEvent -ResourceId $master -Operation 'Microsoft.Sql/servers/databases/write') } | Should -Not -Throw

            $FakeAzure.Writes.Count | Should -Be 0
            $FakeAzure.Reads.Count | Should -Be 0
        }
    }

    Context 'When the resource already has a tag named Keys or Count' {
        It 'I should still see an older event lose to the newer change' {
            Set-FakeTags $StorageId @{ Keys = 'x'; LastModifiedBy = 'Newer Person'; LastModifiedOn = '2027-01-01T00:00:00Z' }

            Send-TestEvent (New-TestEvent -Name 'Older Person' -EventTime '2026-12-22T18:04:07Z')

            $tags = Get-FakeTags $StorageId
            $tags['LastModifiedBy'] | Should -Be 'Newer Person'
            $tags['LastModifiedOn'] | Should -Be '2027-01-01T00:00:00Z'
            $tags['Keys'] | Should -Be 'x'
        }

        It 'I should still see the tags when a tag is named <_>' -ForEach @('Count', 'count', 'Keys', 'Values') {
            Set-FakeTags $StorageId @{ $_ = '7' }

            Send-TestEvent (New-TestEvent)

            $tags = Get-FakeTags $StorageId
            $tags['LastModifiedBy'] | Should -Be 'Pat Example'
            $tags[$_] | Should -Be '7'
        }
    }

    Context 'When the operation is on the skip list' {
        It 'I should see nothing tagged for <_>' -ForEach @(
            'Microsoft.Resources/tags/write'
            'Microsoft.Compute/virtualMachines/extensions/write'
            'Microsoft.RecoveryServices/backup/write'
            'Microsoft.RecoveryServices/backup/anything/else'
            'microsoft.policyinsights/policystates/write'
        ) {
            Send-TestEvent (New-TestEvent -Operation $_)

            $FakeAzure.Writes.Count | Should -Be 0
            $FakeAzure.Reads.Count | Should -Be 0
        }
    }

    Context 'PASS check 11: when Azure refuses the tag write' {
        It 'the run should show as failed' {
            $FakeAzure.FailWritesFor = @($StorageId.ToLowerInvariant())

            { Send-TestEvent (New-TestEvent) } | Should -Throw '*does not have authorization*'
        }

        It 'the run should show as failed when sign-in fails' {
            $FakeAzure.SignInFails = $true

            { Send-TestEvent (New-TestEvent) } | Should -Throw '*authentication unavailable*'
            $FakeAzure.Writes.Count | Should -Be 0
        }
    }

    Context 'PASS check 12: when the resource is at its tag limit' {
        It 'I should see it logged and skipped, and the run should not fail (limit <Limit>)' -ForEach @(
            @{ Limit = 50; ResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-demo/providers/Microsoft.Storage/storageAccounts/stfull' }
            @{ Limit = 15; ResourceId = '/subscriptions/00000000-0000-0000-0000-000000000001/resourceGroups/rg-demo/providers/Microsoft.Automation/automationAccounts/aafull' }
        ) {
            $full = @{}
            1..$Limit | ForEach-Object { $full["tag$_"] = 'x' }
            Set-FakeTags $ResourceId $full

            $log = $null
            { $script:log = Send-TestEvent (New-TestEvent -ResourceId $ResourceId) } | Should -Not -Throw

            $FakeAzure.Writes.Count | Should -Be 0
            (Get-FakeTags $ResourceId).Count | Should -Be $Limit
            $script:log | Should -Match 'no tags written, the resource is at its tag limit'
        }

        It 'I should see the tags updated when they are already among the 50' {
            $full = @{ LastModifiedBy = 'Old Person'; LastModifiedOn = '2026-12-01T00:00:00Z' }
            1..48 | ForEach-Object { $full["tag$_"] = 'x' }
            Set-FakeTags $StorageId $full

            Send-TestEvent (New-TestEvent)

            $tags = Get-FakeTags $StorageId
            $tags['LastModifiedBy'] | Should -Be 'Pat Example'
            $tags.Count | Should -Be 50
        }
    }

    Context 'When the resource was deleted before the tagger got to it' {
        It 'I should see it logged and skipped, and the run should not fail' {
            $FakeAzure.Missing = @($StorageId.ToLowerInvariant())

            $log = $null
            { $script:log = Send-TestEvent (New-TestEvent) } | Should -Not -Throw

            $FakeAzure.Writes.Count | Should -Be 0
            $script:log | Should -Match 'the resource no longer exists'
        }
    }
}
