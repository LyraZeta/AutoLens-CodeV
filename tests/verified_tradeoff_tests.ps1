# Pure selection tests. All numeric records are synthetic.
$ErrorActionPreference = 'Stop'
. (Join-Path (Split-Path $PSScriptRoot -Parent) 'selection.ps1')
$spec = [pscustomobject]@{
    fields_deg=@(0,3.5,5); wavelengths_nm=@(656.3,546.1,486.1); spectral_weights=@(1,2,1)
    reference_index=2; entrance_pupil_mm=5; max_rms_wavefront_waves=1
    search_options=[pscustomobject]@{verification_nrd=60}
}
function New-TradeoffFixture([string]$Id, [double]$Length, [double]$Worst) {
    $rows = @(foreach ($i in 1..3) {
        [pscustomobject]@{field=$i; field_deg=$spec.fields_deg[$i-1]; rms_waves=$Worst/$i; valid=$true; focus='common_nominal'; spectrum='current_WTW_polychromatic'}
    })
    $checks = @(foreach ($r in $rows) {
        [pscustomobject]@{field=$r.field; base_nrd=60; dense_nrd=120; base_rms_waves=$r.rms_waves; dense_rms_waves=$r.rms_waves*0.99}
    })
    return [pscustomobject]@{
        id=$Id; status='feasible'; files=@{lens='candidate.len'}
        measurement=[pscustomobject]@{
            structure=@{status='usable';usable=$true;violations=@()}; Prescription=@{lenses=@(@{index=1})}
            Errors=@(); Constraints=@(@{path='rms';status='pass';target=1;violation=0})
            Metrics=[pscustomobject]@{
                measurement_complete=$true; geometry=@{ttl_mm=$Length}; sampling=@{wavefront_nrd=60}; wavefront=$rows
                first_order=@{fields_deg=@(0,3.5,5); x_fields_deg=@(0,0,0); wavelengths_nm=@(656.3,546.1,486.1);
                    spectral_weights=@(1,2,1); reference_index=2; entrance_pupil_mm=5; aperture_check_mode=1; vignetting=@(0.0)*12}
            }
        }
        verification=[pscustomobject]@{
            completed=$true; sequence_roundtrip=$true; sampling_converged=$true; reloaded_len=$true; nrd=60
            wavefront_sampling_converged=$true; wavefront_checks=$checks
        }
    }
}
function Assert-Tradeoff([bool]$Condition,[string]$Message) { if (-not $Condition) { throw $Message } }
function Test-TradeoffRejected([string]$Name,[scriptblock]$Change) {
    $c = New-TradeoffFixture 'invalid' 50 0.2
    & $Change $c
    $r = Get-AL2VerifiedTradeoff @($c) $spec
    Assert-Tradeoff ($r.eligible_count -eq 0 -and $r.front.Count -eq 0) "Accepted invalid evidence: $Name"
    Write-Output "PASS $Name"
}

$r = Get-AL2VerifiedTradeoff @() $spec
Assert-Tradeoff ($r.front -is [array] -and $r.front.Count -eq 0 -and $r.eligible_count -eq 0) 'Missing empty frontier.'
Assert-Tradeoff (($r.objectives -join ',') -eq 'ttl_mm,worst_field_rms_waves') 'Unexpected objectives.'
Write-Output 'PASS empty result schema'

$candidates = @(
    (New-TradeoffFixture 'short-b' 38 0.30)
    (New-TradeoffFixture 'equal-rms-longer' 60 0.18)
    (New-TradeoffFixture 'longer-worse' 55 0.20)
    (New-TradeoffFixture 'equal-length-worse' 50 0.21)
    (New-TradeoffFixture 'sharp' 50 0.18)
    (New-TradeoffFixture 'short-a' 38 0.30)
)
[Array]::Reverse($candidates[4].measurement.Metrics.wavefront)
$r = Get-AL2VerifiedTradeoff $candidates $spec
Assert-Tradeoff ($r.eligible_count -eq 6 -and ($r.front.id -join ',') -eq 'short-a,short-b,sharp') 'Incorrect strict Pareto dominance or exact-tie ordering.'
Assert-Tradeoff ($r.front[2].ttl_mm -eq 50 -and $r.front[2].worst_field_rms_waves -eq 0.18) 'Returned a mean, last, or denser-sampling RMS instead of the worst verification-field value.'
[Array]::Reverse($candidates)
$rerun = Get-AL2VerifiedTradeoff $candidates $spec
Assert-Tradeoff (($r | ConvertTo-Json -Depth 4) -ceq ($rerun | ConvertTo-Json -Depth 4)) 'Frontier changed on reordering the same candidates.'
Write-Output 'PASS strict dominance, stable ties, shuffled fields and input order'

foreach ($flag in @('completed','reloaded_len','sequence_roundtrip','sampling_converged','wavefront_sampling_converged')) {
    Test-TradeoffRejected "missing verification $flag" { param($c) $c.verification.$flag=$false }
}
Test-TradeoffRejected 'failed structural gate despite cached feasible status' { param($c) $c.measurement.structure.usable=$false }
Test-TradeoffRejected 'missing public prescription' { param($c) $c.files.lens='' }
Test-TradeoffRejected 'conditional optical acceptance' { param($c) $c.measurement.Constraints[0].status='conditional' }
Test-TradeoffRejected 'incomplete measurement' { param($c) $c.measurement.Metrics.measurement_complete=$false }
Test-TradeoffRejected 'zero TTL' { param($c) $c.measurement.Metrics.geometry.ttl_mm=0 }
Test-TradeoffRejected 'missing TTL' { param($c) $c.measurement.Metrics.geometry.ttl_mm=$null }
Test-TradeoffRejected 'infinite TTL' { param($c) $c.measurement.Metrics.geometry.ttl_mm=[double]::PositiveInfinity }
Test-TradeoffRejected 'field missing' { param($c) $c.measurement.Metrics.wavefront=@($c.measurement.Metrics.wavefront[0..1]) }
Test-TradeoffRejected 'duplicate field index' { param($c) $c.measurement.Metrics.wavefront[1].field=1 }
Test-TradeoffRejected 'field index belongs to a different field angle' { param($c) $c.measurement.Metrics.wavefront[1].field_deg=4 }
Test-TradeoffRejected 'nonintegral field index' { param($c) $c.measurement.Metrics.wavefront[1].field=1.5 }
Test-TradeoffRejected 'invalid field flag' { param($c) $c.measurement.Metrics.wavefront[0].valid='false' }
Test-TradeoffRejected 'per-field refocus' { param($c) $c.measurement.Metrics.wavefront[0].focus='best_focus' }
Test-TradeoffRejected 'one-hot field measurement' { param($c) $c.measurement.Metrics.wavefront[0].spectrum='monochromatic' }
Test-TradeoffRejected 'unmeasured RMS' { param($c) $c.measurement.Metrics.wavefront[0].rms_waves=$null }
Test-TradeoffRejected 'nonfinite RMS' { param($c) $c.measurement.Metrics.wavefront[0].rms_waves=[double]::NaN }
Test-TradeoffRejected 'negative RMS' { param($c) $c.measurement.Metrics.wavefront[0].rms_waves=-1 }
Test-TradeoffRejected 'aperture mismatch' { param($c) $c.measurement.Metrics.first_order.entrance_pupil_mm=4 }
Test-TradeoffRejected 'disabled aperture checks' { param($c) $c.measurement.Metrics.first_order.aperture_check_mode=0 }
Test-TradeoffRejected 'vignetted launch pupil' { param($c) $c.measurement.Metrics.first_order.vignetting[1]=0.1 }
Test-TradeoffRejected 'different off-meridian view' { param($c) $c.measurement.Metrics.first_order.x_fields_deg[2]=1.5 }
Test-TradeoffRejected 'field setup mismatch' { param($c) $c.measurement.Metrics.first_order.fields_deg[0]=1 }
Test-TradeoffRejected 'wavelength mismatch' { param($c) $c.measurement.Metrics.first_order.wavelengths_nm[2]=480 }
Test-TradeoffRejected 'spectral weight mismatch' { param($c) $c.measurement.Metrics.first_order.spectral_weights[0]=3 }
Test-TradeoffRejected 'reference wavelength mismatch' { param($c) $c.measurement.Metrics.first_order.reference_index=1 }
Test-TradeoffRejected 'mixed measurement sampling' { param($c) $c.measurement.Metrics.sampling.wavefront_nrd=24 }
Test-TradeoffRejected 'mixed verification sampling' { param($c) $c.verification.nrd=24 }
Test-TradeoffRejected 'incorrect per-field denser sampling' { param($c) $c.verification.wavefront_checks[0].dense_nrd=60 }
Test-TradeoffRejected 'repeated denser field check' { param($c) $c.verification.wavefront_checks[1].field=1 }
Test-TradeoffRejected 'stale denser check for another measurement' { param($c) $c.verification.wavefront_checks[0].base_rms_waves=0.1 }
Test-TradeoffRejected 'denser check contradicts convergence flag' { param($c) $c.verification.wavefront_checks[0].dense_rms_waves=0.5 }

$spec.max_rms_wavefront_waves=$null
$spec | Add-Member image_quality ([pscustomobject]@{max_rms_spot_diameter_mm=0.03})
$measured = New-TradeoffFixture 'spot-verified' 50 0
$measured.verification.wavefront_sampling_converged=$null
$measured.verification.wavefront_checks=@()
$measured.measurement.Constraints=@(@{path='image_quality.max_rms_spot_diameter_mm';status='pass';target=0.03;violation=0})
$r = Get-AL2VerifiedTradeoff @($measured) $spec
Assert-Tradeoff ($r.front -is [array] -and $r.eligible_count -eq 1 -and $r.front[0].worst_field_rms_waves -eq 0) 'A measured zero RMS on an independently accepted candidate was lost.'
Write-Output 'PASS common-sampling measured RMS with a separate formal image-quality criterion'
