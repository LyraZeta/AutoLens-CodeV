# Offline end-to-end and analytic ray checks for Windows PowerShell 5.1.
[CmdletBinding()]
param()
$ErrorActionPreference = 'Stop'
$root = Split-Path $PSScriptRoot -Parent
$entry = Join-Path $root 'AutoLens.ps1'
$powershell = Join-Path $env:SystemRoot 'System32\WindowsPowerShell\v1.0\powershell.exe'
$tempRoot = [IO.Path]::GetFullPath([IO.Path]::GetTempPath()).TrimEnd('\')
$fixtureName = 'AutoLens standalone ' + [Guid]::NewGuid().ToString('N')
$fixture = Join-Path $tempRoot $fixtureName
$config = Join-Path $fixture 'request.json'

function Assert-Standalone([bool]$Condition, [string]$Message) {
    if (-not $Condition) { throw $Message }
}
function Assert-FiniteNumber($Value, [string]$Label) {
    Assert-Standalone ($null -ne $Value -and $Value -isnot [string] -and $Value -isnot [bool]) "$Label is missing or is not a number."
    $number = [double]$Value
    Assert-Standalone (-not [double]::IsNaN($number) -and -not [double]::IsInfinity($number)) "$Label is not finite."
}
function Assert-Near($Actual, [double]$Expected, [double]$Tolerance, [string]$Label) {
    Assert-FiniteNumber $Actual $Label
    Assert-Standalone ([Math]::Abs([double]$Actual - $Expected) -le $Tolerance) "$Label expected $Expected, got $Actual."
}
function Invoke-StandaloneCli([string]$OutDir) {
    $stdout = Join-Path $fixture 'stdout.txt'
    $stderr = Join-Path $fixture 'stderr.txt'
    $arguments = '-NoProfile -NonInteractive -ExecutionPolicy RemoteSigned -File "{0}" -Mode Standalone -Config "{1}" -OutDir "{2}"' -f $entry,$config,$OutDir
    $p = Start-Process -FilePath $powershell -ArgumentList $arguments -Wait -PassThru -WindowStyle Hidden -RedirectStandardOutput $stdout -RedirectStandardError $stderr
    return [pscustomobject]@{Code=$p.ExitCode; ErrorText=[IO.File]::ReadAllText($stderr)}
}
function Assert-RequestRejected([string]$Case, [string]$Reason) {
    $document | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $config -Encoding UTF8
    $outDir = Join-Path $fixture $Case
    $run = Invoke-StandaloneCli $outDir
    Assert-Standalone ($run.Code -ne 0 -and ($run.ErrorText -replace '\s+',' ') -match $Reason) ("Unexpected outcome for $Case. " + $run.ErrorText)
    Assert-Standalone (-not [IO.File]::Exists((Join-Path $outDir 'results.json')) -and -not [IO.File]::Exists((Join-Path $outDir 'standalone.seq'))) "Unsupported case '$Case' published a result."
}

Add-Type -Path (Join-Path $root 'standalone_tracer.cs')

# A single positive-radius surface from air into n=1.5 has image-space
# focal length n' * R / (n'-n) = 180 mm. The last thickness is propagation
# to the image plane and cannot change EFL or BFL.
$single = [AutoLensStandaloneTracer]::Paraxial(@(60.0), @(8.0), @(1.5))
Assert-Standalone (@($single).Count -eq 2) 'Single powered surface returned no paraxial result.'
Assert-Near $single[0] 180 1e-8 'single-surface EFL'
Assert-Near $single[1] 180 1e-8 'single-surface BFL'
Write-Output 'PASS single powered surface and image-space focal length'

# Check the thick-lens maker equation and the back principal-plane shift
# independently. A very small positive center thickness recovers the thin lens.
foreach ($thickness in @(0.000001, 4.0)) {
    $surfacePower = (1.5 - 1) / 50
    $power = 2 * $surfacePower - ($thickness / 1.5) * $surfacePower * $surfacePower
    $efl = 1 / $power
    $bfl = (1 - $thickness * $surfacePower / 1.5) / $power
    $result = [AutoLensStandaloneTracer]::Paraxial(@(50.0,-50.0), @($thickness,12.0), @(1.5,1.0))
    Assert-Near $result[0] $efl 1e-8 'biconvex EFL'
    Assert-Near $result[1] $bfl 1e-8 'biconvex BFL'
}
Write-Output 'PASS thin and thick biconvex lens focal lengths'

# A 30-degree incoming ray at the vertex of a plane air/glass interface
# has transmitted sin(theta)=1/3. The image is 4 mm behind the interface.
$hit = [AutoLensStandaloneTracer]::Trace(@(0.0),@(4.0),@(1.5),@(10.0),30.0,1.25,0.0,0.0)
Assert-Standalone (@($hit).Count -eq 2) 'Plane interface missed a valid ray.'
Assert-Near $hit[0] 1.25 1e-9 'sagittal coordinate'
Assert-Near $hit[1] (4 / [Math]::Sqrt(8)) 1e-8 'Snell refraction at plane'
# The near cap of a +60 mm sphere at y=12 lies at z=R-sqrt(R^2-y^2).
# Its axial ray bends toward the axis by i-r, with sin(i)=12/60.
$surfaceZ = 60 - [Math]::Sqrt(60*60 - 12*12)
$deviation = [Math]::Asin(12/60) - [Math]::Asin(12/(60*1.5))
$sphere = [AutoLensStandaloneTracer]::Trace(@(60.0),@(8.0),@(1.5),@(15.0),0.0,0.0,12.0,0.0)
Assert-Near $sphere[1] (12 - (8-$surfaceZ)*[Math]::Tan($deviation)) 1e-8 'finite ray on near spherical cap'
$clipped = [AutoLensStandaloneTracer]::Trace(@(0.0),@(4.0),@(1.5),@(1.0),0.0,1.25,0.0,0.0)
Assert-Standalone ($null -eq $clipped) 'Trace transmitted a ray outside the clear aperture.'
# Glass side incidence at y=8 on the -10 mm radius exit sphere has
# sin(i)=0.8, exceeding the glass-to-air critical sine 1/1.5.
$tir = [AutoLensStandaloneTracer]::Trace(@(0.0,-10.0),@(6.0,10.0),@(1.5,1.0),@(9.0,9.0),0.0,0.0,8.0,0.0)
Assert-Standalone ($null -eq $tir) 'Trace transmitted a totally internally reflected ray.'
$control = [AutoLensStandaloneTracer]::Trace(@(0.0,-10.0),@(6.0,10.0),@(1.0,1.0),@(9.0,9.0),0.0,0.0,8.0,0.0)
Assert-Near $control[1] 8 1e-9 'identical aperture and path without total internal reflection'
Write-Output 'PASS finite rays on plane and sphere, aperture clipping and total internal reflection'

# Remeasure both displaced planes. This checks the quadratic focus model
# against newly traced positions, including dispersion and a moving centroid.
$indices = [double[][]]@([double[]]@(1.50,1.0), [double[]]@(1.52,1.0), [double[]]@(1.54,1.0))
$weights = [double[]]@(1,2,1)
$radii = [double[]]@(50,-50)
$apertures = [double[]]@(8,8)
$center = [AutoLensStandaloneTracer]::MeasureField($radii,@(4,49),$indices,$apertures,-1,5,3,$weights,3,12)
foreach ($delta in @(-0.6, 0.8)) {
    $shifted = [AutoLensStandaloneTracer]::MeasureField($radii,@(4,(49+$delta)),$indices,$apertures,-1,5,3,$weights,3,12)
    $variance = $center.variance0 + $delta*$center.varianceLinear + $delta*$delta*$center.varianceQuadratic
    Assert-Near ($shifted.rms*$shifted.rms) $variance 1e-11 'common-plane variance after focus shift'
}
$weightedCentroid = 0.0
for ($wave=0; $wave -lt 3; $wave++) {
    $oneWave = [double[][]]@(,$indices[$wave])
    $mono = [AutoLensStandaloneTracer]::MeasureField($radii,@(4,49),$oneWave,$apertures,-1,5,3,@(1.0),3,12)
    Assert-Standalone ($center.attempted[$wave] -eq 36 -and $center.passed[$wave] -eq 36) 'Three-color pupil denominator changed.'
    $weightedCentroid += $weights[$wave] * $mono.centroidY / 4
}
Assert-Near $center.centroidY $weightedCentroid 1e-10 'polychromatic weighted spot centroid'
Write-Output 'PASS chromatic weights and common-plane RMS at two focus offsets'

# At 10 degrees the cone translates inside the slab. Referencing the clear
# pupil at the second surface preserves rays clipped by a first-plane pupil.
$slab = [double[][]]@(,[double[]]@(1.5,1.0))
$open = [double]::PositiveInfinity
$atFront = [AutoLensStandaloneTracer]::MeasureField(@(0,0),@(10,5),$slab,@($open,1.4),-1,2.4,10,@(1),3,12)
$atStop = [AutoLensStandaloneTracer]::MeasureField(@(0,0),@(10,5),$slab,@($open,1.4),1,2.4,10,@(1),3,12)
Assert-Standalone ($atFront.attempted[0] -eq 36 -and $atStop.attempted[0] -eq 36) 'Clipped rays disappeared from the attempted count.'
Assert-Standalone ($atFront.passed[0] -lt 36 -and $atStop.passed[0] -eq 36) 'Internal stop aiming failed on an off-axis slab.'
Write-Output 'PASS internal-stop aiming and clipped-ray counts'

$document = [ordered]@{
    schema_version = 2
    document_type = 'autolens_run_request'
    requirements = [ordered]@{
        document_type = 'optical_design_requirements'
        schema_version = 1
        project = 'standalone visible triplet regression'
        system = @{type='axisymmetric_refractive'; object_distance='infinity'; image_surface='plane'; surface_form='spherical'; max_lens_elements=3}
        first_order = @{codev_signed_efl_target_mm=50; entrance_pupil_diameter_mm=5; paraxial_f_number_derived=10; design_half_field_deg=5}
        spectrum = @{wavelengths_nm=@(656.3,546.1,486.1); reference_index_1_based=2; current_spectral_weights=@(1,2,1)}
        evaluation = @{field_angles_deg=@(0,3.5,5); field_weights=@(1,3,2); focus_rule='single_common_nominal_image_plane'}
        mechanical = @{ttl_mm=@{max=100}; last_refracting_vertex_to_image_mm=@{min=32;max=40}}
        materials = @{fixed_material_sequence_required=$true; fixed_material_sequence=@('BK7_SCHOTT','F2_SCHOTT','BK7_SCHOTT')}
    }
    search = @{
        seed_files=@(); seed_dirs=@(); discover_project_seeds=$false
        codev_home=(Join-Path $fixture 'absent CODE V'); optimization_cycles=2; max_candidates=1; keep_top=1
        time_budget_s=60; random_seed=20261202
    }
}

[void][IO.Directory]::CreateDirectory($fixture)
try {
    $document | ConvertTo-Json -Depth 12 | Set-Content -LiteralPath $config -Encoding UTF8
    $output = Join-Path $fixture 'new visible output'
    $run = Invoke-StandaloneCli $output
    Assert-Standalone ($run.Code -eq 0) ('Visible triplet failed: ' + $run.ErrorText)
    $resultPath = Join-Path $output 'results.json'
    $report = [IO.File]::ReadAllText($resultPath) | ConvertFrom-Json
    Assert-Standalone ($report.backend -ceq 'standalone' -and $report.status -ceq 'preliminary') 'Incorrect backend or result status.'
    Assert-Standalone (@($report.wavelengths_nm).Count -eq 3) 'Expected all three requested wavelengths.'
    for ($i=0; $i -lt $report.wavelengths_nm.Count; $i++) {
        Assert-Near $report.wavelengths_nm[$i] $document.requirements.spectrum.wavelengths_nm[$i] 1e-7 'reported wavelength'
    }
    Assert-Standalone (@($report.fields).Count -eq 3) 'Expected three field measurements.'
    foreach ($field in $report.fields) {
        Assert-FiniteNumber $field.rms_spot_radius_mm 'field RMS spot radius'
        Assert-Standalone ($field.rms_spot_radius_mm -ge 0) 'Negative RMS spot radius.'
    }
    Assert-FiniteNumber $report.baseline.merit 'baseline merit'
    Assert-FiniteNumber $report.optimized.merit 'optimized merit'
    Assert-Standalone ($report.optimized.merit -le $report.baseline.merit + 1e-12) 'Optimized merit exceeded that of the baseline.'
    Assert-Near $report.baseline.efl_mm 50 1e-7 'initial built-in focal length'
    Assert-Near $report.optimized.efl_mm 50 1e-7 'optimized focal length'
    Write-Output 'PASS offline built-in triplet, requested wavelengths, fields and finite merits'

    . (Join-Path $root 'standalone_prescription.ps1')
    $exportPath = Join-Path $output $report.prescription
    $exported = Get-ALStandalonePrescription -Path $exportPath
    Assert-Standalone ($exported.stop_index -eq 2 -and ($exported.materials -join '/') -eq 'BK7/AIR/AIR/F2/AIR/BK7/AIR') 'Exported triplet or its internal stop changed.'
    $exportText = [IO.File]::ReadAllText($exportPath)
    $catalogSpec = [pscustomobject]@{min_elements=3;max_elements=3;allow_aspheres=$false;wavelengths_nm=$report.wavelengths_nm}
    $parsed = Test-AutoLensStaticPrescription -Text $exportText -Spec $catalogSpec
    Assert-Standalone ($parsed.Valid -and $parsed.Elements -eq 3) ('Static CODE V catalog reader rejected the export. ' + $parsed.Reason)
    Assert-Standalone ($exportText -match '(?m)^XAN[ \t]+0[ \t]+0[ \t]+0[ \t]*\r?$' -and $exportText -match '(?m)^WTF[ \t]+1[ \t]+3[ \t]+2[ \t]*\r?$') 'Static SEQ omitted requested directions or field weights.'
    Assert-Standalone ($report.optimized.ttl_mm -gt 0 -and $report.optimized.ttl_mm -le 100 -and $report.optimized.last_refracting_vertex_to_image_mm -ge 32 -and $report.optimized.last_refracting_vertex_to_image_mm -le 40) 'Focused triplet violates TTL or back-distance constraints.'
    Write-Output 'PASS native static reader accepts exported field directions, weights and three-element prescription'
    $refractiveIndices = [double[][]]::new($report.wavelengths_nm.Count)
    for ($w=0; $w -lt $report.wavelengths_nm.Count; $w++) {
        $refractiveIndices[$w] = [double[]]@($exported.materials | ForEach-Object { Get-ALStandaloneIndex $_ $report.wavelengths_nm[$w] })
    }
    $firstOrder = [AutoLensStandaloneTracer]::Paraxial($exported.radii,$exported.thickness,$refractiveIndices[$report.reference_index-1])
    Assert-Near $firstOrder[0] $report.optimized.efl_mm 1e-7 'exported SEQ focal length'
    $samples = $report.sampling.rings*$report.sampling.angles
    Assert-Standalone ($samples -gt 0) 'The run reported an empty pupil grid.'
    for ($f=0; $f -lt $report.fields.Count; $f++) {
        $row = $report.fields[$f]
        Assert-Near $row.field_deg $document.requirements.evaluation.field_angles_deg[$f] 1e-7 'reported field angle'
        $readback = [AutoLensStandaloneTracer]::MeasureField($exported.radii,$exported.thickness,$refractiveIndices,$exported.semi_diameters,$exported.stop_index,$report.entrance_pupil_mm,$row.field_deg,$report.spectral_weights,$report.sampling.rings,$report.sampling.angles)
        Assert-Near $readback.rms $row.rms_spot_radius_mm 1e-9 'exported SEQ spot radius'
        for ($w=0; $w -lt $report.wavelengths_nm.Count; $w++) {
            $passed = $row.passed_by_wavelength[$w]
            $baselinePass = $report.baseline.fields[$f].passed_by_wavelength[$w]
            Assert-Standalone ($row.attempted_by_wavelength[$w] -eq $samples -and $passed -gt 0 -and $passed -le $samples) 'Invalid wavelength-specific pupil counts.'
            Assert-Standalone ($passed -eq $readback.passed[$w] -and $passed -ge $baselinePass) 'Optimized pupil count lost baseline rays or differs from its export.'
        }
    }
    Write-Output 'PASS optimized SEQ readback, focal length and wavelength-specific pupil counts in every field'

    $oldHash = (Get-FileHash -LiteralPath $resultPath).Hash
    $repeated = Invoke-StandaloneCli $output
    Assert-Standalone ($repeated.Code -ne 0 -and (Get-FileHash -LiteralPath $resultPath).Hash -eq $oldHash) 'Standalone overwrote its existing result.'
    $occupied = Join-Path $fixture 'nonempty output'
    [void][IO.Directory]::CreateDirectory($occupied)
    $note = Join-Path $occupied 'notes.txt'
    [IO.File]::WriteAllText($note, 'reserved')
    $collision = Invoke-StandaloneCli $occupied
    Assert-Standalone ($collision.Code -ne 0 -and [IO.File]::ReadAllText($note) -ceq 'reserved' -and @(Get-ChildItem -LiteralPath $occupied -Force).Count -eq 1) 'Standalone wrote into a nonempty directory.'
    Write-Output 'PASS existing result and unrelated output directory preserved'

    $document.requirements.system.surface_form = 'spherical_or_aspherical'
    $document.requirements.system.aspheric_surface_count = 1
    Assert-RequestRejected 'required asphere' 'aspheric'
    $document.requirements.system.Remove('aspheric_surface_count')
    $document.requirements.system.surface_form = 'spherical'
    $document.requirements.structure = @{stop_position='front'}
    Assert-RequestRejected 'wrong stop position' 'stop position'
    $document.requirements.Remove('structure')
    Write-Output 'PASS required asphere and incompatible front stop rejected'

    $document.requirements.mechanical = @{ttl_mm=@{max=20}}
    Assert-RequestRejected 'impossible track length' 'axial length'
    $document.requirements.mechanical = @{ttl_mm=@{max=60};last_refracting_vertex_to_image_mm=@{min=42;max=46}}
    Assert-RequestRejected 'incompatible back distance' 'axial length'
    $document.requirements.Remove('mechanical')
    Write-Output 'PASS impossible 20 mm track and incompatible last-vertex distance rejected'

    $document.requirements.spectrum.wavelengths_nm = @(4300,3500,2700)
    Assert-RequestRejected 'unsupported infrared' '380 to 780'
    Write-Output 'PASS unsupported mid-infrared request rejected'
} finally {
    $resolved = [IO.Path]::GetFullPath($fixture)
    if ([IO.Path]::GetDirectoryName($resolved) -eq $tempRoot -and [IO.Path]::GetFileName($resolved) -ceq $fixtureName) {
        Remove-Item -LiteralPath $resolved -Recurse -Force
    }
}
