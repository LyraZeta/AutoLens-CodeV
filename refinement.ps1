# AutoLens 0.3: bounded refinement using the caller-owned CODE V session.
# No source files are modified and no new COM session is opened.
function Test-AL2RefinementTargetsMet($Candidate, $Spec) {
    # A pass at screening density frees a refinement turn. Only Test-AL2Export
    # can independently verify the saved design and grant a final pass.
    return (Get-AL2ScreeningRank $Candidate.measurement $Spec) -le 1
}

function Invoke-AL2RefinementPortfolio {
    param($Candidates, $Spec, $SourceSummary)
    $budget = [int]$Spec.search_options.refinement_rounds
    $summary = [pscustomobject]@{round_budget=$budget; rounds_attempted=0; stop_reason='disabled'; candidates=@()}
    $SourceSummary | Add-Member -NotePropertyName refinement -NotePropertyValue $summary -Force
    if ($budget -le 0 -or $Spec.search_options.optimization_cycles -le 0) { return }

    $eligible = @($Candidates | Where-Object {
        $_.status -ne 'compute_failed' -and $_.measurement -and @($_.measurement.Prescription.lenses).Count -gt 0 -and
        [IO.File]::Exists((Join-Path $_.directory 'search_state.len')) -and -not (Test-AL2RefinementTargetsMet $_ $Spec)
    })
    $ordered = @(Get-AL2OrderedCandidates -Candidates $eligible -Spec $Spec | Select-Object -First ([int]$Spec.search_options.keep_top))
    $active = New-Object 'Collections.Generic.Queue[object]'
    foreach ($candidate in $ordered) {
        $allocation = [pscustomobject]@{id=$candidate.id; rounds_attempted=0; stop_reason=$null}
        $summary.candidates += $allocation
        $active.Enqueue([pscustomobject]@{candidate=$candidate; allocation=$allocation})
    }
    $summary.stop_reason = 'no_eligible_candidates'
    try {
        while ($active.Count -gt 0 -and $summary.rounds_attempted -lt $budget) {
            Assert-AL2Active
            if ($Spec.search_options.time_budget_s - $script:AL2Clock.Elapsed.TotalSeconds -lt $Spec.search_options.max_stage_seconds + 60) {
                $summary.stop_reason = 'verification_time_reserved'
                break
            }
            $slot = $active.Dequeue()
            $candidate = $slot.candidate
            $allocation = $slot.allocation
            $before = @($candidate.stages).Count
            try {
                [void](Invoke-AL2Refinement -Candidate $candidate -Spec $Spec -Directory $candidate.directory -SingleRound -PortfolioRound ($summary.rounds_attempted + 1))
            } catch {
                if ($_.Exception.Message -in @('AUTOLENS_CANCELLED','AUTOLENS_BUDGET')) {
                    $allocation.stop_reason = $_.Exception.Message
                    throw
                }
                $allocation.stop_reason = 'refinement_error'
                $candidate.warnings += ,('Refinement could not continue: ' + $_.Exception.Message)
                Write-AL2Log $candidate.warnings[-1]
            } finally {
                $used = @($candidate.stages).Count - $before
                $summary.rounds_attempted += $used
                $allocation.rounds_attempted += $used
            }
            if (-not $allocation.stop_reason) {
                if ($used -eq 0) { $allocation.stop_reason = 'no_stage_started' }
                elseif ($candidate.stages[-1].refinement_stop_reason) { $allocation.stop_reason = $candidate.stages[-1].refinement_stop_reason }
                elseif (Test-AL2RefinementTargetsMet $candidate $Spec) { $allocation.stop_reason = 'screening_targets_met' }
                else { $active.Enqueue($slot) }
            }
            $summary.stop_reason = 'all_candidates_stopped'
        }
        if ($summary.rounds_attempted -ge $budget) { $summary.stop_reason = 'round_budget' }
    } catch {
        $summary.stop_reason = $_.Exception.Message
        throw
    } finally {
        foreach ($remaining in $active) { $remaining.allocation.stop_reason = $summary.stop_reason }
    }
}

function Invoke-AL2Refinement {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)]$Candidate,[Parameter(Mandatory=$true)]$Spec,
          [Parameter(Mandatory=$true)][string]$Directory, [switch]$SingleRound, [int]$PortfolioRound=0)
    $Spec=Get-AL4CandidateSpec -Spec $Spec -Generation (Get-AL2Setting $Candidate 'generation')
    $rounds=[int](Get-AL2Setting $Spec.search_options 'refinement_rounds' 2)
    if($rounds -le 0 -or [int]$Spec.search_options.optimization_cycles -le 0){return $Candidate}
    $directoryPath=[IO.Path]::GetFullPath($Directory).TrimEnd([IO.Path]::DirectorySeparatorChar,[IO.Path]::AltDirectorySeparatorChar);$best=Join-Path $directoryPath 'search_state.len'
    if(-not [IO.File]::Exists($best) -or $null -eq $Candidate.measurement -or @($Candidate.measurement.Prescription.lenses).Count -lt 1){return $Candidate}
    if(Test-AL2RefinementTargetsMet $Candidate $Spec){return $Candidate}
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
    $previous=@($Candidate.stages | Where-Object { $_.refinement })
    $firstRound=$previous.Count+1
    $lastRound=if($SingleRound){[Math]::Min($firstRound,$rounds)}else{$rounds}
    $stageLimit=[double]$Spec.search_options.max_stage_seconds
    $noImprovement=if($previous.Count -gt 0){[int]$previous[-1].consecutive_no_improvement}else{0}
    for($round=$firstRound;$round -le $lastRound;$round++){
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
        $stage|Add-Member -NotePropertyMembers @{refinement_round=$round; portfolio_round=$(if($PortfolioRound){$PortfolioRound}else{$round}); consecutive_no_improvement=0; refinement_stop_reason=$null}
        $pending=New-Object 'System.Collections.Generic.List[object]';$committed=New-Object 'System.Collections.Generic.List[object]'
        $stopRefinement=$false;$preserveRecovery=$false;$roundClock=[Diagnostics.Stopwatch]::StartNew()
        try{
            $modeLabel=switch($mode){'direct_mtf'{'衍射 MTF'} 'native_wavefront'{'波前与硬约束'} default{'几何与像差'}}
            Set-AL2Status 'refinement' ("精修 {0}/{1}：{2}（该候选第 {3} 轮，{4}）" -f $stage.portfolio_round,$rounds,$Candidate.title,$round,$modeLabel)
            [void](Invoke-AL2Command -Text ('RES '+(ConvertTo-AL2CodeVPath $workingLens)))
            Set-AL2OpticalSettings -Spec $Spec
            if($mtfWave -gt 0){
                $weights=@();for($w=1;$w -le $Spec.wavelengths_nm.Count;$w++){if($w -eq $mtfWave){$weights+=1}else{$weights+=0}}
                [void](Invoke-AL2Command -Text ('WTW '+($weights -join ' ')))
            }
            $seq=Join-Path $directoryPath $stage.sequence
            [void](New-AL2OptimizationSequence -Spec $Spec -Prescription $workingMeasurement.Prescription -Mode $mode -Path $seq -FieldFraction 1 -WavelengthIndex $mtfWave)
            Assert-AL2Active
            if([double]$Spec.search_options.time_budget_s-$script:AL2Clock.Elapsed.TotalSeconds -lt $stageLimit+60){$stage.error='Refinement skipped to reserve final verification time.';$stage.refinement_stop_reason='verification_time_reserved';break}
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
            if($stage.error -in @('AUTOLENS_CANCELLED','AUTOLENS_BUDGET')){$stage.refinement_stop_reason=$stage.error;throw}
            $Candidate.warnings+=,('Refinement '+$stageIndex+': '+$stage.error);Write-AL2Log ('Refinement failed: '+$stage.error);$noImprovement++
            if($stage.error -eq 'REFINEMENT_ROLLBACK_FAILED'){$stage.refinement_stop_reason='rollback_failed';$stopRefinement=$true}
            else{try{[void](Invoke-AL2Command -Text ('RES '+(ConvertTo-AL2CodeVPath $best)));Set-AL2OpticalSettings -Spec $Spec}catch{if($_.Exception.Message -in @('AUTOLENS_CANCELLED','AUTOLENS_BUDGET')){throw};$Candidate.warnings+=,('Refinement restore failed: '+$_.Exception.Message);$stage.refinement_stop_reason='restore_failed';$stopRefinement=$true}}
        }finally{
            $stage.consecutive_no_improvement=$noImprovement
            if($noImprovement -ge 2 -and -not $stage.refinement_stop_reason){$stage.refinement_stop_reason='no_progress'}
            $roundClock.Stop()
            if($stage.seconds -eq 0){$stage.seconds=$roundClock.Elapsed.TotalSeconds}
            $Candidate.stages=@($Candidate.stages)+@($stage)
            if(-not $preserveRecovery){foreach($file in $pending){foreach($temp in @($file.path,$file.backup)){if([IO.File]::Exists($temp)){try{[IO.File]::Delete($temp)}catch{}}}}}
        }
        if($stopRefinement -or $noImprovement -ge 2 -or (Test-AL2RefinementTargetsMet $Candidate $Spec)){break}
    }
    return $Candidate
}

