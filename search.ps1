# AutoLens 0.3 multi-start synthesis, constrained native optimization and verification.
function Set-AL2Status([string]$Phase,[string]$Message,[string]$State='running') {
    $done=$script:AL2Results.Count;$total=$script:AL2Total
    $report=Join-Path $script:AL2RunDir 'report.html'
    $script:AL2StatusSnapshot=[pscustomobject][ordered]@{state=$State;phase=$Phase;message=$Message;completed=$done;total=$total;counts=$script:AL2Counts;elapsed_seconds=[Math]::Round($script:AL2Clock.Elapsed.TotalSeconds,2);report_path=$report;updated=(Get-Date).ToString('o')}
    $script:AL2LastHeartbeat=$script:AL2Clock.Elapsed.TotalSeconds
    Write-ALJson $script:AL2StatusSnapshot (Join-Path $script:AL2RunDir 'status.json')
    Write-Host $Message
}
function Get-AL2Sources {
    param($Request,[string]$Directory)
    $spec=$Request.Spec;$opt=$spec.search_options
    $requestedFamily=[string](Get-AL2Setting $spec 'structure.architecture' 'auto')
    if($requestedFamily -in @('fisheye','reflective','catadioptric')){throw ('UNSUPPORTED_OPTICAL_BACKEND: '+[string](Get-AL2Setting $spec 'architecture_plan.reason' 'This family requires an independent projection/reflection backend.'))}
    $native=New-Object 'System.Collections.Generic.List[object]';$excluded=New-Object 'System.Collections.Generic.List[object]'
    $paths=New-Object 'System.Collections.Generic.List[string]';$dirs=@($opt.seed_dirs)
    $acceptedFiles=@{};$duplicateSources=0
    # The static parser emits the exact text that IN will receive. Keep case,
    # materials, commands and numbers intact, even for similarly named lenses.
    $staticPrescriptions=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
    foreach($file in @($opt.seed_files)){if($file){[void]$paths.Add([string]$file)}}
    $explicitPathCount=$paths.Count
    if($opt.discover_project_seeds){
        $requestSources=Get-AL2Setting $Request.Requirements 'sources' @();$inferred=@()
        foreach($source in $requestSources){if($source -is [string] -and [IO.File]::Exists($source)){
            $inferred+=,[IO.Path]::GetDirectoryName($source)
            if([IO.Path]::GetExtension($source).ToLowerInvariant() -in @('.len','.seq')){[void]$paths.Add($source)}
        }}
        $inferred=@($inferred|Select-Object -Unique)
        foreach($d in $inferred){
            # Prefer the specific project directory over a broader parent containing a requirements note.
            $parentOfAnother=@($inferred|Where-Object{$_ -ne $d -and $_.StartsWith($d.TrimEnd('\')+'\',[StringComparison]::OrdinalIgnoreCase)}).Count -gt 0
            if(-not $parentOfAnother -and $dirs -notcontains $d){$dirs+=,$d}
        }
    }
    foreach($dir in @($dirs|Select-Object -Unique)){
        Assert-AL2Active
        if(-not [IO.Directory]::Exists($dir)){[void]$excluded.Add([pscustomobject]@{source=$dir;reason='Directory does not exist.'});continue}
        $files=@(Get-ChildItem -LiteralPath $dir -Filter '*.len' -File -ErrorAction SilentlyContinue)
        # One subordinate directory is inspected, never the whole drive or unrelated parent trees.
        foreach($child in @(Get-ChildItem -LiteralPath $dir -Directory -ErrorAction SilentlyContinue|Where-Object{$_.Name -notmatch 'Rejected|Interrupted|backup|\.runtime|^runs$'})){
            $files+=@(Get-ChildItem -LiteralPath $child.FullName -Filter '*.len' -File -ErrorAction SilentlyContinue)
        }
        foreach($file in @($files|Where-Object{$_.Name -notmatch '\.\d+\.len$|Rejected|Interrupted'}|Sort-Object @{Expression={if($_.Name -match 'Pending|Optimized|Result'){0}else{1}}},@{Expression='LastWriteTime';Descending=$true}|Select-Object -First 40)){[void]$paths.Add($file.FullName)}
    }
    for($pathIndex=0;$pathIndex -lt $paths.Count;$pathIndex++){
        Assert-AL2Active
        $path=$paths[$pathIndex]
        try{
            if(-not [IO.File]::Exists($path)){throw 'Seed file does not exist.'}
            $extension=[IO.Path]::GetExtension($path).ToLowerInvariant()
            if($extension -notin @('.len','.seq')){throw 'Only LEN or statically checked prescription SEQ is accepted.'}
            $hash=(Get-FileHash -LiteralPath $path -Algorithm SHA256).Hash
            $fileKey=$extension+$hash
            if($acceptedFiles.ContainsKey($fileKey)){$duplicateSources++;continue}
            $text=$null;$elements=0
            if($extension -eq '.seq'){
                $text=[IO.File]::ReadAllText($path)
                $checked=Test-AutoLensStaticPrescription -Text $text -Spec $spec
                if(-not $checked.Valid){throw ('Unsafe/non-prescription SEQ: '+$checked.Reason)}
                $text=$checked.NormalizedText;if(-not $text){$text=$checked.PrescriptionText}
                if(-not $text){throw 'Static parser did not return a normalized prescription.'}
                $elements=$checked.Elements
                if(-not $staticPrescriptions.Add($text)){$duplicateSources++;$acceptedFiles[$fileKey]=$true;continue}
            }
            $acceptedFiles[$fileKey]=$true
            $origin=if($pathIndex -lt $explicitPathCount){'seed_files'}else{'discovered_seed'}
            [void]$native.Add([pscustomobject]@{Id=('seed_'+$hash.Substring(0,10));Title=[IO.Path]::GetFileNameWithoutExtension($path);SourceType=$(if($extension -eq '.len'){'native_len'}else{'static_seq'});SourcePath=$path;SourceSha256=$hash;PrescriptionText=$text;Elements=$elements;VariantIndex=0;SourceOrigin=$origin})
        }catch{[void]$excluded.Add([pscustomobject]@{source=$path;reason=$_.Exception.Message})}
    }
    $proxy=Copy-AL2Object $spec;$proxy.efl_mm=[Math]::Abs($spec.efl_mm)
    $catalog=Get-AutoLensCatalog -CodeVHome $spec.codev_home -SeedDirs @($opt.seed_dirs) -Spec $proxy
    $generated=@();$generationError=$null;$generationDiagnosticsPath=$null;$generationReasons=@();$generationBudget=0.0;$generationElapsed=0.0
    if($opt.generated_candidates -gt 0){
        # Reserve most of the run for independent native measurement and
        # verification. Exhausting this local sourcing slice returns already
        # screened seeds; a user cancellation or global budget still aborts.
        $generationBudget=[Math]::Min(45.0,.2*[double]$opt.time_budget_s)
        $generationClock=[Diagnostics.Stopwatch]::StartNew()
        try{$generated=@(Get-AL2GeneratedSeeds -Spec $spec -OutDir (Join-Path $Directory 'generated') -Count ([int]$opt.generated_candidates) -TimeBudgetSeconds $generationBudget)}
        catch{if($_.Exception.Message -in @('AUTOLENS_BUDGET','AUTOLENS_CANCELLED')){throw};$generationError=$_.Exception.Message;[void]$excluded.Add([pscustomobject]@{source='generator';reason=$generationError})}
        finally{$generationClock.Stop();$generationElapsed=$generationClock.Elapsed.TotalSeconds}
        $diagnosticFile=Join-Path $Directory 'generated\generation_diagnostics.json'
        if([IO.File]::Exists($diagnosticFile)){
            $generationDiagnosticsPath='generated/generation_diagnostics.json'
            try{
                $diagnostic=[IO.File]::ReadAllText($diagnosticFile)|ConvertFrom-Json
                $why=[string](Get-AL2Setting $diagnostic 'reason' '')
                if($why){$generationReasons+=,$why}
                if((Get-AL2Setting $diagnostic 'termination_reason') -eq 'AUTOLENS_GENERATION_SLICE'){
                    $generationReasons+=,[string](Get-AL2Setting $diagnostic 'termination_context' 'The generation time slice expired; completed screened seeds were retained for native verification.')
                }
                if($generated.Count -eq 0){
                    $attemptRows=Get-AL2Setting $diagnostic 'attempts' @()
                    foreach($attempt in $attemptRows){
                        $why=[string](Get-AL2Setting $attempt 'reason' '')
                        if($why){$generationReasons+=,$why}
                        $failureRows=Get-AL2Setting $attempt 'failures' @()
                        foreach($failure in $failureRows){if($failure){$generationReasons+=,[string]$failure}}
                    }
                }
            }catch{$generationReasons+=,('Generation diagnostic could not be read: '+$_.Exception.Message)}
        }
        if($generationError){$generationReasons+=,$generationError}
        if($generated.Count -eq 0 -and $generationReasons.Count -eq 0){$generationReasons+=,'No generated structure passed geometry and real-ray screening within the requested construction/trial budget.'}
        $generationReasons=@($generationReasons|Select-Object -Unique)
    }
    $uniqueCatalog=@(foreach($entry in $catalog.Entries){
        Assert-AL2Active
        # Patent records share container files. Compare each parsed record, never the container.
        if($entry.PrescriptionText -and -not $staticPrescriptions.Add($entry.PrescriptionText)){$duplicateSources++;continue}
        $entry
    })
    # Generated entries carry their own optimization stages and architecture gates.
    # Identical IN text with a different gate (or a plain static import) is a separate start.
    $generatedPolicies=[Collections.Generic.Dictionary[string,object]]::new([StringComparer]::Ordinal)
    $uniqueGenerated=@(foreach($entry in $generated){
        Assert-AL2Active
        $text=[string]$entry.PrescriptionText
        if($text){
            if(-not $generatedPolicies.ContainsKey($text)){
                $generatedPolicies[$text]=[Collections.Generic.HashSet[string]]::new([StringComparer]::Ordinal)
            }
            $policy=Get-AL2Setting $entry 'GenerationDetails.architecture'
            $policyText=ConvertTo-Json -InputObject $policy -Depth 64 -Compress
            if(-not $generatedPolicies[$text].Add($policyText)){$duplicateSources++;continue}
        }
        $entry
    })
    $variantLimit=[int]$opt.material_variants
    if(Get-AL2Setting $spec.materials 'fixed_material_sequence_required' $false){$variantLimit=0}
    $queue=@(Get-AL2SourceQueue -Native $native.ToArray() -Catalog $uniqueCatalog -Generated $uniqueGenerated -Limit $opt.max_candidates -VariantLimit $variantLimit)
    $slot=0
    $selection=@(foreach($entry in $queue){
        $slot++
        $origin=$entry.SourceOrigin
        if(-not $origin){$origin=if($entry.SourceType -eq 'generated'){'generator'}else{'catalog'}}
        $baseId=if($entry.BaseId){$entry.BaseId}else{$entry.Id}
        [pscustomobject]@{
            slot=$slot; id=$entry.Id; source_type=$entry.SourceType; source=$entry.SourcePath
            origin=$origin; base_id=$baseId; variant_index=[int]$entry.VariantIndex
        }
    })
    $summary=[pscustomobject]@{
        native_found=$native.Count; generated=$generated.Count; catalog=$catalog.Counts; queued=$queue.Count
        duplicate_sources_skipped=$duplicateSources; queue_selection=$selection
        generation_error=$generationError; generation_time_budget_s=$generationBudget
        generation_elapsed_seconds=$generationElapsed; generation_diagnostics_path=$generationDiagnosticsPath
        generation_reasons=$generationReasons; architecture_plan=(Get-AL2Setting $spec 'architecture_plan')
        excluded=@($excluded.ToArray()); catalog_exclusion_count=$catalog.Excluded.Count
    }
    return [pscustomobject]@{Entries=$queue;Summary=$summary}
}
function Get-AL2SourceQueue {
    param([object[]]$Native,[object[]]$Catalog,[object[]]$Generated,[int]$Limit,[int]$VariantLimit)
    $library=@($Native)+@($Catalog)
    $queue=New-Object 'Collections.Generic.List[object]'
    $libraryIndex=0
    $generatedIndex=0
    if($Native.Count -gt 0){
        $queue.Add($library[$libraryIndex]);$libraryIndex++
    }
    if($Generated.Count -gt 0 -and $queue.Count -lt $Limit){
        $queue.Add($Generated[$generatedIndex]);$generatedIndex++
    }
    while($libraryIndex -lt $Native.Count -and $Native[$libraryIndex].SourceOrigin -eq 'seed_files' -and $queue.Count -lt $Limit){
        $queue.Add($Native[$libraryIndex]);$libraryIndex++
    }
    $protected=$queue.Count
    while($queue.Count -lt $Limit -and ($libraryIndex -lt $library.Count -or $generatedIndex -lt $Generated.Count)){
        if($libraryIndex -lt $library.Count){
            $queue.Add($library[$libraryIndex]);$libraryIndex++
        }
        if($generatedIndex -lt $Generated.Count -and $queue.Count -lt $Limit){
            $queue.Add($Generated[$generatedIndex]);$generatedIndex++
        }
    }
    $firstBase=$queue | Where-Object {$_.SourceType -eq 'native_len'} | Select-Object -First 1
    if($VariantLimit -gt 0 -and $null -ne $firstBase){
        # Reserve the explicit inputs, the first generated seed, and at least one
        # actual LEN parent. Only the unprotected tail can yield slots to restarts.
        $protected=[Math]::Max($protected,$queue.IndexOf($firstBase)+1)
        $variants=[Math]::Min($VariantLimit,$Limit-$protected)
        $keep=$Limit-$variants
        if($queue.Count -gt $keep){$queue.RemoveRange($keep,$queue.Count-$keep)}
        $bases=@($queue | Where-Object {$_.SourceType -eq 'native_len'})
        for($v=0;$v -lt $variants;$v++){
            $parent=$bases[$v % $bases.Count]
            $index=1+[int][Math]::Floor($v/$bases.Count)
            $entry=Copy-AL2Object $parent
            $entry | Add-Member -NotePropertyName BaseId -NotePropertyValue $parent.Id
            $entry.Id=$parent.Id+'_restart'+$index
            $entry.SourceType='native_variant';$entry.SourceOrigin='material_restart';$entry.VariantIndex=$index
            $queue.Add($entry)
        }
    }
    return $queue.ToArray()
}
function Get-AL2MeasurementScore($Measurement) {
    # Verification rows remain acceptance gates, but are not duplicate objectives.
    return Get-AL2ObjectiveScore -Measurement $Measurement
}
function Get-AL4CandidateSpec {
    param($Spec,$Generation)
    $architecture=Get-AL2Setting $Generation 'architecture'
    if($null -eq $architecture){return $Spec}
    $copy=Copy-AL2Object $Spec
    $copy|Add-Member -NotePropertyName active_architecture -NotePropertyValue (Copy-AL2Object $architecture) -Force
    return $copy
}
function Sync-AL4CandidateArtifacts {
    param($Record)
    # Internal repair snapshots never carry the user-facing best/candidate names.
    # Promote the matching pair only after the independently measured structure
    # is usable. A later verification failure revokes an earlier promotion.
    foreach($key in @('lens','sequence','measurement','diagnostic_lens','diagnostic_sequence','layout')){
        if($null -eq $Record.files.PSObject.Properties[$key]){$Record.files|Add-Member -NotePropertyName $key -NotePropertyValue ''}
    }
    $directory=[IO.Path]::GetFullPath($Record.directory).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar)
    $relative='candidates/'+[IO.Path]::GetFileName($directory)+'/'
    $Record.files.lens='';$Record.files.sequence='';$Record.files.diagnostic_lens='';$Record.files.diagnostic_sequence='';$Record.files.layout=''
    $sourceLen=Join-Path $directory 'search_state.len';$sourceSeq=Join-Path $directory 'search_state.seq'
    if([IO.File]::Exists((Join-Path $directory 'measurement.json'))){$Record.files.measurement=$relative+'measurement.json'}
    $layoutPath=[string](Get-AL2Setting $Record 'measurement.Metrics.structure_rays.layout_svg_path' '')
    if($layoutPath -and [IO.File]::Exists($layoutPath) -and [IO.Path]::GetFullPath($layoutPath).StartsWith($directory+'\',[StringComparison]::OrdinalIgnoreCase)){
        $Record.files.layout=$relative+[IO.Path]::GetFullPath($layoutPath).Substring($directory.Length+1).Replace('\','/')
    }
    $flag=Get-AL2Setting $Record 'measurement.structure.usable'
    $safe=$flag -is [bool] -and $flag -and @((Get-AL2Setting $Record 'measurement.structure.violations' @())).Count -eq 0 -and $Record.status -ne 'compute_failed'
    if($Record.verification -and $Record.verification.completed -and $Record.verification.sequence_roundtrip -ne $true){$safe=$false}
    $safe=$safe -and [IO.File]::Exists($sourceLen) -and [IO.File]::Exists($sourceSeq)
    if(-not $safe){
        foreach($name in @('best.len','candidate.seq')){$path=Join-Path $directory $name;if([IO.File]::Exists($path)){[IO.File]::Delete($path)}}
        if([IO.File]::Exists($sourceLen)){$Record.files.diagnostic_lens=$relative+'search_state.len'}
        if([IO.File]::Exists($sourceSeq)){$Record.files.diagnostic_sequence=$relative+'search_state.seq'}
        return
    }
    $pending=New-Object 'System.Collections.Generic.List[object]';$committed=New-Object 'System.Collections.Generic.List[object]'
    $tag='publish_'+[Guid]::NewGuid().ToString('N')
    try{
        foreach($pair in @(@('search_state.len','best.len'),@('search_state.seq','candidate.seq'))){
            $target=Join-Path $directory $pair[1];$temp=Join-Path $directory ($tag+'_'+$pair[1]);$backup=$temp+'.old'
            [IO.File]::Copy((Join-Path $directory $pair[0]),$temp,$true)
            $pending.Add([pscustomobject]@{temp=$temp;target=$target;backup=$backup;existed=[IO.File]::Exists($target)})
        }
        foreach($file in $pending){
            if($file.existed){[IO.File]::Replace($file.temp,$file.target,$file.backup)}else{[IO.File]::Move($file.temp,$file.target)}
            $committed.Add($file)
        }
        $Record.files.lens=$relative+'best.len';$Record.files.sequence=$relative+'candidate.seq'
    }catch{
        # Do not leave a stale public pair associated with new measurement data.
        foreach($name in @('best.len','candidate.seq')){$path=Join-Path $directory $name;if([IO.File]::Exists($path)){try{[IO.File]::Delete($path)}catch{}}}
        $Record.files.diagnostic_lens=$relative+'search_state.len';$Record.files.diagnostic_sequence=$relative+'search_state.seq'
        $Record.errors+=,('Structure artifact promotion failed: '+$_.Exception.Message)
        throw
    }finally{foreach($file in $pending){foreach($path in @($file.temp,$file.backup)){if([IO.File]::Exists($path)){try{[IO.File]::Delete($path)}catch{}}}}}
}
function Get-AL2CandidateStatus($Measurement,$Spec,[bool]$Verified) {
    if($null -eq $Measurement -or @($Measurement.Prescription.lenses).Count -eq 0){return 'compute_failed'}
    $struct=Get-AL2Setting $Measurement 'structure'
    if($null -eq $struct -or (Get-AL2Setting $struct 'status') -eq 'not_evaluated'){return 'structure_not_evaluated'}
    if((Get-AL2Setting $struct 'usable') -isnot [bool] -or -not $struct.usable){return 'structure_unusable'}
    if(@($Measurement.Constraints|Where-Object{$_.status -eq 'fail' -or ($null -ne $_.violation -and $_.violation -gt 0)}).Count -gt 0){return 'constraint_failed'}
    $unverified=Get-AL2Setting $Spec 'unverified_requirements' @()
    if(-not $Verified -or $Measurement.Errors.Count -gt 0 -or @($Measurement.Constraints|Where-Object{$_.status -eq 'not_evaluated' -and $null -ne $_.target}).Count -gt 0 -or @($unverified).Count -gt 0){return 'partially_verified'}
    if($null -eq $Spec.max_rms_wavefront_waves -and $null -eq (Get-AL2Setting $Spec 'image_quality.system_mtf_at_nyquist_min') -and $null -eq (Get-AL2Setting $Spec 'image_quality.max_rms_spot_diameter_mm')){return 'partially_verified'}
    if(@($Measurement.Constraints|Where-Object{$_.status -eq 'conditional'}).Count -gt 0){return 'conditional'}
    return 'feasible'
}
function Get-AL2ScreeningRank($Measurement,$Spec) {
    $status=Get-AL2CandidateStatus $Measurement $Spec $true
    switch($status){'feasible'{return 0};'conditional'{return 1};'structure_unusable'{return 4};'structure_not_evaluated'{return 5};'compute_failed'{return 6};default{return 2}}
}
function Update-AL3WorkingState {
    param($Candidate,$Spec,[string]$Directory,$ProposedMeasurement,[string]$MeasurementFile,
          [string]$Mode,[bool]$AcceptedAsBest)
    # A provisional trajectory has its own checkpoint. It never changes the
    # best bundle, its verification or the final candidate selection rules.
    $state=$Candidate.search_state
    if($AcceptedAsBest){
        $state.best_screening_measurement=$MeasurementFile
        $state.anchor_measurement=$MeasurementFile;$state.working_measurement=$MeasurementFile
        $state.working_lens='search_state.len';$state.attempts=0
        $state|Add-Member -NotePropertyName relative_score_limit -NotePropertyValue 0.25 -Force
        return [pscustomobject]@{accept_working=$true;reason='accepted_as_measured_best';provisional=$false;requires_independent_verification=$true}
    }
    $state.attempts=[int]$state.attempts+1
    $anchor=[IO.File]::ReadAllText((Join-Path $Directory $state.anchor_measurement))|ConvertFrom-Json
    $working=[IO.File]::ReadAllText((Join-Path $Directory $state.working_measurement))|ConvertFrom-Json
    $modeLimit=0.25
    if($Mode -eq 'native_wavefront'){$modeLimit=3.0}
    # A recovery trajectory keeps its accepted anchor cap across objective
    # changes. A rejected proposal must not enlarge that stored allowance.
    $savedLimit=[double](Get-AL2Setting $state 'relative_score_limit' 0.25)
    $relativeLimit=[Math]::Max($savedLimit,$modeLimit)
    $decision=Get-AL3TrajectoryDecision -BaselineMeasurement $anchor -WorkingMeasurement $working -ProposedMeasurement $ProposedMeasurement -Spec $Spec -Mode $Mode -Attempts $state.attempts -MaxRelativeScoreIncrease $relativeLimit
    if($decision.accept_working){
        $destination=Join-Path $Directory 'working.len'
        $temp=Join-Path $Directory ('working_pending_'+[Guid]::NewGuid().ToString('N')+'.len')
        $backup=$temp+'.bak'
        try{
            [void](Save-AL2Lens -Path $temp)
            if([IO.File]::Exists($destination)){[IO.File]::Replace($temp,$destination,$backup)}else{[IO.File]::Move($temp,$destination)}
            $state.working_lens='working.len';$state.working_measurement=$MeasurementFile
            $state|Add-Member -NotePropertyName relative_score_limit -NotePropertyValue $relativeLimit -Force
        }finally{foreach($path in @($temp,$backup)){if([IO.File]::Exists($path)){try{[IO.File]::Delete($path)}catch{}}}}
    }elseif($state.attempts -ge 4){
        $state.working_lens='search_state.len';$state.working_measurement=$state.best_screening_measurement
    }
    return $decision
}
function Get-AL2SumThickness([int]$From,[int]$Until) {
    if($Until -le $From){return '0'}
    $terms=@();for($s=$From;$s -lt $Until;$s++){$terms+="(THI S$s Z1)"}
    return '('+($terms -join '+')+')'
}
function Add-AL2Penalty($Lines,[string]$Name,[string]$Expression,[double]$Weight=0.001) {
    [void]$Lines.Add("@$Name == $Expression")
    [void]$Lines.Add("@$Name = 0")
    [void]$Lines.Add('PTC '+(Format-ALNumber $Weight)+' 1 2')
}
function Add-AL2RangePenalty($Lines,[string]$Name,[string]$Expression,$Minimum,$Maximum,[double]$Scale=1) {
    $parts=@()
    if($null -ne $Minimum){$parts+='MAXF(0,('+(Format-ALNumber ([double]$Minimum))+'-'+$Expression+')/'+(Format-ALNumber $Scale)+')'}
    if($null -ne $Maximum){$parts+='MAXF(0,('+$Expression+'-'+(Format-ALNumber ([double]$Maximum))+')/'+(Format-ALNumber $Scale)+')'}
    if($parts.Count -gt 0){Add-AL2Penalty $Lines $Name ($parts -join '+') 0.002}
}
function Add-AL2HardRange($Lines,[string]$Name,[string]$Expression,$Minimum,$Maximum) {
    if($null -eq $Minimum -and $null -eq $Maximum){return}
    [void]$Lines.Add("@$Name == $Expression")
    if($null -ne $Minimum){[void]$Lines.Add("@$Name > $(Format-ALNumber ([double]$Minimum))")}
    if($null -ne $Maximum){[void]$Lines.Add("@$Name < $(Format-ALNumber ([double]$Maximum))")}
}
function New-AL2OptimizationSequence {
    param($Spec,$Prescription,[ValidateSet('geometry_spot','native_wavefront','direct_mtf')][string]$Mode,[string]$Path,[double]$FieldFraction=1,[double]$FrequencyFraction=1,[int]$WavelengthIndex=0)
    $lines=New-Object 'System.Collections.Generic.List[string]';$lens=@($Prescription.lenses);$surfaces=@($Prescription.surfaces);$image=[int]$Prescription.image_surface;$last=$image-1
    [void]$lines.Add('! Generated by AutoLens; continuous variables are real curvatures and physical separations. Catalog glasses remain fixed.')
    [void]$lines.Add('CCY S1..I 100');[void]$lines.Add('THC S1..I 100')
    $refracting=@($lens|ForEach-Object{$_.front_surface;$_.back_surface}|Sort-Object -Unique)
    foreach($s in $refracting){[void]$lines.Add("CCY S$s 0")}
    foreach($s in 1..$last){if($surfaces[$s-1].thickness_mm -gt 0){[void]$lines.Add("THC S$s 0")}}
    foreach($l in $lens){[void]$lines.Add("GLC S$($l.front_surface) 100")}
    $nrd=[int]$Spec.search_options.optimization_nrd
    $mtfFields=Get-AL2MFieldScope $Spec.fields_deg (Get-AL2Setting $Spec.image_quality 'mtf_acceptance_field_scope') $Spec.detector ([double]$Spec.efl_mm)
    $distFields=Get-AL2MFieldScope $Spec.fields_deg (Get-AL2Setting $Spec.image_quality 'distortion_acceptance_field_scope') $Spec.detector ([double]$Spec.efl_mm)
    $distWaveRule=[string](Get-AL2Setting $Spec.image_quality 'distortion_acceptance_wavelength_rule')
    $distWaves=@(1..$Spec.wavelengths_nm.Count)
    if($distWaveRule -in @('reference','reference_wavelength','ref')){$distWaves=@([int]$Spec.reference_index)}
    if($null -ne $Spec.max_rms_wavefront_waves){for($f=1;$f -le $Spec.fields_deg.Count;$f++){[void]$lines.Add("GBL NUM ^ALW$f(6)")}}
    foreach($line in @('AUT','CAN','AUT','ERR CON','WFR NO','DIF NO','GS NO','IMP 0.00001','TAR 0','INT NO','BFG NO','ROU NO','EXT NO','CNV NO','MXA NO','STP NO','EFP ALL NO','VLI YES','MNC 1',('MXC '+[int]$Spec.search_options.optimization_cycles),('EFL Z1 = '+(Format-ALNumber $Spec.efl_mm)))){[void]$lines.Add($line)}
    $nativeMtf=$null
    if($Mode -eq 'direct_mtf'){
        $nativeMtf=New-AL2NativeMtfPlan -Spec $Spec -Nrd $nrd -WavelengthIndex $WavelengthIndex -FrequencyFraction $FrequencyFraction
        foreach($line in @($nativeMtf.Lines)){[void]$lines.Add([string]$line)}
    }elseif($Mode -eq 'native_wavefront'){
        # CODE V's wavefront-variance objective is smoother away from a well
        # corrected starting form. Use the official finite-difference default;
        # a common fixed image plane is retained and no field refocus is used.
        foreach($line in @('ERR CDV','WFR YES','WVB 1','WTA 0','DIF NO','DEL 0.22')){[void]$lines.Add($line)}
    }
    # Keep a real relay image in the requested intergroup air space when a dummy exists.
    if($Spec.intermediate_image_required -and $Spec.group_elements.Count -eq 2 -and $lens.Count -ge $Spec.group_elements[0]+1){
        $a=[int]$lens[$Spec.group_elements[0]-1].back_surface;$b=[int]$lens[$Spec.group_elements[0]].front_surface
        if($b -gt $a+1){[void]$lines.Add("HMY S$($a+1) W$($Spec.reference_index) Z1 = 0")}
        else{
            # Opposite paraxial heights bound a real crossing inside the homogeneous intergroup air gap.
            [void]$lines.Add("@ALMID == (HMY S$a Z1 W$($Spec.reference_index))*(HMY S$b Z1 W$($Spec.reference_index))")
            [void]$lines.Add('@ALMID < -0.0000000001')
        }
    }
    foreach($s in 1..$last){if($surfaces[$s-1].thickness_mm -gt 0){[void]$lines.Add("CT S$s Z1 > 0.01")}}
    $mech=$Spec.mechanical;$sumGlass=@()
    foreach($l in $lens){
        $f=[int]$l.front_surface;$b=[int]$l.back_surface;$i=$l.index;$ct=Get-AL2SumThickness $f $b;$sumGlass+=,$ct
        $r='MINF((MAV S'+$f+' Z1),(MAV S'+$b+' Z1))'
        $edge='('+$ct+"+SAGF($b,1,0,$r)-SAGF($f,1,0,$r))"
        $minT="MINF($ct,$edge)";$maxT="MAXF($ct,$edge)"
        $ctMin=Get-AL2Setting $mech 'element_center_thickness_mm.min';$ctMax=Get-AL2Setting $mech 'element_center_thickness_mm.max'
        $ctScale=[Math]::Max(1,[double]$ctMin)
        Add-AL2RangePenalty $lines "ALCT$i" $ct $ctMin $ctMax $ctScale
        Add-AL2HardRange $lines "ALCH$i" $ct $ctMin $ctMax
        $minThickness=Get-AL2Setting $mech 'element_full_aperture_thickness_min_mm' 0.1
        Add-AL2RangePenalty $lines "ALET$i" $minT $minThickness $null ([Math]::Max(1,[double]$minThickness))
        $ratio=Get-AL2Setting $mech 'element_max_to_min_thickness_ratio_max'
        if($null -ne $ratio){Add-AL2RangePenalty $lines "ALTR$i" "($maxT-$(Format-ALNumber ([double]$ratio))*$minT)" $null 0 ([double]$ratio*[Math]::Max(1,[double]$minThickness))}
        $dc=Get-AL2Setting $mech 'effective_diameter_to_center_thickness_ratio_max'
        if($null -ne $dc){Add-AL2RangePenalty $lines "ALDC$i" "(2*MAXF((MAV S$f Z1),(MAV S$b Z1))/MAXF(0.01,$ct))" $null $dc ([double]$dc)}
    }
    for($i=0;$i -lt $lens.Count-1;$i++){
        $f=[int]$lens[$i].back_surface;$b=[int]$lens[$i+1].front_surface;if($f -eq $b){continue}
        $gap=Get-AL2SumThickness $f $b
        Add-AL2RangePenalty $lines "ALAG$i" $gap (Get-AL2Setting $mech 'adjacent_lens_center_air_gap_mm.min') (Get-AL2Setting $mech 'adjacent_lens_center_air_gap_mm.max') 20
        Add-AL2HardRange $lines "ALAH$i" $gap (Get-AL2Setting $mech 'adjacent_lens_center_air_gap_mm.min') (Get-AL2Setting $mech 'adjacent_lens_center_air_gap_mm.max')
        $r="MINF((MAV S$f Z1),(MAV S$b Z1))";$edge="($gap+SAGF($b,1,0,$r)-SAGF($f,1,0,$r))"
        Add-AL2RangePenalty $lines "ALAC$i" "MINF($gap,$edge)" (Get-AL2Setting $mech 'adjacent_lens_full_aperture_air_clearance_min_mm' 0.1) $null 5
    }
    $ttl=Get-AL2SumThickness ([int]$lens[0].front_surface) $image
    Add-AL2RangePenalty $lines 'ALTTL' $ttl (Get-AL2Setting $mech 'ttl_mm.min') (Get-AL2Setting $mech 'ttl_mm.max') ([Math]::Max(10,[Math]::Abs($Spec.efl_mm)))
    Add-AL2RangePenalty $lines 'ALGCT' ('('+($sumGlass -join '+')+')') $null (Get-AL2Setting $mech 'total_glass_center_thickness_max_mm') ([Math]::Max(10,[Math]::Abs($Spec.efl_mm)*0.1))
    $lastRefract=[int]$lens[-1].back_surface;$bfl=Get-AL2SumThickness $lastRefract $image
    Add-AL2RangePenalty $lines 'ALBFL' $bfl (Get-AL2Setting $mech 'last_refracting_vertex_to_image_mm.min') (Get-AL2Setting $mech 'last_refracting_vertex_to_image_mm.max') 20
    $imClear="($bfl-MAXF(0,SAGF($lastRefract,1,0,(MAV S$lastRefract Z1))))"
    Add-AL2RangePenalty $lines 'ALIMC' $imClear (Get-AL2Setting $mech 'image_mechanical_clearance_min_mm' 0.1) $null 10
    Add-AL2RangePenalty $lines 'ALIMD' (Get-AL2SumThickness ($image-1) $image) (Get-AL2Setting $mech 'last_surface_to_image_min_mm') $null 10
    $slope=Get-AL2Setting $mech 'effective_aperture_surface_slope_max_deg' 75
    $sl=[Math]::Pow([Math]::Sin([double]$slope*[Math]::PI/180),2)
    foreach($s in $refracting){Add-AL2RangePenalty $lines "ALSL$s" "((CUY S$s Z1)*(MAV S$s Z1))**2" $null $sl $sl}
    $stop=[int]$Prescription.stop_surface
    if((Get-AL2Setting $Spec.cold_stop 'location') -eq 'after_last_powered_surface' -and $stop -gt $lastRefract){
        $gap=Get-AL2SumThickness $lastRefract $stop
        Add-AL2RangePenalty $lines 'ALCSC' "($gap-MAXF(0,SAGF($lastRefract,1,0,(MAV S$lastRefract Z1))))" (Get-AL2Setting $Spec.cold_stop 'last_powered_surface_to_stop_clearance_min_mm') $null 10
        $cs=Get-AL2SumThickness $stop $image
        Add-AL2RangePenalty $lines 'ALCSI' $cs (Get-AL2Setting $Spec.cold_stop 'stop_to_focal_plane_mm.min') (Get-AL2Setting $Spec.cold_stop 'stop_to_focal_plane_mm.max') 20
    }
    # These are native constraints, not acceptance relaxations or score-only penalties.
    [void](Add-AL3HardGeometryConstraints -Lines $lines -Spec $Spec -Prescription $Prescription)
    [void](Add-AL4StructureConstraints -Lines $lines -Spec $Spec -Prescription $Prescription -IncludeReferenceRayBounds)
    $spotScale=[Math]::Max(0.005,0.002*[Math]::Abs($Spec.efl_mm))
    $spotTarget=Get-AL2Setting $Spec.image_quality 'max_rms_spot_diameter_mm'
    for($f=1;$f -le $Spec.fields_deg.Count;$f++){
        if($Mode -eq 'geometry_spot' -or $null -ne $spotTarget){
            $func="RMSSPOT(1,$f,1,$nrd)"
            [void]$lines.Add("@ALRS$f == $func");[void]$lines.Add("@ALRS$f > 0")
            if($Mode -eq 'geometry_spot'){Add-AL2Penalty $lines "ALSP$f" "(@ALRS$f/$(Format-ALNumber $spotScale))" 0.001}
            if($null -ne $spotTarget){Add-AL2RangePenalty $lines "ALSM$f" "@ALRS$f" $null $spotTarget ([Math]::Max(0.000001,[double]$spotTarget))}
        }
        if($null -ne $Spec.max_rms_wavefront_waves){
            [void]$lines.Add("@ALWF$f == RMS_1FLD(1,$f,0,$nrd,^ALW$f,`"NOM`")")
            [void]$lines.Add("@ALWF$f > -0.0000001")
            Add-AL2RangePenalty $lines "ALWM$f" "@ALWF$f" $null $Spec.max_rms_wavefront_waves ([Math]::Max(0.01,[double]$Spec.max_rms_wavefront_waves))
        }
        $distortion=Get-AL2Setting $Spec.image_quality 'distortion_abs_max_percent'
        $theta=[double]$Spec.fields_deg[$f-1]*$FieldFraction
        if($null -ne $distortion -and $distFields.indices -contains $f -and [Math]::Abs($theta) -gt 1e-8){
            $ideal=$Spec.efl_mm*[Math]::Tan($theta*[Math]::PI/180)
            foreach($w in $distWaves){
                $expr="(100*((Y SI Z1 F$f W$w R1)-$(Format-ALNumber $ideal))/$(Format-ALNumber $ideal))"
                Add-AL2RangePenalty $lines "ALDY${f}_${w}" $expr (-[double]$distortion) ([double]$distortion) ([Math]::Max(0.01,[double]$distortion))
            }
        }
    }
    if($null -ne $nativeMtf){
        # Native FRE uses weight^2 * residual^2 for these PTC terms, whereas
        # the previous ERR CON objective used the 1e6-scaled ray merit. The
        # conversion is backed by native per-constraint contribution records.
        for($i=0;$i -lt $lines.Count;$i++){
            if($lines[$i] -match '^PTC\s+([-+0-9.eE]+)\s+(.+)$'){
                $weight=(ConvertTo-ALNumber $matches[1] 'PTC weight')*[double]$nativeMtf.ConstraintPenaltyScale
                $lines[$i]='PTC '+(Format-ALNumber $weight)+' '+$matches[2]
            }
        }
    }
    [void]$lines.Add('GO');[void]$lines.Add('WRI "AUTOLENS_OPT_RETURNED" (OPT ERF) (AUT.ERF ALL)')
    [void]$lines.Add('WRI "AUTOLENS_OPT_PARTS" (AUT.ERF ABR) (AUT.ERF CON)')
    $prefix='AL'+[Guid]::NewGuid().ToString('N').Substring(0,6)
    $declarations=@($lines|Where-Object{$_ -match '^GBL '})
    $commands=@($lines|Where-Object{$_ -notmatch '^GBL '})
    $sequence=(($declarations+$commands) -join "`r`n").Replace('@AL','@'+$prefix).Replace('^AL','^'+$prefix)
    [IO.File]::WriteAllText($Path,$sequence,$script:ALUtf8)
    return $Path
}
function Import-AL2Seed {
    param($Entry,$Spec,[string]$Directory)
    [void](Invoke-AL2Command -Text 'CAN')
    if($Entry.SourceType -in @('native_len','native_variant')){[void](Invoke-AL2Command -Text ('RES '+(ConvertTo-AL2CodeVPath $Entry.SourcePath)))}
    else{
        $source=Join-Path $Directory 'source.seq'
        $text=[string]$Entry.PrescriptionText
        if([string]::IsNullOrWhiteSpace($text)){throw 'Missing static source prescription.'}
        [IO.File]::WriteAllText($source,$text,$script:ALUtf8)
        [void](Invoke-AL2Command -Text ('IN '+(ConvertTo-AL2CodeVPath $source)))
    }
    Set-AL2OpticalSettings -Spec $Spec -Scale
    # Absorb a shared defocus into the last physical gap before freeing that gap.
    $defocus=Get-AL2Number -Expression '(THI SI)';$last=[int]$script:AL2Cv.SurfaceCount-2
    if([Math]::Abs($defocus) -gt 0){
        $gap=(Get-AL2Number -Expression "(THI S$last)")+$defocus
        if($gap -le 0){throw 'Shared nominal image lies before the last surface.'}
        [void](Invoke-AL2Command -Text ("THI S$last "+(Format-ALNumber $gap)))
        [void](Invoke-AL2Command -Text 'THI SI 0')
    }
}
function Set-AL2MaterialRestart {
    param($Spec,$Prescription,[int]$Index)
    $lenses=@($Prescription.lenses);if($lenses.Count -lt 1){return $null}
    if(Get-AL2Setting $Spec.materials 'fixed_material_sequence_required' $false){throw 'Fixed ordered materials cannot enter a material substitution restart.'}
    $materialPool=Get-AL2SynthesisMaterialPool -Spec $Spec -WavelengthsNm ([double[]]$Spec.wavelengths_nm) -ReferenceIndex ([int]$Spec.reference_index)
    $selection=Get-AL3MaterialRestartPlans -Prescription $Prescription -Spec $Spec -MaterialPool $materialPool -MaxPlans ([Math]::Max(1,$Index))
    $plans=@($selection.Plans)
    if($Index -lt 1 -or $Index -gt $plans.Count){throw ('No distinct compatible material restart plan at index '+$Index+'. Available plans: '+$plans.Count)}
    $plan=$plans[$Index-1];$lens=@($lenses|Where-Object{$_.index -eq $plan.element})[0]
    $material=[string]$plan.new_material;$f=[int]$plan.front;$b=[int]$plan.back
    $old=Get-AL2Number -Expression "(IND S$f W$($Spec.reference_index))"
    [void](Invoke-AL2Command -Text "GLA S$f $material")
    $new=Get-AL2Number -Expression "(IND S$f W$($Spec.reference_index))"
    if($new -le 1.01){throw 'Invalid replacement refractive index.'}
    $factor=($old-1)/($new-1)
    foreach($s in @($f,$b)){
        $cy=Get-AL2Number -Expression "(CUY S$s)"
        [void](Invoke-AL2Command -Text ("CUY S$s "+(Format-ALNumber ($cy*$factor))))
    }
    Set-AL2OpticalSettings -Spec $Spec -Scale
    return [pscustomobject]@{element=$lens.index;old_material=$lens.material;new_material=$material;old_native_reference_index=$old;new_native_reference_index=$new;curvature_factor=$factor;selection=$plan;selection_warnings=@($selection.Warnings);method='Constraint-driven catalog material restart. Reference surface-power terms initialize curvatures; full thick-lens EFL, color, geometry and image quality are independently remeasured after native optimization.'}
}
function Get-AL2CoarseSpec($Spec) {
    $copy=Copy-AL2Object $Spec
    $monoRequired=([string](Get-AL2Setting $Spec.image_quality 'mtf_acceptance_spectral_and_direction_aggregation') -in @('minimum_monochromatic_rad_tan','worst_case_all_wavelengths_rad_tan'))
    $copy.search_options|Add-Member -NotePropertyName evaluate_monochromatic_mtf -NotePropertyValue $monoRequired -Force
    $ny=Get-AL2Setting $copy.detector 'nyquist_frequency_lp_per_mm'
    if($null -ne $ny){$copy.evaluation.mtf_frequencies_lp_per_mm=@($ny)}
    return $copy
}
function Measure-AL2Screen($Spec,[string]$Directory) {
    $screen=Get-AL2CoarseSpec $Spec
    return Measure-AL2Candidate -Cv $script:AL2Cv -Spec $screen -Nrd ([int]$Spec.search_options.optimization_nrd) -RayRings 2 -RayAngles 12 -WorkDir $Directory
}
function Invoke-AL2Candidate {
    param($Entry,$Spec,[string]$Directory)
    $Spec=Get-AL4CandidateSpec -Spec $Spec -Generation (Get-AL2Setting $Entry 'GenerationDetails')
    [void][IO.Directory]::CreateDirectory($Directory)
    $record=[pscustomobject][ordered]@{id=[string]$Entry.Id;title=[string]$Entry.Title;source_type=[string]$Entry.SourceType;source=[string]$Entry.SourcePath;source_sha256=Get-AL2Setting $Entry 'SourceSha256';generation=Get-AL2Setting $Entry 'GenerationDetails';status='compute_failed';score=1e12;screening_score=1e12;screening_rank=3;baseline_score=$null;improvement=$null;stages=@();measurement=$null;files=[pscustomobject]@{lens='';sequence='';measurement=''};verification=$null;errors=@();warnings=@();directory=$Directory;material_restart=$null}
    $record|Add-Member -NotePropertyName search_state -NotePropertyValue ([pscustomobject]@{best_screening_measurement='baseline.json';anchor_measurement='baseline.json';working_measurement='baseline.json';working_lens='search_state.len';attempts=0;max_attempts=4;provisional_note='Internal bounded trajectory only. Final output and feasibility use the saved best and independent verification.'})
    $stages=New-Object 'System.Collections.Generic.List[object]'
    try{
        Import-AL2Seed $Entry $Spec $Directory
        $baseline=Measure-AL2Screen $Spec (Join-Path $Directory 'baseline')
        if($Entry.SourceType -eq 'native_variant'){
            $record.material_restart=Set-AL2MaterialRestart $Spec $baseline.Prescription ([int]$Entry.VariantIndex)
            $baseline=Measure-AL2Screen $Spec (Join-Path $Directory 'variant_baseline')
        }
        $record.measurement=$baseline;$record.baseline_score=Get-AL2MeasurementScore $baseline;$record.score=$record.baseline_score;$record.screening_score=$record.baseline_score;$record.screening_rank=Get-AL2ScreeningRank $baseline $Spec
        $record.status=Get-AL2CandidateStatus $baseline $Spec $false
        Write-ALJson $baseline (Join-Path $Directory 'baseline.json')
        $best=Save-AL2Lens -Path (Join-Path $Directory 'search_state.len')
        [void](Save-AL2Lens -Path (Join-Path $Directory 'baseline.len'))
        if(@($baseline.Metrics.rays|Where-Object{$_.accepted -gt 0}).Count -gt 0){$script:AL2Counts.traceable++}
        $phases=@()
        if([int]$Spec.search_options.optimization_cycles -gt 0 -and $baseline.Prescription.lenses.Count -gt 0){
            if($Entry.SourceType -eq 'generated'){
                foreach($fraction in @($Spec.search_options.curriculum_apertures|Sort-Object -Unique)){$phases+=[pscustomobject]@{mode='geometry_spot';aperture=[double]$fraction;field=[Math]::Max(0.35,[double]$fraction)}}
            }else{$phases+=[pscustomobject]@{mode=$(if($null -ne (Get-AL2Setting $Spec.image_quality 'system_mtf_at_nyquist_min')){'native_wavefront'}else{'geometry_spot'});aperture=1.0;field=1.0}}
            if($null -ne (Get-AL2Setting $Spec.image_quality 'system_mtf_at_nyquist_min')){
                if($Entry.SourceType -eq 'generated'){$phases+=[pscustomobject]@{mode='native_wavefront';aperture=1.0;field=1.0}}
                $monoRequired=([string](Get-AL2Setting $Spec.image_quality 'mtf_acceptance_spectral_and_direction_aggregation') -in @('minimum_monochromatic_rad_tan','worst_case_all_wavelengths_rad_tan'))
                $mtfWaves=@(0);if($monoRequired){$mtfWaves=@(1..$Spec.wavelengths_nm.Count)}
                foreach($wave in $mtfWaves){$phases+=[pscustomobject]@{mode='direct_mtf';aperture=1.0;field=1.0;wavelength_index=$wave}}
            }
        }
        $phaseNumber=0;$successfulStages=0
        foreach($phase in $phases){
            Assert-AL2Active;$phaseNumber++
            $remaining=[double]$Spec.search_options.time_budget_s-$script:AL2Clock.Elapsed.TotalSeconds
            # Preserve a final verification window; this is a scheduling choice, not an acceptance relaxation.
            if($remaining -lt 15){break}
            $phaseLabel=switch($phase.mode){'direct_mtf'{'衍射 MTF 优化'} 'native_wavefront'{'波前与硬约束优化'} default{'几何与像差优化'}}
            if([int]$phase.wavelength_index -gt 0){$phaseLabel+='（单波长 '+$Spec.wavelengths_nm[[int]$phase.wavelength_index-1]+' nm）'}
            Set-AL2Status 'optimization' ("优化 {0}：{1}，孔径 {2:P0}（阶段 {3}/{4}）" -f $record.title,$phaseLabel,$phase.aperture,$phaseNumber,$phases.Count)
            $snapshot=Save-AL2Lens -Path (Join-Path $Directory ('phase_'+$phaseNumber+'_before.len'))
            $stage=[pscustomobject][ordered]@{phase=$phase.mode;index=$phaseNumber;aperture_fraction=$phase.aperture;field_fraction=$phase.field;wavelength_index=[int]$phase.wavelength_index;cycles_requested=[int]$Spec.search_options.optimization_cycles;seconds=0;completed=$false;native_error_valid=$null;native_merit=$null;score_at_full_spec=$null;accepted_as_best=$false;error=$null;sequence='';log=''}
            $stage|Add-Member -NotePropertyName working_decision -NotePropertyValue $null
            $phaseClock=[Diagnostics.Stopwatch]::StartNew()
            try{
                Set-AL2OpticalSettings -Spec $Spec -ApertureFraction $phase.aperture -FieldFraction $phase.field
                if([int]$phase.wavelength_index -gt 0){
                    $oneHot=@();for($w=1;$w -le $Spec.wavelengths_nm.Count;$w++){if($w -eq [int]$phase.wavelength_index){$oneHot+=1}else{$oneHot+=0}}
                    [void](Invoke-AL2Command -Text ('WTW '+($oneHot -join ' ')))
                }
                $seq=Join-Path $Directory ('phase_'+$phaseNumber+'_optimize.seq')
                [void](New-AL2OptimizationSequence -Spec $Spec -Prescription $baseline.Prescription -Mode $phase.mode -Path $seq -FieldFraction $phase.field -WavelengthIndex ([int]$phase.wavelength_index))
                $stage.sequence=[IO.Path]::GetFileName($seq)
                $timeout=[Math]::Min([double]$Spec.search_options.max_stage_seconds,[Math]::Max(5,$remaining-10))
                $call=Invoke-AL2AsyncCommand -Text ('IN '+(ConvertTo-AL2CodeVPath $seq)) -TimeoutSeconds $timeout
                $stage.seconds=$call.seconds
                $log=Join-Path $Directory ('phase_'+$phaseNumber+'_native.log');[IO.File]::WriteAllText($log,$call.output,$script:ALUtf8);$stage.log=[IO.Path]::GetFileName($log)
                if($call.output -notmatch 'AUTOLENS_OPT_RETURNED\s+([-+\d.Ee]+)\s+([-+\d.Ee]+)'){throw 'Native optimizer returned without a complete numerical completion marker.'}
                $stage.native_error_valid=ConvertTo-ALNumber $matches[1] 'OPT ERF';$stage.native_merit=ConvertTo-ALNumber $matches[2] 'AUT.ERF'
                if($stage.native_error_valid -ne 1 -or $stage.native_merit -lt 0 -or $stage.native_merit -ge 9e9){throw 'Native optimizer error data was invalid; candidate was not accepted.'}
                $stage.completed=$true
                $successfulStages++
                Set-AL2OpticalSettings -Spec $Spec
                $after=Measure-AL2Screen $Spec (Join-Path $Directory ('phase_'+$phaseNumber+'_screen'))
                $score=Get-AL2MeasurementScore $after;$stage.score_at_full_spec=$score
                Write-ALJson $after (Join-Path $Directory ('phase_'+$phaseNumber+'_measurement.json'))
                $rank=Get-AL2ScreeningRank $after $Spec
                if($rank -lt $record.screening_rank -or ($rank -eq $record.screening_rank -and $score -lt $record.screening_score)){
                    $pendingBest=Join-Path $Directory ('best_pending_'+[Guid]::NewGuid().ToString('N')+'.len')
                    $previousBest=Join-Path $Directory ('best_previous_'+[Guid]::NewGuid().ToString('N')+'.len')
                    try{
                        [void](Save-AL2Lens -Path $pendingBest)
                        # PS 5.1 coerces a null String argument to an empty path; use a real backup path.
                        [IO.File]::Replace($pendingBest,$best,$previousBest)
                        # Commit metadata only after the corresponding native lens is safely installed.
                        $record.score=$score;$record.screening_score=$score;$record.screening_rank=$rank;$record.measurement=$after;$stage.accepted_as_best=$true
                    }finally{foreach($temp in @($pendingBest,$previousBest)){if([IO.File]::Exists($temp)){try{[IO.File]::Delete($temp)}catch{}}}}
                }
                if($stage.accepted_as_best -or $phase.aperture -ge 1){
                    $stage.working_decision=Update-AL3WorkingState -Candidate $record -Spec $Spec -Directory $Directory -ProposedMeasurement $after -MeasurementFile ('phase_'+$phaseNumber+'_measurement.json') -Mode $phase.mode -AcceptedAsBest $stage.accepted_as_best
                    if(-not $stage.working_decision.accept_working){
                        [void](Invoke-AL2Command -Text ('RES '+(ConvertTo-AL2CodeVPath (Join-Path $Directory $record.search_state.working_lens))))
                        Set-AL2OpticalSettings -Spec $Spec
                    }
                }
            }catch{
                if($stage.seconds -eq 0){$stage.seconds=$phaseClock.Elapsed.TotalSeconds}
                $stage.error=$_.Exception.Message
                if($stage.error -in @('AUTOLENS_CANCELLED','AUTOLENS_BUDGET')){[void]$stages.Add($stage);throw}
                Write-AL2Log ('Optimization stage failed: '+$stage.error)
                [void](Invoke-AL2Command -Text ('RES '+(ConvertTo-AL2CodeVPath $snapshot)))
                Set-AL2OpticalSettings -Spec $Spec
            }finally{$phaseClock.Stop()}
            [void]$stages.Add($stage)
        }
        if($successfulStages -gt 0){$script:AL2Counts.optimized++}
        $record.improvement=[pscustomobject]@{comparable=$true;baseline_score=$record.baseline_score;optimized_score=$record.score;delta=$record.baseline_score-$record.score;sampling='identical full specification at coarse screening sampling; final dense verification is independent'}
        [void](Invoke-AL2Command -Text ('RES '+(ConvertTo-AL2CodeVPath $best)))
        Set-AL2OpticalSettings -Spec $Spec
        $record.status=Get-AL2CandidateStatus $record.measurement $Spec $false
        [void](Save-AL2Lens -Path (Join-Path $Directory 'search_state.seq') -Sequence)
        $relative='candidates/'+[IO.Path]::GetFileName($Directory)+'/'
        $record.files.lens=$relative+'search_state.len';$record.files.sequence=$relative+'search_state.seq';$record.files.measurement=$relative+'measurement.json'
        Write-ALJson $record.measurement (Join-Path $Directory 'measurement.json')
    }catch{
        $record.errors+=,$_.Exception.Message
        if($_.Exception.Message -in @('AUTOLENS_CANCELLED','AUTOLENS_BUDGET')){$script:AL2Interrupted=$_.Exception.Message}
        if($record.measurement){$record.status=Get-AL2CandidateStatus $record.measurement $Spec $false}
        Write-AL2Log ('Candidate '+$record.id+': '+$_+' '+$_.ScriptStackTrace)
    }
    # Cancellation/budget cleanup only links already saved, measured artifacts; no more optical mutation.
    if(-not $record.files.lens -and [IO.File]::Exists((Join-Path $Directory 'search_state.len')) -and $record.measurement){
        $relative='candidates/'+[IO.Path]::GetFileName($Directory)+'/'
        $record.files.lens=$relative+'search_state.len';$record.files.measurement=$relative+'measurement.json'
        Write-ALJson $record.measurement (Join-Path $Directory 'measurement.json')
        $audit=Get-AL2Setting $record.measurement.Prescription 'export_path'
        if($audit -and [IO.File]::Exists($audit)){
            [IO.File]::Copy($audit,(Join-Path $Directory 'search_state.seq'),$true)
            $record.files.sequence=$relative+'search_state.seq'
        }
    }
    $record.stages=@($stages.ToArray())
    Sync-AL4CandidateArtifacts -Record $record
    return $record
}
function Test-AL2Export {
    param($Record,$Spec)
    $Spec=Get-AL4CandidateSpec -Spec $Spec -Generation (Get-AL2Setting $Record 'generation')
    $wd=$Record.directory;$lens=Join-Path $wd 'search_state.len'
    $mtfTarget=Get-AL2Setting $Spec.image_quality 'system_mtf_at_nyquist_min'
    $rmsTarget=Get-AL2Setting $Spec 'max_rms_wavefront_waves'
    $spotTarget=Get-AL2Setting $Spec.image_quality 'max_rms_spot_diameter_mm'
    $pending=New-Object 'System.Collections.Generic.List[object]'
    $committed=New-Object 'System.Collections.Generic.List[object]'
    $verificationWarnings=New-Object 'System.Collections.Generic.List[string]'
    $verificationErrors=New-Object 'System.Collections.Generic.List[string]'
    $preserveRecovery=$false;$tag='verify_pending_'+[Guid]::NewGuid().ToString('N')
    foreach($name in @('search_state.seq','measurement.json','verification.json')){
        $pending.Add([pscustomobject]@{path=(Join-Path $wd ($tag+'_'+$name));target=(Join-Path $wd $name);backup=(Join-Path $wd ($tag+'_old_'+$name));existed=[IO.File]::Exists((Join-Path $wd $name))})
    }
    $seq=$pending[0].path
    # Verification is provisional until its SEQ, measurement and evidence can
    # be committed together. Cancellation keeps the previous matching bundle.
    try{
    Assert-AL2Active
    [void](Invoke-AL2Command -Text ('RES '+(ConvertTo-AL2CodeVPath $lens)))
    Set-AL2OpticalSettings -Spec $Spec
    $full=Copy-AL2Object $Spec;$full.search_options|Add-Member evaluate_monochromatic_mtf $true -Force
    $denseRings=[Math]::Max(8,2*[int]$Spec.search_options.ray_rings);$denseAngles=[Math]::Max(48,2*[int]$Spec.search_options.ray_angles)
    $m=Measure-AL2Candidate -Cv $script:AL2Cv -Spec $full -Nrd ([int]$Spec.search_options.verification_nrd) -RayRings $denseRings -RayAngles $denseAngles -WorkDir (Join-Path $wd 'verification')
    $result=[ordered]@{reloaded_len=$true;completed=$false;nrd=[int]$Spec.search_options.verification_nrd;all_wavelength_mtf=$true;sequence_roundtrip=$false;signed_efl_mm=$m.Metrics.first_order.efl_mm;sampling_converged=$null;mtf_max_sampling_change=$null;checks=@();error=$null}
    [void](Save-AL2Lens -Path $seq -Sequence)
    [void](Invoke-AL2Command -Text ('IN '+(ConvertTo-AL2CodeVPath $seq)))
    $actual=Get-AL2Number -Expression '(EFL)'
    $roundtrip=([Math]::Abs($actual-[double]$m.Metrics.first_order.efl_mm) -le 1e-6 -and [int]$script:AL2Cv.SurfaceCount -eq $m.Prescription.image_surface+1)
    if([int]$script:AL2Cv.StopSurface -ne [int]$m.Prescription.stop_surface -or [Math]::Abs((Get-AL2Number -Expression '(EPD Z1)')-[double]$m.Metrics.first_order.entrance_pupil_mm) -gt 1e-8 -or [int](Get-AL2Number -Expression '(REF Z1)') -ne [int]$m.Metrics.first_order.reference_index -or [int](Get-AL2Number -Expression '(CA)') -ne 1){$roundtrip=$false}
    if([int]$script:AL2Cv.FieldCount -ne $Spec.fields_deg.Count -or [int]$script:AL2Cv.WavelengthCount -ne $Spec.wavelengths_nm.Count){$roundtrip=$false}
    for($f=1;$f -le $Spec.fields_deg.Count;$f++){
        if([Math]::Abs((Get-AL2Number -Expression "(YAN F$f Z1)")-[double]$Spec.fields_deg[$f-1]) -gt 1e-8 -or [Math]::Abs((Get-AL2Number -Expression "(XAN F$f Z1)")) -gt 1e-8){$roundtrip=$false}
        foreach($v in @('VUX','VLX','VUY','VLY')){if([Math]::Abs((Get-AL2Number -Expression "($v F$f Z1)")) -gt 1e-10){$roundtrip=$false}}
    }
    for($w=1;$w -le $Spec.wavelengths_nm.Count;$w++){
        if([Math]::Abs((Get-AL2Number -Expression "(WL W$w)")-$Spec.wavelengths_nm[$w-1]) -gt 1e-6 -or [Math]::Abs((Get-AL2Number -Expression "(WTW W$w)")-$Spec.spectral_weights[$w-1]) -gt 1e-8){$roundtrip=$false}
    }
    foreach($surface in @($m.Prescription.surfaces)){
        $sn=[int]$surface.number
        if([Math]::Abs((Get-AL2Number -Expression "(CUY S$sn)")-[double]$surface.curvature_y_per_mm) -gt 1e-10 -or [Math]::Abs((Get-AL2Number -Expression "(THI S$sn)")-[double]$surface.thickness_mm) -gt 1e-7){$roundtrip=$false}
        if($sn -lt [int]$m.Prescription.image_surface -and [Math]::Abs((Get-AL2Number -Expression "(MAV S$sn)")-[double]$surface.clear_radius_mm) -gt 1e-7){$roundtrip=$false}
        for($w=1;$w -le $Spec.wavelengths_nm.Count;$w++){if([Math]::Abs((Get-AL2Number -Expression "(IND S$sn Z1 W$w ABS)")-[double]$surface.indices_after[$w-1]) -gt 1e-9){$roundtrip=$false}}
    }
    $result.structure_ray_rings=$denseRings;$result.structure_ray_angles=$denseAngles
    $result.structure_usable=[bool](Get-AL2Setting $m 'structure.usable' $false)
    # Repeat nominal polychromatic MTF through the exported SEQ, then double pupil density.
    $aggregation=Get-AL2Setting $Spec.image_quality 'mtf_acceptance_spectral_and_direction_aggregation'
    $monoAcceptance=([string]$aggregation -in @('minimum_monochromatic_rad_tan','worst_case_all_wavelengths_rad_tan'))
    $rows=@($m.Metrics.mtf|Where-Object{$_.valid -and ((-not $monoAcceptance -and $_.wavelength_index -eq 0) -or ($monoAcceptance -and $_.wavelength_index -gt 0))})
    if($null -eq $mtfTarget){$rows=@()} # Unrequested diagnostic MTF is not an acceptance gate.
    $ny=Get-AL2Setting $Spec.detector 'nyquist_frequency_lp_per_mm'
    if($null -ne $ny){$rows=@($rows|Where-Object{[Math]::Abs($_.frequency_lp_per_mm-[double]$ny) -lt 1e-5})}
    $acceptFields=Get-AL2MFieldScope $Spec.fields_deg (Get-AL2Setting $Spec.image_quality 'mtf_acceptance_field_scope') $Spec.detector ([double]$Spec.efl_mm)
    if($null -ne $mtfTarget){$rows=@($rows|Where-Object{$acceptFields.indices -contains $_.field})}
    $aggregation=Get-AL2Setting $Spec.image_quality 'mtf_acceptance_spectral_and_direction_aggregation'
    $monoAcceptance=([string]$aggregation -in @('minimum_monochromatic_rad_tan','worst_case_all_wavelengths_rad_tan'))
    $maxDrift=0.0;$tested=0;$samplerows=@();$denseConstraints=New-Object 'System.Collections.Generic.List[object]'
    $activeMtfSet=0
    foreach($row in $rows){
        Assert-AL2Active;$ret=$null
        if([int]$row.wavelength_index -ne $activeMtfSet){
            $mtfWeights=@();for($wi=1;$wi -le $Spec.wavelengths_nm.Count;$wi++){if($wi -eq [int]$row.wavelength_index){$mtfWeights+=1}else{$mtfWeights+=0}}
            if([int]$row.wavelength_index -eq 0){$mtfWeights=@($Spec.spectral_weights)}
            [void](Invoke-AL2Command -Text ('WTW '+($mtfWeights -join ' ')));$activeMtfSet=[int]$row.wavelength_index
        }
        try{
            $ret=$script:AL2Cv.MTF_1FLD(1,[int]$row.field,[double]$row.frequency_lp_per_mm,[double]$row.azimuth_deg,[int]$Spec.search_options.verification_nrd,0,0,0)
            $v=ConvertTo-ALNumber ($ret.Item('Result')) 'reload MTF'
            if($v -lt 0 -or [Math]::Abs($v-[double]$row.optical_mtf) -gt 1e-6){$roundtrip=$false}
        }finally{if($null -ne $ret -and [Runtime.InteropServices.Marshal]::IsComObject($ret)){[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($ret)}}
        $ret=$null
        try{
            $dense=[Math]::Min(960,2*[int]$Spec.search_options.verification_nrd)
            $ret=$script:AL2Cv.MTF_1FLD(1,[int]$row.field,[double]$row.frequency_lp_per_mm,[double]$row.azimuth_deg,$dense,0,0,0)
            $v=ConvertTo-ALNumber ($ret.Item('Result')) 'dense MTF';if($v -lt 0){throw 'Dense MTF failed.'}
            $delta=[Math]::Abs($v-[double]$row.optical_mtf);$maxDrift=[Math]::Max($maxDrift,$delta);$tested++
            $samplerows+=[pscustomobject]@{field=$row.field;wavelength_index=$row.wavelength_index;component=$row.component;frequency_lp_per_mm=$row.frequency_lp_per_mm;base_nrd=[int]$Spec.search_options.verification_nrd;base_mtf=$row.optical_mtf;dense_nrd=$dense;dense_mtf=$v;absolute_change=$delta}
            $mtfTarget=Get-AL2Setting $Spec.image_quality 'system_mtf_at_nyquist_min'
            if($null -ne $mtfTarget -and $acceptFields.indices -contains $row.field -and $null -ne $ny -and [Math]::Abs($row.frequency_lp_per_mm-[double]$ny) -lt 1e-5){
                $actualMtf=$v;$acceptanceStatus=''
                if(Get-AL2Setting $Spec.image_quality 'system_mtf_includes_pixel_response' $true){
                    $pixel=Get-AL2MPixelResponse $Spec.detector ([double]$ny) ([double]$row.azimuth_deg)
                    if($null -eq $pixel.value){$actualMtf=$null}else{$actualMtf=$v*$pixel.value}
                    if($pixel.assumed){$acceptanceStatus='conditional'}
                }
                if($null -eq (Get-AL2Setting $Spec.image_quality 'mtf_acceptance_field_scope') -or $null -eq (Get-AL2Setting $Spec.image_quality 'mtf_acceptance_spectral_and_direction_aggregation')){$acceptanceStatus='conditional'}
                Add-AL2MConstraint $denseConstraints ("verification.dense_mtf.F$($row.field).W$($row.wavelength_index).$($row.component)") $mtfTarget $actualMtf '' "Denser nominal pupil NRD=$dense; same declared pixel model and all-field diagnostic if acceptance scope is unspecified." 'min' 0 $acceptanceStatus
            }
        }catch{if($_.Exception.Message -in @('AUTOLENS_CANCELLED','AUTOLENS_BUDGET')){throw};$verificationWarnings.Add($_.Exception.Message);$maxDrift=1}
        finally{if($null -ne $ret -and [Runtime.InteropServices.Marshal]::IsComObject($ret)){[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($ret)}}
    }
    if($activeMtfSet -ne 0){[void](Invoke-AL2Command -Text ('WTW '+($Spec.spectral_weights -join ' ')))}
    $rmsChecks=@();$rmsConverged=$null;$rmsRows=@()
    if($null -ne $rmsTarget){$rmsRows=@($m.Metrics.wavefront|Where-Object{$_.valid});$rmsConverged=($rmsRows.Count -gt 0 -and $rmsRows.Count -eq $Spec.fields_deg.Count)}
    foreach($row in $rmsRows){
        Assert-AL2Active;$ret=$null
        try{
            $ret=$script:AL2Cv.RMS_1FLD(1,[int]$row.field,0,[int]$Spec.search_options.verification_nrd,0)
            $value=ConvertTo-ALNumber ($ret.Item('Result')) 'reload RMS'
            if($value -lt 0 -or [Math]::Abs($value-[double]$row.rms_waves) -gt 1e-6){$roundtrip=$false}
        }finally{if($null -ne $ret -and [Runtime.InteropServices.Marshal]::IsComObject($ret)){[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($ret)}}
        $ret=$null
        try{
            $dense=[Math]::Min(960,2*[int]$Spec.search_options.verification_nrd)
            $ret=$script:AL2Cv.RMS_1FLD(1,[int]$row.field,0,$dense,0)
            $value=ConvertTo-ALNumber ($ret.Item('Result')) 'dense RMS';if($value -lt 0){throw 'Dense RMS failed.'}
            $relative=[Math]::Abs($value-[double]$row.rms_waves)/[Math]::Max(1e-6,[double]$row.rms_waves)
            if($relative -gt 0.1){$rmsConverged=$false}
            $rmsChecks+=[pscustomobject]@{field=$row.field;base_nrd=[int]$Spec.search_options.verification_nrd;base_rms_waves=$row.rms_waves;dense_nrd=$dense;dense_rms_waves=$value;relative_change=$relative}
            Add-AL2MConstraint $denseConstraints ("verification.dense_rms.F$($row.field)") $rmsTarget $value 'waves' 'Dense RMS uses the same common nominal image plane.' 'max'
        }catch{if($_.Exception.Message -in @('AUTOLENS_CANCELLED','AUTOLENS_BUDGET')){throw};$rmsConverged=$false;$verificationWarnings.Add($_.Exception.Message)}
        finally{if($null -ne $ret -and [Runtime.InteropServices.Marshal]::IsComObject($ret)){[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($ret)}}
    }
    $spotChecks=@();$spotConverged=$null;$spotRows=@()
    if($null -ne $spotTarget){$spotRows=@($m.Metrics.rms_spot|Where-Object{$_.valid});$spotConverged=($spotRows.Count -gt 0 -and $spotRows.Count -eq $Spec.fields_deg.Count)}
    foreach($row in $spotRows){
        Assert-AL2Active
        $baseNrd=[int]$Spec.search_options.verification_nrd;$dense=[Math]::Min(960,2*$baseNrd)
        $reloaded=$null;$value=$null;$relative=$null;$reproduced=$false;$repeatComplete=$false
        try{
            # RMSSPOT's third argument is nominal defocus index 1, not wavelength.
            $reloaded=Get-AL2Number -Expression ("RMSSPOT(1,{0},1,{1})" -f [int]$row.field,$baseNrd)
            if($reloaded -lt 0){throw 'Reload RMS spot returned a failure code.'}
            $repeatComplete=$true;$reproduced=([Math]::Abs($reloaded-[double]$row.rms_diameter_mm) -le 1e-6)
            if(-not $reproduced){$roundtrip=$false}
            $value=Get-AL2Number -Expression ("RMSSPOT(1,{0},1,{1})" -f [int]$row.field,$dense)
            if($value -lt 0){$value=$null;throw 'Dense RMS spot returned a failure code.'}
            $relative=[Math]::Abs($value-[double]$row.rms_diameter_mm)/[Math]::Max(1e-12,[Math]::Abs([double]$row.rms_diameter_mm))
            if($relative -gt 0.1){$spotConverged=$false}
        }catch{
            if($_.Exception.Message -in @('AUTOLENS_CANCELLED','AUTOLENS_BUDGET')){throw}
            $spotConverged=$false;if(-not $repeatComplete){$roundtrip=$false}
            $verificationWarnings.Add('RMS spot verification F'+$row.field+': '+$_.Exception.Message)
        }
        $spotChecks+=[pscustomobject]@{field=$row.field;base_nrd=$baseNrd;base_rms_diameter_mm=$row.rms_diameter_mm;reloaded_rms_diameter_mm=$reloaded;sequence_reproduced=$reproduced;dense_nrd=$dense;dense_rms_diameter_mm=$value;relative_change=$relative;focus='common_nominal';spectrum='current_WTW_polychromatic'}
        Add-AL2MConstraint $denseConstraints ("verification.dense_spot.F$($row.field)") $spotTarget $value 'mm' 'Native RMSSPOT(zoom,field,nominal_defocus_index=1,NRD); polychromatic RMS diameter at the same common nominal image plane.' 'max'
    }
    if($null -ne $spotTarget -and $spotRows.Count -eq 0){Add-AL2MConstraint $denseConstraints 'verification.dense_spot' $spotTarget $null 'mm' 'No valid base spot measurement was available for independent dense verification.' 'max'}
    $m.Constraints=@($m.Constraints)+@($denseConstraints.ToArray())
    $result.wavefront_checks=$rmsChecks;$result.wavefront_sampling_converged=$rmsConverged
    $result.spot_checks=$spotChecks;$result.spot_sampling_converged=$spotConverged
    $result.sequence_roundtrip=$roundtrip;$result.completed=$true;$result.checks=$samplerows
    $result.mtf_sampling_converged=$null
    if($null -ne $mtfTarget){$result.mtf_max_sampling_change=$maxDrift;$result.mtf_sampling_converged=($rows.Count -gt 0 -and $tested -eq $rows.Count -and $maxDrift -le 0.03)}
    if([int]$Spec.search_options.verification_nrd -ge 960){
        if($null -ne $mtfTarget){$result.mtf_sampling_converged=$false}
        if($null -ne $rmsTarget){$result.wavefront_sampling_converged=$false}
        if($null -ne $spotTarget){$result.spot_sampling_converged=$false}
        $verificationWarnings.Add('Verification already uses NRD=960; an equal-density repeat establishes reproducibility, not denser sampling convergence.')
    }
    # All explicitly requested image-quality metrics must establish convergence.
    $convergenceChecks=@()
    if($null -ne $mtfTarget){$convergenceChecks+=[bool]$result.mtf_sampling_converged}
    if($null -ne $rmsTarget){$convergenceChecks+=[bool]$result.wavefront_sampling_converged}
    if($null -ne $spotTarget){$convergenceChecks+=[bool]$result.spot_sampling_converged}
    if($convergenceChecks.Count -gt 0){$result.sampling_converged=(@($convergenceChecks|Where-Object{-not $_}).Count -eq 0)}
    $verified=$roundtrip -and $result.sampling_converged -eq $true
    $newScore=Get-AL2MeasurementScore $m;$newStatus=Get-AL2CandidateStatus $m $Spec $verified
    if(-not $roundtrip){$verificationErrors.Add('Exported SEQ does not reproduce the saved lens.')}
    if($result.sampling_converged -eq $false){$verificationWarnings.Add('At least one required image-quality metric lacks denser sampling convergence (MTF absolute change <=0.03; wavefront/spot relative change <=10%); no converged acceptance is claimed.')}
    $newWarnings=@($Record.warnings)+@($verificationWarnings.ToArray())
    $newErrors=@($Record.errors)+@($verificationErrors.ToArray())
    Write-ALJson $m $pending[1].path;Write-ALJson $result $pending[2].path
    Assert-AL2Active
    try{
        foreach($file in $pending){
            if($file.existed){[IO.File]::Replace($file.path,$file.target,$file.backup)}else{[IO.File]::Move($file.path,$file.target)}
            [void]$committed.Add($file)
        }
    }catch{
        $commitError=$_;$rollbackFailed=$false
        for($k=$committed.Count-1;$k -ge 0;$k--){
            $file=$committed[$k]
            try{if($file.existed){[IO.File]::Replace($file.backup,$file.target,$file.path)}elseif([IO.File]::Exists($file.target)){[IO.File]::Delete($file.target)}}
            catch{$rollbackFailed=$true;Write-AL2Log ('Verification rollback failed: '+$_.Exception.Message)}
        }
        if($rollbackFailed){
            $preserveRecovery=$true;$Record.verification=$null;$Record.status='compute_failed'
            $Record.files.lens='';$Record.files.sequence='';$Record.files.measurement=''
            $Record.errors+=,'Verification artifact rollback failed; recovery files are retained and the saved bundle must be inspected before use.'
            throw 'VERIFICATION_ROLLBACK_FAILED'
        }
        throw $commitError
    }
    # No native calls or cancellation gate may split this metadata commit.
    $Record.measurement=$m;$Record.score=$newScore;$Record.status=$newStatus
    $Record.verification=[pscustomobject]$result;$Record.warnings=$newWarnings;$Record.errors=$newErrors
    $relative='candidates/'+[IO.Path]::GetFileName(([IO.Path]::GetFullPath($wd)).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar))+'/'
    $Record.files.sequence=$relative+'search_state.seq';$Record.files.measurement=$relative+'measurement.json'
    Sync-AL4CandidateArtifacts -Record $Record
    $script:AL2Counts.verified++
    }finally{
        if(-not $preserveRecovery){foreach($file in $pending){foreach($temp in @($file.path,($file.path+'.tmp'),$file.backup)){if([IO.File]::Exists($temp)){try{[IO.File]::Delete($temp)}catch{}}}}}
    }
}
function Write-AL2Checkpoint($Request,$SourceSummary,[string]$State,[string]$Reason) {
    foreach($candidate in @($script:AL2Results.ToArray())){
        $selection=Get-AL2CandidateSelection -Candidate $candidate -Spec $Request.Spec
        $candidate.status=$selection.status;$candidate.score=$selection.score
    }
    $ordered=@(Get-AL2OrderedCandidates -Candidates @($script:AL2Results.ToArray()) -Spec $Request.Spec)
    # Counts refer to distinct candidates, including after refinement invalidates an older verification.
    $script:AL2Counts.verified=@($ordered|Where-Object{$_.verification -and $_.verification.completed}).Count
    $script:AL2Counts.optimized=@($ordered|Where-Object{@($_.stages|Where-Object{$_.completed -and $_.native_error_valid -eq 1 -and $_.native_merit -ge 0 -and $_.native_merit -lt 9e9}).Count -gt 0}).Count
    $script:AL2Counts.feasible=@($ordered|Where-Object{$_.status -eq 'feasible'}).Count
    $script:AL2Counts.conditional=@($ordered|Where-Object{$_.status -eq 'conditional'}).Count
    $script:AL2Counts.usable_seed=@($ordered|Where-Object{(Get-AL2CandidateSelection $_ $Request.Spec).usable_seed}).Count
    $script:AL2Counts.structure_unusable=@($ordered|Where-Object{$_.status -eq 'structure_unusable'}).Count
    $script:AL2Counts.optical_feasible=$script:AL2Counts.feasible
    $report=[pscustomobject][ordered]@{schema_version=2;name=$Request.Spec.name;started=$script:AL2Started;elapsed_seconds=$script:AL2Clock.Elapsed.TotalSeconds;state=$State;termination_reason=$Reason;assumptions=$Request.Assumptions;warnings=$Request.Warnings;unverified_requirements=Get-AL2Setting $Request.Spec 'unverified_requirements' @();source_summary=$SourceSummary;counts=$script:AL2Counts;candidates=$ordered;acceptance_note='A completed search is not proof of feasibility. All stated numerical constraints must pass independent verification; unknown detector, thermal and tolerance models remain explicit.'}
    $tradeoff = Get-AL2VerifiedTradeoff -Candidates $ordered -Spec $Request.Spec
    $report | Add-Member -NotePropertyName verified_tradeoff -NotePropertyValue $tradeoff
    Write-ALJson $report (Join-Path $script:AL2RunDir 'results.json')
    [void](Write-AL2Report -Report $report -Path (Join-Path $script:AL2RunDir 'report.html') -DataFileName 'results.json' -DataAlreadyWritten -Spec $Request.Spec)
    return $report
}
function Invoke-AutoLensSearch {
    param($Request,[string]$ConfigPath,[string]$OutDir,[string]$Root)
    $directory = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutDir)
    $lock = Open-AL2RunLock -Directory $directory -ConfigPath $ConfigPath
    try {
        $script:AL2RunDir = $directory
        $script:AL2StatusSnapshot = $null
        Invoke-AL2SearchInRunDirectory -Request $Request
    } catch {
        $failure = $_
        $status = $script:AL2StatusSnapshot
        if ($null -eq $status) {
            $status = [ordered]@{completed=0;total=0;report_path=''}
        }
        $status.state = 'failed'
        $status.phase = 'input_or_runtime'
        $status.message = $failure.Exception.Message
        try { Write-ALJson $status (Join-Path $directory 'status.json') }
        catch { Write-Warning ('Could not save failure status: ' + $_.Exception.Message) }
        throw $failure
    } finally {
        $script:AL2RunDir = $null
        $script:AL2StatusSnapshot = $null
        $script:AL2Clock = $null
        $lock.Dispose()
    }
}
function Invoke-AL2SearchInRunDirectory {
    param($Request)
    $script:AL2Spec=$Request.Spec;$spec=$Request.Spec
    $script:AL2Clock=[Diagnostics.Stopwatch]::StartNew();$script:AL2Started=(Get-Date).ToString('o')
    $script:AL2Cv=$null;$script:AL2Interrupted=$null;$script:AL2Total=[int]$spec.search_options.max_candidates
    $script:AL2Results=New-Object 'System.Collections.Generic.List[object]'
    $script:AL2Counts=[ordered]@{generated=0;traceable=0;optimized=0;verified=0;usable_seed=0;structure_unusable=0;optical_feasible=0;feasible=0;conditional=0}
    $state='completed';$reason='candidate_budget_completed';$sourceSummary=$null
    $inputSnapshot=Join-Path $script:AL2RunDir 'effective_request.json'
    if(-not [IO.File]::Exists($inputSnapshot)){Write-ALJson $Request.SourceDocument $inputSnapshot}
    $origin=Get-AL2Setting $Request.SourceDocument 'source' ([pscustomobject]@{path=$Request.SourcePath;sha256=$Request.SourceSha256})
    Write-ALJson ([ordered]@{schema_version=2;document_type='autolens_run_request';requirements=$Request.Requirements;search=$Request.Search;source=$origin;overrides=Get-AL2Setting $Request.SourceDocument 'overrides' @();assumptions=$Request.Assumptions;architecture_plan=$spec.architecture_plan}) (Join-Path $script:AL2RunDir 'normalized_request.json')
    try{
        Set-AL2Status 'sourcing' '正在检索项目处方、结构库，并自动生成新的初始结构。'
        Assert-AL2Active
        $sources=Get-AL2Sources -Request $Request -Directory $script:AL2RunDir
        $sourceSummary=$sources.Summary;$script:AL2Total=$sources.Entries.Count;$script:AL2Counts.generated=$sourceSummary.generated
        Write-ALJson $sourceSummary (Join-Path $script:AL2RunDir 'source_summary.json')
        if($sources.Entries.Count -eq 0){throw 'No compatible source or generated candidate was available; see source_summary.json.'}
        Set-AL2Status 'startup' '正在启动独立 CODE V 计算会话。'
        $session=Start-AL2CodeV -WorkingDirectory (Join-Path $script:AL2RunDir '.codev')
        Write-ALJson $session (Join-Path $script:AL2RunDir 'session.json')
        $index=0
        foreach($entry in $sources.Entries){
            Assert-AL2Active;$index++
            $safe=[regex]::Replace([string]$entry.Id,'[^A-Za-z0-9_-]','_');$directory=Join-Path (Join-Path $script:AL2RunDir 'candidates') ('{0:00}_{1}' -f $index,$safe)
            Set-AL2Status 'screening' ("开始候选 {0}/{1}：{2}" -f $index,$sources.Entries.Count,$entry.Title)
            $candidate=Invoke-AL2Candidate -Entry $entry -Spec $spec -Directory $directory
            [void]$script:AL2Results.Add($candidate)
            [void](Write-AL2Checkpoint $Request $sourceSummary 'running' 'search_in_progress')
            if($script:AL2Interrupted){throw $script:AL2Interrupted}
            # Verify the first usable result early, so short/cancelled runs retain an audited artifact.
            $bestNow=@(Get-AL2OrderedCandidates -Candidates @($script:AL2Results.ToArray()|Where-Object{$_.files.lens}) -Spec $spec|Select-Object -First 1)
            if($bestNow.Count -gt 0 -and $bestNow[0].id -eq $candidate.id -and -not $candidate.verification){
                Set-AL2Status 'verification' ("复载并加密采样验证："+$candidate.title)
                try{Test-AL2Export $candidate $spec}catch{if($_.Exception.Message -in @('AUTOLENS_BUDGET','AUTOLENS_CANCELLED')){throw};$candidate.errors+=,$_.Exception.Message;Write-AL2Log ($_+' '+$_.ScriptStackTrace)}
                [void](Write-AL2Checkpoint $Request $sourceSummary 'running' 'search_in_progress')
            }
        }
        Invoke-AL2RefinementPortfolio -Candidates $script:AL2Results.ToArray() -Spec $spec -SourceSummary $sourceSummary
        if($sourceSummary.refinement.rounds_attempted -gt 0){
            [void](Write-AL2Checkpoint $Request $sourceSummary 'running' 'search_in_progress')
        }
        $retained=@(Get-AL2OrderedCandidates -Candidates @($script:AL2Results.ToArray()|Where-Object{$_.files.lens}) -Spec $spec|Select-Object -First ([int]$spec.search_options.keep_top))
        foreach($candidate in $retained){if(-not $candidate.verification){Assert-AL2Active;Set-AL2Status 'verification' ('验证保留候选：'+$candidate.title);Test-AL2Export $candidate $spec}}
    }catch{
        if($_.Exception.Message -eq 'AUTOLENS_CANCELLED'){$state='cancelled';$reason='user_cancelled'}
        elseif($_.Exception.Message -eq 'AUTOLENS_BUDGET'){$reason='time_budget_reached'}
        else{$state='failed';$reason=$_.Exception.Message;Write-AL2Log ($_+' '+$_.ScriptStackTrace)}
    }finally{Stop-AL2CodeV;$script:AL2Clock.Stop()}
    $report=Write-AL2Checkpoint $Request $sourceSummary $state $reason
    $message="本轮搜索结束：$($script:AL2Results.Count) 个候选，$($script:AL2Counts.usable_seed) 个通过结构可用性检查，$($script:AL2Counts.verified) 个完成复核，$($script:AL2Counts.feasible) 个满足已定义光学验收条件。"
    if($state -eq 'failed'){$message+=' 失败原因：'+$reason}
    if($script:AL2Counts.usable_seed -eq 0){$message+=' 未找到可用初始结构。';if($script:AL2Results.Count -gt 0){$message+=' 已保存的失败处方仅供诊断。'}}
    elseif($script:AL2Counts.feasible -eq 0){$message+=' 已有可用起点，但最终光学指标尚未全部通过；请查看具体约束缺口。'}
    Set-AL2Status 'finished' $message $state
    return $report
}

