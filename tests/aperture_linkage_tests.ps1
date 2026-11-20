param([string]$Root='',[string]$ProjectRoot='',[string]$OutputPath='')
# Pure request/constraint regression. This script never starts CODE V or loads
# a lens. Its isolated zero-byte codevm.exe is ONLY a file-existence fixture
# for New-AutoLensRunDocument; the fixture is never executed and is removed.
$ErrorActionPreference='Stop';$ProgressPreference='SilentlyContinue'
if(-not $Root){$Root=Split-Path $PSScriptRoot -Parent}
$Root=[IO.Path]::GetFullPath($Root)
if(-not $ProjectRoot){$ProjectRoot=$Root}
$ProjectRoot=[IO.Path]::GetFullPath($ProjectRoot)
if(-not $OutputPath){$OutputPath=Join-Path $PSScriptRoot 'aperture_linkage_results.json'}
$OutputPath=[IO.Path]::GetFullPath($OutputPath)
$utf8=New-Object Text.UTF8Encoding($false)
$records=New-Object 'Collections.Generic.List[object]';$moduleHashes=@();$sourceHashes=@();$createdCaseDir=$false;$caseDir='';$script:ALLinkFileIndex=0
function Assert-Link([bool]$Condition,[string]$Message){if(-not $Condition){throw $Message}}
function Assert-LinkNear($Actual,[double]$Expected,[double]$Tolerance,[string]$Label){
    if($null -eq $Actual -or $Actual -is [array] -or $Actual -is [bool]){throw ($Label+' is not a scalar number.')}
    $a=[double]$Actual
    if([double]::IsNaN($a) -or [double]::IsInfinity($a) -or [Math]::Abs($a-$Expected) -gt $Tolerance){throw ($Label+': expected '+$Expected+', actual '+$a+', tolerance '+$Tolerance)}
}
function Assert-LinkArray($Actual,$Expected,[double]$Tolerance,[string]$Label){
    $a=@($Actual);$e=@($Expected);Assert-Link ($a.Count -eq $e.Count) ($Label+' changed element count.')
    for($i=0;$i -lt $e.Count;$i++){Assert-LinkNear $a[$i] ([double]$e[$i]) $Tolerance ($Label+'['+$i+']')}
}
function Invoke-LinkCase([string]$Name,[scriptblock]$Body){
    $watch=[Diagnostics.Stopwatch]::StartNew()
    try{$evidence=& $Body;$records.Add([pscustomobject]@{name=$Name;passed=$true;seconds=$watch.Elapsed.TotalSeconds;evidence=$evidence;error=$null})}
    catch{$records.Add([pscustomobject]@{name=$Name;passed=$false;seconds=$watch.Elapsed.TotalSeconds;evidence=$null;error=$_.Exception.Message;line=$_.InvocationInfo.ScriptLineNumber;script_stack=$_.ScriptStackTrace;position=$_.InvocationInfo.PositionMessage})}
}
function Assert-LinkRejected([scriptblock]$Body){
    $caught=$null;try{& $Body|Out-Null}catch{$caught=$_.Exception.Message}
    Assert-Link (-not [string]::IsNullOrWhiteSpace($caught)) 'Contradictory or invalid input was accepted.'
    return [pscustomobject]@{rejection=$caught}
}
function Write-LinkDocument($Document,[string]$Label){
    $script:ALLinkFileIndex++;$path=Join-Path $caseDir ('{0:000}_{1}.json' -f $script:ALLinkFileIndex,$Label)
    [IO.File]::WriteAllText($path,($Document|ConvertTo-Json -Depth 64),$utf8)
    return $path
}
function New-LinkRun($Request,[hashtable]$Changes,[Nullable[bool]]$PreserveImageHeight=$null){
    $values=@{}+$Request.Values;$values.codev_home=$fixtureHome
    foreach($key in $Changes.Keys){$values[$key]=$Changes[$key]}
    $doc=New-AutoLensRunDocument -SourceDocument $Request.SourceDocument -Values $values -Root $Root -SourcePath $Request.SourcePath -PreserveImageHeight $PreserveImageHeight
    $path=Write-LinkDocument $doc 'gui_payload'
    $read=Read-AutoLensRequest -Path $path
    return [pscustomobject]@{Document=$doc;Request=$read;Values=$values;Path=$path}
}
function Get-LinkNumbers($Request){return [pscustomobject]@{efl_mm=$Request.Spec.efl_mm;f_number=$Request.Spec.f_number;entrance_pupil_mm=$Request.Spec.entrance_pupil_mm;half_field_deg=$Request.Spec.half_field_deg;fields_deg=@($Request.Spec.fields_deg);min_elements=(Get-AL2Setting $Request.Spec 'min_elements');max_elements=$Request.Spec.max_elements}}
function New-LinkStructuralFixture {
    # Deliberately synthetic unit-test evidence, not a traced optical design.
    # All non-element checks are internally complete so the lower count bound
    # alone must be decisive in the actual structural/export selection path.
    $s=[pscustomobject]@{efl_mm=50;f_number=10;entrance_pupil_mm=5;min_elements=$null;max_elements=8;first_order=[pscustomobject]@{};fields_deg=@(0);wavelengths_nm=@(550);reference_index=1;mechanical=[pscustomobject]@{};image_quality=[pscustomobject]@{};cold_stop=[pscustomobject]@{};structure=[pscustomobject]@{enabled=$false;architecture='normal';stop_position='auto';limits=[pscustomobject]@{}};max_rms_wavefront_waves=1;unverified_requirements=@()}
    $ss=@();$sn=0
    foreach($v in @(@(0,2,.02,3,1.5),@(2,3,-.02,3,1),@(5,3,0,1.5,1),@(8,2,.015,3,1.6),@(10,3,-.015,3,1),@(13,2,.02,3,1.5),@(15,35,-.02,3,1),@(50,0,0,0,1))){
        $sn++;$ss+=,[pscustomobject]@{number=$sn;z_vertex_mm=$v[0];thickness_mm=$v[1];curvature_y_per_mm=$v[2];curvature_x_per_mm=0;clear_radius_mm=$v[3];indices_after=@($v[4]);is_glass_after=($v[4] -gt 1.1);is_spherical=$true;is_stop=($sn -eq 3)}
    }
    $ll=@([pscustomobject]@{index=1;front_surface=1;back_surface=2;material='TEST_A'},[pscustomobject]@{index=2;front_surface=4;back_surface=5;material='TEST_B'},[pscustomobject]@{index=3;front_surface=6;back_surface=7;material='TEST_A'})
    $row=[pscustomobject]@{field=1;wavelength_index=1;attempted=100;accepted=100;blocked=0;trace_failed=0;measurement_errors=0;boundary_attempted=16;boundary_accepted=16;boundary_blocked=0;boundary_trace_failed=0;boundary_stop_hit_verified=$true;boundary_stop_hit_max_residual_mm=0;image_rms_radius_mm=.01;exit_rms_radius_mm=1;max_turn_deg=10;max_aoi_deg=20;max_aor_deg=15;min_forward_cosine=.8;min_segment_axial_advance_mm=1}
    $env=@(foreach($n in 1..7){[pscustomobject]@{field=1;wavelength_index=1;surface=$n;max_transmitted_radius_mm=1;max_unclipped_radius_mm=1;clear_radius_mm=$ss[$n-1].clear_radius_mm}})
    $cardinal=@();$i=0
    foreach($v in @(@(0,0),@(1,0),@(-1,0),@(0,1),@(0,-1))){$i++;$tx=$v[0]*1.5*(1-1e-7);$ty=$v[1]*1.5*(1-1e-7);$cardinal+=,[pscustomobject]@{sample=$i;direction=@('chief','+X','-X','+Y','-Y')[$i-1];ret=0;rer=0;bls=0;stop_target_x_mm=$tx;stop_target_y_mm=$ty;stop_actual_x_mm=$tx;stop_actual_y_mm=$ty;stop_hit_residual_mm=0;first_surface_x_mm=$v[0]*2.5;first_surface_y_mm=$v[1]*2.5;entrance_radius_mm=$(if($i -eq 1){$null}else{2.5})}}
    $physical=[pscustomobject]@{complete=$true;reference_wavelength_index=1;nominal_epd_mm=5;nominal_f_number=10;entrance_diameter_min_mm=5;entrance_diameter_max_mm=5;physical_f_number_min=10;physical_f_number_max=10;stop_hit_tolerance_mm=1.5e-6;boundary_radius_fraction=1-1e-7;rows=$cardinal}
    $sampling=[pscustomobject]@{includes_pupil_boundary=$true;field_indices=@(1);wavelength_indices=@(1);boundary_reference='physical_stop';boundary_stop_surface=3;boundary_stop_radius_mm=1.5;boundary_stop_hit_tolerance_mm=1.5e-6;boundary_radius_fraction=1-1e-7}
    $m=[pscustomobject]@{Prescription=[pscustomobject]@{surfaces=$ss;lenses=$ll;stop_surface=3;image_surface=8;image_z_mm=50;object_indices=@(1);geometry_domain_verified=$true;unsupported_geometry_features=@()};Metrics=[pscustomobject]@{first_order=[pscustomobject]@{efl_mm=50};measurement_complete=$true;wavefront=@([pscustomobject]@{valid=$true;rms_waves=.1});structure_rays=[pscustomobject]@{complete=$true;aperture_check_mode=1;rows=@($row);surfaces=$env;sampling=$sampling;physical_aperture=$physical}};Constraints=@([pscustomobject]@{path='fixture.rms';target=1;actual=.1;status='pass';violation=0});Errors=@();Warnings=@();structure=$null}
    return [pscustomobject]@{Spec=$s;Measurement=$m}
}
try{
    foreach($module in @('architecture.ps1','request.ps1','metrics.ps1','synthesis.ps1','structure_metrics.ps1','selection.ps1')){
        $path=Join-Path $Root $module;if(-not [IO.File]::Exists($path)){throw ('Missing module: '+$path)}
        $tokens=$null;$parseErrors=$null;[void][Management.Automation.Language.Parser]::ParseFile($path,[ref]$tokens,[ref]$parseErrors)
        if(@($parseErrors).Count -gt 0){throw ('Module syntax error in '+$module+': '+($parseErrors|Out-String))}
        $moduleHashes+=,[pscustomobject]@{file=$module;sha256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash};. $path
    }
    $caseDir=Join-Path ([IO.Path]::GetTempPath()) ('AutoLens_aperture_linkage_'+[Guid]::NewGuid().ToString('N'))
    [void][IO.Directory]::CreateDirectory($caseDir);$createdCaseDir=$true
    $fixtureHome=Join-Path $caseDir 'path_validation_fixture';[void][IO.Directory]::CreateDirectory($fixtureHome)
    [IO.File]::WriteAllBytes((Join-Path $fixtureHome 'codevm.exe'),[byte[]]@())
    $yutongPath=Join-Path $ProjectRoot 'YutongCup2026_Problem2.json';$mwirPath=Join-Path $ProjectRoot 'MWIR7_requirements.json'
    foreach($path in @($yutongPath,$mwirPath)){if(-not [IO.File]::Exists($path)){throw ('Missing original input fixture: '+$path)};$sourceHashes+=,[pscustomobject]@{path=$path;sha256=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash}}
    $yutong=Read-AutoLensRequest -Path $yutongPath;$mwir=Read-AutoLensRequest -Path $mwirPath
    $yutongOriginal=$yutong.SourceDocument|ConvertTo-Json -Depth 64 -Compress;$mwirOriginal=$mwir.SourceDocument|ConvertTo-Json -Depth 64 -Compress
    $heights=@(0.0,1.9,2.7,2.73,3.8,3.9)
    $expected14=@($heights|ForEach-Object{[Math]::Atan($_/14.0)*180/[Math]::PI})

    Invoke-LinkCase 'Original Yutong input imports EFL8 F1.8 EPD4.444 and the explicit 7.8mm design circle' {
        Assert-LinkNear $yutong.Spec.efl_mm 8 1e-12 'original EFL';Assert-LinkNear $yutong.Spec.f_number 1.8 1e-12 'original F-number';Assert-LinkNear $yutong.Spec.entrance_pupil_mm (8/1.8) 1e-12 'original EPD'
        Assert-LinkNear $yutong.Requirements.detector.design_image_circle_diameter_mm 7.8 1e-12 'design circle';Get-LinkNumbers $yutong
    }
    Invoke-LinkCase 'GUI EFL-only edit 8 to 14 preserves displayed F1.8 and derives EPD7.7777777778' {
        $r=New-LinkRun $yutong @{efl_mm='14'};Assert-LinkNear $r.Request.Spec.efl_mm 14 1e-12 'EFL';Assert-LinkNear $r.Request.Spec.f_number 1.8 1e-12 'F-number';Assert-LinkNear $r.Request.Spec.entrance_pupil_mm (14/1.8) 1e-10 'EPD'
        Assert-LinkNear $r.Document.requirements.first_order.paraxial_f_number_derived 1.8 1e-12 'serialized F-number';Get-LinkNumbers $r.Request
    }
    Invoke-LinkCase 'GUI F-only edit changes EPD and preserves EFL and field samples' {
        $r=New-LinkRun $yutong @{f_number='1.75'};Assert-LinkNear $r.Request.Spec.efl_mm 8 1e-12 'EFL';Assert-LinkNear $r.Request.Spec.f_number 1.75 1e-12 'F-number';Assert-LinkNear $r.Request.Spec.entrance_pupil_mm (8/1.75) 1e-10 'EPD'
        Assert-LinkArray $r.Request.Spec.fields_deg $yutong.Spec.fields_deg 1e-10 'unchanged angles';Get-LinkNumbers $r.Request
    }
    Invoke-LinkCase 'GUI simultaneous EFL and F edits derive aperture from both explicit controls' {
        $r=New-LinkRun $yutong @{efl_mm='14';f_number='1.75'};Assert-LinkNear $r.Request.Spec.efl_mm 14 1e-12 'EFL';Assert-LinkNear $r.Request.Spec.f_number 1.75 1e-12 'F-number';Assert-LinkNear $r.Request.Spec.entrance_pupil_mm 8 1e-10 'EPD';Get-LinkNumbers $r.Request
    }
    Invoke-LinkCase 'Negative MWIR EFL keeps its sign while aperture uses the focal-length magnitude' {
        $r=New-LinkRun $mwir @{efl_mm='-700'};Assert-LinkNear $r.Request.Spec.efl_mm -700 1e-10 'signed EFL';Assert-LinkNear $r.Request.Spec.f_number $mwir.Spec.f_number 1e-12 'retained F-number';Assert-LinkNear $r.Request.Spec.entrance_pupil_mm (700/[double]$mwir.Spec.f_number) 1e-8 'positive EPD'
        Assert-Link ($r.Request.Spec.entrance_pupil_mm -gt 0 -and $r.Request.Spec.intermediate_image_required) 'Negative-EFL relay convention was lost.'
        $size=$mwir.Requirements.detector.active_size_mm_xy;$fov=@($size|ForEach-Object{2*[Math]::Atan([double]$_/1400)*180/[Math]::PI})
        Assert-LinkArray $r.Document.requirements.detector.ideal_full_fov_deg_xy $fov 1e-10 'updated detector field';Assert-LinkNear $r.Document.requirements.detector.ideal_diagonal_full_fov_deg (2*[Math]::Atan([Math]::Sqrt($size[0]*$size[0]+$size[1]*$size[1])/1400)*180/[Math]::PI) 1e-10 'updated detector diagonal field';Get-LinkNumbers $r.Request
    }
    Invoke-LinkCase 'Explicit design image keeps all six heights through pointwise atan instead of linear angle scaling' {
        $r=New-LinkRun $yutong @{efl_mm=14};Assert-LinkArray $r.Request.Spec.fields_deg $expected14 1e-7 'image-height-derived angles'
        Assert-LinkNear $r.Request.Spec.half_field_deg $expected14[-1] 1e-7 'half field';Assert-LinkNear $r.Document.requirements.first_order.design_full_field_deg (2*$expected14[-1]) 2e-7 'full field';Assert-LinkNear $r.Document.requirements.first_order.ideal_max_image_semi_height_mm 3.9 1e-8 'ideal image height'
        Assert-LinkNear $r.Document.requirements.detector.design_image_circle_diameter_mm 7.8 1e-12 'design image circle';Assert-LinkArray $r.Request.Spec.field_weights $yutong.Spec.field_weights 0 'field weights'
        $linear=[double]$yutong.Spec.fields_deg[1]*$expected14[-1]/[double]$yutong.Spec.half_field_deg;Assert-Link ([Math]::Abs([double]$r.Request.Spec.fields_deg[1]-$linear) -gt 0.01) 'Interior angle was linearly scaled.'
        [pscustomobject]@{preserved_ideal_heights_mm=$heights;actual_fields_deg=$r.Request.Spec.fields_deg;incorrect_linear_second_angle_deg=$linear}
    }
    Invoke-LinkCase 'Without a specified design image EFL editing preserves the angular field definition' {
        $doc=Copy-AL2Object $yutong.SourceDocument;$doc.requirements.detector.PSObject.Properties.Remove('design_image_circle_diameter_mm');$doc.requirements.first_order.PSObject.Properties.Remove('ideal_max_image_semi_height_mm')
        $base=Read-AutoLensRequest -Path (Write-LinkDocument $doc 'angular_only');$r=New-LinkRun $base @{efl_mm=14}
        Assert-LinkArray $r.Request.Spec.fields_deg $base.Spec.fields_deg 1e-10 'angular field samples';Assert-LinkNear $r.Request.Spec.half_field_deg $base.Spec.half_field_deg 1e-10 'angular half field';Get-LinkNumbers $r.Request
    }
    Invoke-LinkCase 'Explicit preserve-image mode ignores the rounded GUI automatic half-angle edit' {
        $r=New-LinkRun $yutong @{efl_mm=14;half_field_deg=[Math]::Round($expected14[-1],6)} -PreserveImageHeight $true
        Assert-LinkArray $r.Request.Spec.fields_deg $expected14 1e-7 'explicit image binding fields';Assert-LinkNear $r.Request.Spec.half_field_deg $expected14[-1] 1e-10 'unrounded derived half field';Assert-LinkNear $r.Document.requirements.first_order.ideal_max_image_semi_height_mm 3.9 1e-8 'bound image height';Get-LinkNumbers $r.Request
    }
    Invoke-LinkCase 'Explicit angle mode honors a manual half-field even with a design circle present' {
        $r=New-LinkRun $yutong @{efl_mm=14;half_field_deg=20} -PreserveImageHeight $false
        $angles=@($yutong.Spec.fields_deg|ForEach-Object{[double]$_*20/[double]$yutong.Spec.half_field_deg})
        Assert-LinkNear $r.Request.Spec.half_field_deg 20 1e-12 'manual half field';Assert-LinkArray $r.Request.Spec.fields_deg $angles 1e-10 'manual angular rescaling';Assert-LinkNear $r.Document.requirements.first_order.ideal_max_image_semi_height_mm (14*[Math]::Tan(20*[Math]::PI/180)) 1e-10 'manual derived height';Get-LinkNumbers $r.Request
    }
    Invoke-LinkCase 'Ten serialized GUI and CLI roundtrips preserve focal length aperture and each field without drift' {
        $r=New-LinkRun $yutong @{efl_mm=14};$expected=$r.Request.Spec.fields_deg
        for($i=0;$i -lt 10;$i++){$r=New-LinkRun $r.Request @{};Assert-LinkNear $r.Request.Spec.efl_mm 14 1e-12 'roundtrip EFL';Assert-LinkNear $r.Request.Spec.f_number 1.8 1e-12 'roundtrip F-number';Assert-LinkNear $r.Request.Spec.entrance_pupil_mm (14/1.8) 1e-10 'roundtrip EPD';Assert-LinkArray $r.Request.Spec.fields_deg $expected 1e-9 'roundtrip fields'}
        Get-LinkNumbers $r.Request
    }
    Invoke-LinkCase 'EFL change 8 to 14 and back to 8 restores the original image-derived field samples' {
        $r=New-LinkRun $yutong @{efl_mm=14};$r=New-LinkRun $r.Request @{efl_mm=8};Assert-LinkNear $r.Request.Spec.f_number 1.8 1e-12 'F-number';Assert-LinkNear $r.Request.Spec.entrance_pupil_mm (8/1.8) 1e-10 'restored EPD';Assert-LinkArray $r.Request.Spec.fields_deg $yutong.Spec.fields_deg 1e-7 'restored angles';Get-LinkNumbers $r.Request
    }
    Invoke-LinkCase 'CLI rejects inconsistent explicit EFL F and EPD in a v2 request' {
        $doc=Copy-AL2Object $yutong.SourceDocument;$doc.requirements.first_order.codev_signed_efl_target_mm=14;$doc.requirements.first_order.efl_magnitude_target_mm=14
        $path=Write-LinkDocument $doc 'contradictory_v2';Assert-LinkRejected {Read-AutoLensRequest -Path $path}
    }
    Invoke-LinkCase 'CLI rejects inconsistent explicit EFL F and EPD in a legacy flat request' {
        $doc=[pscustomobject]@{schema_version=1;name='contradictory_aperture';efl_mm=14;f_number=1.8;entrance_pupil_mm=(8/1.8);half_field_deg=10;wavelengths_nm=@(656,546,436);reference_index=2;spectral_weights=@(1,1,1);max_elements=8;max_total_length_mm=$null;min_back_focus_mm=$null;max_rms_wavefront_waves=$null;codev_home=$fixtureHome;seed_dirs=@()}
        $path=Write-LinkDocument $doc 'contradictory_flat';Assert-LinkRejected {Read-AutoLensRequest -Path $path}
    }
    Invoke-LinkCase 'CLI rejects a nominal F target outside the retained formal competition interval' {
        $doc=Copy-AL2Object $yutong.SourceDocument;$doc.requirements.first_order.paraxial_f_number_derived=2.0;$doc.requirements.first_order.entrance_pupil_diameter_mm=4
        $path=Write-LinkDocument $doc 'contradictory_formal_f';Assert-LinkRejected {Read-AutoLensRequest -Path $path}
    }
    Invoke-LinkCase 'CLI rejects an explicit ideal image height inconsistent with EFL and field' {
        $doc=Copy-AL2Object $yutong.SourceDocument;$doc.requirements.first_order.ideal_max_image_semi_height_mm=3.5
        $path=Write-LinkDocument $doc 'contradictory_image_height';Assert-LinkRejected {Read-AutoLensRequest -Path $path}
    }
    Invoke-LinkCase 'Blank and null optional minimum do not impose an element lower bound or change the maximum' {
        foreach($empty in @('',$null)){$r=New-LinkRun $yutong @{min_elements=$empty};Assert-Link ($null -eq (Get-AL2Setting $r.Document.requirements 'system.min_lens_elements')) 'Blank/null minimum became a hard number.';Assert-LinkNear $r.Request.Spec.max_elements $yutong.Spec.max_elements 0 'unchanged maximum'}
        [pscustomobject]@{blank_and_null_accepted=$true;max_elements=$yutong.Spec.max_elements}
    }
    Invoke-LinkCase 'Minimum five maps to canonical system min_lens_elements and preserves maximum eight' {
        $r=New-LinkRun $yutong @{min_elements='5'};Assert-LinkNear (Get-AL2Setting $r.Document.requirements 'system.min_lens_elements') 5 0 'serialized minimum';Assert-LinkNear (Get-AL2Setting $r.Request.Spec 'min_elements') 5 0 'runtime minimum';Assert-LinkNear $r.Request.Spec.max_elements 8 0 'runtime maximum';Get-LinkNumbers $r.Request
    }
    Invoke-LinkCase 'Minimum greater than maximum is rejected while building the run document' {Assert-LinkRejected {New-LinkRun $yutong @{min_elements=5;max_elements=4}}}
    foreach($bad in @(0,1.5,31,'five')){
        Invoke-LinkCase ('Reject invalid minimum element count '+[string]$bad) {
            $changes=@{min_elements=$bad};if($bad -eq 31){$changes.max_elements=30}
            Assert-LinkRejected {New-LinkRun $yutong $changes}
        }
    }
    Invoke-LinkCase 'Imported minimum survives GUI import and a no-change serialized roundtrip' {
        $doc=Copy-AL2Object $yutong.SourceDocument;Set-AL2Field $doc.requirements 'system.min_lens_elements' 5;$path=Write-LinkDocument $doc 'minimum_import'
        $gui=Read-AutoLensGuiConfig -Path $path -Defaults @{};Assert-LinkNear $gui.Values.min_elements 5 0 'GUI imported minimum'
        $base=Read-AutoLensRequest -Path $path;$r=New-LinkRun $base @{};Assert-LinkNear (Get-AL2Setting $r.Document.requirements 'system.min_lens_elements') 5 0 'roundtrip minimum';Assert-LinkNear $r.Request.Spec.max_elements 8 0 'roundtrip maximum';Get-LinkNumbers $r.Request
    }
    Invoke-LinkCase 'Clearing an imported minimum removes that optional bound and preserves the maximum' {
        $doc=Copy-AL2Object $yutong.SourceDocument;Set-AL2Field $doc.requirements 'system.min_lens_elements' 5;$base=Read-AutoLensRequest -Path (Write-LinkDocument $doc 'minimum_clear')
        $r=New-LinkRun $base @{min_elements=''};Assert-Link ($null -eq (Get-AL2Setting $r.Request.Spec 'min_elements')) 'Cleared lower bound remained active.';Assert-LinkNear $r.Request.Spec.max_elements 8 0 'maximum';Get-LinkNumbers $r.Request
    }
    Invoke-LinkCase 'Construction candidates honor an explicit seven-to-eight element interval' {
        $r=New-LinkRun $yutong @{min_elements=7;max_elements=8};$plan=Get-AL4ArchitecturePlan -Spec $r.Request.Spec
        Assert-Link ($plan.supported -and @($plan.candidates).Count -gt 0) 'Expected a supported seven/eight-element construction candidate.'
        foreach($candidate in $plan.candidates){Assert-Link ($candidate.elements -ge 7 -and $candidate.elements -le 8) ('Out-of-range construction '+$candidate.id)}
        [pscustomobject]@{candidate_ids=@($plan.candidates|ForEach-Object{$_.id});element_counts=@($plan.candidates|ForEach-Object{$_.elements})}
    }
    Invoke-LinkCase 'Non-relay minimum nine cannot create a reversed range of smaller construction candidates' {
        $r=New-LinkRun $yutong @{min_elements=9;max_elements=10};$plan=Get-AL4ArchitecturePlan -Spec $r.Request.Spec
        Assert-Link (-not $plan.supported -and @($plan.candidates).Count -eq 0) 'Unsupported 9-to-10 non-relay request produced smaller templates.';[pscustomobject]@{supported=$plan.supported;reason=$plan.reason}
    }
    Invoke-LinkCase 'Relay minimum eight without explicit group counts resolves to four plus four' {
        $doc=Copy-AL2Object $mwir.SourceDocument;Set-AL2Field $doc 'system.min_lens_elements' 8;Set-AL2Field $doc 'system.max_lens_elements' 8;$doc.system.PSObject.Properties.Remove('baseline_group_elements')
        $req=Read-AutoLensRequest -Path (Write-LinkDocument $doc 'relay_eight');$plan=Get-AL4ArchitecturePlan -Spec $req.Spec
        Assert-Link ($plan.supported -and @($plan.candidates).Count -gt 0) 'Eight-element relay was not supported.';foreach($c in $plan.candidates){Assert-LinkNear $c.elements 8 0 'relay count';Assert-LinkArray $c.group_elements @(4,4) 0 'relay groups'};[pscustomobject]@{candidate_ids=@($plan.candidates|ForEach-Object{$_.id});groups=@($plan.candidates|ForEach-Object{,$_.group_elements})}
    }
    Invoke-LinkCase 'An explicit four plus three relay is rejected when minimum eight is requested' {
        Assert-LinkRejected {New-LinkRun $mwir @{min_elements=8;max_elements=8}}
        $s=Copy-AL2Object $mwir.Spec;Set-AL2Field $s 'min_elements' 8;Set-AL2Field $s 'max_elements' 8;$plan=Get-AL4ArchitecturePlan -Spec $s
        Assert-Link (-not $plan.supported -and @($plan.candidates).Count -eq 0) 'Direct planner silently changed the explicit 4+3 topology.';[pscustomobject]@{planner_supported=$plan.supported;reason=$plan.reason}
    }
    foreach($staleCount in @(2,8)){
        Invoke-LinkCase ('Synthesis refuses a stale '+$staleCount+'-element plan when the live interval is exactly seven') {
            $s=Copy-AL2Object $yutong.Spec;Set-AL2Field $s 'min_elements' 7;Set-AL2Field $s 'max_elements' 7
            Set-AL2Field $s 'architecture_plan' ([pscustomobject]@{supported=$true;candidates=@([pscustomobject]@{id=('stale_'+$staleCount);elements=$staleCount})})
            $out=Join-Path $caseDir ('stale_plan_'+$staleCount);$seeds=@(Get-AL2GeneratedSeeds -Spec $s -OutDir $out -Count 1)
            Assert-Link ($seeds.Count -eq 0) 'Stale out-of-range template was executed.';$d=[IO.File]::ReadAllText((Join-Path $out 'generation_diagnostics.json'))|ConvertFrom-Json
            Assert-Link ($d.accepted -eq 0 -and $d.requested_min_elements -eq 7 -and $d.requested_max_elements -eq 7 -and $d.invalid_attempts_exported -is [bool] -and -not $d.invalid_attempts_exported) 'Synthesis did not enforce the live interval before construction.'
            Assert-Link (@(Get-ChildItem -LiteralPath $out -Filter '*.seq').Count -eq 0) 'Rejected stale plan produced a sequence file.';[pscustomobject]@{old_elements=$staleCount;accepted=$d.accepted;reason=$d.reason}
        }
    }
    Invoke-LinkCase 'Measured external seed element counts enforce both lower and upper bounds' {
        Assert-Link ($null -ne (Get-Command Add-AL2ElementCountConstraints -ErrorAction SilentlyContinue)) 'Element-count measurement helper is missing.'
        $r=New-LinkRun $yutong @{min_elements=5;max_elements=8};$checks=@()
        foreach($count in @(3,5,8,9)){$constraints=New-Object 'Collections.Generic.List[object]';Add-AL2ElementCountConstraints -Constraints $constraints -Spec $r.Request.Spec -ActualElementCount $count;$minimum=@($constraints|Where-Object{$_.path -eq 'system.min_elements'});$maximum=@($constraints|Where-Object{$_.path -eq 'system.max_elements'});Assert-Link ($minimum.Count -eq 1 -and $maximum.Count -eq 1) 'Missing lower/upper measured element constraint.';Assert-Link ($minimum[0].status -eq $(if($count -lt 5){'fail'}else{'pass'})) ('Wrong minimum status for '+$count);Assert-Link ($maximum[0].status -eq $(if($count -gt 8){'fail'}else{'pass'})) ('Wrong maximum status for '+$count);$checks+=,[pscustomobject]@{actual_elements=$count;minimum_status=$minimum[0].status;maximum_status=$maximum[0].status}}
        $checks
    }
    Invoke-LinkCase 'An unset minimum leaves the measured external seed maximum check active' {
        $r=New-LinkRun $yutong @{min_elements=$null};$constraints=New-Object 'Collections.Generic.List[object]';Add-AL2ElementCountConstraints -Constraints $constraints -Spec $r.Request.Spec -ActualElementCount 9
        Assert-Link (@($constraints|Where-Object{$_.path -eq 'system.min_elements'}).Count -eq 0) 'Unset minimum emitted an active lower bound.';Assert-Link (@($constraints|Where-Object{$_.path -eq 'system.max_elements' -and $_.status -eq 'fail'}).Count -eq 1) 'Maximum disappeared when minimum was unset.';$constraints.ToArray()
    }
    Invoke-LinkCase 'The actual full native measurement uses the same tested element-count constraint helper' {
        $tokens=$null;$errors=$null;$ast=[Management.Automation.Language.Parser]::ParseFile((Join-Path $Root 'metrics.ps1'),[ref]$tokens,[ref]$errors)
        $measure=$ast.FindAll({param($n) $n -is [Management.Automation.Language.FunctionDefinitionAst] -and $n.Name -eq 'Measure-AL2Candidate'},$true)
        Assert-Link (@($measure).Count -eq 1) 'Full measurement function is missing or ambiguous.'
        $calls=$measure[0].Body.FindAll({param($n) $n -is [Management.Automation.Language.CommandAst] -and $n.GetCommandName() -eq 'Add-AL2ElementCountConstraints'},$true)
        Assert-Link (@($calls).Count -eq 1) 'Pure lower-bound helper is not wired once into actual measurement.';[pscustomobject]@{full_measurement_call_count=@($calls).Count}
    }
    Invoke-LinkCase 'Minimum count independently blocks structural usability and public selection with engineering policy disabled' {
        $f=New-LinkStructuralFixture;$s=$f.Spec;$m=$f.Measurement
        $m.structure=Measure-AL4Structure -Spec $s -Measurement $m -Directory 'synthetic_count_fixture'
        Assert-Link $m.structure.usable ('Positive synthetic fixture failed before applying min: '+($m.structure.violations|ConvertTo-Json -Depth 8 -Compress))
        $candidate=[pscustomobject]@{id='synthetic_three_element_fixture';status='feasible';measurement=$m;files=[pscustomobject]@{lens='synthetic_fixture_not_a_real_file.len'};verification=[pscustomobject]@{completed=$true;sequence_roundtrip=$true;sampling_converged=$true}}
        $before=Get-AL2CandidateSelection -Candidate $candidate -Spec $s;Assert-Link ($before.usable_seed -and $before.recommendable) 'Positive fixture was not eligible before the new minimum.'
        $s.min_elements=5;$m.structure=Measure-AL4Structure -Spec $s -Measurement $m -Directory 'synthetic_count_fixture';$failed=@($m.structure.checks|Where-Object{$_.path -eq 'structure.elements.minimum' -and $_.hard -and $_.status -eq 'fail'})
        Assert-Link ($failed.Count -eq 1 -and -not $m.structure.usable) 'Explicit minimum was disabled with engineering preferences.';Assert-Link ($m.structure.violations.Count -eq 1) 'Count regression was obscured by another structural failure.'
        $after=Get-AL2CandidateSelection -Candidate $candidate -Spec $s;Assert-Link (-not $after.usable_seed -and -not $after.recommendable -and $after.status -eq 'structure_unusable') 'Undersized seed retained public eligibility.'
        [pscustomobject]@{synthetic_fixture=$true;actual_elements=3;requested_minimum=5;engineering_enabled=$s.structure.enabled;before=$before.status;after=$after.status;decisive_check=$failed[0]}
    }
    Invoke-LinkCase 'Edits preserve original source files objects and hidden formal requirements' {
        $r=New-LinkRun $yutong @{efl_mm=14;min_elements=5}
        Assert-Link (($yutong.SourceDocument|ConvertTo-Json -Depth 64 -Compress) -ceq $yutongOriginal) 'Original Yutong object was mutated.'
        Assert-Link (($mwir.SourceDocument|ConvertTo-Json -Depth 64 -Compress) -ceq $mwirOriginal) 'Original MWIR object was mutated.'
        foreach($source in $sourceHashes){Assert-Link ((Get-FileHash -LiteralPath $source.path -Algorithm SHA256).Hash -ceq $source.sha256) ('Source file changed: '+$source.path)}
        foreach($path in @('image_quality.mtf_design_requirements','mechanical.sensor_cover_glass_requirement','first_order.competition_f_number_range')){$before=Get-AL2Setting $yutong.Requirements $path;$after=Get-AL2Setting $r.Document.requirements $path;Assert-Link ((ConvertTo-Json -InputObject $before -Depth 32 -Compress) -ceq (ConvertTo-Json -InputObject $after -Depth 32 -Compress)) ('Unedited hidden requirement changed: '+$path)}
        [pscustomobject]@{source_files_unchanged=$true;source_objects_unchanged=$true;hidden_requirements_preserved=$true}
    }
}catch{$records.Add([pscustomobject]@{name='test_setup_or_execution';passed=$false;error=$_.Exception.Message;line=$_.InvocationInfo.ScriptLineNumber})}
finally{
    if($createdCaseDir -and [IO.Directory]::Exists($caseDir)){try{Remove-Item -LiteralPath $caseDir -Recurse -Force}catch{$records.Add([pscustomobject]@{name='temporary_fixture_cleanup';passed=$false;error=$_.Exception.Message})}}
}
$result=[pscustomobject]@{utc=[DateTime]::UtcNow.ToString('o');kind='Pure PowerShell aperture/field/minimum-element linkage regression; no COM, CODE V launch, optimization or production writes';root=$Root;project_root=$ProjectRoot;module_hashes=$moduleHashes;source_hashes=$sourceHashes;fixture_cleanup_succeeded=($createdCaseDir -and -not [IO.Directory]::Exists($caseDir));total=$records.Count;passed=@($records|Where-Object{$_.passed}).Count;failed=@($records|Where-Object{-not $_.passed}).Count;cases=$records.ToArray()}
$parent=[IO.Path]::GetDirectoryName($OutputPath);if(-not [IO.Directory]::Exists($parent)){[void][IO.Directory]::CreateDirectory($parent)}
[IO.File]::WriteAllText($OutputPath,($result|ConvertTo-Json -Depth 32),$utf8)
$result|ConvertTo-Json -Depth 32
if($result.failed -gt 0){exit 1}
