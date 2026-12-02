# AutoLens 0.4 - native-measurement report, Windows PowerShell 5.1.
# No CODE V calls. The diagram uses measured sphere geometry only; no rays are
# invented. All report data are also written to a sibling *.data.json file.

function Get-AL2RValue {
    param($Object,[string]$Path,$Default=$null)
    $value=$Object
    foreach($part in $Path.Split('.')) {
        if($null -eq $value){return $Default}
        if($value -is [System.Collections.IDictionary]) {
            if(-not $value.Contains($part)){return $Default};$value=$value[$part]
        } else {
            $property=$value.PSObject.Properties[$part]
            if($null -eq $property){return $Default};$value=$property.Value
        }
    }
    return $value
}
function ConvertTo-AL2RHtml($Value) { return [Net.WebUtility]::HtmlEncode([string]$Value) }
function Test-AL2RFinite($Value) {
    if($null -eq $Value -or $Value -is [bool] -or $Value -is [array]){return $false}
    try{$n=[double]$Value;return (-not [double]::IsNaN($n) -and -not [double]::IsInfinity($n))}catch{return $false}
}
function Format-AL2RNumber($Value,[string]$Format='G7') {
    if(-not (Test-AL2RFinite $Value)){return '—'}
    return ([double]$Value).ToString($Format,[Globalization.CultureInfo]::InvariantCulture)
}
function Format-AL2RValue($Value) {
    if($null -eq $Value){return '未给定 / 未得到'}
    if($Value -is [bool]){if($Value){return '是'}else{return '否'}}
    if($Value -is [string]){return ConvertTo-AL2RHtml $Value}
    if(Test-AL2RFinite $Value){return ConvertTo-AL2RHtml (Format-AL2RNumber $Value)}
    if($Value -is [array]){return (@($Value|ForEach-Object{Format-AL2RValue $_}) -join ', ')}
    return ConvertTo-AL2RHtml ([string]($Value|ConvertTo-Json -Depth 8 -Compress))
}
function Get-AL2RStatus([string]$Status) {
    $map=@{
        feasible=@('已定量验收项通过','good',0);pass=@('通过','good',0);passed=@('通过','good',0)
        conditional=@('有条件结论','conditional',1);partially_verified=@('部分验证','partial',2)
        not_evaluated=@('未完成评价','partial',2);unspecified=@('指标未给定','muted',3)
        constraint_failed=@('约束未满足','bad',4);fail=@('不通过','bad',4)
        usable=@('结构可用','good',0);structure_unusable=@('结构不可用 / 仅诊断','bad',5)
        structure_not_evaluated=@('结构未完成评价 / 仅诊断','partial',6)
        compute_failed=@('计算未完成','bad',5);failed=@('失败','bad',5)
        completed=@('运行结束','neutral',6);cancelled=@('已取消','partial',6)
        budget_exhausted=@('达到预算','partial',6);running=@('运行中','neutral',6)
    }
    if($map.ContainsKey($Status)){return $map[$Status]}
    if([string]::IsNullOrWhiteSpace($Status)){return @('状态未提供','muted',7)}
    return @($Status,'muted',7)
}
function Get-AL2RBadge([string]$Status) {
    $s=Get-AL2RStatus $Status
    return '<span class="badge '+$s[1]+'" title="'+(ConvertTo-AL2RHtml $Status)+'">'+(ConvertTo-AL2RHtml $s[0])+'</span>'
}
function Test-AL2RConstraintFailed($Constraint) {
    return ([string]$Constraint.status -eq 'fail' -or ((Test-AL2RFinite $Constraint.violation) -and [double]$Constraint.violation -gt 0))
}
function Get-AL2RCandidateState($Candidate,$Selection=$null) {
    $status=[string](Get-AL2RValue $Candidate 'status' '')
    $constraints=@(Get-AL2RValue $Candidate 'measurement.Constraints' @())
    $fails=@($constraints|Where-Object{Test-AL2RConstraintFailed $_}).Count
    $conditional=@($constraints|Where-Object{$_.status -eq 'conditional' -and -not (Test-AL2RConstraintFailed $_)}).Count
    $missing=@($constraints|Where-Object{$_.status -eq 'not_evaluated'}).Count
    $errors=@(Get-AL2RValue $Candidate 'errors' @())+@(Get-AL2RValue $Candidate 'measurement.Errors' @())
    $effective=if($null -ne $Selection){[string]$Selection.status}else{$status}
    $usable=$false;$opticalStatus='partially_verified';$structureStatus='not_evaluated'
    if($null -ne $Selection){
        $usable=($Selection.usable_seed -is [bool] -and $Selection.usable_seed)
        $structureStatus=[string]$Selection.structure_status;$opticalStatus=[string]$Selection.optical_status
    }else{
        # Historical standalone reports have no proof of the new structure gate.
        $structure=Get-AL2RValue $Candidate 'measurement.structure'
        $flag=Get-AL2RValue $structure 'usable'
        $label=[string](Get-AL2RValue $structure 'status' '')
        $violations=@(Get-AL2RValue $structure 'violations' @())
        if($flag -is [bool] -and $flag -and $label -eq 'usable' -and $violations.Count -eq 0){$structureStatus='usable';$usable=$true}
        elseif($flag -is [bool] -and -not $flag -and $label -notin @('not_evaluated','structure_not_evaluated','unknown','unsupported')){$structureStatus='unusable'}
        if($effective -eq 'compute_failed'){$usable=$false}
        elseif($structureStatus -eq 'unusable'){$effective='structure_unusable'}
        elseif(-not $usable){$effective='structure_not_evaluated'}
    }
    if($fails -gt 0){$opticalStatus='constraint_failed'}
    if($effective -notin @('structure_unusable','structure_not_evaluated','compute_failed')){
        if([string]::IsNullOrWhiteSpace([string](Get-AL2RValue $Candidate 'files.lens' ''))){$effective='compute_failed';$usable=$false}
        elseif($fails -gt 0){$effective='constraint_failed'}
        elseif($errors.Count -gt 0 -and -not [bool](Get-AL2RValue $Candidate 'measurement.Metrics.measurement_complete' $false)){$effective='compute_failed';$usable=$false}
    }
    if($effective -in @('feasible','pass','passed')) {
        $verified=$true
        foreach($path in @('verification.completed','verification.sequence_roundtrip','verification.sampling_converged')){
            $flag=Get-AL2RValue $Candidate $path
            if($flag -isnot [bool] -or -not $flag){$verified=$false}
        }
        if($constraints.Count -eq 0 -or $missing -gt 0 -or -not $verified){$effective='partially_verified'}
        elseif($conditional -gt 0){$effective='conditional'}
    }
    $order=Get-AL2RStatus $effective
    return [pscustomobject]@{status=$effective;original=$status;rank=$order[2];structure_status=$structureStatus;usable_seed=$usable;recommendable=($usable -and $effective -ne 'compute_failed');optical_status=$opticalStatus;optical_feasible=($usable -and $effective -in @('feasible','pass','passed'));failed=$fails;conditional=$conditional;missing=$missing;unspecified=@($constraints|Where-Object{$_.status -eq 'unspecified'}).Count;passes=@($constraints|Where-Object{$_.status -eq 'pass' -and -not (Test-AL2RConstraintFailed $_)}).Count}
}
function Get-AL2RHref {
    param([string]$Path,[switch]$Source)
    if([string]::IsNullOrWhiteSpace($Path) -or $Path -match '[\x00-\x1F]'){return $null}
    $p=$Path.Replace('\','/')
    if($Source -and $p -match '^https?://'){return ConvertTo-AL2RHtml $p}
    if($p -match '^[A-Za-z]:/') {
        if(-not $Source){return $null}
        return 'file:///'+$p.Substring(0,2)+'/'+((@($p.Substring(3).Split('/')|ForEach-Object{[Uri]::EscapeDataString($_)})) -join '/')
    }
    if($p.StartsWith('/')) {
        if(-not $Source){return $null}
        return 'file://'+((@($p.Split('/')|ForEach-Object{[Uri]::EscapeDataString($_)})) -join '/')
    }
    if($p -match '^[A-Za-z][A-Za-z0-9+.-]*:' -or @($p.Split('/')|Where-Object{$_ -eq '..'}).Count -gt 0){return $null}
    return ((@($p.Split('/')|ForEach-Object{[Uri]::EscapeDataString($_)})) -join '/')
}
function Get-AL2RLink {
    param([string]$Path,[string]$Label,[switch]$Source)
    $href=Get-AL2RHref $Path -Source:$Source
    if($null -eq $href){return '<span class="muted-text">'+(ConvertTo-AL2RHtml $Label)+'：未提供可用路径</span>'}
    return '<a href="'+$href+'" download>'+ (ConvertTo-AL2RHtml $Label)+'</a>'
}
function Get-AL2RMessagesHtml {
    param($Values,[string]$Class='')
    $items=@($Values|Where-Object{$null -ne $_ -and [string]$_ -ne ''}|Select-Object -Unique)
    if($items.Count -eq 0){return ''}
    $html='<ul class="messages '+$Class+'">'
    foreach($item in $items){$html+='<li>'+ (Format-AL2RValue $item)+'</li>'}
    return $html+'</ul>'
}
function Get-AL4RSourceDiagnosticsHtml {
    param($SourceSummary)
    if($null -eq $SourceSummary){return ''}
    $path=[string](Get-AL2RValue $SourceSummary 'generation_diagnostics_path' '')
    $reasons=@(@(Get-AL2RValue $SourceSummary 'generation_reasons' @())+@(Get-AL2RValue $SourceSummary 'generation_error' '')|Where-Object{-not [string]::IsNullOrWhiteSpace([string]$_)}|Select-Object -Unique)
    if(-not $path -and $reasons.Count -eq 0){return ''}
    $generated=Get-AL2RValue $SourceSummary 'generated' 0;$queued=Get-AL2RValue $SourceSummary 'queued' 0
    $s='<div class="notice'+$(if([int]$generated -eq 0){' warning'}else{''})+'"><strong>生成与来源诊断</strong><p>生成器接纳 '+(ConvertTo-AL2RHtml $generated)+' 个初始处方；本轮排队 '+(ConvertTo-AL2RHtml $queued)+' 个来源。此数量尚不代表 CODE V 验收通过。</p>'
    if($reasons.Count -gt 0){
        $short=@($reasons|Select-Object -First 5|ForEach-Object{$text=[string]$_;if($text.Length -gt 600){$text.Substring(0,600)+'…'}else{$text}})
        $s+=Get-AL2RMessagesHtml $short
        if($reasons.Count -gt 5){$s+='<p class="caption">另有 '+($reasons.Count-5)+' 类原因；完整记录见生成诊断 JSON。</p>'}
    }
    if($path){$s+='<p>'+(Get-AL2RLink $path '查看完整生成诊断 JSON')+'</p>'}
    return $s+'</div>'
}
function Get-AL2RSearchQueueHtml {
    param($SourceSummary)
    $duplicates = Get-AL2RValue $SourceSummary 'duplicate_sources_skipped'
    if ($null -eq $duplicates) { return '' }
    $queue = @(Get-AL2RValue $SourceSummary 'queue_selection' @())
    $restarts = @($queue | Where-Object { $_.variant_index -gt 0 }).Count
    $html = '<details open><summary>多起点搜索与精修</summary><p>已跳过重复来源 '+(ConvertTo-AL2RHtml $duplicates)+' 条。本轮计划计算 '+($queue.Count - $restarts)+' 个基础起点、'+$restarts+' 个材料重启。</p>'
    $refinement = Get-AL2RValue $SourceSummary 'refinement'
    $rounds = @{}
    if ($null -ne $refinement) {
        $html += '<p>精修轮数已用 '+(ConvertTo-AL2RHtml $refinement.rounds_attempted)+' / '+(ConvertTo-AL2RHtml $refinement.round_budget)+'。</p>'
        foreach ($item in $refinement.candidates) { $rounds[$item.id] = $item.rounds_attempted }
    }
    if ($queue.Count -gt 0) {
        $origins = @{seed_files='指定文件';discovered_seed='发现的种子';catalog='静态库';generator='生成器';material_restart='材料重启'}
        $html += '<div class="table-scroll"><table><thead><tr><th>排队顺序</th><th>来源</th><th>起点 ID</th><th>材料重启序号</th><th>实际精修轮数</th></tr></thead><tbody>'
        foreach ($row in $queue) {
            $origin = $origins[[string]$row.origin]
            if (-not $origin) { $origin = $row.origin }
            $used = if ($null -eq $refinement) { '—' } else { [int]$rounds[$row.id] }
            $variant = if ($row.variant_index -gt 0) { $row.variant_index } else { '—' }
            $cells = @($row.slot,$origin,$row.base_id,$variant,$used) | ForEach-Object { '<td>'+ (ConvertTo-AL2RHtml $_) +'</td>' }
            $html += '<tr>'+($cells -join '')+'</tr>'
        }
        $html += '</tbody></table></div>'
    }
    return $html+'</details>'
}
function Get-AL2RObjectTable {
    param($Object)
    if($null -eq $Object){return '<p class="muted-text">未提供。</p>'}
    $pairs=@()
    if($Object -is [System.Collections.IDictionary]){foreach($key in $Object.Keys){$pairs+=,[pscustomobject]@{Name=[string]$key;Value=$Object[$key]}}}
    else{$pairs=@($Object.PSObject.Properties)}
    $s='<table class="compact"><tbody>'
    foreach($p in $pairs){if($p.Value -is [array] -and $p.Value.Count -gt 20){$s+='<tr><th>'+(ConvertTo-AL2RHtml $p.Name)+'</th><td>共 '+$p.Value.Count+' 项；完整值见 JSON。</td></tr>'}else{$s+='<tr><th>'+(ConvertTo-AL2RHtml $p.Name)+'</th><td>'+(Format-AL2RValue $p.Value)+'</td></tr>'}}
    return $s+'</tbody></table>'
}
function Get-AL2RTradeoffHtml($Tradeoff) {
    if ($null -eq $Tradeoff) { return '' }
    $rows = @($Tradeoff.front)
    if ($rows.Count -eq 0) {
        return '<p class="caption">暂无同时通过独立复核、光学验收并具备可比总长和全场 RMS 数据的候选。</p>'
    }
    $html = '<h3>总长与最差场波前 RMS</h3><p class="caption">在 '+(ConvertTo-AL2RHtml $Tradeoff.eligible_count)+' 个可比的验收通过候选中，下列处方各自在总长或像质上保留优势。两项均取越小越好。RMS 取同一请求、相同复核采样下各场多色波前误差的最大值。指标完全相同的候选并列。</p>'
    $html += '<div class="table-scroll"><table><thead><tr><th>候选 ID</th><th>总长 / mm</th><th>最差场 RMS / waves</th></tr></thead><tbody>'
    foreach ($row in $rows) {
        $html += '<tr><th>'+(ConvertTo-AL2RHtml $row.id)+'</th><td>'+(Format-AL2RNumber $row.ttl_mm)+'</td><td>'+(Format-AL2RNumber $row.worst_field_rms_waves)+'</td></tr>'
    }
    return $html+'</tbody></table></div>'
}
function Get-AL2RConstraintHtml {
    param($Constraints)
    $rows=@($Constraints)
    if($rows.Count -eq 0){return '<p class="notice warning">没有原生约束评价；不能从生成器的近轴预筛或几何代理判断设计合格。</p>'}
    $sorted=@($rows|Sort-Object @{Expression={if(Test-AL2RConstraintFailed $_){0}else{switch([string]$_.status){'conditional'{1};'not_evaluated'{2};'unspecified'{3};default{4}}}}},path)
    $s='<div class="table-scroll"><table class="constraints"><thead><tr><th>要求 / 路径</th><th>实际值</th><th>目标 / 界限</th><th>单位</th><th>结果</th><th>定义与条件</th></tr></thead><tbody>'
    foreach($row in $sorted){
        $badge=Get-AL2RBadge ([string]$row.status)
        if((Test-AL2RConstraintFailed $row) -and $row.status -ne 'fail'){
            $badge='<span class="badge bad" title="positive normalized violation">数值不通过</span>'
            if($row.status -eq 'conditional'){$badge+=' '+(Get-AL2RBadge 'conditional')}
        }
        $s+='<tr><th><code>'+(ConvertTo-AL2RHtml $row.path)+'</code></th><td>'+(Format-AL2RValue $row.actual)+'</td><td>'+(Format-AL2RValue $row.target)+'</td><td>'+(ConvertTo-AL2RHtml $row.unit)+'</td><td>'+$badge+'</td><td class="context">'+(ConvertTo-AL2RHtml $row.context)+'</td></tr>'
    }
    return $s+'</tbody></table></div>'
}
function Get-AL4RStructureHtml {
    param($Measurement,$State,$Penalty=$null)
    $structure=Get-AL2RValue $Measurement 'structure'
    if($null -eq $structure){return '<p class="notice warning">此记录缺少结构门禁证据（可能来自旧版本）。原有光学结果仍保留；不能据此确认它是可用初始结构，也不列入推荐下载。</p>'}
    $s='<p class="notice">结构门禁是单独列出的初始化与工程策略，不替换原始正式指标。关闭额外工程偏好时，基础几何、实体光阑及完整光束证据门禁仍执行。生成器规划的最少片数不用于拒绝已有低片数好结构。</p>'
    $actualPolicy=[ordered]@{}
    foreach($key in @('architecture_requested','architecture_actual','stop_position_actual')){$value=Get-AL2RValue $structure $key;if($null -ne $value){$actualPolicy[$key]=$value}}
    if($actualPolicy.Count -gt 0){$s+=(Get-AL2RObjectTable $actualPolicy)+'<p class="caption">实际构型来自本候选模板和实测检查；unclassified 表示未分类，template_not_retained 表示实际结构不再保持该模板。不会用自动计划的第一个家族替代实际结构。</p>'}
    $checks=@(Get-AL2RValue $structure 'checks' @())
    if($checks.Count -gt 0){$s+=Get-AL2RConstraintHtml $checks}
    else{$s+='<p class="notice warning">未给出逐项结构检查；请查看诊断原因和原始测量证据。</p>'}
    $violations=@(Get-AL2RValue $structure 'violations' @())
    if($violations.Count -gt 0){$s+='<details open><summary>结构不可用或未确认的原因 · '+$violations.Count+'</summary>'+(Get-AL2RMessagesHtml $violations 'error-list')+'</details>'}
    $s+='<details><summary>本候选实际结构限制与证据范围</summary>'+(Get-AL2RObjectTable (Get-AL2RValue $structure 'limits'))
    $evidence=Get-AL2RValue $structure 'evidence';$summary=[ordered]@{}
    foreach($key in @('scope','sampling','architecture','stop','powers','native_data_path')){$value=Get-AL2RValue $evidence $key;if($null -ne $value){$summary[$key]=$value}}
    $s+=(Get-AL2RObjectTable $summary)+'<p class="caption">所有逐光线和逐表面证据保存在完整测量 JSON；diagnostic 项只作说明，不作为硬失败。结构可用不等于 MTF、畸变、公差或温度指标通过。</p></details>'
    if($null -ne $Penalty){$s+='<details><summary>结构修复评分分量 · '+(Format-AL2RNumber $Penalty.score)+'</summary><p class="caption">有限正归一化违约量的平方，每项最多 25 分；无数值的明确失败或缺证据硬项各 1 分。同路径只计一次。此分量只帮助诊断修复，不放宽结构门禁。</p>'+(Get-AL2RMessagesHtml @($Penalty.components))+'</details>'}
    $s+=Get-AL2RMessagesHtml @(Get-AL2RValue $structure 'warnings' @())
    return $s
}
function Get-AL2RSpherePoints {
    param($Surface,[double]$Radius,[double]$Scale,[double]$XOrigin,[double]$YOrigin,[switch]$Reverse)
    $c=[double](Get-AL2RValue $Surface 'curvature_y_per_mm' 0);$z=[double]$Surface.z_vertex_mm
    if([math]::Abs($c*$Radius) -ge 1){return $null}
    $points=New-Object 'System.Collections.Generic.List[string]'
    for($j=0;$j -le 64;$j++) {
        $fraction=$j/64.0;if($Reverse){$fraction=1-$fraction}
        $y=-$Radius+2*$Radius*$fraction
        $sag=0.0;if([math]::Abs($c) -gt 1e-16){$sag=$c*$y*$y/(1+[math]::Sqrt(1-$c*$c*$y*$y))}
        $points.Add((Format-AL2RNumber ($XOrigin+($z+$sag)*$Scale) '0.###')+','+(Format-AL2RNumber ($YOrigin-$y*$Scale) '0.###'))
    }
    return $points.ToArray() -join ' '
}
function Get-AL2RLayoutSvg {
    param($Prescription)
    $surfaces=@(Get-AL2RValue $Prescription 'surfaces' @())
    $lenses=@(Get-AL2RValue $Prescription 'lenses' @())
    $imageZ=Get-AL2RValue $Prescription 'image_z_mm'
    if($surfaces.Count -eq 0 -or -not (Test-AL2RFinite $imageZ)){return '<p class="muted-text">原生处方未完整读出，无法绘制结构。</p>'}
    $physical=@($surfaces|Where-Object{(Test-AL2RFinite $_.clear_radius_mm) -and (Test-AL2RFinite $_.z_vertex_mm) -and [double]$_.clear_radius_mm -gt 0})
    if($physical.Count -eq 0){return '<p class="muted-text">缺少实测有效口径，无法绘制球面轮廓。</p>'}
    $rmax=[double](($physical|Measure-Object clear_radius_mm -Maximum).Maximum)
    $zMin=[math]::Min(0,[double](($physical|Measure-Object z_vertex_mm -Minimum).Minimum))
    $zMax=[math]::Max([double]$imageZ,[double](($physical|Measure-Object z_vertex_mm -Maximum).Maximum))
    # Include spherical sag in bounds; the x and y scale are identical.
    foreach($s in $physical){$c=[double]$s.curvature_y_per_mm;$r=[double]$s.clear_radius_mm;if([math]::Abs($c*$r) -lt 1){$sag=$c*$r*$r/(1+[math]::Sqrt(1-$c*$c*$r*$r));$zMin=[math]::Min($zMin,[double]$s.z_vertex_mm+$sag);$zMax=[math]::Max($zMax,[double]$s.z_vertex_mm+$sag)}}
    $scale=[math]::Min(892/[math]::Max(1,$zMax-$zMin),260/[math]::Max(1,2*$rmax))
    $x0=54-$zMin*$scale+(892-($zMax-$zMin)*$scale)/2;$y0=166.0
    $svg='<svg class="layout" viewBox="0 0 1000 360" role="img" aria-label="原生处方的有效口径内球面轮廓，不含虚构光线"><title>实际处方；横纵坐标使用相同毫米比例</title><line class="axis" x1="32" y1="166" x2="968" y2="166"/>'
    $byNumber=@{};foreach($s in $surfaces){$byNumber[[int]$s.number]=$s}
    foreach($lens in $lenses) {
        $front=$byNumber[[int]$lens.front_surface];$back=$byNumber[[int]$lens.back_surface]
        if($null -eq $front -or $null -eq $back -or -not [bool]$front.is_spherical -or -not [bool]$back.is_spherical){continue}
        $r=[math]::Min([double]$front.clear_radius_mm,[double]$back.clear_radius_mm)
        $a=Get-AL2RSpherePoints $front $r $scale $x0 $y0
        $b=Get-AL2RSpherePoints $back $r $scale $x0 $y0 -Reverse
        if($null -ne $a -and $null -ne $b){$svg+='<polygon class="glass" points="'+$a+' '+$b+'"><title>镜片 '+$lens.index+' / '+(ConvertTo-AL2RHtml $lens.material)+'；仅填充两面的共同有效口径</title></polygon>'}
    }
    $omitted=0
    foreach($s in $physical) {
        if(-not [bool]$s.is_spherical){$omitted++;continue}
        $points=Get-AL2RSpherePoints $s ([double]$s.clear_radius_mm) $scale $x0 $y0
        if($null -eq $points){$omitted++;continue}
        $c=[double]$s.curvature_y_per_mm;$radiusText=if([math]::Abs($c) -lt 1e-16){'平面'}else{Format-AL2RNumber (1/$c)}
        $isRefracting=[bool]$s.is_glass_after
        if($byNumber.ContainsKey([int]$s.number-1) -and [bool]$byNumber[[int]$s.number-1].is_glass_after){$isRefracting=$true}
        $class=if($isRefracting){'surface'}else{'dummy'}
        $svg+='<polyline class="'+$class+'" points="'+$points+'"><title>S'+$s.number+'：z='+(Format-AL2RNumber $s.z_vertex_mm)+' mm；R='+$radiusText+' mm；有效半径='+(Format-AL2RNumber $s.clear_radius_mm)+' mm；后介质 '+(ConvertTo-AL2RHtml $s.material_after)+'</title></polyline>'
        if([bool]$s.is_stop) {
            $x=$x0+[double]$s.z_vertex_mm*$scale;$r=[double]$s.clear_radius_mm*$scale;$outer=[math]::Min(130,$r+16)
            $svg+='<path class="stop" d="M '+(Format-AL2RNumber $x '0.###')+' '+(Format-AL2RNumber ($y0-$outer) '0.###')+' V '+(Format-AL2RNumber ($y0-$r) '0.###')+' M '+(Format-AL2RNumber $x '0.###')+' '+(Format-AL2RNumber ($y0+$r) '0.###')+' V '+(Format-AL2RNumber ($y0+$outer) '0.###')+'"/><text class="svg-label" x="'+(Format-AL2RNumber $x '0.###')+'" y="316" text-anchor="middle">光阑 S'+$s.number+'</text>'
        }
    }
    foreach($mid in @(Get-AL2RValue $Prescription 'intermediate_images' @())) {
        if(Test-AL2RFinite $mid.z_mm){$x=Format-AL2RNumber ($x0+[double]$mid.z_mm*$scale) '0.###';$svg+='<line class="intermediate" x1="'+$x+'" x2="'+$x+'" y1="48" y2="286"/><text class="svg-label" x="'+$x+'" y="30" text-anchor="middle">近轴中间像</text>'}
    }
    $ix=Format-AL2RNumber ($x0+[double]$imageZ*$scale) '0.###'
    $svg+='<line class="image-plane" x1="'+$ix+'" x2="'+$ix+'" y1="70" y2="270"/><text class="svg-label" x="'+$ix+'" y="296" text-anchor="middle">共同像面</text>'
    for($k=0;$k -le 4;$k++){$z=$zMin+($zMax-$zMin)*$k/4;$x=Format-AL2RNumber ($x0+$z*$scale) '0.###';$svg+='<text class="tick" x="'+$x+'" y="342" text-anchor="middle">'+(Format-AL2RNumber $z '0.0')+' mm</text>'}
    $svg+='</svg><p class="caption">横纵坐标同尺度；使用实测顶点坐标、曲率和有效半口径。填色仅覆盖相邻玻璃面的共同有效口径，不代表镜坯、镜筒或装配边界。中间像标记来自近轴计算，实光线验证另见约束表。未绘制光线。</p>'
    if($omitted -gt 0){$svg+='<p class="notice warning">'+$omitted+' 个面为非球面或超出实球面定义域，已省略其轮廓；未以球面替代。</p>'}
    return $svg
}
function Get-AL2RMtfPlot {
    param($Rows,[string]$Label)
    $all=@($Rows);$freqs=@($all|ForEach-Object{$_.frequency_lp_per_mm}|Where-Object{Test-AL2RFinite $_}|Sort-Object -Unique)
    if($freqs.Count -eq 0){return '<p class="muted-text">无频率数据。</p>'}
    $xmax=[math]::Max(1e-9,[double]$freqs[-1]);$left=42.0;$top=22.0;$w=276.0;$h=138.0
    $svg='<figure class="mtf-plot"><figcaption>'+(ConvertTo-AL2RHtml $Label)+'</figcaption><svg viewBox="0 0 340 218" role="img" aria-label="'+(ConvertTo-AL2RHtml $Label)+' 的MTF曲线"><title>只连接已得到的有效频率点；缺测不填零，不补造零频点。</title>'
    for($k=0;$k -le 5;$k++){$v=$k/5.0;$y=$top+$h*(1-$v);$svg+='<line class="grid" x1="42" x2="318" y1="'+(Format-AL2RNumber $y '0.##')+'" y2="'+(Format-AL2RNumber $y '0.##')+'"/><text class="tick" x="34" y="'+(Format-AL2RNumber ($y+4) '0.##')+'" text-anchor="end">'+(Format-AL2RNumber $v '0.0')+'</text>'}
    foreach($freq in $freqs){$x=$left+$w*[double]$freq/$xmax;$svg+='<text class="tick" x="'+(Format-AL2RNumber $x '0.##')+'" y="181" text-anchor="middle">'+(Format-AL2RNumber $freq '0.##')+'</text>'}
    $svg+='<text class="tick" x="180" y="207" text-anchor="middle">空间频率 / lp·mm⁻¹</text>'
    foreach($component in @('RAD','TAN')) {
        foreach($metric in @('optical_mtf','system_mtf')) {
            $segment=New-Object 'System.Collections.Generic.List[string]'
            $color=if($component -eq 'RAD'){'#176b8f'}else{'#d36b2c'}
            $dash=if($metric -eq 'system_mtf'){' stroke-dasharray="5 3"'}else{''}
            $name=if($metric -eq 'system_mtf'){'系统'}else{'光学'}
            foreach($row in @($all|Where-Object{$_.component -eq $component}|Sort-Object frequency_lp_per_mm)) {
                $value=Get-AL2RValue $row $metric
                $valid=[bool]$row.valid -and (Test-AL2RFinite $value) -and [double]$value -ge 0 -and [double]$value -le 1.000001
                if(-not $valid){if($segment.Count -gt 1){$svg+='<polyline fill="none" stroke="'+$color+'" stroke-width="2"'+$dash+' points="'+($segment -join ' ')+'"/>'};$segment.Clear();continue}
                $x=$left+$w*[double]$row.frequency_lp_per_mm/$xmax;$y=$top+$h*(1-[double]$value)
                $pair=(Format-AL2RNumber $x '0.###')+','+(Format-AL2RNumber $y '0.###');$segment.Add($pair)
                $svg+='<circle cx="'+(Format-AL2RNumber $x '0.###')+'" cy="'+(Format-AL2RNumber $y '0.###')+'" r="2.4" fill="'+$color+'"><title>'+$name+' '+$component+'；'+(Format-AL2RNumber $row.frequency_lp_per_mm)+' lp/mm：'+(Format-AL2RNumber $value 'G15')+'</title></circle>'
            }
            if($segment.Count -gt 1){$svg+='<polyline fill="none" stroke="'+$color+'" stroke-width="2"'+$dash+' points="'+($segment -join ' ')+'"/>'}
        }
    }
    return $svg+'</svg></figure>'
}
function Get-AL2RMtfHtml {
    param($Metrics)
    $rows=@(Get-AL2RValue $Metrics 'mtf' @())
    if($rows.Count -eq 0){return '<p class="notice warning">没有有效的原生 MTF 评价表，不能据 RMS 或近轴焦距推断成像指标满足。</p>'}
    $s='<p class="caption"><span class="key rad">蓝色 RAD</span> · <span class="key tan">橙色 TAN</span>；实线为光学 MTF，虚线为乘以所采用像元响应后的系统 MTF。所有场点共用同一标称像面；缺测处断线，负返回值不会绘成零。</p>'
    $assumed=@($rows|Where-Object{$_.pixel_model_assumed}).Count -gt 0
    if($assumed){$s+='<p class="notice warning">系统 MTF 包含假设的像元响应：尚未提供真实光敏尺寸时采用全像元间距矩形均匀响应。此曲线用于有条件分析，不能作为无条件系统 MTF 验收。</p>'}
    foreach($set in @($rows|ForEach-Object{$_.wavelength_index}|Sort-Object -Unique)) {
        $subset=@($rows|Where-Object{$_.wavelength_index -eq $set})
        $name=if([int]$set -eq 0){'多色：当前 WTW 权重'}else{'单色 '+(Format-AL2RNumber $subset[0].wavelength_nm)+' nm'}
        $open=if([int]$set -eq 0){' open'}else{''}
        $s+='<details'+$open+'><summary>'+(ConvertTo-AL2RHtml $name)+' · '+@($subset|ForEach-Object{$_.field}|Sort-Object -Unique).Count+' 个场点</summary><div class="plots">'
        foreach($field in @($subset|ForEach-Object{$_.field}|Sort-Object -Unique)){$fieldRows=@($subset|Where-Object{$_.field -eq $field});$label='F'+$field+' / '+(Format-AL2RNumber $fieldRows[0].field_deg)+'°';$s+=Get-AL2RMtfPlot $fieldRows $label}
        $s+='</div></details>'
    }
    $s+='<details><summary>全部 MTF 数字（所有场点、频率及波长）</summary><div class="table-scroll"><table><thead><tr><th>场点 / °</th><th>波长 / nm</th><th>频率 / lp·mm⁻¹</th><th>分量</th><th>光学 MTF</th><th>像元 MTF</th><th>系统 MTF</th><th>有效 / 条件</th></tr></thead><tbody>'
    foreach($row in $rows){$wave=if([int]$row.wavelength_index -eq 0){'多色'}else{Format-AL2RNumber $row.wavelength_nm};$condition=if(-not [bool]$row.valid){'测量未有效完成'}elseif($row.pixel_model_assumed){'像元响应为假设'}else{'已得到'};$s+='<tr><td>F'+$row.field+' / '+(Format-AL2RNumber $row.field_deg)+'</td><td>'+$wave+'</td><td>'+(Format-AL2RNumber $row.frequency_lp_per_mm)+'</td><td>'+(ConvertTo-AL2RHtml $row.component)+'</td><td>'+(Format-AL2RNumber $row.optical_mtf)+'</td><td>'+(Format-AL2RNumber $row.pixel_mtf)+'</td><td>'+(Format-AL2RNumber $row.system_mtf)+'</td><td>'+$condition+'</td></tr>'}
    return $s+'</tbody></table></div></details>'
}
function Get-AL2RRayHtml {
    param($Metrics)
    $rows=@(Get-AL2RValue $Metrics 'rays' @())
    if($rows.Count -eq 0){return '<p class="muted-text">没有等面积光瞳采样结果。</p>'}
    $s='<p class="caption">有效光线比例以所有发射的入瞳采样权重为分母；被光阑截住或追迹失败的光线均保留在分母中。该几何比例不包含材料透过、镀膜、探测器响应，也不是相对照度。</p><div class="table-scroll"><table><thead><tr><th>场点 / °</th><th>波长 / nm</th><th>发射</th><th>通过</th><th>遮挡</th><th>追迹失败</th><th>有效比例</th><th>计算错误</th></tr></thead><tbody>'
    foreach($r in $rows){$s+='<tr><td>F'+$r.field+' / '+(Format-AL2RNumber $r.field_deg)+'</td><td>'+(Format-AL2RNumber $r.wavelength_nm)+'</td><td>'+(Format-AL2RValue $r.attempted)+'</td><td>'+(Format-AL2RValue $r.accepted)+'</td><td>'+(Format-AL2RValue $r.blocked)+'</td><td>'+(Format-AL2RValue $r.trace_failed)+'</td><td>'+(Format-AL2RNumber $r.effective_fraction '0.0000')+'</td><td>'+(Format-AL2RValue $r.measurement_errors)+'</td></tr>'}
    return $s+'</tbody></table></div>'
}
function Get-AL2RStagesHtml {
    param($Candidate)
    $s='';$improvement=Get-AL2RValue $Candidate 'improvement';$comparable=[bool](Get-AL2RValue $improvement 'comparable' $false)
    if($comparable){$s+='<p class="notice">相同低采样条件下：基线评分 <strong>'+(Format-AL2RNumber $improvement.baseline_score)+'</strong> → 优化评分 <strong>'+(Format-AL2RNumber $improvement.optimized_score)+'</strong>；报告的改善差值 <strong>'+(Format-AL2RNumber $improvement.delta)+'</strong>。评分越小越好。高采样复核单独判断。</p>'}
    else{$s+='<p class="caption">没有可比的同采样基线与优化结果，因此不计算改善百分比，也不把高采样复核评分与低采样基线直接比较。</p>'}
    $stages=@(Get-AL2RValue $Candidate 'stages' @())
    if($stages.Count -gt 0){
        $s+='<div class="table-scroll"><table><thead><tr><th>阶段</th><th>状态</th><th>全指标筛选评分</th><th>原生计算 / s</th><th>记录</th></tr></thead><tbody>'
        foreach($stage in $stages){
            $name=Get-AL2RValue $stage 'phase' '阶段'
            $name=switch([string]$name){'geometry_spot'{'几何与像差优化'}'direct_mtf'{'衍射 MTF 优化'}default{$name}}
            $ap=Get-AL2RValue $stage 'aperture_fraction';if(Test-AL2RFinite $ap){$name+=' · 孔径 '+(Format-AL2RNumber (100*[double]$ap))+'%'}
            $wave=Get-AL2RValue $stage 'wavelength_index' 0;if([int]$wave -gt 0){$name+=' · W'+$wave}
            if(Get-AL2RValue $stage 'refinement' $false){$name+=' · 精修'}
            $stageState=if(Get-AL2RValue $stage 'completed' $false){'completed'}else{'failed'}
            $note=[string](Get-AL2RValue $stage 'error' '')
            if(-not $note){$note=if(Get-AL2RValue $stage 'accepted_as_best' $false){'已更新本候选内部搜索快照；不表示结构可用或验收通过'}else{'保留此前内部搜索快照'}}
            $s+='<tr><td>'+(ConvertTo-AL2RHtml $name)+'</td><td>'+(Get-AL2RBadge $stageState)+'</td><td>'+(Format-AL2RNumber (Get-AL2RValue $stage 'score_at_full_spec'))+'</td><td>'+(Format-AL2RNumber (Get-AL2RValue $stage 'seconds'))+'</td><td><details><summary>'+(ConvertTo-AL2RHtml $(if($stageState -eq 'failed'){'查看原因'}else{$note}))+'</summary><pre>'+(ConvertTo-AL2RHtml $note)+'</pre></details></td></tr>'
        }
        $s+='</tbody></table></div>'
    }
    $verification=Get-AL2RValue $Candidate 'verification'
    if($null -ne $verification){$small=[ordered]@{};foreach($p in $verification.PSObject.Properties){if($null -eq $p.Value -or $p.Value -is [string] -or $p.Value -is [bool] -or (Test-AL2RFinite $p.Value)){$small[$p.Name]=$p.Value}};$s+='<h4>独立复载 / 高采样复核</h4>'+(Get-AL2RObjectTable $small)+'<p class="caption">复核保留完整标称孔径、全部指定场点和波长；低孔径或缩小视场的搜索阶段不代替最终验收。完整复核对象见 JSON。</p>'}
    return $s
}

function Write-AL2Report {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)]$Report,[Parameter(Mandatory=$true)][string]$Path,[string]$DataFileName='',[switch]$DataAlreadyWritten,$Spec=$null)
    if(-not [IO.Path]::IsPathRooted($Path)){throw 'Report Path must be absolute.'}
    $fullPath=[IO.Path]::GetFullPath($Path);$directory=[IO.Path]::GetDirectoryName($fullPath)
    [void][IO.Directory]::CreateDirectory($directory)
    if(-not $DataFileName){$DataFileName=[IO.Path]::GetFileNameWithoutExtension($fullPath)+'.data.json'}
    if([IO.Path]::GetFileName($DataFileName) -ne $DataFileName){throw 'Data filename must be a basename.'}
    $dataPath=Join-Path $directory $DataFileName
    $utf8=New-Object Text.UTF8Encoding($false)
    if(-not $DataAlreadyWritten){[IO.File]::WriteAllText($dataPath,[string]($Report|ConvertTo-Json -Depth 64),$utf8)}
    $views=New-Object 'System.Collections.Generic.List[object]'
    $candidates=@(Get-AL2RValue $Report 'candidates' @())
    $objectiveAvailable=$null -ne (Get-Command Get-AL2ObjectiveScore -ErrorAction SilentlyContinue)
    $selectionAvailable=$null -ne (Get-Command Get-AL2OrderedCandidates -ErrorAction SilentlyContinue)
    if($null -ne $Spec -and -not $selectionAvailable){throw 'Load selection.ps1 before writing a report with a specification.'}
    if($selectionAvailable){
        $candidates=@(Get-AL2OrderedCandidates -Candidates $candidates -Spec $Spec)
    }
    foreach($candidate in $candidates){
        $selection=$null
        if($selectionAvailable){$selection=Get-AL2CandidateSelection -Candidate $candidate -Spec $Spec}
        $state=Get-AL2RCandidateState $candidate $selection
        $score=if($null -ne $selection){$selection.score}elseif($objectiveAvailable){Get-AL2ObjectiveScore $candidate.measurement}else{Get-AL2RValue $candidate 'score'}
        $sortScore=if(Test-AL2RFinite $score){[double]$score}else{[double]::PositiveInfinity}
        $views.Add([pscustomobject]@{candidate=$candidate;state=$state;selection=$selection;score=$sortScore})
    }
    $ordered=if($selectionAvailable){@($views.ToArray())}else{@($views.ToArray()|Sort-Object @{Expression={$_.state.rank}},score,@{Expression={[string]$_.candidate.id}})}
    $usableCount=@($ordered|Where-Object{$_.state.recommendable}).Count
    $unusableCount=@($ordered|Where-Object{$_.state.structure_status -eq 'unusable'}).Count
    $unknownCount=@($ordered|Where-Object{$_.state.structure_status -eq 'not_evaluated'}).Count
    $feasible=@($ordered|Where-Object{$_.state.optical_feasible}).Count
    $conditional=@($ordered|Where-Object{$_.state.status -in @('conditional','partially_verified')}).Count
    $failed=@($ordered|Where-Object{$_.state.status -in @('constraint_failed','compute_failed','failed')}).Count
    $name=ConvertTo-AL2RHtml (Get-AL2RValue $Report 'name' 'AutoLens')
    $summaryRows='';$diagnosticRows='';$usableSections='';$diagnosticSections='';$rank=0;$index=0
    foreach($view in $ordered) {
        $index++;$c=$view.candidate;$state=$view.state;$measurement=Get-AL2RValue $c 'measurement';$metrics=Get-AL2RValue $measurement 'Metrics'
        if($state.recommendable){$rank++}
        $id='candidate-'+$index;$title=ConvertTo-AL2RHtml (Get-AL2RValue $c 'title' (Get-AL2RValue $c 'id' ('记录 '+$index)))
        $first=Get-AL2RValue $metrics 'first_order';$constraints=@(Get-AL2RValue $measurement 'Constraints' @())
        $sourceType=ConvertTo-AL2RHtml (Get-AL2RValue $c 'source_type' '')
        $structureBadge=if($state.structure_status -eq 'usable'){Get-AL2RBadge 'usable'}elseif($state.structure_status -eq 'unusable'){Get-AL2RBadge 'structure_unusable'}else{Get-AL2RBadge 'structure_not_evaluated'}
        $row='<tr><td>'+$(if($state.recommendable){[string]$rank}else{'诊断'})+'</td><th><a href="#'+$id+'">'+$title+'</a><small>'+$sourceType+'</small></th><td>'+$structureBadge+'</td><td>'+(Get-AL2RBadge $state.optical_status)+'</td><td>'+(Format-AL2RNumber $view.score)+'</td><td>'+(Format-AL2RNumber (Get-AL2RValue $first 'efl_mm'))+'</td><td>'+$state.failed+' / '+($state.conditional+$state.missing)+'</td></tr>'
        if($state.recommendable){$summaryRows+=$row}else{$diagnosticRows+=$row}
        $recordLabel=if($state.recommendable){'可用初始结构 '+$rank}else{'诊断记录（不列入推荐）'}
        $sections='<article id="'+$id+'" class="candidate"><div class="section-head"><div><p class="eyebrow">'+$recordLabel+' · '+(ConvertTo-AL2RHtml (Get-AL2RValue $c 'id' ''))+'</p><h2>'+$title+'</h2></div><div>'+$structureBadge+' '+(Get-AL2RBadge $state.optical_status)+'</div></div>'
        if($state.status -ne $state.original){$sections+='<p class="notice warning">引擎原标签为 '+(ConvertTo-AL2RHtml $state.original)+'；本报告根据实测失败项、缺测和条件结论显示更保守的状态。</p>'}
        $sections+='<div class="metrics-strip"><div><strong>'+(Format-AL2RNumber (Get-AL2RValue $first 'efl_mm'))+'</strong><span>有符号 EFL / mm</span></div><div><strong>'+(Format-AL2RNumber (Get-AL2RValue $first 'entrance_pupil_mm'))+'</strong><span>入瞳直径 / mm</span></div><div><strong>'+(Format-AL2RNumber (Get-AL2RValue $metrics 'geometry.ttl_mm'))+'</strong><span>第一折射面至像面 / mm</span></div><div><strong>'+$state.passes+' / '+$state.failed+'</strong><span>检查通过 / 失败项</span></div></div>'
        $files=Get-AL2RValue $c 'files';$sections+='<nav class="file-links">'
        if($state.recommendable){
            $sections+=(Get-AL2RLink ([string](Get-AL2RValue $files 'lens')) '可用初始结构 LEN')+(Get-AL2RLink ([string](Get-AL2RValue $files 'sequence')) '可用初始结构 SEQ')
        }else{
            $diagnosticLens=Get-AL2RValue $files 'diagnostic_lens' (Get-AL2RValue $files 'lens')
            $diagnosticSequence=Get-AL2RValue $files 'diagnostic_sequence' (Get-AL2RValue $files 'sequence')
            $diagnosticLabel=if($state.structure_status -eq 'unusable'){'诊断处方（不可用）'}elseif($state.structure_status -eq 'usable'){'诊断处方（输出未完成）'}else{'诊断处方（结构未确认）'}
            if($diagnosticLens){$sections+=Get-AL2RLink ([string]$diagnosticLens) ($diagnosticLabel+' LEN')}
            if($diagnosticSequence){$sections+=Get-AL2RLink ([string]$diagnosticSequence) ($diagnosticLabel+' SEQ')}
        }
        $layoutPath=[string](Get-AL2RValue $files 'layout' '')
        if($layoutPath){$sections+=Get-AL2RLink $layoutPath $(if($state.recommendable){'实测光路图'}else{'实测光路图（仅诊断）'})}
        $sections+=(Get-AL2RLink ([string](Get-AL2RValue $files 'measurement')) '完整测量 JSON')+'</nav>'
        $source=Get-AL2RValue $c 'source';$sourcePath=if($source -is [string]){[string]$source}else{[string](Get-AL2RValue $source 'path' (Get-AL2RValue $source 'SourcePath' ''))}
        $sections+='<details><summary>结构来源与生成记录</summary><p>来源类型：'+$sourceType+'</p><p>'+(Get-AL2RLink $sourcePath '来源文件' -Source)+'</p><p class="path">'+(ConvertTo-AL2RHtml $sourcePath)+'</p><p class="caption">生成器的近轴收敛和估算口径几何预筛仅用于构造初始结构，不计为 CODE V 真实材料、全场和全孔径验收。</p></details>'
        $errors=@(Get-AL2RValue $c 'errors' @())+@(Get-AL2RValue $measurement 'Errors' @());$warnings=@(Get-AL2RValue $c 'warnings' @())+@(Get-AL2RValue $measurement 'Warnings' @())
        if($errors.Count -gt 0){$sections+='<details open><summary>计算错误 / 未完成项 · '+$errors.Count+'</summary>'+(Get-AL2RMessagesHtml $errors 'error-list')+'</details>'}
        if($warnings.Count -gt 0){$sections+='<details open><summary>假设、条件与复核提示 · '+$warnings.Count+'</summary>'+(Get-AL2RMessagesHtml $warnings)+'</details>'}
        $penalty=if($null -ne $view.selection){$view.selection.structural_penalty}else{$null}
        $sections+='<h3>结构可用性：独立筛选策略</h3>'+(Get-AL4RStructureHtml $measurement $state $penalty)
        $sections+='<h3>优化前后与独立复核</h3>'+(Get-AL2RStagesHtml $c)
        $layoutHref=Get-AL2RHref $layoutPath
        if($layoutHref){$sections+='<h3>实测采样光路'+$(if(-not $state.recommendable){'（仅诊断）'}else{''})+'</h3><img class="layout" src="'+$layoutHref+'" alt="本轮 CODE V 真实光线交点与球面处方"><p class="caption">光线来自 CODE V 的实际交点记录，遮挡光线终止于首个阻挡面；采用相同毫米比例。图示不改变上方结构与光学验收状态。</p>'}
        $sections+='<h3>原生处方结构</h3>'+(Get-AL2RLayoutSvg (Get-AL2RValue $measurement 'Prescription'))
        $sections+='<h3>逐项约束</h3><p class="caption">目标为 null 表示指标尚未给定；实际值为 null 表示未得到该量。两者均不当作零或默认通过。数值越界用红色标出；有条件的模型说明同时保留。带 .min / .max 的路径分别表示下限 / 上限；详细比较定义见右列。'+$state.unspecified+' 项指标未给定。</p>'+(Get-AL2RConstraintHtml $constraints)
        $sections+='<h3>共同像面上的 MTF</h3>'+(Get-AL2RMtfHtml $metrics)
        $sections+='<details><summary>全部场 / 波长的光瞳有效面积诊断</summary>'+(Get-AL2RRayHtml $metrics)+'</details>'
        foreach($metricName in @('distortion','wavefront','rms_spot','chief_ray_angles','materials')){$metricRows=@(Get-AL2RValue $metrics $metricName @());if($metricRows.Count -gt 0){$label=switch($metricName){'distortion'{'固定目标焦距畸变'};'wavefront'{'多色 RMS 波前误差 / waves'};'rms_spot'{'多色 RMS 点列直径 / mm'};'chief_ray_angles'{'主光线入射角 / °'};default{'材料与波段及温度模型核对'}};$sections+='<details><summary>'+$label+' · '+$metricRows.Count+' 项</summary>';foreach($row in $metricRows){$sections+=Get-AL2RObjectTable $row};$sections+='</details>'}}
        $sections+='</article>'
        if($state.recommendable){$usableSections+=$sections}else{$diagnosticSections+=$sections}
    }
    $summaryNotice=if($ordered.Count -eq 0){'<p class="notice warning"><strong>未找到可用初始结构：本轮没有已完成评价的候选。</strong> 本轮未形成可下载的候选处方。请查看终止原因、生成与来源诊断，以及实际采用的结构策略。</p>'}elseif($usableCount -eq 0){'<p class="notice warning"><strong>未找到可用初始结构。</strong> 本轮仅有诊断记录或未完成评价；评分最低的失败处方不会作为推荐结构。可查看结构失败原因并调整搜索策略或预算。</p>'}elseif($feasible -eq 0){'<p class="notice warning"><strong>已找到 '+$usableCount+' 个结构可用的起点，尚无光学验收全部通过的候选。</strong> 可用处方仍须按正式指标继续优化。</p>'}else{'<p class="notice"><strong>结构可用 '+$usableCount+' 个；已定义光学验收项通过 '+$feasible+' 个。</strong> 未给定或未验证的温度、公差等要求仍以逐项记录为准。</p>'}
    $tableHead='<div class="table-scroll"><table><thead><tr><th>序号</th><th>结构</th><th>结构门禁</th><th>光学评价</th><th>当前评分 ↓</th><th>有符号 EFL / mm</th><th>光学失败 / 条件及缺测项</th></tr></thead><tbody>'
    if(-not $summaryRows){$summaryRows='<tr><td colspan="7" class="empty">本轮没有可推荐的结构。</td></tr>'}
    $diagnosticHtml=''
    if($diagnosticRows){$diagnosticHtml='<section><h2>诊断记录：不可用或结构未确认</h2><p class="caption">这些处方不进入推荐排序。分数仅用于寻找修复方向，下载仅供诊断；不会因分数低而变成可用初始结构。</p>'+$tableHead+$diagnosticRows+'</tbody></table></div></section>'+$diagnosticSections}
    $assumptions=@(Get-AL2RValue $Report 'assumptions' @());$assumptionHtml=''
    foreach($a in $assumptions){if($a -is [string]){$assumptionHtml+='<li>'+(ConvertTo-AL2RHtml $a)+'</li>'}else{$assumptionHtml+='<li><code>'+(ConvertTo-AL2RHtml (Get-AL2RValue $a 'path' '假设'))+'</code> = '+(Format-AL2RValue (Get-AL2RValue $a 'value'))+'；'+(ConvertTo-AL2RHtml (Get-AL2RValue $a 'reason' ''))+'</li>'}}
    if($assumptionHtml){$assumptionHtml='<details open><summary>本轮显式假设 · '+$assumptions.Count+'</summary><ul class="messages">'+$assumptionHtml+'</ul></details>'}
    $reasonCode=[string](Get-AL2RValue $Report 'termination_reason' '')
    $reasonText=switch($reasonCode){'candidate_budget_completed'{'已完成本轮候选预算。'}'time_budget_reached'{'已达到计算时间预算，已保留完成的结果。'}'user_cancelled'{'已按请求停止，已保留完成的结果。'}'search_in_progress'{'搜索进行中；此报告会随计算更新。'}default{$reasonCode}}
    $reason=ConvertTo-AL2RHtml $reasonText
    $started=ConvertTo-AL2RHtml (Get-AL2RValue $Report 'started' '')
    $elapsed=Format-AL2RNumber (Get-AL2RValue $Report 'elapsed_seconds') '0.0'
    $stateBadge=Get-AL2RBadge ([string](Get-AL2RValue $Report 'state' ''))
    $jsonLink=Get-AL2RLink ([IO.Path]::GetFileName($dataPath)) '下载完整报告 JSON（保留全部数值）'
    $globalWarnings=Get-AL2RMessagesHtml @(Get-AL2RValue $Report 'warnings' @())
    $sources=Get-AL2RObjectTable (Get-AL2RValue $Report 'source_summary')
    $sourceSummary=Get-AL2RValue $Report 'source_summary'
    $sourceDiagnosticsHtml=(Get-AL2RSearchQueueHtml $sourceSummary)+(Get-AL4RSourceDiagnosticsHtml $sourceSummary)
    $counts=Get-AL2RObjectTable (Get-AL2RValue $Report 'counts')
    $tradeoffHtml=Get-AL2RTradeoffHtml (Get-AL2RValue $Report 'verified_tradeoff')
    $policyHtml='';$policy=Get-AL2RValue $Spec 'structure';$plan=Get-AL2RValue $Spec 'architecture_plan'
    if($null -ne $policy){
        $planSummary=[ordered]@{};foreach($key in @('family','supported','reason','min_elements','max_elements','stop_position','limits')){$value=Get-AL2RValue $plan $key;if($null -ne $value){$planSummary[$key]=$value}}
        $policyHtml='<details open><summary>请求的构型与实际结构策略</summary><p class="caption">requested policy 中的 null 由规划器推导；下方计划与候选实测 limits 显示实际值。实体光阑的位置不等于入瞳位置；生成片数范围只决定起点搜索，不是新增赛题或正式验收要求。</p>'+(Get-AL2RObjectTable $policy)+'<h4>本轮有效计划</h4>'+(Get-AL2RObjectTable $planSummary)
        if($policy.enabled -is [bool] -and -not $policy.enabled){$policyHtml+='<p class="notice warning">额外工程偏好已关闭；基础几何、实体空气光阑及完整光束证据仍为可用处方的必要条件。</p>'}
        if($null -ne $plan -and $plan.supported -is [bool] -and -not $plan.supported){$policyHtml+='<p class="notice warning">所选构型暂无可执行后端；不会以普通折射构型替代。</p>'}
        $policyHtml+='</details>'
    }
    $html=@"
<!doctype html><html lang="zh-CN"><head><meta charset="utf-8"><meta name="viewport" content="width=device-width,initial-scale=1"><title>$name · AutoLens 搜索报告</title>
<style>
:root{color-scheme:light;--ink:#172c37;--muted:#5f707b;--line:#dce5e8;--paper:#fff;--blue:#176b8f;--orange:#d36b2c}*{box-sizing:border-box}body{margin:0;background:#edf2f3;color:var(--ink);font:15px/1.65 "Segoe UI","Microsoft YaHei",sans-serif}main{max-width:1260px;margin:auto;padding:30px 24px 70px}header,section,article{background:var(--paper);border:1px solid var(--line);border-radius:14px;padding:28px;margin-bottom:24px}header{border-top:5px solid var(--blue)}h1{font-size:32px;line-height:1.3;margin:9px 0 13px}h2{font-size:23px;margin:0 0 12px}h3{font-size:19px;margin:29px 0 12px}h4{margin:20px 0 9px}p{margin:9px 0}.eyebrow{font-size:12px;letter-spacing:.12em;color:var(--blue);font-weight:700}.subtitle,.caption,.muted-text{color:var(--muted)}.caption{font-size:13px}.overview,.metrics-strip{display:grid;grid-template-columns:repeat(4,1fr);gap:16px;margin:22px 0}.overview>div,.metrics-strip>div{padding:16px 18px;border:1px solid var(--line);border-radius:9px;background:#f8fbfc}.overview strong{font-size:28px}.metrics-strip strong{font-size:22px}.overview span,.metrics-strip span{display:block;font-size:13px;color:var(--muted)}.notice{padding:13px 16px;border-left:4px solid var(--blue);background:#edf6fa;border-radius:3px}.warning{border-color:#bd7a20;background:#fff7e7}.section-head{display:flex;align-items:center;justify-content:space-between;gap:16px}.badge{display:inline-block;white-space:nowrap;border-radius:30px;padding:3px 11px;font-size:12px;font-weight:650}.good{background:#e6f4ed;color:#246844}.conditional{background:#fff1cf;color:#885700}.partial{background:#eaf0fa;color:#3e5b87}.bad{background:#fae9e9;color:#a33737}.muted,.neutral{background:#eef1f3;color:#5b6873}.table-scroll{overflow:auto}table{width:100%;border-collapse:collapse;margin:12px 0;font-size:13px}th,td{text-align:left;vertical-align:top;padding:9px 11px;border-bottom:1px solid var(--line)}thead th{background:#f1f5f6;color:#314c5a;white-space:nowrap}tbody th{font-weight:550}td.context{min-width:240px;max-width:420px;font-size:12px;color:var(--muted)}.constraints code{overflow-wrap:anywhere;font-size:11px}.compact th{width:30%;overflow-wrap:anywhere}.compact td{overflow-wrap:anywhere}.compact{margin-bottom:18px}small{display:block;color:var(--muted);font-weight:400}a{color:var(--blue);text-underline-offset:3px}.file-links{display:flex;flex-wrap:wrap;gap:12px;margin:16px 0}.file-links a{border:1px solid #b9d2dd;border-radius:6px;padding:7px 12px;text-decoration:none}.file-links a:hover{background:#edf6fa}details{border:1px solid var(--line);border-radius:8px;padding:12px 15px;margin:14px 0}summary{cursor:pointer;font-weight:600}details[open]>summary{margin-bottom:12px}.messages{padding-left:24px;font-size:13px;overflow-wrap:anywhere}.messages li{margin:7px 0}.error-list{color:#973838}.path{font-size:12px;overflow-wrap:anywhere}code{font-family:Consolas,monospace}.plots{display:grid;grid-template-columns:repeat(auto-fit,minmax(270px,1fr));gap:15px}.mtf-plot{margin:0;padding:9px;border:1px solid #e2e9ec;border-radius:7px}.mtf-plot figcaption{font-size:13px;font-weight:650}.mtf-plot svg{display:block;width:100%;height:auto}.layout{width:100%;height:auto;min-height:210px;border:1px solid var(--line);background:#fbfdfe;border-radius:9px}.axis{stroke:#becbd0;stroke-width:1;stroke-dasharray:5 4}.glass{fill:#b6dcec;fill-opacity:.65;stroke:none}.surface{fill:none;stroke:#176b8f;stroke-width:1.6}.dummy{fill:none;stroke:#a4afb8;stroke-width:1;stroke-dasharray:3 4}.stop{fill:none;stroke:#1c2b31;stroke-width:5}.image-plane{stroke:#b34d56;stroke-width:2}.intermediate{stroke:#598358;stroke-width:1;stroke-dasharray:4 4}.tick{font:10px "Segoe UI","Microsoft YaHei",sans-serif;fill:#637681}.svg-label{font:11px "Segoe UI","Microsoft YaHei",sans-serif;fill:#314c5a}.grid{stroke:#e1e9ed;stroke-width:1}.rad{color:var(--blue)}.tan{color:var(--orange)}footer{color:var(--muted);font-size:12px;padding:0 5px}.empty{padding:35px;text-align:center;color:var(--muted)}@media(max-width:760px){main{padding:12px}header,section,article{padding:18px}.overview,.metrics-strip{grid-template-columns:repeat(2,1fr)}.section-head{display:block}h1{font-size:25px}.plots{grid-template-columns:1fr}}@media print{body{background:white}main{max-width:none;padding:0}header,section,article{border-radius:0}details{break-inside:avoid}a{color:#172c37}.candidate{break-before:page}.plots{grid-template-columns:repeat(2,1fr)}}
</style></head><body><main>
<header><p class="eyebrow">AUTOLENS / CODE V · SEARCH &amp; VERIFICATION</p><h1>$name · 初始结构搜索报告</h1><p class="subtitle">$stateBadge · 开始：$started · 用时：$elapsed s</p><p>$reason</p>$summaryNotice<p class="caption">结构可用与光学验收分别判断。近轴生成结果、运行完成、内部 best 快照或较低评分均不能替代完整孔径、全部指定场点和真实材料的独立证据。</p><div class="overview"><div><strong>$($ordered.Count)</strong><span>已记录候选</span></div><div><strong>$usableCount</strong><span>结构可用 / 可作为起点</span></div><div><strong>$feasible</strong><span>光学验收项通过</span></div><div><strong>$unusableCount / $unknownCount</strong><span>结构不可用 / 未完成评价</span></div></div><nav class="file-links">$jsonLink</nav></header>
<section><h2>本轮条件与来源</h2>$sourceDiagnosticsHtml$policyHtml$assumptionHtml$globalWarnings<details><summary>来源检索与生成统计</summary>$sources$counts</details></section>
<section><h2>可用初始结构</h2><p class="caption">仅通过结构门禁且有匹配公开处方的候选进入本表；再按最终光学状态与评分排序。评分包括正式约束缺口、缺测惩罚、很小的 RMS 排序项和单独列明的结构修复项。复载与加密采样参与验收但不重复计分。可用起点的像质仍可能未达标。</p>$tableHead$summaryRows</tbody></table></div>$tradeoffHtml</section>
$usableSections
$diagnosticHtml
<footer>所有曲线与处方轮廓来自本轮记录。显示值经过排版舍入；完整数值、全部阶段、约束和复核对象保存在随附 JSON。标称成像与几何评价不自动涵盖公差良率、温变、镀膜透过率、杂散光或冷屏效率；这些要求的实际状态以约束记录为准。</footer>
</main></body></html>
"@
    [IO.File]::WriteAllText($fullPath,$html,$utf8)
    return [pscustomobject]@{HtmlPath=$fullPath;DataPath=$dataPath;CandidateCount=$ordered.Count}
}

