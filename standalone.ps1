# Independent geometrical optics backend for centered visible-light prescriptions.
function Get-ALStandaloneSag([double]$Radius,[double]$Height) {
    if($Radius -eq 0){return 0.0}
    $ratio=$Height/$Radius
    if([Math]::Abs($ratio) -gt 1){throw 'Clear aperture exceeds the supported spherical cap.'}
    return $Height*$ratio/(1+[Math]::Sqrt(1-$ratio*$ratio))
}

function Test-ALStandaloneGeometry($Lens,[double[]]$Radii,[double[]]$Thickness) {
    # For two centered spherical near caps the sag difference is monotonic in
    # common radial height. Check the vertex and the shared clear-aperture edge.
    for($i=0;$i -lt $Radii.Length;$i++){
        $extent=$Lens.semi_diameters[$i]
        if(-not [double]::IsInfinity($extent) -and $Radii[$i] -ne 0 -and $extent -gt [Math]::Abs($Radii[$i])){return $false}
        if($Thickness[$i] -lt 0){return $false}
        $nextRadius=0.0
        if($i+1 -lt $Radii.Length){
            $extent=[Math]::Min($extent,$Lens.semi_diameters[$i+1])
            $nextRadius=$Radii[$i+1]
        }
        if([double]::IsInfinity($extent)){continue}
        if(($Radii[$i] -ne 0 -and $extent -gt [Math]::Abs($Radii[$i])) -or
            ($nextRadius -ne 0 -and $extent -gt [Math]::Abs($nextRadius))){continue}
        $edge=$Thickness[$i]+(Get-ALStandaloneSag $nextRadius $extent)-(Get-ALStandaloneSag $Radii[$i] $extent)
        if($edge -lt 0){return $false}
    }
    return $true
}

function Measure-ALStandaloneDesign($Lens,$Spec,[double[][]]$Indices,[double[]]$Radii,[double[]]$Thickness,[int]$Rings,[int]$Angles) {
    Assert-AL2Active
    if(-not (Test-ALStandaloneGeometry $Lens $Radii $Thickness)){return}
    $first=[AutoLensStandaloneTracer]::Paraxial($Radii,$Thickness,$Indices[$Spec.reference_index-1])
    if($null -eq $first -or $first[0] -le 0){return}
    $fields=@()
    $weightedVariance=0.0; $linear=0.0; $quadratic=0.0; $sumWeights=0.0
    $worstRms=0.0; $minFraction=1.0
    for($i=0;$i -lt $Spec.fields_deg.Count;$i++){
        Assert-AL2Active
        $field=[AutoLensStandaloneTracer]::MeasureField($Radii,$Thickness,$Indices,$Lens.semi_diameters,$Lens.stop_index,
            $Spec.entrance_pupil_mm,$Spec.fields_deg[$i],$Spec.spectral_weights,$Rings,$Angles)
        if($null -eq $field){return}
        for($w=0;$w -lt $field.passed.Length;$w++){
            # A lone ray defines no usable spot.
            if($field.passed[$w] -lt 2){return}
            $minFraction=[Math]::Min($minFraction,$field.passed[$w]/[double]$field.attempted[$w])
        }
        $weight=$Spec.field_weights[$i]
        $sumWeights+=$weight
        $weightedVariance+=$weight*$field.variance0
        $linear+=$weight*$field.varianceLinear
        $quadratic+=$weight*$field.varianceQuadratic
        $worstRms=[Math]::Max($worstRms,$field.rms)
        $fields+= [pscustomobject]@{field_deg=$Spec.fields_deg[$i];rms_spot_radius_mm=$field.rms
            centroid_x_mm=$field.centroidX;centroid_y_mm=$field.centroidY;attempted_by_wavelength=$field.attempted;passed_by_wavelength=$field.passed}
    }
    $rms=[Math]::Sqrt($weightedVariance/$sumWeights)
    $focusShift=if($quadratic -gt 0){-$linear/(2*$quadratic)}else{0.0}
    $track=($Thickness|Measure-Object -Sum).Sum
    $ttl=$track-$Lens.first_refracting_z
    $lastGap=$Thickness[-1]
    $distanceFromLastRefraction=$lastGap+$Lens.air_after_last_refraction
    $focusBounds=$Lens.focus_bounds
    $mechanicalViolation=[Math]::Max(0,[Math]::Max($focusBounds.minimum-$lastGap,$lastGap-$focusBounds.maximum))
    return [pscustomobject]@{merit=($rms+[Math]::Abs($first[0]-$Spec.efl_mm));efl_mm=$first[0];paraxial_back_focal_length_mm=$first[1]
        image_distance_mm=$lastGap;track_from_first_vertex_mm=$track;ttl_mm=$ttl;last_refracting_vertex_to_image_mm=$distanceFromLastRefraction
        axial_length_violation_mm=$mechanicalViolation
        weighted_rms_spot_radius_mm=$rms;worst_rms_spot_radius_mm=$worstRms;minimum_sampled_pass_fraction=$minFraction
        common_focus_shift_mm=$focusShift;fields=$fields}
}

function Get-ALStandaloneFocusedTrial($Lens,$Spec,$Indices,$Radii,$Thickness,$Rings,$Angles) {
    $state=Measure-ALStandaloneDesign $Lens $Spec $Indices $Radii $Thickness $Rings $Angles
    if($null -eq $state){return}
    $focused=[double[]]$Thickness.Clone()
    # The focus merit is the weighted sum of field variances. The linear fit
    # is exact for translation in homogeneous image space; re-trace to check.
    $minimum=$Lens.focus_bounds.minimum
    $maximum=$Lens.focus_bounds.maximum
    $focused[-1]=[Math]::Max($minimum,[Math]::Min($maximum,$Thickness[-1]+$state.common_focus_shift_mm))
    $state=Measure-ALStandaloneDesign $Lens $Spec $Indices $Radii $focused $Rings $Angles
    if($null -ne $state){return [pscustomobject]@{radii=$Radii;thickness=$focused;measurement=$state}}
}

function Test-ALStandaloneImprovement($Trial,$Previous) {
    if($null -eq $Trial -or $Trial.axial_length_violation_mm -gt 1e-8){return $false}
    if($Previous.axial_length_violation_mm -le 1e-8 -and $Trial.merit -ge $Previous.merit){return $false}
    # Reducing the pupil can make a spot look artificially good. Require each
    # field/wavelength cell to transmit at least as many samples as before.
    for($f=0;$f -lt $Trial.fields.Count;$f++){
        for($w=0;$w -lt $Trial.fields[$f].passed_by_wavelength.Count;$w++){
            if($Trial.fields[$f].passed_by_wavelength[$w] -lt $Previous.fields[$f].passed_by_wavelength[$w]){return $false}
        }
    }
    return $true
}

function Set-ALStandaloneCompensator([double[]]$Radii,[double[]]$Thickness,[double[]]$Indices,[int]$Last,[double]$Target) {
    # Immediately before the final powered interface the unit collimated ray
    # has height h and reduced angle u. Set its outgoing u to -1/EFL in air.
    $h=1.0; $u=0.0; $n=1.0
    for($i=0;$i -lt $Last;$i++){
        if($Radii[$i] -ne 0){$u-=$h*($Indices[$i]-$n)/$Radii[$i]}
        $n=$Indices[$i]; $h+=$Thickness[$i]*$u/$n
    }
    $denominator=$u+1/$Target
    if([Math]::Abs($denominator) -lt 1e-14 -or [Math]::Abs($h*($Indices[$Last]-$n)) -lt 1e-14){return $false}
    $radius=$h*($Indices[$Last]-$n)/$denominator
    if([double]::IsNaN($radius) -or [double]::IsInfinity($radius) -or [Math]::Abs($radius) -lt 1e-8){return $false}
    $Radii[$Last]=$radius
    return $true
}

function Optimize-ALStandaloneLens($Lens,$Spec) {
    $glass=@($Lens.materials | Where-Object {$_ -ne 'AIR'})
    if($glass.Count -lt $Spec.min_elements -or $glass.Count -gt $Spec.max_elements){throw 'Standalone seed lens count is outside the requested bounds.'}
    $refracting=@(for($i=0;$i -lt $Lens.materials.Count;$i++){
        $before=if($i -gt 0){$Lens.materials[$i-1]}else{'AIR'}
        if($before -ne $Lens.materials[$i]){$i}
    })
    if(-not $refracting.Count){throw 'No refracting interface in standalone seed.'}
    $position=if($Lens.stop_index -lt 0){'unspecified'}elseif($Lens.stop_index -le $refracting[0]){'front'}elseif($Lens.stop_index -ge $refracting[-1]){'rear'}else{'internal'}
    if($Spec.structure.stop_position -ne 'auto' -and $Spec.structure.stop_position -ne $position){throw "Requested stop position does not match the seed ($position)."}
    $z=0.0; $frontZ=0.0; $backZ=0.0
    for($i=0;$i -lt $Lens.thickness.Length;$i++){
        if($i -eq $refracting[0]){$frontZ=$z}
        if($i -eq $refracting[-1]){$backZ=$z}
        if($i -lt $Lens.thickness.Length-1){$z+=$Lens.thickness[$i]}
    }
    $fixedTrack=$z-$frontZ; $lastAir=$z-$backZ
    $minimum=[Math]::Max(1e-8,[double]$Spec.min_back_focus_mm)
    $maximum=[double]::PositiveInfinity
    if($null -ne $Spec.mechanical.ttl_mm.min){$minimum=[Math]::Max($minimum,$Spec.mechanical.ttl_mm.min-$fixedTrack)}
    if($null -ne $Spec.max_total_length_mm){$maximum=$Spec.max_total_length_mm-$fixedTrack}
    $range=$Spec.mechanical.last_refracting_vertex_to_image_mm
    if($null -ne $range.min){$minimum=[Math]::Max($minimum,$range.min-$lastAir)}
    if($null -ne $range.max){$maximum=[Math]::Min($maximum,$range.max-$lastAir)}
    if($maximum -lt $minimum){throw 'No image plane satisfies the requested axial length bounds for this seed.'}
    $Lens | Add-Member -NotePropertyMembers @{first_refracting_z=$frontZ;air_after_last_refraction=$lastAir
        focus_bounds=[pscustomobject]@{minimum=$minimum;maximum=$maximum}} -Force
    if($Spec.materials.fixed_material_sequence_required){
        $fixed=@($Spec.materials.fixed_material_sequence | ForEach-Object {ConvertTo-ALStandaloneMaterial $_})
        if(($fixed -join '/') -ne ($glass -join '/')){throw 'Standalone seed does not match the fixed glass order.'}
    }
    if($Spec.materials.final_allowed_grades){
        foreach($material in $glass){
            if($material -notin $Spec.materials.final_allowed_grades -and ($material+'_SCHOTT') -notin $Spec.materials.final_allowed_grades){throw "Standalone seed glass outside allowed grades: $material"}
        }
    }
    $indices=[double[][]]::new($Spec.wavelengths_nm.Count)
    for($w=0;$w -lt $indices.Length;$w++){
        $indices[$w]=[double[]]@($Lens.materials|ForEach-Object {Get-ALStandaloneIndex $_ $Spec.wavelengths_nm[$w]})
    }
    $rings=[int]$Spec.search_options.ray_rings
    $angles=[int]$Spec.search_options.ray_angles
    $verifyRings=[Math]::Max(8,2*$rings); $verifyAngles=[Math]::Max(48,2*$angles)
    $baseline=Measure-ALStandaloneDesign $Lens $Spec $indices $Lens.radii $Lens.thickness $verifyRings $verifyAngles
    if($null -eq $baseline){throw 'Invalid input geometry, or insufficient transmitted rays in a requested field/wavelength.'}
    $best=[pscustomobject]@{radii=$Lens.radii;thickness=$Lens.thickness;measurement=$baseline}
    $cycles=[int]$Spec.search_options.optimization_cycles
    if($cycles -gt 0){
        $screen=Measure-ALStandaloneDesign $Lens $Spec $indices $Lens.radii $Lens.thickness $rings $angles
        if($null -ne $screen){
            $best.measurement=$screen
            $trial=Get-ALStandaloneFocusedTrial $Lens $Spec $indices $best.radii $best.thickness $rings $angles
            if($trial -and (Test-ALStandaloneImprovement $trial.measurement $screen)){$best=$trial}
            $refIndices=$indices[$Spec.reference_index-1]; $powered=@()
            for($i=0;$i -lt $Lens.radii.Count;$i++){
                $before=if($i -eq 0){1.0}else{$refIndices[$i-1]}
                if($Lens.radii[$i] -ne 0 -and $before -ne $refIndices[$i]){$powered+=$i}
            }
            $step=0.03
            for($cycle=0;$cycle -lt $cycles -and $powered.Count -ge 2 -and $step -ge 0.001;$cycle++){
                $improved=$false
                for($j=0;$j -lt $powered.Count-1;$j++){
                    $anchor=$best
                    foreach($sign in @(-1,1)){
                        Assert-AL2Active
                        $radii=[double[]]$anchor.radii.Clone()
                        $radii[$powered[$j]]*=1+$sign*$step
                        if(-not (Set-ALStandaloneCompensator $radii $anchor.thickness $refIndices $powered[-1] $Spec.efl_mm)){continue}
                        $trial=Get-ALStandaloneFocusedTrial $Lens $Spec $indices $radii $anchor.thickness $rings $angles
                        if($trial -and (Test-ALStandaloneImprovement $trial.measurement $best.measurement)){$best=$trial;$improved=$true}
                    }
                }
                if(-not $improved){$step/=2}
            }
        }
    }
    $verified=Measure-ALStandaloneDesign $Lens $Spec $indices $best.radii $best.thickness $verifyRings $verifyAngles
    if(Test-ALStandaloneImprovement $verified $baseline){$best.measurement=$verified}
    else{$best=[pscustomobject]@{radii=$Lens.radii;thickness=$Lens.thickness;measurement=$baseline}}
    if($best.measurement.axial_length_violation_mm -gt 1e-8){throw 'Final standalone prescription violates the requested axial length bounds.'}
    return [pscustomobject]@{lens=$Lens;baseline=$baseline;best=$best;rings=$verifyRings;angles=$verifyAngles}
}

function Write-ALStandaloneSequence($Design,$Spec,[string]$Path) {
    $lines=New-Object 'Collections.Generic.List[string]'
    $lines.Add('RDM;LEN')
    $lines.Add("TITLE 'AutoLens standalone preliminary design'")
    $lines.Add('DIM M')
    $lines.Add('EPD '+(Format-ALNumber $Spec.entrance_pupil_mm))
    $lines.Add('WL '+(($Spec.wavelengths_nm|ForEach-Object {Format-ALNumber $_}) -join ' '))
    $lines.Add('REF '+$Spec.reference_index)
    $lines.Add('WTW '+($Spec.spectral_weights -join ' '))
    $lines.Add('XAN '+((@('0')*$Spec.fields_deg.Count) -join ' '))
    $lines.Add('YAN '+(($Spec.fields_deg|ForEach-Object {Format-ALNumber $_}) -join ' '))
    $lines.Add('WTF '+($Spec.field_weights -join ' '))
    $lines.Add('SO 0 1e12')
    for($i=0;$i -lt $Design.best.radii.Count;$i++){
        $row='S '+(Format-ALNumber $Design.best.radii[$i])+' '+(Format-ALNumber $Design.best.thickness[$i])
        if($Design.lens.materials[$i] -ne 'AIR'){$row+=' '+$Design.lens.materials[$i]+'_SCHOTT'}
        $lines.Add($row)
        if(-not [double]::IsInfinity($Design.lens.semi_diameters[$i])){$lines.Add(' CIR '+(Format-ALNumber $Design.lens.semi_diameters[$i]))}
        if($i -eq $Design.lens.stop_index){$lines.Add(' STO')}
    }
    $lines.Add('SI 0 0')
    $lines.Add('GO')
    [IO.File]::WriteAllLines($Path,$lines.ToArray(),$script:ALUtf8)
}

function Invoke-ALStandalone($Request,[string]$Directory) {
    $spec=$Request.Spec
    if($spec.efl_mm -le 0 -or $spec.intermediate_image_required){throw 'Standalone supports a positive focal length and a direct real image.'}
    if($spec.structure.architecture -notin @('auto','normal')){throw 'Standalone currently supports auto or normal architecture; dedicated family synthesis is unavailable.'}
    if([double]$spec.system.aspheric_surface_count -gt 0){throw 'Standalone cannot produce a required aspheric surface.'}
    if($spec.search_options.seed_dirs.Count -gt 0 -and $spec.search_options.seed_files.Count -eq 0){throw 'Standalone reads explicit seed_files. Select a static SEQ from the seed directory.'}
    foreach($wave in $spec.wavelengths_nm){[void](Get-ALStandaloneIndex AIR $wave)}
    if(-not ('AutoLensStandaloneTracer' -as [type])){Add-Type -Path (Join-Path $PSScriptRoot 'standalone_tracer.cs')}
    $outputPath=$ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Directory)
    $lock=Open-AL2RunLock $outputPath $Request.SourcePath
    try{
        # Standalone creates its own prescription artifact in addition to the
        # shared result JSON. Use an empty destination for this mode.
        foreach($file in [IO.Directory]::EnumerateFileSystemEntries($outputPath)){
            if([IO.Path]::GetFileName($file) -ne '.autolens.lock'){throw 'Standalone output directory must be empty.'}
        }
        $script:AL2RunDir=$outputPath; $script:AL2Spec=$spec; $script:AL2Clock=[Diagnostics.Stopwatch]::StartNew()
        $seeds=@($spec.search_options.seed_files)
        if($seeds.Count -eq 0){$seeds=@('')}
        $entries=@(); $winner=$null
        foreach($path in @($seeds | Select-Object -First ([int]$spec.search_options.max_candidates))){
            Assert-AL2Active
            try{
                $lens=Get-ALStandalonePrescription -Path $path -Spec $spec
                $design=Optimize-ALStandaloneLens $lens $spec
                $current=$design.best.measurement
                $entries+=[pscustomobject]@{source=$lens.source;merit=$current.merit;minimum_sampled_pass_fraction=$current.minimum_sampled_pass_fraction}
                if($null -eq $winner -or $current.minimum_sampled_pass_fraction -gt $winner.best.measurement.minimum_sampled_pass_fraction -or
                    ($current.minimum_sampled_pass_fraction -eq $winner.best.measurement.minimum_sampled_pass_fraction -and $current.merit -lt $winner.best.measurement.merit)){$winner=$design}
            }catch{
                if($_.Exception.Message -in @('AUTOLENS_BUDGET','AUTOLENS_CANCELLED')){throw}
                $entries+=[pscustomobject]@{source=$path;error=$_.Exception.Message}
            }
        }
        if($null -eq $winner){throw ('No usable standalone prescription: '+(($entries|ForEach-Object {$_.error}) -join ' | '))}
        Assert-AL2Active
        $selected=$winner.best.measurement
        $result=[pscustomobject][ordered]@{backend='standalone';status='preliminary';project=$spec.name;source=$winner.lens.source
            request_sha256=$Request.SourceSha256;target_efl_mm=$spec.efl_mm;entrance_pupil_mm=$spec.entrance_pupil_mm
            wavelengths_nm=$spec.wavelengths_nm;spectral_weights=$spec.spectral_weights;reference_index=$spec.reference_index;field_weights=$spec.field_weights
            sampling=[pscustomobject]@{rings=$winner.rings;angles=$winner.angles;method='equal-area pupil, paraxial chief-ray aiming, circular clear apertures'}
            candidates=$entries;baseline=$winner.baseline;optimized=$selected;fields=$selected.fields;prescription='standalone.seq'
            elapsed_seconds=$script:AL2Clock.Elapsed.TotalSeconds
            evaluation_scope='Nominal geometrical optics. Field RMS is the radius about the polychromatic centroid of sampled transmitted rays on a common plane.'
            limitations=@('Relative glass indices at catalog conditions; air index 1. No thermal corrections.','Unspecified clear apertures have no mechanical clipping boundary. A seed without STO uses the first-vertex reference pupil and is exported for standalone use.','Physical stop-edge verification, wavefront, diffraction MTF, tolerancing and full requirement acceptance are not evaluated.')}
        Write-ALStandaloneSequence $winner $spec (Join-Path $outputPath 'standalone.seq')
        Write-ALJson $result (Join-Path $outputPath 'results.json')
        return $result
    }finally{
        $lock.Dispose()
        $script:AL2Clock=$null; $script:AL2Spec=$null; $script:AL2RunDir=$null
    }
}
