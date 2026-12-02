# AutoLens 0.2 common I/O and owned CODE V COM adapter. Windows PowerShell 5.1.
$script:ALInvariant=[Globalization.CultureInfo]::InvariantCulture
$script:ALUtf8=New-Object Text.UTF8Encoding($false)
function ConvertTo-ALNumber($Value,[string]$Label) {
    $n=0.0
    if(-not [double]::TryParse([string]$Value,[Globalization.NumberStyles]::Float,$script:ALInvariant,[ref]$n) -or [double]::IsNaN($n) -or [double]::IsInfinity($n)){throw "非有限数值 / invalid number: $Label = $Value"}
    return $n
}
function Format-ALNumber([double]$Value){return $Value.ToString('G15',$script:ALInvariant)}
function Write-ALJson($Value,[string]$Path) {
    $parent=[IO.Path]::GetDirectoryName($Path)
    if($parent -and -not [IO.Directory]::Exists($parent)){[void][IO.Directory]::CreateDirectory($parent)}
    $tmp=$Path+'.tmp'
    [IO.File]::WriteAllText($tmp,($Value|ConvertTo-Json -Depth 64),$script:ALUtf8)
    Move-Item -LiteralPath $tmp -Destination $Path -Force
}
function Assert-AL2RunDirectoryAvailable {
    param([string]$Directory,[string]$ConfigPath)
    # GUI workers start with their input snapshot and redirected logs already in place.
    # An early cancel.request also belongs to the starting worker.
    $jsonFiles = @('status.json','results.json','normalized_request.json','source_summary.json','session.json')
    $pendingFiles = @($jsonFiles + 'effective_request.json' | ForEach-Object { $_ + '.tmp' })
    $artifacts = $jsonFiles + $pendingFiles + @('report.html','codev.log','.codev','candidates','generated')
    $snapshot = Join-Path $Directory 'effective_request.json'
    foreach ($path in [IO.Directory]::EnumerateFileSystemEntries($Directory)) {
        $name = [IO.Path]::GetFileName($path)
        if ($name -in $artifacts) {
            throw "Output already contains a search artifact ($name). Choose a new run directory."
        }
        if ($name -eq 'effective_request.json' -and
            (-not [IO.File]::Exists($snapshot) -or -not $ConfigPath -or
             $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($ConfigPath) -ne $snapshot)) {
            throw 'Output already contains a different request snapshot. Choose a new run directory.'
        }
    }
}
function Open-AL2RunLock {
    param([string]$Directory,[string]$ConfigPath)
    # Reject a known run before touching its modification time (used by GUI history).
    if ([IO.Directory]::Exists($Directory)) { Assert-AL2RunDirectoryAvailable $Directory $ConfigPath }
    [void][IO.Directory]::CreateDirectory($Directory)
    $lockPath = Join-Path $Directory '.autolens.lock'
    try {
        $lock = [IO.FileStream]::new($lockPath, [IO.FileMode]::CreateNew,
            [IO.FileAccess]::Write, [IO.FileShare]::None, 4096, [IO.FileOptions]::DeleteOnClose)
    } catch [IO.IOException] {
        throw "Could not reserve output directory '$Directory'. Choose a new run directory. $($_.Exception.Message)"
    }
    try {
        # Another worker could have finished between inspection and lock acquisition.
        Assert-AL2RunDirectoryAvailable $Directory $ConfigPath
        return $lock
    } catch {
        $lock.Dispose()
        throw
    }
}
function ConvertTo-ALHtml($Text){return [Net.WebUtility]::HtmlEncode([string]$Text)}
function Write-AL2Log([string]$Text) {
    if($script:AL2RunDir){[IO.File]::AppendAllText((Join-Path $script:AL2RunDir 'codev.log'),((Get-Date).ToString('o')+' '+$Text+"`r`n"),$script:ALUtf8)}
}
function Assert-AL2Active {
    if($script:AL2RunDir -and [IO.File]::Exists((Join-Path $script:AL2RunDir 'cancel.request'))){throw 'AUTOLENS_CANCELLED'}
    if($script:AL2Clock -and $script:AL2Spec -and $script:AL2Clock.Elapsed.TotalSeconds -ge [double]$script:AL2Spec.search_options.time_budget_s){throw 'AUTOLENS_BUDGET'}
    if($script:AL2StatusSnapshot -and $script:AL2Clock -and ($script:AL2Clock.Elapsed.TotalSeconds-$script:AL2LastHeartbeat) -ge 2){
        $script:AL2LastHeartbeat=$script:AL2Clock.Elapsed.TotalSeconds
        $script:AL2StatusSnapshot.elapsed_seconds=[Math]::Round($script:AL2LastHeartbeat,2)
        $script:AL2StatusSnapshot.updated=(Get-Date).ToString('o')
        Write-ALJson $script:AL2StatusSnapshot (Join-Path $script:AL2RunDir 'status.json')
    }
}
function ConvertTo-AL2DiagnosticLine([string]$Text,[int]$Limit=240) {
    $line=[regex]::Replace($Text,'[\x00-\x1F\x7F]+',' ')
    # Native command echoes and adjacent lines may contain private source paths.
    # The known run log is reported separately; arbitrary input paths are omitted.
    $line=[regex]::Replace($line,'(?i)(["''])(?:[A-Z]:[\\/]|\\\\|/).*?\1','<path>')
    $line=[regex]::Replace($line,'(?i)(?<![\w])(?:[A-Z]:[\\/]|\\\\)[^\r\n]*','<path>')
    $line=[regex]::Replace($line,'(?<!\S)/[^\r\n]*','<path>')
    $line=[regex]::Replace($line,'\s+',' ').Trim()
    if($line.Length -gt $Limit){return $line.Substring(0,[Math]::Max(0,$Limit-3))+'...'}
    return $line
}
function Get-AL2NativeErrorKind([string]$Line) {
    # Classify the complete line before clipping its diagnostic representation.
    if($Line -match '^\s*(?:\*+\s*)?(?:ERROR\s*[:：]|错误\s*[:：])'){return 'error'}
    if($Line -match '(?i)^\s*(?:\*+\s*)?(?:Abnormal\s+AUTO\b|Abnormal\s+(?:completion|termination)\s+(?:of\s+)?AUTO\b|AUTO\s*[:\-]\s*Abnormal\b)'){return 'abnormal_auto'}
    if($Line -match '(?i)^\s*(?:\*+\s*)?(?:WARNING|WARN|NOTE|INFO|INFORMATION|警告|提示)(?:\s|[:：-])'){return ''}
    # Quoted text and path names are data, not native diagnostic phrases.
    # Explicit ERROR/Abnormal headers above always take precedence.
    $probe=[regex]::Replace($Line,'(["'']).*?\1',' ')
    $probe=[regex]::Replace($probe,'(?i)(?<![\w])(?:[A-Z]:[\\/]|\\\\)[^\r\n]*',' ')
    $probe=[regex]::Replace($probe,'(?<!\S)/[^\r\n]*',' ')
    $probe=[regex]::Replace($probe,'(?i)\b(?:no|zero|0|without)\s+(?:invalid commands?|unrecognized commands?|license errors?)\b',' ')
    if($probe -match '(?i)\binvalid command\b|\bunrecognized command\b|\bcommand not recognized\b|\blicense error\b'){return 'command'}
    return ''
}
function Test-AL2CommandOutput([string]$Text,[string]$Command) {
    # Most native tables contain no diagnostic marker; avoid a PowerShell
    # per-line scan on every successful optimization/measurement response.
    if($Text -notmatch '(?i)ERROR\s*[:：]|错误\s*[:：]|\bAbnormal\b|\binvalid command\b|\bunrecognized command\b|\bcommand not recognized\b|\blicense error\b'){return}
    $lines=$Text -split '\r\n|\r|\n'
    $hits=New-Object 'System.Collections.Generic.List[object]'
    for($i=0;$i -lt $lines.Count;$i++){
        $kind=Get-AL2NativeErrorKind $lines[$i]
        if($kind){[void]$hits.Add([pscustomobject]@{index=$i;kind=$kind})}
    }
    if($hits.Count -eq 0){return}
    # Always retain the first error, an Abnormal AUTO diagnostic, and the last
    # error even when large fitting/iteration tables separate them.
    $selected=New-Object 'System.Collections.Generic.List[int]'
    [void]$selected.Add([int]$hits[0].index)
    $abnormal=@($hits.ToArray()|Where-Object {$_.kind -eq 'abnormal_auto'}|Select-Object -First 1)
    if($abnormal.Count -gt 0 -and -not $selected.Contains([int]$abnormal[0].index)){[void]$selected.Add([int]$abnormal[0].index)}
    $last=[int]$hits[$hits.Count-1].index
    if(-not $selected.Contains($last)){[void]$selected.Add($last)}
    foreach($hit in $hits){if($selected.Count -ge 4){break};if(-not $selected.Contains([int]$hit.index)){[void]$selected.Add([int]$hit.index)}}
    $selectedIndices=@($selected.ToArray()|Sort-Object)
    $firstCommandLine=($Command -split '\r\n|\r|\n',2)[0]
    $shortCommand=ConvertTo-AL2DiagnosticLine $firstCommandLine 120
    if($Command.Length -gt $firstCommandLine.Length){$shortCommand+=' [additional command text omitted]'}
    $message="CODE V command failed.`nCommand: $shortCommand`nNative diagnostics:"
    foreach($index in $selectedIndices){$message+="`n[line $($index+1)] "+(ConvertTo-AL2DiagnosticLine $lines[$index] 240)}
    if($hits.Count -gt $selected.Count){$message+="`n[$($hits.Count-$selected.Count) additional diagnostic lines omitted]"}
    $logPath=''
    if(-not [string]::IsNullOrWhiteSpace([string]$script:AL2RunDir)){
        try{$logPath=Join-Path $script:AL2RunDir 'codev.log'}catch{}
    }
    $logLabel=if($logPath){$logPath}else{'log location unavailable'}
    $logLabel=[regex]::Replace($logLabel,'[\x00-\x1F\x7F]',' ')
    if($logLabel.Length -gt 300){$logLabel='...'+$logLabel.Substring($logLabel.Length-297)}
    $footer="`nFull native output: $logLabel"
    $context=New-Object 'System.Collections.Generic.HashSet[int]'
    foreach($index in $selectedIndices){
        foreach($neighbor in @(($index-1),($index+1))){
            if($neighbor -lt 0 -or $neighbor -ge $lines.Count -or $selected.Contains($neighbor) -or -not $context.Add($neighbor)){continue}
            $line=ConvertTo-AL2DiagnosticLine $lines[$neighbor] 120
            if(-not $line){continue}
            $entry="`n[context line $($neighbor+1)] $line"
            if($message.Length+$entry.Length+$footer.Length -le 2000){$message+=$entry}
        }
    }
    $message+=$footer
    $exception=New-Object InvalidOperationException($message)
    $exception.Data['CodeVCommand']=$shortCommand
    $exception.Data['CodeVLogPath']=$logPath
    $exception.Data['NativeDiagnosticLineCount']=$hits.Count
    $exception.Data['NativeOutputLength']=$Text.Length
    throw $exception
}
function Invoke-AL2Command {
    param($Cv=$script:AL2Cv,[Parameter(Mandatory=$true)][string]$Text)
    Assert-AL2Active;Write-AL2Log ('> '+$Text)
    $reply=[string]$Cv.Command($Text)
    if($reply){Write-AL2Log $reply};Test-AL2CommandOutput $reply $Text
    return $reply
}
function Get-AL2Number {
    param($Cv=$script:AL2Cv,[Parameter(Mandatory=$true)][string]$Expression)
    Assert-AL2Active
    return ConvertTo-ALNumber ($Cv.EvaluateExpression($Expression)) $Expression
}
function ConvertTo-AL2CodeVPath([string]$Path) {
    $p=[IO.Path]::GetFullPath($Path)
    if($p.Contains('"') -or $p.Contains("`r") -or $p.Contains("`n")){throw 'Invalid CODE V filename.'}
    return '"'+$p.Replace('\','/')+'"'
}
function Invoke-AL2AsyncCommand {
    param($Cv=$script:AL2Cv,[string]$Text,[double]$TimeoutSeconds=60)
    Assert-AL2Active;Write-AL2Log ('> ASYNC '+$Text)
    $timer=[Diagnostics.Stopwatch]::StartNew()
    $Cv.AsyncCommand($Text)
    try {
        while($true){
            $state=[int]$Cv.Wait(200)
            if($state -eq 0){break};Assert-AL2Active
            if($timer.Elapsed.TotalSeconds -ge $TimeoutSeconds){throw 'AUTOLENS_STAGE_TIMEOUT'}
        }
        # Capture before another native call resets the output buffer.
        $reply=[string]$Cv.CommandOutput
        if($reply){Write-AL2Log $reply};Test-AL2CommandOutput $reply $Text
        return [pscustomobject]@{output=$reply;seconds=$timer.Elapsed.TotalSeconds;completed=$true}
    } catch {
        $saved=$_
        try{$Cv.StopCommand();[void]$Cv.Wait(3000);Write-AL2Log ([string]$Cv.CommandOutput)}catch{}
        try{[void]$Cv.Command('CAN')}catch{}
        throw $saved
    } finally {$timer.Stop()}
}
function Start-AL2CodeV {
    param([string]$WorkingDirectory)
    Assert-AL2Active
    if(-not [IO.Directory]::Exists($WorkingDirectory)){[void][IO.Directory]::CreateDirectory($WorkingDirectory)}
    $before=@(Get-Process codevm -ErrorAction SilentlyContinue|ForEach-Object{[int]$_.Id})
    $script:AL2OwnedPids=@()
    $script:AL2Cv=New-Object -ComObject CodeV.Application
    $script:AL2Cv.StartingDirectory=$WorkingDirectory;$script:AL2Cv.CommandTimeout=20000;$script:AL2Cv.MaxTextBufferSize=200000
    $script:AL2Cv.StartCodeV()
    $after=@(Get-Process codevm -ErrorAction SilentlyContinue|ForEach-Object{[int]$_.Id})
    $script:AL2OwnedPids=@($after|Where-Object{$before -notcontains $_})
    if($script:AL2OwnedPids.Count -lt 1){throw 'Cannot establish a new independent CODE V process; current user session was not attached.'}
    return [pscustomobject]@{adapter='CodeV.Application conventional COM';version=[string]$script:AL2Cv.EvaluateExpression('(CVV)');existing_pids=$before;created_pids=$script:AL2OwnedPids;working_directory=$WorkingDirectory;started=(Get-Date).ToString('o')}
}
function Stop-AL2CodeV {
    if($null -ne $script:AL2Cv){
        # Never issue a stop to a session whose independent process was not established.
        if(@($script:AL2OwnedPids).Count -gt 0){
            try{if($script:AL2Cv.IsExecutingCommand){$script:AL2Cv.StopCommand();[void]$script:AL2Cv.Wait(3000)}}catch{}
            try{$script:AL2Cv.StopCodeV()}catch{Write-AL2Log ('Stop warning: '+$_.Exception.Message)}
        }
        try{[void][Runtime.InteropServices.Marshal]::FinalReleaseComObject($script:AL2Cv)}catch{};$script:AL2Cv=$null
    }
    [GC]::Collect();[GC]::WaitForPendingFinalizers()
}
function Save-AL2Lens {
    param($Cv=$script:AL2Cv,[string]$Path,[switch]$Sequence)
    $verb='SAV';if($Sequence){$verb='WRL'}
    [void](Invoke-AL2Command -Cv $Cv -Text ($verb+' '+(ConvertTo-AL2CodeVPath $Path)))
    if(-not [IO.File]::Exists($Path)){throw "CODE V did not create $Path"};return $Path
}
function Set-AL2OpticalSettings {
    param($Cv=$script:AL2Cv,$Spec,[double]$ApertureFraction=1,[double]$FieldFraction=1,[switch]$Scale)
    if([int]$Cv.ZoomCount -ne 1){throw 'Only a single configuration is accepted in this search.'}
    if([Math]::Abs((Get-AL2Number -Cv $Cv -Expression '(THI S0)')) -lt 1e8){throw 'Source object is not at infinity.'}
    [void](Invoke-AL2Command -Cv $Cv -Text ('WL '+(($Spec.wavelengths_nm|ForEach-Object{Format-ALNumber $_}) -join ' ')))
    [void](Invoke-AL2Command -Cv $Cv -Text ('REF '+$Spec.reference_index))
    [void](Invoke-AL2Command -Cv $Cv -Text ('WTW '+(($Spec.spectral_weights|ForEach-Object{Format-ALNumber $_}) -join ' ')))
    [void](Invoke-AL2Command -Cv $Cv -Text ('TEM '+(Format-ALNumber $Spec.temperature_c)))
    [void](Invoke-AL2Command -Cv $Cv -Text ('PRE '+(Format-ALNumber (760*$Spec.pressure_atm))))
    # TEM/PRE alone are reference values. Apply them to physical surfaces and enable
    # supported catalog dn/dT formulae; metrics separately checks DNF and reference temperatures.
    [void](Invoke-AL2Command -Cv $Cv -Text 'TMS TEM; PRS PRE; ATP Y')
    [void](Invoke-AL2Command -Cv $Cv -Text 'SCA DIM M')
    if($Scale){
        $efl=Get-AL2Number -Cv $Cv -Expression '(EFL)'
        if($efl*$Spec.efl_mm -le 0){throw 'Source has the wrong focal-length sign; physical reversal cannot be achieved by negative dimension scaling.'}
        [void](Invoke-AL2Command -Cv $Cv -Text ('SCA EFL S1..I SPC '+(Format-ALNumber $Spec.efl_mm)))
    }
    [void](Invoke-AL2Command -Cv $Cv -Text ('EPD '+(Format-ALNumber ($Spec.entrance_pupil_mm*$ApertureFraction))))
    $zeros=(@($Spec.fields_deg|ForEach-Object{'0'}) -join ' ')
    [void](Invoke-AL2Command -Cv $Cv -Text ('XAN '+$zeros))
    [void](Invoke-AL2Command -Cv $Cv -Text ('YAN '+(($Spec.fields_deg|ForEach-Object{Format-ALNumber ($_*$FieldFraction)}) -join ' ')))
    [void](Invoke-AL2Command -Cv $Cv -Text ('WTF '+(($Spec.field_weights|ForEach-Object{Format-ALNumber $_}) -join ' ')))
    foreach($v in @('VUX','VLX','VUY','VLY')){[void](Invoke-AL2Command -Cv $Cv -Text ($v+' '+$zeros))}
    [void](Invoke-AL2Command -Cv $Cv -Text 'FFO 0; IFO 0; NFO 1; CA YES')
    if([int]$Cv.FieldCount -ne $Spec.fields_deg.Count -or [int]$Cv.WavelengthCount -ne $Spec.wavelengths_nm.Count){throw 'CODE V did not apply the complete field/wavelength vectors.'}
}

