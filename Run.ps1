#requires -version 5.1
[CmdletBinding()]
param(
    [ValidateSet('Local')][string]$Mode = 'Local',
    [string]$Root = 'C:\G4330',
    [ValidateRange(1, 2147483647)][int]$Processors = 24,
    [switch]$ArithmeticBridge,
    [switch]$ZeroCount
)

Set-StrictMode -Version 2
$ErrorActionPreference = 'Stop'
$utf8 = [Text.UTF8Encoding]::new($false)
[Console]::OutputEncoding = $utf8
$OutputEncoding = $utf8
$Root = [IO.Path]::GetFullPath($Root)
$base = Join-Path $Root 'ahvr-4330-v1/project'
$work = Join-Path $Root 'ahvr-pnt-4330-v1'
$project = Join-Path $work 'project'
$stamp = [DateTime]::UtcNow.ToString('yyyyMMddTHHmmssZ') + '-' + [guid]::NewGuid().ToString('N').Substring(0,8)
$run = Join-Path (Join-Path $work 'runs') $stamp
$exitCode = 1
$lock = $null
$baseLock = $null
$errors = $null
$pushed = $false
try {
    [void][IO.Directory]::CreateDirectory($run)
    $errors = [IO.StreamWriter]::new((Join-Path $run '06-source-errors.log'), $false, $utf8)
    $errors.AutoFlush = $true
    if ($ArithmeticBridge -and $ZeroCount) { throw 'Select one build target: -ArithmeticBridge or -ZeroCount.' }
    $mPath = Join-Path $PSScriptRoot 'manifest.json'
    $m = Get-Content -LiteralPath $mPath -Raw -Encoding UTF8 | ConvertFrom-Json
    $headline = 'AHVR.zeroCountingMeasure_from_primePowers'
    $moments = 'AHVR.zeroCountingMeasure_from_primePowerMoments'
    if ($m.schema -ne 1 -or $m.headline -cne $headline -or $m.mathlib -cne 'db584cd6d46c92f209a44c0f1c829460d327499d' -or
        $m.lean -cne 'd8b18978322de05a8f3dba51ef03cf5461676c17' -or -not @($m.components).Count -or
        @($m.components | Sort-Object -Unique).Count -ne @($m.components).Count -or
        $m.moments -cne $moments -or $m.momentsModule -cne 'AHVRPrimeMoments' -or @($m.modules) -cnotcontains $m.momentsModule -or
        $m.fullModule -cne 'AHVRPNT' -or @($m.modules) -ccontains $m.fullModule -or
        @($m.modules) -cnotcontains 'AHVRPrimeReconstruction') { throw 'Invalid build contract.' }
    foreach ($file in $m.runner) {
        if (@('Support.ps1','Run.ps1','Run.cmd') -cnotcontains $file.path -or
            (Get-FileHash -LiteralPath (Join-Path $PSScriptRoot $file.path) -Algorithm SHA256).Hash -ine $file.sha256) {
            throw "Runner file mismatch: $($file.path)"
        }
    }
    if (@($m.runner).Count -ne 3 -or @($m.runner.path | Sort-Object -Unique).Count -ne 3) { throw 'Incomplete runner inventory.' }
    . (Join-Path $PSScriptRoot 'Support.ps1')
    $lock = [IO.File]::Open((Join-Path $work 'build.lock'), 'OpenOrCreate', 'ReadWrite', 'None')
    if (-not [IO.Directory]::Exists($base)) { throw "The installed AHVR v6 project is required at $base" }
    $baseLock = [IO.File]::Open((Join-Path (Split-Path -Parent $base) 'build.lock'),'OpenOrCreate','ReadWrite','None')
    $packageProject = Join-Path $PSScriptRoot 'project'
    Assert-PntFileSet $packageProject $m.files
    Assert-PntFileSet $base $m.baseFiles

    $elan = $env:ELAN_HOME
    if (-not $elan) { $elan = Join-Path $env:USERPROFILE '.elan' }
    $env:LEAN_SYSROOT = Join-Path $elan 'toolchains/leanprover--lean4---v4.33.0'
    $bin = Join-Path $env:LEAN_SYSROOT 'bin'
    $lake = Join-Path $bin 'lake.exe'
    $lean = Join-Path $bin 'lean.exe'
    if (-not [IO.File]::Exists($lake) -or -not [IO.File]::Exists($lean)) { throw "Lean 4.33.0 is required in $bin" }
    $env:PATH = $bin + [IO.Path]::PathSeparator + $env:PATH
    $env:ELAN_TOOLCHAIN = 'leanprover/lean4:v4.33.0'
    foreach ($varName in @('LEAN_PATH','LEAN_SRC_PATH','LEAN_GITHASH','LEAN','LAKE','LAKE_CONFIG','LAKE_OVERRIDE_LEAN','LAKE_PACKAGES_DIR')) {
        [Environment]::SetEnvironmentVariable($varName,$null,'Process')
    }
    $env:LEAN_NUM_THREADS = [string][Math]::Min($Processors, [Environment]::ProcessorCount)
    $env:NO_COLOR = '1'
    $versionLog = Join-Path $run '00-toolchain.log'
    Invoke-AhvrCompiler $lean @('--version') $versionLog
    $version = [IO.File]::ReadAllText($versionLog).Trim()
    if ($version -notmatch 'version 4\.33\.0, x86_64-w64-windows-gnu, commit d8b18978322de05a8f3dba51ef03cf5461676c17\b') {
        throw "Unexpected compiler: $version"
    }
    $lakeLock = Get-Content -LiteralPath (Join-Path $packageProject 'lake-manifest.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $pins = @($lakeLock.packages | Where-Object { $_.type -ceq 'git' })
    if (@($pins | Where-Object { $_.name -ceq 'mathlib' -and $_.rev -ceq $m.mathlib }).Count -ne 1) {
        throw 'Wrong mathlib revision in overlay lock.'
    }
    $git = Get-Command git -CommandType Application -ErrorAction Stop | Select-Object -First 1
    $cache = Get-AhvrPackageDirectory (Join-Path $base '.lake/packages')
    Assert-AhvrPackageRevisions $cache $pins $git.Source
    Install-PntSources $packageProject $project $m.files (Join-Path $work 'owned-files.json')
    Set-PntPackageCache $project $cache

    Push-Location -LiteralPath $project
    $pushed = $true
    [Console]::WriteLine("AHVR_PNT_LOCAL_BUILD | logs=$run")
    $flags = @('--keep-toolchain','--no-cache','--verbose','--no-ansi','--log-level=info','build')
    if ($ArithmeticBridge -or $ZeroCount) {
        if ($ZeroCount) {
            $targetName = 'zero-count'
            $audit = 'audit/ZeroCount.lean'
            $module = [string]$m.zeroCountModule
            $expectedModule = 'AHVRPrimeCount'
            $entries = @($m.zeroCountEndpoints)
            $marker = 'LOCAL_AHVR_PNT_ZERO_COUNT_BUILD_AND_AXIOMS_PASS'
            $scope = 'AHVR dyadic zero count and reconstruction under a truncated explicit formula'
        } else {
            $targetName = 'arithmetic-bridge'
            $audit = 'audit/ArithmeticBridge.lean'
            $module = [string]$m.arithmeticBridgeModule
            $expectedModule = 'AHVRPrimeExplicitFormula'
            $entries = @($m.arithmeticBridgeEndpoints)
            $marker = 'LOCAL_AHVR_PNT_ARITHMETIC_BRIDGE_BUILD_AND_AXIOMS_PASS'
            $scope = 'arithmetic reductions under their declared analytic hypotheses'
        }
        if ($module -cne $expectedModule -or $entries.Count -ne 4 -or
            @($entries | Sort-Object -Unique).Count -ne $entries.Count -or
            $entries -ccontains $headline -or $entries -ccontains $moments) {
            throw "Invalid $targetName audit contract."
        }
        $targetBuildLog = Join-Path $run "01-$targetName-build.log"
        $targetAuditLog = Join-Path $run "02-$targetName-audit.log"
        Invoke-AhvrCompiler $lake ($flags + @('+' + $module)) $targetBuildLog
        $targetObjectHash = Get-PntOleanHash $project $module
        Invoke-AhvrCompiler $lake @('--keep-toolchain','--no-ansi','env','lean',$audit) $targetAuditLog
        $targetReport = Read-AhvrAxioms $targetAuditLog $entries
        $targetReceipt = [ordered]@{
            result = $marker
            mode = 'Local'
            scope = $scope
            lean = $version
            mathlib = $m.mathlib
            processorBudget = [int]$env:LEAN_NUM_THREADS
            rootModule = $module
            rootOleanSha256 = $targetObjectHash
            manifestSha256 = (Get-AhvrStageHash $mPath)
            buildLogSha256 = (Get-AhvrStageHash $targetBuildLog)
            auditLogSha256 = (Get-AhvrStageHash $targetAuditLog)
            auditSourceSha256 = (Get-AhvrStageHash (Join-Path $project $audit))
            endpointsAudited = $targetReport.Count
            axioms = $targetReport
        }
        $targetPath = Join-Path $run "$targetName-receipt.json"
        Write-PntAtomicText $targetPath ($targetReceipt | ConvertTo-Json -Depth 7)
        [Console]::WriteLine("$marker | $targetPath")
        exit 0
    }
    $momentsBuildLog = Join-Path $run '01-moments-build.log'
    Invoke-AhvrCompiler $lake ($flags + @('+' + $m.momentsModule)) $momentsBuildLog
    $momentsObjectHash = Get-PntOleanHash $project $m.momentsModule
    $momentsAuditLog = Join-Path $run '02-moments-audit.log'
    Invoke-AhvrCompiler $lake @('--keep-toolchain','--no-ansi','env','lean','audit/Moments.lean') $momentsAuditLog
    $momentsReport = Read-AhvrAxioms $momentsAuditLog @($moments)
    $momentsReceipt = [ordered]@{
        result = 'LOCAL_AHVR_PNT_PRIME_POWER_MOMENTS_BUILD_AND_AXIOMS_PASS'
        mode = 'Local'
        scope = 'prime-power moments theorem from ArithmeticHilbertVectorResolvent'
        lean = $version
        mathlib = $m.mathlib
        processorBudget = [int]$env:LEAN_NUM_THREADS
        headline = $moments
        rootModule = $m.momentsModule
        rootOleanSha256 = $momentsObjectHash
        manifestSha256 = (Get-AhvrStageHash $mPath)
        buildLogSha256 = (Get-AhvrStageHash $momentsBuildLog)
        auditLogSha256 = (Get-AhvrStageHash $momentsAuditLog)
        signatureSha256 = (Get-AhvrStageHash (Join-Path $project 'audit/Moments.lean'))
        axioms = $momentsReport
    }
    $momentsReceiptPath = Join-Path $run 'moments-receipt.json'
    Write-PntAtomicText $momentsReceiptPath ($momentsReceipt | ConvertTo-Json -Depth 7)
    [Console]::WriteLine("$($momentsReceipt.result) | $momentsReceiptPath")

    $buildLog = Join-Path $run '04-build.log'
    $targets = @($m.modules | ForEach-Object { '+' + $_ })
    Invoke-AhvrCompiler $lake ($flags + $targets) $buildLog
    $artifacts = [ordered]@{}
    foreach ($mod in $m.modules) {
        $artifacts[$mod] = Get-PntOleanHash $project $mod
    }

    $componentLog = Join-Path $run '05-components.log'
    Invoke-AhvrCompiler $lake @('--keep-toolchain','--no-ansi','env','lean','audit/Components.lean') $componentLog
    $reports = Read-AhvrAxioms $componentLog @($m.components)
    $receipt = [ordered]@{
        result = 'LOCAL_AHVR_PNT_COMPONENTS_BUILD_AND_AXIOMS_PASS'
        mode = 'Local'
        scope = 'component declarations only'
        lean = $version
        mathlib = $m.mathlib
        processorBudget = [int]$env:LEAN_NUM_THREADS
        momentsReceiptSha256 = (Get-AhvrStageHash $momentsReceiptPath)
        manifestSha256 = (Get-AhvrStageHash $mPath)
        buildLogSha256 = (Get-AhvrStageHash $buildLog)
        componentLogSha256 = (Get-AhvrStageHash $componentLog)
        modules = $artifacts
        componentAxioms = $reports
    }
    Write-PntAtomicText (Join-Path $run 'components-receipt.json') ($receipt | ConvertTo-Json -Depth 7)
    [Console]::WriteLine("$($receipt.result) | $(Join-Path $run 'components-receipt.json')")

    $hasUpstream = $null -ne $m.PSObject.Properties['upstream']
    if ($hasUpstream) {
        Install-PntUpstream $PSScriptRoot $work $project $m.upstream $run
    }
    $fullLog = Join-Path $run '07-full-build.log'
    Invoke-AhvrCompiler $lake ($flags + @('+' + $m.fullModule)) $fullLog
    $fullObjectHash = Get-PntOleanHash $project $m.fullModule
    $closureLog = Join-Path $run '08-closure.log'
    Invoke-AhvrCompiler $lake @('--keep-toolchain','--no-ansi','env','lean','audit/Closure.lean') $closureLog
    $closure = Read-AhvrAxioms $closureLog @($headline)
    $receipt.result = 'LOCAL_AHVR_PNT_RECONSTRUCTION_BUILD_AND_AXIOMS_PASS'
    $receipt.scope = 'requested theorem from ArithmeticHilbertVectorResolvent'
    $receipt['headline'] = $headline
    $receipt['headlineAxioms'] = $closure
    $receipt['fullBuildLogSha256'] = Get-AhvrStageHash $fullLog
    $receipt['fullModule'] = $m.fullModule
    $receipt['fullModuleOleanSha256'] = $fullObjectHash
    $receipt['closureLogSha256'] = Get-AhvrStageHash $closureLog
    $receipt['closureSignatureSha256'] = Get-AhvrStageHash (Join-Path $project 'audit/Closure.lean')
    if ($hasUpstream) { $receipt['upstream'] = $m.upstream }
    $receiptPath = Join-Path $run 'receipt.json'
    Write-PntAtomicText $receiptPath ($receipt | ConvertTo-Json -Depth 7)
    [Console]::WriteLine("$($receipt.result) | $receiptPath")
    $exitCode = 0
} catch {
    $msg = "error: $($_.Exception.Message) | logs=$run"
    [Console]::Error.WriteLine($msg)
    if ($null -ne $errors) { $errors.WriteLine($msg) }
} finally {
    if ($pushed) { Pop-Location }
    if ($null -ne $baseLock) { $baseLock.Dispose() }
    if ($null -ne $lock) { $lock.Dispose() }
    if ($null -ne $errors) { $errors.Dispose() }
}
exit $exitCode
