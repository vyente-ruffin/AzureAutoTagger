# CreatedTagger: the function that runs every five minutes.
# Expected values come from the PASS list in ledger.md, not from the code.

BeforeAll {
    . (Join-Path $PSScriptRoot 'TestHelpers.ps1')
    Import-TagRules
    $script:VaultId = "/subscriptions/$Subscription/resourceGroups/rg-demo/providers/Microsoft.KeyVault/vaults/kvdemo001"
    $script:SiteId = "/subscriptions/$Subscription/resourceGroups/rg-demo/providers/Microsoft.Web/sites/appdemo001"
}

Describe 'CreatedTagger (runs every five minutes)' {
    BeforeEach {
        Reset-FakeAzure
        Install-FakeAzure
    }

    Context 'When Azure has a "Create" record for a resource' {
        It 'I should see the person who made it and when, in UTC' {
            $FakeAzure.GraphPages = @(, @(New-ChangeRecord -ChangedBy 'pat@example.com' -ChangeTime '2026-12-22T17:30:15.123Z'))

            Start-TestTimer

            $tags = Get-FakeTags $StorageId
            $tags['CreatedBy'] | Should -Be 'pat@example.com'
            $tags['CreatedOn'] | Should -Be '2026-12-22T17:30:15Z'
        }

        It 'I should see "App ID" and the ID when an app made it' {
            $FakeAzure.GraphPages = @(, @(New-ChangeRecord -ChangedBy '0F1E2D3C-4B5A-6978-8695-A4B3C2D1E0F9'))

            Start-TestTimer

            (Get-FakeTags $StorageId)['CreatedBy'] | Should -Be 'App ID 0f1e2d3c-4b5a-6978-8695-a4b3c2d1e0f9'
        }

        It 'I should see the same time when the record time arrives as a date, not as text' {
            $asDate = [datetime]::new(2026, 12, 22, 17, 30, 15, [DateTimeKind]::Utc)
            $FakeAzure.GraphPages = @(, @(New-ChangeRecord -ChangeTime $asDate))

            Start-TestTimer

            (Get-FakeTags $StorageId)['CreatedOn'] | Should -Be '2026-12-22T17:30:15Z'
        }

        It 'I should still see every tag that was already there' {
            Set-FakeTags $StorageId @{ keep = 'me'; LastModifiedBy = 'Pat Example' }
            $FakeAzure.GraphPages = @(, @(New-ChangeRecord))

            Start-TestTimer

            $tags = Get-FakeTags $StorageId
            $tags['keep'] | Should -Be 'me'
            $tags['LastModifiedBy'] | Should -Be 'Pat Example'
            $tags.Count | Should -Be 4
        }

        It 'I should see the same tags after a second run' {
            $FakeAzure.GraphPages = @(, @(New-ChangeRecord))

            Start-TestTimer
            Start-TestTimer

            $tags = Get-FakeTags $StorageId
            $tags['CreatedBy'] | Should -Be 'pat@example.com'
            $tags['CreatedOn'] | Should -Be '2026-12-22T17:30:15Z'
            $FakeAzure.Writes.Count | Should -Be 1
        }
    }

    Context 'PASS check 7: when Azure does not say who made it' {
        It 'I should see no Created tags when there is no "Create" record' {
            $FakeAzure.GraphPages = @()

            { Start-TestTimer } | Should -Not -Throw

            (Get-FakeTags $StorageId).Count | Should -Be 0
            $FakeAzure.Writes.Count | Should -Be 0
        }

        It 'I should see no creator when the record says <_>' -ForEach @('Unspecified', 'System', '') {
            $FakeAzure.GraphPages = @(, @(New-ChangeRecord -ChangedBy $_ -ChangeTime '2026-12-22T17:30:15.123Z'))

            Start-TestTimer

            $tags = Get-FakeTags $StorageId
            $tags.ContainsKey('CreatedBy') | Should -BeFalse
            $tags['CreatedOn'] | Should -Be '2026-12-22T17:30:15Z'
        }
    }

    Context 'When the resource already has Created tags' {
        It 'I should see them left exactly as they were' {
            Set-FakeTags $StorageId @{ CreatedBy = 'first@example.com'; CreatedOn = '2026-01-01T00:00:00Z' }
            $FakeAzure.GraphPages = @(, @(New-ChangeRecord -ChangedBy 'pat@example.com'))

            Start-TestTimer

            $tags = Get-FakeTags $StorageId
            $tags['CreatedBy'] | Should -Be 'first@example.com'
            $tags['CreatedOn'] | Should -Be '2026-01-01T00:00:00Z'
            $FakeAzure.Writes.Count | Should -Be 0
        }

        It 'I should see only the missing one added' {
            Set-FakeTags $StorageId @{ createdby = 'first@example.com' }
            $FakeAzure.GraphPages = @(, @(New-ChangeRecord -ChangedBy 'pat@example.com' -ChangeTime '2026-12-22T17:30:15.123Z'))

            Start-TestTimer

            $tags = Get-FakeTags $StorageId
            $tags['CreatedBy'] | Should -Be 'first@example.com'
            $tags['CreatedOn'] | Should -Be '2026-12-22T17:30:15Z'
            $tags.Count | Should -Be 2
        }
    }

    Context 'When there are more records than fit on one page' {
        It 'I should see every page tagged' {
            $FakeAzure.GraphPages = @(
                , @(New-ChangeRecord -ResourceId $StorageId)
                , @(New-ChangeRecord -ResourceId $VaultId -ChangedBy 'lee@example.com')
                , @(New-ChangeRecord -ResourceId $SiteId -ChangedBy 'sam@example.com')
            )

            Start-TestTimer

            (Get-FakeTags $StorageId)['CreatedBy'] | Should -Be 'pat@example.com'
            (Get-FakeTags $VaultId)['CreatedBy'] | Should -Be 'lee@example.com'
            (Get-FakeTags $SiteId)['CreatedBy'] | Should -Be 'sam@example.com'
            $FakeAzure.GraphCalls.Count | Should -Be 3
        }
    }

    Context 'What it asks Azure for' {
        It 'it should ask only for "Create" records from the last 24 hours, in its own subscription' {
            Start-TestTimer

            $call = $FakeAzure.GraphCalls[0]
            $call.Subscription | Should -Be '00000000-0000-0000-0000-000000000001'
            $call.Query | Should -Match "changeType == 'Create'"
            $call.Query | Should -Match 'ago\(24h\)'
        }

        It 'it should ask for all 30 listed resource types and not for resource groups' {
            Start-TestTimer

            $query = $FakeAzure.GraphCalls[0].Query
            $types = (Get-TagRules).IncludedTypes
            $types.Count | Should -Be 30
            foreach ($type in $types) { $query | Should -Match ([regex]::Escape("'$($type.ToLowerInvariant())'")) }
            $query | Should -Not -Match 'resourcegroups'''
        }

        It 'it should ask for the newest "Create" record per resource, only where a Created tag is missing, with the id column paging needs' {
            Start-TestTimer

            $query = $FakeAzure.GraphCalls[0].Query
            $query | Should -Match 'summarize arg_max\(changeTime, id,'
            $query | Should -Match 'where not\(hasCreatedOn\) or \(creatorKnown and not\(hasCreatedBy\)\)'
            $query | Should -Match '\| project id, targetResourceId,'
            $query | Should -Match "endswith '/databases/master'"
        }

        It 'the tagger should sign in as its own managed identity' {
            Start-TestTimer

            $FakeAzure.SignIns.Count | Should -Be 1
            $FakeAzure.SignIns[0].Identity | Should -BeTrue
            $FakeAzure.SignIns[0].AccountId | Should -Be 'aaaaaaaa-bbbb-cccc-dddd-eeeeeeeeeeee'
        }
    }

    Context 'When the resource already has a tag named Keys or Count' {
        It 'I should see the first CreatedBy kept' {
            Set-FakeTags $StorageId @{ Keys = 'x'; CreatedBy = 'first@example.com' }
            $FakeAzure.GraphPages = @(, @(New-ChangeRecord -ResourceId $StorageId -ChangedBy 'pat@example.com'))

            Start-TestTimer

            $tags = Get-FakeTags $StorageId
            $tags['CreatedBy'] | Should -Be 'first@example.com'
            $tags['CreatedOn'] | Should -Be '2026-12-22T17:30:15Z'
        }

        It 'I should still see the Created tags when a tag is named Count' {
            Set-FakeTags $StorageId @{ Count = '7' }
            $FakeAzure.GraphPages = @(, @(New-ChangeRecord -ResourceId $StorageId))

            Start-TestTimer

            (Get-FakeTags $StorageId)['CreatedBy'] | Should -Be 'pat@example.com'
        }
    }

    Context 'When a change record is for a SQL server''s master database (Azure allows no tags on it)' {
        It 'I should see nothing tagged and the run should not fail' {
            $master = "/subscriptions/$Subscription/resourceGroups/rg-demo/providers/Microsoft.Sql/servers/sql1/databases/master"
            $FakeAzure.FailWritesFor = @($master.ToLowerInvariant())
            $FakeAzure.GraphPages = @(, @(New-ChangeRecord -ResourceId $master))

            { Start-TestTimer } | Should -Not -Throw

            $FakeAzure.Writes.Count | Should -Be 0
        }
    }

    Context 'PASS check 11: when Azure refuses one tag write' {
        It 'I should see the other resources tagged, and the run should show as failed' {
            $FakeAzure.FailWritesFor = @($VaultId.ToLowerInvariant())
            $FakeAzure.GraphPages = @(, @(
                    (New-ChangeRecord -ResourceId $StorageId)
                    (New-ChangeRecord -ResourceId $VaultId)
                    (New-ChangeRecord -ResourceId $SiteId)
                ))

            { Start-TestTimer } | Should -Throw '*1 tag write(s) failed*'

            (Get-FakeTags $StorageId)['CreatedBy'] | Should -Be 'pat@example.com'
            (Get-FakeTags $SiteId)['CreatedBy'] | Should -Be 'pat@example.com'
            (Get-FakeTags $VaultId).Count | Should -Be 0
        }

        It 'the run should show as failed when sign-in fails' {
            $FakeAzure.SignInFails = $true

            { Start-TestTimer } | Should -Throw '*authentication unavailable*'
        }
    }

    Context 'PASS check 12: when the resource is at its tag limit' {
        It 'I should see it logged and skipped, and the run should not fail' {
            $full = @{}
            1..50 | ForEach-Object { $full["tag$_"] = 'x' }
            Set-FakeTags $StorageId $full
            $FakeAzure.GraphPages = @(, @(New-ChangeRecord))

            $log = $null
            { $script:log = Start-TestTimer } | Should -Not -Throw

            $FakeAzure.Writes.Count | Should -Be 0
            $script:log | Should -Match 'no tags written, the resource is at its tag limit'
        }
    }

    Context 'When the resource was deleted before the tagger got to it' {
        It 'I should see it skipped, the others tagged, and the run should not fail' {
            $FakeAzure.Missing = @($StorageId.ToLowerInvariant())
            $FakeAzure.GraphPages = @(, @(
                    (New-ChangeRecord -ResourceId $StorageId)
                    (New-ChangeRecord -ResourceId $VaultId)
                ))

            $log = $null
            { $script:log = Start-TestTimer } | Should -Not -Throw

            (Get-FakeTags $VaultId)['CreatedBy'] | Should -Be 'pat@example.com'
            $script:log | Should -Match 'the resource no longer exists'
        }
    }
}
