# Run from Windows PowerShell 5.1. Only the CLI child process is started.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$entryPoint = Join-Path $root 'AutoLens.ps1'
$windowsPowerShell = (Get-Command powershell.exe -CommandType Application).Source
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
$fixture = Join-Path $tempRoot ('AutoLens_Inspect_' + [guid]::NewGuid().ToString('N'))
$config = Join-Path $fixture 'request.json'
$missingHome = Join-Path $fixture 'missing CODE V'
$searchOutput = Join-Path $fixture 'search output'

function Assert-Inspect([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function Invoke-TestCli([string]$Mode) {
    $stderr = Join-Path $fixture 'stderr.txt'
    $cliArguments = @('-NoProfile', '-NonInteractive', '-ExecutionPolicy', 'RemoteSigned', '-File', $entryPoint,
                      '-Mode', $Mode, '-Config', $config, '-OutDir', $searchOutput)
    # Windows PowerShell wraps redirected native standard error in ErrorRecords.
    # Retain both streams and evaluate the CLI's actual exit code.
    $ErrorActionPreference = 'Continue'
    $stdout = & $windowsPowerShell @cliArguments 2> $stderr
    $code = $LASTEXITCODE
    return [pscustomobject]@{
        Code = $code
        Output = $stdout -join [Environment]::NewLine
        ErrorText = Get-Content -LiteralPath $stderr -Raw
    }
}

function Get-Inspection {
    $run = Invoke-TestCli 'Inspect'
    Assert-Inspect ($run.Code -eq 0) "Inspect exited with $($run.Code). $($run.ErrorText)"
    return ($run.Output | ConvertFrom-Json -ErrorAction Stop)
}

$document = [ordered]@{
    schema_version = 1
    document_type = 'optical_design_requirements'
    project = 'offline inspect fixture'
    system = @{ max_lens_elements = 4 }
    first_order = @{ codev_signed_efl_target_mm = 50; paraxial_f_number_derived = 5; design_half_field_deg = 5 }
    spectrum = @{ wavelengths_nm = @(550); reference_index_1_based = 1 }
    offline_fixture_requirement = 42
    search = @{ codev_home = 'missing CODE V'; seed_dirs = @() }
}

[void][IO.Directory]::CreateDirectory($fixture)
try {
    $document | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $config -Encoding UTF8
    $empty = Get-Inspection
    Assert-Inspect ($empty.name -eq $document.project -and $empty.signed_efl_mm -eq 50) 'Normalized request fields are missing.'
    Assert-Inspect ($empty.codev_home -eq $missingHome) 'Inspection did not report the resolved CODE V home.'
    Assert-Inspect ($empty.codev_executable_found -is [bool] -and -not $empty.codev_executable_found) 'Inspection did not identify the missing executable.'
    Assert-Inspect ($empty.candidates -is [array] -and $empty.candidates.Count -eq 0 -and $empty.counts.Accepted -eq 0) 'Expected an empty candidate array and zero accepted entries.'
    Assert-Inspect ($empty.catalog_exclusion_counts.DATABASE_NOT_FOUND -eq 1 -and $empty.catalog_exclusion_counts.DIRECTORY_NOT_FOUND -eq 1) 'Missing catalog sources should have individual reason counts.'
    Assert-Inspect (@($empty.warnings -match 'offline_fixture_requirement').Count -eq 1) 'Inspection lost the original request warning.'

    $seedDir = Join-Path $fixture 'local seeds'
    [void][IO.Directory]::CreateDirectory($seedDir)
    @'
RDM;LEN
TITLE 'Offline singlet'
DIM M
FNO 5
WL 550
XAN 0 0
YAN 0 5
SO 0 1e13
S 50 3 BK7_SCHOTT
STO
S -50 47 AIR
SI 0 0
GO
'@ | Set-Content -LiteralPath (Join-Path $seedDir 'singlet.seq') -Encoding ASCII
    $document.search.seed_dirs = @('local seeds', 'missing extra seeds')
    $document | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $config -Encoding UTF8
    $seeded = Get-Inspection
    Assert-Inspect ($seeded.counts.Accepted -eq 1 -and $seeded.candidates.Count -eq 1) 'Expected one accepted local candidate.'
    $candidate = $seeded.candidates[0]
    Assert-Inspect ($candidate.Title -eq 'Offline singlet' -and $candidate.SourceType -eq 'static_seq' -and $candidate.Elements -eq 1) 'Local static SEQ was omitted or misidentified.'
    Assert-Inspect ($seeded.catalog_exclusion_counts.DIRECTORY_NOT_FOUND -eq 2) 'Missing directory counts were not aggregated.'
    Assert-Inspect (-not (Test-Path -LiteralPath $searchOutput)) 'Inspect created a search output directory.'

    $search = Invoke-TestCli 'Search'
    Assert-Inspect ($search.Code -ne 0 -and $search.ErrorText -match 'CODE V executable not found') 'Search must fail at the installation check.'

    $document.first_order.codev_signed_efl_target_mm = 0
    $document | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $config -Encoding UTF8
    $invalid = Invoke-TestCli 'Inspect'
    Assert-Inspect ($invalid.Code -ne 0) 'Inspect accepted a request with zero focal length.'

    # File-presence fixture for Inspect only. Search is never called with this tree.
    $document.first_order.codev_signed_efl_target_mm = 50
    $document.search.seed_dirs = @('local seeds')
    $document | ConvertTo-Json -Depth 10 | Set-Content -LiteralPath $config -Encoding UTF8
    $lensDir = Join-Path $missingHome 'lens'
    [void][IO.Directory]::CreateDirectory($lensDir)
    [IO.File]::WriteAllText((Join-Path $lensDir 'patent.dat'), 'File')
    [IO.File]::WriteAllBytes((Join-Path $missingHome 'codevm.exe'), [byte[]]@())
    $installed = Get-Inspection
    Assert-Inspect ($installed.codev_executable_found -eq $true -and $installed.counts.Accepted -eq 1) 'Inspection did not preserve catalog preview with an executable present.'
    Assert-Inspect ($null -ne $installed.catalog_exclusion_counts -and @($installed.catalog_exclusion_counts.PSObject.Properties).Count -eq 0) 'An intact catalog should have an empty reason map.'
    'Offline CLI inspection tests passed.'
}
finally {
    $absoluteFixture = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($absoluteFixture) -eq $tempRoot -and
        [IO.Path]::GetFileName($absoluteFixture) -match '^AutoLens_Inspect_[a-f0-9]{32}$') {
        Remove-Item -LiteralPath $absoluteFixture -Recurse -Force
    }
}
