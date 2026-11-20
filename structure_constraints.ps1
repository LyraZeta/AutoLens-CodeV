# AutoLens V4: native AUT structural bounds. Requires structure_metrics.ps1.
# Supported domain: independently measured axial spherical refractive system,
# dedicated AIR/AIR plane stop, fixed materials and a flat common image plane.
# This function only prepares text. Native optimization success never substitutes
# for Measure-AL4Structure on the final lens and the final denser ray sampling.
# CODE V references: optimization/Opt_5_Constraints.06.04 and .06.12;
# macroplus/DatabaseRef.4.14 and LanguageRef.3.14 (SAGF).
function Add-AL4StructureConstraints {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)][AllowEmptyCollection()][Collections.Generic.List[string]]$Lines,
        [Parameter(Mandatory=$true)]$Spec,
        [Parameter(Mandatory=$true)]$Prescription,
        $Limits=$null,
        [ValidateRange(0,0.01)][double]$RelativeGuard=0.0001,
        [switch]$IncludeReferenceRayBounds=$true
    )
    $resolved=Get-AL4StructureLimits -Spec $Spec -Overrides $Limits
    $pending=New-Object 'Collections.Generic.List[string]';$bounds=New-Object 'Collections.Generic.List[object]';$definitions=New-Object 'Collections.Generic.List[object]'
    $warnings=New-Object 'Collections.Generic.List[string]';$culture=[Globalization.CultureInfo]::InvariantCulture
    function Number-AL4Constraint($Value,[string]$Label){if(-not (Test-AL4SFinite $Value)){throw ('STRUCTURE_CONSTRAINT_INVALID_NUMBER: '+$Label)};return [double]$Value}
    function Format-AL4Constraint([double]$Value){return $Value.ToString('G15',$culture)}
    function Sum-AL4Constraint([int]$From,[int]$Until){
        if($From -lt 1 -or $Until -le $From -or $Until -gt $image){throw 'STRUCTURE_CONSTRAINT_SURFACE_INTERVAL'}
        $terms=@();for($s=$From;$s -lt $Until;$s++){$terms+="(THI S$s Z1)"};return '('+($terms -join '+')+')'
    }
    function Emit-AL4Constraint([string]$Name,[string]$Expression,$Minimum,$Maximum,[string]$Context){
        if($null -eq $Minimum -and $null -eq $Maximum){return}
        $lo=$null;$hi=$null
        if($null -ne $Minimum){$lo=Number-AL4Constraint $Minimum ($Name+'.min')}
        if($null -ne $Maximum){$hi=Number-AL4Constraint $Maximum ($Name+'.max')}
        if($null -ne $lo -and $null -ne $hi -and $lo -gt $hi){throw 'STRUCTURE_CONSTRAINT_REVERSED_BOUNDS'}
        $pending.Add("! $Name $Context")
        $pending.Add("@$Name == $Expression")
        if($null -ne $lo){$pending.Add("@$Name > $(Format-AL4Constraint $lo)")}
        if($null -ne $hi){$pending.Add("@$Name < $(Format-AL4Constraint $hi)")}
        $bounds.Add([pscustomobject]@{name=$Name;expression=$Expression;minimum=$lo;maximum=$hi;context=$Context})
    }
    if([double]::IsNaN($RelativeGuard) -or [double]::IsInfinity($RelativeGuard)){throw 'STRUCTURE_CONSTRAINT_INVALID_GUARD'}
    $imageRaw=Number-AL4Constraint (Get-AL4SValue $Prescription 'image_surface') 'image_surface'
    $stopRaw=Number-AL4Constraint (Get-AL4SValue $Prescription 'stop_surface') 'stop_surface'
    if($imageRaw -ne [Math]::Floor($imageRaw) -or $imageRaw -lt 3 -or $imageRaw -gt 10000 -or $stopRaw -ne [Math]::Floor($stopRaw) -or $stopRaw -lt 1 -or $stopRaw -ge $imageRaw){throw 'STRUCTURE_CONSTRAINT_INVALID_SURFACE_INDICES'}
    $image=[int]$imageRaw;$stop=[int]$stopRaw;$map=@{};$boundary=@{};$lenses=@(Get-AL4SValue $Prescription 'lenses' @())
    foreach($row in @(Get-AL4SValue $Prescription 'surfaces' @())){
        $sn=Number-AL4Constraint (Get-AL4SValue $row 'number') 'surface.number'
        if($sn -ne [Math]::Floor($sn) -or $sn -lt 1 -or $sn -gt $image -or $map.ContainsKey([int]$sn)){throw 'STRUCTURE_CONSTRAINT_INVALID_SURFACE_INDEX'}
        if((Get-AL4SValue $row 'is_spherical') -ne $true){throw 'STRUCTURE_CONSTRAINT_REQUIRES_AXIAL_SPHERES'}
        $c=Number-AL4Constraint $row.curvature_y_per_mm 'curvature';$t=Number-AL4Constraint $row.thickness_mm 'thickness'
        if($sn -lt $image){$r=Number-AL4Constraint $row.clear_radius_mm 'clear_radius';if($r -le 0 -or [Math]::Abs($c*$r) -ge 1){throw 'STRUCTURE_CONSTRAINT_SPHERE_DOMAIN'}}
        elseif([Math]::Abs($c) -gt 1e-12 -or [Math]::Abs($t) -gt 1e-9){throw 'STRUCTURE_CONSTRAINT_REQUIRES_FLAT_IMAGE_AND_ABSORBED_DEFOCUS'}
        $map[[int]$sn]=$row
    }
    if($map.Count -ne $image -or $lenses.Count -lt 1){throw 'STRUCTURE_CONSTRAINT_INCOMPLETE_PRESCRIPTION'}
    for($s=1;$s -le $image;$s++){if(-not $map.ContainsKey($s)){throw 'STRUCTURE_CONSTRAINT_MISSING_SURFACE'}}
    $lastBack=0
    foreach($lens in $lenses){
        $fr=Number-AL4Constraint $lens.front_surface 'lens.front_surface';$br=Number-AL4Constraint $lens.back_surface 'lens.back_surface'
        if($fr -ne [Math]::Floor($fr) -or $br -ne [Math]::Floor($br) -or $fr -lt 1 -or $br -le $fr -or $br -ge $image -or $fr -lt $lastBack){throw 'STRUCTURE_CONSTRAINT_LENS_TOPOLOGY'}
        if($stop -ge $fr -and $stop -le $br){throw 'STRUCTURE_CONSTRAINT_UNSUPPORTED_STOP_REALIZATION: STOP on/inside a refracting element is not a verified independent mechanical stop; this does not mean the optical limiting aperture is inherently invalid.'}
        $boundary[[int]$fr]=$true;$boundary[[int]$br]=$true;$lastBack=[int]$br
    }
    if([Math]::Abs([double]$map[$stop].curvature_y_per_mm) -gt 1e-12){throw 'STRUCTURE_CONSTRAINT_UNSUPPORTED_STOP_REALIZATION: dedicated stop must be a plane'}
    $waveCount=@(Get-AL4SValue $Spec 'wavelengths_nm' @()).Count;$refRaw=Number-AL4Constraint (Get-AL4SValue $Spec 'reference_index' 1) 'reference_index'
    if($refRaw -ne [Math]::Floor($refRaw) -or $refRaw -lt 1 -or $refRaw -gt $waveCount){throw 'STRUCTURE_CONSTRAINT_REFERENCE_INDEX'}
    $ref=[int]$refRaw
    $before=if($stop -gt 1){@(Get-AL4SValue $map[$stop-1] 'indices_after' @())}else{@(Get-AL4SValue $Prescription 'object_indices' @())};$after=@(Get-AL4SValue $map[$stop] 'indices_after' @())
    if($before.Count -ne $waveCount -or $after.Count -ne $waveCount){throw 'STRUCTURE_CONSTRAINT_STOP_MEDIUM_UNMEASURED'}
    foreach($n in @($before+$after)){if(-not (Test-AL4SFinite $n) -or [Math]::Abs([double]$n-1) -gt 0.01){throw 'STRUCTURE_CONSTRAINT_UNSUPPORTED_STOP_REALIZATION: dedicated plane is not AIR/AIR'}}
    if([bool](Get-AL4SValue $map[$stop] 'is_glass_after' $false) -or ($stop -gt 1 -and [bool](Get-AL4SValue $map[$stop-1] 'is_glass_after' $false))){throw 'STRUCTURE_CONSTRAINT_UNSUPPORTED_STOP_REALIZATION: glass medium at stop'}

    $margin=if($resolved.enabled){[double]$resolved.min_stop_clearance_mm}else{0.0}
    $previous=@($lenses|Where-Object{[int]$_.back_surface -lt $stop}|Sort-Object back_surface|Select-Object -Last 1)
    $next=@($lenses|Where-Object{[int]$_.front_surface -gt $stop}|Sort-Object front_surface|Select-Object -First 1)
    if($previous.Count -eq 1){
        $s=[int]$previous[0].back_surface;$gap=Sum-AL4Constraint $s $stop;$minimum=$margin
        $cold=Get-AL4SValue $Spec 'cold_stop.last_powered_surface_to_stop_clearance_min_mm'
        if($null -ne $cold -and $stop -gt [int]$lenses[-1].back_surface){$minimum=[Math]::Max($minimum,(Number-AL4Constraint $cold 'cold_stop clearance'))}
        $effective=[Math]::Max(1e-6,$minimum*(1+$RelativeGuard))
        Emit-AL4Constraint 'AL4STOPBEFORE' "($gap-MAXF(0,SAGF($s,1,0,(MAV S$s Z1))))" $effective $null ('Full adjacent-face aperture to plane; requested minimum='+ (Format-AL4Constraint $minimum)+' mm; guard tightens optimization only.')
    }
    if($next.Count -eq 1){
        $s=[int]$next[0].front_surface;$gap=Sum-AL4Constraint $stop $s;$effective=[Math]::Max(1e-6,$margin*(1+$RelativeGuard))
        Emit-AL4Constraint 'AL4STOPAFTER' "($gap+MINF(0,SAGF($s,1,0,(MAV S$s Z1))))" $effective $null ('Plane to full next-face aperture; requested minimum='+(Format-AL4Constraint $margin)+' mm. No cold-side minimum is duplicated here.')
    }else{
        Emit-AL4Constraint 'AL4STOPIMAGE' (Sum-AL4Constraint $stop $image) ([Math]::Max(1e-6,$margin*(1+$RelativeGuard))) $null 'Ordinary image-side stop margin; excludes any nonexistent mount/window model.'
    }
    $powers=New-Object 'Collections.Generic.List[string]';$i=0
    foreach($lens in $lenses){
        $i++;$f=[int]$lens.front_surface;$b=[int]$lens.back_surface;$ct=Sum-AL4Constraint $f $b;$r="MINF((MAV S$f Z1),(MAV S$b Z1))"
        $edge="($ct+SAGF($b,1,0,$r)-SAGF($f,1,0,$r))"
        Emit-AL4Constraint "AL4CT$i" $ct 1e-6 $null 'Positive material thickness guard; formal mechanical limits are additional independent constraints.'
        Emit-AL4Constraint "AL4ET$i" "MINF($ct,$edge)" 1e-6 $null 'No face crossing on the common clear aperture; exact spherical center/edge extrema.'
        $n="(IND S$f Z1 W$ref ABS)";$cf="(CUY S$f Z1)";$cb="(CUY S$b Z1)"
        $power="(($n-1)*($cf-$cb)+$ct*($n-1)**2*$cf*$cb/$n)"
        # CODE V truncates long native command lines near 1024 characters.
        # Repeating seven full thick-element expressions inside every power
        # concentration bound exceeded that limit despite balanced parentheses.
        # A chained user-defined constraint remains dynamic during AUT; numeric
        # Macro-PLUS variables here would incorrectly freeze the initial powers.
        $powerName="AL4IP$i"
        $pending.Add("@$powerName == $power")
        $definitions.Add([pscustomobject]@{name=$powerName;expression=$power;meaning='dynamic isolated-air thick-element power'})
        $powers.Add("@$powerName")
    }
    for($i=0;$i -lt $lenses.Count-1;$i++){
        $f=[int]$lenses[$i].back_surface;$b=[int]$lenses[$i+1].front_surface;if($f -eq $b){continue}
        $gap=Sum-AL4Constraint $f $b;$r="MINF((MAV S$f Z1),(MAV S$b Z1))";$edge="($gap+SAGF($b,1,0,$r)-SAGF($f,1,0,$r))"
        Emit-AL4Constraint "AL4AIR$($i+1)" "MINF($gap,$edge)" 1e-6 $null 'No lens/lens profile crossing; existing formal air-gap limits remain in force.'
    }
    $beforeCount=@($lenses|Where-Object{[int]$_.back_surface -lt $stop}).Count;$stopSlot=$beforeCount-1
    $stopPosition=if($beforeCount -eq 0){'front'}elseif($beforeCount -eq $lenses.Count){'rear'}else{'internal'}
    $requestedPosition=[string](Get-AL4SValue $Spec 'structure.stop_position' 'auto')
    if($requestedPosition -ne 'auto' -and $requestedPosition -cne $stopPosition){throw 'STRUCTURE_CONSTRAINT_REQUESTED_STOP_POSITION_MISMATCH'}
    $requestedFamily=[string](Get-AL4SValue $Spec 'structure.architecture' 'auto')
    $ratioLengthGuard=[Math]::Max(1e-7,1e-6*[Math]::Abs([double](Get-AL4SValue $Spec 'efl_mm')))
    if($requestedFamily -eq 'telephoto'){
        $ttl=Sum-AL4Constraint ([int]$lenses[0].front_surface) $image
        Emit-AL4Constraint 'AL4TELEPHOTO' "($ttl-ABSF((EFL Z1)))" $null (-$ratioLengthGuard) 'Explicit telephoto: TTL/abs(actual EFL)<1, excluding any front-stop interval; optimization-only length guard tightens the strict comparison.'
    }
    if($requestedFamily -eq 'retrofocus'){
        $backDistance=Sum-AL4Constraint ([int]$lenses[-1].back_surface) $image
        Emit-AL4Constraint 'AL4RETROFOCUS' "($backDistance-ABSF((EFL Z1)))" $ratioLengthGuard $null 'Explicit retrofocus: physical last-refracting-vertex to actual image / abs(EFL)>1. This is not a separate paraxial BFL calculation.'
    }
    $active=Get-AL4SValue $Spec 'active_architecture'
    if($null -ne $active -and $resolved.enabled){
        $pattern=@(Get-AL4SValue $active 'power_pattern' @())
        if($pattern.Count -ne $powers.Count -or @($pattern|Where-Object{$_ -notin @('+','-','0')}).Count -gt 0){throw 'STRUCTURE_CONSTRAINT_ACTIVE_TEMPLATE_PATTERN_INVALID'}
        $targetSlot=Number-AL4Constraint (Get-AL4SValue $active 'stop_gap_index') 'active_architecture.stop_gap_index'
        if($targetSlot -ne $stopSlot -or [string](Get-AL4SValue $active 'stop_position') -cne $stopPosition){throw 'STRUCTURE_CONSTRAINT_ACTIVE_TEMPLATE_STOP_MISMATCH'}
        $epsilon=1e-6/[Math]::Abs([double](Get-AL4SValue $Spec 'efl_mm'))
        for($i=0;$i -lt $powers.Count;$i++){
            if($pattern[$i] -eq '+'){Emit-AL4Constraint "AL4SIGN$($i+1)" $powers[$i] ($epsilon*(1+$RelativeGuard)) $null 'Retain the positive isolated thick-element power of the actual generated family.'}
            elseif($pattern[$i] -eq '-'){Emit-AL4Constraint "AL4SIGN$($i+1)" $powers[$i] $null (-$epsilon*(1+$RelativeGuard)) 'Retain the negative isolated thick-element power of the actual generated family.'}
            else{Emit-AL4Constraint "AL4SIGN$($i+1)" $powers[$i] (-$epsilon*(1-$RelativeGuard)) ($epsilon*(1-$RelativeGuard)) 'Retain the actual generated nominally zero-power element.'}
        }
    }
    $slopeBound=1-1e-8
    if($resolved.slope_is_hard){$effectiveSlope=[double]$resolved.max_surface_slope_deg*(1-$RelativeGuard);$slopeBound=[Math]::Pow([Math]::Sin($effectiveSlope*[Math]::PI/180),2)}
    foreach($s in @($boundary.Keys|Sort-Object)){
        Emit-AL4Constraint "AL4SLOPE$s" "((CUY S$s Z1)*(MAV S$s Z1))**2" $null $slopeBound 'Sphere domain and, when enabled, family/formal clear-aperture slope; squared form avoids absolute-curvature derivative at zero.'
    }
    if($resolved.enabled){
        $terms=@();foreach($p in $powers){$terms+=,"ABSF($p)"};$sum='('+($terms -join '+')+')'
        $concentration=[double]$resolved.max_power_concentration_ratio*(1-$RelativeGuard)
        for($i=0;$i -lt $powers.Count;$i++){Emit-AL4Constraint "AL4POWER$($i+1)" "(ABSF($($powers[$i]))-$(Format-AL4Constraint $concentration)*$sum)" $null 0 'Each isolated-air thick-element absolute power / sum absolute isolated powers; not additive system power.'}
        Emit-AL4Constraint 'AL4POWERCANCEL' "($sum*ABSF((EFL Z1)))" $null ([double]$resolved.max_power_cancellation_ratio*(1-$RelativeGuard)) 'Family cancellation proxy: sum isolated absolute powers * abs(actual system EFL).'
    }
    $fieldCount=@(Get-AL4SValue $Spec 'fields_deg' @()).Count;$rayScope=$null
    if($IncludeReferenceRayBounds -and $resolved.enabled){
        if($fieldCount -lt 1){throw 'STRUCTURE_CONSTRAINT_NO_FIELDS'}
        $angle=Format-AL4Constraint ([double]$resolved.max_incidence_angle_deg*(1-$RelativeGuard))
        $bend=[double]$resolved.max_ray_bend_deg*(1-$RelativeGuard)
        for($f=1;$f -le $fieldCount;$f++){foreach($s in @($boundary.Keys|Sort-Object)){for($r=1;$r -le 5;$r++){
            # Native optical-ray constraints use the documented Ri, Sk, Wm,
            # Fk, Zn qualifiers. For positive-index refraction, the interface
            # bend is abs(AOI-AOR); dense verification uses normalized vectors.
            $pending.Add("AOI R$r S$s W$ref F$f Z1 < $angle")
            $ao="(AOI R$r S$s W$ref F$f Z1)";$ar="(AOR R$r S$s W$ref F$f Z1)"
            Emit-AL4Constraint "AL4B${s}F${f}R$r" "ABSF($ao-$ar)" $null $bend 'Reference-ray bend guard only; all wavelengths and area/boundary samples are remeasured independently.'
        }}}
        $rayScope=[pscustomobject]@{fields=@(1..$fieldCount);wavelength_index=$ref;rays=@(1,2,3,4,5);full_pupil_coverage=$false}
    }
    $warnings.Add('Native bounds can remain violated after a short/failed AUT stage; final structural measurement is mandatory.')
    $warnings.Add('Stop curvature must remain fixed at zero; materials and the independent-stop topology must remain fixed. These are adapter preconditions, not made true by adding an error-function term.')
    $warnings.Add('Absolute isolated powers have a derivative kink at zero. Reference-ray guards, if enabled, do not represent complete pupil or spectral coverage.')
    # Prepare and validate everything before changing caller text. Reserve
    # space for the caller's six-character unique-name expansion (@AL -> @ALxxxxxx).
    $maximumCommandLength=0
    foreach($line in $pending){
        if($line.StartsWith('!')){continue}
        $expandedLength=$line.Replace('@AL','@AL123456').Replace('^AL','^AL123456').Length
        $maximumCommandLength=[Math]::Max($maximumCommandLength,$expandedLength)
        if($expandedLength -gt 900){throw 'STRUCTURE_CONSTRAINT_NATIVE_LINE_TOO_LONG: factor the dynamic expression before emitting it'}
    }
    $Lines.Add('! V4 structural hard bounds: independent AIR/AIR stop, full-aperture profiles, disclosed family limits.')
    foreach($line in $pending){$Lines.Add($line)}
    return [pscustomobject]@{supported=$true;lines=$pending.ToArray();definitions=$definitions.ToArray();bounds=$bounds.ToArray();maximum_expanded_command_length=$maximumCommandLength;limits=$resolved;architecture_requested=(Get-AL4SValue $Spec 'structure.architecture' 'auto');active_architecture=$active;stop_position_actual=$stopPosition;stop_gap_index_actual=$stopSlot;fixed_stop_curvature_surface=$stop;required_fixed_materials=$true;reference_ray_scope=$rayScope;warnings=$warnings.ToArray();acceptance_changed=$false}
}
