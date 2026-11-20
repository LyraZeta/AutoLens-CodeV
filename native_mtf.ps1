# Native CODE V diffraction-MTF objective planning only; no COM or file I/O.
# Load request.ps1 and metrics.ps1 before calling New-AL2NativeMtfPlan.
# Sources in C:\CODEV2026\help\optimization:
#   Opt_4_ErrorFunctions.05.04/.05.06/.05.15/.05.23,
#   Opt_5_Constraints.06.10, Opt_7_Output.08.06.

function Format-AL2NativeMtfNumber([double]$Value) {
    if([double]::IsNaN($Value) -or [double]::IsInfinity($Value)) { throw 'Native MTF input must be finite.' }
    return $Value.ToString('G15',[Globalization.CultureInfo]::InvariantCulture)
}

function New-AL2NativeMtfPlan {
    [CmdletBinding()]
    param(
        [Parameter(Mandatory=$true)]$Spec,
        [int]$Nrd=0,
        [int]$WavelengthIndex=0,
        [int[]]$FieldIndices=@(),
        [double]$FrequencyFraction=1.0,
        [double]$OpticalTargetMargin=0.02,
        [ValidateSet('NO','YES')][string]$DifferentialMode='NO',
        [double]$LegacyMtfPenaltyWeight=0.002
    )
    # This fragment belongs AFTER AUT;CAN;AUT, with no subsequent ERR CON,
    # WFR YES, XCN or YCN commands. It intentionally has no GO, variable
    # controls, focus changes, WTW mutation, acceptance decision, or MTF_1FLD UDC.
    $warnings=New-Object 'System.Collections.Generic.List[string]'
    $targets=New-Object 'System.Collections.Generic.List[object]'
    $lines=New-Object 'System.Collections.Generic.List[string]'
    $fields=Get-AL2Setting $Spec 'fields_deg' @(); $fields=@($fields)
    $waves=Get-AL2Setting $Spec 'wavelengths_nm' @(); $waves=@($waves)
    $originalWeights=Get-AL2Setting $Spec 'spectral_weights' @(); $originalWeights=@($originalWeights)
    if($fields.Count -lt 1) { throw 'Native MTF requires at least one configured field.' }
    if($waves.Count -lt 1 -or $originalWeights.Count -ne $waves.Count) { throw 'Native MTF requires wavelengths and matching spectral weights.' }
    if($WavelengthIndex -lt 0 -or $WavelengthIndex -gt $waves.Count) { throw 'Native MTF wavelength index must be 0 (polychromatic) or an existing 1-based wavelength index.' }
    if($Nrd -eq 0) { $Nrd=[int](Get-AL2Setting $Spec 'search_options.optimization_nrd' (Get-AL2Setting $Spec 'optimization_nrd' 24)) }
    if($Nrd -lt 8 -or $Nrd -gt 480) { throw 'Native MTF NRD must be between 8 and 480.' }
    if(-not (Test-AL2MFinite $FrequencyFraction) -or $FrequencyFraction -le 0 -or $FrequencyFraction -gt 1) { throw 'Native MTF frequency fraction must be greater than 0 and no greater than 1.' }
    if(-not (Test-AL2MFinite $OpticalTargetMargin) -or $OpticalTargetMargin -lt 0 -or $OpticalTargetMargin -gt 1) { throw 'Native MTF optical target margin must be between 0 and 1.' }
    if(-not (Test-AL2MFinite $LegacyMtfPenaltyWeight) -or $LegacyMtfPenaltyWeight -le 0) { throw 'Legacy MTF penalty weight must be positive.' }
    $frequency=Get-AL2Setting $Spec 'detector.nyquist_frequency_lp_per_mm'
    $target=Get-AL2Setting $Spec 'image_quality.system_mtf_at_nyquist_min'
    if(-not (Test-AL2MFinite $frequency) -or [double]$frequency -le 0) { throw 'Native MTF requires a positive detector Nyquist frequency in cycles/mm.' }
    if(-not (Test-AL2MFinite $target) -or [double]$target -le 0 -or [double]$target -gt 1) { throw 'Native MTF requires a positive MTF target no greater than 1.' }
    $acceptanceFrequency=[double]$frequency; $frequency=$acceptanceFrequency*$FrequencyFraction; $target=[double]$target
    $transition=($FrequencyFraction -lt 1.0)
    $DifferentialMode=$DifferentialMode.ToUpperInvariant()
    $includePixel=[bool](Get-AL2Setting $Spec 'image_quality.system_mtf_includes_pixel_response' $true)
    $scope=Get-AL2MFieldScope $fields (Get-AL2Setting $Spec 'image_quality.mtf_acceptance_field_scope') $Spec.detector ([double]$Spec.efl_mm)
    if($FieldIndices.Count -gt 0) {
        $selected=@($FieldIndices | Sort-Object -Unique)
        foreach($field in $selected) {
            if($field -lt 1 -or $field -gt $fields.Count) { throw 'Native MTF field index is outside configured fields.' }
            if($scope.indices -notcontains $field) { throw 'Native MTF explicit fields must stay within the requested acceptance scope.' }
        }
    } else { $selected=@($scope.indices) }
    if($selected.Count -lt 1) { throw 'Native MTF selected field scope is empty.' }
    if(-not $scope.known) { $warnings.Add($scope.context) }
    $phaseWeights=@($originalWeights)
    if($WavelengthIndex -gt 0) { $phaseWeights=@(); for($w=1;$w -le $waves.Count;$w++) { $phaseWeights+=,[double]([int]($w -eq $WavelengthIndex)) } }

    # Native TGM is an OPTICAL equality target. Convert the declared system
    # threshold using the same rectangular-pixel model used by measurement.
    # WTM amplitude is proportional to the derivative of the old normalized
    # system residual with respect to optical MTF. CODE V normalizes WTM.
    $components=@(); $residualDenominator=[Math]::Max(0.05,$target)
    foreach($azi in @(0,90)) {
        $factor=1.0; $pixelModel='excluded_from_acceptance'; $assumed=$false
        if($includePixel) {
            $pixel=Get-AL2MPixelResponse $Spec.detector $acceptanceFrequency $azi
            if(-not (Test-AL2MFinite $pixel.value) -or [double]$pixel.value -le 1e-12) { throw 'The declared pixel model cannot produce a positive MTF at the required frequency.' }
            $factor=[double]$pixel.value; $pixelModel=[string]$pixel.model; $assumed=[bool]$pixel.assumed
        }
        $opticalTarget=$target/$factor
        if($opticalTarget -gt 1.0) { throw 'The required system MTF exceeds the pixel response even for optical MTF=1.' }
        $optimizationTarget=$null
        if(-not $transition) { $optimizationTarget=[Math]::Min(1.0,$opticalTarget+$OpticalTargetMargin) }
        $name='RAD'; if($azi -eq 90) { $name='TAN' }
        $components+=,[pscustomobject]@{
            component=$name;azimuth_deg=$azi;pixel_factor=$factor;pixel_model=$pixelModel;pixel_model_assumed=$assumed
            acceptance_target=$target;optical_target=$opticalTarget;optimization_target=$optimizationTarget;wtm_input=$factor/$residualDenominator
        }
    }
    if(@($components | Where-Object{$_.pixel_model_assumed}).Count -gt 0) {
        $warnings.Add('Pixel MTF uses the assumed uniform full-pitch rectangular model because photosensitive dimensions are unspecified; system acceptance remains conditional.')
    }
    $warnings.Add('TGM is an equality objective: values above as well as below target contribute. The independent acceptance test remains a lower bound; short stages must retain the best measured candidate.')
    if($transition) { $warnings.Add('Reduced frequency is an optimization transition only. TGM is omitted to use the native diffraction-limit target; acceptance still uses the original Nyquist frequency and limits.') }
    elseif($OpticalTargetMargin -gt 0) { $warnings.Add('The full-frequency optical TGM includes an explicit optimization margin above the converted acceptance threshold, capped at 1; this does not change acceptance.') }
    $warnings.Add('Native MTF may use different integration sampling from independent MTF_1FLD; exported candidates still require the configured denser verification.')
    if($DifferentialMode -eq 'NO') {
        $warnings.Add('DIF NO uses finite differences rather than analytic wavefront derivatives, avoiding the analytic derivative-fit path that failed on the current relay seed. Nominal system-wavefront polynomial fitting still occurs and may warn or fail; finite differences may take longer.')
    } else {
        $warnings.Add('DIF YES uses analytic wavefront derivatives. Both nominal system-wavefront fitting and derivative-wavefront fitting must succeed; the current relay seed has previously failed the derivative fit. CODE V defaults to YES for speed, but the helper defaults to NO for this observed failure mode.')
    }
    $sumInputWeightSquared=0.0
    foreach($field in $selected) {
        foreach($component in $components) {
            $sumInputWeightSquared+=$component.wtm_input*$component.wtm_input
            $targets.Add([pscustomobject]@{
                field=[int]$field;field_deg=[double]$fields[$field-1];zoom=1;wavelength_index=$WavelengthIndex
                frequency_lp_per_mm=$frequency;acceptance_frequency_lp_per_mm=$acceptanceFrequency;component=$component.component;azimuth_deg=$component.azimuth_deg
                acceptance_quantity=$(if($includePixel){'system_mtf'}else{'optical_mtf'})
                acceptance_min=$target;acceptance_optical_min=$component.optical_target;optical_tgm=$component.optimization_target;wtm_input=$component.wtm_input
                pixel_factor_at_acceptance_frequency=$component.pixel_factor;pixel_model=$component.pixel_model;conditional_pixel_model=$component.pixel_model_assumed
                target_mode=$(if($transition){'native_default_diffraction_limit'}else{'required_optical_mtf_plus_margin'})
            })
        }
    }
    # Transparent INITIAL rescaling of the previous soft-constraint weights.
    # Previous ERR CON: 1e6*w^2*residual^2, as in the general PTC documentation.
    # Native FRE: measured contribution is w^2*residual^2, WITHOUT 1e6.
    # All 18 DY rows in the evidence log sum to its AUT.ERF CON using this rule.
    # Native FRE also normalizes the WTM amplitudes. Cancel the old common
    # 1e6 factor between the previous image/constraint merits, then match the
    # native unscaled constraint amplitudes: multiplier=1/(legacyW*sqrt(sumA2)).
    # The earlier additional factor 1/1000 was disproved by the native log.
    # This preserves an initial relative balance below target, not equivalence
    # above target or a guarantee that a hard geometric bound is satisfied.
    $scale=1.0/($LegacyMtfPenaltyWeight*[Math]::Sqrt($sumInputWeightSquared))
    foreach($line in @('ERR CDV','WFR NO')) { $lines.Add($line) }
    $qualifiers=@(); $contiguous=$true
    for($i=1;$i -lt $selected.Count;$i++) { if($selected[$i] -ne $selected[$i-1]+1) { $contiguous=$false } }
    if($selected.Count -gt 1 -and $contiguous) { $qualifiers+=,('F'+$selected[0]+'..'+$selected[-1]) }
    else { foreach($field in $selected) { $qualifiers+=,('F'+$field) } }
    $freqText=Format-AL2NativeMtfNumber $frequency
    $tgmText=''; if(-not $transition) { $tgmText=($components | ForEach-Object { Format-AL2NativeMtfNumber $_.optimization_target }) -join ' ' }
    $wtmText=($components | ForEach-Object { Format-AL2NativeMtfNumber $_.wtm_input }) -join ' '
    foreach($qualifier in $qualifiers) {
        $lines.Add('FRE '+$qualifier+' Z1 '+$freqText+' '+$freqText)
        $lines.Add('AZI '+$qualifier+' Z1 RAD TAN')
        if(-not $transition) { $lines.Add('TGM '+$qualifier+' Z1 '+$tgmText) }
        $lines.Add('WTM '+$qualifier+' Z1 '+$wtmText)
    }
    # The manual makes FRE the enable command for other MTF controls. Emit
    # global controls only after FRE has selected the native MTF objective.
    foreach($line in @(('DIF '+$DifferentialMode),'WTP 0',('NRD '+$Nrd))) { $lines.Add($line) }
    return [pscustomobject]@{
        Lines=$lines.ToArray();Targets=$targets.ToArray();Warnings=$warnings.ToArray()
        Nrd=$Nrd;FieldIndices=@($selected);FieldScopeKnown=[bool]$scope.known
        FrequencyFraction=$FrequencyFraction;OptimizationFrequency=$frequency;AcceptanceFrequency=$acceptanceFrequency
        OpticalTargetMargin=$OpticalTargetMargin;TransitionObjective=$transition
        DifferentialMode=$DifferentialMode;AnalyticDifferentials=($DifferentialMode -eq 'YES')
        WavelengthIndex=$WavelengthIndex;PhaseSpectralWeights=@($phaseWeights);RestoreSpectralWeights=@($originalWeights)
        ConstraintPenaltyScale=$scale
        Scales=[pscustomobject]@{
            formula='1/(legacy_mtf_ptc_weight*sqrt(sum((pixel_factor/max(0.05,system_target))^2)))'
            legacy_mtf_ptc_weight=$LegacyMtfPenaltyWeight;sum_input_wtm_squared=$sumInputWeightSquared
            previous_err_con_constraint_coefficient_scale=1000000.0;native_fre_constraint_coefficient_scale=1.0
            soft_ptc_multiplier=$scale;legacy_ptc_0_002_scaled=(0.002*$scale);legacy_ptc_0_001_scaled=(0.001*$scale)
            semantics='Initial relative weighting only. Native FRE PTC scale is based on the 18-row real CODE V contribution regression, not a universal 1e6 assumption. Hard constraints and independent acceptance thresholds do not change; inspect ABERR F and CONST F.'
            evidence='native_mtf_weight_evidence.json'
        }
        Preconditions=@(
            'Start from AUT;CAN;AUT so old FRE/constraints are cleared; emit this fragment inside the new AUT option.'
            'Use one common nominal image surface; no field-specific best-focus or TFO commands.'
            'Caller owns phase WTW setup and must restore the original full spectrum in finally before measurement.'
            'Do not append ERR CON, WFR YES, XCN, YCN, or the old zero-target spot and MTF_1FLD soft objectives; retain the explicitly selected DIF mode.'
            'Keep hard geometry, EFL and requested quality bounds; scale soft PTC amplitudes explicitly.'
        )
        Sources=@(
            'CODE V 2026 help/optimization/Opt_1_Intro.02.12.html'
            'CODE V 2026 help/optimization/Opt_4_ErrorFunctions.05.15.html'
            'CODE V 2026 help/optimization/Opt_4_ErrorFunctions.05.23.html'
            'CODE V 2026 help/optimization/Opt_5_Constraints.06.10.html'
            'CODE V 2026 help/optimization/Opt_7_Output.08.06.html'
            'C:\Document\Indescribable\AutoLens\.runtime\v3_work\balance_pilot_20261112_155428\full_mtf_soft_distortion\native.log'
            'native_mtf_weight_evidence.json: all 18 printed DY contributions and their sum'
        )
    }
}
