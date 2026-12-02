# Scheduler regression with simulated native stages. No CODE V session or optical evidence is produced.
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
foreach ($module in @('engine.ps1','request.ps1','search.ps1','selection.ps1','refinement.ps1')) {
    . (Join-Path $root $module)
}
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
$fixture = Join-Path $tempRoot ('ALRefinementTest_' + [guid]::NewGuid().ToString('N'))
$script:AL2Clock = [Diagnostics.Stopwatch]::StartNew()
$script:seen = New-Object 'Collections.Generic.List[string]'
$script:behaviors = @{}
$script:case = 0
$script:currentId = ''

function Assert-Portfolio([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function New-TestMeasurement([double]$Violation) {
    return [pscustomobject]@{
        Prescription = [pscustomobject]@{lenses=@([pscustomobject]@{index=1})}
        structure = [pscustomobject]@{status='usable'; usable=$true; checks=@(); violations=@()}
        Constraints = @([pscustomobject]@{path='mechanical.fixture'; target=1; status=$(if ($Violation -gt 0) {'fail'} else {'pass'}); violation=$Violation})
        Metrics = [pscustomobject]@{wavefront=@([pscustomobject]@{valid=$true; rms_waves=1})}
        Errors = @()
    }
}
function New-TestCandidate([string]$Id, [double]$Violation, [string]$Behavior='improve', [switch]$NoSnapshot) {
    $directory = Join-Path (Join-Path $fixture $script:case) $Id
    [void][IO.Directory]::CreateDirectory($directory)
    $measurement = New-TestMeasurement $Violation
    Write-ALJson $measurement (Join-Path $directory 'baseline.json')
    if (-not $NoSnapshot) { [IO.File]::WriteAllText((Join-Path $directory 'search_state.len'), 'scheduler fixture') }
    $score = Get-AL2MeasurementScore $measurement
    $script:behaviors[$Id] = $Behavior
    return [pscustomobject]@{
        id=$Id; title=$Id; directory=$directory; measurement=$measurement
        status=$(if ($Violation -gt 0) {'constraint_failed'} else {'feasible'}); warnings=@(); errors=@()
        files=[pscustomobject]@{lens='fixture'; sequence=''; measurement=''}; verification=$null
        baseline_score=$score; score=$score; improvement=$null; screening_score=$score; screening_rank=2
        stages=@([pscustomobject]@{index=1; refinement=$false})
        search_state=[pscustomobject]@{best_screening_measurement='baseline.json'; anchor_measurement='baseline.json'; working_measurement='baseline.json'; working_lens='search_state.len'; attempts=0}
    }
}
function New-TestSpec([int]$Rounds, [int]$Keep=2) {
    return [pscustomobject]@{
        max_rms_wavefront_waves=2; wavelengths_nm=@(550); unverified_requirements=@()
        image_quality=[pscustomobject]@{system_mtf_at_nyquist_min=0.2}
        search_options=[pscustomobject]@{refinement_rounds=$Rounds; keep_top=$Keep; optimization_cycles=1; max_stage_seconds=5; time_budget_s=1000}
    }
}
function Start-TestCase {
    $script:case++; $script:currentId=''; $script:seen.Clear(); $script:behaviors.Clear()
    $script:restoreFailure=$false
}
function Set-AL2Status {}
function Write-AL2Log {}
function Set-AL2OpticalSettings {}
function Sync-AL4CandidateArtifacts {}
function Invoke-AL2Command([string]$Text) {
    if ($script:restoreFailure) { $script:restoreFailure=$false; throw 'fixture restore error' }
}
function New-AL2OptimizationSequence($Spec,$Prescription,$Mode,[string]$Path,$FieldFraction,$WavelengthIndex) {
    $script:currentId = [IO.Path]::GetFileName([IO.Path]::GetDirectoryName($Path))
    $script:seen.Add($script:currentId)
}
function Invoke-AL2AsyncCommand($Text,$TimeoutSeconds) {
    switch ($script:behaviors[$script:currentId]) {
        'cancel' { throw 'AUTOLENS_CANCELLED' }
        'fatal' { $script:restoreFailure=$true; throw 'fixture native error' }
    }
    return [pscustomobject]@{seconds=0.001; output='AUTOLENS_OPT_RETURNED 1 0'}
}
function Measure-AL2Screen($Spec,$Directory) {
    $current = [double]$Candidate.measurement.Constraints[0].violation
    switch ($script:behaviors[$script:currentId]) {
        'stall' { return (New-TestMeasurement ($current + 0.1)) }
        'pass' { return (New-TestMeasurement 0) }
        default { return (New-TestMeasurement ($current - 0.05)) }
    }
}
function Save-AL2Lens([string]$Path,[switch]$Sequence) {
    [IO.File]::WriteAllText($Path, 'scheduler fixture')
}
function Update-AL3WorkingState($Candidate,$Spec,$Directory,$ProposedMeasurement,$MeasurementFile,$Mode,[bool]$AcceptedAsBest) {
    if ($AcceptedAsBest) { $Candidate.search_state.working_measurement=$MeasurementFile }
    return [pscustomobject]@{accept_working=$AcceptedAsBest}
}

try {
    Start-TestCase
    $a=New-TestCandidate A 1; $b=New-TestCandidate B 2; $c=New-TestCandidate C 3
    $pass=New-TestCandidate AlreadyPassed 0; $missing=New-TestCandidate MissingFile 0.1 -NoSnapshot
    $source=[pscustomobject]@{}
    Invoke-AL2RefinementPortfolio @($c,$missing,$b,$pass,$a) (New-TestSpec 5) $source
    Assert-Portfolio (($script:seen -join ',') -eq 'A,B,A,B,A') 'Ranking, eligibility or fair alternation changed.'
    Assert-Portfolio ($source.refinement.rounds_attempted -eq 5 -and $source.refinement.stop_reason -eq 'round_budget') 'Shared round cap was not enforced.'
    $aStages=@($a.stages | Where-Object refinement)
    Assert-Portfolio (($aStages.phase -join ',') -eq 'native_wavefront,direct_mtf,native_wavefront') 'Candidate-local mode rotation restarted.'
    Assert-Portfolio (($aStages.index -join ',') -eq '2,3,4' -and ($aStages.portfolio_round -join ',') -eq '1,3,5') 'Stage files or global round numbers overlap.'

    Start-TestCase
    $a=New-TestCandidate A 1 'stall'; $b=New-TestCandidate B 2
    $source=[pscustomobject]@{}
    Invoke-AL2RefinementPortfolio @($a,$b) (New-TestSpec 6) $source
    Assert-Portfolio (($script:seen -join ',') -eq 'A,B,A,B,B,B') 'Rounds from a stalled candidate were not reassigned.'
    Assert-Portfolio ($source.refinement.candidates[0].stop_reason -eq 'no_progress' -and $a.stages[-1].consecutive_no_improvement -eq 2) 'Stall count did not survive alternation.'
    Assert-Portfolio ($source.refinement.candidates[1].rounds_attempted -eq 4) 'The remaining candidate did not consume available rounds.'

    Start-TestCase
    $a=New-TestCandidate A 1 'pass'; $b=New-TestCandidate B 2 'fatal'; $c=New-TestCandidate C 3
    $source=[pscustomobject]@{}
    Invoke-AL2RefinementPortfolio @($a,$b,$c) (New-TestSpec 5 3) $source
    Assert-Portfolio (($script:seen -join ',') -eq 'A,B,C,C,C') 'Meeting targets or a native restore error should release later turns.'
    Assert-Portfolio ($source.refinement.candidates[0].stop_reason -eq 'screening_targets_met' -and $null -eq $a.verification -and $a.status -ne 'feasible') 'Screening must not grant independent verification.'
    Assert-Portfolio ($source.refinement.candidates[1].stop_reason -eq 'restore_failed') 'A failed restore was retried.'

    Start-TestCase
    $a=New-TestCandidate A 1; $b=New-TestCandidate B 2
    $a.search_state.working_measurement='missing_working_measurement.json'
    $source=[pscustomobject]@{}
    Invoke-AL2RefinementPortfolio @($a,$b) (New-TestSpec 3) $source
    Assert-Portfolio (($script:seen -join ',') -eq 'B,B,B') 'A preparation error used up native rounds or stopped another candidate.'
    Assert-Portfolio ($source.refinement.candidates[0].stop_reason -eq 'refinement_error' -and $source.refinement.candidates[0].rounds_attempted -eq 0) 'A missing measurement was not distinguished from a started round.'

    Start-TestCase
    $a=New-TestCandidate A 1 'stall'
    $source=[pscustomobject]@{}
    Invoke-AL2RefinementPortfolio @($a) (New-TestSpec 8) $source
    Assert-Portfolio ($source.refinement.rounds_attempted -eq 2 -and $source.refinement.stop_reason -eq 'all_candidates_stopped') 'Single-candidate no-progress bound changed.'
    $spec=New-TestSpec 4; $spec.search_options.time_budget_s=30
    $b=New-TestCandidate B 2
    Invoke-AL2RefinementPortfolio @($b) $spec $source
    Assert-Portfolio ($source.refinement.rounds_attempted -eq 0 -and $source.refinement.stop_reason -eq 'verification_time_reserved') 'Verification reserve was consumed.'
    Invoke-AL2RefinementPortfolio @($b) (New-TestSpec 0) $source
    Assert-Portfolio ($source.refinement.rounds_attempted -eq 0 -and $source.refinement.stop_reason -eq 'disabled') 'Zero round budget did work.'

    Start-TestCase
    $a=New-TestCandidate A 1 'cancel'; $b=New-TestCandidate B 2
    $source=[pscustomobject]@{}; $cancelled=$false
    try { Invoke-AL2RefinementPortfolio @($a,$b) (New-TestSpec 4) $source }
    catch { if ($_.Exception.Message -ne 'AUTOLENS_CANCELLED') { throw }; $cancelled=$true }
    Assert-Portfolio ($cancelled -and ($script:seen -join ',') -eq 'A' -and $source.refinement.rounds_attempted -eq 1) 'Cancellation did not stop the portfolio and preserve the interrupted round.'
    'Refinement portfolio tests passed.'
} finally {
    $absolute = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($absolute) -eq $tempRoot -and [IO.Path]::GetFileName($absolute) -match '^ALRefinementTest_[a-f0-9]{32}$' -and [IO.Directory]::Exists($absolute)) {
        Remove-Item -LiteralPath $absolute -Recurse -Force
    }
}
