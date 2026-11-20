# AutoLens 2: independent measurements on the caller-owned CODE V instance.
# No connection, restore, focus adjustment, optimization, or lens save is performed here.
# WRL exports the measured prescription for auditing; temporary WTW changes are restored.
# References: CODE V 2026 API 6.38 (MTF_1FLD), 6.43 (RAYRSI), 6.48 (SAGF),
# Macro-PLUS DatabaseRef 4.07/4.10/4.11 and FMA diagnostic 10.20 (physical chief-ray sign).

function Get-AL2MValue {
    param($Object, [string]$Path, $Default=$null)
    $value=$Object
    foreach($part in $Path.Split('.')) {
        if($null -eq $value) { return $Default }
        if($value -is [System.Collections.IDictionary]) {
            if(-not $value.Contains($part)) { return $Default }
            $value=$value[$part]
        } else {
            $property=$value.PSObject.Properties[$part]
            if($null -eq $property) { return $Default }
            $value=$property.Value
        }
    }
    return $value
}

function Test-AL2MFinite {
    param($Value)
    if($null -eq $Value -or $Value -is [bool] -or $Value -is [Array]) { return $false }
    try { $number=[double]$Value; return (-not [double]::IsNaN($number) -and -not [double]::IsInfinity($number)) }
    catch { return $false }
}

function Get-AL2MNumber {
    param($Cv,[string]$Expression)
    Assert-AL2Active
    $number=Get-AL2Number -Cv $Cv -Expression $Expression
    if(-not (Test-AL2MFinite $number)) { throw "Non-finite CODE V value: $Expression" }
    return [double]$number
}

function Add-AL2MConstraint {
    param($List,[string]$Path,$Target,$Actual,[string]$Unit='',
          [string]$Context='',[string]$Mode='max',[double]$Tolerance=0,
          [string]$Status='')
    $violation=$null
    if([string]::IsNullOrEmpty($Status)) {
        if($null -eq $Target) { $Status='unspecified' }
        elseif($null -eq $Actual) { $Status='not_evaluated' }
        elseif($Mode -eq 'bool') {
            if([bool]$Target -eq [bool]$Actual) { $Status='pass'; $violation=0.0 }
            else { $Status='fail'; $violation=1.0 }
        } elseif($Mode -eq 'text') {
            if([string]$Target -eq [string]$Actual) { $Status='pass'; $violation=0.0 }
            else { $Status='fail'; $violation=1.0 }
        } elseif((Test-AL2MFinite $Target) -and (Test-AL2MFinite $Actual)) {
            $distance=0.0
            if($Mode -eq 'min') { $distance=[double]$Target-[double]$Actual-$Tolerance }
            elseif($Mode -eq 'equal') { $distance=[Math]::Abs([double]$Actual-[double]$Target)-$Tolerance }
            else { $distance=[double]$Actual-[double]$Target-$Tolerance }
            $violation=[Math]::Max(0.0,$distance)/[Math]::Max(1e-9,[Math]::Abs([double]$Target))
            if($distance -le 0) { $Status='pass' } else { $Status='fail' }
        } else { $Status='not_evaluated' }
    } elseif($Status -eq 'pass') { $violation=0.0 }
    elseif(($Status -eq 'fail' -or $Status -eq 'conditional') -and (Test-AL2MFinite $Target) -and (Test-AL2MFinite $Actual)) {
        $distance=[double]$Actual-[double]$Target-$Tolerance
        if($Mode -eq 'min') { $distance=[double]$Target-[double]$Actual-$Tolerance }
        elseif($Mode -eq 'equal') { $distance=[Math]::Abs([double]$Actual-[double]$Target)-$Tolerance }
        $violation=[Math]::Max(0.0,$distance)/[Math]::Max(1e-9,[Math]::Abs([double]$Target))
    } elseif($Status -eq 'fail') { $violation=1.0 }
    [void]$List.Add([pscustomobject][ordered]@{path=$Path;target=$Target;actual=$Actual;unit=$Unit;status=$Status;context=$Context;violation=$violation})
}

function Add-AL2ElementCountConstraints {
    param($Constraints,$Spec,[ValidateRange(0,2147483647)][int]$ActualElementCount)
    $context='Measured closed material segments; same-material dummy planes do not add elements; cemented materials and windows count.'
    $minimum=Get-AL2MValue $Spec 'min_elements' (Get-AL2MValue $Spec 'system.min_lens_elements')
    if($null -ne $minimum){Add-AL2MConstraint $Constraints 'system.min_elements' $minimum $ActualElementCount '' $context 'min'}
    Add-AL2MConstraint $Constraints 'system.max_elements' (Get-AL2MValue $Spec 'max_elements') $ActualElementCount '' $context 'max'
}

function Add-AL2MRange {
    param($List,[string]$Path,$Range,$Actual,[string]$Unit='mm',[string]$Context='')
    Add-AL2MConstraint $List ($Path+'.min') (Get-AL2MValue $Range 'min') $Actual $Unit $Context 'min' 1e-7
    Add-AL2MConstraint $List ($Path+'.max') (Get-AL2MValue $Range 'max') $Actual $Unit $Context 'max' 1e-7
}

function Get-AL2MThermalModel {
    param($Atp,$Dnf,$CatalogTemperature,$SurfaceTemperature,$ReferenceTemperature,$ReferencePressure,
          [bool]$PressureUniformKnown=$false,[bool]$PressureAtReference=$false)
    # CODE V 2026: ATP uses physical TMS/PRS; TEM/PRE only define reference air.
    # DNF=0 unavailable, 1 catalog formula, 2 user DNC. Tabulated dn/dT values
    # in an XML catalog are not evidence that ATP has usable formula coefficients.
    if(-not (Test-AL2MFinite $SurfaceTemperature)) {
        return [pscustomobject]@{status='not_evaluated';source='surface_temperature_unknown';context='Physical TMS could not be read; TEM alone does not establish the material temperature.'}
    }
    if($Atp -eq 1 -and $Dnf -in @(1,2)) {
        return [pscustomobject]@{status='pass';source=$(if($Dnf -eq 1){'active_catalog_dn_dt_formula'}else{'active_user_dn_dt_formula'});context='ATP is enabled and runtime DNF confirms a dn/dT formula. Indices use physical TMS/PRS. This confirms the active nominal optical model, not thermal expansion, operating-range performance, coating temperature response or vendor qualification.'}
    }
    $atCatalog=(Test-AL2MFinite $CatalogTemperature) -and (Test-AL2MFinite $ReferenceTemperature) -and
               [Math]::Abs([double]$CatalogTemperature-[double]$SurfaceTemperature) -le 1e-6 -and
               [Math]::Abs([double]$CatalogTemperature-[double]$ReferenceTemperature) -le 1e-6
    $standardPressure=(Test-AL2MFinite $ReferencePressure) -and [Math]::Abs([double]$ReferencePressure-760.0) -le 1e-6
    if($atCatalog -and $standardPressure -and $PressureUniformKnown -and $PressureAtReference) {
        return [pscustomobject]@{status='pass';source='catalog_measurement_conditions';context='Explicit catalog dispersion temperature equals physical TMS and reference TEM, with uniform standard pressure. No thermal index extrapolation is required for this nominal point; temperature sweeps remain unassessed.'}
    }
    if($Atp -eq 1 -and $Dnf -eq 0) {
        return [pscustomobject]@{status='conditional';source='missing_dn_dt_formula';context='ATP is enabled but runtime DNF=0: this material is not adjusted for temperature/pressure, and its stated measurement conditions do not establish the requested nominal model. Results remain conditional on the uncorrected catalog index approximation. Discrete dn/dT samples do not substitute for a DNC formula.'}
    }
    if($Atp -eq 0) {
        return [pscustomobject]@{status='conditional';source='automatic_index_adjustment_disabled';context='ATP is disabled and correspondence with explicit catalog measurement conditions was not established. Setting TEM/PRE or TMS/PRS alone does not modify refractive indices; nominal results are conditional on the uncorrected index approximation.'}
    }
    return [pscustomobject]@{status='not_evaluated';source='model_availability_unknown';context='The active ATP/DNF model could not be established. Nominal environment compliance is not inferred from reference settings alone.'}
}

function Get-AL2MSeqInfo {
    param([string]$Path,[int]$ImageSurface)
    $names=@{}; $nonSpherical=New-Object 'System.Collections.Generic.List[int]'
    $unsupported=New-Object 'System.Collections.Generic.List[string]'
    $current=0; $edge=@{}; $explicitClear=@{}; $nonCircular=New-Object 'System.Collections.Generic.List[int]'
    foreach($raw in [IO.File]::ReadAllLines($Path,[Text.Encoding]::Default)) {
        $line=($raw -split '!',2)[0].Trim()
        if(-not $line) { continue }
        # Only inspect CODE V's own WRL output; never execute this parser's input.
        if($line -match '^(SO|SI|S\d*)\s+(.+)$') {
            $label=$matches[1]; $body=$matches[2]
            if($label -eq 'SO') { $current=0 }
            elseif($label -eq 'SI') { $current=$ImageSurface }
            elseif($label -eq 'S') { $current++ }
            else { $current=[int]$label.Substring(1) }
            $parts=@($body -split '\s+')
            if($parts.Count -ge 3) { $names[$current]=$parts[2].Trim([char]39,[char]34) }
            else { $names[$current]='AIR' }
        } elseif($line -match '^GLA(?:\s+S(\d+))?\s+(.+)$') {
            $surface=$current
            if($matches[1]) { $surface=[int]$matches[1] }
            $names[$surface]=(($matches[2] -split '\s+')[0]).Trim([char]39,[char]34)
        }
        if($line -match '^(ASP|SPS|XYP|ZFR|BIC|CYL|TOR|CON)\b') {
            $surface=$current
            if($line -match '\bS(\d+)\b') { $surface=[int]$matches[1] }
            if(-not $nonSpherical.Contains($surface)) { [void]$nonSpherical.Add($surface) }
        }
        if($line -match '^(NSS|NSI|NSO|HOE|DOE|DIF|HOD|TIRO|GRA|GRIN)\b' -or $line -match '\bREFL\b') {
            [void]$unsupported.Add($line)
        }
        if($line -match '^(XDE|YDE|ZDE|ADE|BDE|CDE|DAR|BEN|TIL|DEC)\b') {
            # A saved nonzero coordinate break would invalidate axial Z and radial geometry.
            $numbers=@([regex]::Matches($line,'(?<![A-Za-z0-9])[-+]?\d+(?:\.\d*)?(?:[Ee][-+]?\d+)?') | ForEach-Object {$_.Value})
            if(@($numbers | Where-Object {[double]$_ -ne 0}).Count -gt 0) { [void]$unsupported.Add($line) }
        }
        if($line -match '^(REX|REY|ELX|ELY)\b' -or $line -match '^CIR\b.*\b(OBS|HOL)\b') {
            $surface=$current
            if($line -match '\bS(\d+)\b') { $surface=[int]$matches[1] }
            if(-not $nonCircular.Contains($surface)) { [void]$nonCircular.Add($surface) }
        }
        if($line -match '^(ADX|ADY|ARO)\b' -and $line -match '([-+]?(?:\d+(?:\.\d*)?|\.\d+)(?:[Ee][-+]?\d+)?)\s*$') {
            if([double]::Parse($matches[1],[Globalization.CultureInfo]::InvariantCulture) -ne 0) { [void]$unsupported.Add($line) }
        }
        if($line -match '^CIR\b') {
            $surface=$current
            if($line -match '\bS(\d+)\b') { $surface=[int]$matches[1] }
            if($line -match '([-+]?(?:\d+(?:\.\d*)?|\.\d+)(?:[Ee][-+]?\d+)?)\s*$') {
                $radius=[double]::Parse($matches[1],[Globalization.CultureInfo]::InvariantCulture)
                if($line -match '\bEDG\b') { $edge[$surface]=$radius }
                elseif($line -notmatch '\b(OBS|HOL)\b') { $explicitClear[$surface]=$radius }
            }
        }
    }
    return [pscustomobject]@{names=$names;non_spherical=@($nonSpherical.ToArray());unsupported=@($unsupported.ToArray());non_circular_apertures=@($nonCircular.ToArray());edge_radii=$edge;explicit_clear_radii=$explicitClear}
}

function Get-AL2MSag {
    param($Cv,[int]$Surface,[double]$Radius,[switch]$AlongX)
    Assert-AL2Active
    if($AlongX) { $value=$Cv.SAGF($Surface,1,$Radius,0.0) }
    else { $value=$Cv.SAGF($Surface,1,0.0,$Radius) }
    if(-not (Test-AL2MFinite $value)) { throw "Invalid sag at S$Surface r=$Radius" }
    return [double]$value
}

function Get-AL2MProfile {
    param($Cv,$Front,$Back,[double]$VertexGap,[double]$Radius,[int]$Samples=33)
    if($Radius -le 0) { throw 'A positive common clear radius is required for profile geometry.' }
    $samples=[Math]::Max(3,$Samples)
    $values=New-Object 'System.Collections.Generic.List[object]'
    for($i=0;$i -lt $samples;$i++) {
        $r=$Radius*$i/($samples-1.0)
        $gap=$VertexGap+(Get-AL2MSag $Cv $Back.number $r)-(Get-AL2MSag $Cv $Front.number $r)
        [void]$values.Add([pscustomobject]@{r_mm=$r;value_mm=$gap})
    }
    $ordered=@($values | Sort-Object value_mm)
    # Refine both extrema and small gaps; the requested uniform grid remains in the report.
    foreach($extreme in @($ordered[0],$ordered[$ordered.Count-1])) {
        $step=$Radius/($samples-1.0)
        foreach($offset in @(-0.75,-0.5,-0.25,0.25,0.5,0.75)) {
            $r=$extreme.r_mm+$offset*$step
            if($r -gt 0 -and $r -lt $Radius) {
                $gap=$VertexGap+(Get-AL2MSag $Cv $Back.number $r)-(Get-AL2MSag $Cv $Front.number $r)
                [void]$values.Add([pscustomobject]@{r_mm=$r;value_mm=$gap})
            }
        }
    }
    $ordered=@($values | Sort-Object value_mm)
    return [pscustomobject]@{radius_mm=$Radius;minimum_mm=$ordered[0].value_mm;maximum_mm=$ordered[$ordered.Count-1].value_mm;minimum_at_radius_mm=$ordered[0].r_mm;maximum_at_radius_mm=$ordered[$ordered.Count-1].r_mm;samples=@($values | Sort-Object r_mm);method='CODE V SAGF on uniform radial grid plus extrema refinement; spherical axial endpoints give exact extrema'}
}

function Get-AL2MScalarStats {
    param($Values)
    $v=@($Values | Where-Object {Test-AL2MFinite $_})
    if($v.Count -eq 0) { return [pscustomobject]@{min=$null;max=$null;mean=$null;count=0} }
    $m=$v | Measure-Object -Minimum -Maximum -Average
    return [pscustomobject]@{min=[double]$m.Minimum;max=[double]$m.Maximum;mean=[double]$m.Average;count=$v.Count}
}

function Get-AL2MPixelResponse {
    param($Detector,[double]$Frequency,[double]$Azimuth)
    $widths=@(Get-AL2MValue $Detector 'photosensitive_size_um_xy')
    $assumed=$false; $model='specified_uniform_rectangular_photosensitive_area'
    if($widths.Count -ne 2 -or -not (Test-AL2MFinite $widths[0]) -or -not (Test-AL2MFinite $widths[1]) -or [double]$widths[0] -le 0 -or [double]$widths[1] -le 0) {
        $widths=@(Get-AL2MValue $Detector 'pixel_pitch_um_xy')
        $assumed=$true; $model='assumed_uniform_full_pitch_rectangular_pixel'
    }
    if($widths.Count -ne 2 -or -not (Test-AL2MFinite $widths[0]) -or -not (Test-AL2MFinite $widths[1]) -or [double]$widths[0] -le 0 -or [double]$widths[1] -le 0) {
        return [pscustomobject]@{value=$null;assumed=$true;model='pixel_dimensions_unspecified';width_um_xy=$null}
    }
    # CODE V azimuth 0/RAD is horizontal (X) modulation, i.e. vertical bars;
    # azimuth 90/TAN is vertical (Y) modulation, i.e. horizontal bars.
    # References: diffraction/mtf.2.18 and optimization/Opt_4_ErrorFunctions.05.15.
    $a=$Azimuth*[Math]::PI/180
    $sincArguments=@(($Frequency*[double]$widths[0]*0.001*[Math]::Cos($a)),($Frequency*[double]$widths[1]*0.001*[Math]::Sin($a)))
    $response=1.0
    foreach($v in $sincArguments) { if([Math]::Abs($v) -gt 1e-14) { $response*=([Math]::Sin([Math]::PI*$v)/([Math]::PI*$v)) } }
    return [pscustomobject]@{value=[Math]::Abs($response);assumed=$assumed;model=$model;width_um_xy=$widths}
}

function Get-AL2MFieldScope {
    param($Fields,$Scope,$Detector,[double]$TargetEfl)
    $indices=@(); for($i=1;$i -le $Fields.Count;$i++) { $indices+=,$i }
    $known=$false; $reason='Acceptance field scope unspecified; all measured fields shown as a diagnostic.'
    if($null -ne $Scope) {
        $scopeText=([string]$Scope).ToLowerInvariant()
        if($scopeText -in @('all','all_fields','all_requested_fields','full_design','full_design_field','full_design_field_all_samples')) {
            $known=$true; $reason='All configured design fields.'
        } elseif($scopeText -in @('detector','detector_active','detector_active_field','detector_diagonal')) {
            $half=Get-AL2MValue $Detector 'ideal_diagonal_full_fov_deg'
            if(Test-AL2MFinite $half) { $half=[double]$half/2.0 }
            else {
                $size=@(Get-AL2MValue $Detector 'active_size_mm_xy')
                if($size.Count -eq 2 -and (Test-AL2MFinite $size[0]) -and (Test-AL2MFinite $size[1]) -and [Math]::Abs($TargetEfl) -gt 0) {
                    $half=[Math]::Atan([Math]::Sqrt([double]$size[0]*[double]$size[0]+[double]$size[1]*[double]$size[1])/(2*[Math]::Abs($TargetEfl)))*180/[Math]::PI
                }
            }
            if(Test-AL2MFinite $half) {
                $indices=@(); for($i=0;$i -lt $Fields.Count;$i++) { if([Math]::Abs([double]$Fields[$i]) -le [double]$half+1e-6) { $indices+=,($i+1) } }
                $known=($indices.Count -gt 0); $reason='Configured field samples within the detector diagonal half-angle; boundary coverage is reported separately.'
            }
        } else { $reason='Unrecognized acceptance field scope: '+[string]$Scope }
    }
    return [pscustomobject]@{indices=$indices;known=$known;context=$reason}
}

function Get-AL2MRequirementLeaves {
    param($Value,[string]$Path='')
    if($null -eq $Value) { return }
    if($Value -is [string]) { if(-not [string]::IsNullOrWhiteSpace($Value)) { [pscustomobject]@{path=$Path;value=$Value} }; return }
    if($Value -is [System.Collections.IDictionary]) {
        foreach($key in $Value.Keys) { $next=[string]$key; if($Path) { $next=$Path+'.'+$key }; Get-AL2MRequirementLeaves $Value[$key] $next }; return
    }
    if($Value -is [System.Collections.IList]) { if($Value.Count -gt 0) { [pscustomobject]@{path=$Path;value=$Value} }; return }
    if($Value -is [pscustomobject]) {
        foreach($property in $Value.PSObject.Properties) { $next=$property.Name; if($Path) { $next=$Path+'.'+$next }; Get-AL2MRequirementLeaves $property.Value $next }; return
    }
    [pscustomobject]@{path=$Path;value=$Value}
}

function Add-AL2MRequirementCoverage {
    param($Spec,$Constraints,$Metrics,$Structure=$null)
    # Explicit source-to-evidence mapping, not the request parser's key whitelist.
    # A recognized input without an implemented check is still not_evaluated.
    $aliases=@{
        'system.type'='system.axial_sequential_refractive'; 'system.object_distance'='system.object_at_infinity'
        'system.min_lens_elements'='system.min_elements'; 'system.max_lens_elements'='system.max_elements'; 'system.surface_form'='system.surface_form'
        'system.aspheric_surface_count'='system.aspheric_surface_count'; 'system.baseline_group_elements'='system.group_elements'
        'system.image_surface'='system.image_surface_plane'; 'system.window_counted_as_lens_element'='system.window_counted_as_lens_element'
        'first_order.codev_signed_efl_target_mm'='first_order.efl_mm'; 'first_order.efl_magnitude_target_mm'='first_order.efl_magnitude_mm'
        'first_order.entrance_pupil_diameter_mm'='first_order.entrance_pupil_mm'; 'first_order.paraxial_f_number_derived'='first_order.f_number'
        'first_order.efl_acceptance_tolerance_mm'='first_order.efl_mm'; 'first_order.entrance_pupil_acceptance_tolerance_mm'='first_order.entrance_pupil_mm'
        'first_order.image_height_acceptance_tolerance_mm'='first_order.ideal_max_image_semi_height_mm'
        'first_order.competition_f_number_range.min'='structure.aperture.physical_f_number_min'; 'first_order.competition_f_number_range.max'='structure.aperture.physical_f_number_max'
        'first_order.f_number_range.min'='structure.aperture.physical_f_number_min'; 'first_order.f_number_range.max'='structure.aperture.physical_f_number_max'
        'spectrum.reference_index_1_based'='spectrum.reference_index'; 'spectrum.current_spectral_weights'='spectrum.spectral_weights[*]'
        'spectrum.wavelengths_nm'='spectrum.wavelengths_nm[*]'; 'spectrum.band_um'='spectrum.band_um.*'
        'evaluation.field_angles_deg'='evaluation.fields_deg[*]'; 'evaluation.field_weights'='evaluation.field_weights[*]'
        'evaluation.focus_rule'='evaluation.focus_rule'; 'evaluation.per_field_best_focus_allowed'='evaluation.per_field_best_focus_allowed'
        'evaluation.mtf_frequencies_lp_per_mm'='evaluation.mtf_frequency_coverage'; 'evaluation.reported_mtf_components'='evaluation.reported_mtf_components'
        'image_quality.max_rms_wavefront_waves'='image_quality.max_rms_wavefront_waves*'
        'image_quality.max_rms_spot_diameter_mm'='image_quality.max_rms_spot_diameter_mm*'
        'image_quality.geometric_effective_ray_fraction_min'='image_quality.geometric_effective_ray_fraction_min.*'
        'image_quality.system_mtf_includes_pixel_response'='image_quality.system_mtf_includes_pixel_response'
        'image_quality.mtf_acceptance_field_scope'='image_quality.system_mtf_at_nyquist_min'
        'image_quality.mtf_acceptance_spectral_and_direction_aggregation'='image_quality.system_mtf_at_nyquist_min'
        'image_quality.distortion_acceptance_field_scope'='image_quality.distortion_abs_max_percent'
        'image_quality.distortion_acceptance_wavelength_rule'='image_quality.distortion_abs_max_percent'
        'mechanical.element_center_thickness_mm.min'='mechanical.element[*].center_thickness_mm.min'
        'mechanical.element_center_thickness_mm.max'='mechanical.element[*].center_thickness_mm.max'
        'mechanical.element_full_aperture_thickness_min_mm'='mechanical.element[*].full_aperture_thickness_min_mm'
        'mechanical.element_max_to_min_thickness_ratio_max'='mechanical.element[*].max_to_min_thickness_ratio_max'
        'mechanical.effective_diameter_to_center_thickness_ratio_max'='mechanical.element[*].effective_diameter_to_center_thickness_ratio_max'
        'mechanical.adjacent_lens_center_air_gap_mm.min'='mechanical.air_gap[*].center_mm.min'
        'mechanical.adjacent_lens_center_air_gap_mm.max'='mechanical.air_gap[*].center_mm.max'
        'mechanical.adjacent_lens_full_aperture_air_clearance_min_mm'='mechanical.air_gap[*].full_aperture_clearance_min_mm'
        'mechanical.effective_aperture_surface_slope_max_deg'='mechanical.surface[*].effective_aperture_surface_slope_max_deg'
        'cold_stop.location'='cold_stop.location'; 'materials.final_allowed_grades'='materials.element[*].allowed_grade'
        'materials.fixed_material_sequence'='materials.fixed_material_sequence'
        'environment.nominal_design_temperature_c'='environment.nominal_temperature_pressure_modeled'; 'environment.nominal_pressure_atm'='environment.nominal_temperature_pressure_modeled'
    }
    $audit=New-Object 'System.Collections.Generic.List[object]'
    foreach($leaf in @(Get-AL2MRequirementLeaves (Get-AL2MValue $Spec 'requirements'))) {
        $path=$leaf.path; $value=$leaf.value; $role='hard_requirement'; $status='not_evaluated'; $matched=@()
        if($path -match '^(document_type|schema_name|schema_version|project|name|prepared_date|sources|source|value_semantics|autolens_0_1_compatibility|search|metadata)(\.|$)' -or
           $path -match '(^|\.)(note|notes|description|source|sources|metadata)(\.|$)' -or
           $path -in @('evaluation.report_field_ranges','mechanical.profile_check_note','cold_stop.diameter_status','materials.historical_research_candidates','materials.policy','tolerancing.selected_grade','tolerancing.budget_source')) {
            $role='metadata'; $status='not_an_acceptance_criterion'
        } elseif($path -match '^structure\.') {
            $role='structure_search_policy'; $status='reported_separately_in_structure_verification'
        } elseif($path -in @('mechanical.ttl_mm.target','mechanical.last_refracting_vertex_to_image_mm.target','cold_stop.stop_to_focal_plane_mm.target','image_quality.geometric_effective_ray_fraction_target')) {
            $role='optimization_preference'; $status='not_an_acceptance_criterion'
        } elseif($path -in @('detector.array_pixels_xy','detector.pixel_pitch_um_xy','detector.active_size_mm_xy','detector.photosensitive_size_um_xy','detector.nyquist_frequency_lp_per_mm')) {
            $role='declared_detector_model_input'; $status='consumed_as_input_not_hardware_verification'
        } else {
            $pattern=$path; if($aliases.ContainsKey($path)) { $pattern=$aliases[$path] }
            # Use escaped regex so literal array brackets do not become wildcard character classes.
            $regex='^'+[regex]::Escape($pattern).Replace('\*','.*')+'$'
            $matched=@($Constraints | Where-Object {$_.path -match $regex})
            if($pattern -like 'structure.aperture.*' -and $null -ne $Structure){$matched+=@($Structure.checks|Where-Object{$_.path -match $regex -and $_.hard})}
            if($matched.Count -eq 0) {
                Add-AL2MConstraint $Constraints $path $value $null '' 'Nonempty source requirement has no implemented independent verification. Being a recognized configuration key does not establish compliance.' 'max' 0 'not_evaluated'
                $matched=@($Constraints[$Constraints.Count-1])
            }
            if(@($matched | Where-Object {$_.status -eq 'fail'}).Count -gt 0) { $status='fail' }
            elseif(@($matched | Where-Object {$_.status -eq 'not_evaluated'}).Count -gt 0) { $status='not_evaluated' }
            elseif(@($matched | Where-Object {$_.status -eq 'conditional'}).Count -gt 0) { $status='conditional' }
            elseif(@($matched | Where-Object {$_.status -eq 'pass'}).Count -eq $matched.Count) { $status='pass' }
            else { $status='not_an_acceptance_criterion' }
        }
        [void]$audit.Add([pscustomobject]@{path=$path;role=$role;status=$status;evidence_constraints=@($matched | ForEach-Object {$_.path})})
    }
    $Metrics.requirement_coverage=@($audit.ToArray())
}

function Measure-AL2Candidate {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)]$Cv,[Parameter(Mandatory=$true)]$Spec,
          [int]$Nrd=60,[int]$RayRings=5,[int]$RayAngles=16,[Parameter(Mandatory=$true)][string]$WorkDir)
    Assert-AL2Active
    $RayRings=[Math]::Max(2,$RayRings);$RayAngles=[Math]::Max(8,$RayAngles)
    $errors=New-Object 'System.Collections.Generic.List[string]'
    $warnings=New-Object 'System.Collections.Generic.List[string]'
    $constraints=New-Object 'System.Collections.Generic.List[object]'
    $surfaces=New-Object 'System.Collections.Generic.List[object]'
    $lenses=New-Object 'System.Collections.Generic.List[object]'
    $intermediate=New-Object 'System.Collections.Generic.List[object]'
    $rayRows=New-Object 'System.Collections.Generic.List[object]'
    $distortionRows=New-Object 'System.Collections.Generic.List[object]'
    $mtfRows=New-Object 'System.Collections.Generic.List[object]'
    $rmsRows=New-Object 'System.Collections.Generic.List[object]'
    $spotRows=New-Object 'System.Collections.Generic.List[object]'
    $craRows=New-Object 'System.Collections.Generic.List[object]'
    $environmentRows=New-Object 'System.Collections.Generic.List[object]'
    $geometry=[ordered]@{lenses=@();air_gaps=@();surfaces=@();ttl_mm=$null;last_refracting_vertex_to_image_mm=$null;last_model_surface_to_image_mm=$null;image_profile_clearance_mm=$null;total_glass_center_thickness_mm=$null;cold_stop=$null}
    $first=[ordered]@{}
    $prescription=[ordered]@{surfaces=@();lenses=@();intermediate_images=@();stop_surface=$null;image_surface=$null;image_z_mm=$null;export_path=$null;geometry_domain='axial spherical sequential refractive; actual clear apertures'}
    $metrics=[ordered]@{first_order=$first;geometry=$geometry;rays=@();mtf=@();distortion=@();wavefront=@();materials=@();tolerancing=$null;requirement_coverage=@();sampling=[ordered]@{mtf_nrd=$Nrd;wavefront_nrd=$Nrd;ray_rings=$RayRings;ray_angles=$RayAngles;ray_rule='equal-area annuli, radial area midpoints, uniform azimuth; all launched pupil samples remain in denominator'};measurement_complete=$false}
    $mechanical=Get-AL2MValue $Spec 'mechanical' @{}
    $cold=Get-AL2MValue $Spec 'cold_stop' @{}
    $iq=Get-AL2MValue $Spec 'image_quality' @{}
    $detector=Get-AL2MValue $Spec 'detector' @{}
    $evaluation=Get-AL2MValue $Spec 'evaluation' @{}
    $fields=@(Get-AL2MValue $Spec 'fields_deg')
    $waves=@(Get-AL2MValue $Spec 'wavelengths_nm')
    $weights=@(Get-AL2MValue $Spec 'spectral_weights')
    $ref=[int](Get-AL2MValue $Spec 'reference_index' 1)
    $frequencies=@(Get-AL2MValue $evaluation 'mtf_frequencies_lp_per_mm' @())
    $frequencies=@($frequencies | Where-Object {(Test-AL2MFinite $_) -and [double]$_ -ge 0})
    $rmsTarget=Get-AL2MValue $iq 'max_rms_wavefront_waves'
    $spotTarget=Get-AL2MValue $iq 'max_rms_spot_diameter_mm'
    $craTarget=Get-AL2MValue $detector 'maximum_chief_ray_angle_deg'
    if($null -eq $rmsTarget) { $rmsTarget=Get-AL2MValue $Spec 'max_rms_wavefront_waves' }
    $nrd=[Math]::Max(3,$Nrd); $RayRings=[Math]::Max(1,$RayRings); $RayAngles=[Math]::Max(4,$RayAngles)
    $exportInfo=$null; $imageSurface=0; $last=0; $stop=0; $actualFields=@(); $actualWaves=@(); $actualWeights=@(); $actualXFields=@(); $actualFieldWeights=@(); $vignetting=@()
    try {
        $imageSurface=[int]$Cv.SurfaceCount-1; $last=$imageSurface-1; $stop=[int]$Cv.StopSurface
        if($last -lt 2) { throw 'The candidate has fewer than two physical surfaces.' }
        $first.dimension_enum=[int]$Cv.Dimension
        if($first.dimension_enum -ne 2) { throw 'The metric backend requires millimeters (CODE V Dimension enum 2).' }
        $first.efl_mm=Get-AL2MNumber $Cv '(EFL Z1)'
        $first.entrance_pupil_mm=Get-AL2MNumber $Cv '(EPD Z1)'
        $first.f_number_codev=Get-AL2MNumber $Cv '(FNO Z1)'
        $first.f_number_from_efl_epd=[Math]::Abs($first.efl_mm)/$first.entrance_pupil_mm
        $first.temperature_c=Get-AL2MNumber $Cv '(TEM)'
        $first.pressure_mm_hg=Get-AL2MNumber $Cv '(PRE)'
        $first.pressure_atm=$first.pressure_mm_hg/760.0
        $first.reference_index=[int](Get-AL2MNumber $Cv '(REF Z1)')
        $first.zoom_count=[int]$Cv.ZoomCount
        $first.field_count=[int]$Cv.FieldCount
        $first.wavelength_count=[int]$Cv.WavelengthCount
        $first.image_defocus_mm=Get-AL2MNumber $Cv '(THI SI Z1)'
        $first.image_distance_plus_defocus_mm=Get-AL2MNumber $Cv '(IMD Z1)'
        $first.object_distance_mm=Get-AL2MNumber $Cv '(THI S0 Z1)'
        $prescription.object_indices=@()
        for($ow=1;$ow -le [int]$Cv.WavelengthCount;$ow++){$prescription.object_indices+=,(Get-AL2MNumber $Cv "(IND S0 Z1 W$ow ABS)")}
        $first.object_is_air=(@($prescription.object_indices|Where-Object{[Math]::Abs([double]$_-1) -gt 0.02}).Count -eq 0)
        $first.ffo_mm=Get-AL2MNumber $Cv '(FFO Z1)'
        $first.ifo_mm=Get-AL2MNumber $Cv '(IFO Z1)'
        $first.nfo=[int](Get-AL2MNumber $Cv '(NFO Z1)')
        $first.aperture_check_mode=[int](Get-AL2MNumber $Cv '(CA)')
        try { $first.auto_temperature_pressure=[int](Get-AL2MNumber $Cv '(ATP)') } catch { $first.auto_temperature_pressure=$null }
        $objectTemp=$null; $objectPressure=$null
        try { $objectTemp=Get-AL2MNumber $Cv '(TMS S0 Z1)'; $objectPressure=Get-AL2MNumber $Cv '(PRS S0 Z1)' }
        catch { [void]$warnings.Add('Object-space physical temperature/pressure could not be read: '+$_.Exception.Message) }
        [void]$environmentRows.Add([pscustomobject]@{surface=0;temperature_c=$objectTemp;pressure_mm_hg=$objectPressure;dn_dt_formula_source=$null})
        for($f=1;$f -le $first.field_count;$f++) {
            $actualFields+=,(Get-AL2MNumber $Cv "(YAN F$f Z1)")
            $actualXFields+=,(Get-AL2MNumber $Cv "(XAN F$f Z1)")
            if($null -ne (Get-AL2MValue $Spec 'field_weights')) { $actualFieldWeights+=,(Get-AL2MNumber $Cv "(WTF F$f Z1)") }
            foreach($code in @('VUY','VLY','VUX','VLX')) { $vignetting+=,(Get-AL2MNumber $Cv "($code F$f Z1)") }
        }
        for($w=1;$w -le $first.wavelength_count;$w++) {
            $actualWaves+=,(Get-AL2MNumber $Cv "(WL W$w)")
            $actualWeights+=,(Get-AL2MNumber $Cv "(WTW W$w Z1)")
        }
        $first.fields_deg=$actualFields; $first.x_fields_deg=$actualXFields; $first.field_weights=$actualFieldWeights; $first.wavelengths_nm=$actualWaves; $first.spectral_weights=$actualWeights; $first.vignetting=$vignetting
        if(-not [IO.Directory]::Exists($WorkDir)) { [void][IO.Directory]::CreateDirectory($WorkDir) }
        $export=Join-Path $WorkDir ('metrics_prescription_'+[Guid]::NewGuid().ToString('N')+'.seq')
        if($export.Contains('"') -or $export.Contains("`r") -or $export.Contains("`n")) { throw 'Invalid prescription export path.' }
        [void](Invoke-AL2Command -Cv $Cv -Text ('WRL "'+$export.Replace('\','/')+'"'))
        if(-not [IO.File]::Exists($export)) { throw 'WRL did not create the requested audit prescription.' }
        $prescription.export_path=$export
        $exportInfo=Get-AL2MSeqInfo $export $imageSurface
        $z=0.0
        for($s=1;$s -le $imageSurface;$s++) {
            $thi=Get-AL2MNumber $Cv "(THI S$s Z1)"
            $cy=Get-AL2MNumber $Cv "(CUY S$s Z1)"
            $cx=Get-AL2MNumber $Cv "(CUX S$s Z1)"
            $indices=@()
            for($w=1;$w -le $first.wavelength_count;$w++) { $indices+=,(Get-AL2MNumber $Cv "(IND S$s Z1 W$w ABS)") }
            $radius=$null
            if($s -lt $imageSurface) { $radius=Get-AL2MNumber $Cv "(MAV S$s Z1)" }
            $material='UNKNOWN'
            if($exportInfo.names.ContainsKey($s)) { $material=[string]$exportInfo.names[$s] }
            $isGlass=([Math]::Abs([double]$indices[$first.reference_index-1]-1.0) -gt 0.02)
            # CUX is an independently stored parameter for nonrotational surfaces;
            # its unused value is not evidence that an ordinary SPH is nonspherical.
            $isSphere=(-not ($exportInfo.non_spherical -contains $s))
            $surfaceTemp=$null; $surfacePressure=$null; $dnf=$null
            try {
                $surfaceTemp=Get-AL2MNumber $Cv "(TMS S$s Z1)"
                $surfacePressure=Get-AL2MNumber $Cv "(PRS S$s Z1)"
                if($isGlass) { $dnf=[int](Get-AL2MNumber $Cv "(DNF S$s Z1)") }
            } catch { [void]$warnings.Add("Physical temperature/pressure or dn/dT model S${s}: "+$_.Exception.Message) }
            [void]$environmentRows.Add([pscustomobject]@{surface=$s;temperature_c=$surfaceTemp;pressure_mm_hg=$surfacePressure;dn_dt_formula_source=$dnf})
            $row=[pscustomobject][ordered]@{number=$s;z_vertex_mm=$z;thickness_mm=$thi;curvature_y_per_mm=$cy;curvature_x_per_mm=$cx;clear_radius_mm=$radius;edge_radius_mm=$null;material_after=$material;indices_after=$indices;is_glass_after=$isGlass;is_spherical=$isSphere;is_stop=($s -eq $stop);surface_temperature_c=$surfaceTemp;surface_pressure_mm_hg=$surfacePressure;dn_dt_formula_source=$dnf}
            if($exportInfo.edge_radii.ContainsKey($s)) { $row.edge_radius_mm=$exportInfo.edge_radii[$s] }
            [void]$surfaces.Add($row)
            if($s -lt $imageSurface) { $z+=$thi }
        }
        $prescription.surfaces=@($surfaces.ToArray()); $prescription.stop_surface=$stop; $prescription.image_surface=$imageSurface
        $prescription.image_z_mm=$z+$first.image_defocus_mm
        $geometry.ttl_mm=$prescription.image_z_mm
    } catch {
        [void]$errors.Add('Prescription/first-order measurement failed: '+$_.Exception.Message)
        Add-AL2MConstraint $constraints 'measurement.prescription' 'valid CODE V prescription' $null '' $_.Exception.Message 'text'
        Add-AL2MRequirementCoverage $Spec $constraints $metrics
        return [pscustomobject]@{Metrics=[pscustomobject]$metrics;Constraints=@($constraints.ToArray());Errors=@($errors.ToArray());Warnings=@($warnings.ToArray());Prescription=[pscustomobject]$prescription}
    }
    $eflTarget=Get-AL2MValue $Spec 'efl_mm'
    $eflTolerance=Get-AL2MValue $Spec 'efl_tolerance_mm'
    if(-not (Test-AL2MFinite $eflTolerance)) { $eflTolerance=[Math]::Max(1e-6,[Math]::Abs([double]$eflTarget)*1e-4); [void]$warnings.Add('EFL acceptance uses an explicit numerical search tolerance of |target|*1e-4 because no engineering tolerance was supplied.') }
    Add-AL2MConstraint $constraints 'first_order.efl_mm' $eflTarget $first.efl_mm 'mm' ('Signed CODE V EFL; tolerance='+$eflTolerance) 'equal' $eflTolerance
    Add-AL2MConstraint $constraints 'first_order.efl_magnitude_mm' (Get-AL2MValue $Spec 'first_order.efl_magnitude_target_mm') ([Math]::Abs($first.efl_mm)) 'mm' ('Magnitude of measured signed CODE V EFL; tolerance='+$eflTolerance) 'equal' $eflTolerance
    $epdTarget=Get-AL2MValue $Spec 'entrance_pupil_mm'
    $epdTolerance=Get-AL2MValue $Spec 'first_order.entrance_pupil_acceptance_tolerance_mm'
    if(-not (Test-AL2MFinite $epdTolerance)) { $epdTolerance=[Math]::Max(1e-6,[Math]::Abs([double]$epdTarget)*1e-5) }
    Add-AL2MConstraint $constraints 'first_order.entrance_pupil_mm' $epdTarget $first.entrance_pupil_mm 'mm' ('Requested tolerance if supplied, otherwise numerical specification consistency; tolerance='+$epdTolerance+' mm.') 'equal' $epdTolerance
    Add-AL2MConstraint $constraints 'first_order.f_number' (Get-AL2MValue $Spec 'f_number') $first.f_number_from_efl_epd '' '|signed EFL| / measured EPD; CODE V FNO is also recorded.' 'equal' 0.0002
    Add-AL2MConstraint $constraints 'environment.temperature_c' (Get-AL2MValue $Spec 'temperature_c') $first.temperature_c 'degC' 'Reference TEM; per-material temperature behavior recorded separately.' 'equal' 1e-6
    Add-AL2MConstraint $constraints 'environment.pressure_atm' (Get-AL2MValue $Spec 'pressure_atm') $first.pressure_atm 'atm' 'CODE V PRE is mm Hg; divided by 760.' 'equal' 1e-7
    foreach($envRow in $environmentRows) {
        Add-AL2MConstraint $constraints ("environment.surface[$($envRow.surface)].temperature_c") (Get-AL2MValue $Spec 'temperature_c') $envRow.temperature_c 'degC' 'Physical surface and following-medium TMS, independently read rather than inferred from reference TEM.' 'equal' 1e-6
        $pAtm=$null; if(Test-AL2MFinite $envRow.pressure_mm_hg) { $pAtm=[double]$envRow.pressure_mm_hg/760.0 }
        Add-AL2MConstraint $constraints ("environment.surface[$($envRow.surface)].pressure_atm") (Get-AL2MValue $Spec 'pressure_atm') $pAtm 'atm' 'Actual PRS, independently read. Pressure affects airspaces when ATP is enabled.' 'equal' 1e-7
    }
    Add-AL2MConstraint $constraints 'spectrum.reference_index' $ref $first.reference_index '' '' 'equal'
    Add-AL2MConstraint $constraints 'spectrum.reference_wavelength_nm' (Get-AL2MValue $Spec 'spectrum.reference_wavelength_nm') $actualWaves[$first.reference_index-1] 'nm' 'Actual wavelength at the measured CODE V reference index.' 'equal' 1e-6
    $band=@(Get-AL2MValue $Spec 'spectrum.band_um'); $bandActual=Get-AL2MScalarStats $actualWaves
    if($band.Count -eq 2 -and $null -ne $band[0]) {
        Add-AL2MConstraint $constraints 'spectrum.band_um.min' $band[0] ($bandActual.min/1000.0) 'um' 'Endpoints of the configured sampled wavelength band.' 'equal' 1e-7
        Add-AL2MConstraint $constraints 'spectrum.band_um.max' $band[1] ($bandActual.max/1000.0) 'um' 'Endpoints of the configured sampled wavelength band.' 'equal' 1e-7
    }
    $fieldStats=Get-AL2MScalarStats @($actualFields | ForEach-Object {[Math]::Abs($_)})
    $first.design_half_field_deg=$fieldStats.max; $first.ideal_max_image_semi_height_mm=[Math]::Abs($first.efl_mm)*[Math]::Tan($fieldStats.max*[Math]::PI/180)
    Add-AL2MConstraint $constraints 'first_order.design_half_field_deg' (Get-AL2MValue $Spec 'half_field_deg') $fieldStats.max 'deg' 'Largest configured meridional object-space half-angle.' 'equal' 1e-7
    Add-AL2MConstraint $constraints 'first_order.design_full_field_deg' (Get-AL2MValue $Spec 'first_order.design_full_field_deg') (2*$fieldStats.max) 'deg' 'Symmetric full design angular field.' 'equal' 1e-7
    $heightTol=Get-AL2MValue $Spec 'first_order.image_height_acceptance_tolerance_mm'
    if(-not (Test-AL2MFinite $heightTol)) { $heightTol=[Math]::Abs([Math]::Tan($fieldStats.max*[Math]::PI/180))*$eflTolerance+1e-6 }
    Add-AL2MConstraint $constraints 'first_order.ideal_max_image_semi_height_mm' (Get-AL2MValue $Spec 'first_order.ideal_max_image_semi_height_mm') $first.ideal_max_image_semi_height_mm 'mm' ('Paraxial ideal magnitude from measured EFL and maximum field; real chief-ray distortion is separate. Tolerance='+$heightTol+' mm.') 'equal' $heightTol
    Add-AL2MConstraint $constraints 'system.zoom_count' 1 $first.zoom_count '' 'This backend evaluates one sequential configuration.' 'equal'
    Add-AL2MConstraint $constraints 'system.object_at_infinity' $true ([Math]::Abs($first.object_distance_mm) -ge 1e8) '' 'CODE V large finite infinity convention: |THI S0| >= 1e8 mm.' 'bool'
    Add-AL2MConstraint $constraints 'evaluation.field_count' $fields.Count $actualFields.Count '' '' 'equal'
    Add-AL2MConstraint $constraints 'spectrum.wavelength_count' $waves.Count $actualWaves.Count '' '' 'equal'
    for($i=0;$i -lt $fields.Count;$i++) {
        $v=$null; if($i -lt $actualFields.Count) { $v=$actualFields[$i] }
        Add-AL2MConstraint $constraints ("evaluation.fields_deg[$i]") $fields[$i] $v 'deg' '' 'equal' 1e-7
        $fieldWeights=@(Get-AL2MValue $Spec 'field_weights')
        if($fieldWeights.Count -gt $i -and $null -ne $fieldWeights[$i]) {
            $weightActual=$null; if($actualFieldWeights.Count -gt $i) { $weightActual=$actualFieldWeights[$i] }
            Add-AL2MConstraint $constraints ("evaluation.field_weights[$i]") $fieldWeights[$i] $weightActual '' 'Actual CODE V WTF field weight.' 'equal' 1e-8
        }
    }
    for($i=0;$i -lt $waves.Count;$i++) {
        $v=$null; if($i -lt $actualWaves.Count) { $v=$actualWaves[$i] }
        Add-AL2MConstraint $constraints ("spectrum.wavelengths_nm[$i]") $waves[$i] $v 'nm' '' 'equal' 1e-6
        $v=$null; if($i -lt $actualWeights.Count) { $v=$actualWeights[$i] }
        $target=$null; if($i -lt $weights.Count) { $target=$weights[$i] }
        Add-AL2MConstraint $constraints ("spectrum.spectral_weights[$i]") $target $v '' '' 'equal' 1e-8
    }
    Add-AL2MConstraint $constraints 'evaluation.common_nominal_plane' $true (($first.ffo_mm -eq 0) -and ($first.ifo_mm -eq 0) -and ($first.nfo -eq 1)) '' 'All MTF and RMS calls use nominal focus; no field or wavelength receives a focus adjustment.' 'bool'
    $focusRule=Get-AL2MValue $evaluation 'focus_rule'
    $focusKnown=([string]$focusRule -in @('single_common_nominal_image_plane','common_nominal','common_nominal_image_plane'))
    Add-AL2MConstraint $constraints 'evaluation.focus_rule' $focusRule 'single_common_nominal_image_plane' '' 'Implemented shared nominal plane; unrecognized focus rules are not silently substituted.' 'text' 0 $(if($null -eq $focusRule){'unspecified'}elseif($focusKnown){'pass'}else{'not_evaluated'})
    Add-AL2MConstraint $constraints 'evaluation.per_field_best_focus_allowed' (Get-AL2MValue $evaluation 'per_field_best_focus_allowed') $false '' 'Nominal independent measurement never adjusts each field to its own best plane; an allowance of true does not require such adjustment.' 'bool' 0 $(if($null -eq (Get-AL2MValue $evaluation 'per_field_best_focus_allowed')){'unspecified'}else{'pass'})
    Add-AL2MConstraint $constraints 'evaluation.meridional_y_fields' $true (@($actualXFields | Where-Object {[Math]::Abs($_) -gt 1e-9}).Count -eq 0) '' 'Azimuth 0/90 is reported as RAD/TAN for fields in the Y-Z meridian.' 'bool'
    $pupilUnvignetted=(@($vignetting | Where-Object {[Math]::Abs($_) -gt 1e-9}).Count -eq 0)
    Add-AL2MConstraint $constraints 'evaluation.unvignetted_specification' $true $pupilUnvignetted '' 'Requested setup consistency. RSI itself ignores vignette factors and launches from the full paraxial EPD at the real entrance-pupil location.' 'bool'
    Add-AL2MConstraint $constraints 'evaluation.aperture_check_mode' 1 $first.aperture_check_mode '' 'CA YES is required so BLS checks both default and explicit physical apertures; CA NO would create false full throughput.' 'equal'
    Add-AL2MConstraint $constraints 'system.image_surface_plane' $true ($surfaces[$imageSurface-1].is_spherical -and [Math]::Abs($surfaces[$imageSurface-1].curvature_y_per_mm) -lt 1e-12) '' 'Planar spherical-type image surface; unused CUX is not used to redefine an SPH surface.' 'bool'
    $sphereCount=@($surfaces | Where-Object {-not $_.is_spherical}).Count
    Add-AL2MConstraint $constraints 'system.aspheric_surface_count' (Get-AL2MValue $Spec 'system.aspheric_surface_count') $sphereCount '' 'Count of saved non-spherical surface types; image is separately required planar.' 'equal'
    $surfaceForm=Get-AL2MValue $Spec 'system.surface_form'
    Add-AL2MConstraint $constraints 'system.surface_form' $surfaceForm $(if($sphereCount -eq 0){'spherical'}else{'non_spherical'}) '' 'Full-profile verification currently supports spherical axial surfaces; other forms remain unverified.' 'text' 0 $(if($null -eq $surfaceForm){'unspecified'}elseif($sphereCount -eq 0 -and $surfaceForm -in @('spherical','spherical_or_aspherical')){'pass'}else{'not_evaluated'})
    if([bool](Get-AL2MValue $Spec 'spherical_only' $false)) { Add-AL2MConstraint $constraints 'system.non_spherical_surface_count' 0 $sphereCount '' 'Based on WRL surface types; actual X/Y sphere sag is independently checked.' 'equal' }
    Add-AL2MConstraint $constraints 'system.axial_sequential_refractive' 0 $exportInfo.unsupported.Count '' ($exportInfo.unsupported -join '; ') 'equal'
    # A material segment is one element; cemented materials remain distinct elements.
    # Same-medium dummy planes are traversed without adding a lens.
    $s=1
    while($s -le $last) {
        $front=$surfaces[$s-1]
        if(-not $front.is_glass_after) { $s++; continue }
        $end=$s+1
        while($end -lt $imageSurface) {
            $next=$surfaces[$end-1]
            $same=$next.is_glass_after
            if($same -and $front.material_after -ne 'UNKNOWN' -and $next.material_after -ne 'UNKNOWN') { $same=($next.material_after -eq $front.material_after) }
            if($same) {
                for($w=0;$w -lt $front.indices_after.Count;$w++) { if([Math]::Abs($next.indices_after[$w]-$front.indices_after[$w]) -gt 1e-9) { $same=$false; break } }
            }
            if(-not $same) { break }
            $end++
        }
        if($end -ge $imageSurface) { [void]$errors.Add("Unterminated glass segment from S$s to the image; not a closed finite lens element."); break }
        $back=$surfaces[$end-1]
        $radius=[Math]::Min([double]$front.clear_radius_mm,[double]$back.clear_radius_mm)
        $lens=[pscustomobject][ordered]@{index=$lenses.Count+1;front_surface=$s;back_surface=$end;material=$front.material_after;indices=$front.indices_after;center_thickness_mm=$back.z_vertex_mm-$front.z_vertex_mm;clear_overlap_radius_mm=$radius;effective_diameter_mm=2*[Math]::Max([double]$front.clear_radius_mm,[double]$back.clear_radius_mm);profile=$null;max_to_min_thickness_ratio=$null;diameter_to_center_thickness_ratio=$null}
        [void]$lenses.Add($lens); $s=$end
    }
    $prescription.lenses=@($lenses.ToArray())
    # Optical TTL starts at the first physical refracting surface, not at an
    # optional independent front stop. Absolute surface coordinates stay intact.
    if($lenses.Count -gt 0){
        $firstRefracting=[int]$lenses[0].front_surface
        $prescription.first_refracting_surface=$firstRefracting
        $prescription.first_refracting_z_mm=[double]$surfaces[$firstRefracting-1].z_vertex_mm
        $geometry.ttl_mm=[double]$prescription.image_z_mm-$prescription.first_refracting_z_mm
    }
    Add-AL2ElementCountConstraints -Constraints $constraints -Spec $Spec -ActualElementCount $lenses.Count
    $countWindows=Get-AL2MValue $Spec 'system.window_counted_as_lens_element'
    Add-AL2MConstraint $constraints 'system.window_counted_as_lens_element' $countWindows $true '' 'All closed material segments, including plane-parallel windows, count. Excluding windows requires an explicit window identity model that is not implemented.' 'bool' 0 $(if($null -eq $countWindows){'unspecified'}elseif([bool]$countWindows){'pass'}else{'not_evaluated'})
    if($lenses.Count -eq 0) { [void]$errors.Add('No closed refractive lens element was identified.') }
    $requestedSamples=Get-AL2MValue $mechanical 'initial_profile_check_samples'
    $samples=33; if(Test-AL2MFinite $requestedSamples) { $samples=[int]$requestedSamples }
    $samples=[Math]::Min(257,[Math]::Max(33,$samples))
    Add-AL2MConstraint $constraints 'mechanical.initial_profile_check_samples' $requestedSamples $samples 'samples' 'Uniform radial samples plus extrema refinement. The bounded evaluator uses at most 257 uniform samples; larger requested counts are reported unmet.' 'min'
    $domainOk=($sphereCount -eq 0 -and $exportInfo.unsupported.Count -eq 0 -and $exportInfo.non_circular_apertures.Count -eq 0)
    $prescription.geometry_domain_verified=[bool]$domainOk
    $prescription.unsupported_geometry_features=@($exportInfo.unsupported)+@($exportInfo.non_circular_apertures|ForEach-Object{'non-circular aperture S'+$_})+@($exportInfo.non_spherical|ForEach-Object{'non-spherical surface S'+$_})
    Add-AL2MConstraint $constraints 'geometry.circular_centered_clear_apertures' 0 $exportInfo.non_circular_apertures.Count '' 'This radial full-profile evaluator requires unobscured centered circular clear apertures.' 'equal'
    $surfaceGeometry=New-Object 'System.Collections.Generic.List[object]'
    foreach($surface in $surfaces) {
        if($surface.number -ge $imageSurface) { continue }
        $r=[double]$surface.clear_radius_mm; $v=[Math]::Abs($surface.curvature_y_per_mm*$r)
        $refractingBoundary=$surface.is_glass_after -or $surface.is_stop
        if($surface.number -gt 1 -and $surfaces[$surface.number-2].is_glass_after) { $refractingBoundary=$true }
        $slope=$null; $valid=($r -ge 0 -and $v -lt 1 -and ((-not $refractingBoundary) -or $r -gt 0))
        if($valid -and $surface.is_spherical) { $slope=[Math]::Asin($v)*180/[Math]::PI }
        $sagMatches=$null
        if($valid -and $surface.is_spherical) {
            Assert-AL2Active
            try {
                $expected=$surface.curvature_y_per_mm*$r*$r/(1+[Math]::Sqrt(1-$v*$v))
                $sy=Get-AL2MSag $Cv $surface.number $r
                $sx=Get-AL2MSag $Cv $surface.number $r -AlongX
                $tol=[Math]::Max(1e-7,[Math]::Abs($expected)*1e-7)
                $sagMatches=([Math]::Abs($sy-$expected) -le $tol -and [Math]::Abs($sx-$expected) -le $tol)
                if(-not $sagMatches) { $domainOk=$false }
            } catch { $domainOk=$false; [void]$errors.Add("Spherical sag verification S$($surface.number): "+$_.Exception.Message) }
        }
        [void]$surfaceGeometry.Add([pscustomobject]@{surface=$surface.number;clear_radius_mm=$r;spherical_domain_valid=$valid;spherical_sag_verified=$sagMatches;slope_max_deg=$slope})
        if(-not $valid) { $domainOk=$false }
        Add-AL2MConstraint $constraints ("geometry.surface[$($surface.number)].sphere_domain") $true $valid '' '|curvature*clear_radius| < 1 and positive radius.' 'bool'
        Add-AL2MConstraint $constraints ("geometry.surface[$($surface.number)].spherical_sag") $true $sagMatches '' 'CODE V SAGF in both principal meridians matches the sphere defined by CUY at the aperture edge.' 'bool'
        Add-AL2MConstraint $constraints ("mechanical.surface[$($surface.number)].effective_aperture_surface_slope_max_deg") (Get-AL2MValue $mechanical 'effective_aperture_surface_slope_max_deg') $slope 'deg' 'Exact spherical normal angle asin(|curvature*radius|), over actual clear aperture.' 'max' 1e-7
    }
    $gaps=New-Object 'System.Collections.Generic.List[object]'
    if($domainOk) {
        foreach($lens in $lenses) {
            Assert-AL2Active
            try {
                $front=$surfaces[$lens.front_surface-1]; $back=$surfaces[$lens.back_surface-1]
                $lens.profile=Get-AL2MProfile $Cv $front $back $lens.center_thickness_mm $lens.clear_overlap_radius_mm $samples
                if($lens.profile.minimum_mm -gt 0) { $lens.max_to_min_thickness_ratio=$lens.profile.maximum_mm/$lens.profile.minimum_mm }
                if($lens.center_thickness_mm -gt 0) { $lens.diameter_to_center_thickness_ratio=$lens.effective_diameter_mm/$lens.center_thickness_mm }
            } catch { [void]$errors.Add("Lens $($lens.index) profile: "+$_.Exception.Message) }
            $path="mechanical.element[$($lens.index)]"
            Add-AL2MConstraint $constraints ("geometry.element[$($lens.index)].positive_solid_thickness") $true ($null -ne $lens.profile -and $lens.profile.minimum_mm -gt 0 -and $lens.center_thickness_mm -gt 0) '' 'A closed physical glass volume requires positive thickness throughout the common aperture.' 'bool'
            Add-AL2MRange $constraints ($path+'.center_thickness_mm') (Get-AL2MValue $mechanical 'element_center_thickness_mm') $lens.center_thickness_mm
            Add-AL2MConstraint $constraints ($path+'.full_aperture_thickness_min_mm') (Get-AL2MValue $mechanical 'element_full_aperture_thickness_min_mm') (Get-AL2MValue $lens 'profile.minimum_mm') 'mm' 'Actual overlap of the two clear apertures; unmodeled mounts and added flat lands are excluded.' 'min' 1e-7
            Add-AL2MConstraint $constraints ($path+'.max_to_min_thickness_ratio_max') (Get-AL2MValue $mechanical 'element_max_to_min_thickness_ratio_max') $lens.max_to_min_thickness_ratio '' '' 'max' 1e-7
            Add-AL2MConstraint $constraints ($path+'.effective_diameter_to_center_thickness_ratio_max') (Get-AL2MValue $mechanical 'effective_diameter_to_center_thickness_ratio_max') $lens.diameter_to_center_thickness_ratio '' 'Maximum of the two effective clear diameters divided by glass center thickness.' 'max' 1e-7
        }
        for($i=0;$i -lt $lenses.Count-1;$i++) {
            $a=$lenses[$i]; $b=$lenses[$i+1]
            if($a.back_surface -eq $b.front_surface) { continue } # Cemented interface has no air-gap requirement.
            $front=$surfaces[$a.back_surface-1]; $back=$surfaces[$b.front_surface-1]
            $distance=$back.z_vertex_mm-$front.z_vertex_mm
            $profile=$null
            Assert-AL2Active
            try { $profile=Get-AL2MProfile $Cv $front $back $distance ([Math]::Min($front.clear_radius_mm,$back.clear_radius_mm)) $samples }
            catch { [void]$errors.Add("Air gap $($a.index)-$($b.index): "+$_.Exception.Message) }
            [void]$gaps.Add([pscustomobject]@{after_element=$a.index;before_element=$b.index;center_air_gap_mm=$distance;profile=$profile})
            Add-AL2MConstraint $constraints ("geometry.air_gap[$($a.index)].non_intersection") $true ($null -ne $profile -and $profile.minimum_mm -ge 0 -and $distance -ge 0) '' 'Adjacent physical lens profiles must not intersect.' 'bool'
            Add-AL2MRange $constraints ("mechanical.air_gap[$($a.index)].center_mm") (Get-AL2MValue $mechanical 'adjacent_lens_center_air_gap_mm') $distance
            Add-AL2MConstraint $constraints ("mechanical.air_gap[$($a.index)].full_aperture_clearance_min_mm") (Get-AL2MValue $mechanical 'adjacent_lens_full_aperture_air_clearance_min_mm') (Get-AL2MValue $profile 'minimum_mm') 'mm' 'Vertex separation includes all intervening air dummy planes; sag tested over actual aperture overlap.' 'min' 1e-7
        }
    } else {
        [void]$errors.Add('The spherical axial profile domain is invalid; full-profile constraints were not evaluated.')
        Add-AL2MConstraint $constraints 'mechanical.full_profile_geometry' 'valid axial spherical prescription' $null '' 'Unsupported surface, coordinate break, or spherical sag domain failure.' 'text'
    }
    $geometry.lenses=@($lenses.ToArray()); $geometry.air_gaps=@($gaps.ToArray()); $geometry.surfaces=@($surfaceGeometry.ToArray())
    $geometry.total_glass_center_thickness_mm=($lenses | Measure-Object center_thickness_mm -Sum).Sum
    Add-AL2MConstraint $constraints 'geometry.positive_ttl' $true ($geometry.ttl_mm -gt 0) '' '' 'bool'
    Add-AL2MRange $constraints 'mechanical.ttl_mm' (Get-AL2MValue $mechanical 'ttl_mm') $geometry.ttl_mm 'mm' 'Sum THI S1 through last physical surface, plus THI SI; first vertex to actual common image plane.'
    Add-AL2MConstraint $constraints 'mechanical.total_glass_center_thickness_max_mm' (Get-AL2MValue $mechanical 'total_glass_center_thickness_max_mm') $geometry.total_glass_center_thickness_mm 'mm' '' 'max' 1e-7
    if($lenses.Count -gt 0) {
        $lastRefracting=$surfaces[$lenses[$lenses.Count-1].back_surface-1]
        $geometry.last_refracting_vertex_to_image_mm=$prescription.image_z_mm-$lastRefracting.z_vertex_mm
        if($domainOk) {
            try {
                $sag=Get-AL2MSag $Cv $lastRefracting.number $lastRefracting.clear_radius_mm
                $geometry.image_profile_clearance_mm=$prescription.image_z_mm-$lastRefracting.z_vertex_mm-[Math]::Max(0.0,$sag)
            } catch { [void]$errors.Add('Last-surface clearance: '+$_.Exception.Message) }
        }
    }
    Add-AL2MRange $constraints 'mechanical.last_refracting_vertex_to_image_mm' (Get-AL2MValue $mechanical 'last_refracting_vertex_to_image_mm') $geometry.last_refracting_vertex_to_image_mm 'mm' 'Physical vertex clearance, not paraxial back focal length.'
    if($last -ge 1 -and $surfaces.Count -ge $last -and (Test-AL2MFinite $prescription.image_z_mm) -and (Test-AL2MFinite $surfaces[$last-1].z_vertex_mm)){
        $geometry.last_model_surface_to_image_mm=$prescription.image_z_mm-$surfaces[$last-1].z_vertex_mm
    }
    Add-AL2MConstraint $constraints 'mechanical.last_surface_to_image_min_mm' (Get-AL2MValue $mechanical 'last_surface_to_image_min_mm') $geometry.last_model_surface_to_image_mm 'mm' 'Axial gap from the last modeled surface to the actual common image plane, including downstream stops or dummy surfaces. The last refracting-vertex clearance is reported separately; neither quantity is paraxial BFL.' 'min' 1e-7
    Add-AL2MConstraint $constraints 'mechanical.image_mechanical_clearance_min_mm' (Get-AL2MValue $mechanical 'image_mechanical_clearance_min_mm') $geometry.image_profile_clearance_mm 'mm' 'Last modeled glass profile to actual image plane over clear aperture; mounts/windows outside the prescription are not included.' 'min' 1e-7
    # A paraxial real intermediate image is a marginal-height zero strictly inside an air space.
    for($i=0;$i -lt $lenses.Count-1;$i++) {
        $a=$lenses[$i]; $b=$lenses[$i+1]
        if($a.back_surface -eq $b.front_surface) { continue }
        $front=$surfaces[$a.back_surface-1]; $back=$surfaces[$b.front_surface-1]
        if($back.z_vertex_mm -le $front.z_vertex_mm) { continue }
        Assert-AL2Active
        try {
            $h1=Get-AL2MNumber $Cv "(HMY S$($front.number) Z1 W$ref)"
            $h2=Get-AL2MNumber $Cv "(HMY S$($back.number) Z1 W$ref)"
            if($h1*$h2 -le 0 -and [Math]::Abs($h2-$h1) -gt 1e-12) {
                $fraction=-$h1/($h2-$h1)
                if($fraction -gt 1e-7 -and $fraction -lt 1-1e-7) {
                    [void]$intermediate.Add([pscustomobject]@{z_mm=$front.z_vertex_mm+$fraction*($back.z_vertex_mm-$front.z_vertex_mm);air_start_surface=$front.number;air_end_surface=$back.number;elements_before=$i+1;elements_after=$lenses.Count-$i-1;reference_wavelength_nm=$actualWaves[$ref-1];height_start_mm=$h1;height_end_mm=$h2;method='linear paraxial marginal-height zero in homogeneous air';real_axial_rms_radius_mm=$null})
                }
            }
        } catch { [void]$errors.Add('Intermediate-image measurement: '+$_.Exception.Message) }
    }
    $prescription.intermediate_images=@($intermediate.ToArray())
    if([bool](Get-AL2MValue $Spec 'intermediate_image_required' $false)) {
        Add-AL2MConstraint $constraints 'system.intermediate_image_required' $true ($intermediate.Count -gt 0) '' 'Real paraxial crossing strictly between two lens groups; real-ray bundle diagnostic is reported independently.' 'bool'
    } else {
        Add-AL2MConstraint $constraints 'system.intermediate_image_required' $false ($intermediate.Count -gt 0) '' 'An intermediate image is optional when this flag is false; its presence is not prohibited.' 'bool' 0 'pass'
    }
    $groups=@(Get-AL2MValue $Spec 'group_elements' @())
    if($groups.Count -eq 2) {
        $matched=@($intermediate | Where-Object {$_.elements_before -eq $groups[0] -and $_.elements_after -eq $groups[1]}).Count -gt 0
        Add-AL2MConstraint $constraints 'system.group_elements' $true $matched '' ('Required split '+($groups -join '+')+' about a real paraxial intermediate image.') 'bool'
    }
    $hasCold=@(Get-AL2MRequirementLeaves $cold | Where-Object {$_.path -notin @('diameter_status','note','notes','clearance_reference')}).Count -gt 0
    if($hasCold) {
        $coldMetrics=[ordered]@{surface=$stop;z_mm=$null;clear_diameter_mm=$null;stop_to_focal_plane_mm=$null;last_powered_surface=$null;last_powered_surface_to_stop_clearance_mm=$null;shape=$null}
        if($stop -ge 1 -and $stop -le $last) {
            $stopRow=$surfaces[$stop-1]; $coldMetrics.z_mm=$stopRow.z_vertex_mm
            $coldMetrics.clear_diameter_mm=2*$stopRow.clear_radius_mm
            $coldMetrics.stop_to_focal_plane_mm=$prescription.image_z_mm-$stopRow.z_vertex_mm
            if($exportInfo.non_circular_apertures -contains $stop) { $coldMetrics.shape='non_circular_or_obscured' } else { $coldMetrics.shape='circular' }
            $powered=@()
            foreach($row in $surfaces) {
                if($row.number -ge $imageSurface) { continue }
                $nBefore=1.0
                if($row.number -gt 1) { $nBefore=$surfaces[$row.number-2].indices_after[$ref-1] }
                if([Math]::Abs(($row.indices_after[$ref-1]-$nBefore)*$row.curvature_y_per_mm) -gt 1e-12) { $powered+=,$row }
            }
            if($powered.Count -gt 0) {
                $p=$powered[$powered.Count-1]; $coldMetrics.last_powered_surface=$p.number
                if($domainOk) {
                    try { $coldMetrics.last_powered_surface_to_stop_clearance_mm=$stopRow.z_vertex_mm-$p.z_vertex_mm-[Math]::Max(0.0,(Get-AL2MSag $Cv $p.number $p.clear_radius_mm)) }
                    catch { [void]$errors.Add('Cold-stop clearance: '+$_.Exception.Message) }
                }
                Add-AL2MConstraint $constraints 'cold_stop.after_last_powered_surface' $true ($stopRow.z_vertex_mm -gt $p.z_vertex_mm) '' 'Both surface order and positive net profile clearance are checked.' 'bool'
            } else { Add-AL2MConstraint $constraints 'cold_stop.after_last_powered_surface' $true $null '' 'No powered refracting surface identified.' 'bool' }
            $stopPlane=($stopRow.is_spherical -and [Math]::Abs($stopRow.curvature_y_per_mm) -lt 1e-12)
            Add-AL2MConstraint $constraints 'cold_stop.plane' $true $stopPlane '' '' 'bool'
            Add-AL2MConstraint $constraints 'cold_stop.shape' (Get-AL2MValue $cold 'shape') $coldMetrics.shape '' 'WRL aperture declarations; the CODE V default stop aperture is circular.' 'text'
        } else { [void]$errors.Add('A physical cold-stop surface was not identified.') }
        $geometry.cold_stop=[pscustomobject]$coldMetrics
        $location=Get-AL2MValue $cold 'location'
        $locationActual=$null; if($coldMetrics.last_powered_surface -and $coldMetrics.z_mm -gt $surfaces[$coldMetrics.last_powered_surface-1].z_vertex_mm) { $locationActual='after_last_powered_surface' }
        Add-AL2MConstraint $constraints 'cold_stop.location' $location $locationActual '' 'Implemented location rule requires the physical cold-stop plane after the last powered refracting surface.' 'text' 0 $(if($null -eq $location){'unspecified'}elseif([string]$location -ne 'after_last_powered_surface'){'not_evaluated'}else{''})
        Add-AL2MRange $constraints 'cold_stop.stop_to_focal_plane_mm' (Get-AL2MValue $cold 'stop_to_focal_plane_mm') $coldMetrics.stop_to_focal_plane_mm
        Add-AL2MConstraint $constraints 'cold_stop.last_powered_surface_to_stop_clearance_min_mm' (Get-AL2MValue $cold 'last_powered_surface_to_stop_clearance_min_mm') $coldMetrics.last_powered_surface_to_stop_clearance_mm 'mm' 'Stop plane minus most imageward point of the last powered spherical profile, across its full effective clear aperture.' 'min' 1e-7
        Add-AL2MConstraint $constraints 'cold_stop.clear_diameter_mm' (Get-AL2MValue $cold 'clear_diameter_mm') $coldMetrics.clear_diameter_mm 'mm' 'Measured stop aperture diameter; EPD is a different plane and is verified separately.' 'equal' 1e-6
    }
    # Material-band verification uses the installed catalog's actual limits, never a visible nd/Vd extrapolation.
    $materialRows=New-Object 'System.Collections.Generic.List[object]'; $catalogCache=@{}
    $pressureKnown=(@($environmentRows | Where-Object {-not (Test-AL2MFinite $_.pressure_mm_hg)}).Count -eq 0)
    $pressureAtReference=($pressureKnown -and @($environmentRows | Where-Object {[Math]::Abs([double]$_.pressure_mm_hg-$first.pressure_mm_hg) -gt 1e-6}).Count -eq 0)
    $codevHome=Get-AL2MValue $Spec 'codev_home'
    foreach($lens in $lenses) {
        $low=$null; $high=$null; $materialTemp=$null; $catalogPath=$null; $validBand=$null
        if($lens.material -match '^(.+)_([^_]+)$' -and $codevHome) {
            $glass=$matches[1]; $catalog=$matches[2]; $catalogPath=Join-Path (Join-Path $codevHome 'glass') ($catalog+'.xml')
            if([IO.File]::Exists($catalogPath)) {
                try {
                    if(-not $catalogCache.ContainsKey($catalogPath)) { $catalogCache[$catalogPath]=[xml][IO.File]::ReadAllText($catalogPath) }
                    $entry=@($catalogCache[$catalogPath].Catalog.Glasses.Glass | Where-Object {$_.GlassName -eq $glass} | Select-Object -First 1)
                    if($entry.Count -eq 1) {
                        $low=[double]$entry[0].LowWavelength; $high=[double]$entry[0].HighWavelength
                        $materialTemp=Get-AL2MValue $entry[0] 'DispersionTemperature'
                        if(-not (Test-AL2MFinite $materialTemp)) {
                            $catalogTemp=Get-AL2MValue $catalogCache[$catalogPath] 'Catalog.CatalogProperties.DispersionTemperature'
                            $sameTemp=Get-AL2MValue $catalogCache[$catalogPath] 'Catalog.CatalogProperties.DispersionTemperatureIsSameForAllGlasses'
                            if([string]$sameTemp -eq 'true' -and (Test-AL2MFinite $catalogTemp)) { $materialTemp=[double]$catalogTemp }
                        }
                        $validBand=($low -gt 0 -and $high -gt $low -and @($actualWaves | Where-Object {$_ -lt $low -or $_ -gt $high}).Count -eq 0)
                    }
                } catch { [void]$warnings.Add('Cannot read material catalog entry '+$lens.material+': '+$_.Exception.Message) }
            }
        }
        $frontEnvironment=$surfaces[$lens.front_surface-1]
        $thermal=Get-AL2MThermalModel -Atp $first.auto_temperature_pressure -Dnf $frontEnvironment.dn_dt_formula_source -CatalogTemperature $materialTemp -SurfaceTemperature $frontEnvironment.surface_temperature_c -ReferenceTemperature $first.temperature_c -ReferencePressure $first.pressure_mm_hg -PressureUniformKnown $pressureKnown -PressureAtReference $pressureAtReference
        [void]$materialRows.Add([pscustomobject]@{element=$lens.index;name=$lens.material;indices=$lens.indices;catalog_path=$catalogPath;fit_min_nm=$low;fit_max_nm=$high;dispersion_temperature_c=$materialTemp;wavelengths_in_catalog_fit=$validBand;surface_temperature_c=$frontEnvironment.surface_temperature_c;surface_pressure_mm_hg=$frontEnvironment.surface_pressure_mm_hg;dn_dt_formula_source=$frontEnvironment.dn_dt_formula_source;temperature_pressure_model=$thermal})
        Add-AL2MConstraint $constraints ("materials.element[$($lens.index)].temperature_pressure_model") $true ($thermal.status -eq 'pass') '' $thermal.context 'bool' 0 $thermal.status
        if($thermal.status -ne 'pass') { [void]$warnings.Add($lens.material+': '+$thermal.context) }
        Add-AL2MConstraint $constraints ("materials.element[$($lens.index)].spectral_fit") $true $validBand '' 'All requested wavelengths must lie within the installed material fit range; this is not transmission or vendor-grade qualification.' 'bool'
        $allowed=@(Get-AL2MValue (Get-AL2MValue $Spec 'materials' @{}) 'final_allowed_grades' @())
        if($allowed.Count -gt 0 -and $null -ne $allowed[0]) {
            Add-AL2MConstraint $constraints ("materials.element[$($lens.index)].allowed_grade") $true ($allowed -contains $lens.material) '' 'Exact catalog-grade membership.' 'bool'
        }
    }
    $metrics.materials=@($materialRows.ToArray())
    $environmentStatus='pass'
    $environmentChecks=@($constraints | Where-Object {$_.path -match '^environment\.(surface\[|temperature_c$|pressure_atm$)'})
    if(@($environmentChecks | Where-Object {$_.status -eq 'fail'}).Count -gt 0) { $environmentStatus='fail' }
    elseif($materialRows.Count -eq 0 -or @($environmentChecks | Where-Object {$_.status -eq 'not_evaluated'}).Count -gt 0 -or @($materialRows | Where-Object {$_.temperature_pressure_model.status -eq 'not_evaluated'}).Count -gt 0) { $environmentStatus='not_evaluated' }
    elseif(@($materialRows | Where-Object {$_.temperature_pressure_model.status -eq 'conditional'}).Count -gt 0) { $environmentStatus='conditional' }
    $metrics.environment=[pscustomobject]@{reference_temperature_c=$first.temperature_c;reference_pressure_atm=$first.pressure_atm;auto_index_adjustment=$first.auto_temperature_pressure;surfaces=@($environmentRows.ToArray());nominal_index_model_status=$environmentStatus;construction_model='Current independent-position geometry is interpreted as nominal geometry. No thermal expansion, housing model or operating-temperature sweep has been performed.'}
    Add-AL2MConstraint $constraints 'environment.nominal_temperature_pressure_modeled' $true ($environmentStatus -eq 'pass') '' 'Requires matching physical TMS/PRS and an active per-material ATP/DNF model, or explicitly matching catalog measurement conditions. TEM/PRE and ATP alone are insufficient; operating/storage temperature requirements are assessed separately.' 'bool' 0 $environmentStatus
    $fixedSequence=@(Get-AL2MValue $Spec 'materials.fixed_material_sequence' @()); $fixedRequired=Get-AL2MValue $Spec 'materials.fixed_material_sequence_required'
    $sequenceActual=@($lenses | ForEach-Object {$_.material}); $sequenceMatched=($fixedSequence.Count -eq $sequenceActual.Count -and $fixedSequence.Count -gt 0)
    if($sequenceMatched) { for($i=0;$i -lt $fixedSequence.Count;$i++) { if([string]$fixedSequence[$i] -cne [string]$sequenceActual[$i]) { $sequenceMatched=$false; break } } }
    if($fixedSequence.Count -gt 0 -and $null -ne $fixedSequence[0]) {
        Add-AL2MConstraint $constraints 'materials.fixed_material_sequence' $fixedSequence $sequenceActual '' 'Exact catalog names, object-to-image order, one entry per actual material element including cemented elements; count and every entry must match.' 'text' 0 $(if($sequenceMatched){'pass'}else{'fail'})
    }
    Add-AL2MConstraint $constraints 'materials.fixed_material_sequence_required' $fixedRequired $sequenceMatched '' 'False imposes no fixed sequence. True requires an explicit sequence and measured exact ordered agreement.' 'bool' 0 $(if($null -eq $fixedRequired){'unspecified'}elseif(-not [bool]$fixedRequired){'pass'}elseif($fixedSequence.Count -eq 0 -or $null -eq $fixedSequence[0]){'not_evaluated'}elseif($sequenceMatched){'pass'}else{'fail'})
    try{
        $metrics.structure_rays=Measure-AL4StructureRays -Cv $Cv -Spec $Spec -Prescription ([pscustomobject]$prescription) -Directory $WorkDir -RayRings $RayRings -RayAngles $RayAngles
    }catch{
        if($_.Exception.Message -in @('AUTOLENS_CANCELLED','AUTOLENS_BUDGET')){throw}
        $metrics.structure_rays=[pscustomobject]@{complete=$false;rows=@();surfaces=@();error=$_.Exception.Message}
        [void]$warnings.Add('Independent structural ray evidence was not completed: '+$_.Exception.Message)
    }
    # Ray denominator includes every equal-area launched sample, blocked and failed alike.
    $intermediateHits=New-Object 'System.Collections.Generic.List[object]'
    for($f=1;$f -le $actualFields.Count;$f++) {
        for($w=1;$w -le $actualWaves.Count;$w++) {
            $accepted=0; $blocked=0; $failed=0; $callErrors=0; $attempted=0; $blockSurfaces=@{}; $failSurfaces=@{}
            $cached=@()
            if($metrics.structure_rays.complete -and $intermediate.Count -eq 0){$cached=@($metrics.structure_rays.rows|Where-Object{$_.field -eq $f -and $_.wavelength_index -eq $w})}
            if($cached.Count -eq 1){
                $cr=$cached[0];$accepted=[int]$cr.accepted;$blocked=[int]$cr.blocked;$failed=[int]$cr.trace_failed;$callErrors=[int]$cr.measurement_errors;$attempted=[int]$cr.attempted
                $blockSurfaces=$cr.blocked_surface_counts;$failSurfaces=$cr.failed_surface_counts
            }else{
            for($ring=0;$ring -lt $RayRings;$ring++) {
                $radius=[Math]::Sqrt(($ring+0.5)/$RayRings)
                for($angle=0;$angle -lt $RayAngles;$angle++) {
                    Assert-AL2Active
                    $az=2*[Math]::PI*($angle+0.5*($ring%2))/$RayAngles
                    $inputRay=[double[]]@(($radius*[Math]::Cos($az)),($radius*[Math]::Sin($az)),0.0,0.0)
                    $attempted++
                    try {
                        $ret=$Cv.RAYRSI(1,$w,$f,0,$inputRay)
                        if(-not (Test-AL2MFinite $ret)) { throw 'Non-finite RAYRSI return.' }
                        $rer=Get-AL2MNumber $Cv '(RER)'
                        if([double]$ret -ne 0 -or $rer -ne 0) {
                            $failed++; $key=[string]$ret; if($rer -ne 0) { $key=[string]$rer }
                            if(-not $failSurfaces.ContainsKey($key)) { $failSurfaces[$key]=0 }; $failSurfaces[$key]++
                            continue
                        }
                        $bls=Get-AL2MNumber $Cv '(BLS)'
                        if($bls -ne 0) {
                            $blocked++; $key=[string]$bls
                            if(-not $blockSurfaces.ContainsKey($key)) { $blockSurfaces[$key]=0 }; $blockSurfaces[$key]++
                        } else {
                            $accepted++
                            if([Math]::Abs($actualFields[$f-1]) -lt 1e-10 -and $w -eq $ref -and $intermediate.Count -gt 0) {
                              try {
                                $mid=$intermediate[0]; $sf=$mid.air_start_surface
                                $xx=Get-AL2MNumber $Cv "(X S$sf)"; $yy=Get-AL2MNumber $Cv "(Y S$sf)"
                                $ll=Get-AL2MNumber $Cv "(L S$sf)"; $mm=Get-AL2MNumber $Cv "(M S$sf)"; $nn=Get-AL2MNumber $Cv "(N S$sf)"
                                $zz=Get-AL2MNumber $Cv "(Z S$sf)"
                                if([Math]::Abs($nn) -gt 1e-12) {
                                    $distance=$mid.z_mm-$surfaces[$sf-1].z_vertex_mm-$zz
                                    [void]$intermediateHits.Add([pscustomobject]@{x_mm=$xx+$distance*$ll/$nn;y_mm=$yy+$distance*$mm/$nn})
                                }
                              } catch { [void]$warnings.Add('Intermediate axial bundle coordinate diagnostic failed: '+$_.Exception.Message) }
                            }
                        }
                    } catch { $callErrors++ }
                }
            }
            }
            $fraction=$null; $traceFraction=$null
            if($callErrors -eq 0) {
                $traceFraction=($accepted+$blocked)/[double]$attempted
                if($first.aperture_check_mode -eq 1) { $fraction=$accepted/[double]$attempted }
            }
            if($callErrors -gt 0) { [void]$errors.Add("Ray sampling F$f W${w}: $callErrors API/data failures; effective fraction is not reported as a valid number.") }
            [void]$rayRows.Add([pscustomobject]@{field=$f;field_deg=$actualFields[$f-1];wavelength_index=$w;wavelength_nm=$actualWaves[$w-1];attempted=$attempted;accepted=$accepted;blocked=$blocked;trace_failed=$failed;measurement_errors=$callErrors;effective_fraction=$fraction;trace_success_fraction=$traceFraction;blocked_surface_counts=$blockSurfaces;failed_surface_counts=$failSurfaces;sample_weight=1.0/$attempted})
            Add-AL2MConstraint $constraints ("image_quality.geometric_effective_ray_fraction_min.F$f.W$w") (Get-AL2MValue $iq 'geometric_effective_ray_fraction_min') $fraction '' 'Uniform entrance-pupil area; denominator includes all launched samples. Blocking and optical trace failure are separate from API failure.' 'min'
            # Physical chief-ray Y uses +EFL*tan(YAN), confirmed by the diagnostic
            # manual fma.10.20 equation image .4 and a real V13 negative-EFL trace.
            # The input-specification variable YIM has another sign convention;
            # its SystemData conversion formula must not be applied to RSI (Y SI).
            Assert-AL2Active
            try {
                $ret=$Cv.RAYRSI(1,$w,$f,0,[double[]]@(0.0,0.0,0.0,0.0))
                $rer=Get-AL2MNumber $Cv '(RER)'; $bls=Get-AL2MNumber $Cv '(BLS)'
                if(-not (Test-AL2MFinite $ret) -or [double]$ret -ne 0 -or $rer -ne 0 -or $bls -ne 0) { throw 'Chief ray failed or was blocked.' }
                $height=Get-AL2MNumber $Cv '(Y SI)'
                if($null -ne $craTarget) {
                    $cl=Get-AL2MNumber $Cv '(L SI)'; $cm=Get-AL2MNumber $Cv '(M SI)'; $cn=Get-AL2MNumber $Cv '(N SI)'
                    $cra=[Math]::Atan2([Math]::Sqrt($cl*$cl+$cm*$cm),$cn)*180/[Math]::PI
                    [void]$craRows.Add([pscustomobject]@{field=$f;field_deg=$actualFields[$f-1];wavelength_index=$w;angle_deg=$cra;valid=$true})
                }
                $ideal=[double]$eflTarget*[Math]::Tan($actualFields[$f-1]*[Math]::PI/180)
                $dist=$null
                if([Math]::Abs($ideal) -gt 1e-10) { $dist=100*($height-$ideal)/$ideal }
                [void]$distortionRows.Add([pscustomobject]@{field=$f;field_deg=$actualFields[$f-1];wavelength_index=$w;wavelength_nm=$actualWaves[$w-1];chief_y_mm=$height;fixed_target_ideal_y_mm=$ideal;distortion_percent=$dist;valid=$true;definition='Physical chief-ray Y: signed_target_EFL*tan(YAN); fixed target, no absolute-value sign repair or focal-length refit'})
            } catch {
                [void]$errors.Add("Chief-ray measurement F$f W${w}: "+$_.Exception.Message)
                if($null -ne $craTarget) { [void]$craRows.Add([pscustomobject]@{field=$f;field_deg=$actualFields[$f-1];wavelength_index=$w;angle_deg=$null;valid=$false}) }
                [void]$distortionRows.Add([pscustomobject]@{field=$f;field_deg=$actualFields[$f-1];wavelength_index=$w;wavelength_nm=$actualWaves[$w-1];chief_y_mm=$null;fixed_target_ideal_y_mm=$null;distortion_percent=$null;valid=$false;definition='fixed target EFL'})
            }
        }
    }
    if($intermediateHits.Count -gt 0) {
        $mx=($intermediateHits | Measure-Object x_mm -Average).Average; $my=($intermediateHits | Measure-Object y_mm -Average).Average
        $sum=0.0; foreach($hit in $intermediateHits) { $sum+=($hit.x_mm-$mx)*($hit.x_mm-$mx)+($hit.y_mm-$my)*($hit.y_mm-$my) }
        $intermediate[0].real_axial_rms_radius_mm=[Math]::Sqrt($sum/$intermediateHits.Count)
    }
    $metrics.rays=@($rayRows.ToArray()); $metrics.distortion=@($distortionRows.ToArray()); $prescription.intermediate_images=@($intermediate.ToArray())
    $metrics.chief_ray_angles=@($craRows.ToArray())
    $craStats=Get-AL2MScalarStats @($craRows | ForEach-Object {$_.angle_deg})
    $craActual=$null
    if($craRows.Count -eq $actualFields.Count*$actualWaves.Count -and @($craRows | Where-Object {-not $_.valid}).Count -eq 0) { $craActual=$craStats.max }
    Add-AL2MConstraint $constraints 'detector.maximum_chief_ray_angle_deg' $craTarget $craActual 'deg' 'Maximum real chief-ray angle to the +Z normal of the common planar image, across all configured fields and wavelengths; backwards rays retain angles above 90 degrees.' 'max' 1e-7
    $distTarget=Get-AL2MValue $iq 'distortion_abs_max_percent'
    $distScope=Get-AL2MValue $iq 'distortion_acceptance_field_scope'
    $distWaveRule=Get-AL2MValue $iq 'distortion_acceptance_wavelength_rule'
    $distFields=Get-AL2MFieldScope $actualFields $distScope $detector ([double]$eflTarget)
    $distWaveIndices=@(); for($w=1;$w -le $actualWaves.Count;$w++) { $distWaveIndices+=,$w }
    $distWaveKnown=$false
    if($null -ne $distWaveRule) {
        $rule=([string]$distWaveRule).ToLowerInvariant()
        if($rule -in @('reference','reference_wavelength','ref')) { $distWaveIndices=@($ref); $distWaveKnown=$true }
        elseif($rule -in @('all','all_wavelengths','worst_case','worst_case_all_wavelengths')) { $distWaveKnown=$true }
    }
    $selectedDist=@($distortionRows | Where-Object {$distFields.indices -contains $_.field -and $distWaveIndices -contains $_.wavelength_index})
    $validDist=@($selectedDist | Where-Object {$_.valid -and $null -ne $_.distortion_percent})
    $distStats=Get-AL2MScalarStats @($validDist | ForEach-Object {[Math]::Abs($_.distortion_percent)})
    $distStatus=''
    if($null -ne $distTarget -and (-not $distFields.known -or -not $distWaveKnown)) { $distStatus='conditional'; [void]$warnings.Add('Distortion acceptance field/wavelength scope is unspecified or unrecognized; worst measured field/wavelength is a conditional diagnostic.') }
    if(@($selectedDist | Where-Object {-not $_.valid}).Count -gt 0 -or $validDist.Count -eq 0) { $distStatus='not_evaluated' }
    if($distStatus -eq '' -and $null -ne $distTarget -and $null -ne $distStats.max -and $distStats.max -gt [double]$distTarget) { $distStatus='fail' }
    Add-AL2MConstraint $constraints 'image_quality.distortion_abs_max_percent' $distTarget $distStats.max '%' ('Maximum absolute fixed-target distortion; axial percentage is undefined. '+$distFields.context) 'max' 1e-7 $distStatus
    $acceptedTotal=($rayRows | Measure-Object accepted -Sum).Sum
    $canEvaluate=($acceptedTotal -gt 0)
    if(-not $canEvaluate) { [void]$errors.Add('No accepted pupil ray reaches the image; diffraction and wavefront outputs are not accepted as usable measurements.') }
    if($canEvaluate) {
        for($f=1;$f -le $actualFields.Count;$f++) {
            Assert-AL2Active
            $rms=$null; $valid=$false; $result=$null
            try {
                $result=$Cv.RMS_1FLD(1,$f,0,$nrd,0)
                $rms=$result.Item('Result')
                if(-not (Test-AL2MFinite $rms) -or [double]$rms -lt 0) { throw 'RMS_1FLD failed.' }
                $rms=[double]$rms; $valid=$true
            } catch { [void]$errors.Add("Nominal polychromatic wavefront F${f}: "+$_.Exception.Message); $rms=$null }
            finally { if($null -ne $result -and [Runtime.InteropServices.Marshal]::IsComObject($result)) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($result) } }
            [void]$rmsRows.Add([pscustomobject]@{field=$f;field_deg=$actualFields[$f-1];rms_waves=$rms;valid=$valid;focus='common_nominal';spectrum='current_WTW_polychromatic'})
            Add-AL2MConstraint $constraints ("image_quality.max_rms_wavefront_waves.F$f") $rmsTarget $rms 'waves' 'RMS_1FLD wave=0, focus=NOM(0); output already in waves, never divide by wavelength again.' 'max'
            if($null -ne $spotTarget) {
                $spot=$null
                try {
                    $spot=Get-AL2MNumber $Cv "RMSSPOT(1,$f,1,$nrd)"
                    if($spot -lt 0) { throw 'RMSSPOT returned a failure code.' }
                } catch { $spot=$null; [void]$errors.Add("Nominal polychromatic RMS spot F${f}: "+$_.Exception.Message) }
                [void]$spotRows.Add([pscustomobject]@{field=$f;field_deg=$actualFields[$f-1];rms_diameter_mm=$spot;valid=($null -ne $spot);focus='common_nominal';spectrum='current_WTW_polychromatic'})
                Add-AL2MConstraint $constraints ("image_quality.max_rms_spot_diameter_mm.F$f") $spotTarget $spot 'mm' 'Native RMSSPOT(zoom,field,defocus_index,NRD), evaluated via the documented Macro-PLUS expression interface; third argument 1 is nominal defocus, not wavelength. Returns diameter.' 'max'
            }
        }
    } elseif($null -ne $rmsTarget) { Add-AL2MConstraint $constraints 'image_quality.max_rms_wavefront_waves' $rmsTarget $null 'waves' 'No usable pupil rays.' 'max' }
    $metrics.wavefront=@($rmsRows.ToArray())
    $metrics.rms_spot=@($spotRows.ToArray())
    if($null -ne $spotTarget -and $spotRows.Count -eq 0) { Add-AL2MConstraint $constraints 'image_quality.max_rms_spot_diameter_mm' $spotTarget $null 'mm' 'No usable pupil rays for a nominal polychromatic spot measurement.' 'max' }
    $includeMono=[bool](Get-AL2MValue $Spec 'search_options.evaluate_monochromatic_mtf' $true)
    $mtfSets=@(0)
    if($includeMono) { for($w=1;$w -le $actualWaves.Count;$w++) { $mtfSets+=,$w } }
    $weightsChanged=$false
    try {
        if($canEvaluate -and $frequencies.Count -gt 0) {
            foreach($set in $mtfSets) {
                Assert-AL2Active
                if($set -gt 0) {
                    $oneHot=@(); for($w=1;$w -le $actualWaves.Count;$w++) { if($w -eq $set) { $oneHot+=1 } else { $oneHot+=0 } }
                    $weightsChanged=$true
                    [void](Invoke-AL2Command -Cv $Cv -Text ('WTW '+($oneHot -join ' ')))
                }
                for($f=1;$f -le $actualFields.Count;$f++) {
                    foreach($frequency in $frequencies) {
                        foreach($azimuth in @(0,90)) {
                            Assert-AL2Active
                            $mtf=$null; $phase=$null; $illumination=$null; $numRays=$null; $valid=$false; $result=$null
                            $component='RAD'; if($azimuth -eq 90) { $component='TAN' }
                            try {
                                # COM enums DIF=0, SIW=0; final argument is through-focus BOOL, not wavelength or focus-position number.
                                $result=$Cv.MTF_1FLD(1,$f,[double]$frequency,[double]$azimuth,$nrd,0,0,0)
                                $mtf=$result.Item('Result'); $out=$result.Item('Output')
                                if(-not (Test-AL2MFinite $mtf) -or [double]$mtf -lt 0 -or [double]$mtf -gt 1.000001) { throw 'MTF_1FLD returned invalid modulation.' }
                                $outValues=@($out)
                                if($outValues.Count -lt 6 -or -not (Test-AL2MFinite $outValues[0]) -or -not (Test-AL2MFinite $outValues[4]) -or -not (Test-AL2MFinite $outValues[5])) { throw 'MTF_1FLD nominal output array is incomplete.' }
                                if(Test-AL2MFinite $outValues[1]) { $phase=[double]$outValues[1] }
                                elseif([double]$mtf -gt 1e-12) { throw 'Nonzero MTF has an invalid phase.' }
                                $illumination=[double]$outValues[4]; $numRays=[double]$outValues[5]
                                if(($null -ne $phase -and [Math]::Abs($phase) -gt 180.00001) -or $numRays -lt 0 -or ($numRays -eq 0 -and [double]$mtf -gt 1e-12) -or [Math]::Abs([double]$outValues[0]-[double]$mtf) -gt 1e-8) { throw 'MTF output phase, ray count, or duplicated modulation is inconsistent.' }
                                $mtf=[double]$mtf; $valid=$true
                            } catch { [void]$errors.Add("MTF F$f spectrum$set ${frequency}lp/mm ${component}: "+$_.Exception.Message); $mtf=$null }
                            finally { if($null -ne $result -and [Runtime.InteropServices.Marshal]::IsComObject($result)) { [void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($result) } }
                            $pixel=Get-AL2MPixelResponse $detector ([double]$frequency) ([double]$azimuth)
                            $system=$null; if($valid -and $null -ne $pixel.value) { $system=$mtf*$pixel.value }
                            $lambda=$null; if($set -gt 0) { $lambda=$actualWaves[$set-1] }
                            [void]$mtfRows.Add([pscustomobject]@{field=$f;field_deg=$actualFields[$f-1];wavelength_index=$set;wavelength_nm=$lambda;spectrum=$(if($set -eq 0){'polychromatic'}else{'monochromatic_one_hot_WTW'});frequency_lp_per_mm=[double]$frequency;component=$component;azimuth_deg=$azimuth;optical_mtf=$mtf;phase_deg=$phase;pixel_mtf=$pixel.value;system_mtf=$system;pixel_model=$pixel.model;pixel_model_assumed=$pixel.assumed;pixel_width_um_xy=$pixel.width_um_xy;illumination=$illumination;convolved_pupil_rays=$numRays;valid=$valid;focus='common_nominal'})
                        }
                    }
                }
            }
        }
    } finally {
        if($weightsChanged) {
            # Cleanup is allowed even after a caller cancellation/budget exception; only the saved WTW vector is restored.
            $restoreText='WTW '+(($actualWeights | ForEach-Object {([double]$_).ToString('G17',[Globalization.CultureInfo]::InvariantCulture)}) -join ' ')
            try {
                $restoreOutput=[string]$Cv.Command($restoreText)
                if($restoreOutput -match '(?im)^\s*(error\b|错误)') { throw $restoreOutput }
            } catch { [void]$errors.Add('Failed to restore original spectral weights: '+$_.Exception.Message) }
        }
    }
    $metrics.mtf=@($mtfRows.ToArray())
    $nyquist=Get-AL2MValue $detector 'nyquist_frequency_lp_per_mm'
    $mtfTarget=Get-AL2MValue $iq 'system_mtf_at_nyquist_min'
    $includePixel=Get-AL2MValue $iq 'system_mtf_includes_pixel_response' $true
    if($null -eq $includePixel) { $includePixel=$true }
    $acceptMetric='optical_mtf'; if([bool]$includePixel) { $acceptMetric='system_mtf' }
    $mtfScope=Get-AL2MValue $iq 'mtf_acceptance_field_scope'
    $mtfAggregation=Get-AL2MValue $iq 'mtf_acceptance_spectral_and_direction_aggregation'
    $mtfFields=Get-AL2MFieldScope $actualFields $mtfScope $detector ([double]$eflTarget)
    $acceptMtfSets=@(0); $aggregationKnown=$false
    if($null -ne $mtfAggregation) {
        $rule=([string]$mtfAggregation).ToLowerInvariant()
        if($rule -in @('minimum','min','worst_case_polychromatic_rad_tan','polychromatic_min_rad_tan','min_poly_rad_tan')) { $aggregationKnown=$true }
        elseif($rule -in @('minimum_monochromatic_rad_tan','worst_case_all_wavelengths_rad_tan')) {
            $acceptMtfSets=@(); for($w=1;$w -le $actualWaves.Count;$w++) { $acceptMtfSets+=,$w }; $aggregationKnown=$true
        }
    }
    $nyRows=@($mtfRows | Where-Object {$mtfFields.indices -contains $_.field -and $acceptMtfSets -contains $_.wavelength_index -and (Test-AL2MFinite $nyquist) -and [Math]::Abs($_.frequency_lp_per_mm-[double]$nyquist) -le 1e-5})
    $mtfStats=Get-AL2MScalarStats @($nyRows | ForEach-Object {Get-AL2MValue $_ $acceptMetric})
    $mtfStatus=''; $mtfContext='Worst selected RAD/TAN '+$acceptMetric+' at Nyquist; system_mtf_includes_pixel_response='+([bool]$includePixel)+'. Optical MTF is measured independently of the pixel model. '+$mtfFields.context
    if($null -ne $mtfTarget) {
        if($nyRows.Count -ne 2*$mtfFields.indices.Count*$acceptMtfSets.Count -or $nyRows.Count -eq 0 -or @($nyRows | Where-Object {-not $_.valid -or $null -eq (Get-AL2MValue $_ $acceptMetric)}).Count -gt 0) { $mtfStatus='not_evaluated' }
        elseif(-not $mtfFields.known -or -not $aggregationKnown -or ([bool]$includePixel -and @($nyRows | Where-Object {$_.pixel_model_assumed}).Count -gt 0)) { $mtfStatus='conditional' }
        if($mtfStatus -eq '' -and $null -ne $mtfStats.min -and $mtfStats.min -lt [double]$mtfTarget) { $mtfStatus='fail' }
    }
    if(@($mtfRows | Where-Object {$_.pixel_model_assumed}).Count -gt 0) { [void]$warnings.Add('Pixel MTF uses an explicitly assumed uniform full-pitch rectangular pixel where photosensitive dimensions are unknown. The optical diffraction MTF is real; system MTF remains conditional on the detector response model.') }
    if($null -ne $mtfTarget -and ($null -eq $mtfScope -or $null -eq $mtfAggregation)) { [void]$warnings.Add('MTF acceptance field scope or spectral/directional aggregation is unspecified. Full measured tables are retained; the reported worst-case diagnostic is not an unconditional system acceptance.') }
    Add-AL2MConstraint $constraints 'image_quality.system_mtf_at_nyquist_min' $mtfTarget $mtfStats.min '' $mtfContext 'min' 0 $mtfStatus
    $metrics.mtf_acceptance=[pscustomobject]@{metric=$acceptMetric;includes_pixel_response=[bool]$includePixel;field_indices=$mtfFields.indices;wavelength_indices=$acceptMtfSets;minimum=$mtfStats.min;context=$mtfContext}
    Add-AL2MConstraint $constraints 'image_quality.system_mtf_includes_pixel_response' (Get-AL2MValue $iq 'system_mtf_includes_pixel_response') ([bool]$includePixel) '' ('Acceptance evaluates '+$acceptMetric+'; both optical and derived system tables remain available.') 'bool'
    $frequencyExpected=$actualFields.Count*$frequencies.Count*2*$mtfSets.Count
    $frequencyOk=($mtfRows.Count -eq $frequencyExpected -and @($mtfRows | Where-Object {-not $_.valid}).Count -eq 0)
    Add-AL2MConstraint $constraints 'evaluation.mtf_frequency_coverage' $true $frequencyOk '' ('Expected '+$frequencyExpected+' genuine diffraction MTF rows over all configured frequencies, fields, spectral sets and both directions.') 'bool'
    $requestedComponents=@(Get-AL2MValue $evaluation 'reported_mtf_components' @()); $componentsKnown=(@($requestedComponents | Where-Object {$_ -notin @('RAD','TAN')}).Count -eq 0)
    Add-AL2MConstraint $constraints 'evaluation.reported_mtf_components' $requestedComponents @('RAD','TAN') '' 'Both meridional RAD and TAN components are measured; unsupported requested components remain unassessed.' 'text' 0 $(if($requestedComponents.Count -eq 0){'unspecified'}elseif($componentsKnown){'pass'}else{'not_evaluated'})
    # Detector sizes are declared model inputs, but their derived angular/sampling
    # statements can be checked against the measured EFL without another trace.
    $pitch=@(Get-AL2MValue $detector 'pixel_pitch_um_xy'); $active=@(Get-AL2MValue $detector 'active_size_mm_xy')
    $array=@(Get-AL2MValue $detector 'array_pixels_xy'); $photo=@(Get-AL2MValue $detector 'photosensitive_size_um_xy')
    $derivedNyquist=$null
    if($pitch.Count -eq 2 -and (Test-AL2MFinite $pitch[0]) -and (Test-AL2MFinite $pitch[1]) -and [double]$pitch[0] -gt 0 -and [double]$pitch[1] -gt 0) { $derivedNyquist=500.0/[Math]::Max([double]$pitch[0],[double]$pitch[1]) }
    if($null -ne $derivedNyquist) { Add-AL2MConstraint $constraints 'detector.nyquist_frequency_lp_per_mm' $nyquist $derivedNyquist 'lp/mm' 'Conservative Nyquist frequency from the larger of the two declared pixel pitches; detector hardware itself is an input.' 'equal' 1e-5 }
    $idealFov=@(Get-AL2MValue $detector 'ideal_full_fov_deg_xy'); $measuredFov=@(); $diagFov=$null
    if($active.Count -eq 2 -and (Test-AL2MFinite $active[0]) -and (Test-AL2MFinite $active[1])) {
        for($d=0;$d -lt 2;$d++) {
            $angle=2*[Math]::Atan([double]$active[$d]/(2*[Math]::Abs($first.efl_mm)))*180/[Math]::PI; $measuredFov+=,$angle
            $expectedSize=$null; if($array.Count -eq 2 -and $pitch.Count -eq 2 -and (Test-AL2MFinite $array[$d]) -and (Test-AL2MFinite $pitch[$d])) { $expectedSize=[double]$array[$d]*[double]$pitch[$d]*0.001 }
            if($null -ne $expectedSize) { Add-AL2MConstraint $constraints ("detector.active_size_consistency[$d]") $active[$d] $expectedSize 'mm' 'Declared active size checked against pixel count times pitch.' 'equal' 1e-6 }
        }
        $diagFov=2*[Math]::Atan([Math]::Sqrt([double]$active[0]*[double]$active[0]+[double]$active[1]*[double]$active[1])/(2*[Math]::Abs($first.efl_mm)))*180/[Math]::PI
    }
    if($idealFov.Count -eq 2 -and $null -ne $idealFov[0]) {
        $fovOk=($measuredFov.Count -eq 2)
        if($fovOk) { for($d=0;$d -lt 2;$d++) { if([Math]::Abs($measuredFov[$d]-[double]$idealFov[$d]) -gt ([Math]::Abs($measuredFov[$d])*$eflTolerance/[Math]::Abs($first.efl_mm)+1e-6)) { $fovOk=$false } } }
        Add-AL2MConstraint $constraints 'detector.ideal_full_fov_deg_xy' $idealFov $measuredFov 'deg' 'Ideal full angular field of declared active width/height using measured EFL magnitude; tolerance propagates the EFL acceptance tolerance.' 'text' 0 $(if($measuredFov.Count -ne 2){'not_evaluated'}elseif($fovOk){'pass'}else{'fail'})
    }
    $diagTol=1e-6; if($null -ne $diagFov) { $diagTol+=[Math]::Abs($diagFov)*$eflTolerance/[Math]::Abs($first.efl_mm) }
    Add-AL2MConstraint $constraints 'detector.ideal_diagonal_full_fov_deg' (Get-AL2MValue $detector 'ideal_diagonal_full_fov_deg') $diagFov 'deg' 'Ideal detector diagonal field using measured EFL magnitude, with propagated EFL tolerance.' 'equal' $diagTol
    $derivedFill=$null
    if($photo.Count -eq 2 -and $pitch.Count -eq 2 -and (Test-AL2MFinite $photo[0]) -and (Test-AL2MFinite $photo[1]) -and $null -ne $derivedNyquist) { $derivedFill=([double]$photo[0]*[double]$photo[1])/([double]$pitch[0]*[double]$pitch[1]) }
    Add-AL2MConstraint $constraints 'detector.fill_factor' (Get-AL2MValue $detector 'fill_factor') $derivedFill '' 'Geometric rectangular active area divided by pixel pitch area; no fill factor is inferred when photosensitive dimensions are missing.' 'equal' 1e-6
    foreach($semantic in @(
        @('mechanical.ttl_reference',(Get-AL2MValue $mechanical 'ttl_reference'),@('第一折射面顶点至像面','first_refracting_vertex_to_image_plane','first_vertex_to_actual_image_plane')),
        @('cold_stop.clearance_reference',(Get-AL2MValue $cold 'clearance_reference'),@('最后有光焦度面全有效口径内最靠近像面的轮廓至冷光阑平面，沿传播方向为正','last_powered_full_profile_to_stop_plane')),
        @('image_quality.distortion_reference',(Get-AL2MValue $iq 'distortion_reference'),@('固定目标焦距的理想直线投影 h=f*tan(theta)，须保留一致的有符号坐标约定','fixed_signed_target_efl_tan_field','fixed_target_efl_tan_field')),
        @('image_quality.geometric_ray_fraction_definition',(Get-AL2MValue $iq 'geometric_ray_fraction_definition'),@('采用统一入瞳采样及光线权重归一化；不等同相对照度或已发射光线的追迹成功率','uniform_entrance_pupil_area_all_launched_rays','equal_area_entrance_pupil'))
    )) {
        $recognized=($semantic[2] -contains $semantic[1])
        Add-AL2MConstraint $constraints $semantic[0] $semantic[1] $(if($recognized){$semantic[1]}else{$null}) '' 'Definition matches the implemented convention only for explicitly recognized descriptions; arbitrary alternate semantics require verification.' 'text' 0 $(if($null -eq $semantic[1]){'unspecified'}elseif($recognized){'pass'}else{'not_evaluated'})
    }
    $rayStats=Get-AL2MScalarStats @($rayRows | ForEach-Object {$_.effective_fraction})
    $metrics.optimization_preferences=[pscustomobject]@{ray_fraction_target=Get-AL2MValue $iq 'geometric_effective_ray_fraction_target';ray_fraction_minimum_measured=$rayStats.min;ttl_target_mm=Get-AL2MValue $mechanical 'ttl_mm.target';ttl_measured_mm=$geometry.ttl_mm;context='Nominal/optimization targets are diagnostics. Only explicit min/max acceptance limits contribute hard constraint violations.'}
    # Keep unknown engineering inputs visible instead of inventing numerical pass criteria.
    foreach($entry in @(
        @('image_quality.relative_illumination_min',$iq,'relative_illumination_min'),
        @('image_quality.encircled_energy_requirement',$iq,'encircled_energy_requirement'),
        @('image_quality.field_curvature_limit_mm',$iq,'field_curvature_limit_mm'),
        @('image_quality.chromatic_aberration_limit_mm',$iq,'chromatic_aberration_limit_mm'),
        @('cold_stop.pupil_matching_tolerance',$cold,'pupil_matching_tolerance'),
        @('cold_stop.cold_shield_efficiency_min',$cold,'cold_shield_efficiency_min'),
        @('cold_stop.dewar_and_window_interface',$cold,'dewar_and_window_interface'),
        @('materials.transmission_min',(Get-AL2MValue $Spec 'materials' @{}),'transmission_min'),
        @('materials.coating_model',(Get-AL2MValue $Spec 'materials' @{}),'coating_model'),
        @('materials.stray_light_ghost_and_narcissus_limits',(Get-AL2MValue $Spec 'materials' @{}),'stray_light_ghost_and_narcissus_limits')
    )) {
        $target=Get-AL2MValue $entry[1] $entry[2]
        Add-AL2MConstraint $constraints $entry[0] $target $null '' 'No numerical or physical model has been invented for this input.' 'max'
    }
    $tolerancing=Get-AL2MValue $Spec 'tolerancing' @{}
    $metrics.tolerancing=[pscustomobject]@{selected_grade=Get-AL2MValue $tolerancing 'selected_grade';budget_source=Get-AL2MValue $tolerancing 'budget_source';yield_target=Get-AL2MValue $tolerancing 'final_yield_target';yield_measured=$null;status='unassessed';context='A selected grade is input metadata. This nominal metric evaluation does not perform tolerance Monte Carlo or claim Q5 yield qualification.'}
    Add-AL2MConstraint $constraints 'tolerancing.final_yield_target' (Get-AL2MValue $tolerancing 'final_yield_target') $null '' 'Tolerance yield is unassessed by this nominal measurement function.' 'min'
    $metrics.measurement_complete=($errors.Count -eq 0)
    $measurement=[pscustomobject]@{Metrics=[pscustomobject]$metrics;Constraints=@($constraints.ToArray());Errors=@($errors.ToArray());Warnings=@($warnings.ToArray());Prescription=[pscustomobject]$prescription}
    $structure=Measure-AL4Structure -Spec $Spec -Measurement $measurement -Directory $WorkDir
    $measurement|Add-Member -NotePropertyName structure -NotePropertyValue $structure
    Add-AL2MRequirementCoverage $Spec $constraints $measurement.Metrics $structure
    $measurement.Constraints=@($constraints.ToArray())
    try{
        $layout=Write-AL4MeasuredLayout -Measurement $measurement -Path (Join-Path $WorkDir 'layout.svg')
        $measurement.Metrics.structure_rays|Add-Member -NotePropertyName layout_svg_path -NotePropertyValue $layout
    }catch{$measurement.Warnings+=,('Measured layout rendering failed: '+$_.Exception.Message)}
    return $measurement
}

