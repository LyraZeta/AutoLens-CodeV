# AutoLens 0.2: one lossless request model for CLI, GUI and the search kernel.
function Get-AL2Field($Object, [string]$Path) {
    $value=$Object
    foreach($part in $Path.Split('.')) {
        if($null -eq $value){return [pscustomobject]@{Exists=$false;Value=$null}}
        if($value -is [System.Collections.IDictionary]) {
            if(-not $value.Contains($part)){return [pscustomobject]@{Exists=$false;Value=$null}}
            $value=$value[$part]
        } else {
            $p=$value.PSObject.Properties[$part]
            if($null -eq $p){return [pscustomobject]@{Exists=$false;Value=$null}}
            $value=$p.Value
        }
    }
    return [pscustomobject]@{Exists=$true;Value=$value}
}
function Get-AL2Setting($Object,[string]$Path,$Default=$null) {
    $p=Get-AL2Field $Object $Path
    if($null -eq $p.Value){return ,$Default}
    return ,$p.Value
}
function Set-AL2Field($Object,[string]$Path,$Value) {
    $parts=$Path.Split('.');$cursor=$Object
    for($i=0;$i -lt $parts.Count-1;$i++) {
        $p=Get-AL2Field $cursor $parts[$i]
        if($null -eq $p.Value){$child=[pscustomobject]@{};$cursor|Add-Member -NotePropertyName $parts[$i] -NotePropertyValue $child -Force;$cursor=$child}
        elseif($p.Value -is [System.Management.Automation.PSCustomObject]){$cursor=$p.Value}
        else{throw "配置层级 $Path 必须为对象。"}
    }
    $cursor|Add-Member -NotePropertyName $parts[-1] -NotePropertyValue $Value -Force
}
function Copy-AL2Object($Object) {
    if($null -eq $Object){return $null}
    $box=[pscustomobject]@{value=$Object}
    $clone=$box|ConvertTo-Json -Depth 64 -Compress|ConvertFrom-Json
    return ,$clone.value
}
function ConvertTo-AL2Number($Value,[string]$Label,[double]$Min=-1e100,[double]$Max=1e100,[switch]$Integer,[switch]$Optional) {
    if($null -eq $Value -or ($Value -is [string] -and [string]::IsNullOrWhiteSpace($Value))){if($Optional){return $null};throw "缺少参数：$Label"}
    # In Windows PowerShell 5.1, [pscustomobject] is the PSObject accelerator:
    # ordinary strings returned through a pipeline can satisfy that broad test.
    # Reject actual JSON objects, while allowing the GUI's pipeline-split numbers.
    if($Value -is [bool] -or $Value -is [array] -or $Value -is [System.Management.Automation.PSCustomObject] -or $Value -is [System.Collections.IDictionary]){throw "参数 $Label 必须为有限数值。"}
    $v=0.0
    if(-not [double]::TryParse([Convert]::ToString($Value,[Globalization.CultureInfo]::InvariantCulture),[Globalization.NumberStyles]::Float,[Globalization.CultureInfo]::InvariantCulture,[ref]$v) -or [double]::IsNaN($v) -or [double]::IsInfinity($v) -or $v -lt $Min -or $v -gt $Max){throw "参数 $Label 不在支持的数值范围 [$Min, $Max] 内。"}
    if($Integer -and $v -ne [Math]::Floor($v)){throw "参数 $Label 必须为整数。"}
    return $v
}
function ConvertTo-AL2List($Value,[string]$Label,[double]$Min,[double]$Max,[switch]$Integer) {
    if($Value -is [string]){$Value=@($Value -split '[,;，；\s]+'|Where-Object{$_})}
    if($Value -isnot [array]){throw "参数 $Label 必须为数值数组。"}
    $a=@();foreach($v in $Value){$a+=ConvertTo-AL2Number $v $Label $Min $Max -Integer:$Integer}
    return ,$a
}
function ConvertTo-AL2Boolean($Value,[string]$Label,[switch]$Optional) {
    if($null -eq $Value){if($Optional){return $null};throw "缺少布尔参数：$Label"}
    if($Value -isnot [bool]){throw "参数 $Label 必须为 JSON true/false，不能使用字符串或数值。"}
    return $Value
}
function Get-AL2UnverifiedRequirements($Requirements) {
    # Unknown requirements remain lossless and executable as search inputs, but must
    # remain explicit in the final feasibility assessment rather than disappear.
    $sections=@{
        system=@('type','object_distance','min_lens_elements','max_lens_elements','surface_form','aspheric_surface_count','baseline_group_elements','intermediate_image_required','image_surface','window_counted_as_lens_element')
        first_order=@('efl_magnitude_target_mm','codev_signed_efl_target_mm','entrance_pupil_diameter_mm','paraxial_f_number_derived','design_half_field_deg','design_full_field_deg','ideal_max_image_semi_height_mm','efl_acceptance_tolerance_mm','entrance_pupil_acceptance_tolerance_mm','image_height_acceptance_tolerance_mm','competition_f_number_range','f_number_range')
        spectrum=@('band_um','wavelengths_nm','reference_index_1_based','reference_wavelength_nm','current_spectral_weights','physical_spectral_weights')
        evaluation=@('field_angles_deg','field_weights','focus_rule','per_field_best_focus_allowed','report_field_ranges','mtf_frequencies_lp_per_mm','reported_mtf_components')
        detector=@('array_pixels_xy','pixel_pitch_um_xy','active_size_mm_xy','ideal_full_fov_deg_xy','ideal_diagonal_full_fov_deg','nyquist_frequency_lp_per_mm','photosensitive_size_um_xy','fill_factor','maximum_chief_ray_angle_deg','detector_model','detector_temperature_c')
        image_quality=@('system_mtf_at_nyquist_min','system_mtf_includes_pixel_response','mtf_acceptance_field_scope','mtf_acceptance_spectral_and_direction_aggregation','distortion_abs_max_percent','distortion_reference','distortion_acceptance_field_scope','distortion_acceptance_wavelength_rule','geometric_effective_ray_fraction_target','geometric_effective_ray_fraction_min','geometric_ray_fraction_definition','relative_illumination_min','max_rms_wavefront_waves','max_rms_spot_diameter_mm','encircled_energy_requirement','field_curvature_limit_mm','chromatic_aberration_limit_mm')
        mechanical=@('ttl_mm','ttl_reference','last_refracting_vertex_to_image_mm','last_surface_to_image_min_mm','image_mechanical_clearance_min_mm','element_center_thickness_mm','element_full_aperture_thickness_min_mm','element_max_to_min_thickness_ratio_max','effective_diameter_to_center_thickness_ratio_max','adjacent_lens_center_air_gap_mm','adjacent_lens_full_aperture_air_clearance_min_mm','total_glass_center_thickness_max_mm','effective_aperture_surface_slope_max_deg','initial_profile_check_samples','profile_check_note')
        cold_stop=@('location','shape','stop_to_focal_plane_mm','last_powered_surface_to_stop_clearance_min_mm','clearance_reference','clear_diameter_mm','diameter_status','pupil_matching_tolerance','cold_shield_efficiency_min','dewar_and_window_interface')
        environment=@('nominal_design_temperature_c','nominal_pressure_atm','operating_temperature_range_c','storage_temperature_range_c','focusing_and_athermalization_requirement')
        materials=@('historical_research_candidates','final_allowed_grades','fixed_material_sequence_required','fixed_material_sequence','policy','transmission_min','coating_model','stray_light_ghost_and_narcissus_limits')
        tolerancing=@('selected_grade','budget_source','final_compensators','final_compensation_ranges','final_yield_target')
        structure=@('enabled','architecture','stop_position','limits')
    }
    $metadata=@('note','notes','description','source','sources')
    $top=@('document_type','schema_version','schema_name','project','prepared_date','value_semantics','autolens_0_1_compatibility','search')+@($sections.Keys)+$metadata
    $unknown=New-Object 'System.Collections.Generic.List[object]'
    foreach($p in $Requirements.PSObject.Properties){
        if($top -notcontains $p.Name -and $null -ne $p.Value){$unknown.Add([pscustomobject]@{path=$p.Name;value=(Copy-AL2Object $p.Value);status='not_evaluated';reason='未识别的指标字段；保留原值，需要明确验证方法。'})}
    }
    foreach($section in $sections.Keys){
        $object=(Get-AL2Field $Requirements $section).Value
        if($null -eq $object){continue}
        foreach($p in $object.PSObject.Properties){
            if($sections[$section] -notcontains $p.Name -and $metadata -notcontains $p.Name -and $null -ne $p.Value){$unknown.Add([pscustomobject]@{path=($section+'.'+$p.Name);value=(Copy-AL2Object $p.Value);status='not_evaluated';reason='未识别的指标字段；保留原值，需要明确验证方法。'})}
        }
    }
    foreach($path in @('mechanical.ttl_mm','mechanical.last_refracting_vertex_to_image_mm','mechanical.element_center_thickness_mm','mechanical.adjacent_lens_center_air_gap_mm','cold_stop.stop_to_focal_plane_mm','first_order.competition_f_number_range','first_order.f_number_range')){
        $range=(Get-AL2Field $Requirements $path).Value
        if($null -eq $range){continue}
        $members=if($path -like 'first_order.*f_number_range'){@('min','max')}else{@('min','max','target')}
        foreach($p in $range.PSObject.Properties){if($members -notcontains $p.Name -and $metadata -notcontains $p.Name -and $null -ne $p.Value){$unknown.Add([pscustomobject]@{path=($path+'.'+$p.Name);value=(Copy-AL2Object $p.Value);status='not_evaluated';reason='未识别的区间约束成员；没有自动忽略。'})}}
    }
    return ,$unknown.ToArray()
}
function ConvertTo-AL4StructurePolicy {
    param($Raw,$Assumptions)
    if($null -eq $Raw){$Raw=[pscustomobject]@{}}
    if($Raw -isnot [System.Management.Automation.PSCustomObject]){throw 'structure 必须为设计策略对象。'}
    $policy=Copy-AL2Object $Raw
    foreach($property in $policy.PSObject.Properties){
        if(@('enabled','architecture','stop_position','limits','note','notes','description','source','sources') -notcontains $property.Name){throw ('未知结构策略字段 structure.'+$property.Name)}
    }
    foreach($item in @(@('enabled',$true),@('architecture','auto'),@('stop_position','auto'))){
        $p=Get-AL2Field $policy $item[0]
        if($null -eq $p.Value){
            Set-AL2Field $policy $item[0] $item[1]
            $Assumptions.Add([pscustomobject]@{path=('structure.'+$item[0]);value=$item[1];reason='未给结构搜索策略，采用显式默认；这是程序的起点筛选策略，不是新增的原始设计指标。'})
        }
    }
    $policy.enabled=ConvertTo-AL2Boolean $policy.enabled 'structure.enabled'
    foreach($item in @(@('architecture',@('auto','normal','double_gauss','telephoto','retrofocus','relay','fisheye','reflective','catadioptric')),@('stop_position',@('auto','front','internal','rear')))){
        $value=$policy.($item[0])
        if($value -isnot [string] -or $item[1] -notcontains $value){throw ('无效 structure.'+$item[0]+'；允许值：'+($item[1] -join ', '))}
        $policy.($item[0])=$value.ToLowerInvariant()
    }
    $limits=Get-AL2Setting $policy 'limits' ([pscustomobject]@{})
    if($limits -isnot [System.Management.Automation.PSCustomObject]){throw 'structure.limits 必须为对象。'}
    $limitNames=@('max_surface_slope_deg','max_incidence_angle_deg','max_ray_bend_deg','max_power_concentration_ratio','max_power_cancellation_ratio','min_stop_clearance_mm')
    foreach($p in $limits.PSObject.Properties){if($limitNames -notcontains $p.Name){throw ('未知结构限制 structure.limits.'+$p.Name)}}
    foreach($key in $limitNames){
        $value=Get-AL2Setting $limits $key
        if($null -ne $value){
            $n=ConvertTo-AL2Number $value ('structure.limits.'+$key) 0 1e100
            if($key -like '*_deg' -and ($n -le 0 -or $n -ge 90)){throw ('structure.limits.'+$key+' 必须大于 0 且小于 90 度。')}
            if($key -eq 'max_power_concentration_ratio' -and ($n -le 0 -or $n -gt 1)){throw '最大光焦度集中比例须大于 0 且不超过 1。'}
            if($key -eq 'max_power_cancellation_ratio' -and $n -lt 1){throw '最大正负光焦度抵消比例须至少为 1。'}
            $value=$n
        }
        Set-AL2Field $limits $key $value
    }
    Set-AL2Field $policy 'limits' $limits
    return $policy
}
function ConvertTo-AL2LegacyRequirements($Raw) {
    $allowed=@('schema_version','name','efl_mm','f_number','entrance_pupil_mm','half_field_deg','fields_deg','wavelengths_nm','reference_index','spectral_weights','min_elements','max_elements','max_total_length_mm','min_back_focus_mm','max_rms_wavefront_waves','max_candidates','keep_top','time_budget_s','codev_home','seed_dirs','seed_files','catalog_pool_size','random_seed','optimization_cycles','refinement_rounds','verification_nrd','generated_candidates','temperature_c','allow_aspheres','structure')
    foreach($p in $Raw.PSObject.Properties.Name){if($allowed -notcontains $p){throw "不支持的平铺配置项：$p。完整指标请使用 optical_design_requirements 格式。"}}
    $efl=ConvertTo-AL2Number $Raw.efl_mm 'efl_mm' -1000000 1000000
    if([Math]::Abs($efl) -lt 0.01){throw '有效焦距的幅值必须至少为 0.01 mm。'}
    $fno=ConvertTo-AL2Number $Raw.f_number 'f_number' 0.5 200
    $half=ConvertTo-AL2Number $Raw.half_field_deg 'half_field_deg' 0 85
    $defaultFields=@(0.0);if($half -gt 0){$defaultFields=@(0.0,($half*0.7),$half)}
    $fields=Get-AL2Setting $Raw 'fields_deg' $defaultFields
    $allowAspheres=ConvertTo-AL2Boolean (Get-AL2Setting $Raw 'allow_aspheres' $false) 'allow_aspheres'
    $req=[pscustomobject]@{
        document_type='optical_design_requirements';schema_version=1;schema_name='AutoLens_requirements';project=[string]$Raw.name
        system=[pscustomobject]@{type='axisymmetric_refractive';object_distance='infinity';image_surface='plane';min_lens_elements=(Get-AL2Setting $Raw 'min_elements');max_lens_elements=$Raw.max_elements;surface_form=$(if($allowAspheres){'spherical_or_aspherical'}else{'spherical'});intermediate_image_required=($efl -lt 0)}
        first_order=[pscustomobject]@{codev_signed_efl_target_mm=$efl;efl_magnitude_target_mm=[Math]::Abs($efl);paraxial_f_number_derived=$fno;entrance_pupil_diameter_mm=(Get-AL2Setting $Raw 'entrance_pupil_mm' ([Math]::Abs($efl)/$fno));design_half_field_deg=$half;design_full_field_deg=(2*$half)}
        spectrum=[pscustomobject]@{wavelengths_nm=$Raw.wavelengths_nm;reference_index_1_based=$Raw.reference_index;current_spectral_weights=$Raw.spectral_weights}
        evaluation=[pscustomobject]@{field_angles_deg=$fields;focus_rule='single_common_nominal_image_plane'}
        image_quality=[pscustomobject]@{max_rms_wavefront_waves=$Raw.max_rms_wavefront_waves}
        mechanical=[pscustomobject]@{ttl_mm=[pscustomobject]@{max=$Raw.max_total_length_mm};last_surface_to_image_min_mm=$Raw.min_back_focus_mm}
        environment=[pscustomobject]@{nominal_design_temperature_c=(Get-AL2Setting $Raw 'temperature_c' 22);nominal_pressure_atm=1}
        detector=[pscustomobject]@{};cold_stop=[pscustomobject]@{};materials=[pscustomobject]@{};tolerancing=[pscustomobject]@{}
    }
    if($null -ne $Raw.structure){Set-AL2Field $req 'structure' (Copy-AL2Object $Raw.structure)}
    return $req
}
function ConvertTo-AL2Request {
    param([Parameter(Mandatory=$true)]$Document,[string]$SourcePath='',[hashtable]$Defaults=@{})
    if($Document -isnot [System.Management.Automation.PSCustomObject]){throw 'JSON 顶层必须是配置对象。'}
    $original=Copy-AL2Object $Document;$warnings=New-Object 'System.Collections.Generic.List[string]';$assumptions=New-Object 'System.Collections.Generic.List[object]'
    $inputKind='requirements';$searchInput=[pscustomobject]@{}
    if($null -ne $Document.PSObject.Properties['requirements']) {
        if((ConvertTo-AL2Number $Document.schema_version 'schema_version') -ne 2){throw '完整运行请求必须使用 schema_version=2。'}
        $req=Copy-AL2Object $Document.requirements;$searchInput=Get-AL2Setting $Document 'search' ([pscustomobject]@{})
    } elseif([string]$Document.document_type -eq 'optical_design_requirements') {
        $req=Copy-AL2Object $Document;$searchInput=Get-AL2Setting $Document 'search' ([pscustomobject]@{})
        if((ConvertTo-AL2Number $req.schema_version 'schema_version') -ne 1){throw '指标文档目前支持 schema_version=1。'}
    } else {
        $inputKind='legacy';$req=ConvertTo-AL2LegacyRequirements $Document;$searchInput=$Document
        if($null -ne $Document.schema_version -and (ConvertTo-AL2Number $Document.schema_version 'schema_version') -ne 1){throw '平铺运行配置必须使用 schema_version=1。'}
    }
    if($req -isnot [System.Management.Automation.PSCustomObject]){throw 'requirements 必须为 JSON 对象。'}
    if($searchInput -isnot [System.Management.Automation.PSCustomObject]){throw 'search 必须为 JSON 对象。'}
    foreach($name in @('system','first_order','spectrum','evaluation','image_quality','mechanical','cold_stop','detector','environment','materials','tolerancing')) {
        $p=Get-AL2Field $req $name
        if($null -eq $p.Value){Set-AL2Field $req $name ([pscustomobject]@{})}
        elseif($p.Value -isnot [System.Management.Automation.PSCustomObject]){throw "$name 必须为 JSON 对象。"}
    }
    $structure=ConvertTo-AL4StructurePolicy -Raw (Get-AL2Setting $req 'structure') -Assumptions $assumptions
    Set-AL2Field $req 'structure' $structure
    foreach($path in @('system.window_counted_as_lens_element','evaluation.per_field_best_focus_allowed','image_quality.system_mtf_includes_pixel_response','materials.fixed_material_sequence_required')){
        $p=Get-AL2Field $req $path
        if($null -ne $p.Value){$null=ConvertTo-AL2Boolean $p.Value $path}
    }
    $name=[string]$req.project
    if([string]::IsNullOrWhiteSpace($name) -or $name -match '[\r\n]' -or $name.Length -gt 200){throw '请提供有效的单行项目名称 project/name。'}
    $type=[string](Get-AL2Setting $req 'system.type' 'axisymmetric_refractive')
    if($type -ne 'axisymmetric_refractive'){throw "当前处方后端支持轴对称折射系统；系统类型 '$type' 没有定义可执行模型。"}
    $objectDistance=[string](Get-AL2Setting $req 'system.object_distance' 'infinity')
    if($objectDistance -ne 'infinity'){throw '当前输入模型要求无穷远物方。有限共轭须提供物高、物距与倍率定义，不能直接按角视场计算。'}
    if([string](Get-AL2Setting $req 'system.image_surface' 'plane') -ne 'plane'){throw '当前评价口径要求共同平面像面。'}
    $eflRaw=Get-AL2Setting $req 'first_order.codev_signed_efl_target_mm' (Get-AL2Setting $req 'first_order.efl_magnitude_target_mm')
    $efl=ConvertTo-AL2Number $eflRaw '目标有符号 EFL/mm' -1000000 1000000
    if([Math]::Abs($efl) -lt 0.01){throw '焦距幅值必须至少为 0.01 mm。'}
    $magnitude=ConvertTo-AL2Number (Get-AL2Setting $req 'first_order.efl_magnitude_target_mm') '焦距幅值' 0.01 1000000 -Optional
    if($null -ne $magnitude -and [Math]::Abs([Math]::Abs($efl)-$magnitude) -gt 0.000001){throw '有符号焦距与焦距幅值不一致。'}
    $epd=ConvertTo-AL2Number (Get-AL2Setting $req 'first_order.entrance_pupil_diameter_mm') '入瞳直径/mm' 0.0001 1000000 -Optional
    $fno=ConvertTo-AL2Number (Get-AL2Setting $req 'first_order.paraxial_f_number_derived') 'F 数' 0.5 200 -Optional
    if($null -eq $epd -and $null -eq $fno){throw '入瞳直径与 F 数至少提供一项。'}
    if($null -eq $epd){$epd=[Math]::Abs($efl)/$fno}
    if($null -eq $fno){$fno=[Math]::Abs($efl)/$epd}
    $epd=ConvertTo-AL2Number $epd '入瞳直径/mm（含推导值）' 0.0001 1000000
    $fno=ConvertTo-AL2Number $fno 'F 数（含推导值）' 0.5 200
    if([Math]::Abs($fno-[Math]::Abs($efl)/$epd) -gt [Math]::Max(0.00001,$fno*0.00001)){throw 'F 数、焦距幅值与入瞳直径不一致：应满足 EPD=|EFL|/F。固定焦距和 F 数时，请更新入瞳直径，或省略入瞳字段由程序推导。'}
    $half=ConvertTo-AL2Number (Get-AL2Setting $req 'first_order.design_half_field_deg') '设计半视场/deg' 0 85
    $full=ConvertTo-AL2Number (Get-AL2Setting $req 'first_order.design_full_field_deg') '设计全视场/deg' 0 170 -Optional
    if($null -ne $full -and [Math]::Abs($full-2*$half) -gt 0.000001){throw '全视场须为半视场的两倍。'}
    $specifiedImageHeight=ConvertTo-AL2Number (Get-AL2Setting $req 'first_order.ideal_max_image_semi_height_mm') '理想最大像高/mm' 0 1000000 -Optional
    if($null -ne $specifiedImageHeight -and [Math]::Abs($specifiedImageHeight-[Math]::Abs($efl)*[Math]::Tan($half*[Math]::PI/180)) -gt [Math]::Max(0.000001,$specifiedImageHeight*0.000001)){throw '焦距、半视场与理想最大像高不一致：理想像高应为 |EFL|*tan(半视场)。请同步更新派生值。'}
    $defaultFields=@(0.0);if($half -gt 0){$defaultFields=@(0.0,($half*0.7),$half)}
    $fields=ConvertTo-AL2List (Get-AL2Setting $req 'evaluation.field_angles_deg' $defaultFields) '场角' 0 85
    if($fields.Count -lt 1 -or $fields.Count -gt 41 -or [Math]::Abs(($fields|Measure-Object -Maximum).Maximum-$half) -gt 0.000001){throw '场点须包含最大设计半视场，且不超过 41 个。'}
    for($i=0;$i -lt $fields.Count;$i++){for($j=0;$j -lt $i;$j++){if([Math]::Abs($fields[$i]-$fields[$j]) -lt 1e-10){throw '场角列表含重复场点；请合并对应权重后输入。'}}}
    $weights=ConvertTo-AL2List (Get-AL2Setting $req 'evaluation.field_weights' @($fields|ForEach-Object{1})) '视场权重' 1 10000 -Integer
    if($weights.Count -ne $fields.Count){throw '视场权重数量须等于实际场点数量。'}
    $wl=ConvertTo-AL2List $req.spectrum.wavelengths_nm '波长/nm' 100 100000
    if($wl.Count -lt 1 -or $wl.Count -gt 21){throw '波长数量须为 1 至 21。'}
    for($i=1;$i -lt $wl.Count;$i++){if($wl[$i] -ge $wl[$i-1]){throw '波长须从长到短严格递减。'}}
    $ref=[int](ConvertTo-AL2Number $req.spectrum.reference_index_1_based '参考波长序号' 1 $wl.Count -Integer)
    $wtw=ConvertTo-AL2List (Get-AL2Setting $req 'spectrum.current_spectral_weights' @($wl|ForEach-Object{1})) '波长权重' 1 10000 -Integer
    if($wtw.Count -ne $wl.Count){throw '波长与权重数量不一致。'}
    $refwl=ConvertTo-AL2Number (Get-AL2Setting $req 'spectrum.reference_wavelength_nm') '参考波长/nm' 100 100000 -Optional
    if($null -ne $refwl -and [Math]::Abs($refwl-$wl[$ref-1]) -gt 0.000001){throw '参考波长数值与序号不一致。'}
    $maxElements=[int](ConvertTo-AL2Number $req.system.max_lens_elements '最大片数' 1 30 -Integer)
    $minElements=ConvertTo-AL2Number (Get-AL2Setting $req 'system.min_lens_elements') '最小镜片数（可选）' 1 30 -Integer -Optional
    if($null -ne $minElements){$minElements=[int]$minElements;if($minElements -gt $maxElements){throw '最小镜片数不能大于最大镜片数。'}}
    $surfaceForm=Get-AL2Setting $req 'system.surface_form' 'spherical'
    if($surfaceForm -isnot [string] -or $surfaceForm -notin @('spherical','spherical_or_aspherical')){throw 'system.surface_form 必须为 spherical 或 spherical_or_aspherical。'}
    $spherical=($surfaceForm -eq 'spherical')
    $asphereCount=ConvertTo-AL2Number (Get-AL2Setting $req 'system.aspheric_surface_count') '非球面数量' 0 (2*$maxElements) -Optional -Integer
    if($spherical -and $null -ne $asphereCount -and $asphereCount -ne 0){throw '全球面要求与非零非球面数量冲突。'}
    $relay=Get-AL2Setting $req 'system.intermediate_image_required' ($efl -lt 0)
    if($relay -isnot [bool]){throw 'intermediate_image_required 必须为 true/false。'}
    $groups=Get-AL2Setting $req 'system.baseline_group_elements' @()
    if(@($groups).Count -gt 0){$groups=ConvertTo-AL2List $groups '镜组片数' 1 30 -Integer;$groupCount=($groups|Measure-Object -Sum).Sum;if($groupCount -gt $maxElements){throw '镜组片数总和超过最大片数。'};if($null -ne $minElements -and $groupCount -lt $minElements){throw '镜组片数总和少于最小镜片数，请同步调整镜组划分。'}}
    $allowedGrades=Get-AL2Setting $req 'materials.final_allowed_grades' @()
    $fixedSequence=Get-AL2Setting $req 'materials.fixed_material_sequence' @()
    foreach($entry in @(@('materials.final_allowed_grades',$allowedGrades),@('materials.fixed_material_sequence',$fixedSequence))){
        if($entry[1] -isnot [array]){throw "$($entry[0]) 必须为精确 CODE V 材料名称数组。"}
        foreach($material in $entry[1]){
            if($material -isnot [string] -or $material -notmatch '^[A-Za-z0-9][A-Za-z0-9_.+-]*_[A-Za-z0-9][A-Za-z0-9_.+-]*$'){throw "$($entry[0]) 含无效材料名称；请使用完整 GLASS_CATALOG 名称。"}
        }
    }
    $fixedRequired=Get-AL2Setting $req 'materials.fixed_material_sequence_required' $false
    if($fixedRequired -and $fixedSequence.Count -eq 0){throw 'fixed_material_sequence_required=true 时必须给出非空 fixed_material_sequence。'}
    if(-not $fixedRequired -and $fixedSequence.Count -gt 0){throw '给定 fixed_material_sequence 时，fixed_material_sequence_required 必须为 true。'}
    if($fixedSequence.Count -gt 0){
        if($fixedSequence.Count -lt 2 -or $fixedSequence.Count -gt $maxElements){throw '固定材料序列的长度须为 2 至 max_lens_elements，每个玻璃元件一项。'}
        if($null -ne $minElements -and $fixedSequence.Count -lt $minElements){throw '固定材料序列的镜片数少于最小镜片数。'}
        if($relay -or $efl -lt 0){
            if($fixedSequence.Count -lt 4){throw '双组中继的固定材料序列至少包含 4 个玻璃元件。'}
            if($groups.Count -gt 0 -and ($groups.Count -ne 2 -or ($groups|Measure-Object -Minimum).Minimum -lt 2 -or ($groups|Measure-Object -Sum).Sum -ne $fixedSequence.Count)){throw '固定材料中继须为两个至少各 2 片的镜组，分组总片数须等于材料序列长度。'}
        }elseif($groups.Count -gt 0 -and ($groups|Measure-Object -Sum).Sum -ne $fixedSequence.Count){throw '镜组总片数须等于固定材料序列长度。'}
        if($allowedGrades.Count -gt 0){foreach($material in $fixedSequence){if($allowedGrades -notcontains $material){throw "固定材料 $material 不在 final_allowed_grades 中。"}}}
    }
    $temperature=ConvertTo-AL2Number (Get-AL2Setting $req 'environment.nominal_design_temperature_c' 22) '名义温度/C' -200 500
    $pressure=ConvertTo-AL2Number (Get-AL2Setting $req 'environment.nominal_pressure_atm' 1) '压力/atm' 0 100
    $ttl=ConvertTo-AL2Number (Get-AL2Setting $req 'mechanical.ttl_mm.max') '总长上限/mm' 0.01 1000000 -Optional
    $rms=ConvertTo-AL2Number (Get-AL2Setting $req 'image_quality.max_rms_wavefront_waves') 'RMS 波前阈值/waves' 0.00000001 1000000 -Optional
    $minGap=ConvertTo-AL2Number (Get-AL2Setting $req 'mechanical.last_surface_to_image_min_mm') '末面至像面间隙/mm' 0 1000000 -Optional
    foreach($rangePath in @('mechanical.ttl_mm','mechanical.last_refracting_vertex_to_image_mm','mechanical.element_center_thickness_mm','mechanical.adjacent_lens_center_air_gap_mm','cold_stop.stop_to_focal_plane_mm')) {
        $range=Get-AL2Setting $req $rangePath
        if($null -eq $range){continue}
        if($range -isnot [System.Management.Automation.PSCustomObject]){throw "$rangePath 必须包含 min/max/target 的对象。"}
        $lo=ConvertTo-AL2Number $range.min "$rangePath.min" 0 1000000 -Optional;$hi=ConvertTo-AL2Number $range.max "$rangePath.max" 0 1000000 -Optional;$target=ConvertTo-AL2Number $range.target "$rangePath.target" 0 1000000 -Optional
        if($null -ne $lo -and $null -ne $hi -and $lo -gt $hi){throw "$rangePath 的下限大于上限。"}
        if($null -ne $target -and (($null -ne $lo -and $target -lt $lo) -or ($null -ne $hi -and $target -gt $hi))){throw "$rangePath 的目标值不在区间内。"}
    }
    # These two min/max ranges are independently measured with the physical
    # STOP aperture. Other competition conditions remain separate requirements.
    $fRangeLo=$null;$fRangeHi=$null
    foreach($rangePath in @('first_order.competition_f_number_range','first_order.f_number_range')){
        $range=Get-AL2Setting $req $rangePath
        if($null -eq $range){continue}
        if($range -isnot [System.Management.Automation.PSCustomObject]){throw "$rangePath 必须为包含 min/max 的对象。"}
        $lo=ConvertTo-AL2Number $range.min "$rangePath.min" 0 1e100 -Optional
        $hi=ConvertTo-AL2Number $range.max "$rangePath.max" 0 1e100 -Optional
        if(($null -ne $lo -and $lo -le 0) -or ($null -ne $hi -and $hi -le 0)){throw "$rangePath 的已给边界须为正有限数值。"}
        if($null -ne $lo -and $null -ne $hi -and $lo -gt $hi){throw "$rangePath 的下限大于上限。"}
        if($null -ne $lo -and ($null -eq $fRangeLo -or $lo -gt $fRangeLo)){$fRangeLo=$lo}
        if($null -ne $hi -and ($null -eq $fRangeHi -or $hi -lt $fRangeHi)){$fRangeHi=$hi}
    }
    if($null -ne $fRangeLo -and $null -ne $fRangeHi -and $fRangeLo -gt $fRangeHi){throw 'competition_f_number_range 与 f_number_range 的交集为空；两个正式 F 数范围须能同时满足。'}
    if(($null -ne $fRangeLo -and $fno -lt $fRangeLo-0.00001) -or ($null -ne $fRangeHi -and $fno -gt $fRangeHi+0.00001)){throw '目标 F 数不在已给定的正式 F 数范围内。请检查焦距修改后是否仍沿用旧入瞳；入瞳应为 |EFL|/目标 F 数。'}
    $scalarLimits=@{
        'first_order.ideal_max_image_semi_height_mm'=@(0,1000000)
        'first_order.entrance_pupil_acceptance_tolerance_mm'=@(0.00000001,1000000)
        'first_order.image_height_acceptance_tolerance_mm'=@(0.00000001,1000000)
        'image_quality.distortion_abs_max_percent'=@(0,1000000)
        'image_quality.geometric_effective_ray_fraction_target'=@(0,1)
        'image_quality.geometric_effective_ray_fraction_min'=@(0,1)
        'image_quality.relative_illumination_min'=@(0,1)
        'image_quality.max_rms_spot_diameter_mm'=@(0,1000000)
        'image_quality.field_curvature_limit_mm'=@(0,1000000)
        'image_quality.chromatic_aberration_limit_mm'=@(0,1000000)
        'mechanical.image_mechanical_clearance_min_mm'=@(0,1000000)
        'mechanical.element_full_aperture_thickness_min_mm'=@(0,1000000)
        'mechanical.element_max_to_min_thickness_ratio_max'=@(1,1000000)
        'mechanical.effective_diameter_to_center_thickness_ratio_max'=@(0.00000001,1000000)
        'mechanical.adjacent_lens_full_aperture_air_clearance_min_mm'=@(0,1000000)
        'mechanical.total_glass_center_thickness_max_mm'=@(0.00000001,1000000)
        'mechanical.effective_aperture_surface_slope_max_deg'=@(0,90)
        'mechanical.initial_profile_check_samples'=@(3,100001)
        'cold_stop.last_powered_surface_to_stop_clearance_min_mm'=@(0,1000000)
        'cold_stop.clear_diameter_mm'=@(0.00000001,1000000)
        'cold_stop.pupil_matching_tolerance'=@(0,1000000)
        'cold_stop.cold_shield_efficiency_min'=@(0,1)
        'detector.fill_factor'=@(0,1)
        'detector.maximum_chief_ray_angle_deg'=@(0,90)
        'detector.detector_temperature_c'=@(-273.15,1000000)
        'materials.transmission_min'=@(0,1)
        'tolerancing.final_yield_target'=@(0,1)
    }
    foreach($path in $scalarLimits.Keys){$null=ConvertTo-AL2Number (Get-AL2Setting $req $path) $path $scalarLimits[$path][0] $scalarLimits[$path][1] -Optional -Integer:($path -eq 'mechanical.initial_profile_check_samples')}
    $fractionMin=Get-AL2Setting $req 'image_quality.geometric_effective_ray_fraction_min'
    $fractionTarget=Get-AL2Setting $req 'image_quality.geometric_effective_ray_fraction_target'
    if($null -ne $fractionMin -and $null -ne $fractionTarget -and [double]$fractionTarget -lt [double]$fractionMin){throw '有效光线比例目标不能小于最低要求。'}
    foreach($path in @('detector.array_pixels_xy','detector.active_size_mm_xy','detector.photosensitive_size_um_xy','detector.ideal_full_fov_deg_xy')){
        $value=Get-AL2Setting $req $path
        if($null -eq $value){continue}
        $pair=ConvertTo-AL2List $value $path 0.00000001 1000000 -Integer:($path -eq 'detector.array_pixels_xy')
        if($pair.Count -ne 2){throw "$path 须包含 X/Y 两个数值。"}
    }
    foreach($path in @('environment.operating_temperature_range_c','environment.storage_temperature_range_c')){
        $value=Get-AL2Setting $req $path
        if($null -eq $value){continue}
        if($value -is [array]){
            $range=ConvertTo-AL2List $value $path -273.15 1000000
            if($range.Count -ne 2 -or $range[0] -gt $range[1]){throw "$path 须为按下限、上限排列的两个温度。"}
        }elseif($value -is [System.Management.Automation.PSCustomObject]){
            $low=ConvertTo-AL2Number $value.min ($path+'.min') -273.15 1000000
            $high=ConvertTo-AL2Number $value.max ($path+'.max') -273.15 1000000
            if($low -gt $high){throw "$path 的下限不能大于上限。"}
        }else{throw "$path 必须为上下限数组或 min/max 对象。"}
    }
    $mtfMin=ConvertTo-AL2Number (Get-AL2Setting $req 'image_quality.system_mtf_at_nyquist_min') '系统 MTF 下限' 0 1 -Optional
    $pixel=Get-AL2Setting $req 'detector.pixel_pitch_um_xy' @()
    $nyquist=ConvertTo-AL2Number (Get-AL2Setting $req 'detector.nyquist_frequency_lp_per_mm') 'Nyquist 频率' 0.000001 1000000 -Optional
    if(@($pixel).Count -gt 0){$pixel=ConvertTo-AL2List $pixel '像元间距/um' 0.0001 1000000;if($pixel.Count -ne 2){throw '像元间距必须包含 X/Y 两个值。'};if($null -eq $nyquist){$nyquist=1000/(2*($pixel|Measure-Object -Maximum).Maximum)}}
    if($null -ne $mtfMin -and $null -eq $nyquist){throw '给定系统 MTF 目标时必须提供 Nyquist 频率或像元间距。'}
    $frequencies=Get-AL2Setting $req 'evaluation.mtf_frequencies_lp_per_mm' @()
    if(@($frequencies).Count -eq 0 -and $null -ne $nyquist){$frequencies=@($nyquist/4,$nyquist/2,$nyquist)}
    if(@($frequencies).Count -gt 0){$frequencies=ConvertTo-AL2List $frequencies 'MTF 频率/lp/mm' 0.000001 1000000}
    if($null -ne $nyquist -and $frequencies -notcontains $nyquist){$frequencies=@($frequencies)+@($nyquist)}
    Set-AL2Field $req 'evaluation.mtf_frequencies_lp_per_mm' @($frequencies|Sort-Object -Unique)
    if($null -ne $nyquist){Set-AL2Field $req 'detector.nyquist_frequency_lp_per_mm' $nyquist}
    if($null -ne $mtfMin -and $null -eq (Get-AL2Setting $req 'image_quality.mtf_acceptance_field_scope')){$assumptions.Add([pscustomobject]@{path='image_quality.mtf_acceptance_field_scope';value='all_requested_fields';reason='未指定验收场域，按完整设计场的最差方向评价。'})}
    if($null -ne $mtfMin -and $null -eq (Get-AL2Setting $req 'detector.photosensitive_size_um_xy')){$warnings.Add('像元光敏尺寸未给定：报告光学 MTF，并另列按像元间距构造的理想矩形像元模型；系统结论带模型条件。')}
    if($null -eq $rms -and $null -eq $mtfMin){$warnings.Add('尚未指定像质验收阈值；将最小化波前/光斑并返回候选，不宣称像质达标。')}
    $eflTol=ConvertTo-AL2Number (Get-AL2Setting $req 'first_order.efl_acceptance_tolerance_mm') '焦距验收容差/mm' 0.00000001 1000000 -Optional
    if($null -eq $eflTol){$eflTol=[Math]::Max(0.0001,[Math]::Abs($efl)*0.0001);$assumptions.Add([pscustomobject]@{path='first_order.efl_acceptance_tolerance_mm';value=$eflTol;reason='未给正式容差，初始结构筛选采用目标焦距的0.01%，至少0.0001mm。'})}
    $search=[ordered]@{max_candidates=8;keep_top=3;time_budget_s=600;codev_home='C:\CODEV2026';seed_dirs=@();seed_files=@();catalog_pool_size=120;random_seed=20261112;optimization_cycles=2;refinement_rounds=2;optimization_nrd=24;verification_nrd=60;ray_rings=3;ray_angles=16;generated_candidates=4;max_stage_seconds=60;discover_project_seeds=$true;material_variants=2;curriculum_apertures=@(0.5,0.75,1.0)}
    if($inputKind -ne 'legacy'){foreach($p in $searchInput.PSObject.Properties){if(-not $search.Contains($p.Name)){throw "未知搜索设置 search.$($p.Name)，请修正字段名。"}}}
    foreach($key in @('max_candidates','keep_top','time_budget_s','codev_home','seed_dirs')){if($Defaults.ContainsKey($key) -and $null -ne $Defaults[$key]){$search[$key]=$Defaults[$key]}}
    foreach($key in @($search.Keys)){ $p=Get-AL2Field $searchInput $key;if($p.Exists -and $null -ne $p.Value){$search[$key]=$p.Value}}
    $ranges=@{max_candidates=@(1,200);keep_top=@(1,30);time_budget_s=@(30,86400);catalog_pool_size=@(1,1000);random_seed=@(0,2147483646);optimization_cycles=@(0,100);refinement_rounds=@(0,20);optimization_nrd=@(8,480);verification_nrd=@(16,960);ray_rings=@(1,16);ray_angles=@(8,128);generated_candidates=@(0,100);max_stage_seconds=@(5,3600);material_variants=@(0,30)}
    foreach($key in $ranges.Keys){$search[$key]=ConvertTo-AL2Number $search[$key] "search.$key" $ranges[$key][0] $ranges[$key][1] -Integer:($key -ne 'time_budget_s' -and $key -ne 'max_stage_seconds')}
    $search.discover_project_seeds=ConvertTo-AL2Boolean $search.discover_project_seeds 'search.discover_project_seeds'
    if($search.keep_top -gt $search.max_candidates){$search.keep_top=$search.max_candidates;$warnings.Add('保留数超过候选预算，已按本轮候选预算保留。')}
    $search.curriculum_apertures=ConvertTo-AL2List $search.curriculum_apertures '渐进孔径比例' 0.1 1
    if($search.curriculum_apertures -notcontains 1){$search.curriculum_apertures=@($search.curriculum_apertures)+@(1.0)}
    $baseDir=if($SourcePath){[IO.Path]::GetDirectoryName([IO.Path]::GetFullPath($SourcePath))}else{$PSScriptRoot}
    foreach($key in @('codev_home','seed_dirs','seed_files')) {
        if($key -eq 'codev_home' -and $search[$key] -isnot [string]){throw 'codev_home 必须为目录字符串。'}
        if($key -ne 'codev_home' -and $search[$key] -isnot [array]){throw "$key 必须为路径数组。"}
        $paths=@();foreach($entry in @($search[$key])){if($entry -isnot [string] -or -not $entry.Trim() -or $entry -match '["\r\n]'){throw "$key 含无效路径。"};$p=[Environment]::ExpandEnvironmentVariables($entry.Trim());if(-not [IO.Path]::IsPathRooted($p)){$p=Join-Path $baseDir $p};$paths+=[IO.Path]::GetFullPath($p)}
        if($key -eq 'codev_home'){$search[$key]=$paths[0]}else{$search[$key]=@($paths|Select-Object -Unique)}
    }
    $unverified=Get-AL2UnverifiedRequirements $req
    foreach($item in $unverified){$warnings.Add("未识别的指标已保留：$($item.path)；本轮不能把该项计为已验证通过。")}
    $spec=[pscustomobject]@{name=$name;efl_mm=$efl;efl_tolerance_mm=$eflTol;f_number=$fno;entrance_pupil_mm=$epd;half_field_deg=$half;fields_deg=$fields;field_weights=$weights;wavelengths_nm=$wl;reference_index=$ref;spectral_weights=$wtw;min_elements=$minElements;max_elements=$maxElements;spherical_only=$spherical;allow_aspheres=(-not $spherical);intermediate_image_required=$relay;group_elements=@($groups);temperature_c=$temperature;pressure_atm=$pressure;max_total_length_mm=$ttl;min_back_focus_mm=$minGap;max_rms_wavefront_waves=$rms;mechanical=$req.mechanical;cold_stop=$req.cold_stop;image_quality=$req.image_quality;detector=$req.detector;evaluation=$req.evaluation;materials=$req.materials;tolerancing=$req.tolerancing;first_order=$req.first_order;system=$req.system;spectrum=$req.spectrum;environment=$req.environment;search_options=[pscustomobject]$search;codev_home=$search.codev_home;seed_dirs=$search.seed_dirs;catalog_pool_size=$search.catalog_pool_size;requirements=$req;unverified_requirements=$unverified}
    $spec|Add-Member -NotePropertyName structure -NotePropertyValue (Copy-AL2Object $structure)
    if($null -eq (Get-Command Get-AL4ArchitecturePlan -ErrorAction SilentlyContinue)){throw '缺少结构规划模块 Get-AL4ArchitecturePlan；请通过完整 AutoLens 入口加载程序。'}
    $plan=Get-AL4ArchitecturePlan -Spec $spec
    if($null -eq $plan -or $plan.supported -isnot [bool]){throw '结构规划器未返回有效的可执行计划（supported 须为布尔值）。'}
    $spec|Add-Member -NotePropertyName architecture_plan -NotePropertyValue $plan
    foreach($assumption in @($plan.assumptions)){if($null -ne $assumption){$assumptions.Add($assumption)}}
    if(-not $plan.supported){$warnings.Add('所选结构策略暂无可执行模板：'+[string]$plan.reason)}
    if(-not $structure.enabled){$warnings.Add('额外工程结构偏好已关闭；基础几何与完整光束证据门禁仍执行，不能据此导出非物理处方。')}
    $values=@{schema_version=2;name=$name;efl_mm=$efl;f_number=$fno;half_field_deg=$half;wavelengths_nm=$wl;reference_index=$ref;spectral_weights=$wtw;min_elements=$minElements;max_elements=$maxElements;max_total_length_mm=$ttl;min_back_focus_mm=$minGap;max_rms_wavefront_waves=$rms;max_candidates=$search.max_candidates;keep_top=$search.keep_top;time_budget_s=$search.time_budget_s;codev_home=$search.codev_home;seed_dirs=$search.seed_dirs;catalog_pool_size=$search.catalog_pool_size;architecture=$structure.architecture;stop_position=$structure.stop_position}
    $sha='';if($SourcePath -and (Test-Path -LiteralPath $SourcePath -PathType Leaf)){$sha=(Get-FileHash -LiteralPath $SourcePath -Algorithm SHA256).Hash}
    return [pscustomobject]@{Spec=$spec;Requirements=$req;SourceDocument=$original;SourcePath=$SourcePath;SourceSha256=$sha;Search=[pscustomobject]$search;Values=$values;Assumptions=@($assumptions.ToArray());Warnings=@($warnings.ToArray());InputKind=$inputKind;UnverifiedRequirements=$unverified}
}
function Read-AutoLensRequest {
    param([Parameter(Mandatory=$true)][string]$Path,[hashtable]$Defaults=@{})
    $p=[IO.Path]::GetFullPath($Path)
    if(-not (Test-Path -LiteralPath $p -PathType Leaf)){throw "配置文件不存在：$p"}
    if((Get-Item -LiteralPath $p).Length -gt 4194304){throw '配置文件超过 4 MB，请选择指标 JSON。'}
    $text=[IO.File]::ReadAllText($p)
    if(-not $text.TrimStart().StartsWith('{')){throw 'JSON 顶层必须为配置对象。'}
    try{$raw=$text|ConvertFrom-Json -ErrorAction Stop}catch{throw ('JSON格式错误：'+$_.Exception.Message)}
    return ConvertTo-AL2Request -Document $raw -SourcePath $p -Defaults $Defaults
}
function Read-AutoLensGuiConfig {
    param([Parameter(Mandatory=$true)][string]$Path,[Parameter(Mandatory=$true)][hashtable]$Defaults)
    $r=Read-AutoLensRequest -Path $Path -Defaults $Defaults
    $mappings=@('保留完整原始指标；所有场点、冷光阑、机械边界和像质要求进入本轮请求。','负有符号焦距直接传入 CODE V；没有 RMS 门限时按已给 MTF 指标优化。','表单修改会记录为显式覆盖，不会丢弃隐藏指标。')
    $warnings=@($r.Warnings)+@($r.Assumptions|ForEach-Object{"$($_.path)：$($_.value)；$($_.reason)"})
    return [pscustomobject]@{Values=$r.Values;SourceDocument=$r.SourceDocument;SourcePath=$r.SourcePath;SourceSha256=$r.SourceSha256;Format=$(if($r.InputKind -eq 'legacy'){'基础运行配置'}else{'完整设计指标 / v2请求'});Mappings=$mappings;Warnings=$warnings;Blockers=@();ImportedFields=@($r.Values.Keys);MissingFields=@();Request=$r}
}
function Get-AL2DesignImageFieldBinding {
    param([Parameter(Mandatory=$true)]$Spec)
    $diameter=ConvertTo-AL2Number (Get-AL2Setting $Spec 'detector.design_image_circle_diameter_mm') '设计像面直径/mm' 0.000001 2000000 -Optional
    $result=[pscustomobject]@{available=$false;diameter_mm=$diameter;semi_height_mm=$null;reason='未指定与当前设计场一致的设计像面直径；保持角度输入。'}
    if($null -eq $diameter){return $result}
    $height=$diameter/2
    $current=[Math]::Abs([double]$Spec.efl_mm)*[Math]::Tan([double]$Spec.half_field_deg*[Math]::PI/180)
    $specified=ConvertTo-AL2Number (Get-AL2Setting $Spec 'first_order.ideal_max_image_semi_height_mm') '理想最大像高/mm' 0 1000000 -Optional
    if([Math]::Abs($current-$height) -gt 0.000001 -or ($null -ne $specified -and [Math]::Abs($specified-$height) -gt 0.000001)){return $result}
    $result.available=$true;$result.semi_height_mm=$height;$result.reason='保持设计像面直径和各场点像高，随焦距逐点重新换算场角。'
    return $result
}
function Update-AL2DerivedDetectorFields {
    param($Requirements,[double]$Efl,$Overrides)
    $size=Get-AL2Setting $Requirements 'detector.active_size_mm_xy' @()
    if(@($size).Count -eq 0){return}
    $size=ConvertTo-AL2List $size '有效像面宽高/mm' 0.000001 2000000
    if($size.Count -ne 2){throw '有效像面尺寸须包含 X/Y 两个值。'}
    $factor=360/[Math]::PI
    $derived=@{
        'detector.ideal_full_fov_deg_xy'=@(([Math]::Atan($size[0]/(2*[Math]::Abs($Efl)))*$factor),([Math]::Atan($size[1]/(2*[Math]::Abs($Efl)))*$factor))
        'detector.ideal_diagonal_full_fov_deg'=([Math]::Atan([Math]::Sqrt($size[0]*$size[0]+$size[1]*$size[1])/(2*[Math]::Abs($Efl)))*$factor)
    }
    foreach($path in $derived.Keys){
        $old=Get-AL2Setting $Requirements $path
        if($null -eq $old){continue}
        Set-AL2Field $Requirements $path $derived[$path]
        if($null -ne $Overrides){$Overrides.Add([pscustomobject]@{field=$path;old=$old;new=$derived[$path];reason='derive_detector_angles_from_fixed_active_size'})}
    }
}
function New-AutoLensRunDocument {
    param($SourceDocument,[Parameter(Mandatory=$true)][hashtable]$Values,[Parameter(Mandatory=$true)][string]$Root,[string]$SourcePath='',[Nullable[bool]]$PreserveImageHeight=$null)
    $typed=@{}
    foreach($key in $Values.Keys){$typed[$key]=$Values[$key]}
    foreach($key in @('efl_mm','f_number','half_field_deg','reference_index','min_elements','max_elements','max_total_length_mm','min_back_focus_mm','max_rms_wavefront_waves','max_candidates','keep_top','time_budget_s')){
        if($key -eq 'min_elements' -and -not $Values.ContainsKey($key)){continue}
        $typed[$key]=ConvertTo-AL2Number $Values[$key] $key -Optional:($key -in @('min_elements','max_total_length_mm','min_back_focus_mm','max_rms_wavefront_waves'))
    }
    $typed.wavelengths_nm=ConvertTo-AL2List $Values.wavelengths_nm 'wavelengths_nm' 100 100000
    $typed.spectral_weights=ConvertTo-AL2List $Values.spectral_weights 'spectral_weights' 1 10000 -Integer
    $typed.seed_dirs=@($Values.seed_dirs)
    $typed.schema_version=1
    $overrides=New-Object 'System.Collections.Generic.List[object]'
    if($null -eq $SourceDocument){
        $legacy=@{}+$typed
        $legacy.Remove('architecture');$legacy.Remove('stop_position')
        $legacy.structure=[pscustomobject]@{enabled=$true;architecture=$(if($typed.ContainsKey('architecture')){$typed.architecture}else{'auto'});stop_position=$(if($typed.ContainsKey('stop_position')){$typed.stop_position}else{'auto'});limits=[pscustomobject]@{}}
        $base=ConvertTo-AL2Request -Document ([pscustomobject]$legacy) -SourcePath (Join-Path $Root 'spec.json')
        $req=Copy-AL2Object $base.Requirements
    } else {
        $base=ConvertTo-AL2Request -Document (Copy-AL2Object $SourceDocument) -SourcePath $SourcePath
        $req=Copy-AL2Object $base.Requirements
        $imageBinding=Get-AL2DesignImageFieldBinding -Spec $base.Spec
        $preserveImage=if($null -eq $PreserveImageHeight){$imageBinding.available -and [Math]::Abs([double]$typed.half_field_deg-[double]$base.Spec.half_field_deg) -lt 1e-10}else{[bool]$PreserveImageHeight}
        if($preserveImage -and -not $imageBinding.available){throw '当前源配置没有与设计半视场一致的固定像面直径，不能自动保持像高；请使用角度输入或修正源配置。'}
        $changed=@{}
        foreach($key in @('name','efl_mm','f_number','half_field_deg','wavelengths_nm','reference_index','spectral_weights','min_elements','max_elements','max_total_length_mm','min_back_focus_mm','max_rms_wavefront_waves','architecture','stop_position')){
            if($key -in @('min_elements','architecture','stop_position') -and -not $typed.ContainsKey($key)){continue}
            if($key -eq 'half_field_deg' -and $preserveImage){continue}
            $old=$base.Values[$key];$new=$typed[$key]
            $oldText=ConvertTo-Json -InputObject $old -Depth 8 -Compress;$newText=ConvertTo-Json -InputObject $new -Depth 8 -Compress
            if($oldText -ne $newText){$changed[$key]=$true;$overrides.Add([pscustomobject]@{field=$key;old=$old;new=$new})}
        }
        if($changed.name){Set-AL2Field $req 'project' ([string]$typed.name)}
        if($changed.efl_mm){
            Set-AL2Field $req 'first_order.codev_signed_efl_target_mm' $typed.efl_mm
            Set-AL2Field $req 'first_order.efl_magnitude_target_mm' ([Math]::Abs($typed.efl_mm))
        }
        if($changed.efl_mm -or $changed.f_number){
            $eflNow=ConvertTo-AL2Number (Get-AL2Setting $req 'first_order.codev_signed_efl_target_mm' (Get-AL2Setting $req 'first_order.efl_magnitude_target_mm')) '焦距'
            if([Math]::Abs($eflNow) -lt 0.01){throw '有效焦距的幅值必须至少为 0.01 mm。'}
            if($typed.f_number -le 0){throw 'F 数须大于零。'}
            Set-AL2Field $req 'first_order.paraxial_f_number_derived' $typed.f_number
            $epdNow=[Math]::Abs($eflNow)/$typed.f_number
            Set-AL2Field $req 'first_order.entrance_pupil_diameter_mm' $epdNow
            $overrides.Add([pscustomobject]@{field='entrance_pupil_mm';old=$base.Spec.entrance_pupil_mm;new=$epdNow;reason='derive_from_fixed_gui_f_number_and_efl'})
        }
        if($changed.efl_mm -and $preserveImage){
            $oldEfl=[Math]::Abs([double]$base.Spec.efl_mm);$newEfl=[Math]::Abs([double]$typed.efl_mm)
            $newHalf=[Math]::Atan($imageBinding.semi_height_mm/$newEfl)*180/[Math]::PI
            $newFields=@($base.Spec.fields_deg|ForEach-Object{if([Math]::Abs([double]$_-[double]$base.Spec.half_field_deg) -lt 1e-10){$newHalf}else{[Math]::Atan(($oldEfl*[Math]::Tan([double]$_*[Math]::PI/180))/$newEfl)*180/[Math]::PI}})
            Set-AL2Field $req 'first_order.design_half_field_deg' $newHalf
            Set-AL2Field $req 'first_order.design_full_field_deg' (2*$newHalf)
            Set-AL2Field $req 'evaluation.field_angles_deg' $newFields
            $overrides.Add([pscustomobject]@{field='half_field_deg';old=$base.Spec.half_field_deg;new=$newHalf;reason='preserve_design_image_circle'})
            $overrides.Add([pscustomobject]@{field='fields_deg';old=$base.Spec.fields_deg;new=$newFields;reason='preserve_each_ideal_image_height'})
        }elseif($changed.half_field_deg){
            $oldHalf=$base.Spec.half_field_deg;$newHalf=$typed.half_field_deg
            $newFields=@(if($newHalf -eq 0){0.0}elseif($oldHalf -gt 0){$base.Spec.fields_deg|ForEach-Object{$_*$newHalf/$oldHalf}}else{0.0;($newHalf*0.7);$newHalf})
            Set-AL2Field $req 'first_order.design_half_field_deg' $newHalf
            Set-AL2Field $req 'first_order.design_full_field_deg' (2*$newHalf)
            Set-AL2Field $req 'evaluation.field_angles_deg' $newFields
            if($newFields.Count -ne $base.Spec.field_weights.Count){Set-AL2Field $req 'evaluation.field_weights' @($newFields|ForEach-Object{1})}
        }
        if($changed.efl_mm -or $changed.half_field_deg){
            $e=[Math]::Abs([double](Get-AL2Setting $req 'first_order.codev_signed_efl_target_mm' (Get-AL2Setting $req 'first_order.efl_magnitude_target_mm')))
            $a=[double](Get-AL2Setting $req 'first_order.design_half_field_deg')
            Set-AL2Field $req 'first_order.ideal_max_image_semi_height_mm' ($e*[Math]::Tan($a*[Math]::PI/180))
        }
        if($changed.efl_mm){Update-AL2DerivedDetectorFields -Requirements $req -Efl ([double]$typed.efl_mm) -Overrides $overrides}
        if($changed.wavelengths_nm){
            Set-AL2Field $req 'spectrum.wavelengths_nm' $typed.wavelengths_nm
            Set-AL2Field $req 'spectrum.band_um' @((($typed.wavelengths_nm|Measure-Object -Minimum).Minimum/1000),(($typed.wavelengths_nm|Measure-Object -Maximum).Maximum/1000))
        }
        if($changed.reference_index){Set-AL2Field $req 'spectrum.reference_index_1_based' $typed.reference_index}
        if($changed.reference_index -or $changed.wavelengths_nm){
            $ri=ConvertTo-AL2Number $typed.reference_index 'reference_index' 1 $typed.wavelengths_nm.Count -Integer
            Set-AL2Field $req 'spectrum.reference_wavelength_nm' $typed.wavelengths_nm[[int]$ri-1]
        }
        if($changed.spectral_weights){Set-AL2Field $req 'spectrum.current_spectral_weights' $typed.spectral_weights}
        if($changed.min_elements){Set-AL2Field $req 'system.min_lens_elements' $typed.min_elements}
        if($changed.max_elements){Set-AL2Field $req 'system.max_lens_elements' $typed.max_elements}
        if($changed.max_total_length_mm){Set-AL2Field $req 'mechanical.ttl_mm.max' $typed.max_total_length_mm}
        if($changed.min_back_focus_mm){Set-AL2Field $req 'mechanical.last_surface_to_image_min_mm' $typed.min_back_focus_mm}
        if($changed.max_rms_wavefront_waves){Set-AL2Field $req 'image_quality.max_rms_wavefront_waves' $typed.max_rms_wavefront_waves}
        if($changed.architecture){Set-AL2Field $req 'structure.architecture' ([string]$typed.architecture)}
        if($changed.stop_position){Set-AL2Field $req 'structure.stop_position' ([string]$typed.stop_position)}
    }
    $search=Copy-AL2Object $base.Search
    foreach($key in @('max_candidates','keep_top','time_budget_s','codev_home','seed_dirs')){Set-AL2Field $search $key $typed[$key]}
    if($typed.ContainsKey('catalog_pool_size') -and $null -ne $typed.catalog_pool_size){Set-AL2Field $search 'catalog_pool_size' $typed.catalog_pool_size}
    $document=[pscustomobject]@{schema_version=2;document_type='autolens_run_request';requirements=$req;search=$search;source=[pscustomobject]@{path=$SourcePath;sha256=$base.SourceSha256};overrides=@($overrides.ToArray())}
    $check=ConvertTo-AL2Request -Document $document -SourcePath (Join-Path $Root 'spec.json')
    if(-not (Test-Path -LiteralPath (Join-Path $check.Spec.codev_home 'codevm.exe') -PathType Leaf)){throw 'CODE V 安装目录中没有 codevm.exe，请检查路径。'}
    # Return normalized execution paths, while preserving the complete source requirement tree.
    $document.search=$check.Search
    return $document
}
