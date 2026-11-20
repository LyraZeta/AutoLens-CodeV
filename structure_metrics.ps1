# AutoLens V4 structural usability gate. Pure analysis of independently measured
# prescription/rays; this module never starts CODE V or changes a lens/file.
# A usable starting structure is not a claim that image quality or the complete
# design request has passed. Limits below are disclosed engineering policies.
function Get-AL4SValue {
    param($Object,[string]$Path,$Default=$null)
    $v=$Object
    foreach($part in $Path.Split('.')) {
        if($null -eq $v){return $Default}
        if($v -is [System.Collections.IDictionary]){if(-not $v.Contains($part)){return $Default};$v=$v[$part]}
        else{$p=$v.PSObject.Properties[$part];if($null -eq $p){return $Default};$v=$p.Value}
    }
    if($null -eq $v){return $Default};return $v
}
function Test-AL4SFinite {
    param($Value)
    if($null -eq $Value -or $Value -is [bool] -or $Value -is [Array]){return $false}
    $n=0.0
    return [double]::TryParse([Convert]::ToString($Value,[Globalization.CultureInfo]::InvariantCulture),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$n) -and -not [double]::IsNaN($n) -and -not [double]::IsInfinity($n)
}
function Get-AL4SSag {
    param([double]$Curvature,[double]$Radius)
    if([double]::IsNaN($Curvature) -or [double]::IsInfinity($Curvature) -or [double]::IsNaN($Radius) -or [double]::IsInfinity($Radius) -or $Radius -lt 0 -or [Math]::Abs($Curvature*$Radius) -ge 1){throw 'STRUCTURE_SPHERE_DOMAIN'}
    return $Curvature*$Radius*$Radius/(1+[Math]::Sqrt(1-$Curvature*$Curvature*$Radius*$Radius))
}
function Get-AL4StructureLimits {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)]$Spec,$Overrides=$null)
    $efl=Get-AL4SValue $Spec 'efl_mm'
    if(-not (Test-AL4SFinite $efl) -or [Math]::Abs([double]$efl) -le 0){throw 'STRUCTURE_INVALID_EFL'}
    $family=[string](Get-AL4SValue $Spec 'architecture_plan.family' (Get-AL4SValue $Spec 'structure.architecture' 'normal'))
    if($family -eq 'auto'){$family=if([double]$efl -lt 0 -or [bool](Get-AL4SValue $Spec 'intermediate_image_required' $false)){'relay'}else{'normal'}}
    $enabled=[bool](Get-AL4SValue $Spec 'structure.enabled' $true)
    $defaults=[ordered]@{max_surface_slope_deg=45.0;max_incidence_angle_deg=$(if($family -eq 'relay'){65.0}else{60.0});max_ray_bend_deg=$(if($family -eq 'relay'){45.0}else{35.0});max_power_concentration_ratio=0.8;max_power_cancellation_ratio=$(if($family -eq 'relay'){32.0}else{12.0});min_stop_clearance_mm=[Math]::Max(0.05,0.005*[Math]::Abs([double]$efl))}
    $result=[ordered]@{enabled=$enabled;family=$family};$sources=[ordered]@{};$assumptions=New-Object 'Collections.Generic.List[string]'
    foreach($key in $defaults.Keys){
        $v=Get-AL4SValue $Overrides $key;$source='explicit function override'
        if($null -eq $v){$v=Get-AL4SValue $Spec ('structure.limits.'+$key);$source='structure.limits'}
        if($null -eq $v){$v=Get-AL4SValue $Spec ('architecture_plan.limits.'+$key);$source='architecture_plan.limits'}
        if($null -eq $v){$v=$defaults[$key];$source='disclosed family engineering default'}
        if(-not (Test-AL4SFinite $v)){throw ('STRUCTURE_INVALID_LIMIT: '+$key)}
        $n=[double]$v
        if($n -lt 0 -or ($key -like '*_deg' -and ($n -le 0 -or $n -ge 90)) -or ($key -eq 'max_power_concentration_ratio' -and ($n -le 0 -or $n -gt 1)) -or ($key -eq 'max_power_cancellation_ratio' -and $n -lt 1)){throw ('STRUCTURE_OUT_OF_RANGE_LIMIT: '+$key)}
        $result[$key]=$n;$sources[$key]=$source
    }
    $formalSlope=Get-AL4SValue $Spec 'mechanical.effective_aperture_surface_slope_max_deg'
    if($null -ne $formalSlope){
        if(-not (Test-AL4SFinite $formalSlope) -or [double]$formalSlope -le 0 -or [double]$formalSlope -ge 90){throw 'STRUCTURE_INVALID_FORMAL_SLOPE'}
        if(-not $enabled -or [double]$formalSlope -lt $result.max_surface_slope_deg){$result.max_surface_slope_deg=[double]$formalSlope;$sources.max_surface_slope_deg='formal mechanical slope requirement'}
    }
    $fraction=if($enabled){0.98}else{0.0};$formalFraction=Get-AL4SValue $Spec 'image_quality.geometric_effective_ray_fraction_min'
    if($null -ne $formalFraction){if(-not (Test-AL4SFinite $formalFraction) -or [double]$formalFraction -lt 0 -or [double]$formalFraction -gt 1){throw 'STRUCTURE_INVALID_FORMAL_RAY_FRACTION'};$fraction=[Math]::Max($fraction,[double]$formalFraction)}
    $result.min_effective_ray_fraction=$fraction
    $result.max_image_to_exit_rms_ratio=1.0
    $result.diameter_ct_diagnostic_threshold=20.0
    $result.aperture_tolerance_mm=0.000001
    $result.min_segment_axial_advance_mm=-0.0000001
    $result.boundary_is_hard=$enabled
    $result.boundary_policy='strict: separately inverse-aimed physical STOP-edge ring must hit the specified stop coordinates and trace without other blockage; excluded from the nominal-EPD equal-area denominator'
    $result.default_physical_f_number_relative_tolerance=0.01
    $result.slope_is_hard=$enabled -or $null -ne $formalSlope
    $assumptions.Add('Family angle/power/stop-margin defaults guide engineering starting structures; they are not universal physical or manufacturing limits.')
    $assumptions.Add('With structure policy enabled, each field/wavelength must transmit >=98% of all nominal-EPD equal-area launched samples or a stricter formal fraction. A separate physical STOP-edge ring must be accurately inverse-aimed and unblocked; it is not the nominal-EPD boundary. With the policy disabled, only an explicit formal fraction is used and boundary loss is diagnostic. Relative illumination is separate.')
    $assumptions.Add('Physical aperture is independently mapped by on-axis chief and four actual STOP-edge rays at the reference wavelength. All explicit formal F-number ranges are intersected; otherwise enabled engineering screening uses nominal F-number +/-1%, not a claimed original specification tolerance.')
    $assumptions.Add('Image/last-refracting-surface centroid RMS ratio <= 1 is a broad convergence gate, not an image-quality specification.')
    $assumptions.Add('Diameter/center-thickness > 20 is diagnostic only unless a formal mechanical maximum is supplied.')
    $result.sources=[pscustomobject]$sources;$result.assumptions=$assumptions.ToArray()
    return [pscustomobject]$result
}
function Measure-AL4Structure {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)]$Spec,[Parameter(Mandatory=$true)]$Measurement,[string]$Directory='',$Limits=$null)
    $checks=New-Object 'Collections.Generic.List[object]';$warnings=New-Object 'Collections.Generic.List[string]'
    $architectureRequested=[string](Get-AL4SValue $Spec 'structure.architecture' 'auto');$architectureActual='unclassified';$stopPositionActual='unknown';$ttlRatio=$null;$backRatio=$null
    $evidence=[ordered]@{scope='axial spherical sequential refractive starting-structure usability; not final design acceptance';directory=$Directory;surfaces=@();lenses=@();air_gaps=@();stop=$null;powers=$null;rays=@();envelopes=@()}
    function Add-AL4SCheck([string]$Path,$Target,$Actual,[string]$Mode,[string]$Unit,[string]$Context,[bool]$Hard=$true,[double]$Tolerance=1e-8,[string]$ForceStatus=''){
        $status='not_evaluated';$v=$null
        if($Mode -eq 'bool'){
            if($null -ne $Actual -and $Actual -is [bool]){$status=if($Actual -eq [bool]$Target){'pass'}else{'fail'};$v=if($status -eq 'pass'){0.0}else{1.0}}
        }elseif($Mode -eq 'text'){
            if($null -ne $Actual -and $null -ne $Target){$status=if([string]$Actual -ceq [string]$Target){'pass'}else{'fail'};$v=if($status -eq 'pass'){0.0}else{1.0}}
        }elseif((Test-AL4SFinite $Actual) -and (Test-AL4SFinite $Target)){
            $a=[double]$Actual;$t=[double]$Target
            $delta=switch($Mode){'min'{$t-$a};'max'{$a-$t};'gt'{$t-$a};'lt'{$a-$t};'equal'{[Math]::Abs($a-$t)};default{throw 'STRUCTURE_INVALID_CHECK_MODE'}}
            $status=if($Mode -eq 'gt'){if($a -gt $t){'pass'}else{'fail'}}elseif($Mode -eq 'lt'){if($a -lt $t){'pass'}else{'fail'}}elseif($delta -le $Tolerance){'pass'}else{'fail'}
            $scale=if([Math]::Abs($t) -gt 1e-12){[Math]::Abs($t)}else{1.0}
            $v=if($status -eq 'pass'){0.0}else{[Math]::Max(0.0,$delta)/$scale}
        }
        if($ForceStatus){$status=$ForceStatus;if($status -eq 'not_evaluated'){$v=$null}}
        if(-not $Hard){$status='diagnostic';$v=0.0}
        $checks.Add([pscustomobject][ordered]@{path=$Path;target=$Target;actual=$Actual;unit=$Unit;status=$status;context=$Context;violation=$v;hard=$Hard})
    }
    function Finish-AL4Structure {
        $bad=@($checks.ToArray()|Where-Object{$_.hard -and $_.status -eq 'fail'})
        $unknown=@($checks.ToArray()|Where-Object{$_.hard -and $_.status -eq 'not_evaluated'})
        $status=if($bad.Count -gt 0){'invalid'}elseif($unknown.Count -gt 0){'not_evaluated'}else{'usable'}
        return [pscustomobject][ordered]@{usable=($status -eq 'usable');status=$status;architecture_requested=$architectureRequested;architecture_actual=$architectureActual;stop_position_actual=$stopPositionActual;ttl_to_efl_ratio=$ttlRatio;back_vertex_to_image_to_efl_ratio=$backRatio;violations=@($checks.ToArray()|Where-Object{$_.hard -and $_.status -in @('fail','not_evaluated')});evidence=[pscustomobject]$evidence;limits=$resolved;checks=$checks.ToArray();warnings=$warnings.ToArray()}
    }
    $resolved=$null
    try{$resolved=Get-AL4StructureLimits -Spec $Spec -Overrides $Limits}
    catch{Add-AL4SCheck 'structure.limits.valid' $true $null 'bool' '' $_.Exception.Message;return (Finish-AL4Structure)}
    $prescription=Get-AL4SValue $Measurement 'Prescription';$surfaces=@(Get-AL4SValue $prescription 'surfaces' @());$lenses=@(Get-AL4SValue $prescription 'lenses' @())
    $image=Get-AL4SValue $prescription 'image_surface';$stop=Get-AL4SValue $prescription 'stop_surface';$map=@{};$valid=$true
    if(-not (Test-AL4SFinite $image) -or [double]$image -ne [Math]::Floor([double]$image) -or [double]$image -lt 3){$valid=$false}
    foreach($s in $surfaces){
        $sn=Get-AL4SValue $s 'number'
        if(-not (Test-AL4SFinite $sn) -or [double]$sn -ne [Math]::Floor([double]$sn) -or [double]$sn -lt 1 -or $map.ContainsKey([int]$sn)){$valid=$false;continue}
        $map[[int]$sn]=$s
    }
    if($valid){if($map.Count -ne [int]$image){$valid=$false};for($s=1;$s -le [int]$image;$s++){if(-not $map.ContainsKey($s)){$valid=$false}}}
    if($lenses.Count -eq 0){$valid=$false}
    Add-AL4SCheck 'structure.prescription.complete' $true $valid 'bool' '' 'Consecutive measured surfaces and at least one material element are required.'
    if(-not $valid){return (Finish-AL4Structure)}
    $minimumElements=Get-AL4SValue $Spec 'min_elements' (Get-AL4SValue $Spec 'system.min_lens_elements')
    $maximumElements=Get-AL4SValue $Spec 'max_elements'
    $elementContext='Explicit requested topology bounds use the measured closed material segments, exactly as optical element-count acceptance. Windows and cemented materials count; same-medium dummy planes do not. These bounds remain mandatory when engineering structure preferences are disabled.'
    if($null -ne $minimumElements){Add-AL4SCheck 'structure.elements.minimum' $minimumElements $lenses.Count 'min' 'elements' $elementContext $true 0}
    if($null -ne $maximumElements){Add-AL4SCheck 'structure.elements.maximum' $maximumElements $lenses.Count 'max' 'elements' $elementContext $true 0}
    $evidence.element_count=[pscustomobject]@{actual=$lenses.Count;minimum=$minimumElements;maximum=$maximumElements;definition=$elementContext}
    $geometryVerified=Get-AL4SValue $prescription 'geometry_domain_verified'
    $geometryFeatures=@(Get-AL4SValue $prescription 'unsupported_geometry_features' @())
    $evidence.geometry_domain=[pscustomobject]@{verified=$geometryVerified;unsupported_features=$geometryFeatures;scope='axial sequential spherical refraction, circular clear apertures, no decenter/tilt/reflection, flat common image'}
    Add-AL4SCheck 'structure.prescription.geometry_domain_verified' $true $geometryVerified 'bool' '' 'The independently exported native prescription must verify the supported geometry domain before coaxial sag, pupil or power formulas are used.'
    Add-AL4SCheck 'structure.prescription.unsupported_geometry_features' 0 $geometryFeatures.Count 'equal' 'count' 'Decenter, tilt, reflection, noncircular apertures and other unsupported geometry cannot be certified by this axial analyzer.' $true 0
    if($geometryVerified -isnot [bool] -or -not $geometryVerified -or $geometryFeatures.Count -gt 0){return (Finish-AL4Structure)}
    $image=[int]$image;$fieldCount=@(Get-AL4SValue $Spec 'fields_deg' @()).Count;$waveCount=@(Get-AL4SValue $Spec 'wavelengths_nm' @()).Count
    $ref=Get-AL4SValue $Spec 'reference_index' 1
    if(-not (Test-AL4SFinite $ref) -or [int]$ref -lt 1 -or [int]$ref -gt $waveCount){Add-AL4SCheck 'structure.reference_index' $true $false 'bool' '' 'Reference index must identify an actual requested wavelength.';return (Finish-AL4Structure)}
    $ref=[int]$ref;$boundary=@{};$lensEvidence=New-Object 'Collections.Generic.List[object]';$surfaceEvidence=New-Object 'Collections.Generic.List[object]';$gapEvidence=New-Object 'Collections.Generic.List[object]';$powerRows=New-Object 'Collections.Generic.List[object]'
    $domain=@{};$previousBack=0;$orderValid=$true
    foreach($lens in $lenses){
        $f=Get-AL4SValue $lens 'front_surface';$b=Get-AL4SValue $lens 'back_surface'
        if(-not (Test-AL4SFinite $f) -or -not (Test-AL4SFinite $b) -or [double]$f -ne [Math]::Floor([double]$f) -or [double]$b -ne [Math]::Floor([double]$b) -or [int]$f -lt 1 -or [int]$b -le [int]$f -or [int]$b -ge $image -or [int]$f -lt $previousBack -or -not $map.ContainsKey([int]$f) -or -not $map.ContainsKey([int]$b)){$orderValid=$false;continue}
        $boundary[[int]$f]=$true;$boundary[[int]$b]=$true;$previousBack=[int]$b
    }
    Add-AL4SCheck 'structure.lens_topology' $true $orderValid 'bool' '' 'Material elements must have ordered front/back surfaces; cemented shared boundaries are allowed.'
    if(-not $orderValid){return (Finish-AL4Structure)}
    foreach($s in $surfaces){
        $sn=[int]$s.number;$cy=Get-AL4SValue $s 'curvature_y_per_mm';$r=Get-AL4SValue $s 'clear_radius_mm';$z=Get-AL4SValue $s 'z_vertex_mm'
        $ok=([bool](Get-AL4SValue $s 'is_spherical' $false)) -and (Test-AL4SFinite $cy) -and (Test-AL4SFinite $z)
        $sag=$null;$slope=$null
        if($sn -lt $image){$ok=$ok -and (Test-AL4SFinite $r) -and [double]$r -gt 0;if($ok){try{$sag=Get-AL4SSag ([double]$cy) ([double]$r);$slope=[Math]::Asin([Math]::Abs([double]$cy*[double]$r))*180/[Math]::PI}catch{$ok=$false}}}
        else{$ok=$ok -and [Math]::Abs([double]$cy) -le 1e-12}
        $domain[$sn]=$ok
        Add-AL4SCheck "structure.surface[$sn].spherical_domain" $true $ok 'bool' '' 'Real spherical sag over the measured clear aperture; the common image plane is flat.'
        if($boundary.ContainsKey($sn)){Add-AL4SCheck "structure.surface[$sn].slope_deg" $resolved.max_surface_slope_deg $slope 'max' 'deg' 'asin(abs(curvature*clear_radius)); family engineering limit unless a formal mechanical limit is stricter.' $resolved.slope_is_hard}
        $surfaceEvidence.Add([pscustomobject]@{surface=$sn;clear_radius_mm=$r;sag_at_clear_radius_mm=$sag;slope_deg=$slope;domain_valid=$ok})
    }
    $edgeMin=Get-AL4SValue $Spec 'mechanical.element_full_aperture_thickness_min_mm' 0.0
    $diameterMax=Get-AL4SValue $Spec 'mechanical.effective_diameter_to_center_thickness_ratio_max'
    $i=0
    foreach($lens in $lenses){
        $i++;$f=[int]$lens.front_surface;$b=[int]$lens.back_surface;$front=$map[$f];$back=$map[$b]
        $ct=$null;$r=$null;$edge=$null;$minimum=$null;$maximum=$null;$diameterRatio=$null;$power=$null
        if($domain[$f] -and $domain[$b]){
            $ct=[double]$back.z_vertex_mm-[double]$front.z_vertex_mm;$r=[Math]::Min([double]$front.clear_radius_mm,[double]$back.clear_radius_mm)
            $edge=$ct+(Get-AL4SSag ([double]$back.curvature_y_per_mm) $r)-(Get-AL4SSag ([double]$front.curvature_y_per_mm) $r)
            $minimum=[Math]::Min($ct,$edge);$maximum=[Math]::Max($ct,$edge)
            if($ct -gt 0){$diameterRatio=2*[Math]::Max([double]$front.clear_radius_mm,[double]$back.clear_radius_mm)/$ct}
        }
        Add-AL4SCheck "structure.lens[$i].positive_center_thickness" $true $(if(Test-AL4SFinite $ct){[bool]($ct -gt 0)}else{$null}) 'bool' '' 'A material element must have positive axial thickness.'
        Add-AL4SCheck "structure.lens[$i].positive_full_aperture_thickness" $true $(if(Test-AL4SFinite $minimum){[bool]($minimum -gt 0)}else{$null}) 'bool' '' 'Center and edge are exact thickness extrema for coaxial spheres on their common clear aperture.'
        Add-AL4SCheck "structure.lens[$i].minimum_thickness_mm" $edgeMin $minimum 'min' 'mm' 'Formal minimum, if supplied; otherwise nonintersection is independently required.'
        if($null -ne $diameterMax){Add-AL4SCheck "structure.lens[$i].diameter_ct_ratio" $diameterMax $diameterRatio 'max' '' 'Explicit mechanical maximum.'}
        else{Add-AL4SCheck "structure.lens[$i].diameter_ct_diagnostic" $resolved.diameter_ct_diagnostic_threshold $diameterRatio 'max' '' 'Screening diagnostic only: thin negative lenses can remain mechanically sound because of thick edges.' $false}
        $indices=@(Get-AL4SValue $front 'indices_after' @());$n=$null
        if($indices.Count -ge $ref -and (Test-AL4SFinite $indices[$ref-1]) -and [double]$indices[$ref-1] -gt 0 -and (Test-AL4SFinite $ct) -and $domain[$f] -and $domain[$b]){
            $n=[double]$indices[$ref-1];$cf=[double]$front.curvature_y_per_mm;$cb=[double]$back.curvature_y_per_mm
            $power=($n-1)*($cf-$cb)+($ct/$n)*($n-1)*($n-1)*$cf*$cb
        }
        $powerRows.Add([pscustomobject]@{lens=$i;material=$lens.material;reference_index=$n;isolated_air_thick_lens_power_per_mm=$power;front_surface=$f;back_surface=$b})
        $lensEvidence.Add([pscustomobject]@{lens=$i;front_surface=$f;back_surface=$b;center_thickness_mm=$ct;common_clear_radius_mm=$r;edge_thickness_mm=$edge;minimum_thickness_mm=$minimum;maximum_thickness_mm=$maximum;diameter_to_center_thickness_ratio=$diameterRatio;isolated_air_thick_lens_power_per_mm=$power})
    }
    for($i=0;$i -lt $lenses.Count-1;$i++){
        $f=[int]$lenses[$i].back_surface;$b=[int]$lenses[$i+1].front_surface;if($f -eq $b){continue}
        $minimum=$null;$center=$null;$edge=$null;$r=$null
        if($domain[$f] -and $domain[$b]){$r=[Math]::Min([double]$map[$f].clear_radius_mm,[double]$map[$b].clear_radius_mm);$center=[double]$map[$b].z_vertex_mm-[double]$map[$f].z_vertex_mm;$edge=$center+(Get-AL4SSag $map[$b].curvature_y_per_mm $r)-(Get-AL4SSag $map[$f].curvature_y_per_mm $r);$minimum=[Math]::Min($center,$edge)}
        $requested=Get-AL4SValue $Spec 'mechanical.adjacent_lens_full_aperture_air_clearance_min_mm' 0.0
        Add-AL4SCheck "structure.air_gap[$($i+1)].minimum_clearance_mm" $requested $minimum 'min' 'mm' 'Common clear-aperture spherical profiles; intervening dummy/stop planes do not hide overlap.'
        $gapEvidence.Add([pscustomobject]@{before_surface=$f;after_surface=$b;radius_mm=$r;center_gap_mm=$center;edge_gap_mm=$edge;minimum_clearance_mm=$minimum})
    }
    $evidence.surfaces=$surfaceEvidence.ToArray();$evidence.lenses=$lensEvidence.ToArray();$evidence.air_gaps=$gapEvidence.ToArray()
    # Ordinary stops need the same physical treatment as cold stops. An AIR
    # material tag at the vertex does not prevent a curved face entering the plane.
    $stopValid=(Test-AL4SFinite $stop) -and [double]$stop -eq [Math]::Floor([double]$stop) -and [int]$stop -ge 1 -and [int]$stop -lt $image -and $map.ContainsKey([int]$stop)
    Add-AL4SCheck 'structure.stop.present' $true $stopValid 'bool' '' 'The stop must be an actual modeled surface before the common image plane.'
    if($stopValid){
        $stop=[int]$stop;$sr=$map[$stop];$independent=$true
        foreach($lens in $lenses){if($stop -ge [int]$lens.front_surface -and $stop -le [int]$lens.back_surface){$independent=$false}}
        $plane=$null;if($domain[$stop]){$plane=[bool]([Math]::Abs([double]$sr.curvature_y_per_mm) -le 1e-12)}
        $beforeIndices=@(if($stop -gt 1){Get-AL4SValue $map[$stop-1] 'indices_after' @()}else{Get-AL4SValue $prescription 'object_indices' @()})
        $afterIndices=@(Get-AL4SValue $sr 'indices_after' @());$air=$null
        if($beforeIndices.Count -eq $waveCount -and $afterIndices.Count -eq $waveCount -and $waveCount -gt 0){
            $air=$true;foreach($n in (@($beforeIndices)+@($afterIndices))){if(-not (Test-AL4SFinite $n)){$air=$null;break};if([Math]::Abs([double]$n-1.0) -gt 0.01){$air=$false}}
            if([bool](Get-AL4SValue $sr 'is_glass_after' $false)){$air=$false}
            if($stop -gt 1 -and [bool](Get-AL4SValue $map[$stop-1] 'is_glass_after' $false)){$air=$false}
        }
        $supported=$independent -and $plane -eq $true -and $air -eq $true
        $stopStatus=if($supported){''}else{'not_evaluated'}
        $realizationContext='This backend verifies a dedicated mechanical stop plane in air. CODE V may legally assign STOP to a refracting face to represent edge limiting; absent a verified mounting realization, that case is unsupported rather than a claimed physical overlap.'
        Add-AL4SCheck 'structure.stop.independent_air_plane' $true $independent 'bool' '' $realizationContext $true 0 $stopStatus
        Add-AL4SCheck 'structure.stop.plane' $true $plane 'bool' '' $realizationContext $true 0 $stopStatus
        Add-AL4SCheck 'structure.stop.air_on_both_sides' $true $air 'bool' '' ($realizationContext+' Measured absolute indices are checked at every wavelength.') $true 0 $stopStatus
        $margin=if($resolved.enabled){$resolved.min_stop_clearance_mm}else{0.0}
        $prev=@($lenses|Where-Object{[int]$_.back_surface -lt $stop}|Sort-Object back_surface|Select-Object -Last 1)
        $next=@($lenses|Where-Object{[int]$_.front_surface -gt $stop}|Sort-Object front_surface|Select-Object -First 1)
        $beforeClear=$null;$afterClear=$null;$previousSurface=$null;$nextSurface=$null;$beforeMargin=$margin;$afterMargin=$margin
        if($supported -and $prev.Count -eq 1){
            $previousSurface=[int]$prev[0].back_surface
            if($domain[$previousSurface] -and $domain[$stop]){$p=$map[$previousSurface];$beforeClear=[double]$sr.z_vertex_mm-[double]$p.z_vertex_mm-[Math]::Max(0.0,(Get-AL4SSag $p.curvature_y_per_mm $p.clear_radius_mm))}
            $coldMin=Get-AL4SValue $Spec 'cold_stop.last_powered_surface_to_stop_clearance_min_mm'
            if($null -ne $coldMin -and (Test-AL4SFinite $coldMin) -and $stop -gt [int]$lenses[-1].back_surface){$beforeMargin=[Math]::Max($beforeMargin,[double]$coldMin)}
            Add-AL4SCheck 'structure.stop.object_side_clearance_mm' $beforeMargin $beforeClear 'min' 'mm' 'Stop plane minus the most imageward point of the neighboring complete clear-aperture glass profile. Cold-stop minimum is applied only on the powered-optics side.'
        }
        if($supported -and $next.Count -eq 1){
            $nextSurface=[int]$next[0].front_surface
            if($domain[$nextSurface] -and $domain[$stop]){$p=$map[$nextSurface];$afterClear=[double]$p.z_vertex_mm-[double]$sr.z_vertex_mm+[Math]::Min(0.0,(Get-AL4SSag $p.curvature_y_per_mm $p.clear_radius_mm))}
            Add-AL4SCheck 'structure.stop.image_side_clearance_mm' $afterMargin $afterClear 'min' 'mm' 'Most objectward point of the next complete clear-aperture glass profile minus the stop plane.'
        }elseif($supported){
            $imageZ=Get-AL4SValue $prescription 'image_z_mm';if((Test-AL4SFinite $imageZ) -and (Test-AL4SFinite $sr.z_vertex_mm)){$afterClear=[double]$imageZ-[double]$sr.z_vertex_mm}
            Add-AL4SCheck 'structure.stop.image_plane_clearance_mm' $margin $afterClear 'min' 'mm' 'Image-side ordinary margin only; a cold-stop optics-side clearance is not duplicated onto this side.'
        }
        $evidence.stop=[pscustomobject]@{surface=$stop;realization_status=$(if($supported){'independent_air_plane'}else{'unsupported_stop_realization'});independent=$independent;air_on_both_sides=$air;indices_before=$beforeIndices;indices_after=$afterIndices;previous_glass_surface=$previousSurface;next_glass_surface=$nextSurface;object_side_clearance_mm=$beforeClear;image_side_clearance_mm=$afterClear;object_side_minimum_mm=$beforeMargin;image_side_minimum_mm=$afterMargin;radius_convention='each neighboring glass face complete measured clear aperture; mount envelope is not modeled'}
    }
    $powerValid=(@($powerRows|Where-Object{-not (Test-AL4SFinite $_.isolated_air_thick_lens_power_per_mm)}).Count -eq 0);$sumAbs=0.0;$maxAbs=0.0;$concentration=$null;$cancellation=$null
    if($powerValid){foreach($p in $powerRows){$a=[Math]::Abs([double]$p.isolated_air_thick_lens_power_per_mm);$sumAbs+=$a;$maxAbs=[Math]::Max($maxAbs,$a)};if($sumAbs -gt 1e-15){$concentration=$maxAbs/$sumAbs}}
    $actualEfl=Get-AL4SValue $Measurement 'Metrics.first_order.efl_mm'
    if($null -ne $concentration -and (Test-AL4SFinite $actualEfl) -and [Math]::Abs([double]$actualEfl) -gt 1e-12){$cancellation=$sumAbs*[Math]::Abs([double]$actualEfl)}
    $powerDefinition='For each material element isolated in air: Phi=(n-1)*(c_front-c_back)+t*(n-1)^2*c_front*c_back/n, using the measured reference index. These isolated powers do not add to system power, particularly for cemented elements and separated groups.'
    Add-AL4SCheck 'structure.power.concentration_ratio' $resolved.max_power_concentration_ratio $concentration 'max' '' ($powerDefinition+' Concentration=max(abs(Phi))/sum(abs(Phi)); family policy.') $resolved.enabled
    Add-AL4SCheck 'structure.power.cancellation_ratio' $resolved.max_power_cancellation_ratio $cancellation 'max' '' ($powerDefinition+' Diagnostic cancellation proxy=sum(abs(Phi))*abs(measured system EFL); family policy, not a literal additive power balance.') $resolved.enabled
    $evidence.powers=[pscustomobject]@{definition=$powerDefinition;elements=$powerRows.ToArray();sum_absolute_power_per_mm=$sumAbs;concentration_ratio=$concentration;cancellation_ratio=$cancellation;actual_efl_mm=$actualEfl}
    $stopSlot=$null
    if($stopValid){
        $beforeCount=@($lenses|Where-Object{[int]$_.back_surface -lt $stop}).Count;$afterCount=@($lenses|Where-Object{[int]$_.front_surface -gt $stop}).Count
        if($beforeCount+$afterCount -eq $lenses.Count){$stopSlot=$beforeCount-1;$stopPositionActual=if($beforeCount -eq 0){'front'}elseif($afterCount -eq 0){'rear'}else{'internal'}}else{$stopPositionActual='on_or_inside_element'}
    }
    $requestedPosition=[string](Get-AL4SValue $Spec 'structure.stop_position' 'auto')
    if($requestedPosition -ne 'auto'){Add-AL4SCheck 'structure.architecture.requested_stop_position' $requestedPosition $stopPositionActual 'text' '' 'An explicitly requested stop position is retained even when discretionary family defaults are disabled.'}
    $active=Get-AL4SValue $Spec 'active_architecture';$pattern=@(Get-AL4SValue $active 'power_pattern' @());$observed=@();$epsilon=1e-6/[Math]::Abs([double](Get-AL4SValue $Spec 'efl_mm'))
    $imageZ=Get-AL4SValue $prescription 'image_z_mm';$ttl=$null;$backDistance=$null
    if((Test-AL4SFinite $imageZ) -and (Test-AL4SFinite $actualEfl) -and [Math]::Abs([double]$actualEfl) -gt 1e-12){
        $firstZ=Get-AL4SValue $map[[int]$lenses[0].front_surface] 'z_vertex_mm';$lastZ=Get-AL4SValue $map[[int]$lenses[-1].back_surface] 'z_vertex_mm'
        if((Test-AL4SFinite $firstZ) -and (Test-AL4SFinite $lastZ)){$ttl=[double]$imageZ-[double]$firstZ;$backDistance=[double]$imageZ-[double]$lastZ;$ttlRatio=$ttl/[Math]::Abs([double]$actualEfl);$backRatio=$backDistance/[Math]::Abs([double]$actualEfl)}
    }
    $backDefinition='Physical last refracting vertex to the actual common nominal image plane, divided by abs(measured signed EFL). This is not a separately computed paraxial BFL.'
    if($architectureRequested -eq 'telephoto'){Add-AL4SCheck 'structure.architecture.telephoto_ttl_to_efl' 1.0 $ttlRatio 'lt' '' 'Explicit telephoto request: first-refracting-vertex to actual image distance / abs(actual EFL) must be strictly below one. Front stop distance is excluded.' $true 0}
    if($architectureRequested -eq 'retrofocus'){Add-AL4SCheck 'structure.architecture.retrofocus_back_distance_to_efl' 1.0 $backRatio 'gt' '' ('Explicit retrofocus request requires a strictly greater-than-one back distance ratio. '+$backDefinition) $true 0}
    foreach($p in $powerRows){$pv=$p.isolated_air_thick_lens_power_per_mm;$observed+=,$(if(-not (Test-AL4SFinite $pv)){'?'}elseif([double]$pv -gt $epsilon){'+'}elseif([double]$pv -lt -$epsilon){'-'}else{'0'})}
    $templateMatched=$null
    if($null -ne $active){
        $patternValid=$pattern.Count -eq $lenses.Count -and @($pattern|Where-Object{$_ -notin @('+','-','0')}).Count -eq 0
        Add-AL4SCheck 'structure.architecture.template_pattern_defined' $true $patternValid 'bool' '' 'Only the actual generated template is enforced. A native seed is never forced into the first planned candidate family.' $resolved.enabled 0 $(if($patternValid){''}else{'not_evaluated'})
        if($patternValid){
            for($i=0;$i -lt $pattern.Count;$i++){
                $pv=$powerRows[$i].isolated_air_thick_lens_power_per_mm;$context='Retain the actual generated family element sign using measured isolated-air thick-element power; sign margin=1e-6/abs(requested EFL).'
                if($pattern[$i] -eq '+'){Add-AL4SCheck "structure.architecture.element[$($i+1)].power_sign" $epsilon $pv 'min' '1/mm' $context $resolved.enabled 1e-14}
                elseif($pattern[$i] -eq '-'){Add-AL4SCheck "structure.architecture.element[$($i+1)].power_sign" (-$epsilon) $pv 'max' '1/mm' $context $resolved.enabled 1e-14}
                else{Add-AL4SCheck "structure.architecture.element[$($i+1)].power_sign" $epsilon $(if(Test-AL4SFinite $pv){[Math]::Abs([double]$pv)}else{$null}) 'max' '1/mm' $context $resolved.enabled 1e-14}
            }
        }
        $targetSlot=Get-AL4SValue $active 'stop_gap_index';$targetPosition=Get-AL4SValue $active 'stop_position'
        Add-AL4SCheck 'structure.architecture.template_stop_gap_index' $targetSlot $stopSlot 'equal' 'zero-based element slot' '-1 is before the first element; n-1 is after the final element. This is the actual generated topology, not an inferred mount.' $resolved.enabled 0
        Add-AL4SCheck 'structure.architecture.template_stop_position' $targetPosition $stopPositionActual 'text' '' 'Retain the actual selected generated template stop topology.' $resolved.enabled
        $templateMatched=$patternValid -and ($pattern -join ',') -ceq ($observed -join ',') -and (Test-AL4SFinite $targetSlot) -and $null -ne $stopSlot -and [double]$targetSlot -eq $stopSlot -and [string]$targetPosition -ceq $stopPositionActual
        if($architectureRequested -eq 'telephoto' -and (-not (Test-AL4SFinite $ttlRatio) -or [double]$ttlRatio -ge 1)){$templateMatched=$false}
        if($architectureRequested -eq 'retrofocus' -and (-not (Test-AL4SFinite $backRatio) -or [double]$backRatio -le 1)){$templateMatched=$false}
        $constructionLabel=[string](Get-AL4SValue $active 'construction_label' (Get-AL4SValue $active 'family' 'unclassified'))
        if($architectureRequested -eq 'auto' -and $constructionLabel -eq 'retrofocus'){$constructionLabel='negative_front_wide_angle'}
        if($architectureRequested -eq 'auto' -and $constructionLabel -eq 'telephoto'){$constructionLabel='telephoto_template'}
        $architectureActual=if($templateMatched){$constructionLabel}else{'template_not_retained'}
    }
    $evidence.architecture=[pscustomobject]@{requested=$architectureRequested;actual=$architectureActual;classification=$(if($null -eq $active){'diagnostic_only: no active generated template'}else{'actual generated construction compared with measured isolated element signs and stop slot; auto family names do not certify telephoto/long-back-focus geometry'});template_family=Get-AL4SValue $active 'family';construction_label=Get-AL4SValue $active 'construction_label' $architectureActual;strict_family_geometry=($architectureRequested -in @('telephoto','retrofocus'));template_strict_family_geometry=Get-AL4SValue $active 'strict_family_geometry';family_ratio_requirements=Get-AL4SValue $active 'family_ratio_requirements';requested_pattern=$pattern;observed_isolated_power_pattern=$observed;power_sign_margin_per_mm=$epsilon;template_matched=$templateMatched;stop_position_actual=$stopPositionActual;stop_gap_index_actual=$stopSlot;first_refracting_vertex_to_image_mm=$ttl;last_refracting_vertex_to_image_mm=$backDistance;ttl_to_efl_ratio=$ttlRatio;back_vertex_to_image_to_efl_ratio=$backRatio;bfl_to_efl_ratio=$backRatio;bfl_ratio_definition=$backDefinition;measured_short_total_length=$(if(Test-AL4SFinite $ttlRatio){$ttlRatio -lt 1}else{$null});measured_long_back_distance=$(if(Test-AL4SFinite $backRatio){$backRatio -gt 1}else{$null})}
    if(-not $stopValid -or -not $supported){return (Finish-AL4Structure)}
    # Batch RAYRSI evidence is separate from image-quality calculations. A valid
    # mathematical ray with BLS != 0 is blocked and never a transmitted sample.
    $rayData=Get-AL4SValue $Measurement 'Metrics.structure_rays';$rayRows=@(Get-AL4SValue $rayData 'rows' @());$envelopes=@(Get-AL4SValue $rayData 'surfaces' @())
    if($null -eq $rayData){Add-AL4SCheck 'structure.rays.complete' $true $null 'bool' '' 'Independent structural ray evidence is absent; prescription geometry alone cannot establish usable propagation.';return (Finish-AL4Structure)}
    $complete=[bool](Get-AL4SValue $rayData 'complete' $false)
    Add-AL4SCheck 'structure.rays.complete' $true $complete 'bool' '' 'Independent batch must finish with all field/wavelength/sample/envelope records and aperture checking enabled.' $true 0 $(if($complete){''}else{'not_evaluated'})
    $apertureMode=Get-AL4SValue $rayData 'aperture_check_mode'
    Add-AL4SCheck 'structure.rays.aperture_check_enabled' 1 $apertureMode 'equal' '' 'CODE V CA=1 is required; RER alone does not detect clipping.' $true 0 $(if($apertureMode -eq 1){''}else{'not_evaluated'})
    $boundaryReference=Get-AL4SValue $rayData 'sampling.boundary_reference'
    $physicalBoundary=$boundaryReference -ceq 'physical_stop'
    $stopRadius=Get-AL4SValue $map[$stop] 'clear_radius_mm';$stopHitTolerance=$null
    if((Test-AL4SFinite $stopRadius) -and [double]$stopRadius -gt 0){$stopHitTolerance=[Math]::Max(1e-6,1e-6*[double]$stopRadius)}
    Add-AL4SCheck 'structure.rays.boundary_reference' 'physical_stop' $boundaryReference 'text' '' 'A nominal EPD ring is not evidence for a physical iris edge when pupil aberration is present.' $resolved.boundary_is_hard 0 $(if($physicalBoundary){''}else{'not_evaluated'})
    Add-AL4SCheck 'structure.rays.boundary_stop_surface' $stop (Get-AL4SValue $rayData 'sampling.boundary_stop_surface') 'equal' 'surface' 'Inverse aiming must use this prescription actual STOP.' $resolved.boundary_is_hard 0
    Add-AL4SCheck 'structure.rays.boundary_stop_radius_mm' $stopRadius (Get-AL4SValue $rayData 'sampling.boundary_stop_radius_mm') 'equal' 'mm' 'The physical-edge test must use the same clear radius as the measured prescription.' $resolved.boundary_is_hard $resolved.aperture_tolerance_mm
    Add-AL4SCheck 'structure.rays.boundary_radius_fraction' (1-1e-7) (Get-AL4SValue $rayData 'sampling.boundary_radius_fraction') 'equal' '' 'Only the disclosed numerical edge inset is allowed; shrinking the pupil would change the tested aperture.' $resolved.boundary_is_hard 1e-10
    Add-AL4SCheck 'structure.rays.boundary_hit_tolerance_mm' $stopHitTolerance (Get-AL4SValue $rayData 'sampling.boundary_stop_hit_tolerance_mm') 'max' 'mm' 'Inverse-aim residual tolerance is at most max(1e-6 mm,1e-6*STOP radius).' $resolved.boundary_is_hard 1e-12
    # Independent physical iris mapping. Do not infer physical aperture from EPD
    # or trust the reported min/max without checking the raw cardinal rays.
    $physical=Get-AL4SValue $rayData 'physical_aperture';$physicalRows=@(Get-AL4SValue $physical 'rows' @());$physicalMap=@{};$physicalCoverage=$physicalRows.Count -eq 5
    $directions=@('chief','+X','-X','+Y','-Y')
    foreach($p in $physicalRows){$direction=[string](Get-AL4SValue $p 'direction');if($directions -cnotcontains $direction -or $physicalMap.ContainsKey($direction)){$physicalCoverage=$false}else{$physicalMap[$direction]=$p}}
    if($physicalMap.Count -ne 5){$physicalCoverage=$false}
    Add-AL4SCheck 'structure.aperture.complete' $true (Get-AL4SValue $physical 'complete') 'bool' '' 'A separately completed on-axis physical iris measurement is required; nominal EPD alone does not establish it.'
    Add-AL4SCheck 'structure.aperture.cardinal_coverage' $true $physicalCoverage 'bool' '' 'Exactly one chief, +X, -X, +Y and -Y ray is required.' $true 0 $(if($physicalCoverage){''}else{'not_evaluated'})
    Add-AL4SCheck 'structure.aperture.reference_wavelength' $ref (Get-AL4SValue $physical 'reference_wavelength_index') 'equal' 'wavelength index' 'The on-axis effective entrance diameter is reported at the requested reference wavelength.' $true 0
    Add-AL4SCheck 'structure.aperture.boundary_radius_fraction' (1-1e-7) (Get-AL4SValue $physical 'boundary_radius_fraction') 'equal' '' 'Same numerical edge inset as the physical boundary-ring measurement.' $true 1e-10
    Add-AL4SCheck 'structure.aperture.stop_hit_tolerance_mm' $stopHitTolerance (Get-AL4SValue $physical 'stop_hit_tolerance_mm') 'max' 'mm' 'The declared inverse-aim tolerance cannot be looser than the scale-aware structural tolerance.' $true 1e-12
    $physicalRadii=New-Object 'Collections.Generic.List[double]';$physicalRowsValid=$physicalCoverage;$physicalMissing=$false;$maxResidual=$null;$coordinateValid=$physicalCoverage
    foreach($direction in $directions){
        if(-not $physicalMap.ContainsKey($direction)){continue};$p=$physicalMap[$direction]
        foreach($name in @('ret','rer','bls','stop_target_x_mm','stop_target_y_mm','stop_actual_x_mm','stop_actual_y_mm','stop_hit_residual_mm','first_surface_x_mm','first_surface_y_mm')){if(-not (Test-AL4SFinite (Get-AL4SValue $p $name))){$physicalMissing=$true;$physicalRowsValid=$false;$coordinateValid=$false}}
        if($physicalMissing){continue}
        if([double]$p.ret -ne 0 -or [double]$p.rer -ne 0 -or [double]$p.bls -ne 0){$physicalRowsValid=$false}
        $res=[Math]::Sqrt([Math]::Pow([double]$p.stop_actual_x_mm-[double]$p.stop_target_x_mm,2)+[Math]::Pow([double]$p.stop_actual_y_mm-[double]$p.stop_target_y_mm,2));if($null -eq $maxResidual -or $res -gt $maxResidual){$maxResidual=$res}
        if([Math]::Abs($res-[double]$p.stop_hit_residual_mm) -gt 1e-9 -or [double]$p.stop_hit_residual_mm -lt 0){$coordinateValid=$false}
        $tx=0.0;$ty=0.0;$targetRadius=[double]$stopRadius*(1-1e-7)
        switch -CaseSensitive ($direction){'+X'{$tx=$targetRadius};'-X'{$tx=-$targetRadius};'+Y'{$ty=$targetRadius};'-Y'{$ty=-$targetRadius}}
        if([Math]::Abs([double]$p.stop_target_x_mm-$tx) -gt $resolved.aperture_tolerance_mm -or [Math]::Abs([double]$p.stop_target_y_mm-$ty) -gt $resolved.aperture_tolerance_mm){$coordinateValid=$false}
        if($direction -cne 'chief' -and $physicalMap.ContainsKey('chief')){
            $chief=$physicalMap['chief'];$rad=[Math]::Sqrt([Math]::Pow([double]$p.first_surface_x_mm-[double]$chief.first_surface_x_mm,2)+[Math]::Pow([double]$p.first_surface_y_mm-[double]$chief.first_surface_y_mm,2))
            if($rad -le 0 -or -not (Test-AL4SFinite (Get-AL4SValue $p 'entrance_radius_mm')) -or [Math]::Abs($rad-[double]$p.entrance_radius_mm) -gt [Math]::Max(1e-9,1e-7*$rad)){$coordinateValid=$false}else{$physicalRadii.Add($rad)}
        }
    }
    Add-AL4SCheck 'structure.aperture.rays_unblocked' $true $(if($physicalMissing){$null}else{$physicalRowsValid}) 'bool' '' 'Each physical aperture ray must have ret=RER=BLS=0. Any other limiting surface invalidates this claimed physical opening.'
    Add-AL4SCheck 'structure.aperture.coordinates_consistent' $true $coordinateValid 'bool' '' 'Actual STOP targets, hit residuals and chief-referenced entrance radii are recomputed from the recorded rays.' $true 0 $(if($physicalMissing -or -not $physicalCoverage){'not_evaluated'}else{''})
    Add-AL4SCheck 'structure.aperture.maximum_stop_hit_residual_mm' $stopHitTolerance $maxResidual 'max' 'mm' 'Maximum recomputed inverse-aim residual over chief and all four physical STOP edges.' $true 1e-12
    $dMin=$null;$dMax=$null;$fMin=$null;$fMax=$null
    if($physicalRadii.Count -eq 4 -and $coordinateValid -and (Test-AL4SFinite $actualEfl) -and [Math]::Abs([double]$actualEfl) -gt 0){$dMin=2*($physicalRadii|Measure-Object -Minimum).Minimum;$dMax=2*($physicalRadii|Measure-Object -Maximum).Maximum;$fMin=[Math]::Abs([double]$actualEfl)/$dMax;$fMax=[Math]::Abs([double]$actualEfl)/$dMin}
    Add-AL4SCheck 'structure.aperture.diameter_symmetry_mm' $(if(Test-AL4SFinite $dMax){[Math]::Max(1e-6,1e-5*$dMax)}else{$null}) $(if(Test-AL4SFinite $dMin){$dMax-$dMin}else{$null}) 'max' 'mm' 'Four cardinal entrance radii must agree for the supported axial circular system.' $true 1e-12
    foreach($pair in @(@('entrance_diameter_min_mm',$dMin),@('entrance_diameter_max_mm',$dMax),@('physical_f_number_min',$fMin),@('physical_f_number_max',$fMax))){$tol=if(Test-AL4SFinite $pair[1]){[Math]::Max(1e-9,1e-7*[Math]::Abs([double]$pair[1]))}else{0.0};Add-AL4SCheck ('structure.aperture.reported_'+$pair[0]) $pair[1] (Get-AL4SValue $physical $pair[0]) 'equal' '' 'Reported interval must agree with the four recorded physical edges and actual signed EFL magnitude.' $true $tol}
    $fLo=$null;$fHi=$null;$formalFRange=$false;$rangeValid=$true;$rangeConflict=$false;$rangeSources=New-Object 'Collections.Generic.List[string]'
    foreach($rangePath in @('first_order.competition_f_number_range','first_order.f_number_range')){
        $range=Get-AL4SValue $Spec $rangePath;$lo=Get-AL4SValue $range 'min';$hi=Get-AL4SValue $range 'max'
        if($null -eq $lo -and $null -eq $hi){continue}
        $formalFRange=$true;$rangeSources.Add($rangePath)
        if($null -ne $lo){if(-not (Test-AL4SFinite $lo) -or [double]$lo -le 0){$rangeValid=$false}else{if($null -eq $fLo){$fLo=[double]$lo}else{$fLo=[Math]::Max($fLo,[double]$lo)}}}
        if($null -ne $hi){if(-not (Test-AL4SFinite $hi) -or [double]$hi -le 0){$rangeValid=$false}else{if($null -eq $fHi){$fHi=[double]$hi}else{$fHi=[Math]::Min($fHi,[double]$hi)}}}
    }
    $fHard=$formalFRange -or $resolved.enabled;$nominalF=Get-AL4SValue $Spec 'f_number'
    if($formalFRange){$rangeSource='intersection of explicit ranges: '+($rangeSources.ToArray() -join ' & ');if($rangeValid -and $null -ne $fLo -and $null -ne $fHi -and $fLo -gt $fHi){$rangeValid=$false;$rangeConflict=$true;$rangeSource+='; EMPTY INTERSECTION'}}
    else{$rangeSource='disclosed engineering default: nominal F-number +/-1%';if((Test-AL4SFinite $nominalF) -and [double]$nominalF -gt 0){$fLo=[double]$nominalF*(1-$resolved.default_physical_f_number_relative_tolerance);$fHi=[double]$nominalF*(1+$resolved.default_physical_f_number_relative_tolerance)}else{$rangeValid=$false}}
    Add-AL4SCheck 'structure.aperture.f_number_range_valid' $true $rangeValid 'bool' '' $rangeSource $fHard 0 $(if($rangeValid -or $rangeConflict){''}else{'not_evaluated'})
    if($null -ne $fLo){Add-AL4SCheck 'structure.aperture.physical_f_number_min' $fLo $fMin 'min' 'F-number' ($rangeSource+'; minimum F uses the maximum measured entrance diameter.') $fHard 1e-8}
    if($null -ne $fHi){Add-AL4SCheck 'structure.aperture.physical_f_number_max' $fHi $fMax 'max' 'F-number' ($rangeSource+'; maximum F uses the minimum measured entrance diameter.') $fHard 1e-8}
    $evidence.physical_aperture=[pscustomobject]@{measurement=$physical;entrance_diameter_min_mm=$dMin;entrance_diameter_max_mm=$dMax;physical_f_number_min=$fMin;physical_f_number_max=$fMax;accepted_f_number_min=$fLo;accepted_f_number_max=$fHi;acceptance_source=$rangeSource;formal_range_sources=$rangeSources.ToArray();formal_range=$formalFRange;hard=$fHard;nominal_f_number=$nominalF;definition='On-axis reference-wave actual physical STOP edges mapped into object-space entrance diameter; fixed actual EFL magnitude / diameter. This is distinct from nominal paraxial EPD and does not establish an MTF result at a different prescribed F-number.'}
    $rayMap=@{};$rayCoverage=$fieldCount -gt 0 -and $waveCount -gt 0
    foreach($r in $rayRows){$f=Get-AL4SValue $r 'field';$w=Get-AL4SValue $r 'wavelength_index';if(-not (Test-AL4SFinite $f) -or -not (Test-AL4SFinite $w) -or [double]$f -ne [Math]::Floor([double]$f) -or [double]$w -ne [Math]::Floor([double]$w) -or [int]$f -lt 1 -or [int]$f -gt $fieldCount -or [int]$w -lt 1 -or [int]$w -gt $waveCount){$rayCoverage=$false;continue};$key="$f/$w";if($rayMap.ContainsKey($key)){$rayCoverage=$false}else{$rayMap[$key]=$r}}
    if($rayMap.Count -ne $fieldCount*$waveCount){$rayCoverage=$false}
    Add-AL4SCheck 'structure.rays.field_wave_coverage' $true $rayCoverage 'bool' '' 'Exactly one aggregate for every requested field and wavelength, including zero-weight wavelengths.' $true 0 $(if($rayCoverage){''}else{'not_evaluated'})
    $rayEvidence=New-Object 'Collections.Generic.List[object]'
    foreach($key in @($rayMap.Keys|Sort-Object)){
        $r=$rayMap[$key];$prefix="structure.rays[F$($r.field),W$($r.wavelength_index)]";$counts=@{};$countValid=$true
        foreach($name in @('attempted','accepted','blocked','trace_failed','measurement_errors','boundary_attempted','boundary_accepted','boundary_blocked','boundary_trace_failed')){$v=Get-AL4SValue $r $name;if(-not (Test-AL4SFinite $v) -or [double]$v -lt 0 -or [double]$v -ne [Math]::Floor([double]$v)){$countValid=$false}else{$counts[$name]=[int]$v}}
        if($countValid){$countValid=$counts.attempted -gt 0 -and $counts.boundary_attempted -gt 0 -and ($counts.accepted+$counts.blocked+$counts.trace_failed+$counts.measurement_errors -eq $counts.attempted) -and ($counts.boundary_accepted+$counts.boundary_blocked+$counts.boundary_trace_failed -eq $counts.boundary_attempted)}
        Add-AL4SCheck ($prefix+'.counts_valid') $true $countValid 'bool' '' 'All launched area samples remain in the denominator; boundary ring has independent counts.' $true 0 $(if($countValid){''}else{'not_evaluated'})
        $fraction=$null;if($countValid){$fraction=[double]$counts.accepted/$counts.attempted}
        Add-AL4SCheck ($prefix+'.effective_fraction') $resolved.min_effective_ray_fraction $fraction 'min' '' 'Equal-area accepted/attempted, not relative illumination; each field and wavelength tested separately.' $true 1e-12
        Add-AL4SCheck ($prefix+'.measurement_errors') 0 (Get-AL4SValue $r 'measurement_errors') 'max' 'count' 'Missing/invalid measurement records cannot be accepted.' $true 0
        Add-AL4SCheck ($prefix+'.trace_failures') 0 (Get-AL4SValue $r 'trace_failed') 'max' 'count' 'TIR, missed surfaces and chief-aim failures are physical trace failures, distinct from permitted area clipping.' $true 0
        $boundaryLoss=$null;if($countValid){$boundaryLoss=$counts.boundary_attempted-$counts.boundary_accepted}
        Add-AL4SCheck ($prefix+'.boundary_losses') 0 $boundaryLoss 'max' 'count' $resolved.boundary_policy $resolved.boundary_is_hard 0 $(if($physicalBoundary){''}else{'not_evaluated'})
        Add-AL4SCheck ($prefix+'.boundary_stop_hit_verified') $true (Get-AL4SValue $r 'boundary_stop_hit_verified') 'bool' '' 'Every physical-edge sample must achieve its requested STOP coordinates, independently of its RER/BLS result.' $resolved.boundary_is_hard
        Add-AL4SCheck ($prefix+'.boundary_stop_hit_residual_mm') $stopHitTolerance (Get-AL4SValue $r 'boundary_stop_hit_max_residual_mm') 'max' 'mm' 'Worst actual-versus-requested STOP hit across this field/wavelength physical-edge ring.' $resolved.boundary_is_hard 1e-12
        $imageRms=Get-AL4SValue $r 'image_rms_radius_mm';$exitRms=Get-AL4SValue $r 'exit_rms_radius_mm';$ratio=$null
        if((Test-AL4SFinite $imageRms) -and (Test-AL4SFinite $exitRms) -and [double]$imageRms -ge 0 -and [double]$exitRms -gt 1e-12 -and $countValid -and $counts.accepted -ge 2){$ratio=[double]$imageRms/[double]$exitRms}
        Add-AL4SCheck ($prefix+'.image_exit_rms_ratio') $resolved.max_image_to_exit_rms_ratio $ratio 'max' '' 'Centroid RMS radius at actual common image plane divided by that at last refracting surface, using exactly the same accepted area-ray subset.' $true 1e-8
        $forward=Get-AL4SValue $r 'min_forward_cosine';$forwardOk=$null;if(Test-AL4SFinite $forward){$forwardOk=[bool]([double]$forward -gt 0 -and [double]$forward -le 1+1e-10)}
        Add-AL4SCheck ($prefix+'.forward_propagation') $true $forwardOk 'bool' '' 'Normalized direction vectors must continue toward the next axial surface; this backend excludes folded systems.'
        Add-AL4SCheck ($prefix+'.minimum_segment_axial_advance_mm') $resolved.min_segment_axial_advance_mm (Get-AL4SValue $r 'min_segment_axial_advance_mm') 'min' 'mm' 'Minimum successive surface-hit absolute z increment, including sag. Positive outgoing N alone cannot exclude virtual backwards propagation through overlapping profiles.' $true 0
        $anglesValid=$true;foreach($angleName in @('max_aoi_deg','max_aor_deg','max_turn_deg')){$angleValue=Get-AL4SValue $r $angleName;if(-not (Test-AL4SFinite $angleValue) -or [double]$angleValue -lt 0 -or [double]$angleValue -gt 180){$anglesValid=$false}}
        Add-AL4SCheck ($prefix+'.angle_evidence_valid') $true $anglesValid 'bool' '' 'Reported incidence/refraction/bend angles must be finite, nonnegative degrees.' $true 0 $(if($anglesValid){''}else{'not_evaluated'})
        Add-AL4SCheck ($prefix+'.maximum_incidence_deg') $resolved.max_incidence_angle_deg (Get-AL4SValue $r 'max_aoi_deg') 'max' 'deg' 'Native AOI is positive degrees from the local normal; family engineering policy.' $resolved.enabled
        Add-AL4SCheck ($prefix+'.maximum_bend_deg') $resolved.max_ray_bend_deg (Get-AL4SValue $r 'max_turn_deg') 'max' 'deg' 'acos of normalized before/after ray-direction dot product at each interface; includes the object-to-first-interface direction.' $resolved.enabled
        $rayEvidence.Add([pscustomobject]@{field=$r.field;wavelength_index=$r.wavelength_index;effective_fraction=$fraction;image_rms_radius_mm=$imageRms;exit_rms_radius_mm=$exitRms;image_exit_rms_ratio=$ratio;max_incidence_deg=(Get-AL4SValue $r 'max_aoi_deg');max_refraction_deg=(Get-AL4SValue $r 'max_aor_deg');max_bend_deg=(Get-AL4SValue $r 'max_turn_deg');min_forward_cosine=$forward;min_segment_axial_advance_mm=(Get-AL4SValue $r 'min_segment_axial_advance_mm');boundary_losses=$boundaryLoss})
    }
    $envMap=@{};$envCoverage=$true;$envEvidence=New-Object 'Collections.Generic.List[object]'
    foreach($r in $envelopes){
        $f=Get-AL4SValue $r 'field';$w=Get-AL4SValue $r 'wavelength_index';$s=Get-AL4SValue $r 'surface'
        if(-not (Test-AL4SFinite $f) -or -not (Test-AL4SFinite $w) -or -not (Test-AL4SFinite $s) -or [double]$f -ne [Math]::Floor([double]$f) -or [double]$w -ne [Math]::Floor([double]$w) -or [double]$s -ne [Math]::Floor([double]$s) -or [int]$f -lt 1 -or [int]$f -gt $fieldCount -or [int]$w -lt 1 -or [int]$w -gt $waveCount -or [int]$s -lt 1 -or [int]$s -ge $image){$envCoverage=$false;continue}
        $key="$f/$w/$s";if($envMap.ContainsKey($key)){$envCoverage=$false;continue};$envMap[$key]=$r
        $transmitted=Get-AL4SValue $r 'max_transmitted_radius_mm';$clear=Get-AL4SValue $r 'clear_radius_mm';$unclipped=Get-AL4SValue $r 'max_unclipped_radius_mm';$excess=$null
        if((Test-AL4SFinite $transmitted) -and (Test-AL4SFinite $clear) -and [double]$transmitted -ge 0 -and [double]$clear -gt 0){$excess=[double]$transmitted-[double]$clear}
        Add-AL4SCheck "structure.envelope[F$f,W$w,S$s].transmitted_excess_mm" $resolved.aperture_tolerance_mm $excess 'max' 'mm' 'Only unblocked transmitted rays are tested. Unclipped extensions of rejected rays remain diagnostics and do not duplicate the area-loss policy.' $true 1e-12
        Add-AL4SCheck "structure.envelope[F$f,W$w,S$s].aperture_consistency_mm" $map[[int]$s].clear_radius_mm $clear 'equal' 'mm' 'Batch ray test and measured prescription must use the same clear aperture.' $true $resolved.aperture_tolerance_mm
        $envEvidence.Add([pscustomobject]@{field=[int]$f;wavelength_index=[int]$w;surface=[int]$s;max_transmitted_radius_mm=$transmitted;max_unclipped_radius_mm=$unclipped;clear_radius_mm=$clear;transmitted_excess_mm=$excess;unclipped_excess_mm=$(if((Test-AL4SFinite $unclipped) -and (Test-AL4SFinite $clear)){[double]$unclipped-[double]$clear}else{$null})})
    }
    if($envMap.Count -ne $fieldCount*$waveCount*($image-1)){$envCoverage=$false}
    Add-AL4SCheck 'structure.envelopes.coverage' $true $envCoverage 'bool' '' 'Every physical surface requires a per-field/per-wavelength transmitted-envelope record.' $true 0 $(if($envCoverage){''}else{'not_evaluated'})
    $evidence.rays=$rayEvidence.ToArray();$evidence.envelopes=$envEvidence.ToArray();$evidence.sampling=Get-AL4SValue $rayData 'sampling';$evidence.native_data_path=Get-AL4SValue $rayData 'native_data_path'
    $warnings.Add('Finite pupil sampling can miss small localized clipping or extreme rays. Export verification must repeat the gate at the final denser sampling; this result is not an exhaustive ray proof.')
    $warnings.Add('Lens thickness and adjacent-lens collision tests use the common clear-aperture radius. Stop clearance uses each adjacent face full clear radius. Unspecified mechanical mounts and bevels are outside the measured model.')
    return (Finish-AL4Structure)
}
