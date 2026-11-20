# AutoLens V4: explicit construction families and initialization engineering limits.
# These choices guide starting-point construction; they do not replace optical acceptance.
# Family signs follow original CODE V lens examples ag_dblgauss, telephot and wideang.
function Get-AL4ArchitectureValue($Object,[string]$Path,$Default=$null){
    $v=$Object
    foreach($part in $Path.Split('.')){
        if($null -eq $v){return ,$Default}
        if($v -is [Collections.IDictionary]){if(-not $v.Contains($part)){return ,$Default};$v=$v[$part]}
        else{$p=$v.PSObject.Properties[$part];if($null -eq $p){return ,$Default};$v=$p.Value}
    }
    if($null -eq $v){return ,$Default};return ,$v
}
function Get-AL4NegativeFrontReference {
    # Original AutoLens normalized solution, retained as a construction template.
    # No prior acceptance is inherited: every new spectrum, scale, aperture,
    # field and material assignment is traced and screened again.
    [pscustomobject]@{
        id='autolens_negative_front_7_v4_dense'
        origin='Original AutoLens numeric construction, refined for two independent dense pupil grids and physical STOP aperture; normalized reference shape, not a copied external prescription.'
        normalization_efl_mm=8.0
        reference_initializer_efl_mm=7.999998172917705
        reference_f_number=1.8
        reference_half_field_deg=25.9892335838
        preferred_materials=@('F5_SCHOTT','BK7_SCHOTT','F2_SCHOTT','SF5_SCHOTT','NSSK2_SCHOTT','NSK2_SCHOTT','NSK16_SCHOTT')
        power_weights=@(-0.8875139252347874,0.11907291180032281,0.7456965654138592,0.6246817094831861,-0.5760870844366999,0.6411555806823696,0.23818544053895063)
        bending_targets=@(-0.2310789305614116,4,-0.19020625295000282,0.40210502731833664,1.4301235639736598,-0.5675698126751417,-1.027346121437601)
        center_thickness_ratios=@(0.03824877548232622,0.05701456410843622,0.13539890736004784,0.09417146012752231,0.08484371920621861,0.18737560957023666,0.07740258564149223)
        air_gap_ratios=@(0.03401720614626141,0.006367566704049347,0.006372857278609608,0.08493997238916216,0.09767252219878798,0.0067443590876684984)
        clear_radius_ratios=@(0.43160473149298884,0.40277158191119516,0.3968548980102826,0.34457724532634965,0.3487406112945276,0.43710811633968605,0.446145861790663)
        back_ratio=0.9153933170451285
        ttl_ratio=1.8259634223459478
        physical_stop_initial_scale=1.03
        reference_physical_f_number=1.7414562782434972
        reference_ray_grids=@('6x32','8x48')
        inherited_pass=$false
    }
}
function Get-AL4ArchitecturePlan {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)]$Spec)
    $assumptions=New-Object 'Collections.Generic.List[object]';$choices=New-Object 'Collections.Generic.List[object]'
    $structure=Get-AL4ArchitectureValue $Spec 'structure' ([pscustomobject]@{})
    $requested=[string](Get-AL4ArchitectureValue $structure 'architecture' 'auto');$requested=$requested.ToLowerInvariant()
    $stop=[string](Get-AL4ArchitectureValue $structure 'stop_position' 'auto');$stop=$stop.ToLowerInvariant()
    $efl=[double](Get-AL4ArchitectureValue $Spec 'efl_mm' 0);$f=[Math]::Abs($efl)
    $fno=[double](Get-AL4ArchitectureValue $Spec 'f_number' 0);$field=[double](Get-AL4ArchitectureValue $Spec 'half_field_deg' 0)
    if($fno -eq 0){$epd=Get-AL4ArchitectureValue $Spec 'entrance_pupil_mm';if($null -ne $epd -and [double]$epd -gt 0){$fno=$f/[double]$epd}}
    $cap=[int](Get-AL4ArchitectureValue $Spec 'max_elements' 7)
    $requestedMinimum=Get-AL4ArchitectureValue $Spec 'min_elements' (Get-AL4ArchitectureValue $Spec 'system.min_lens_elements')
    $fixed=Get-AL4ArchitectureValue $Spec 'materials.fixed_material_sequence' @()
    $fixedRequired=[bool](Get-AL4ArchitectureValue $Spec 'materials.fixed_material_sequence_required' $false)
    $relay=[bool](Get-AL4ArchitectureValue $Spec 'intermediate_image_required' $false) -or $efl -lt 0
    $cold=([string](Get-AL4ArchitectureValue $Spec 'cold_stop.location' '') -eq 'after_last_powered_surface')
    $groups=Get-AL4ArchitectureValue $Spec 'group_elements' @()
    $result=[ordered]@{version=4;family=$requested;supported=$false;reason='';min_elements=0;requested_min_elements=$requestedMinimum;max_elements=$cap;stop_position=$stop;power_pattern=@();limits=$null;assumptions=@();candidates=@()}
    if($null -ne $requestedMinimum){
        try{$number=[double]$requestedMinimum}catch{$result.reason='The requested minimum element count must be an integer.';return [pscustomobject]$result}
        if($requestedMinimum -is [bool] -or [double]::IsNaN($number) -or [double]::IsInfinity($number) -or $number -ne [Math]::Floor($number) -or $number -lt 1 -or $number -gt 30 -or $number -gt $cap){$result.reason='The requested minimum element count must be an integer from 1 to 30 and cannot exceed the maximum.';return [pscustomobject]$result}
        $requestedMinimum=[int]$number;$result.requested_min_elements=$requestedMinimum
    }
    if($requested -notin @('auto','normal','double_gauss','telephoto','retrofocus','relay','fisheye','reflective','catadioptric')){$result.reason='Unknown construction family.';return [pscustomobject]$result}
    if($stop -notin @('auto','front','internal','rear')){$result.reason='Unknown stop placement policy.';return [pscustomobject]$result}
    if($requested -eq 'fisheye'){$result.reason='Fisheye construction needs a declared projection and a verified wide-angle/aspheric model; this spherical initializer does not implement it.';return [pscustomobject]$result}
    if($requested -in @('reflective','catadioptric')){$result.reason='Reflecting and catadioptric paths, obscurations and mirror signs are not implemented by this all-refractive spherical initializer.';return [pscustomobject]$result}
    $objectDistance=Get-AL4ArchitectureValue $Spec 'system.object_distance' 'infinity'
    if([string]$objectDistance -ne 'infinity'){$result.reason='This initializer implements an object at infinity; a finite object conjugate must not be silently replaced by infinity.';return [pscustomobject]$result}
    if($cold -and $stop -notin @('auto','rear')){$result.reason='The requested stop placement conflicts with the required cold stop after the last powered surface.';return [pscustomobject]$result}
    if([double]::IsNaN($f) -or [double]::IsInfinity($f) -or $f -lt 0.1 -or [double]::IsNaN($fno) -or [double]::IsInfinity($fno) -or [double]::IsNaN($field) -or [double]::IsInfinity($field) -or $fno -le 0 -or $field -lt 0 -or $field -ge 70 -or $cap -lt 2){$result.reason='The requested scale, aperture, field or element budget is outside this initializer.';return [pscustomobject]$result}
    $family=$requested;$ttlMax=Get-AL4ArchitectureValue $Spec 'mechanical.ttl_mm.max';$backMin=Get-AL4ArchitectureValue $Spec 'mechanical.last_refracting_vertex_to_image_mm.min'
    if($family -eq 'auto'){
        if($relay){$family='relay'}
        elseif($null -ne $ttlMax -and [double]$ttlMax/$f -lt 0.95){$family='telephoto'}
        elseif($null -ne $backMin -and [double]$backMin/$f -gt 0.95){$family='retrofocus'}
        elseif($field -ge 35){$family='retrofocus'}
        elseif($fno -le 2.8 -or ($field -ge 22 -and $fno -lt 4)){$family='double_gauss'}
        else{$family='normal'}
        [void]$assumptions.Add([pscustomobject]@{path='structure.architecture';value=$family;reason='Automatic template selection uses signed EFL/intermediate-image requirement, TTL/EFL, refracting-vertex back distance/EFL, F-number and half field. It is an initialization preference, not a proof that other families are impossible.'})
    }
    $result.family=$family
    if($relay -and $family -ne 'relay'){$result.reason='The requested intermediate-image/sign convention conflicts with the selected non-relay family.';return [pscustomobject]$result}
    if($family -eq 'relay' -and $efl -ge 0){$result.reason='This two-group, one-intermediate-image construction requires negative signed EFL. Positive-sign multi-relay systems are not implemented.';return [pscustomobject]$result}
    $defaults=[ordered]@{max_surface_slope_deg=45.0;max_incidence_angle_deg=$(if($family -eq 'relay'){65.0}else{60.0});max_ray_bend_deg=$(if($family -eq 'relay'){45.0}else{35.0});max_power_concentration_ratio=0.8;max_power_cancellation_ratio=$(if($family -eq 'relay'){32.0}else{12.0});min_stop_clearance_mm=[Math]::Max(0.05,0.005*$f)}
    $limits=[ordered]@{}
    foreach($key in $defaults.Keys){
        $raw=Get-AL4ArchitectureValue $structure ('limits.'+$key)
        if($null -eq $raw){$value=[double]$defaults[$key];[void]$assumptions.Add([pscustomobject]@{path=('structure.limits.'+$key);value=$value;reason='Family-dependent initialization engineering limit. It is stricter than mere ray existence and does not certify manufacturing or final image quality.'})}
        else{try{$value=[double]$raw}catch{$result.reason='Invalid structure limit '+$key;return [pscustomobject]$result}}
        if([double]::IsNaN($value) -or [double]::IsInfinity($value) -or $value -lt 0 -or ($key -match '_deg$' -and ($value -le 0 -or $value -ge 90)) -or ($key -eq 'max_power_concentration_ratio' -and ($value -le 0 -or $value -gt 1)) -or ($key -eq 'max_power_cancellation_ratio' -and $value -lt 1)){$result.reason='Out-of-range structure limit '+$key;return [pscustomobject]$result}
        $limits[$key]=$value
    }
    $formalSlope=Get-AL4ArchitectureValue $Spec 'mechanical.effective_aperture_surface_slope_max_deg'
    if($null -ne $formalSlope -and [double]$formalSlope -lt $limits.max_surface_slope_deg){$limits.max_surface_slope_deg=[double]$formalSlope;[void]$assumptions.Add([pscustomobject]@{path='structure.limits.max_surface_slope_deg';value=[double]$formalSlope;reason='The declared mechanical slope requirement is stricter and takes precedence.'})}
    $result.limits=[pscustomobject]$limits
    $minimum=switch($family){'double_gauss'{6};'retrofocus'{5};'telephoto'{3};'relay'{4};default{if($fno -le 2 -or $field -ge 25){6}elseif($fno -lt 3 -or $field -gt 20){5}elseif($fno -lt 4 -or $field -gt 15){3}else{2}}}
    if($family -in @('double_gauss','retrofocus') -and ($fno -le 2 -or $field -ge 25)){$minimum=6}
    if($family -eq 'relay'){
        if(@($groups).Count -eq 0){$n=if($fixedRequired){@($fixed).Count}else{[Math]::Max([int]$requestedMinimum,[Math]::Min(7,$cap))};$groups=@([int][Math]::Ceiling($n/2.0),[int][Math]::Floor($n/2.0))}
        if(@($groups).Count -ne 2 -or $groups[0] -lt 2 -or $groups[1] -lt 2){$result.reason='Relay needs two explicit groups with at least two elements per group.';return [pscustomobject]$result}
        $minimum=[int]$groups[0]+[int]$groups[1]
        if($null -ne $requestedMinimum -and $minimum -lt $requestedMinimum){$result.reason='The explicit relay group counts contain fewer elements than the requested minimum; group counts are not silently changed.';return [pscustomobject]$result}
    }
    $minimum=[int][Math]::Max($minimum,[int]$requestedMinimum)
    $result.min_elements=$minimum
    if($cap -lt $minimum){$result.reason="The selected family/profile needs at least $minimum elements in this implementation; the supplied maximum is $cap. No unsuitable smaller family is silently substituted.";$result.assumptions=$assumptions.ToArray();return [pscustomobject]$result}
    if($fixedRequired -and (@($fixed).Count -lt $minimum -or @($fixed).Count -gt $cap)){$result.reason='Fixed material sequence length is incompatible with the selected family.';return [pscustomobject]$result}
    if($fixedRequired -and @($fixed).Count -gt 8 -and $family -ne 'relay'){$result.reason='The implemented non-relay construction templates contain at most eight elements; a longer fixed material sequence cannot be silently shortened.';return [pscustomobject]$result}
    if($minimum -gt 8 -and $family -ne 'relay'){$result.reason='The requested minimum exceeds the eight-element non-relay template limit. Existing native structures may still be evaluated against the requested count.';return [pscustomobject]$result}
    $counts=if($fixedRequired){@(@($fixed).Count)}elseif($family -eq 'relay'){@($minimum)}else{@($minimum..([Math]::Min(8,$cap)))}
    $families=@($family)
    if($requested -eq 'auto' -and $family -eq 'double_gauss' -and $field -ge 24 -and $cap -ge 7){$families+=,'retrofocus'}
    foreach($candidateFamily in $families){foreach($n in $counts){
        if($candidateFamily -eq 'retrofocus' -and $family -ne 'retrofocus' -and $n -lt 7){continue}
        $power=@();$bend=@();$group=@();$center=0;$ttlRatio=1.35;$backRatio=0.5
        switch($candidateFamily){
            'double_gauss'{
                if($n -eq 6){$power=@(0.7,1.55,-2.35,-2.05,1.6,1.1);$bend=@(2.0,1.0,-1.0,1.0,-1.0,-0.4);$group=@(3,3);$center=2}
                elseif($n -eq 7){$power=@(0.7,1.4,-1.8,-1.7,1.2,0.5,0.5);$bend=@(1.7,1,-1,1,-1,-0.2,-0.6);$group=@(3,4);$center=2}
                else{$power=@(0.4,0.55,1.2,-1.65,-1.65,1.2,0.55,0.4);$bend=@(1.7,0.5,1,-1,1,-1,-0.5,-0.8);$group=@(4,4);$center=3}
                $backRatio=0.6;$ttlRatio=1.4
            }
            'retrofocus'{
                $group=@(2,($n-2));$power=@(-0.8,0.25);$bend=@(-0.5,0.5)
                for($i=2;$i -lt $n;$i++){$power+=,@(0.8,0.65,-0.45,0.8,0.35,0.35)[($i-2)%6];$bend+=,@(0.6,1.0,0.0,-0.5,-0.8,-1.0)[($i-2)%6]}
                $center=[Math]::Min($n-3,3);$backRatio=1.05;$ttlRatio=1.75
            }
            'telephoto'{
                $g1=[Math]::Max(2,[int][Math]::Ceiling($n*0.6));if($g1 -ge $n){$g1=$n-1};$group=@($g1,($n-$g1))
                for($i=0;$i -lt $g1;$i++){$power+=,$(if($i -eq $g1-1 -and $g1 -gt 2){-0.3}else{0.8});$bend+=,$(if($i -eq $g1-1){-1.0}else{1.1})}
                for($i=$g1;$i -lt $n;$i++){$power+=,$(if($i -eq $g1){-1.0}else{0.2});$bend+=,0.6}
                $center=$g1-1;$backRatio=0.3;$ttlRatio=0.8
            }
            'relay'{
                $group=@($groups);$center=[int]$groups[0]-1
                for($i=0;$i -lt $n;$i++){$relative=if($i -lt $groups[0]){$i}else{$i-$groups[0]};$power+=,@(0.9,-0.4,0.8,-0.3,0.5)[$relative%5];$bend+=,0.0}
                $backRatio=0.27;$ttlRatio=1.4
            }
            default{
                if($n -eq 2){$power=@(1.45,-0.45);$bend=@(0.4,-0.2)}
                elseif($n -eq 3){$power=@(1.1,-0.7,0.85);$bend=@(0.7,0.0,-0.7)}
                else{for($i=0;$i -lt $n;$i++){$power+=,$(if($i%2 -eq 0){0.65}else{-0.25});$bend+=,(0.6-1.2*$i/($n-1.0))};$power[$n-1]=[Math]::Abs([double]$power[$n-1])}
                $group=@($n);$center=[Math]::Max(0,[int][Math]::Floor($n/2.0)-1);$backRatio=0.65;$ttlRatio=1.4
            }
        }
        $referenceShape=$null
        if($candidateFamily -eq 'retrofocus' -and $n -eq 7){$referenceShape=Get-AL4NegativeFrontReference;$power=@($referenceShape.power_weights);$bend=@($referenceShape.bending_targets);if($requested -eq 'auto'){$backRatio=[double]$referenceShape.back_ratio;$ttlRatio=[double]$referenceShape.ttl_ratio}}
        $positions=if($cold){@('rear')}elseif($stop -ne 'auto'){@($stop)}elseif($candidateFamily -eq 'normal'){@('internal','front','rear')}else{@('internal')}
        foreach($position in $positions){
            $gapIndex=if($position -eq 'front'){-1}elseif($position -eq 'rear'){$n-1}else{$center}
            $pattern=@($power|ForEach-Object{if($_ -gt 0){'+'}else{'-'}})
            $label=if($candidateFamily -eq 'retrofocus' -and $requested -eq 'auto'){'negative_front_wide_angle'}elseif($candidateFamily -eq 'retrofocus'){'retrofocus_long_back_focus'}elseif($candidateFamily -eq 'telephoto'){'telephoto_short_track'}else{$candidateFamily}
            [void]$choices.Add([pscustomobject][ordered]@{id=($candidateFamily+'_'+$n+'_'+$position);family=$candidateFamily;initial_reference=$referenceShape;construction_label=$label;requested_architecture=$requested;strict_family_geometry=($requested -in @('telephoto','retrofocus'));family_ratio_requirements=[pscustomobject]@{back_to_abs_efl_min_exclusive=$(if($requested -eq 'retrofocus'){1.0}else{$null});ttl_to_abs_efl_max_exclusive=$(if($requested -eq 'telephoto'){1.0}else{$null})};elements=[int]$n;group_elements=[int[]]$group;power_pattern=$pattern;power_weights=[double[]]$power;bending_targets=[double[]]$bend;stop_position=$position;stop_gap_index=[int]$gapIndex;stop_fraction=0.5;ttl_to_efl_target=$ttlRatio;back_to_efl_target=$backRatio;limits=[pscustomobject]$limits;cold_stop=$cold;template_source='Original family synthesis informed by CODE V installed lens examples; no old vignetting factors or prescription are inherited.'})
        }
    }}
    $result.supported=($choices.Count -gt 0);$result.reason=if($choices.Count){'Construction families selected; every generated seed still requires physical geometry and finite-ray screening.'}else{'No family template fits the requested resources.'}
    if($choices.Count){$result.power_pattern=$choices[0].power_pattern}
    $result.assumptions=$assumptions.ToArray();$result.candidates=$choices.ToArray()
    return [pscustomobject]$result
}
