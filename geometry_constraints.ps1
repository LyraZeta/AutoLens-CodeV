# AutoLens: native hard geometry limits for measured axial spherical prescriptions.
# This function only appends AUT input text. It never changes a lens or starts CODE V.
# Caller precondition: independent axial/circular-aperture domain checks have passed.
# Native optimization success is not acceptance: remeasure every requested constraint.
function Add-AL3HardGeometryConstraints {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][AllowEmptyCollection()][System.Collections.Generic.List[string]]$Lines,
        [Parameter(Mandatory=$true)]$Spec,
        [Parameter(Mandatory=$true)]$Prescription,
        [ValidateRange(0,0.01)][double]$RelativeGuard=0.0001
    )
    $pending=New-Object 'System.Collections.Generic.List[string]'
    $culture=[Globalization.CultureInfo]::InvariantCulture
    function Read-AL3GeometryValue($Object,[string]$Path) {
        $v=$Object
        foreach($part in $Path.Split('.')) {
            if($null -eq $v){return $null}
            if($v -is [System.Collections.IDictionary]){if(-not $v.Contains($part)){return $null};$v=$v[$part]}
            else{$property=$v.PSObject.Properties[$part];if($null -eq $property){return $null};$v=$property.Value}
        }
        return ,$v
    }
    function Number-AL3Geometry($Value,[string]$Label) {
        if($null -eq $Value -or $Value -is [bool] -or $Value -is [array]){throw "HARD_GEOMETRY_INVALID_NUMBER: $Label"}
        $n=0.0;$text=[Convert]::ToString($Value,$culture)
        if(-not [double]::TryParse($text,[Globalization.NumberStyles]::Float,$culture,[ref]$n) -or [double]::IsNaN($n) -or [double]::IsInfinity($n)){throw "HARD_GEOMETRY_INVALID_NUMBER: $Label"}
        return $n
    }
    function Format-AL3Geometry([double]$Value){return $Value.ToString('G15',$culture)}
    function Sum-AL3Geometry([int]$From,[int]$Until) {
        if($From -lt 1 -or $Until -le $From -or $Until -gt $image){throw 'HARD_GEOMETRY_INVALID_SURFACE_INTERVAL'}
        $terms=@();for($s=$From;$s -lt $Until;$s++){$terms+="(THI S$s Z1)"}
        return '('+($terms -join '+')+')'
    }
    function Emit-AL3Geometry([string]$Name,[string]$Expression,$Minimum,$Maximum,[bool]$Tighten=$true) {
        if($null -eq $Minimum -and $null -eq $Maximum){return}
        $lo=$null;$hi=$null
        if($null -ne $Minimum){$lo=Number-AL3Geometry $Minimum ($Name+'.min')}
        if($null -ne $Maximum){$hi=Number-AL3Geometry $Maximum ($Name+'.max')}
        if($null -ne $lo -and $null -ne $hi -and $lo -gt $hi){throw "HARD_GEOMETRY_REVERSED_BOUNDS: $Name"}
        $requestedLo=$lo;$requestedHi=$hi
        if($Tighten -and $RelativeGuard -gt 0){
            $lowMargin=0.0;$highMargin=0.0
            if($null -ne $lo -and $lo -gt 0){$lowMargin=$lo*$RelativeGuard}
            if($null -ne $hi -and $hi -gt 0){$highMargin=$hi*$RelativeGuard}
            if($null -ne $lo -and $null -ne $hi){$quarter=($hi-$lo)/4.0;$lowMargin=[Math]::Min($lowMargin,$quarter);$highMargin=[Math]::Min($highMargin,$quarter)}
            if($null -ne $lo){$lo+=$lowMargin};if($null -ne $hi){$hi-=$highMargin}
        }
        $requestedLow=if($null -eq $requestedLo){'none'}else{Format-AL3Geometry $requestedLo};$requestedHigh=if($null -eq $requestedHi){'none'}else{Format-AL3Geometry $requestedHi}
        $effectiveLow=if($null -eq $lo){'none'}else{Format-AL3Geometry $lo};$effectiveHigh=if($null -eq $hi){'none'}else{Format-AL3Geometry $hi}
        [void]$pending.Add("! $Name requested_min=$requestedLow requested_max=$requestedHigh effective_min=$effectiveLow effective_max=$effectiveHigh")
        [void]$pending.Add("@$Name == $Expression")
        if($null -ne $lo){[void]$pending.Add("@$Name > $(Format-AL3Geometry $lo)")}
        if($null -ne $hi){[void]$pending.Add("@$Name < $(Format-AL3Geometry $hi)")}
    }
    function Bound-AL3Geometry([string]$Path,[double]$Minimum=0,[double]$Maximum=1e12) {
        $value=Read-AL3GeometryValue $Spec $Path
        if($null -eq $value){return $null}
        $n=Number-AL3Geometry $value $Path
        if($n -lt $Minimum -or $n -gt $Maximum){throw "HARD_GEOMETRY_OUT_OF_RANGE: $Path"}
        return $n
    }

    if([double]::IsNaN($RelativeGuard) -or [double]::IsInfinity($RelativeGuard)){throw 'HARD_GEOMETRY_INVALID_GUARD'}
    $imageNumber=Number-AL3Geometry $Prescription.image_surface 'image_surface'
    if($imageNumber -ne [Math]::Floor($imageNumber) -or $imageNumber -lt 3 -or $imageNumber -gt 10000){throw 'HARD_GEOMETRY_INVALID_IMAGE_SURFACE'}
    $image=[int]$imageNumber;$surfaces=@{};$boundary=@{};$lenses=@($Prescription.lenses)
    if($lenses.Count -eq 0){throw 'HARD_GEOMETRY_NO_LENSES'}
    foreach($row in @($Prescription.surfaces)){
        $number=Number-AL3Geometry $row.number 'surface.number'
        if($number -ne [Math]::Floor($number) -or $number -lt 1 -or $number -gt $image -or $surfaces.ContainsKey([int]$number)){throw 'HARD_GEOMETRY_INVALID_SURFACE_INDEX'}
        if($row.is_spherical -ne $true){throw 'HARD_GEOMETRY_REQUIRES_SPHERICAL_SURFACES'}
        $cy=Number-AL3Geometry $row.curvature_y_per_mm "S$number.curvature"
        $thickness=Number-AL3Geometry $row.thickness_mm "S$number.thickness"
        if($number -lt $image){
            $radius=Number-AL3Geometry $row.clear_radius_mm "S$number.clear_radius"
            if($radius -lt 0 -or [Math]::Abs($cy*$radius) -ge 1){throw "HARD_GEOMETRY_INVALID_SPHERE_DOMAIN: S$number"}
        }elseif([Math]::Abs($cy) -gt 1e-12 -or [Math]::Abs($thickness) -gt 1e-9){
            throw 'HARD_GEOMETRY_REQUIRES_PLANE_IMAGE_AND_ABSORBED_DEFOCUS'
        }
        $surfaces[[int]$number]=$row
    }
    for($s=1;$s -le $image;$s++){if(-not $surfaces.ContainsKey($s)){throw "HARD_GEOMETRY_MISSING_SURFACE: S$s"}}
    $previousBack=0
    foreach($lens in $lenses){
        $f=Number-AL3Geometry $lens.front_surface 'lens.front_surface';$b=Number-AL3Geometry $lens.back_surface 'lens.back_surface'
        if($f -ne [Math]::Floor($f) -or $b -ne [Math]::Floor($b) -or $f -lt 1 -or $b -le $f -or $b -ge $image -or $f -lt $previousBack){throw 'HARD_GEOMETRY_INVALID_LENS_ORDER'}
        foreach($s in @([int]$f,[int]$b)){if([double]$surfaces[$s].clear_radius_mm -le 0){throw "HARD_GEOMETRY_INVALID_CLEAR_APERTURE: S$s"};$boundary[$s]=$true}
        $previousBack=[int]$b
    }
    $ctMin=Bound-AL3Geometry 'mechanical.element_center_thickness_mm.min';$ctMax=Bound-AL3Geometry 'mechanical.element_center_thickness_mm.max'
    $edgeMin=Bound-AL3Geometry 'mechanical.element_full_aperture_thickness_min_mm'
    $ratio=Bound-AL3Geometry 'mechanical.element_max_to_min_thickness_ratio_max' 1
    $diameterRatio=Bound-AL3Geometry 'mechanical.effective_diameter_to_center_thickness_ratio_max' 1e-12
    $gapMin=Bound-AL3Geometry 'mechanical.adjacent_lens_center_air_gap_mm.min';$gapMax=Bound-AL3Geometry 'mechanical.adjacent_lens_center_air_gap_mm.max'
    $clearanceMin=Bound-AL3Geometry 'mechanical.adjacent_lens_full_aperture_air_clearance_min_mm'
    $slope=Bound-AL3Geometry 'mechanical.effective_aperture_surface_slope_max_deg' 0 90
    $glass=@();$i=0
    foreach($lens in $lenses){
        $i++;$f=[int]$lens.front_surface;$b=[int]$lens.back_surface;$ct=Sum-AL3Geometry $f $b;$glass+=,$ct
        $r="MINF((MAV S$f Z1),(MAV S$b Z1))"
        $edge="($ct+SAGF($b,1,0,$r)-SAGF($f,1,0,$r))"
        # For two coaxial spheres, the derivative of their sag difference has
        # constant sign within the common domain. Center/edge are exact extrema.
        $minimum="MINF($ct,$edge)";$maximum="MAXF($ct,$edge)"
        Emit-AL3Geometry "ALHGCT$i" $ct $ctMin $ctMax
        Emit-AL3Geometry "ALHGET$i" $minimum $edgeMin $null
        if($null -ne $ratio){
            $effectiveRatio=[Math]::Max(1.0,$ratio*(1-$RelativeGuard))
            [void]$pending.Add("! ALHGTR$i requested_ratio=$(Format-AL3Geometry $ratio) effective_ratio=$(Format-AL3Geometry $effectiveRatio)")
            Emit-AL3Geometry "ALHGTR$i" "($maximum-$(Format-AL3Geometry $effectiveRatio)*$minimum)" $null 0
        }
        if($null -ne $diameterRatio){
            $effectiveDiameterRatio=$diameterRatio*(1-$RelativeGuard)
            [void]$pending.Add("! ALHGDC$i requested_diameter_ct_ratio=$(Format-AL3Geometry $diameterRatio) effective_diameter_ct_ratio=$(Format-AL3Geometry $effectiveDiameterRatio)")
            Emit-AL3Geometry "ALHGDC$i" "(2*MAXF((MAV S$f Z1),(MAV S$b Z1))-$(Format-AL3Geometry $effectiveDiameterRatio)*$ct)" $null 0
        }
    }
    for($i=0;$i -lt $lenses.Count-1;$i++){
        $f=[int]$lenses[$i].back_surface;$b=[int]$lenses[$i+1].front_surface
        if($f -eq $b){continue} # A cemented shared interface has no air interval.
        $gap=Sum-AL3Geometry $f $b;$r="MINF((MAV S$f Z1),(MAV S$b Z1))"
        $edge="($gap+SAGF($b,1,0,$r)-SAGF($f,1,0,$r))";$id=$i+1
        Emit-AL3Geometry "ALHGAG$id" $gap $gapMin $gapMax
        Emit-AL3Geometry "ALHGAC$id" "MINF($gap,$edge)" $clearanceMin $null
    }
    if($null -ne $slope){
        $effectiveSlope=$slope*(1-$RelativeGuard);$slopeBound=[Math]::Pow([Math]::Sin($effectiveSlope*[Math]::PI/180),2)
        foreach($s in @($boundary.Keys|Sort-Object)){
            [void]$pending.Add("! ALHGSL$s requested_slope_deg=$(Format-AL3Geometry $slope) effective_slope_deg=$(Format-AL3Geometry $effectiveSlope)")
            Emit-AL3Geometry "ALHGSL$s" "((CUY S$s Z1)*(MAV S$s Z1))**2" $null $slopeBound $false
        }
    }
    Emit-AL3Geometry 'ALHGTTL' (Sum-AL3Geometry ([int]$lenses[0].front_surface) $image) (Bound-AL3Geometry 'mechanical.ttl_mm.min') (Bound-AL3Geometry 'mechanical.ttl_mm.max')
    Emit-AL3Geometry 'ALHGGCT' ('('+($glass -join '+')+')') $null (Bound-AL3Geometry 'mechanical.total_glass_center_thickness_max_mm')
    $lastRefracting=[int]$lenses[-1].back_surface;$back=Sum-AL3Geometry $lastRefracting $image
    Emit-AL3Geometry 'ALHGBFL' $back (Bound-AL3Geometry 'mechanical.last_refracting_vertex_to_image_mm.min') (Bound-AL3Geometry 'mechanical.last_refracting_vertex_to_image_mm.max')
    Emit-AL3Geometry 'ALHGIMD' (Sum-AL3Geometry ($image-1) $image) (Bound-AL3Geometry 'mechanical.last_surface_to_image_min_mm') $null
    Emit-AL3Geometry 'ALHGIMC' "($back-MAXF(0,SAGF($lastRefracting,1,0,(MAV S$lastRefracting Z1))))" (Bound-AL3Geometry 'mechanical.image_mechanical_clearance_min_mm') $null
    $stopMin=Bound-AL3Geometry 'cold_stop.stop_to_focal_plane_mm.min';$stopMax=Bound-AL3Geometry 'cold_stop.stop_to_focal_plane_mm.max'
    $stopClearance=Bound-AL3Geometry 'cold_stop.last_powered_surface_to_stop_clearance_min_mm'
    $location=Read-AL3GeometryValue $Spec 'cold_stop.location'
    if($null -ne $stopMin -or $null -ne $stopMax -or $null -ne $stopClearance){
        $stopNumber=Number-AL3Geometry $Prescription.stop_surface 'stop_surface';$stop=[int]$stopNumber
        if($stopNumber -ne $stop -or $stop -lt 1 -or $stop -ge $image){throw 'HARD_GEOMETRY_INVALID_COLD_STOP'}
        if($location -and $location -ne 'after_last_powered_surface'){throw 'HARD_GEOMETRY_UNSUPPORTED_COLD_STOP_LOCATION'}
        # The optimization adapter frees all refracting curvatures. Requiring
        # the stop after them prevents a plane becoming a powered surface behind
        # the stop. A topology with downstream windows needs an explicit mask.
        if($stop -le $lastRefracting){throw 'HARD_GEOMETRY_COLD_STOP_NEEDS_DOWNSTREAM_PLANE_VARIABLE_MASK'}
        Emit-AL3Geometry 'ALHGCSI' (Sum-AL3Geometry $stop $image) $stopMin $stopMax
        if($null -ne $stopClearance){
            $gap=Sum-AL3Geometry $lastRefracting $stop
            Emit-AL3Geometry 'ALHGCSC' "($gap-MAXF(0,SAGF($lastRefracting,1,0,(MAV S$lastRefracting Z1))))" $stopClearance $null
        }
    }
    # Validate and prepare everything first; malformed input cannot partially
    # alter the caller's sequence. Null limits are omitted, targets are not bounds.
    if($pending.Count -gt 0){
        [void]$Lines.Add('! Hard spherical geometry: native constraints; independent full-aperture verification remains required.')
        [void]$Lines.Add("! Optimization-only relative_guard=$(Format-AL3Geometry $RelativeGuard); formal Spec and acceptance thresholds are unchanged.")
        foreach($line in $pending){[void]$Lines.Add($line)}
    }
}
