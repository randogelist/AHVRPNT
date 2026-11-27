#requires -Version 5.1

function Get-AhvrStageHash([string]$Path) {
    $stream = [IO.File]::OpenRead($Path)
    $sha = [Security.Cryptography.SHA256]::Create()
    try {
        return [BitConverter]::ToString($sha.ComputeHash($stream)).Replace('-', '').ToLowerInvariant()
    } finally {
        $stream.Dispose()
        $sha.Dispose()
    }
}

function Get-AhvrStageRelativePath([string]$Name) {
    if ([string]::IsNullOrWhiteSpace($Name) -or $Name -match '[:\\]' -or
        $Name.Split('/') -contains '' -or $Name.Split('/') -contains '.' -or $Name.Split('/') -contains '..') {
        throw "Invalid manifest path: $Name"
    }
    return $Name.Replace('/', [IO.Path]::DirectorySeparatorChar)
}

function Get-AhvrPackageDirectory([string]$Path) {
    # Earlier HVR builds link to Compact, which may itself link to the shared s checkout.
    $seen = @{}
    $pathNow = [IO.Path]::GetFullPath($Path)
    while ([IO.Directory]::Exists($pathNow)) {
        if ($seen.ContainsKey($pathNow)) { throw "Circular dependency cache link: $Path" }
        $seen[$pathNow] = $true
        $item = Get-Item -LiteralPath $pathNow -Force -ErrorAction Stop
        if (-not ($item.Attributes -band [IO.FileAttributes]::ReparsePoint)) { return $pathNow }
        $targets = @($item.Target)
        if ($targets.Count -ne 1 -or -not $targets[0]) { throw "Cannot resolve dependency cache link: $pathNow" }
        $next = [string]$targets[0]
        if (-not [IO.Path]::IsPathRooted($next)) { $next = Join-Path $item.Parent.FullName $next }
        $pathNow = [IO.Path]::GetFullPath($next)
    }
    throw "Dependency cache link target is missing: $pathNow"
}

function Assert-AhvrPackageRevisions([string]$Path, $Pins, [string]$Git) {
    foreach ($pin in $Pins) {
        $checkout = Join-Path $Path $pin.name
        if (-not [IO.Directory]::Exists($checkout)) { throw "Missing cached dependency: $checkout" }
        $revision = & $Git -C $checkout rev-parse --verify HEAD
        $status = $LASTEXITCODE
        if ($status -ne 0 -or [string]$revision -cne [string]$pin.rev) {
            throw "Cached dependency $($pin.name) must be at $($pin.rev): $checkout"
        }
    }
}

function Invoke-AhvrCompiler([string]$Exe, [string[]]$ArgList, [string]$Log) {
    $writer = [IO.StreamWriter]::new($Log, $false, $utf8)
    $writer.AutoFlush = $true
    $inError = $false
    $proofWarning = $false
    try {
        # Windows PowerShell presents native stderr as error records on the merged stream.
        $ErrorActionPreference = 'Continue'
        & $Exe @ArgList 2>&1 | ForEach-Object {
            $line = $_.ToString()
            $writer.WriteLine($line)
            $line = $line -replace '\x1b\[[0-?]*[ -/]*[@-~]', ''
            if ($line -match "(?i)\bwarning:.*\bdeclaration uses [^A-Za-z]*sorry\b") {
                $proofWarning = $true
                $inError = $false
                $diagnostic = "error: $line"
                $errors.WriteLine($diagnostic)
                [Console]::Error.WriteLine($diagnostic)
            } elseif ($line -match '^\s*[^\s\[]*\s*(\[\d+/\d+\])\s+(?:\(Optional\)\s+)?(Built|Replayed|Reused)\s+(\S+)(.*)$') {
                $inError = $false
                [Console]::WriteLine(('{0} {1} {2}{3}' -f $Matches[1], $Matches[2], $Matches[3], $Matches[4]))
            } elseif ($line -match '^\s*(?:[\u2716\u2717\u274c]\s*\[|(?:.*?:\d+:\d+:\s*)?(?:error|fatal error):|PANIC|uncaught exception|LEAN ASSERTION VIOLATION)') {
                $inError = $true
                $errors.WriteLine($line)
                [Console]::Error.WriteLine($line)
            } elseif ($line -match '^\s*(?:[^\s\[]*\s*\[\d+/\d+\]|(?:.*?:\d+:\d+:\s*)?(?:trace|info|warning|debug):|Build completed|Some required targets)') {
                $inError = $false
            } elseif ($inError) {
                $errors.WriteLine($line)
                [Console]::Error.WriteLine($line)
            }
        }
        $nativeExit = $LASTEXITCODE
        if ($nativeExit -ne 0) { throw "Compiler process exited $nativeExit. See $Log" }
        if ($proofWarning) { throw "Lean reported a declaration using sorry. See $Log" }
    } finally {
        $writer.Dispose()
    }
}

function Read-AhvrAxioms([string]$Log, [string[]]$Endpoints) {
    $allowed = @('propext', 'Classical.choice', 'Quot.sound')
    $pattern = "(?m)^[ \t]*'([^'\r\n]+)' (?:depends on axioms:\s*\[([^\[\]]*)\]|does not depend on any axioms)[ \t]*\r?$"
    $entries = [regex]::Matches([IO.File]::ReadAllText($Log), $pattern)
    $reports = [ordered]@{}
    foreach ($entry in $entries) {
        $name = $entry.Groups[1].Value
        if ($Endpoints -cnotcontains $name -or $reports.Contains($name)) { throw "Unexpected or repeated audit entry: $name" }
        $axioms = @($entry.Groups[2].Value.Split(',') | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        foreach ($axiom in $axioms) {
            if ($allowed -cnotcontains $axiom) { throw "$name depends on $axiom" }
        }
        $reports[$name] = $axioms
    }
    foreach ($name in $Endpoints) {
        if (-not $reports.Contains($name)) { throw "Missing axiom report for $name" }
    }
    return $reports
}


function Write-PntAtomicText([string]$Path, [string]$Content) {
    $tmp = $Path + '.' + [guid]::NewGuid().ToString('N') + '.tmp'
    try {
        [IO.File]::WriteAllText($tmp, $Content, [Text.UTF8Encoding]::new($false))
        if ([IO.File]::Exists($Path)) {
            [IO.File]::Replace($tmp, $Path, [System.Management.Automation.Language.NullString]::Value)
        } else { [IO.File]::Move($tmp, $Path) }
    } finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
}

function Get-PntOleanHash([string]$Project, [string]$Module) {
    $object = Join-Path $Project ('.lake/build/lib/lean/' + $Module.Replace('.', '/') + '.olean')
    if (-not [IO.File]::Exists($object) -or (Get-Item -LiteralPath $object).Length -eq 0) {
        throw "Missing compiled module: $object"
    }
    return Get-AhvrStageHash $object
}

function Assert-PntFileSet([string]$Directory, $Rows) {
    $seen = @{}
    foreach ($row in $Rows) {
        $rel = Get-AhvrStageRelativePath $row.path
        if ($seen.ContainsKey($rel) -or $row.sha256 -cnotmatch '^[a-f0-9]{64}$') {
            throw "Invalid or repeated SHA256 entry: $rel"
        }
        $seen[$rel] = $true
        $path = Join-Path $Directory $rel
        if (-not [IO.File]::Exists($path) -or (Get-AhvrStageHash $path) -cne $row.sha256) {
            throw "Missing file or SHA256 mismatch: $path"
        }
    }
}

# Persist both sides of an authorized update before installation so a partially staged update is retryable.
function Install-PntSources([string]$Source, [string]$Project, $Rows, [string]$Journal, [switch]$ByHash) {
    $owned = @{}
    if ([IO.File]::Exists($Journal)) {
        $entries = Get-Content -Raw -Encoding UTF8 -LiteralPath $Journal | ConvertFrom-Json
        foreach ($p in $entries.PSObject.Properties) { $owned[$p.Name] = @($p.Value) }
    }
    $updates = @()
    foreach ($row in $Rows) {
        $rel = Get-AhvrStageRelativePath $row.path
        $dst = Join-Path $Project $rel
        $hash = [string]$row.sha256
        if ([IO.Directory]::Exists($dst)) { throw "Source path is a directory: $dst" }
        $prior = $null
        if ([IO.File]::Exists($dst)) {
            $prior = Get-AhvrStageHash $dst
            if ($prior -ceq $hash) { $owned[$rel] = @($hash); continue }
            if (-not $owned.ContainsKey($rel) -or @($owned[$rel]) -cnotcontains $prior) {
                throw "Existing source differs from the owned revision: $dst"
            }
        }
        $owned[$rel] = @($prior, $hash | Where-Object { $_ })
        $updates += [pscustomobject]@{ path = $rel; prior = $prior; expected = $hash }
    }
    if ($updates.Count -or -not [IO.File]::Exists($Journal)) {
        Write-PntAtomicText $Journal ($owned | ConvertTo-Json -Depth 4)
    }
    foreach ($entry in $updates) {
        $dst = Join-Path $Project $entry.path
        [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($dst))
        $tmp = Join-Path ([IO.Path]::GetDirectoryName($dst)) ('.' + [guid]::NewGuid().ToString('N') + '.tmp')
        try {
            $sourceName = $entry.path
            if ($ByHash) { $sourceName = $entry.expected }
            [IO.File]::Copy((Join-Path $Source $sourceName), $tmp)
            if ((Get-AhvrStageHash $tmp) -cne $entry.expected) { throw "Bundle source changed: $($entry.path)" }
            if ($entry.prior) {
                if ((Get-AhvrStageHash $dst) -cne $entry.prior) { throw "Source changed during staging: $dst" }
                [IO.File]::SetLastWriteTimeUtc($tmp, [DateTime]::UtcNow)
                [IO.File]::Replace($tmp, $dst, [System.Management.Automation.Language.NullString]::Value)
            } else { [IO.File]::Move($tmp, $dst) }
        } finally { if ([IO.File]::Exists($tmp)) { [IO.File]::Delete($tmp) } }
        $owned[$entry.path] = @($entry.expected)
    }
    Write-PntAtomicText $Journal ($owned | ConvertTo-Json -Depth 4)
}

function Set-PntPackageCache([string]$Project, [string]$Canonical) {
    $link = Join-Path $Project '.lake/packages'
    if ([IO.Directory]::Exists($link)) {
        $actual = Get-AhvrPackageDirectory $link
        if (-not [string]::Equals($actual, $Canonical, [StringComparison]::OrdinalIgnoreCase)) {
            throw "Overlay cache already points to another directory: $link"
        }
        return
    }
    if (Get-Item -LiteralPath $link -Force -ErrorAction SilentlyContinue) {
        throw "Existing overlay package path is unusable: $link"
    }
    [void][IO.Directory]::CreateDirectory([IO.Path]::GetDirectoryName($link))
    $type = 'Junction'
    if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { $type = 'SymbolicLink' }
    [void](New-Item -ItemType $type -Path $link -Target $Canonical -ErrorAction Stop)
}

function Test-PntSourceObject([string]$Path, [string]$Sha256) {
    return [IO.File]::Exists($Path) -and (Get-AhvrStageHash $Path) -ceq $Sha256
}

function Save-PntSourceObject([string]$InputPath, [string]$Objects, [string]$Sha256) {
    if (-not (Test-PntSourceObject $InputPath $Sha256)) { throw "Upstream source SHA256 mismatch: $InputPath" }
    $dst = Join-Path $Objects $Sha256
    if ([IO.File]::Exists($dst)) {
        [IO.File]::Replace($InputPath, $dst, [System.Management.Automation.Language.NullString]::Value)
    } else { [IO.File]::Move($InputPath, $dst) }
}

function Install-PntUpstream([string]$Bundle, [string]$Work, [string]$Project, $Meta, [string]$RunDir) {
    $planPath = Join-Path $Bundle 'upstream.json'
    if (-not (Test-PntSourceObject $planPath $Meta.sha256)) { throw "Upstream source manifest SHA256 mismatch: $planPath" }
    $plan = Get-Content -LiteralPath $planPath -Raw -Encoding UTF8 | ConvertFrom-Json
    if ($plan.repository -cne 'leanprover-community/riemann-hypothesis' -or
        $plan.commit -cne '40e56bab026552e089d7afcfeff08d2defb9c005' -or
        $plan.repository -cne $Meta.repository -or $plan.commit -cne $Meta.commit -or
        @($plan.files).Count -ne $Meta.moduleCount -or $Meta.moduleCount -lt 1) {
        throw 'Unexpected upstream source repository, commit or module inventory.'
    }
    $objects = Join-Path $Work 'upstream-cache'
    $temp = Join-Path $RunDir 'upstream-downloads'
    [void][IO.Directory]::CreateDirectory($objects)
    $seen = @{}
    $missing = [ordered]@{}
    $rows = foreach ($entry in $plan.files) {
        $name = [string]$entry.module
        if ($name -cnotmatch '^Development(?:\.[A-Za-z_][A-Za-z_0-9]*)+$' -or $seen.ContainsKey($name) -or
            $entry.sourceSha256 -cnotmatch '^[0-9a-f]{64}$' -or $entry.sha256 -cnotmatch '^[0-9a-f]{64}$') {
            throw "Invalid upstream source inventory entry: $name"
        }
        $seen[$name] = $true
        $relative = 'src/' + $name.Replace('.', '/') + '.lean'
        if (-not (Test-PntSourceObject (Join-Path $objects $entry.sha256) $entry.sha256) -and
            -not $missing.Contains($entry.sourceSha256) -and
            -not (Test-PntSourceObject (Join-Path $objects $entry.sourceSha256) $entry.sourceSha256)) {
            $missing[$entry.sourceSha256] = $relative
        }
        [pscustomobject]@{ path = $relative; sha256 = $entry.sha256 }
    }
    if ($missing.Count) {
        [void][IO.Directory]::CreateDirectory($temp)
        $curlName = 'curl.exe'
        if ([Environment]::OSVersion.Platform -ne [PlatformID]::Win32NT) { $curlName = 'curl' }
        $curl = Get-Command $curlName -CommandType Application -ErrorAction Stop | Select-Object -First 1
        $config = Join-Path $RunDir 'upstream-curl.conf'
        $lines = foreach ($item in $missing.GetEnumerator()) {
            $out = (Join-Path $temp $item.Key).Replace('\','/')
            if ($out -match '["\r\n]') { throw "Unsupported download directory: $temp" }
            'output = "' + $out + '"'
            'url = "https://raw.githubusercontent.com/' + $plan.repository + '/' + $plan.commit + '/' + $item.Value + '"'
        }
        [IO.File]::WriteAllLines($config, [string[]]$lines, [Text.UTF8Encoding]::new($false))
        $downloadLog = Join-Path $RunDir 'upstream-download.log'
        & $curl.Source --disable --fail --silent --show-error --stderr $downloadLog --location --proto '=https' --proto-redir '=https' --connect-timeout 20 --max-time 120 --retry 3 --parallel --parallel-max 8 --config $config
        $downloadExit = $LASTEXITCODE
        $bad = @()
        foreach ($item in $missing.GetEnumerator()) {
            $inputPath = Join-Path $temp $item.Key
            if (Test-PntSourceObject $inputPath $item.Key) { Save-PntSourceObject $inputPath $objects $item.Key }
            else { $bad += $item.Value }
        }
        if ($bad.Count) { throw "Upstream download or SHA256 verification failed (curl $downloadExit): $($bad -join ', ')" }
    }
    foreach ($entry in $plan.files) {
        if (Test-PntSourceObject (Join-Path $objects $entry.sha256) $entry.sha256) { continue }
        $source = Join-Path $objects $entry.sourceSha256
        if (-not (Test-PntSourceObject $source $entry.sourceSha256)) { throw "Missing verified source: $($entry.module)" }
        $body = [IO.File]::ReadAllText($source, [Text.UTF8Encoding]::new($false,$true))
        foreach ($edit in $entry.edits) {
            if (-not $edit.find -or $edit.count -lt 1 -or
                [regex]::Matches($body, [regex]::Escape([string]$edit.find)).Count -ne $edit.count) {
                throw "Upstream source edit did not match the pinned text: $($entry.module)"
            }
            $body = $body.Replace([string]$edit.find, [string]$edit.replace)
        }
        [void][IO.Directory]::CreateDirectory($temp)
        $patched = Join-Path $temp $entry.sha256
        [IO.File]::WriteAllText($patched, $body, [Text.UTF8Encoding]::new($false))
        Save-PntSourceObject $patched $objects $entry.sha256
    }
    Install-PntSources $objects $Project $rows (Join-Path $Work 'owned-files.json') -ByHash
}
