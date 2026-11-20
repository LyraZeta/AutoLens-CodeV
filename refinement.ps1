# AutoLens 0.3: bounded refinement using the caller-owned CODE V session.
# No source files are modified and no new COM session is opened.
function Invoke-AL2Refinement {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)]$Candidate,[Parameter(Mandatory=$true)]$Spec,
          [Parameter(Mandatory=$true)][string]$Directory)
    $Spec=Get-AL4CandidateSpec -Spec $Spec -Generation (Get-AL2Setting $Candidate 'generation')
    $rounds=[int](Get-AL2Setting $Spec.search_options 'refinement_rounds' 2)
    if($rounds -le 0 -or [int]$Spec.search_options.optimization_cycles -le 0){return $Candidate}
    $directoryPath=[IO.Path]::GetFullPath($Directory).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar);$best=Join-Path $directoryPath 'search_state.len'
    if(-not [IO.File]::Exists($best) -or $null -eq $Candidate.measurement -or @($Candidate.measurement.Prescription.lenses).Count -lt 1){return $Candidate}
    $violations=@($Candidate.measurement.Constraints|Where-Object{$_.status -eq 'fail' -or ($null -ne $_.violation -and [double]$_.violation -gt 0)})
    if($Candidate.status -in @('feasible','conditional') -and $violations.Count -eq 0){return $Candidate}
    if($null -eq $Candidate.screening_score -or $null -eq $Candidate.screening_rank){throw 'REFINEMENT_REQUIRES_COMPARABLE_SCREENING_SCORE'}
    if($null -eq $Candidate.PSObject.Properties['search_state']){
        # Compatibility with an in-memory candidate made by an earlier kernel:
        # establish comparable screening data from its actual saved best.
        [void](Invoke-AL2Command -Text ('RES '+(ConvertTo-AL2CodeVPath $best)))
        Set-AL2OpticalSettings -Spec $Spec
        $start=Measure-AL2Screen $Spec (Join-Path $directoryPath 'refinement_start_screen')
        Write-ALJson $start (Join-Path $directoryPath 'refinement_start_screen.json')
        $Candidate.screening_score=Get-AL2MeasurementScore $start;$Candidate.screening_rank=Get-AL2ScreeningRank $start $Spec
        $Candidate|Add-Member -NotePropertyName search_state -NotePropertyValue ([pscustomobject]@{best_screening_measurement='refinement_start_screen.json';anchor_measurement='refinement_start_screen.json';working_measurement='refinement_start_screen.json';working_lens='search_state.len';attempts=0;max_attempts=4})
    }
    $hasMtf=$null -ne (Get-AL2Setting $Spec.image_quality 'system_mtf_at_nyquist_min')
    $stageLimit=[double]$Spec.search_options.max_stage_seconds;$noImprovement=0
    for($round=1;$round -le $rounds;$round++){
        Assert-AL2Active
        if([double]$Spec.search_options.time_budget_s-$script:AL2Clock.Elapsed.TotalSeconds -lt $stageLimit+60){break}
        $workingMeasurement=[IO.File]::ReadAllText((Join-Path $directoryPath $Candidate.search_state.working_measurement))|ConvertFrom-Json
        $workingLens=Join-Path $directoryPath $Candidate.search_state.working_lens
        $geometryRemaining=@($workingMeasurement.Constraints|Where-Object{($_.status -eq 'fail' -or ($null -ne $_.violation -and [double]$_.violation -gt 0)) -and $_.path -match '^(geometry|mechanical|cold_stop|system|first_order)\.'}).Count -gt 0
        $mode='geometry_spot'
        if($hasMtf){$mode='direct_mtf';if($geometryRemaining -and $round%2 -eq 1){$mode='native_wavefront'}}
        $mtfWave=0
        if($mode -eq 'direct_mtf' -and [string](Get-AL2Setting $Spec.image_quality 'mtf_acceptance_spectral_and_direction_aggregation') -in @('minimum_monochromatic_rad_tan','worst_case_all_wavelengths_rad_tan')){
            $scope=Get-AL2MFieldScope $Spec.fields_deg (Get-AL2Setting $Spec.image_quality 'mtf_acceptance_field_scope') $Spec.detector ([double]$Spec.efl_mm)
            $mtfKey=if(Get-AL2Setting $Spec.image_quality 'system_mtf_includes_pixel_response' $true){'system_mtf'}else{'optical_mtf'}
            $ny=[double](Get-AL2Setting $Spec.detector 'nyquist_frequency_lp_per_mm')
            $worst=@($workingMeasurement.Metrics.mtf|Where-Object{$_.valid -and $_.wavelength_index -gt 0 -and $scope.indices -contains $_.field -and [Math]::Abs($_.frequency_lp_per_mm-$ny) -lt 1e-5}|Sort-Object $mtfKey|Select-Object -First 1)
            $mtfWave=1+($round-1)%$Spec.wavelengths_nm.Count
            if($worst.Count -gt 0){$mtfWave=[int]$worst[0].wavelength_index}
        }
        $stageIndex=@($Candidate.stages).Count+1;$stem='refinement_'+$stageIndex
        $stage=[pscustomobject][ordered]@{phase=$mode;index=$stageIndex;refinement=$true;aperture_fraction=1.0;field_fraction=1.0;wavelength_index=$mtfWave;cycles_requested=[int]$Spec.search_options.optimization_cycles;seconds=0;completed=$false;native_error_valid=$null;native_merit=$null;score_at_full_spec=$null;accepted_as_best=$false;error=$null;sequence=$stem+'_optimize.seq';log=$stem+'_native.log'}
        $stage|Add-Member -NotePropertyName working_decision -NotePropertyValue $null
        $pending=New-Object 'System.Collections.Generic.List[object]';$committed=New-Object 'System.Collections.Generic.List[object]'
        $stopRefinement=$false;$preserveRecovery=$false;$roundClock=[Diagnostics.Stopwatch]::StartNew()
        try{
            $modeLabel=switch($mode){'direct_mtf'{'衍射 MTF'} 'native_wavefront'{'波前与硬约束'} default{'几何与像差'}}
            Set-AL2Status 'refinement' ("精修 {0}/{1}：{2}（{3}）" -f $round,$rounds,$Candidate.title,$modeLabel)
            [void](Invoke-AL2Command -Text ('RES '+(ConvertTo-AL2CodeVPath $workingLens)))
            Set-AL2OpticalSettings -Spec $Spec
            if($mtfWave -gt 0){
                $weights=@();for($w=1;$w -le $Spec.wavelengths_nm.Count;$w++){if($w -eq $mtfWave){$weights+=1}else{$weights+=0}}
                [void](Invoke-AL2Command -Text ('WTW '+($weights -join ' ')))
            }
            $seq=Join-Path $directoryPath $stage.sequence
            [void](New-AL2OptimizationSequence -Spec $Spec -Prescription $workingMeasurement.Prescription -Mode $mode -Path $seq -FieldFraction 1 -WavelengthIndex $mtfWave)
            Assert-AL2Active
            if([double]$Spec.search_options.time_budget_s-$script:AL2Clock.Elapsed.TotalSeconds -lt $stageLimit+60){$stage.error='Refinement skipped to reserve final verification time.';break}
            $call=Invoke-AL2AsyncCommand -Text ('IN '+(ConvertTo-AL2CodeVPath $seq)) -TimeoutSeconds $stageLimit
            $stage.seconds=$call.seconds
            [IO.File]::WriteAllText((Join-Path $directoryPath $stage.log),[string]$call.output,$script:ALUtf8)
            if($call.output -notmatch 'AUTOLENS_OPT_RETURNED\s+([-+\d.Ee]+)\s+([-+\d.Ee]+)'){throw 'Refinement optimizer did not return a complete native merit marker.'}
            $stage.native_error_valid=ConvertTo-ALNumber $matches[1] 'refinement OPT ERF';$stage.native_merit=ConvertTo-ALNumber $matches[2] 'refinement AUT.ERF'
            if($stage.native_error_valid -ne 1 -or $stage.native_merit -lt 0 -or $stage.native_merit -ge 9e9){throw 'Refinement native error data is invalid.'}
            $stage.completed=$true
            Set-AL2OpticalSettings -Spec $Spec
            $after=Measure-AL2Screen $Spec (Join-Path $directoryPath ($stem+'_screen'))
            $score=Get-AL2MeasurementScore $after;$rank=Get-AL2ScreeningRank $after $Spec;$stage.score_at_full_spec=$score
            Write-ALJson $after (Join-Path $directoryPath ($stem+'_measurement.json'))
            $accept=$rank -lt $Candidate.screening_rank -or ($rank -eq $Candidate.screening_rank -and $score -lt $Candidate.screening_score)
            if($accept){
                $tag='refine_pending_'+[Guid]::NewGuid().ToString('N')
                foreach($name in @('search_state.len','search_state.seq','measurement.json','verification.json')){
                    $pending.Add([pscustomobject]@{path=(Join-Path $directoryPath ($tag+'_'+$name));target=(Join-Path $directoryPath $name);backup=(Join-Path $directoryPath ($tag+'_old_'+$name));existed=[IO.File]::Exists((Join-Path $directoryPath $name))})
                }
                # Every optical operation and cancellation gate precedes commit.
                [void](Save-AL2Lens -Path $pending[0].path)
                [void](Save-AL2Lens -Path $pending[1].path -Sequence)
                Write-ALJson $after $pending[2].path
                Write-ALJson ([pscustomobject]@{completed=$false;status='invalidated';reason='Accepted refinement changed the prescription; independent verification is required.'}) $pending[3].path
                Assert-AL2Active
                try{
                    foreach($file in $pending){
                        if($file.existed){[IO.File]::Replace($file.path,$file.target,$file.backup)}else{[IO.File]::Move($file.path,$file.target)}
                        [void]$committed.Add($file)
                    }
                }catch{
                    $commitError=$_;$rollbackFailed=$false
                    for($k=$committed.Count-1;$k -ge 0;$k--){$file=$committed[$k];try{if($file.existed){[IO.File]::Replace($file.backup,$file.target,$file.path)}elseif([IO.File]::Exists($file.target)){[IO.File]::Delete($file.target)}}catch{$rollbackFailed=$true;Write-AL2Log ('Refinement rollback failed: '+$_.Exception.Message)}}
                    if($rollbackFailed){$preserveRecovery=$true;$Candidate.verification=$null;$Candidate.status='compute_failed';$Candidate.files.lens='';$Candidate.files.sequence='';$Candidate.errors+=,'Refinement artifact rollback failed; recovery files are retained and the saved bundle must be inspected before use.';throw 'REFINEMENT_ROLLBACK_FAILED'}
                    throw $commitError
                }
                # No cancellation check interrupts this short metadata commit.
                $Candidate.measurement=$after;$Candidate.score=$score;$Candidate.screening_score=$score;$Candidate.screening_rank=$rank
                $Candidate.verification=$null;$Candidate.status=Get-AL2CandidateStatus $after $Spec $false
                $relative='candidates/'+[IO.Path]::GetFileName($directoryPath)+'/'
                $Candidate.files.lens=$relative+'search_state.len';$Candidate.files.sequence=$relative+'search_state.seq';$Candidate.files.measurement=$relative+'measurement.json'
                Sync-AL4CandidateArtifacts -Record $Candidate
                $delta=$null;if($null -ne $Candidate.baseline_score){$delta=[double]$Candidate.baseline_score-$score}
                $Candidate.improvement=[pscustomobject]@{comparable=($null -ne $Candidate.baseline_score);baseline_score=$Candidate.baseline_score;optimized_score=$score;delta=$delta;sampling='identical full-specification coarse screening; accepted refinement requires new independent dense verification'}
                $stage.accepted_as_best=$true;$noImprovement=0
            }
            $stage.working_decision=Update-AL3WorkingState -Candidate $Candidate -Spec $Spec -Directory $directoryPath -ProposedMeasurement $after -MeasurementFile ($stem+'_measurement.json') -Mode $mode -AcceptedAsBest $stage.accepted_as_best
            if($stage.working_decision.accept_working){$noImprovement=0}
            else{
                $noImprovement++
                [void](Invoke-AL2Command -Text ('RES '+(ConvertTo-AL2CodeVPath (Join-Path $directoryPath $Candidate.search_state.working_lens))))
                Set-AL2OpticalSettings -Spec $Spec
            }
        }catch{
            $stage.error=$_.Exception.Message
            if($stage.error -in @('AUTOLENS_CANCELLED','AUTOLENS_BUDGET')){throw}
            $Candidate.warnings+=,('Refinement '+$stageIndex+': '+$stage.error);Write-AL2Log ('Refinement failed: '+$stage.error);$noImprovement++
            if($stage.error -eq 'REFINEMENT_ROLLBACK_FAILED'){$stopRefinement=$true}
            else{try{[void](Invoke-AL2Command -Text ('RES '+(ConvertTo-AL2CodeVPath $best)));Set-AL2OpticalSettings -Spec $Spec}catch{if($_.Exception.Message -in @('AUTOLENS_CANCELLED','AUTOLENS_BUDGET')){throw};$Candidate.warnings+=,('Refinement restore failed: '+$_.Exception.Message);$stopRefinement=$true}}
        }finally{
            $roundClock.Stop()
            if($stage.seconds -eq 0){$stage.seconds=$roundClock.Elapsed.TotalSeconds}
            $Candidate.stages=@($Candidate.stages)+@($stage)
            if(-not $preserveRecovery){foreach($file in $pending){foreach($temp in @($file.path,$file.backup)){if([IO.File]::Exists($temp)){try{[IO.File]::Delete($temp)}catch{}}}}}
        }
        if($stopRefinement -or $noImprovement -ge 2){break}
    }
    return $Candidate
}

