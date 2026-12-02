# Exercise the Windows PowerShell CLI with isolated run directories.
# The empty codevm.exe is only a path fixture. No lens or native session is used.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$entry = Join-Path (Split-Path $PSScriptRoot -Parent) 'AutoLens.ps1'
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$tempParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
$fixtureName = 'AutoLens run directories ' + [Guid]::NewGuid().ToString('N')
$fixture = Join-Path $tempParent $fixtureName

function Invoke-TestCli([string]$Mode, [string]$Config, [string]$OutDir) {
    $stdout = Join-Path $fixture 'cli.stdout.log'
    $stderr = Join-Path $fixture 'cli.stderr.log'
    $cliArgs = '-NoProfile -NonInteractive -STA -ExecutionPolicy RemoteSigned -File "{0}" -Mode {1} -Config "{2}" -OutDir "{3}"' -f $entry, $Mode, $Config, $OutDir
    $process = Start-Process -FilePath $powershell -ArgumentList $cliArgs -WindowStyle Hidden -PassThru -Wait -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    return [pscustomobject]@{ Code = $process.ExitCode; Output = [IO.File]::ReadAllText($stdout); Error = [IO.File]::ReadAllText($stderr) }
}

function Assert-RunTest([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Get-RunFingerprint([string]$Directory) {
    $files = @(Get-ChildItem -LiteralPath $Directory -File -Recurse -Force | Sort-Object FullName)
    return (@(foreach ($file in $files) {
        $file.FullName.Substring($Directory.Length) + ' ' + (Get-FileHash -LiteralPath $file.FullName).Hash
    }) -join "`n")
}

function Test-PreservedRun([string]$Name, [string]$Mode, [string]$Config, [string]$Directory, [bool]$ExpectSuccess = $false) {
    $before = Get-RunFingerprint $Directory
    $result = Invoke-TestCli $Mode $Config $Directory
    Assert-RunTest (($result.Code -eq 0) -eq $ExpectSuccess) ("$Name returned exit code " + $result.Code + '. ' + $result.Error)
    Assert-RunTest ((Get-RunFingerprint $Directory) -ceq $before) "$Name changed the existing run."
    Write-Output "PASS $Name"
}

[void][IO.Directory]::CreateDirectory($fixture)
try {
    $installation = Join-Path $fixture 'installation'
    $seeds = Join-Path $fixture 'empty seeds'
    [void][IO.Directory]::CreateDirectory($installation)
    [void][IO.Directory]::CreateDirectory($seeds)
    [IO.File]::WriteAllBytes((Join-Path $installation 'codevm.exe'), [byte[]]@())

    $example = Join-Path (Split-Path $PSScriptRoot -Parent) 'examples\YutongCup2026_Problem2_14mm.json'
    $request = [IO.File]::ReadAllText($example) | ConvertFrom-Json
    $request.search.codev_home = $installation
    $request.search.generated_candidates = 0
    $request.search.seed_dirs = @($seeds)
    $request.search.seed_files = @()
    $request.search.discover_project_seeds = $false
    $config = Join-Path $fixture 'request.json'
    [IO.File]::WriteAllText($config, ($request | ConvertTo-Json -Depth 64))
    $request.search.codev_home = Join-Path $fixture 'missing installation'
    $missingInstallation = Join-Path $fixture 'missing-installation.json'
    [IO.File]::WriteAllText($missingInstallation, ($request | ConvertTo-Json -Depth 64))
    $badConfig = Join-Path $fixture 'invalid.json'
    [IO.File]::WriteAllText($badConfig, '{')

    $completed = Join-Path $fixture 'completed'
    [void][IO.Directory]::CreateDirectory($completed)
    [IO.File]::WriteAllText((Join-Path $completed 'results.json'), '{"state":"completed"}')
    [IO.File]::WriteAllText((Join-Path $completed 'status.json'), '{"state":"completed","phase":"finished"}')
    Test-PreservedRun 'completed search' Search $config $completed
    Test-PreservedRun 'invalid search input' Search $badConfig $completed
    Test-PreservedRun 'missing search executable' Search $missingInstallation $completed
    Test-PreservedRun 'Inspect with OutDir' Inspect $config $completed $true
    Test-PreservedRun 'failed Inspect with OutDir' Inspect $badConfig $completed

    $running = Join-Path $fixture 'running'
    [void][IO.Directory]::CreateDirectory($running)
    [IO.File]::WriteAllText((Join-Path $running 'status.json'), '{"state":"running","phase":"sourcing"}')
    Test-PreservedRun 'started search before its first results' Search $config $running

    $locked = Join-Path $fixture 'locked'
    [void][IO.Directory]::CreateDirectory($locked)
    $lockPath = Join-Path $locked '.autolens.lock'
    $handle = [IO.File]::Open($lockPath, [IO.FileMode]::CreateNew, [IO.FileAccess]::Write, [IO.FileShare]::None)
    try {
        $result = Invoke-TestCli Search $config $locked
        Assert-RunTest ($result.Code -ne 0) 'A competing worker acquired the run directory.'
        $names = @(Get-ChildItem -LiteralPath $locked -Force | Select-Object -ExpandProperty Name)
        Assert-RunTest ($names.Count -eq 1 -and $names[0] -eq '.autolens.lock') 'A competing worker wrote to the active directory.'
        Write-Output 'PASS simultaneous ownership before first status'
    } finally {
        $handle.Dispose()
    }

    . (Join-Path (Split-Path $entry -Parent) 'gui.ps1')
    $guiRequest = [IO.File]::ReadAllText($config)
    $prepared = New-ALGuiRunDirectory -Root $fixture -Json $guiRequest
    $snapshot = Join-Path $prepared 'effective_request.json'
    $secondRequest = [IO.File]::ReadAllText($missingInstallation)
    $secondRun = New-ALGuiRunDirectory -Root $fixture -Json $secondRequest
    Assert-RunTest ($secondRun -ne $prepared) 'Two GUI launches share a directory.'
    Assert-RunTest ([IO.File]::ReadAllText($snapshot) -ceq $guiRequest) 'The first GUI snapshot changed.'
    Assert-RunTest ([IO.File]::ReadAllText((Join-Path $secondRun 'effective_request.json')) -ceq $secondRequest) 'The second GUI snapshot is incomplete.'
    Assert-RunTest ([IO.File]::ReadAllText((Join-Path $fixture 'spec.json')) -ceq $secondRequest) 'The latest GUI request is incomplete.'
    Write-Output 'PASS separate GUI snapshots and latest request'
    foreach ($name in @('worker.stdout.log','worker.stderr.log','cancel.request')) {
        [IO.File]::WriteAllText((Join-Path $prepared $name), $name)
    }
    $snapshotHash = (Get-FileHash -LiteralPath $snapshot).Hash
    $result = Invoke-TestCli Search $snapshot $prepared
    Assert-RunTest ($result.Code -eq 0) ('GUI-prepared worker failed. ' + $result.Error + $result.Output)
    $report = [IO.File]::ReadAllText((Join-Path $prepared 'results.json')) | ConvertFrom-Json
    $status = [IO.File]::ReadAllText((Join-Path $prepared 'status.json')) | ConvertFrom-Json
    Assert-RunTest ($report.termination_reason -eq 'user_cancelled' -and $status.state -eq 'cancelled') 'The worker did not honor the queued cancellation.'
    Assert-RunTest ((Get-FileHash -LiteralPath $snapshot).Hash -eq $snapshotHash) 'The worker changed the GUI request.'
    foreach ($name in @('worker.stdout.log','worker.stderr.log')) {
        Assert-RunTest ([IO.File]::ReadAllText((Join-Path $prepared $name)) -ceq $name) "The worker changed $name."
    }
    Assert-RunTest (-not [IO.File]::Exists((Join-Path $prepared 'session.json'))) 'The cancelled worker opened an optical session.'
    Assert-RunTest (-not [IO.File]::Exists((Join-Path $prepared '.autolens.lock'))) 'The worker left its directory lock behind.'
    Write-Output 'PASS first GUI search with a queued cancellation'
} finally {
    $resolved = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($resolved) -eq $tempParent -and [IO.Path]::GetFileName($resolved) -ceq $fixtureName) {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
