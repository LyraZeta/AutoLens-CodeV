# Independent CODE V real-ray evidence. Native Macro-PLUS loops avoid tens of
# thousands of scalar COM round trips. All pupil samples, including failures,
# remain in the area denominator; a separate near-boundary ring is diagnostic.
# Official references: macroplus/LanguageRef.3.14 (RAYRSI), .3.29 (FOR),
# .3.38/.3.45/.3.46/.3.47 (formatted file I/O), DatabaseRef.4.14 (last RSI).
function New-AL4RayWriteLine {
    param([string]$Tag,[string[]]$Expressions)
    $format=$Tag+' '+((@($Expressions|ForEach-Object {"'3e.20e'"})) -join ' ')
    return 'WRI U^AL4file Q"'+$format+'" '+($Expressions -join ' ')
}
function Get-AL4RayRms {
    param($Samples,[string]$X,[string]$Y)
    $a=@($Samples);if($a.Count -lt 2){return $null}
    $mx=0.0;$my=0.0
    foreach($r in $a){$mx+=[double]$r.$X;$my+=[double]$r.$Y}
    $mx/=$a.Count;$my/=$a.Count;$ss=0.0
    foreach($r in $a){$ss+=([double]$r.$X-$mx)*([double]$r.$X-$mx)+([double]$r.$Y-$my)*([double]$r.$Y-$my)}
    return [Math]::Sqrt($ss/$a.Count)
}
function Measure-AL4StructureRays {
    [CmdletBinding()]
    param($Cv,$Spec,$Prescription,[string]$Directory,[int]$RayRings=3,[int]$RayAngles=16)
    Assert-AL2Active
    $image=[int]$Prescription.image_surface;$last=$image-1
    $lastRefract=[int]$Prescription.lenses[-1].back_surface
    if($last -lt 2 -or $lastRefract -lt 2){throw 'STRUCTURE_RAY_PRESCRIPTION_INCOMPLETE'}
    if($Prescription.geometry_domain_verified -isnot [bool] -or -not $Prescription.geometry_domain_verified){throw 'STRUCTURE_RAY_UNSUPPORTED_GEOMETRY_DOMAIN'}
    $stop=[int]$Prescription.stop_surface;$stopRadius=[double]$Prescription.surfaces[$stop-1].clear_radius_mm
    if($stop -lt 1 -or $stop -ge $image -or $stopRadius -le 0){throw 'STRUCTURE_RAY_INVALID_PHYSICAL_STOP'}
    $hitTolerance=[Math]::Max(1e-6,1e-6*$stopRadius)
    $fields=@($Spec.fields_deg);$waves=@($Spec.wavelengths_nm)
    $RayRings=[Math]::Max(2,$RayRings);$RayAngles=[Math]::Max(8,$RayAngles)
    $samples=New-Object 'System.Collections.Generic.List[object]'
    for($ring=0;$ring -lt $RayRings;$ring++){
        $radius=[Math]::Sqrt(($ring+0.5)/$RayRings)
        for($angle=0;$angle -lt $RayAngles;$angle++){
            $az=2*[Math]::PI*($angle+0.5*($ring%2))/$RayAngles
            $samples.Add([pscustomobject]@{x=$radius*[Math]::Cos($az);y=$radius*[Math]::Sin($az);kind=0})
        }
    }
    # Edge rays target the physical stop, not a circle in the paraxial pupil.
    # Pupil aberration can clip a nominal EPD boundary without clipping a real
    # stop-edge ray. The independent area grid keeps every launched ray in its
    # denominator. The 1e-7 edge inset is only a numerical equality safeguard.
    for($angle=0;$angle -lt $RayAngles;$angle++){
        $az=2*[Math]::PI*$angle/$RayAngles
        $samples.Add([pscustomobject]@{x=(1-1e-7)*[Math]::Cos($az);y=(1-1e-7)*[Math]::Sin($az);kind=1})
    }
    foreach($y in @(-0.5,0.0,0.5)){$samples.Add([pscustomobject]@{x=0.0;y=$y;kind=2})}
    $sequence=Join-Path $Directory 'structure_rays.seq'
    $data=Join-Path $Directory 'structure_rays.dat'
    if(-not [IO.Directory]::Exists($Directory)){[void][IO.Directory]::CreateDirectory($Directory)}
    $lines=New-Object 'System.Collections.Generic.List[string]'
    $lines.Add('GBL NUM ^AL4file')
    $lines.Add('LCL NUM ^f ^w ^p ^s ^ok ^rer ^bls ^r ^dot ^mindot ^aoi ^aor ^minn ^pl ^pm ^pn ^cl ^cm ^cn ^norm ^minstep ^prevz ^nowz ^hiterr')
    $lines.Add('LCL NUM ^ray(4) ^px('+ $samples.Count +') ^py('+ $samples.Count +') ^kind('+ $samples.Count +')')
    $lines.Add('LCL NUM ^apx(5) ^apy(5)')
    $lines.Add('LCL NUM ^mx('+ $last +') ^mt('+ $last +') ^inm('+ $fields.Count +') ^inn('+ $fields.Count +')')
    $lines.Add('LCL NUM ^vz('+$image+')')
    $lines.Add('VER N')
    $lines.Add('OPE NEW U^AL4file '+(ConvertTo-AL2CodeVPath $data))
    $lines.Add((New-AL4RayWriteLine 'H' @([string]$fields.Count,[string]$waves.Count,[string]$samples.Count,[string]$last,[string]$lastRefract,'(CA)')))
    for($i=0;$i -lt $samples.Count;$i++){
        $j=$i+1;$sample=$samples[$i]
        $lines.Add('^px('+ $j +') == '+(Format-ALNumber $sample.x))
        $lines.Add('^py('+ $j +') == '+(Format-ALNumber $sample.y))
        $lines.Add('^kind('+ $j +') == '+$sample.kind)
    }
    for($i=0;$i -lt $fields.Count;$i++){
        $j=$i+1;$rad=[double]$fields[$i]*[Math]::PI/180
        $lines.Add('^inm('+ $j +') == '+(Format-ALNumber ([Math]::Sin($rad))))
        $lines.Add('^inn('+ $j +') == '+(Format-ALNumber ([Math]::Cos($rad))))
    }
    for($s=1;$s -le $image;$s++){$lines.Add('^vz('+$s+') == '+(Format-ALNumber ([double]$Prescription.surfaces[$s-1].z_vertex_mm)))}
    $lines.Add('^ray(3) == 0');$lines.Add('^ray(4) == 0')
    $lines.Add('FOR ^f 1 '+$fields.Count);$lines.Add('FOR ^w 1 '+$waves.Count)
    $lines.Add('FOR ^s 1 '+$last);$lines.Add('^mx(^s) == -1');$lines.Add('^mt(^s) == -1');$lines.Add('END FOR')
    $lines.Add('FOR ^p 1 '+$samples.Count)
    $lines.Add('^ray(1) == ^px(^p)');$lines.Add('^ray(2) == ^py(^p)')
    $lines.Add('IF ^kind(^p)=1')
    $lines.Add('^ray(1) == ^px(^p)*'+(Format-ALNumber $stopRadius));$lines.Add('^ray(2) == ^py(^p)*'+(Format-ALNumber $stopRadius))
    $lines.Add('^ok == RAYRSI(1,^w,^f,'+$stop+',^ray)')
    $lines.Add('ELS');$lines.Add('^ok == RAYRSI(1,^w,^f,0,^ray)');$lines.Add('END IF')
    $lines.Add('^rer == (RER)');$lines.Add('^bls == (BLS)')
    $lines.Add('IF ^ok=0 AND ^rer=0')
    $lines.Add('^hiterr == -1');$lines.Add('IF ^kind(^p)=1')
    $lines.Add('^hiterr == SQRTF(((X S'+$stop+')-^ray(1))**2+((Y S'+$stop+')-^ray(2))**2)');$lines.Add('END IF')
    $lines.Add('^mindot == 1');$lines.Add('^aoi == 0');$lines.Add('^aor == 0');$lines.Add('^minn == 1')
    $lines.Add('^minstep == 1.0e20');$lines.Add('^prevz == ^vz(1)+(Z S1)')
    $lines.Add('^pl == 0');$lines.Add('^pm == ^inm(^f)');$lines.Add('^pn == ^inn(^f)')
    $lines.Add('FOR ^s 1 '+$last)
    $lines.Add('^nowz == ^vz(^s)+(Z S^s)')
    $lines.Add('IF ^s>1');$lines.Add('^minstep == MINF(^minstep,^nowz-^prevz)');$lines.Add('END IF')
    $lines.Add('^prevz == ^nowz')
    $lines.Add('^r == SQRTF((X S^s)**2+(Y S^s)**2)')
    $lines.Add('^mx(^s) == MAXF(^mx(^s),^r)')
    $lines.Add('IF ^bls=0');$lines.Add('^mt(^s) == MAXF(^mt(^s),^r)');$lines.Add('END IF')
    $lines.Add('^norm == SQRTF((L S^s)**2+(M S^s)**2+(N S^s)**2)')
    $lines.Add('^cl == (L S^s)/MAXF(0.000000000001,^norm)')
    $lines.Add('^cm == (M S^s)/MAXF(0.000000000001,^norm)')
    $lines.Add('^cn == (N S^s)/MAXF(0.000000000001,^norm)')
    $lines.Add('^dot == ^pl*^cl+^pm*^cm+^pn*^cn')
    $lines.Add('^mindot == MINF(^mindot,^dot)')
    $lines.Add('^aoi == MAXF(^aoi,ABSF((AOI S^s)))')
    $lines.Add('^aor == MAXF(^aor,ABSF((AOR S^s)))')
    $lines.Add('^minn == MINF(^minn,^cn)')
    $lines.Add('^pl == ^cl');$lines.Add('^pm == ^cm');$lines.Add('^pn == ^cn')
    $lines.Add('END FOR')
    $lines.Add('^minstep == MINF(^minstep,^vz('+$image+')+(Z SI)-^prevz)')
    $lines.Add((New-AL4RayWriteLine 'R' @('^f','^w','^p','^kind(^p)','^ok','^rer','^bls','(X SI)','(Y SI)',"(X S$lastRefract)","(Y S$lastRefract)",'^mindot','^aoi','^aor','^minn','^minstep','^hiterr')))
    $lines.Add('IF ^w='+[int]$Spec.reference_index+' AND ^kind(^p)>0 AND ABSF(^px(^p))<0.0000001')
    $lines.Add('FOR ^s 1 '+$image)
    $lines.Add((New-AL4RayWriteLine 'P' @('^f','^w','^p','^s','(X S^s)','(Y S^s)','(Z S^s)','(L S^s)','(M S^s)','(N S^s)')))
    $lines.Add('END FOR');$lines.Add('END IF')
    $lines.Add('ELS')
    $lines.Add((New-AL4RayWriteLine 'R' @('^f','^w','^p','^kind(^p)','^ok','^rer','^bls','0','0','0','0','1','0','0','0','0','-1')))
    $lines.Add('END IF');$lines.Add('END FOR')
    $lines.Add('FOR ^s 1 '+$last)
    $lines.Add((New-AL4RayWriteLine 'E' @('^f','^w','^s','^mt(^s)','^mx(^s)','(MAV S^s)')))
    $lines.Add('END FOR');$lines.Add('END FOR');$lines.Add('END FOR')
    # Independently measure the on-axis physical aperture at four stop edges.
    # field_num=0 with relative field coordinates (0,0) avoids assuming F1=0.
    $edgeRadius=(1-1e-7)*$stopRadius
    $aperturePoints=@(@(0.0,0.0),@($edgeRadius,0.0),@((-$edgeRadius),0.0),@(0.0,$edgeRadius),@(0.0,(-$edgeRadius)))
    for($i=0;$i -lt 5;$i++){$j=$i+1;$lines.Add('^apx('+$j+') == '+(Format-ALNumber $aperturePoints[$i][0]));$lines.Add('^apy('+$j+') == '+(Format-ALNumber $aperturePoints[$i][1]))}
    $lines.Add('FOR ^p 1 5');$lines.Add('^ray(1) == ^apx(^p)');$lines.Add('^ray(2) == ^apy(^p)')
    $lines.Add('^ok == RAYRSI(1,'+[int]$Spec.reference_index+',0,'+$stop+',^ray)')
    $lines.Add('^rer == (RER)');$lines.Add('^bls == (BLS)');$lines.Add('IF ^ok=0 AND ^rer=0')
    $lines.Add((New-AL4RayWriteLine 'A' @('^p','^ok','^rer','^bls','^ray(1)','^ray(2)',"(X S$stop)","(Y S$stop)",'(X S1)','(Y S1)')))
    $lines.Add('ELS');$lines.Add((New-AL4RayWriteLine 'A' @('^p','^ok','^rer','^bls','^ray(1)','^ray(2)','0','0','0','0')))
    $lines.Add('END IF');$lines.Add('END FOR')
    $lines.Add((New-AL4RayWriteLine 'D' @([string]$fields.Count,[string]$waves.Count,[string]$samples.Count)))
    $lines.Add('CLO U^AL4file')
    $lines.Add('WRI "AUTOLENS_STRUCTURE_RAYS_COMPLETE"')
    [IO.File]::WriteAllText($sequence,($lines -join "`r`n"),$script:ALUtf8)
    try{
        $call=Invoke-AL2AsyncCommand -Cv $Cv -Text ('IN '+(ConvertTo-AL2CodeVPath $sequence)) -TimeoutSeconds 120
        $reply=$call.output
        if([string]$reply -notmatch 'AUTOLENS_STRUCTURE_RAYS_COMPLETE'){throw 'STRUCTURE_RAY_NATIVE_COMPLETION_MISSING'}
    }finally{try{[void]$Cv.Command('CLO U^AL4file')}catch{}}
    Assert-AL2Active
    $raw=New-Object 'System.Collections.Generic.List[object]'
    $envelopes=New-Object 'System.Collections.Generic.List[object]'
    $paths=New-Object 'System.Collections.Generic.List[object]'
    $physicalRows=New-Object 'System.Collections.Generic.List[object]'
    $header=$false;$footer=$false;$apertureMode=$null
    foreach($line in [IO.File]::ReadLines($data)){
        $parts=@($line.Trim() -split '\s+');if($parts.Count -lt 2){continue}
        $v=@();for($i=1;$i -lt $parts.Count;$i++){$v+=,(ConvertTo-ALNumber $parts[$i] 'structural ray data')}
        switch($parts[0]){
            'H'{$header=($v.Count -eq 6 -and [int]$v[0] -eq $fields.Count -and [int]$v[1] -eq $waves.Count -and [int]$v[2] -eq $samples.Count);$apertureMode=[int]$v[5]}
            'D'{$footer=($v.Count -eq 3 -and [int]$v[0] -eq $fields.Count -and [int]$v[1] -eq $waves.Count -and [int]$v[2] -eq $samples.Count)}
            'R'{
                if($v.Count -ne 17){throw 'STRUCTURE_RAY_ROW_SHAPE'}
                $raw.Add([pscustomobject]@{field=[int]$v[0];wave=[int]$v[1];sample=[int]$v[2];kind=[int]$v[3];ret=$v[4];rer=$v[5];bls=$v[6];image_x=$v[7];image_y=$v[8];exit_x=$v[9];exit_y=$v[10];min_dot=$v[11];aoi=$v[12];aor=$v[13];min_n=$v[14];min_step=$v[15];stop_hit_residual_mm=$(if($v[16] -ge 0){$v[16]}else{$null})})
            }
            'E'{
                if($v.Count -ne 6){throw 'STRUCTURE_RAY_ENVELOPE_SHAPE'}
                $excess=$null;if($v[4] -ge 0){$excess=$v[4]-$v[5]}
                $envelopes.Add([pscustomobject]@{field=[int]$v[0];wavelength_index=[int]$v[1];surface=[int]$v[2];max_transmitted_radius_mm=$(if($v[3] -ge 0){$v[3]}else{$null});max_unclipped_radius_mm=$(if($v[4] -ge 0){$v[4]}else{$null});clear_radius_mm=$v[5];aperture_excess_mm=$excess})
            }
            'P'{
                if($v.Count -ne 10){throw 'STRUCTURE_RAY_PATH_SHAPE'}
                $sn=[int]$v[3];$paths.Add([pscustomobject]@{field=[int]$v[0];wavelength_index=[int]$v[1];sample=[int]$v[2];surface=$sn;x_mm=$v[4];y_mm=$v[5];z_mm=$v[6]+[double]$Prescription.surfaces[$sn-1].z_vertex_mm;l=$v[7];m=$v[8];n=$v[9]})
            }
            'A'{
                if($v.Count -ne 10){throw 'STRUCTURE_PHYSICAL_APERTURE_ROW_SHAPE'}
                if($v[0] -lt 1 -or $v[0] -gt 5 -or $v[0] -ne [int]$v[0]){throw 'STRUCTURE_PHYSICAL_APERTURE_SAMPLE_ID'}
                $residual=$null;if($v[1] -eq 0 -and $v[2] -eq 0){$residual=[Math]::Sqrt(($v[6]-$v[4])*($v[6]-$v[4])+($v[7]-$v[5])*($v[7]-$v[5]))}
                $physicalRows.Add([pscustomobject]@{sample=[int]$v[0];direction=@('chief','+X','-X','+Y','-Y')[[int]$v[0]-1];ret=$v[1];rer=$v[2];bls=$v[3];stop_target_x_mm=$v[4];stop_target_y_mm=$v[5];stop_actual_x_mm=$v[6];stop_actual_y_mm=$v[7];stop_hit_residual_mm=$residual;first_surface_x_mm=$v[8];first_surface_y_mm=$v[9];entrance_radius_mm=$null})
            }
        }
    }
    $rows=New-Object 'System.Collections.Generic.List[object]'
    $complete=$header -and $footer -and $apertureMode -eq 1 -and $raw.Count -eq $fields.Count*$waves.Count*$samples.Count -and $envelopes.Count -eq $fields.Count*$waves.Count*$last
    $rayKeys=@{};$envelopeKeys=@{}
    foreach($rr in $raw){
        $key=[string]$rr.field+':'+$rr.wave+':'+$rr.sample
        if($rayKeys.ContainsKey($key) -or $rr.field -lt 1 -or $rr.field -gt $fields.Count -or $rr.wave -lt 1 -or $rr.wave -gt $waves.Count -or $rr.sample -lt 1 -or $rr.sample -gt $samples.Count){$complete=$false}
        elseif($rr.kind -ne $samples[$rr.sample-1].kind){$complete=$false}
        $rayKeys[$key]=$true
    }
    foreach($ee in $envelopes){
        $key=[string]$ee.field+':'+$ee.wavelength_index+':'+$ee.surface
        if($envelopeKeys.ContainsKey($key) -or $ee.field -lt 1 -or $ee.field -gt $fields.Count -or $ee.wavelength_index -lt 1 -or $ee.wavelength_index -gt $waves.Count -or $ee.surface -lt 1 -or $ee.surface -gt $last){$complete=$false}
        $envelopeKeys[$key]=$true
    }
    $traceMap=@{};foreach($rr in $raw){$traceMap[[string]$rr.field+':'+$rr.wave+':'+$rr.sample]=$rr}
    foreach($point in $paths){
        $rr=$traceMap[[string]$point.field+':'+$point.wavelength_index+':'+$point.sample]
        $point|Add-Member -NotePropertyName blocked_surface -NotePropertyValue ([int]$rr.bls)
    }
    for($f=1;$f -le $fields.Count;$f++){for($w=1;$w -le $waves.Count;$w++){
        $r=@($raw|Where-Object{$_.field -eq $f -and $_.wave -eq $w})
        $area=@($r|Where-Object{$_.kind -eq 0});$boundary=@($r|Where-Object{$_.kind -eq 1})
        $traced=@($r|Where-Object{$_.ret -eq 0 -and $_.rer -eq 0})
        $transmitted=@($traced|Where-Object{$_.bls -eq 0})
        $passed=@($area|Where-Object{$_.ret -eq 0 -and $_.rer -eq 0 -and $_.bls -eq 0})
        $fail=@($area|Where-Object{$_.ret -ne 0 -or $_.rer -ne 0})
        $block=@($area|Where-Object{$_.ret -eq 0 -and $_.rer -eq 0 -and $_.bls -ne 0})
        $edgePass=@($boundary|Where-Object{$_.ret -eq 0 -and $_.rer -eq 0 -and $_.bls -eq 0})
        $turn=$null;$aoi=$null;$aor=$null;$forward=$null;$advance=$null
        if($transmitted.Count -gt 0){
            $mindot=($transmitted|Measure-Object min_dot -Minimum).Minimum
            $turn=[Math]::Acos([Math]::Max(-1.0,[Math]::Min(1.0,[double]$mindot)))*180/[Math]::PI
            $aoi=($transmitted|Measure-Object aoi -Maximum).Maximum;$aor=($transmitted|Measure-Object aor -Maximum).Maximum
            $forward=($transmitted|Measure-Object min_n -Minimum).Minimum
            $advance=($transmitted|Measure-Object min_step -Minimum).Minimum
        }
        $missing=[Math]::Max(0,$RayRings*$RayAngles-$area.Count)
        $blockCounts=@{};$failCounts=@{};$boundaryBlockCounts=@{};$boundaryFailCounts=@{}
        foreach($rr in $block){$key=[string]$rr.bls;if(-not $blockCounts.ContainsKey($key)){$blockCounts[$key]=0};$blockCounts[$key]++}
        foreach($rr in $fail){$key=[string]$rr.rer;if($rr.rer -eq 0){$key=[string]$rr.ret};if(-not $failCounts.ContainsKey($key)){$failCounts[$key]=0};$failCounts[$key]++}
        foreach($rr in @($boundary|Where-Object{$_.ret -eq 0 -and $_.rer -eq 0 -and $_.bls -ne 0})){$key=[string]$rr.bls;if(-not $boundaryBlockCounts.ContainsKey($key)){$boundaryBlockCounts[$key]=0};$boundaryBlockCounts[$key]++}
        foreach($rr in @($boundary|Where-Object{$_.ret -ne 0 -or $_.rer -ne 0})){$key=[string]$rr.rer;if($rr.rer -eq 0){$key=[string]$rr.ret};if(-not $boundaryFailCounts.ContainsKey($key)){$boundaryFailCounts[$key]=0};$boundaryFailCounts[$key]++}
        $rows.Add([pscustomobject]@{field=$f;wavelength_index=$w;attempted=$RayRings*$RayAngles;accepted=$passed.Count;blocked=$block.Count;trace_failed=$fail.Count;measurement_errors=$missing;image_rms_radius_mm=(Get-AL4RayRms $passed 'image_x' 'image_y');exit_rms_radius_mm=(Get-AL4RayRms $passed 'exit_x' 'exit_y');max_turn_deg=$turn;max_aoi_deg=$aoi;max_aor_deg=$aor;min_forward_cosine=$forward;min_segment_axial_advance_mm=$advance;boundary_attempted=$RayAngles;boundary_accepted=$edgePass.Count;boundary_blocked=@($boundary|Where-Object{$_.ret -eq 0 -and $_.rer -eq 0 -and $_.bls -ne 0}).Count;boundary_trace_failed=@($boundary|Where-Object{$_.ret -ne 0 -or $_.rer -ne 0}).Count})
        $rows[$rows.Count-1]|Add-Member -NotePropertyName blocked_surface_counts -NotePropertyValue $blockCounts
        $rows[$rows.Count-1]|Add-Member -NotePropertyName failed_surface_counts -NotePropertyValue $failCounts
        $rows[$rows.Count-1]|Add-Member -NotePropertyName boundary_blocked_surface_counts -NotePropertyValue $boundaryBlockCounts
        $rows[$rows.Count-1]|Add-Member -NotePropertyName boundary_failed_surface_counts -NotePropertyValue $boundaryFailCounts
        $boundaryHit=@($boundary|Where-Object{$_.ret -eq 0 -and $_.rer -eq 0 -and $null -ne $_.stop_hit_residual_mm -and $_.stop_hit_residual_mm -le $hitTolerance})
        $rows[$rows.Count-1]|Add-Member -NotePropertyName boundary_stop_hit_verified -NotePropertyValue ([bool]($boundaryHit.Count -eq $RayAngles))
        $rows[$rows.Count-1]|Add-Member -NotePropertyName boundary_stop_hit_max_residual_mm -NotePropertyValue $(if($boundaryHit.Count -eq $RayAngles){($boundaryHit|Measure-Object stop_hit_residual_mm -Maximum).Maximum}else{$null})
    }}
    $chief=@($physicalRows|Where-Object{$_.sample -eq 1});$edges=@($physicalRows|Where-Object{$_.sample -gt 1})
    $physicalComplete=$physicalRows.Count -eq 5 -and @($physicalRows.sample|Select-Object -Unique).Count -eq 5 -and $chief.Count -eq 1 -and @($physicalRows|Where-Object{$_.ret -ne 0 -or $_.rer -ne 0 -or $_.bls -ne 0 -or $null -eq $_.stop_hit_residual_mm -or $_.stop_hit_residual_mm -gt $hitTolerance}).Count -eq 0
    if($chief.Count -eq 1){foreach($point in $edges){if($point.ret -eq 0 -and $point.rer -eq 0){$point.entrance_radius_mm=[Math]::Sqrt([Math]::Pow($point.first_surface_x_mm-$chief[0].first_surface_x_mm,2)+[Math]::Pow($point.first_surface_y_mm-$chief[0].first_surface_y_mm,2))}}}
    $diameterMin=$null;$diameterMax=$null;$fMin=$null;$fMax=$null
    if($physicalComplete -and @($edges|Where-Object{$null -eq $_.entrance_radius_mm -or $_.entrance_radius_mm -le 0}).Count -eq 0){
        $diameterMin=2*($edges|Measure-Object entrance_radius_mm -Minimum).Minimum;$diameterMax=2*($edges|Measure-Object entrance_radius_mm -Maximum).Maximum
        if($diameterMax-$diameterMin -gt [Math]::Max(1e-6,1e-5*$diameterMax)){$physicalComplete=$false}
        $nativeEfl=Get-AL2Number -Cv $Cv -Expression '(EFL Z1)';$fMin=[Math]::Abs($nativeEfl)/$diameterMax;$fMax=[Math]::Abs($nativeEfl)/$diameterMin
    }else{$physicalComplete=$false}
    $physical=[pscustomobject]@{complete=[bool]$physicalComplete;reference_wavelength_index=[int]$Spec.reference_index;nominal_epd_mm=[double]$Spec.entrance_pupil_mm;nominal_f_number=[double]$Spec.f_number;entrance_diameter_min_mm=$diameterMin;entrance_diameter_max_mm=$diameterMax;physical_f_number_min=$fMin;physical_f_number_max=$fMax;stop_hit_tolerance_mm=$hitTolerance;boundary_radius_fraction=1-1e-7;convention='On-axis chief plus four physical stop-edge rays at reference wavelength; real entrance diameter at the first vertex plane. Nominal paraxial F-number is recorded separately.';rows=@($physicalRows.ToArray())}
    $result=[pscustomobject]@{complete=[bool]$complete;backend='CODE V RAYRSI native Macro-PLUS batch';aperture_check_mode=$apertureMode;sampling=[pscustomobject]@{includes_pupil_boundary=$true;boundary_reference='physical_stop';boundary_stop_surface=$stop;boundary_stop_radius_mm=$stopRadius;boundary_stop_hit_tolerance_mm=$hitTolerance;boundary_radius_fraction=1-1e-7;field_indices=@(1..$fields.Count);wavelength_indices=@(1..$waves.Count);area_rings=$RayRings;azimuths=$RayAngles;rule='equal-area nominal entrance-pupil annulus midpoints around the real chief ray; separate physical stop-edge aiming ring and three meridional diagnostic rays; no vignetting compensation'};rows=@($rows.ToArray());surfaces=@($envelopes.ToArray());layout_rays=@($paths.ToArray());physical_aperture=$physical;native_data_path=$data;native_sequence_path=$sequence}
    return $result
}

function Write-AL4MeasuredLayout {
    param($Measurement,[string]$Path)
    $pres=$Measurement.Prescription;$rays=@($Measurement.Metrics.structure_rays.layout_rays)
    if($rays.Count -lt 2 -or @($pres.lenses).Count -lt 1){return $null}
    $zMin=[double]$pres.surfaces[0].z_vertex_mm;$zMax=[double]$pres.image_z_mm
    $span=[Math]::Max(0.1,$zMax-$zMin);$left=$zMin-0.12*$span;$right=$zMax+0.05*$span
    $height=0.1
    foreach($s in @($pres.surfaces)){if($null -ne $s.clear_radius_mm){$height=[Math]::Max($height,[double]$s.clear_radius_mm)}}
    foreach($r in $rays){$height=[Math]::Max($height,[Math]::Abs([double]$r.y_mm))}
    $height*=1.15
    $width=1100.0;$canvasHeight=620.0;$scale=[Math]::Min(1000.0/($right-$left),480.0/(2*$height))
    $x0=50.0+0.5*(1000.0-($right-$left)*$scale);$y0=325.0
    function X-AL4Svg([double]$z){return Format-ALNumber ($x0+($z-$left)*$scale)}
    function Y-AL4Svg([double]$y){return Format-ALNumber ($y0-$y*$scale)}
    function Point-AL4Svg([double]$z,[double]$y){return (X-AL4Svg $z)+','+(Y-AL4Svg $y)}
    $svg=New-Object Text.StringBuilder
    [void]$svg.AppendLine('<svg xmlns="http://www.w3.org/2000/svg" viewBox="0 0 1100 620" role="img" aria-label="Measured optical structure and native CODE V rays">')
    [void]$svg.AppendLine('<rect width="1100" height="620" fill="#fff"/>')
    $state=if($Measurement.structure.usable){'STRUCTURE CHECK PASSED'}else{'DIAGNOSTIC - STRUCTURE NOT USABLE'}
    [void]$svg.AppendLine('<text x="32" y="30" font-family="sans-serif" font-size="18" fill="#172b4d">'+$state+'</text>')
    [void]$svg.AppendLine('<text x="32" y="53" font-family="sans-serif" font-size="12" fill="#536780">Native CODE V RAYRSI intersections, reference wavelength; equal scales in mm. Blocked rays terminate at the first aperture.</text>')
    [void]$svg.AppendLine('<path d="M '+(X-AL4Svg $left)+' '+(Y-AL4Svg 0)+' L '+(X-AL4Svg $right)+' '+(Y-AL4Svg 0)+'" stroke="#94a3b8" stroke-width="1" stroke-dasharray="7 5" fill="none"/>')
    foreach($lens in @($pres.lenses)){
        $front=$pres.surfaces[[int]$lens.front_surface-1];$back=$pres.surfaces[[int]$lens.back_surface-1]
        $parts=New-Object 'System.Collections.Generic.List[string]';$valid=$true
        foreach($surfaceInfo in @(@($front,1),@($back,-1))){
            $s=$surfaceInfo[0];$direction=[int]$surfaceInfo[1];$radius=[double]$s.clear_radius_mm;$c=[double]$s.curvature_y_per_mm
            for($k=0;$k -le 64;$k++){
                $h=$direction*(-$radius+2*$radius*$k/64.0);$q=1-$c*$c*$h*$h
                if($q -le 0){$valid=$false;break}
                $z=[double]$s.z_vertex_mm+$c*$h*$h/(1+[Math]::Sqrt($q))
                $parts.Add((Point-AL4Svg $z $h))
            }
        }
        if($valid){[void]$svg.AppendLine('<polygon points="'+($parts -join ' ')+'" fill="#dbeafe" fill-opacity="0.65" stroke="#243b53" stroke-width="1.3"/>')}
        $center=0.5*([double]$front.z_vertex_mm+[double]$back.z_vertex_mm)
        [void]$svg.AppendLine('<text x="'+(X-AL4Svg $center)+'" y="560" text-anchor="middle" font-family="sans-serif" font-size="11" fill="#334155">L'+$lens.index+'</text>')
    }
    $stop=$pres.surfaces[[int]$pres.stop_surface-1];$stopZ=[double]$stop.z_vertex_mm;$stopRadius=[double]$stop.clear_radius_mm
    foreach($sign in @(-1,1)){
        [void]$svg.AppendLine('<path d="M '+(X-AL4Svg $stopZ)+' '+(Y-AL4Svg ($sign*$stopRadius))+' L '+(X-AL4Svg $stopZ)+' '+(Y-AL4Svg ($sign*$height*0.92))+'" stroke="#111827" stroke-width="3"/>')
    }
    [void]$svg.AppendLine('<text x="'+(X-AL4Svg $stopZ)+'" y="582" text-anchor="middle" font-family="sans-serif" font-size="11">STOP S'+$pres.stop_surface+'</text>')
    [void]$svg.AppendLine('<path d="M '+(X-AL4Svg $zMax)+' '+(Y-AL4Svg (-$height*0.9))+' L '+(X-AL4Svg $zMax)+' '+(Y-AL4Svg ($height*0.9))+'" stroke="#111827" stroke-width="1.5"/>')
    $palette=@('#dc2626','#ea580c','#16a34a','#0891b2','#2563eb','#9333ea','#be185d')
    foreach($group in @($rays|Group-Object field,wavelength_index,sample)){
        $points=@($group.Group|Sort-Object surface);$first=$points[0];$f=[int]$first.field;$block=[Math]::Abs([int]$first.blocked_surface)
        $theta=[double]$Measurement.Metrics.first_order.fields_deg[$f-1]*[Math]::PI/180
        $p=New-Object 'System.Collections.Generic.List[string]'
        $p.Add((Point-AL4Svg $left ([double]$first.y_mm+($left-[double]$first.z_mm)*[Math]::Tan($theta))))
        foreach($point in $points){
            $p.Add((Point-AL4Svg ([double]$point.z_mm) ([double]$point.y_mm)))
            if($block -gt 0 -and [int]$point.surface -ge $block){break}
        }
        $color=$palette[($f-1)%$palette.Count]
        [void]$svg.AppendLine('<polyline points="'+($p -join ' ')+'" fill="none" stroke="'+$color+'" stroke-width="1.05" opacity="0.85"/>')
    }
    [void]$svg.AppendLine('<text x="32" y="607" font-family="sans-serif" font-size="12" fill="#536780">EFL '+(Format-ALNumber ([double]$Measurement.Metrics.first_order.efl_mm))+' mm; TTL '+(Format-ALNumber ([double]$Measurement.Metrics.geometry.ttl_mm))+' mm. This plot does not certify final image quality or tolerances.</text>')
    [void]$svg.AppendLine('</svg>')
    [IO.File]::WriteAllText($Path,$svg.ToString(),$script:ALUtf8)
    return $Path
}
