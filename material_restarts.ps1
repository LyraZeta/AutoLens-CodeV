# Geometry-directed catalog substitutions for new starting points only.
# Pure: no CODE V, file writes, material changes, or acceptance/status mutation.
function Get-AL3MaterialRestartPlans {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)]$Prescription,[Parameter(Mandatory=$true)]$Spec,
          [Parameter(Mandatory=$true)]$MaterialPool,[ValidateRange(1,100)][int]$MaxPlans=16)
    $plans=New-Object 'Collections.Generic.List[object]';$excluded=New-Object 'Collections.Generic.List[object]'
    $warnings=@('PROXY_ONLY: Curvature scaling preserves the isolated thin-lens power term at one reference wavelength and fixed measured apertures. Thick-lens power, system EFL, pupil positions, aberrations and transmission require independent CODE V remeasurement and optimization.')
    function Value-AL3Material($Object,[string]$Path,$Default=$null){
        $v=$Object;foreach($part in $Path.Split('.')){if($null -eq $v){return ,$Default};if($v -is [Collections.IDictionary]){if(-not $v.Contains($part)){return ,$Default};$v=$v[$part]}else{$p=$v.PSObject.Properties[$part];if($null -eq $p){return ,$Default};$v=$p.Value}};return ,$v
    }
    function Number-AL3Material($Value,[string]$Name){
        $n=0.0
        if($null -eq $Value -or $Value -is [bool] -or $Value -is [array] -or -not [double]::TryParse([Convert]::ToString($Value,[Globalization.CultureInfo]::InvariantCulture),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$n) -or [double]::IsNaN($n) -or [double]::IsInfinity($n)){throw "INVALID_NUMBER:$Name"};return $n
    }
    function Sag-AL3Material([double]$C,[double]$R){$u=$C*$R;if($R -lt 0 -or [Math]::Abs($u) -ge 1){throw 'SPHERE_DOMAIN'};return $C*$R*$R/(1+[Math]::Sqrt(1-$u*$u))}
    function Thickness-AL3Material([int]$From,[int]$Until){$ct=0.0;for($s=$From;$s -lt $Until;$s++){if(-not $surfaces.ContainsKey($s)){throw 'MISSING_INTERVAL_SURFACE'};$ct+=Number-AL3Material $surfaces[$s].thickness_mm 'thickness'};return $ct}
    function Shape-AL3Material($Front,$Back,[double]$Ct,[double]$Factor){
        $c1=(Number-AL3Material $Front.curvature_y_per_mm 'front.curvature')*$Factor;$c2=(Number-AL3Material $Back.curvature_y_per_mm 'back.curvature')*$Factor
        $r1=Number-AL3Material $Front.clear_radius_mm 'front.radius';$r2=Number-AL3Material $Back.clear_radius_mm 'back.radius'
        if($r1 -le 0 -or $r2 -le 0 -or $Ct -le 0){throw 'INVALID_SOLID_DIMENSION'}
        $u=[Math]::Max([Math]::Abs($c1*$r1),[Math]::Abs($c2*$r2));if($u -ge 1){throw 'SPHERE_DOMAIN'}
        $r=[Math]::Min($r1,$r2);$edge=$Ct+(Sag-AL3Material $c2 $r)-(Sag-AL3Material $c1 $r)
        $minimum=[Math]::Min($Ct,$edge);$maximum=[Math]::Max($Ct,$edge);if($minimum -le 0){throw 'NONPOSITIVE_SOLID_THICKNESS'}
        return [pscustomobject]@{front_curvature=$c1;back_curvature=$c2;max_abs_curvature_radius=$u;max_slope_deg=([Math]::Asin($u)*180/[Math]::PI);minimum_thickness_mm=$minimum;maximum_thickness_mm=$maximum;thickness_ratio=($maximum/$minimum)}
    }
    function Gap-AL3Material([int]$From,[int]$Until,[double]$C1,[double]$C2){
        $center=Thickness-AL3Material $From $Until
        $r=[Math]::Min((Number-AL3Material $surfaces[$From].clear_radius_mm 'gap.radius'),(Number-AL3Material $surfaces[$Until].clear_radius_mm 'gap.radius'))
        return [Math]::Min($center,($center+(Sag-AL3Material $C2 $r)-(Sag-AL3Material $C1 $r)))
    }
    try{
        $fixed=Value-AL3Material $Spec 'materials.fixed_material_sequence_required' $false
        $sequence=Value-AL3Material $Spec 'materials.fixed_material_sequence' @()
        if($fixed -isnot [bool]){throw 'INVALID_FIXED_SEQUENCE_FLAG'}
        if($fixed -or @($sequence|Where-Object{$null -ne $_}).Count -gt 0){
            [void]$excluded.Add([pscustomobject]@{element=$null;material=$null;reason='FIXED_MATERIAL_SEQUENCE_NO_SUBSTITUTIONS'})
            return [pscustomobject]@{Plans=@();Excluded=@($excluded.ToArray());Warnings=$warnings}
        }
        $waves=Value-AL3Material $Spec 'wavelengths_nm' @();$reference=Number-AL3Material (Value-AL3Material $Spec 'reference_index') 'reference_index'
        if(@($waves).Count -eq 0 -or $reference -ne [Math]::Floor($reference) -or $reference -lt 1 -or $reference -gt @($waves).Count){throw 'INVALID_REFERENCE_SPECTRUM'}
        foreach($wave in $waves){if((Number-AL3Material $wave 'wavelength') -le 0){throw 'INVALID_WAVELENGTH'}}
        $refNm=[double]$waves[[int]$reference-1];$allowed=Value-AL3Material $Spec 'materials.final_allowed_grades' @()
        if($null -ne $allowed -and $allowed -isnot [array]){throw 'INVALID_ALLOWED_GRADES'}
        $allowed=@($allowed|Where-Object{$null -ne $_});$entries=Value-AL3Material $MaterialPool 'entries'
        if($null -eq $entries -and $MaterialPool -is [array]){$entries=$MaterialPool}
        $pool=New-Object 'Collections.Generic.List[object]';$seen=@{}
        foreach($entry in $entries){
            $name=([string]$entry.name).Trim().ToUpperInvariant()
            try{
                if($name -notmatch '^[A-Z0-9][A-Z0-9_+.-]*_[A-Z0-9][A-Z0-9-]*$' -or $seen.ContainsKey($name)){throw 'INVALID_OR_DUPLICATE_GRADE'};$seen[$name]=$true
                if($allowed.Count -gt 0 -and $allowed -notcontains $name){throw 'OUTSIDE_ALLOWED_GRADES'}
                $low=Number-AL3Material $entry.fit_min_nm 'fit_min_nm';$high=Number-AL3Material $entry.fit_max_nm 'fit_max_nm'
                $n=Number-AL3Material $entry.initialization_index 'initialization_index';$lambda=Number-AL3Material $entry.reference_wavelength_nm 'reference_wavelength_nm'
                if($low -le 0 -or $high -le $low -or $n -le 1.01 -or [Math]::Abs($lambda-$refNm) -gt 1e-8 -or $entry.all_target_wavelengths_in_fit -isnot [bool] -or -not $entry.all_target_wavelengths_in_fit){throw 'UNVERIFIED_INDEX_OR_BAND'}
                foreach($wave in $waves){if($wave -lt $low -or $wave -gt $high){throw 'TARGET_OUTSIDE_CATALOG_FIT'}}
                [void]$pool.Add([pscustomobject]@{name=$name;index=$n;fit_min_nm=$low;fit_max_nm=$high;index_method=[string]$entry.index_method})
            }catch{[void]$excluded.Add([pscustomobject]@{element=$null;material=$name;reason=$_.Exception.Message})}
        }
        $slopeLimit=Value-AL3Material $Spec 'mechanical.effective_aperture_surface_slope_max_deg';$edgeMin=Value-AL3Material $Spec 'mechanical.element_full_aperture_thickness_min_mm';$ratioMax=Value-AL3Material $Spec 'mechanical.element_max_to_min_thickness_ratio_max';$gapMin=Value-AL3Material $Spec 'mechanical.adjacent_lens_full_aperture_air_clearance_min_mm'
        foreach($item in @(@('slope',$slopeLimit),@('thickness',$edgeMin),@('ratio',$ratioMax),@('gap',$gapMin))){if($null -ne $item[1] -and (Number-AL3Material $item[1] $item[0]) -le 0){throw ('NONPOSITIVE_SEARCH_LIMIT:'+$item[0])}}
        if($null -ne $slopeLimit -and $slopeLimit -gt 90){throw 'INVALID_SLOPE_LIMIT'}
        $surfaces=@{};foreach($surface in $Prescription.surfaces){$surfaces[[int]$surface.number]=$surface}
        $lenses=@($Prescription.lenses)
        $lastRefracting=0;$lastPowered=0
        if($lenses.Count -gt 0){$lastRefracting=[int]$lenses[-1].back_surface}
        foreach($part in $lenses){foreach($surfaceNumber in @([int]$part.front_surface,[int]$part.back_surface)){if($surfaces.ContainsKey($surfaceNumber) -and [Math]::Abs([double]$surfaces[$surfaceNumber].curvature_y_per_mm) -gt 1e-12){$lastPowered=[Math]::Max($lastPowered,$surfaceNumber)}}}
        for($i=0;$i -lt $lenses.Count;$i++){
            $lens=$lenses[$i];$element=$i+1;$f=[int]$lens.front_surface;$b=[int]$lens.back_surface;$oldName=[string]$lens.material
            try{
                if($f -lt 1 -or $b -le $f -or -not $surfaces.ContainsKey($f) -or -not $surfaces.ContainsKey($b)){throw 'INVALID_ELEMENT_BOUNDARIES'}
                if(($i -gt 0 -and [int]$lenses[$i-1].back_surface -eq $f) -or ($i -lt $lenses.Count-1 -and [int]$lenses[$i+1].front_surface -eq $b)){throw 'CEMENTED_SHARED_INTERFACE_REQUIRES_COUPLED_RESTART'}
                $front=$surfaces[$f];$back=$surfaces[$b]
                if($front.is_spherical -ne $true -or $back.is_spherical -ne $true){throw 'NONSPHERICAL_ELEMENT'}
                $ambient=Number-AL3Material $back.indices_after[[int]$reference-1] 'ambient_index'
                if([Math]::Abs($ambient-1.0) -gt 0.02){throw 'NOT_AN_AIR_SPACED_ELEMENT'}
                if($f -gt 1){$before=Number-AL3Material $surfaces[$f-1].indices_after[[int]$reference-1] 'front_ambient_index';if([Math]::Abs($before-$ambient) -gt 1e-7){throw 'DIFFERENT_FRONT_BACK_AMBIENT_MEDIA'}}
                $oldN=Number-AL3Material $front.indices_after[[int]$reference-1] 'measured_glass_index';if($oldN -le $ambient+0.01){throw 'INVALID_MEASURED_GLASS_INDEX'}
                for($s=$f+1;$s -lt $b;$s++){if(-not $surfaces.ContainsKey($s) -or [Math]::Abs([double]$surfaces[$s].curvature_y_per_mm) -gt 1e-12 -or [string]$surfaces[$s].material_after -ne $oldName){throw 'INTERNAL_SURFACE_REQUIRES_COUPLED_RESTART'}}
                $ct=Thickness-AL3Material $f $b;$original=Shape-AL3Material $front $back $ct 1.0
                $slopePressure=0.0;$thicknessPressure=0.0;$ratioPressure=0.0
                if($null -ne $slopeLimit){$slopePressure=$original.max_slope_deg/[double]$slopeLimit}
                if($null -ne $edgeMin){$thicknessPressure=[double]$edgeMin/$original.minimum_thickness_mm}
                if($null -ne $ratioMax){$ratioPressure=$original.thickness_ratio/[double]$ratioMax}
                $urgency=[Math]::Max($slopePressure,[Math]::Max($thicknessPressure,$ratioPressure))
                $geometryPressure=($urgency -ge 0.95) # Selection heuristic only, not a changed acceptance limit.
                $requiredN=$null
                if($null -ne $slopeLimit){$requiredN=$ambient+($oldN-$ambient)*$original.max_abs_curvature_radius/[Math]::Sin([double]$slopeLimit*[Math]::PI/180)}
                foreach($material in $pool){
                    if($material.name -eq $oldName -or $material.index -le $ambient+0.01 -or ($geometryPressure -and $material.index -le $oldN)){continue}
                    $factor=($oldN-$ambient)/($material.index-$ambient)
                    try{$proxy=Shape-AL3Material $front $back $ct $factor}catch{[void]$excluded.Add([pscustomobject]@{element=$element;material=$material.name;reason=('INVALID_FIXED_APERTURE_SHAPE:'+ $_.Exception.Message)});continue}
                    $slopePass=$null -eq $slopeLimit -or $proxy.max_slope_deg -le $slopeLimit
                    $edgePass=$null -eq $edgeMin -or $proxy.minimum_thickness_mm -ge $edgeMin
                    $ratioPass=$null -eq $ratioMax -or $proxy.thickness_ratio -le $ratioMax
                    if(($slopePressure -le 1 -and -not $slopePass) -or ($thicknessPressure -le 1 -and -not $edgePass) -or ($ratioPressure -le 1 -and -not $ratioPass)){continue}
                    $airClearances=@();$airBad=$false
                    if($i -gt 0){
                        $a=[int]$lenses[$i-1].back_surface;$ac=[double]$surfaces[$a].curvature_y_per_mm
                        $oldGap=Gap-AL3Material $a $f $ac $original.front_curvature;$newGap=Gap-AL3Material $a $f $ac $proxy.front_curvature
                        $airClearances+=,$newGap;if($newGap -le 0 -or ($null -ne $gapMin -and $newGap -lt [Math]::Min([double]$oldGap,[double]$gapMin))){$airBad=$true}
                    }
                    if($i -lt $lenses.Count-1){
                        $a=[int]$lenses[$i+1].front_surface;$ac=[double]$surfaces[$a].curvature_y_per_mm
                        $oldGap=Gap-AL3Material $b $a $original.back_curvature $ac;$newGap=Gap-AL3Material $b $a $proxy.back_curvature $ac
                        $airClearances+=,$newGap;if($newGap -le 0 -or ($null -ne $gapMin -and $newGap -lt [Math]::Min([double]$oldGap,[double]$gapMin))){$airBad=$true}
                    }
                    if($airBad){[void]$excluded.Add([pscustomobject]@{element=$element;material=$material.name;reason='NEW_FIXED_APERTURE_AIR_CLEARANCE_FAILURE'});continue}
                    # Flattening high-index repairs cannot decrease these clearances;
                    # lower-index diversity may steepen the final glass profile.
                    $profileBad=$false;$imageClearance=Value-AL3Material $Spec 'mechanical.image_mechanical_clearance_min_mm'
                    if($b -eq $lastRefracting -and $null -ne $imageClearance){
                        $image=[int]$Prescription.image_surface;$distance=Thickness-AL3Material $b $image
                        if($surfaces.ContainsKey($image)){$distance+=[double]$surfaces[$image].thickness_mm}
                        $r=[double]$back.clear_radius_mm
                        $oldClear=$distance-[Math]::Max(0.0,(Sag-AL3Material $original.back_curvature $r));$newClear=$distance-[Math]::Max(0.0,(Sag-AL3Material $proxy.back_curvature $r))
                        $threshold=Number-AL3Material $imageClearance 'image_clearance'
                        if($newClear -lt [Math]::Min([double]$oldClear,$threshold)){$profileBad=$true}
                    }
                    $stopClearance=Value-AL3Material $Spec 'cold_stop.last_powered_surface_to_stop_clearance_min_mm'
                    if($lastPowered -in @($f,$b) -and $null -ne $stopClearance){
                        $stop=[int]$Prescription.stop_surface
                        if($stop -le $lastPowered){$profileBad=$true}else{
                            $distance=Thickness-AL3Material $lastPowered $stop;$r=[double]$surfaces[$lastPowered].clear_radius_mm
                            $oldC=if($lastPowered -eq $f){$original.front_curvature}else{$original.back_curvature};$newC=$oldC*$factor
                            $oldClear=$distance-[Math]::Max(0.0,(Sag-AL3Material $oldC $r));$newClear=$distance-[Math]::Max(0.0,(Sag-AL3Material $newC $r))
                            $threshold=Number-AL3Material $stopClearance 'cold_stop_clearance'
                            if($newClear -lt [Math]::Min([double]$oldClear,$threshold)){$profileBad=$true}
                        }
                    }
                    if($profileBad){[void]$excluded.Add([pscustomobject]@{element=$element;material=$material.name;reason='NEW_FIXED_APERTURE_IMAGE_OR_STOP_CLEARANCE_FAILURE'});continue}
                    $rank=3;$reason='marginal_geometry_margin'
                    if(-not $geometryPressure){$rank=4;$reason='spectral_material_diversity'}
                    elseif($slopePressure -gt 1 -and $slopePass){$rank=0;$reason='repairs_slope_limit_at_fixed_apertures'}
                    elseif(($thicknessPressure -gt 1 -or $ratioPressure -gt 1) -and $edgePass -and $ratioPass -and $slopePass){$rank=1;$reason='repairs_thickness_or_ratio_at_fixed_apertures'}
                    elseif($urgency -gt 1){$rank=2;$reason='partial_geometry_relief_only'}
                    [void]$plans.Add([pscustomobject][ordered]@{element=$element;front=$f;back=$b;old_material=$oldName;new_material=$material.name;factor=$factor;old_index=$oldN;new_index=$material.index;ambient_index=$ambient;reference_wavelength_nm=$refNm;required_index_for_slope=$requiredN;index_change=[Math]::Abs($material.index-$oldN);priority=$rank;urgency=$urgency;reason=$reason;before_proxy=$original;after_proxy=$proxy;proxy_slope_within_limit=$slopePass;proxy_thickness_within_limits=($edgePass -and $ratioPass);adjacent_air_clearances_proxy_mm=$airClearances;fit_min_nm=$material.fit_min_nm;fit_max_nm=$material.fit_max_nm;index_method=$material.index_method;proxy_only=$true;requires_codev_validation=$true;method='Fixed-aperture, reference-wavelength thin-lens power-term preservation; actual CODE V relative indices should replace initializer indices when applying the plan.'})
                }
            }catch{[void]$excluded.Add([pscustomobject]@{element=$element;material=$oldName;reason=$_.Exception.Message})}
        }
    }catch{[void]$excluded.Add([pscustomobject]@{element=$null;material=$null;reason=$_.Exception.Message})}
    $ordered=@($plans.ToArray()|Sort-Object @{Expression={$_.priority}},@{Expression={$_.urgency};Descending=$true},@{Expression={$_.index_change}},@{Expression={$_.element}},@{Expression={$_.new_material}}|Select-Object -First $MaxPlans)
    return [pscustomobject]@{Plans=$ordered;Excluded=@($excluded.ToArray());Warnings=$warnings}
}
