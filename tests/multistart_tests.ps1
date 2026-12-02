# Windows PowerShell 5.1. Run the real source discovery, static reader, patent
# importer and queue builder. Only the optical generator is replaced with a
# prepared SEQ so the priority checks are independent of timing and ray tracing.
[CmdletBinding()]
param()

$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
foreach ($module in @('engine.ps1','request.ps1','catalog.ps1','search.ps1')) {
    . (Join-Path $root $module)
}
$tempParent = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
$fixtureName = 'AutoLens multistart ' + [Guid]::NewGuid().ToString('N')
$fixture = Join-Path $tempParent $fixtureName

function Assert-Queue([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}

function New-TestPrescription([int]$Radius) {
    return @"
RDM; LEN
TITLE 'Queue fixture'
DIM M
FNO 5
WL 656.3 546.1 486.1
XAN 0 0
YAN 0 5
SO 0 1E12
S $Radius 3 BK7_SCHOTT
STO
S -52 45
SI 0 0
GO
"@
}

function Get-AL2GeneratedSeeds($Spec, $OutDir, $Count, $TimeBudgetSeconds) {
    [void][IO.Directory]::CreateDirectory($OutDir)
    $path = Join-Path $OutDir 'generated.seq'
    $text = New-TestPrescription 59
    [IO.File]::WriteAllText($path, $text)
    return [pscustomobject]@{Id='generated_fixture'; Title='generated'; SourceType='generated'; SourcePath=$path; PrescriptionText=$text; VariantIndex=0}
}

function Get-TestQueue {
    param([int]$Limit, [string[]]$Files=@(), [string[]]$Dirs=@(), [int]$Variants=0,
          [switch]$Generate, [switch]$FixedMaterials, [string]$Installation=$emptyInstallation)
    $options = [pscustomobject]@{max_candidates=$Limit; seed_files=$Files; seed_dirs=$Dirs;
        discover_project_seeds=$false; generated_candidates=[int]$Generate.IsPresent;
        material_variants=$Variants; time_budget_s=60}
    $spec = [pscustomobject]@{efl_mm=50; f_number=5; half_field_deg=5; wavelengths_nm=@(656.3,546.1,486.1);
        max_elements=4; codev_home=$Installation; search_options=$options;
        materials=[pscustomobject]@{fixed_material_sequence_required=$FixedMaterials.IsPresent}}
    $request = [pscustomobject]@{Spec=$spec; Requirements=[pscustomobject]@{}}
    $result = Get-AL2Sources -Request $request -Directory $fixture
    $entries = @($result.Entries)
    $audit = @($result.Summary.queue_selection)
    Assert-Queue ($entries.Count -le $Limit -and $result.Summary.queued -eq $entries.Count) 'Queue exceeds its budget or disagrees with its summary.'
    Assert-Queue ($audit.Count -eq $entries.Count) 'Queue audit length differs from the selected queue.'
    for ($i=0; $i -lt $entries.Count; $i++) {
        Assert-Queue ($audit[$i].slot -eq $i+1 -and $audit[$i].id -ceq $entries[$i].Id) 'Audit slot or ID differs from the executed queue.'
        Assert-Queue ($audit[$i].source_type -eq $entries[$i].SourceType -and $audit[$i].source -eq $entries[$i].SourcePath) 'Audit omitted source provenance.'
        Assert-Queue ($audit[$i].variant_index -eq [int]$entries[$i].VariantIndex) 'Audit reports a wrong variant index.'
    }
    return $result
}

function Assert-SourceOrder($Result, [string[]]$Expected) {
    $actual = @(foreach ($entry in $Result.Entries) {
        [IO.Path]::GetFileName($entry.SourcePath) + '#' + [int]$entry.VariantIndex
    })
    Assert-Queue (($actual -join ',') -ceq ($Expected -join ',')) ("Expected " + ($Expected -join ', ') + " but selected " + ($actual -join ', '))
}

[void][IO.Directory]::CreateDirectory($fixture)
try {
    $emptyInstallation = Join-Path $fixture 'empty installation'
    $seedDir = Join-Path $fixture 'static seeds'
    [void][IO.Directory]::CreateDirectory($emptyInstallation)
    [void][IO.Directory]::CreateDirectory($seedDir)
    $first = Join-Path $seedDir 'a_first.seq'
    $copy = Join-Path $seedDir 'b_copy.seq'
    $other = Join-Path $seedDir 'z_other.seq'
    [IO.File]::WriteAllText($first, (New-TestPrescription 52))
    [IO.File]::Copy($first, $copy)
    [IO.File]::WriteAllText($other, (New-TestPrescription 53))
    $result = Get-TestQueue -Limit 2 -Files $first -Dirs $seedDir
    Assert-SourceOrder $result @('a_first.seq#0','z_other.seq#0')
    Assert-Queue ($result.Summary.duplicate_sources_skipped -eq 2) 'Did not account for both duplicate static sources.'
    Assert-Queue (($result.Summary.queue_selection.origin -join ',') -eq 'seed_files,catalog') 'The explicit source lost priority to its catalog copy.'
    Write-Output 'PASS explicit SEQ, catalog copies and budget backfill'

    # The tab-separated mock catalog stores two distinct records in one cmb file.
    $patentHome = Join-Path $fixture 'patent installation'
    $lensDir = Join-Path $patentHome 'lens'
    [void][IO.Directory]::CreateDirectory($lensDir)
    $header = @('File','Spe','OBJ','IMG','ZoomR','#_El','F/num','FOV','Patent','Appl') -join "`t"
    $row1 = @('or00001','VIS','INF','FIN','1','1','5','5','fixture1','TEST') -join "`t"
    $row2 = @('or00002','VIS','INF','FIN','1','1','5','5','fixture2','TEST') -join "`t"
    [IO.File]::WriteAllLines((Join-Path $lensDir 'patent.dat'), [string[]]@($header,$row1,$row2))
    $fragments = @(foreach ($pair in @(@('or00001',54),@('or00002',55))) {
        foreach ($line in ((New-TestPrescription $pair[1]) -split '\r?\n')) {
            $pair[0] + "_`t" + $line
        }
    })
    [IO.File]::WriteAllLines((Join-Path $lensDir 'cmb01.dat'), [string[]]$fragments)
    $result = Get-TestQueue -Limit 2 -Installation $patentHome
    Assert-Queue (($result.Entries.Id -join ',') -eq 'patent_or00001,patent_or00002') 'Distinct patent records sharing a container were merged.'
    Assert-Queue ($result.Summary.duplicate_sources_skipped -eq 0) 'Distinct patent records counted as duplicates.'
    Write-Output 'PASS independent patent records sharing one data file'

    # Content-distinct opaque LEN markers suffice for discovery and hashing.
    # No file is restored into an optical engine.
    $nativeDir = Join-Path $fixture 'native seeds'
    [void][IO.Directory]::CreateDirectory($nativeDir)
    $a = Join-Path $nativeDir 'A.len'
    $b = Join-Path $nativeDir 'B.len'
    [IO.File]::WriteAllBytes($a, [byte[]]@(10,20,30))
    [IO.File]::WriteAllBytes($b, [byte[]]@(11,21,31))
    $originals = @($a,$b)
    $expected = @('A.len#0','B.len#0','A.len#1','B.len#1')
    for ($limit=1; $limit -le 4; $limit++) {
        $result = Get-TestQueue -Limit $limit -Files $originals -Variants 2
        Assert-SourceOrder $result @($expected | Select-Object -First $limit)
        Write-Output "PASS two explicit LEN parents under budget $limit"
    }
    $audit = @($result.Summary.queue_selection)
    Assert-Queue ($audit[2].base_id -ceq $audit[0].id -and $audit[3].base_id -ceq $audit[1].id) 'Restart audit identifies the wrong parent.'
    Assert-Queue (($audit.origin -join ',') -eq 'seed_files,seed_files,material_restart,material_restart') 'Restart audit lost the distinction between input and variant.'

    $result = Get-TestQueue -Limit 4 -Files $originals -Variants 2 -FixedMaterials
    Assert-SourceOrder $result @('A.len#0','B.len#0')
    Write-Output 'PASS fixed material sequence blocks all restarts'

    $result = Get-TestQueue -Limit 3 -Files $a -Dirs $seedDir -Variants 2
    Assert-SourceOrder $result @('A.len#0','A.len#1','A.len#2')
    Write-Output 'PASS sole explicit LEN keeps successive restarts ahead of fallback catalog'

    $expected = @('A.len#0','generated.seq#0','B.len#0','A.len#1','B.len#1')
    for ($limit=1; $limit -le 5; $limit++) {
        $result = Get-TestQueue -Limit $limit -Files $originals -Generate -Variants 2
        Assert-SourceOrder $result @($expected | Select-Object -First $limit)
        Write-Output "PASS explicit and generated priority under budget $limit"
    }
    $result = Get-TestQueue -Limit 1 -Dirs $seedDir -Generate
    Assert-SourceOrder $result @('generated.seq#0')
    Assert-Queue ($result.Summary.queue_selection[0].origin -eq 'generator') 'Generated-first queue lost its origin.'
    Write-Output 'PASS generated seed precedes ordinary static catalog'

    $result = Get-TestQueue -Limit 2 -Dirs $nativeDir -Files $b
    Assert-SourceOrder $result @('B.len#0','A.len#0')
    Assert-Queue (($result.Summary.queue_selection.origin -join ',') -eq 'seed_files,discovered_seed') 'Explicit and directory-discovered LEN sources are indistinguishable.'
    Assert-Queue ($result.Summary.duplicate_sources_skipped -eq 1) 'Repeated discovery of the explicit LEN is not recorded.'
    Write-Output 'PASS explicit and directory source provenance'
} finally {
    $resolved = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($resolved) -eq $tempParent -and [IO.Path]::GetFileName($resolved) -ceq $fixtureName) {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
