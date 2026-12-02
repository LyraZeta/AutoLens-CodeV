# AutoLens: comparable objective and final candidate ordering. PowerShell 5.1.
# Pure helpers: no file/COM operations and no mutation of candidate metadata.
# Get-AL2CandidateStatus is provided by the search kernel at call time.

function Get-AL2SelectionValue {
    param($Object,[string]$Path,$Default=$null)
    $value=$Object
    foreach($part in $Path.Split('.')){
        if($null -eq $value){return ,$Default}
        if($value -is [System.Collections.IDictionary]){
            if(-not $value.Contains($part)){return ,$Default}
            $value=$value[$part]
        }else{
            $property=$value.PSObject.Properties[$part]
            if($null -eq $property){return ,$Default}
            $value=$property.Value
        }
    }
    return ,$value
}

function Get-AL4StructuralPenalty {
    param($Measurement)
    $structure=Get-AL2SelectionValue $Measurement 'structure'
    $checks=Get-AL2SelectionValue $structure 'checks' @()
    $components=New-Object 'System.Collections.Generic.List[object]'
    $seen=@{};$index=0
    foreach($check in $checks){
        if($null -eq $check){continue}
        $index++
        $hard=Get-AL2SelectionValue $check 'hard' $true
        if($hard -isnot [bool] -or -not $hard -or [string]$check.status -eq 'diagnostic'){continue}
        $path=[string](Get-AL2SelectionValue $check 'path' ('check_'+$index))
        if($path -match '^verification\.' -or $seen.ContainsKey($path)){continue}
        $seen[$path]=$true;$amount=0.0;$method=''
        $raw=Get-AL2SelectionValue $check 'violation'
        $finite=$false;$value=0.0
        if($null -ne $raw -and $raw -isnot [bool] -and $raw -isnot [array]){
            try{$value=[double]$raw;$finite=(-not [double]::IsNaN($value) -and -not [double]::IsInfinity($value))}catch{}
        }
        if($finite -and $value -gt 0){$amount=[Math]::Min(25.0,$value*$value);$method='min(25, positive violation^2)'}
        elseif([string]$check.status -in @('fail','not_evaluated')){$amount=1.0;$method='one explicit failed or missing hard check'}
        if($amount -gt 0){[void]$components.Add([pscustomobject]@{path=$path;penalty=$amount;method=$method})}
    }
    if($seen.Count -eq 0){
        $violations=Get-AL2SelectionValue $structure 'violations' @()
        $index=0
        foreach($violation in $violations){
            if($null -eq $violation){continue}
            $index++;$path=[string](Get-AL2SelectionValue $violation 'path' ('violation_'+$index))
            if($seen.ContainsKey($path)){continue};$seen[$path]=$true
            [void]$components.Add([pscustomobject]@{path=$path;penalty=1.0;method='one explicit structural violation; no check magnitude'})
        }
        $usable=Get-AL2SelectionValue $structure 'usable'
        if($components.Count -eq 0 -and $usable -is [bool] -and -not $usable){
            [void]$components.Add([pscustomobject]@{path='structure.usable';penalty=1.0;method='explicit structural rejection without detailed checks'})
        }
    }
    $total=0.0;foreach($item in $components){$total+=[double]$item.penalty}
    return [pscustomobject]@{score=$total;components=@($components.ToArray())}
}

function Get-AL2ObjectiveScore {
    param($Measurement)
    $lenses=Get-AL2SelectionValue $Measurement 'Prescription.lenses' @()
    if($null -eq $Measurement -or @($lenses | Where-Object {$null -ne $_}).Count -lt 1){return 1e12}
    $score=0.0
    $constraints=Get-AL2SelectionValue $Measurement 'Constraints' @()
    foreach($constraint in $constraints){
        if($null -eq $constraint -or $null -eq $constraint.target -or $constraint.status -eq 'unspecified'){continue}
        # These rows corroborate the same acceptance requirements at reload/dense
        # sampling. They remain mandatory feasibility evidence, not extra weights.
        if([string]$constraint.path -match '^verification\.'){continue}
        if($null -ne $constraint.violation){
            try{$violation=[double]$constraint.violation}catch{return 1e12}
            if([double]::IsNaN($violation) -or [double]::IsInfinity($violation)){return 1e12}
            $score+=[Math]::Min(1e6,$violation*$violation)
        }elseif($constraint.status -eq 'not_evaluated'){$score+=25}
        elseif($constraint.status -eq 'fail'){$score+=1}
    }
    $errors=Get-AL2SelectionValue $Measurement 'Errors' @()
    $score+=5*@($errors | Where-Object {$null -ne $_}).Count
    $wavefront=Get-AL2SelectionValue $Measurement 'Metrics.wavefront' @()
    $sum=0.0;$count=0
    foreach($row in $wavefront){
        if($null -eq $row -or -not $row.valid){continue}
        try{$rms=[double]$row.rms_waves}catch{return 1e12}
        if($null -eq $row.rms_waves -or [double]::IsNaN($rms) -or [double]::IsInfinity($rms) -or $rms -lt 0){return 1e12}
        $sum+=$rms;$count++
    }
    if($count -gt 0){$score+=0.001*[Math]::Log(1+$sum/$count)}else{$score+=1}
    $score+=(Get-AL4StructuralPenalty -Measurement $Measurement).score
    if([double]::IsNaN($score) -or [double]::IsInfinity($score)){return 1e12}
    return [double]$score
}

function Get-AL2OpticalStatus {
    param($Measurement,$Spec,[bool]$Verified)
    # Optical acceptance is evaluated separately from the structural export gate.
    # Never replace or mutate measurement.structure to obtain this diagnostic view.
    if($null -eq $Measurement){return 'not_evaluated'}
    $constraints=Get-AL2SelectionValue $Measurement 'Constraints' @()
    $hasMissing=$false;$hasConditional=$false;$count=0
    foreach($constraint in $constraints){
        if($null -eq $constraint){continue};$count++
        if([string]$constraint.status -eq 'fail'){return 'constraint_failed'}
        if($null -ne $constraint.violation){
            try{$v=[double]$constraint.violation}catch{$hasMissing=$true;continue}
            if([double]::IsNaN($v) -or [double]::IsInfinity($v)){$hasMissing=$true}
            elseif($v -gt 0){return 'constraint_failed'}
        }
        if([string]$constraint.status -eq 'not_evaluated' -and $null -ne $constraint.target){$hasMissing=$true}
        if([string]$constraint.status -eq 'conditional'){$hasConditional=$true}
    }
    $errors=Get-AL2SelectionValue $Measurement 'Errors' @()
    $unverified=Get-AL2SelectionValue $Spec 'unverified_requirements' @()
    if(-not $Verified -or $count -eq 0 -or $hasMissing -or @($errors|Where-Object{$null -ne $_}).Count -gt 0 -or @($unverified|Where-Object{$null -ne $_}).Count -gt 0){return 'partially_verified'}
    if($null -eq $Spec){return 'partially_verified'}
    if($null -eq (Get-AL2SelectionValue $Spec 'max_rms_wavefront_waves') -and $null -eq (Get-AL2SelectionValue $Spec 'image_quality.system_mtf_at_nyquist_min') -and $null -eq (Get-AL2SelectionValue $Spec 'image_quality.max_rms_spot_diameter_mm')){return 'partially_verified'}
    if($hasConditional){return 'conditional'}
    return 'feasible'
}

function Get-AL2CandidateSelection {
    param($Candidate,$Spec)
    $measurement=Get-AL2SelectionValue $Candidate 'measurement'
    $score=Get-AL2ObjectiveScore $measurement
    $verified=$true
    foreach($path in @('verification.completed','verification.sequence_roundtrip','verification.sampling_converged')){
        $flag=Get-AL2SelectionValue $Candidate $path
        # Do not interpret nonempty strings such as "false" as success.
        if($flag -isnot [bool] -or -not $flag){$verified=$false}
    }
    $lensPath=[string](Get-AL2SelectionValue $Candidate 'files.lens' '')
    $originalStatus=[string](Get-AL2SelectionValue $Candidate 'status' '')
    $lenses=Get-AL2SelectionValue $measurement 'Prescription.lenses' @()
    $structure=Get-AL2SelectionValue $measurement 'structure'
    $usableFlag=Get-AL2SelectionValue $structure 'usable'
    $structureLabel=[string](Get-AL2SelectionValue $structure 'status' '')
    $rawStructureViolations=Get-AL2SelectionValue $structure 'violations' @()
    $structureViolations=@($rawStructureViolations | Where-Object {$null -ne $_})
    $checks=Get-AL2SelectionValue $structure 'checks' @()
    $badChecks=@($checks|Where-Object{$_.hard -is [bool] -and $_.hard -and $_.status -in @('fail','not_evaluated')})
    $structureState='not_evaluated';$usable=$false;$opticalStatus='not_evaluated'
    if($usableFlag -is [bool]){
        if($usableFlag -and $structureViolations.Count -eq 0 -and $badChecks.Count -eq 0 -and $structureLabel -eq 'usable'){
            $structureState='usable';$usable=$true
        }elseif(-not $usableFlag -and $structureLabel -in @('not_evaluated','structure_not_evaluated','unknown','unsupported')){
            $structureState='not_evaluated'
        }else{$structureState='unusable'}
    }
    if($null -eq $Candidate -or $originalStatus -eq 'compute_failed' -or $null -eq $measurement -or
       @($lenses | Where-Object {$null -ne $_}).Count -eq 0 -or $score -ge 1e12){
        # A rollback failure or missing saved bundle cannot be rehabilitated by
        # a stale measurement/verification object from an earlier prescription.
        $status='compute_failed';$verified=$false;$usable=$false
    }else{
        $opticalStatus=Get-AL2OpticalStatus -Measurement $measurement -Spec $Spec -Verified $verified
        # The diagnostic artifact intentionally has no public files.lens link.
        # Classify its structural rejection before the saved-output link check.
        if($structureState -eq 'unusable'){$status='structure_unusable'}
        elseif($structureState -ne 'usable'){$status='structure_not_evaluated'}
        elseif([string]::IsNullOrWhiteSpace($lensPath)){$status='compute_failed';$verified=$false;$usable=$false}
        else{$status=$opticalStatus}
    }
    $rank=switch([string]$status){
        'feasible'{0}
        'conditional'{1}
        'partially_verified'{2}
        'constraint_failed'{3}
        'structure_unusable'{4}
        'structure_not_evaluated'{5}
        'compute_failed'{6}
        default{5}
    }
    return [pscustomobject]@{
        status=[string]$status;rank=[int]$rank;score=[double]$score;verified=[bool]$verified
        structural_penalty=(Get-AL4StructuralPenalty -Measurement $measurement)
        structure_status=$structureState;usable_seed=[bool]$usable
        optical_status=[string]$opticalStatus;optical_feasible=([bool]$usable -and $status -eq 'feasible')
        recommendable=([bool]$usable -and -not [string]::IsNullOrWhiteSpace($lensPath))
    }
}

function Get-AL2OrderedCandidates {
    param($Candidates,$Spec,[switch]$UsableOnly)
    $views=New-Object 'System.Collections.Generic.List[object]'
    foreach($candidate in $Candidates){
        if($null -eq $candidate){continue}
        $selection=Get-AL2CandidateSelection -Candidate $candidate -Spec $Spec
        if($UsableOnly -and -not $selection.recommendable){continue}
        [void]$views.Add([pscustomobject]@{candidate=$candidate;selection=$selection})
    }
    $sorted=@($views.ToArray() | Sort-Object @{Expression={$_.selection.rank}},@{Expression={$_.selection.score}},@{Expression={[string]$_.candidate.id}})
    $ordered=New-Object 'System.Collections.Generic.List[object]'
    foreach($view in $sorted){[void]$ordered.Add($view.candidate)}
    # Emit records to the pipeline. Callers collect with @(...) when an array is
    # needed; Select-Object -First 1 must see one candidate, not an array object.
    return $ordered.ToArray()
}

function Test-AL2TradeoffNumber($Value) {
    if ($Value -isnot [ValueType] -or $Value -is [bool]) { return $false }
    try { $number = [double]$Value } catch { return $false }
    return -not ([double]::IsNaN($number) -or [double]::IsInfinity($number))
}

function Test-AL2TradeoffSettings($Actual, $Expected, [double]$Tolerance=0) {
    $a = @($Actual)
    $b = @($Expected)
    if ($null -eq $Actual -or $null -eq $Expected -or $a.Count -eq 0 -or $a.Count -ne $b.Count) { return $false }
    for ($i=0; $i -lt $a.Count; $i++) {
        if (-not (Test-AL2TradeoffNumber $a[$i]) -or -not (Test-AL2TradeoffNumber $b[$i]) -or
            [Math]::Abs([double]$a[$i] - [double]$b[$i]) -gt $Tolerance) { return $false }
    }
    return $true
}

function Get-AL2VerifiedTradeoffPoint($Candidate, $Spec) {
    $id = [string]$Candidate.id
    $verification = $Candidate.verification
    $metrics = $Candidate.measurement.Metrics
    if ([string]::IsNullOrWhiteSpace($id) -or $verification.reloaded_len -isnot [bool] -or -not $verification.reloaded_len -or
        $metrics.measurement_complete -isnot [bool] -or -not $metrics.measurement_complete) { return }
    $selection = Get-AL2CandidateSelection -Candidate $Candidate -Spec $Spec
    if (-not ($selection.recommendable -and $selection.optical_feasible -and $selection.verified)) { return }

    $ttl = $metrics.geometry.ttl_mm
    $nrd = $Spec.search_options.verification_nrd
    $first = $metrics.first_order
    $fields = @($Spec.fields_deg)
    if (-not (Test-AL2TradeoffNumber $ttl) -or $ttl -le 0 -or
        -not (Test-AL2TradeoffSettings $verification.nrd $nrd) -or $nrd -le 0 -or
        -not (Test-AL2TradeoffSettings $metrics.sampling.wavefront_nrd $nrd) -or
        -not (Test-AL2TradeoffSettings $first.entrance_pupil_mm $Spec.entrance_pupil_mm 1e-8) -or $first.entrance_pupil_mm -le 0 -or
        -not (Test-AL2TradeoffSettings $first.aperture_check_mode 1) -or
        -not (Test-AL2TradeoffSettings $first.vignetting (@(0.0) * (4 * $fields.Count)) 1e-10) -or
        -not (Test-AL2TradeoffSettings $first.reference_index $Spec.reference_index) -or
        -not (Test-AL2TradeoffSettings $first.wavelengths_nm $Spec.wavelengths_nm 1e-6) -or
        -not (Test-AL2TradeoffSettings $first.spectral_weights $Spec.spectral_weights) -or
        -not (Test-AL2TradeoffSettings $first.x_fields_deg (@(0.0) * $fields.Count) 1e-8) -or
        -not (Test-AL2TradeoffSettings $first.fields_deg $Spec.fields_deg 1e-8)) { return }

    $rows = @($metrics.wavefront)
    if ($rows.Count -ne $fields.Count) { return }
    $values = @{}
    foreach ($row in $rows) {
        $field = $row.field
        if ($row.valid -isnot [bool] -or -not $row.valid -or $row.focus -cne 'common_nominal' -or
            $row.spectrum -cne 'current_WTW_polychromatic' -or -not (Test-AL2TradeoffNumber $field) -or
            $field -lt 1 -or $field -gt $fields.Count -or $field -ne [int]$field -or $values.ContainsKey([int]$field) -or
            -not (Test-AL2TradeoffSettings $row.field_deg $fields[$field-1] 1e-8) -or
            -not (Test-AL2TradeoffNumber $row.rms_waves) -or $row.rms_waves -lt 0) { return }
        $values[[int]$field] = [double]$row.rms_waves
    }

    # The verifier emits denser wavefront checks when an RMS limit is part of
    # the request. Confirm those checks belong to these field measurements.
    if ($null -ne $Spec.max_rms_wavefront_waves) {
        $checks = @($verification.wavefront_checks)
        if ($verification.wavefront_sampling_converged -isnot [bool] -or -not $verification.wavefront_sampling_converged -or
            $checks.Count -ne $fields.Count) { return }
        $seen = @{}
        $denseNrd = [Math]::Min(960, 2 * $nrd)
        foreach ($check in $checks) {
            $field = $check.field
            if (-not (Test-AL2TradeoffNumber $field) -or $field -lt 1 -or $field -gt $fields.Count -or
                $field -ne [int]$field -or $seen.ContainsKey([int]$field) -or
                -not (Test-AL2TradeoffSettings $check.base_nrd $nrd) -or
                -not (Test-AL2TradeoffSettings $check.base_rms_waves $values[[int]$field]) -or
                -not (Test-AL2TradeoffSettings $check.dense_nrd $denseNrd) -or $denseNrd -le $nrd -or
                -not (Test-AL2TradeoffNumber $check.dense_rms_waves) -or $check.dense_rms_waves -lt 0) { return }
            $base = $values[[int]$field]
            if ([Math]::Abs($base - $check.dense_rms_waves) / [Math]::Max(1e-6,$base) -gt 0.1) { return }
            $seen[[int]$field] = $true
        }
    }
    $worst = ($values.Values | Measure-Object -Maximum).Maximum
    return [pscustomobject]@{id=$id; ttl_mm=[double]$ttl; worst_field_rms_waves=[double]$worst}
}

function Get-AL2VerifiedTradeoff {
    param($Candidates, $Spec)
    $points = @(foreach ($candidate in $Candidates) { Get-AL2VerifiedTradeoffPoint $candidate $Spec })
    $front = @(
        $bestRms = [double]::PositiveInfinity
        $bestLength = $null
        foreach ($point in @($points | Sort-Object ttl_mm,worst_field_rms_waves,id -CaseSensitive)) {
            # Shorter designs precede this one. An exact tie with the same
            # length is nondominated too, while a tie with a shorter design is not.
            if ($point.worst_field_rms_waves -lt $bestRms -or
                ($point.worst_field_rms_waves -eq $bestRms -and $point.ttl_mm -eq $bestLength)) {
                $bestRms = $point.worst_field_rms_waves
                $bestLength = $point.ttl_mm
                $point
            }
        }
    )
    return [pscustomobject]@{objectives=@('ttl_mm','worst_field_rms_waves'); eligible_count=$points.Count; front=$front}
}
