BeforeAll {
    Import-Module "$PSScriptRoot/../PratBase/PratBase.psd1" -Force
    . "$PSScriptRoot/sessionWorkstream.ps1"
    $script:sid = '0123abcd-4567-89ef-0123-456789abcdef'
}

Describe "sessionWorkstream" {
    BeforeAll {
        # Otherwise every test would also read the real layers' legacy records.
        Mock Get-SessionRecordLegacyDirs { @() }
    }
    Context "Set-SessionFocus" {
        It "writes the workstream id to the session's .json record" {
            $dir = "TestDrive:\set-write"
            Set-SessionFocus -WorkstreamId 'myproj-123' -SessionId $script:sid -WorkstreamDir $dir

            (Get-Content "$dir\$($script:sid).json" -Raw | ConvertFrom-Json).workstreamId | Should -Be 'myproj-123'
        }

        It "records a relative plan as its absolute path" {
            $dir = "TestDrive:\focus-plan"
            New-Item -ItemType Directory "TestDrive:\plans" | Out-Null
            Set-Content "TestDrive:\plans\p.md" '# p'
            Push-Location "TestDrive:\plans"
            try {
                Set-SessionFocus -PlanFile 'p.md' -SessionId $script:sid -WorkstreamDir $dir
            } finally { Pop-Location }

            $expected = [IO.Path]::GetFullPath((Resolve-Path "TestDrive:\plans\p.md").ProviderPath) -replace '\\', '/'
            Get-SessionPlanFile -SessionId $script:sid -WorkstreamDir $dir | Should -Be $expected
        }

        It "refuses to change a held id, and -Replace overrides" {
            $dir = "TestDrive:\set-overwrite"
            Set-SessionFocus -WorkstreamId 'first' -SessionId $script:sid -WorkstreamDir $dir
            { Set-SessionFocus -WorkstreamId 'second' -SessionId $script:sid -WorkstreamDir $dir } | Should -Throw '*already*first*-Replace*'
            Set-SessionFocus -WorkstreamId 'second' -Replace -SessionId $script:sid -WorkstreamDir $dir

            Read-SessionWorkstreamId $script:sid $dir | Should -Be 'second'
        }

        It "clears the id when given an empty string with -Replace" {
            $dir = "TestDrive:\set-clear"
            Set-SessionFocus -WorkstreamId 'x' -SessionId $script:sid -WorkstreamDir $dir
            Set-SessionFocus -WorkstreamId '' -Replace -SessionId $script:sid -WorkstreamDir $dir

            Read-SessionWorkstreamId $script:sid $dir | Should -Be ''
            Test-Path "$dir\$($script:sid).json" | Should -BeFalse
        }

        It "replaces a legacy .txt with the .json record" {
            $dir = "TestDrive:\set-migrate"
            New-Item -ItemType Directory $dir | Out-Null
            Set-Content "$dir\$($script:sid).txt" 'old' -NoNewline
            Set-SessionFocus -WorkstreamId 'new' -Replace -SessionId $script:sid -WorkstreamDir $dir

            Test-Path "$dir\$($script:sid).txt" | Should -BeFalse
            Read-SessionWorkstreamId $script:sid $dir | Should -Be 'new'
        }

        It "throws when no session id is available" {
            { Set-SessionFocus -WorkstreamId 'x' -SessionId '' -WorkstreamDir "TestDrive:\set-nosid" } | Should -Throw '*session id*inside an agent session*'
        }

        It "defaults to the current agent session (Get-CurrentAgentSessionId)" {
            Mock Get-CurrentAgentSessionId { 'from-helper' }
            $dir = "TestDrive:\set-default"
            Set-SessionFocus -WorkstreamId 'myproj-2' -WorkstreamDir $dir

            Read-SessionWorkstreamId 'from-helper' $dir | Should -Be 'myproj-2'
        }

        It "rejects a session id that could escape the workstream dir" {
            { Set-SessionFocus -WorkstreamId 'x' -SessionId '..\evil' -WorkstreamDir "TestDrive:\set-evil" } | Should -Throw '*Invalid session id*'
            Test-Path "TestDrive:\evil.json" | Should -BeFalse
        }
        It "-ContinuedFrom copies the predecessor's workstream id, records the link, and prints nothing" {
            $dir = "TestDrive:\focus-continue"
            $pred = '8588fa14-b2b7-462c-a6dc-fa6374f2a48a'
            Set-SessionFocus -WorkstreamId 'ws' -SessionId $pred -WorkstreamDir $dir

            $out = Set-SessionFocus -ContinuedFrom '8588' -SessionId $script:sid -WorkstreamDir $dir

            $out | Should -BeNullOrEmpty
            $record = Get-Content "$dir\$($script:sid).json" -Raw | ConvertFrom-Json
            $record.workstreamId  | Should -Be 'ws'
            $record.continuedFrom | Should -Be $pred
        }

        It "-ContinuedFrom passes on the CLI's note when nothing was copied" {
            $dir = "TestDrive:\focus-continue-note"
            $out = Set-SessionFocus -ContinuedFrom '8588fa14-b2b7-462c-a6dc-fa6374f2a48a' -SessionId $script:sid -WorkstreamDir $dir

            "$out" | Should -BeLike '*8588fa14-b2b7-462c-a6dc-fa6374f2a48a*only the link*'
        }

        It "-Step adds a step to the ones the session worked on" {
            $dir = "TestDrive:\focus-step"
            Set-SessionFocus -Step 'Step 1: first' -SessionId $script:sid -WorkstreamDir $dir
            Set-SessionFocus -Step 'Step 2' -SessionId $script:sid -WorkstreamDir $dir

            (Get-SessionRecord -SessionId $script:sid -WorkstreamDir $dir).steps | Should -Be @('Step 1', 'Step 2')
        }

        It "-RelatedPlan adds a relative plan, as its absolute path, to the session's related plans" {
            $dir = "TestDrive:\focus-related"
            New-Item -ItemType Directory "TestDrive:\related" | Out-Null
            Set-Content "TestDrive:\related\a.md" '# a'
            Set-Content "TestDrive:\related\b.md" '# b'
            Push-Location "TestDrive:\related"
            try {
                Set-SessionFocus -PlanFile 'a.md' -SessionId $script:sid -WorkstreamDir $dir
                Set-SessionFocus -RelatedPlan 'b.md' -SessionId $script:sid -WorkstreamDir $dir
            } finally { Pop-Location }

            $expected = [IO.Path]::GetFullPath((Resolve-Path "TestDrive:\related\b.md").ProviderPath) -replace '\\', '/'
            (Get-SessionRecord -SessionId $script:sid -WorkstreamDir $dir).relatedPlans | Should -Be @($expected)
        }
    }

    Context "Read-SessionWorkstreamId" {
        It "returns the id written for the session" {
            $dir = "TestDrive:\read-basic"
            Set-SessionFocus -WorkstreamId 'myproj-123' -SessionId $script:sid -WorkstreamDir $dir

            Read-SessionWorkstreamId $script:sid $dir | Should -Be 'myproj-123'
        }

        It "reads a legacy .txt" {
            $dir = "TestDrive:\read-legacy"
            New-Item -ItemType Directory $dir | Out-Null
            Set-Content "$dir\$($script:sid).txt" 'myproj-old' -NoNewline

            Read-SessionWorkstreamId $script:sid $dir | Should -Be 'myproj-old'
        }

        It "returns empty when the session has no id" {
            Read-SessionWorkstreamId $script:sid "TestDrive:\read-none" | Should -Be ''
        }

        It "returns empty when the record holds no workstream id" {
            $dir = "TestDrive:\read-noid"
            New-Item -ItemType Directory $dir | Out-Null
            Set-Content "$dir\$($script:sid).json" '{"harness": "claude"}'

            Read-SessionWorkstreamId $script:sid $dir | Should -Be ''
        }

        It "returns empty for a malformed record: <content>" -ForEach @(
            @{ content = '{not json' }
            @{ content = '[1, 2]' }
            @{ content = '{"workstreamId": 7}' }
        ) {
            $dir = "TestDrive:\read-malformed-$([guid]::NewGuid())"
            New-Item -ItemType Directory $dir | Out-Null
            Set-Content "$dir\$($script:sid).json" $content

            Read-SessionWorkstreamId $script:sid $dir | Should -Be ''
        }

        It "returns empty when the session id is missing or invalid" {
            Read-SessionWorkstreamId $null "TestDrive:\read-none" | Should -Be ''
            Read-SessionWorkstreamId '..\x' "TestDrive:\read-none" | Should -Be ''
        }

        It "shows only the first line and strips control characters" {
            $dir = "TestDrive:\read-sanitize"
            Set-SessionFocus -WorkstreamId "a`e[31mb`tc`r`nsecond line" -SessionId $script:sid -WorkstreamDir $dir

            Read-SessionWorkstreamId $script:sid $dir | Should -Be 'a[31mbc'
        }

        It "truncates long ids" {
            $dir = "TestDrive:\read-truncate"
            Set-SessionFocus -WorkstreamId ('x' * 60) -SessionId $script:sid -WorkstreamDir $dir

            $out = Read-SessionWorkstreamId $script:sid $dir
            $out.Length | Should -Be 40
            $out | Should -Match '\.\.\.$'
        }
    }

    Context "Set-SessionRecord" {
        It "writes the given fields" {
            $dir = "TestDrive:\rec-write"
            Set-SessionRecord -PlanFile 'C:/plans/myplan.md' -Harness 'claude' -SessionId $script:sid -WorkstreamDir $dir

            $record = Get-Content "$dir\$($script:sid).json" -Raw | ConvertFrom-Json
            $record.planFile | Should -Be 'C:/plans/myplan.md'
            $record.harness  | Should -Be 'claude'
        }

        It "leaves fields it isn't given alone" {
            $dir = "TestDrive:\rec-partial"
            Set-SessionFocus -WorkstreamId 'myproj-1' -SessionId $script:sid -WorkstreamDir $dir
            Set-SessionRecord -PlanFile 'C:/plans/a.md' -SessionId $script:sid -WorkstreamDir $dir
            Set-SessionRecord -Harness 'pi' -SessionId $script:sid -WorkstreamDir $dir

            $record = Get-Content "$dir\$($script:sid).json" -Raw | ConvertFrom-Json
            $record.workstreamId | Should -Be 'myproj-1'
            $record.planFile     | Should -Be 'C:/plans/a.md'
            $record.harness      | Should -Be 'pi'
        }

        It "defaults to the current agent session" {
            Mock Get-CurrentAgentSessionId { 'from-helper' }
            $dir = "TestDrive:\rec-default"
            Set-SessionRecord -PlanFile 'C:/plans/b.md' -WorkstreamDir $dir

            Get-SessionPlanFile -SessionId 'from-helper' -WorkstreamDir $dir | Should -Be 'C:/plans/b.md'
        }

        It "throws when no session id is available" {
            { Set-SessionRecord -Harness 'x' -SessionId '' -WorkstreamDir "TestDrive:\rec-nosid" } | Should -Throw '*session id*'
        }

        It "throws when the CLI rejects the session id" {
            { Set-SessionRecord -Harness 'x' -SessionId '..\evil' -WorkstreamDir "TestDrive:\rec-evil" } | Should -Throw '*Invalid session id*'
        }

        It "-Step adds a step, and -HandedOff marks the session handed off" {
            $dir = "TestDrive:\rec-step"
            Set-SessionRecord -Harness 'claude' -Step 'Step 3: x' -SessionId $script:sid -WorkstreamDir $dir
            Set-SessionRecord -HandedOff -SessionId $script:sid -WorkstreamDir $dir

            $record = Get-SessionRecord -SessionId $script:sid -WorkstreamDir $dir
            $record.harness   | Should -Be 'claude'
            $record.steps     | Should -Be @('Step 3')
            $record.handedOff | Should -Not -BeNullOrEmpty
        }
        It "-LaunchCwd records where the session was launched, as its real path with slashes" {
            $dir = "TestDrive:\rec-cwd"
            $cwd = (New-Item -ItemType Directory "TestDrive:\launched-here").FullName
            Set-SessionRecord -LaunchCwd "$cwd\." -SessionId $script:sid -WorkstreamDir $dir

            (Get-SessionRecord -SessionId $script:sid -WorkstreamDir $dir).launchCwd | Should -Be ($cwd -replace '\\', '/')
        }
    }

    Context "Set-SessionLifecycle" {
        It "sets the state of each session named, and outputs what changed" {
            $dir = "TestDrive:\life-ids"
            $other = '8588fa14-b2b7-462c-a6dc-fa6374f2a48a'
            Set-SessionRecord -Harness 'claude' -SessionId $script:sid -WorkstreamDir $dir

            $out = Set-SessionLifecycle -State archived -Target $script:sid, $other -WorkstreamDir $dir

            $out | Should -Be @("archived: $($script:sid)", "archived: $other")
            (Get-SessionRecord -SessionId $script:sid -WorkstreamDir $dir).lifecycle | Should -Be 'archived'
            (Get-SessionRecord -SessionId $script:sid -WorkstreamDir $dir).harness   | Should -Be 'claude'
            (Get-SessionRecord -SessionId $other -WorkstreamDir $dir).lifecycle      | Should -Be 'archived'
        }

        It "passes each state on" -ForEach @('open', 'paused', 'temp', 'archived') {
            $dir = "TestDrive:\life-$_"
            Set-SessionLifecycle -State $_ -Target $script:sid -WorkstreamDir $dir | Out-Null

            (Get-SessionRecord -SessionId $script:sid -WorkstreamDir $dir).lifecycle | Should -Be $_
        }

        It "resolves a relative plan against the current dir, naming the sessions whose record has it" {
            $dir = "TestDrive:\life-plan"
            New-Item -ItemType Directory "TestDrive:\life-plans" | Out-Null
            Set-Content "TestDrive:\life-plans\p.md" '# p'
            Set-SessionFocus -PlanFile "TestDrive:\life-plans\p.md" -SessionId $script:sid -WorkstreamDir $dir
            Push-Location "TestDrive:\life-plans"
            try {
                Set-SessionLifecycle -State paused -Target 'p.md' -WorkstreamDir $dir | Out-Null
            } finally { Pop-Location }

            (Get-SessionRecord -SessionId $script:sid -WorkstreamDir $dir).lifecycle | Should -Be 'paused'
        }

        It "defaults to the current agent session" {
            # A full id: a session with no record yet is named by one.
            Mock Get-CurrentAgentSessionId { '11111111-2222-3333-4444-555555555555' }
            $dir = "TestDrive:\life-default"
            Set-SessionLifecycle -State temp -WorkstreamDir $dir | Out-Null

            (Get-SessionRecord -SessionId '11111111-2222-3333-4444-555555555555' -WorkstreamDir $dir).lifecycle | Should -Be 'temp'
        }

        It "throws when no session id is available" {
            Mock Get-CurrentAgentSessionId { $null }
            { Set-SessionLifecycle -State temp -WorkstreamDir "TestDrive:\life-nosid" } | Should -Throw '*session id*'
        }

        It "throws the CLI's message for a target that matches nothing" {
            { Set-SessionLifecycle -State open -Target 'nomatch' -WorkstreamDir "TestDrive:\life-bad" } | Should -Throw "*No session record matches 'nomatch'*"
        }

        It "rejects an unknown state" {
            { Set-SessionLifecycle -State 'bogus' -Target $script:sid -WorkstreamDir "TestDrive:\life-bogus" } | Should -Throw '*bogus*'
        }
    }

    Context "Get-SessionRecord" {
        It "returns the record's fields, a single step still as a list" {
            $dir = "TestDrive:\get-record"
            Set-SessionRecord -PlanFile 'C:/plans/g.md' -Step 'Step 1' -SessionId $script:sid -WorkstreamDir $dir

            $record = Get-SessionRecord -SessionId $script:sid -WorkstreamDir $dir
            $record.planFile     | Should -Be 'C:/plans/g.md'
            , $record.steps      | Should -BeOfType [object[]]
            @($record.steps)     | Should -Be @('Step 1')
        }

        It "reads a legacy .txt as the workstream id it holds" {
            $dir = "TestDrive:\get-legacy"
            New-Item -ItemType Directory $dir | Out-Null
            Set-Content "$dir\$($script:sid).txt" "ws-old`nsecond line" -NoNewline

            $record = Get-SessionRecord -SessionId $script:sid -WorkstreamDir $dir
            $record.Keys         | Should -Be @('workstreamId')
            $record.workstreamId | Should -Be 'ws-old'
        }

        It "returns nothing for a missing, malformed or invalid session: <case>" -ForEach @(
            @{ case = 'no session id'; sessionId = '';         content = $null }
            @{ case = 'invalid id';    sessionId = '..\x';     content = $null }
            @{ case = 'no record';     sessionId = 'norecord'; content = $null }
            @{ case = 'bad json';      sessionId = 'badjson';  content = '{not json' }
            @{ case = 'not an object'; sessionId = 'array';    content = '[1, 2]' }
        ) {
            $dir = "TestDrive:\get-none-$([guid]::NewGuid())"
            New-Item -ItemType Directory $dir | Out-Null
            if ($content) { Set-Content "$dir\$sessionId.json" $content }

            Get-SessionRecord -SessionId $sessionId -WorkstreamDir $dir | Should -BeNullOrEmpty
        }

        It "defaults to the current agent session, in the record dir" {
            Mock Get-CurrentAgentSessionId { 'from-helper' }
            Mock Get-SessionWorkstreamDir { (New-Item -ItemType Directory "TestDrive:\get-default" -Force).FullName }
            Set-SessionRecord -Harness 'pi' -SessionId 'from-helper' -WorkstreamDir "TestDrive:\get-default"

            (Get-SessionRecord).harness | Should -Be 'pi'
        }
    }

    Context "Get-SessionPlanFile" {
        It "returns the plan the record names" {
            $dir = "TestDrive:\plan-record"
            Set-SessionRecord -PlanFile 'C:/plans/fromRecord.md' -SessionId $script:sid -WorkstreamDir $dir

            Get-SessionPlanFile -SessionId $script:sid -WorkstreamDir $dir | Should -Be 'C:/plans/fromRecord.md'
        }

        It "returns nothing when the record names no plan, whatever CL_PLAN_FILE says" {
            $dir = "TestDrive:\plan-noplan"
            Set-SessionRecord -Harness 'claude' -SessionId $script:sid -WorkstreamDir $dir
            $saved = Save-Env @('CL_PLAN_FILE')
            try {
                $env:CL_PLAN_FILE = 'C:/plans/fromEnv.md'
                Get-SessionPlanFile -SessionId $script:sid -WorkstreamDir $dir | Should -BeNullOrEmpty
            } finally { Restore-Env $saved }
        }

        It "returns nothing for a missing, malformed or invalid session: <case>" -ForEach @(
            @{ case = 'no session id'; sessionId = '';         content = $null }
            @{ case = 'invalid id';    sessionId = '..\x';     content = $null }
            @{ case = 'no record';     sessionId = 'norecord'; content = $null }
            @{ case = 'bad json';      sessionId = 'badjson';  content = '{not json' }
            @{ case = 'not a string';  sessionId = 'notstr';   content = '{"planFile": 7}' }
        ) {
            $dir = "TestDrive:\plan-none-$([guid]::NewGuid())"
            New-Item -ItemType Directory $dir | Out-Null
            if ($content) { Set-Content "$dir\$sessionId.json" $content }

            Get-SessionPlanFile -SessionId $sessionId -WorkstreamDir $dir | Should -BeNullOrEmpty
        }

        It "defaults to the current agent session" {
            Mock Get-CurrentAgentSessionId { 'from-helper' }
            $dir = "TestDrive:\plan-default"
            Set-SessionRecord -PlanFile 'C:/plans/c.md' -SessionId 'from-helper' -WorkstreamDir $dir

            Get-SessionPlanFile -WorkstreamDir $dir | Should -Be 'C:/plans/c.md'
        }
    }

    Context "Get-SessionWorkstreamDir" {
        It "is the dir sessionRecord.py writes to by default" {
            $cliDir = python "$PSScriptRoot/sessionRecord/sessionRecord.py" dir

            $cliDir | Should -Be (Get-SessionWorkstreamDir)
        }

        It "is an absolute path in this repo's auto dir, whichever script calls it" {
            Push-Location $env:TEMP
            try {
                $dir = & { Get-SessionWorkstreamDir }
            } finally { Pop-Location }

            [IO.Path]::IsPathFullyQualified($dir) | Should -BeTrue
            $dir | Should -Be ([IO.Path]::GetFullPath("$PSScriptRoot/../../auto/sessionWorkstreams"))
        }
    }

    Context "legacy record dirs" {
        BeforeEach {
            $script:legacy = (New-Item -ItemType Directory "TestDrive:\legacy-$([guid]::NewGuid())").FullName
            $script:current = "TestDrive:\current-$([guid]::NewGuid())"
            Mock Get-SessionRecordLegacyDirs { $script:legacy }
        }

        It "reads a session's workstream id and plan from a legacy dir when the record dir has none" {
            Set-Content "$legacy\$($script:sid).json" '{"workstreamId": "ws-old", "planFile": "C:/plans/old.md"}'

            Read-SessionWorkstreamId $script:sid $current | Should -Be 'ws-old'
            Get-SessionPlanFile -SessionId $script:sid -WorkstreamDir $current | Should -Be 'C:/plans/old.md'
        }

        It "reads a legacy dir's .txt" {
            Set-Content "$legacy\$($script:sid).txt" 'ws-txt' -NoNewline

            Read-SessionWorkstreamId $script:sid $current | Should -Be 'ws-txt'
        }

        It "prefers the record dir's record" {
            Set-Content "$legacy\$($script:sid).json" '{"workstreamId": "ws-old", "planFile": "C:/plans/old.md"}'
            New-Item -ItemType Directory $current | Out-Null
            Set-Content "$current\$($script:sid).json" '{"planFile": "C:/plans/new.md"}'

            Get-SessionPlanFile -SessionId $script:sid -WorkstreamDir $current | Should -Be 'C:/plans/new.md'
            Read-SessionWorkstreamId $script:sid $current | Should -Be ''
        }

        It "Set-SessionFocus writes the merged record to the record dir and leaves the legacy one" {
            $legacyText = '{"planFile": "C:/plans/old.md"}'
            Set-Content "$legacy\$($script:sid).json" $legacyText -NoNewline

            Set-SessionFocus -WorkstreamId 'ws' -SessionId $script:sid -WorkstreamDir $current

            $record = Get-Content "$current\$($script:sid).json" -Raw | ConvertFrom-Json
            $record.planFile     | Should -Be 'C:/plans/old.md'
            $record.workstreamId | Should -Be 'ws'
            Get-Content "$legacy\$($script:sid).json" -Raw | Should -Be $legacyText
        }
        It "Get-SessionRecords reads every .json record in both dirs, the record dir's winning" {
            New-Item -ItemType Directory $current | Out-Null
            Set-Content "$current\a.json" '{"planFile": "C:/plans/new.md", "harness": "pi"}'
            Set-Content "$legacy\a.json" '{"planFile": "C:/plans/old.md"}'
            Set-Content "$legacy\b.json" '{"harness": "claude"}'

            $records = Get-SessionRecords -WorkstreamDir $current

            @($records.Keys | Sort-Object) | Should -Be @('a', 'b')
            $records['a'].planFile         | Should -Be 'C:/plans/new.md'
            $records['b'].harness          | Should -Be 'claude'
        }

        It "Get-SessionRecords skips a legacy .txt, an unreadable record and an invalid id" {
            New-Item -ItemType Directory $current | Out-Null
            Set-Content "$current\txt.txt" 'ws-only'
            Set-Content "$current\bad.json" '{not json'
            Set-Content "$current\arr.json" '[1]'
            Set-Content "$current\a b.json" '{"harness": "pi"}'
            Set-Content "$current\ok.json" '{"harness": "pi"}'

            @((Get-SessionRecords -WorkstreamDir $current).Keys) | Should -Be @('ok')
        }

        It "Get-SessionRecords is empty when no dir exists" {
            Mock Get-SessionRecordLegacyDirs { "TestDrive:\no-legacy" }

            (Get-SessionRecords -WorkstreamDir "TestDrive:\no-current").Count | Should -Be 0
        }
        It "Get-SessionRecords defaults to the record dir" {
            New-Item -ItemType Directory $current | Out-Null
            Set-Content "$current\a.json" '{"harness": "pi"}'
            Mock Get-SessionWorkstreamDir { $current }

            (Get-SessionRecords)['a'].harness | Should -Be 'pi'
        }
    }

    Context "pathbin wrapper" {
        It "sets the id for the given session" {
            $dir = (New-Item -ItemType Directory "TestDrive:\wrapper").FullName
            & "$PSScriptRoot/../../pathbin/Set-SessionFocus.ps1" -WorkstreamId 'myproj-1' -SessionId $script:sid -WorkstreamDir $dir

            Read-SessionWorkstreamId $script:sid $dir | Should -Be 'myproj-1'
        }

        It "defaults to the current agent session" {
            Mock Get-CurrentAgentSessionId { 'from-helper' }
            $dir = (New-Item -ItemType Directory "TestDrive:\wrapper-default").FullName
            & "$PSScriptRoot/../../pathbin/Set-SessionFocus.ps1" -WorkstreamId 'myproj-3' -WorkstreamDir $dir

            Read-SessionWorkstreamId 'from-helper' $dir | Should -Be 'myproj-3'
        }

        It "passes -ContinuedFrom on" {
            $dir = (New-Item -ItemType Directory "TestDrive:\wrapper-continue").FullName
            $pred = '8588fa14-b2b7-462c-a6dc-fa6374f2a48a'
            & "$PSScriptRoot/../../pathbin/Set-SessionFocus.ps1" -ContinuedFrom $pred -SessionId $script:sid -WorkstreamDir $dir

            (Get-Content "$dir\$($script:sid).json" -Raw | ConvertFrom-Json).continuedFrom | Should -Be $pred
        }
        It "Set-SessionRecord and Get-SessionPlanFile round-trip a plan" {
            $dir = (New-Item -ItemType Directory "TestDrive:\wrapper-record").FullName
            & "$PSScriptRoot/../../pathbin/Set-SessionRecord.ps1" -PlanFile 'C:/plans/w.md' -SessionId $script:sid -WorkstreamDir $dir

            & "$PSScriptRoot/../../pathbin/Get-SessionPlanFile.ps1" -SessionId $script:sid -WorkstreamDir $dir | Should -Be 'C:/plans/w.md'
        }

        It "Set-SessionRecord defaults to the current agent session" {
            Mock Get-CurrentAgentSessionId { 'from-helper' }
            $dir = (New-Item -ItemType Directory "TestDrive:\wrapper-record-default").FullName
            & "$PSScriptRoot/../../pathbin/Set-SessionRecord.ps1" -Harness 'copilot' -WorkstreamDir $dir

            (Get-Content "$dir\from-helper.json" -Raw | ConvertFrom-Json).harness | Should -Be 'copilot'
        }

        It "passes -Step and -HandedOff on" {
            $dir = (New-Item -ItemType Directory "TestDrive:\wrapper-step").FullName
            & "$PSScriptRoot/../../pathbin/Set-SessionFocus.ps1" -Step 'Step 1' -SessionId $script:sid -WorkstreamDir $dir
            & "$PSScriptRoot/../../pathbin/Set-SessionRecord.ps1" -Step 'Step 2' -HandedOff -LaunchCwd $dir -SessionId $script:sid -WorkstreamDir $dir

            $record = Get-SessionRecord -SessionId $script:sid -WorkstreamDir $dir
            $record.steps     | Should -Be @('Step 1', 'Step 2')
            $record.handedOff | Should -Not -BeNullOrEmpty
            $record.launchCwd | Should -Be ($dir -replace '\\', '/')
        }

        It "passes -RelatedPlan on" {
            $dir = (New-Item -ItemType Directory "TestDrive:\wrapper-related").FullName
            Set-Content "TestDrive:\wrapper-related.md" '# r'
            $plan = (Resolve-Path "TestDrive:\wrapper-related.md").ProviderPath
            & "$PSScriptRoot/../../pathbin/Set-SessionFocus.ps1" -RelatedPlan $plan -SessionId $script:sid -WorkstreamDir $dir

            (Get-SessionRecord -SessionId $script:sid -WorkstreamDir $dir).relatedPlans | Should -Be @(([IO.Path]::GetFullPath($plan)) -replace '\\', '/')
        }

        It "Set-SessionLifecycle passes the state and targets on" {
            $dir = (New-Item -ItemType Directory "TestDrive:\wrapper-lifecycle").FullName
            & "$PSScriptRoot/../../pathbin/Set-SessionLifecycle.ps1" -State paused -Target $script:sid -WorkstreamDir $dir | Out-Null

            (Get-SessionRecord -SessionId $script:sid -WorkstreamDir $dir).lifecycle | Should -Be 'paused'
        }

        It "Set-SessionLifecycle defaults to the current agent session" {
            Mock Get-CurrentAgentSessionId { '11111111-2222-3333-4444-555555555555' }
            $dir = (New-Item -ItemType Directory "TestDrive:\wrapper-lifecycle-default").FullName
            & "$PSScriptRoot/../../pathbin/Set-SessionLifecycle.ps1" -State archived -WorkstreamDir $dir | Out-Null

            (Get-SessionRecord -SessionId '11111111-2222-3333-4444-555555555555' -WorkstreamDir $dir).lifecycle | Should -Be 'archived'
        }
    }
}

Describe "Get-SessionRecordLegacyDirs" {
    It "names every other layer's auto/sessionWorkstreams" {
        function Get-CodebaseLayers {
            @(@{ Name = 'mytop'; Path = 'C:/x/mytop' }, @{ Name = 'mymiddle'; Path = 'C:/x/mymiddle' }, @{ Name = 'prat'; Path = 'C:/x/prat' })
        }

        Get-SessionRecordLegacyDirs | Should -Be @('C:/x/mytop/auto/sessionWorkstreams', 'C:/x/mymiddle/auto/sessionWorkstreams')
    }

    It "is empty in standalone prat" {
        function Get-CodebaseLayers { @(@{ Name = 'prat'; Path = 'C:/x/prat' }) }

        @(Get-SessionRecordLegacyDirs) | Should -HaveCount 0
    }
}
