# AutoLens: bounded provisional continuation, never a final-best or acceptance rule.
# Requires the pure Get-AL2SelectionValue/Get-AL2ObjectiveScore helpers.
# All three measurements must be independently measured at the same full specification
# and screening sampling. Attempts counts every proposal, including rejected/failed ones.
# The caller keeps search_state.len/verified metadata untouched, saves a separate working bundle,
# applies its existing time/cancellation gates, and independently verifies any later best.
function Get-AL3TrajectoryDecision {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]$BaselineMeasurement,
        [Parameter(Mandatory=$true)]$WorkingMeasurement,
        [Parameter(Mandatory=$true)]$ProposedMeasurement,
        [Parameter(Mandatory=$true)]$Spec,
        [ValidateSet('geometry_spot','native_wavefront','direct_mtf')][string]$Mode='native_wavefront',
        [ValidateRange(1,1000000)][int]$Attempts=1,
        [ValidateRange(1,8)][int]$MaxAttempts=4,
        [ValidateRange(0,10)][double]$MaxRelativeScoreIncrease=0.25,
        [ValidateRange(0,1)][double]$MaxAbsoluteScoreIncrease=0.05
    )
    $result=[ordered]@{
        accept_working=$false;reason='not_evaluated';valid_comparison=$false
        baseline_score=$null;working_score=$null;proposed_score=$null;score_limit=$null
        working_geometry=$null;proposed_geometry=$null;geometry_feasible=$false
        mode=$Mode;attempts=$Attempts;max_attempts=$MaxAttempts
        max_relative_score_increase=$MaxRelativeScoreIncrease;max_absolute_score_increase=$MaxAbsoluteScoreIncrease
        provisional=$true;requires_independent_verification=$true
    }
    if($Attempts -gt $MaxAttempts){$result.reason='attempt_limit';return [pscustomobject]$result}
    function Value-AL3Trajectory($Object,[string]$Path,$Default=$null){return ,(Get-AL2SelectionValue $Object $Path $Default)}
    function Number-AL3Trajectory($Value,[string]$Name) {
        if($null -eq $Value -or $Value -is [bool] -or $Value -is [array]){throw "invalid_number:$Name"}
        $n=0.0
        if(-not [double]::TryParse([Convert]::ToString($Value,[Globalization.CultureInfo]::InvariantCulture),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$n) -or [double]::IsNaN($n) -or [double]::IsInfinity($n)){throw "nonfinite_number:$Name"}
        return $n
    }
    function Json-AL3Trajectory($Object){return ConvertTo-Json -InputObject $Object -Depth 48 -Compress}
    function Profile-AL3Trajectory($Measurement,[string]$Label) {
        if($null -eq $Measurement){throw "missing_measurement:$Label"}
        $complete=Value-AL3Trajectory $Measurement 'Metrics.measurement_complete'
        $errors=Value-AL3Trajectory $Measurement 'Errors' @()
        if($complete -isnot [bool] -or -not $complete -or @($errors|Where-Object{$null -ne $_}).Count -gt 0){throw "incomplete_measurement:$Label"}
        $lenses=Value-AL3Trajectory $Measurement 'Prescription.lenses' @()
        $surfaces=Value-AL3Trajectory $Measurement 'Prescription.surfaces' @()
        if(@($lenses).Count -lt 1 -or @($surfaces).Count -lt 3){throw "missing_prescription:$Label"}
        $topology=@();foreach($lens in $lenses){$topology+=,[ordered]@{front=$lens.front_surface;back=$lens.back_surface;material=[string]$lens.material}}
        $surfaceIdentity=@()
        foreach($surface in $surfaces){
            foreach($key in @('number','thickness_mm','curvature_y_per_mm')){[void](Number-AL3Trajectory $surface.$key "$Label.surface.$key")}
            if($surface.is_spherical -isnot [bool] -or -not $surface.is_spherical){throw "unsupported_surface:$Label"}
            $surfaceIdentity+=,[ordered]@{number=$surface.number;material=[string]$surface.material_after;spherical=$surface.is_spherical}
        }
        $first=Value-AL3Trajectory $Measurement 'Metrics.first_order'
        foreach($key in @('efl_mm','entrance_pupil_mm','field_count','wavelength_count','reference_index','image_defocus_mm','ffo_mm','ifo_mm','nfo','aperture_check_mode')){[void](Number-AL3Trajectory $first.$key "$Label.first_order.$key")}
        if($first.entrance_pupil_mm -le 0 -or $first.efl_mm -eq 0 -or $first.field_count -lt 1 -or $first.wavelength_count -lt 1 -or $first.ffo_mm -ne 0 -or $first.ifo_mm -ne 0 -or $first.nfo -ne 1 -or $first.aperture_check_mode -ne 1){throw "invalid_full_specification:$Label"}
        $sampling=Value-AL3Trajectory $Measurement 'Metrics.sampling'
        foreach($key in @('mtf_nrd','wavefront_nrd','ray_rings','ray_angles')){if((Number-AL3Trajectory $sampling.$key "$Label.sampling.$key") -le 0){throw "invalid_sampling:$Label"}}
        $rows=@{};$failCount=0;$maximum=0.0;$squares=0.0
        $constraints=Value-AL3Trajectory $Measurement 'Constraints' @()
        $structureChecks=Value-AL3Trajectory $Measurement 'structure.checks' @()
        $constraints=@($constraints)+@($structureChecks|Where-Object{$null -ne $_ -and $_.hard -is [bool] -and $_.hard})
        foreach($constraint in $constraints){
            if($null -eq $constraint){throw "null_constraint:$Label"}
            $path=[string]$constraint.path
            if($path -match '^verification\.'){continue}
            if(-not $path -or $rows.ContainsKey($path)){throw "ambiguous_constraint:$Label/$path"}
            if($constraint.status -notin @('pass','fail','conditional','not_evaluated','unspecified')){throw "invalid_constraint_status:$Label/$path"}
            $violation=$null
            if($null -ne $constraint.violation){$violation=Number-AL3Trajectory $constraint.violation "$Label/$path.violation";if($violation -lt 0){throw "negative_violation:$Label/$path"}}
            $numericTarget=$null -ne $constraint.target -and $constraint.target -isnot [bool] -and $constraint.target -isnot [string] -and $constraint.target -isnot [array]
            if($numericTarget){
                [void](Number-AL3Trajectory $constraint.target "$Label/$path.target")
                if($null -ne $constraint.actual){[void](Number-AL3Trajectory $constraint.actual "$Label/$path.actual")}
            }
            $repairable=$numericTarget -and ($path -match '^mechanical\.' -or $path -match '^cold_stop\.(stop_to_focal_plane_mm\.(min|max)|last_powered_surface_to_stop_clearance_min_mm|clear_diameter_mm)$' -or $path -match '^structure\.(stop\..*clearance_mm|lens\[[0-9]+\]\.minimum_thickness_mm|air_gap\[[0-9]+\]\.minimum_clearance_mm)$')
            if($repairable){
                if($constraint.status -in @('not_evaluated','unspecified') -or $null -eq $constraint.actual -or $null -eq $violation){throw "missing_geometry:$Label/$path"}
                if($constraint.status -eq 'fail' -or $violation -gt 0){$failCount++}
                $maximum=[Math]::Max($maximum,[double]$violation);$squares+=$violation*$violation
            }
            if($path -match '^geometry\.' -and $null -ne $constraint.target -and $constraint.status -ne 'pass'){throw "invalid_physical_domain:$Label/$path"}
            if($path -match '^materials\..*\.(spectral_fit|allowed_grade)$' -and $null -ne $constraint.target -and $constraint.status -ne 'pass'){throw "invalid_material:$Label/$path"}
            if($numericTarget -and $path -match '^image_quality\.(system_mtf_at_nyquist_min|max_rms_wavefront_waves|max_rms_spot_diameter_mm)' -and ($null -eq $constraint.actual -or $null -eq $violation -or $constraint.status -eq 'not_evaluated')){throw "missing_image_quality:$Label/$path"}
            $rows[$path]=[pscustomobject]@{status=[string]$constraint.status;violation=$violation;target_signature=(Json-AL3Trajectory $constraint.target);unit=[string]$constraint.unit;actual=$constraint.actual;repairable=$repairable}
        }
        foreach($path in @('first_order.efl_mm','first_order.entrance_pupil_mm','first_order.f_number','evaluation.common_nominal_plane','evaluation.unvignetted_specification','evaluation.aperture_check_mode','system.axial_sequential_refractive','system.image_surface_plane','system.zoom_count','system.object_at_infinity','geometry.circular_centered_clear_apertures')){
            if(-not $rows.ContainsKey($path) -or $rows[$path].status -ne 'pass'){throw "unmet_identity_guard:$Label/$path"}
        }
        foreach($path in @('system.intermediate_image_required','system.group_elements','system.non_spherical_surface_count','cold_stop.after_last_powered_surface','cold_stop.plane','cold_stop.shape','cold_stop.location','materials.fixed_material_sequence','materials.fixed_material_sequence_required')){
            if($rows.ContainsKey($path) -and $rows[$path].target_signature -ne 'null' -and $rows[$path].status -ne 'pass'){throw "unmet_topology_guard:$Label/$path"}
        }
        foreach($pair in @(@('first_order.efl_mm','efl_mm'),@('first_order.entrance_pupil_mm','entrance_pupil_mm'),@('first_order.f_number','f_number'),@('spectrum.reference_index','reference_index'))){
            $path=$pair[0];$expected=Number-AL3Trajectory (Value-AL3Trajectory $Spec $pair[1]) ("Spec."+$pair[1])
            if(-not $rows.ContainsKey($path) -or (Number-AL3Trajectory ($rows[$path].target_signature|ConvertFrom-Json) "$Label/$path.target") -ne $expected){throw "different_requested_specification:$Label/$path"}
        }
        foreach($pair in @(@('evaluation.fields_deg','fields_deg'),@('spectrum.wavelengths_nm','wavelengths_nm'),@('spectrum.spectral_weights','spectral_weights'))){
            $expectedList=Value-AL3Trajectory $Spec $pair[1] @()
            if(@($expectedList).Count -eq 0){throw ('missing_requested_specification:Spec.'+$pair[1])}
            for($i=0;$i -lt @($expectedList).Count;$i++){
                $path=$pair[0]+'['+$i+']';$expected=Number-AL3Trajectory $expectedList[$i] ('Spec.'+$pair[1])
                if(-not $rows.ContainsKey($path) -or $rows[$path].status -ne 'pass' -or (Number-AL3Trajectory ($rows[$path].target_signature|ConvertFrom-Json) "$Label/$path.target") -ne $expected){throw "different_requested_specification:$Label/$path"}
            }
        }
        $rayIdentity=@();$rayKeys=@{};$rays=Value-AL3Trajectory $Measurement 'Metrics.rays' @()
        foreach($ray in $rays){
            foreach($key in @('field','wavelength_index','attempted','accepted','blocked','trace_failed','measurement_errors','effective_fraction','sample_weight')){[void](Number-AL3Trajectory $ray.$key "$Label.ray.$key")}
            $key=[string]$ray.field+':'+[string]$ray.wavelength_index
            if($rayKeys.ContainsKey($key) -or $ray.attempted -lt 1 -or $ray.accepted -le 0 -or $ray.measurement_errors -ne 0 -or $ray.accepted+$ray.blocked+$ray.trace_failed -ne $ray.attempted -or $ray.effective_fraction -lt 0 -or $ray.effective_fraction -gt 1 -or [Math]::Abs($ray.effective_fraction-$ray.accepted/[double]$ray.attempted) -gt 1e-12){throw "invalid_pupil_measurement:$Label/$key"}
            $rayKeys[$key]=$true
            $rayIdentity+=,[ordered]@{field=$ray.field;wavelength=$ray.wavelength_index;attempted=$ray.attempted;weight=$ray.sample_weight}
        }
        if($rayKeys.Count -ne [int]$first.field_count*[int]$first.wavelength_count){throw "missing_pupil_cell:$Label"}
        $qualityIdentity=@();$qualityKeys=@{}
        foreach($kind in @('wavefront','rms_spot','mtf')){
            $qualityRows=Value-AL3Trajectory $Measurement ('Metrics.'+$kind) @()
            foreach($row in $qualityRows){
                if($row.valid -isnot [bool] -or -not $row.valid -or $row.focus -ne 'common_nominal'){throw "invalid_quality_row:$Label/$kind"}
                $key=$kind+':'+[string]$row.field
                if($kind -eq 'mtf'){
                    $key+=':'+([string]$row.wavelength_index)+':'+([string]$row.frequency_lp_per_mm)+':'+([string]$row.component)
                    $value=Number-AL3Trajectory $row.optical_mtf "$Label/$key.optical_mtf"
                    if($value -lt 0 -or $value -gt 1){throw "invalid_mtf:$Label/$key"}
                    if($null -ne $row.system_mtf){$system=Number-AL3Trajectory $row.system_mtf "$Label/$key.system_mtf";if($system -lt 0 -or $system -gt 1){throw "invalid_system_mtf:$Label/$key"}}
                }else{
                    $name=if($kind -eq 'wavefront'){'rms_waves'}else{'rms_diameter_mm'}
                    if((Number-AL3Trajectory $row.$name "$Label/$key") -lt 0){throw "invalid_rms:$Label/$key"}
                }
                if($qualityKeys.ContainsKey($key)){throw "duplicate_quality_row:$Label/$key"};$qualityKeys[$key]=$true
                $qualityIdentity+=,[ordered]@{key=$key;focus=$row.focus;system_available=($null -ne $row.system_mtf);pixel_model=$row.pixel_model;pixel_assumed=$row.pixel_model_assumed;pixel_mtf=$row.pixel_mtf}
            }
            if($kind -eq 'wavefront' -and @($qualityRows).Count -ne [int]$first.field_count){throw "missing_wavefront_field:$Label"}
        }
        if($null -ne (Value-AL3Trajectory $Spec 'image_quality.system_mtf_at_nyquist_min') -and @($qualityKeys.Keys|Where-Object{$_ -like 'mtf:*'}).Count -eq 0){throw "missing_mtf:$Label"}
        $identity=[ordered]@{sampling=$sampling;fields=$first.fields_deg;x_fields=$first.x_fields_deg;waves=$first.wavelengths_nm;weights=$first.spectral_weights;reference=$first.reference_index;vignetting=$first.vignetting;field_weights=$first.field_weights;image=(Value-AL3Trajectory $Measurement 'Prescription.image_surface');stop=(Value-AL3Trajectory $Measurement 'Prescription.stop_surface');lenses=$topology;surfaces=$surfaceIdentity;rays=$rayIdentity;quality=$qualityIdentity}
        $score=Number-AL3Trajectory (Get-AL2ObjectiveScore $Measurement) "$Label.score"
        if($score -lt 0 -or $score -ge 1e12 -or [double]::IsInfinity($squares) -or [double]::IsNaN($squares)){throw "invalid_score:$Label"}
        return [pscustomobject]@{score=$score;identity=(Json-AL3Trajectory $identity);rows=$rows;geometry=[pscustomobject]@{fail_count=$failCount;max_violation=$maximum;sum_squared_violation=$squares}}
    }
    try{
        # Recovery may start from an invalid diagnostic, but it cannot damage
        # a measured usable anchor merely to improve a scalar objective.
        foreach($prior in @($BaselineMeasurement,$WorkingMeasurement)){
            $wasUsable=Value-AL3Trajectory $prior 'structure.usable'
            $proposedUsable=Value-AL3Trajectory $ProposedMeasurement 'structure.usable'
            if($wasUsable -is [bool] -and $wasUsable -and ($proposedUsable -isnot [bool] -or -not $proposedUsable)){throw 'previously_usable_structure_regressed'}
        }
        [void](Number-AL3Trajectory $MaxRelativeScoreIncrease 'max_relative_score_increase');[void](Number-AL3Trajectory $MaxAbsoluteScoreIncrease 'max_absolute_score_increase')
        $baseline=Profile-AL3Trajectory $BaselineMeasurement 'baseline';$working=Profile-AL3Trajectory $WorkingMeasurement 'working';$proposed=Profile-AL3Trajectory $ProposedMeasurement 'proposed'
        $result.baseline_score=$baseline.score;$result.working_score=$working.score;$result.proposed_score=$proposed.score
        $result.working_geometry=$working.geometry;$result.proposed_geometry=$proposed.geometry
        $result.score_limit=$baseline.score+[Math]::Max($MaxAbsoluteScoreIncrease,$MaxRelativeScoreIncrease*[Math]::Abs($baseline.score))
        if($baseline.identity -cne $working.identity -or $baseline.identity -cne $proposed.identity){throw 'sampling_specification_or_valid_evidence_set_changed'}
        foreach($before in @($baseline,$working)){
            if($before.rows.Count -ne $proposed.rows.Count){throw 'constraint_coverage_changed'}
            foreach($path in $before.rows.Keys){
                if(-not $proposed.rows.ContainsKey($path)){throw "constraint_missing:$path"}
                $a=$before.rows[$path];$b=$proposed.rows[$path]
                if($a.target_signature -cne $b.target_signature -or $a.unit -cne $b.unit){throw "constraint_target_changed:$path"}
                if($a.status -eq 'pass' -and ($b.status -ne 'pass' -or ($null -ne $b.violation -and $b.violation -gt 0))){throw "previously_met_constraint_regressed:$path"}
                if($a.status -eq 'conditional' -and $b.status -ne 'conditional'){throw "conditional_evidence_class_changed:$path"}
                if($a.status -eq 'not_evaluated' -and $b.status -ne 'not_evaluated'){throw "unassessed_evidence_class_changed:$path"}
                if($a.status -notin @('not_evaluated','unspecified') -and $b.status -in @('not_evaluated','unspecified')){throw "new_missing_evidence:$path"}
                if($null -ne $a.violation -and $a.violation -eq 0 -and $null -ne $b.violation -and $b.violation -gt 0){throw "previously_met_numeric_limit_regressed:$path"}
            }
        }
        $result.valid_comparison=$true;$result.geometry_feasible=($proposed.geometry.fail_count -eq 0)
        if($proposed.score -gt $result.score_limit){$result.reason='anchor_objective_guard';return [pscustomobject]$result}
        $g=$working.geometry;$p=$proposed.geometry
        if($g.fail_count -gt 0){
            if($p.fail_count -le $g.fail_count -and $p.max_violation -le $g.max_violation -and $p.sum_squared_violation -lt $g.sum_squared_violation){$result.accept_working=$true;$result.reason='strict_geometry_progress_within_objective_guard'}
            else{$result.reason='geometry_did_not_strictly_improve'}
        }elseif($p.fail_count -eq 0 -and $proposed.score -lt $working.score){$result.accept_working=$true;$result.reason='quality_recovery_with_geometry_preserved'}
        else{$result.reason='no_bounded_recovery_progress'}
    }catch{$result.reason='invalid_comparison:'+$_.Exception.Message}
    return [pscustomobject]$result
}
