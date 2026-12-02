# AutoLens 0.2 - read-only, deliberately restricted CODE V starting-point catalog.
# Compatible with Windows PowerShell 5.1. Dot-source this file; it performs no I/O
# until a function is called. No COM calls and no source prescription execution.

function Get-AutoLensProperty {
    param($Object, [string]$Name, $Default = $null)
    if ($null -ne $Object -and $null -ne $Object.PSObject.Properties[$Name]) {
        return $Object.PSObject.Properties[$Name].Value
    }
    return $Default
}

function ConvertTo-AutoLensNumber {
    param([string]$Text)
    if ($Text -notmatch '^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$') {
        throw "NON_LITERAL_NUMBER: '$Text' is not a finite numeric literal."
    }
    $number = 0.0
    $ok = [double]::TryParse($Text, [Globalization.NumberStyles]::Float,
        [Globalization.CultureInfo]::InvariantCulture, [ref]$number)
    if (-not $ok -or [double]::IsInfinity($number) -or [double]::IsNaN($number)) {
        throw "NON_LITERAL_NUMBER: '$Text' is not a finite numeric literal."
    }
    return $number
}

function Split-AutoLensStatements {
    param([string]$Text)
    $items = New-Object 'System.Collections.Generic.List[string]'
    foreach ($line in ($Text.Replace("`r`n", "`n").Replace("`r", "`n") -split "`n")) {
        $buf = New-Object Text.StringBuilder
        $quote = [char]0
        for ($i = 0; $i -lt $line.Length; $i++) {
            $ch = $line[$i]
            if ($quote -ne [char]0) {
                [void]$buf.Append($ch)
                if ($ch -eq $quote) { $quote = [char]0 }
                continue
            }
            if ($ch -eq [char]39 -or $ch -eq [char]34) {
                $quote = $ch; [void]$buf.Append($ch); continue
            }
            if ($ch -eq '!') { break }
            if ($ch -eq ';') {
                $statement = $buf.ToString().Trim()
                if ($statement.Length -gt 0) { $items.Add($statement) }
                [void]$buf.Clear(); continue
            }
            [void]$buf.Append($ch)
        }
        if ($quote -ne [char]0) { throw 'UNTERMINATED_QUOTE: Multiline/unterminated strings are unsupported.' }
        $statement = $buf.ToString().Trim()
        if ($statement.Length -gt 0) { $items.Add($statement) }
    }
    return ,$items.ToArray()
}

function Split-AutoLensTokens {
    param([string]$Statement)
    $tokens = New-Object 'System.Collections.Generic.List[string]'
    $buf = New-Object Text.StringBuilder
    $quote = [char]0
    $inToken = $false
    $closedQuote = $false
    foreach ($ch in $Statement.ToCharArray()) {
        if ($quote -ne [char]0) {
            if ($ch -eq $quote) { $quote = [char]0; $closedQuote = $true } else { [void]$buf.Append($ch) }
            continue
        }
        if ($closedQuote -and -not [char]::IsWhiteSpace($ch)) { throw 'UNSUPPORTED_TOKEN: A closing quote must be followed by whitespace or the end of the statement.' }
        if ($ch -eq [char]39 -or $ch -eq [char]34) {
            if ($inToken) { throw 'UNSUPPORTED_TOKEN: Quotes must delimit a complete token.' }
            $quote = $ch; $inToken = $true; continue
        }
        if ([char]::IsWhiteSpace($ch)) {
            if ($inToken) { $tokens.Add($buf.ToString()); [void]$buf.Clear(); $inToken = $false }
            $closedQuote = $false
            continue
        }
        $inToken = $true; [void]$buf.Append($ch)
    }
    if ($quote -ne [char]0) { throw 'UNTERMINATED_QUOTE: Unsupported string.' }
    if ($inToken) { $tokens.Add($buf.ToString()) }
    return ,$tokens.ToArray()
}

function Get-AutoLensBand {
    param([double[]]$WavelengthsNm)
    $minimum = ($WavelengthsNm | Measure-Object -Minimum).Minimum
    $maximum = ($WavelengthsNm | Measure-Object -Maximum).Maximum
    if ($minimum -ge 380.0 -and $maximum -le 780.0) { return 'VIS' }
    if ($minimum -ge 780.0) { return 'IR' }
    if ($maximum -lt 380.0) { return 'UV' }
    return 'MIXED'
}

function Get-AutoLensPreScore {
    param($SeedFNumber, $SeedHalfFieldDeg, [int]$Elements, $Spec)
    $score = 0.02 * $Elements
    $plan=Get-AutoLensProperty $Spec 'architecture_plan' $null
    if($null -ne $plan -and $plan.supported){
        # Search priority only: an already valid low-element-count native design
        # remains eligible for independent measurement and acceptance.
        $score+=0.75*[Math]::Max(0,[int]$plan.min_elements-$Elements)
    }
    if ($null -ne $SeedFNumber -and [double]$SeedFNumber -gt 0) {
        $score += [math]::Abs([math]::Log([double]$SeedFNumber / [double]$Spec.f_number))
    } else { $score += 1.5 }
    if ($null -ne $SeedHalfFieldDeg) {
        $targetField = [double]$Spec.half_field_deg
        $score += [math]::Abs([double]$SeedHalfFieldDeg - $targetField) / [math]::Max(5.0, $targetField)
        if ([double]$SeedHalfFieldDeg -lt $targetField) { $score += 0.5 }
    } else { $score += 1.5 }
    return [math]::Round($score, 8)
}

function Test-AutoLensStaticPrescription {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$Text,
          [Parameter(Mandatory=$true)]$Spec)
    $warnings = New-Object 'System.Collections.Generic.List[string]'
    try {
        if ($Text.Length -gt 524288) { throw 'PRESCRIPTION_TOO_LARGE: Restricted static reader limit exceeded.' }
        if ($Text -match '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F\u0085\u2028\u2029]') { throw 'UNSUPPORTED_CONTROL_CHARACTER: Only ordinary text, tab and CR/LF line endings are supported.' }
        $statements = Split-AutoLensStatements $Text
        if ($statements.Count -lt 8) { throw 'INCOMPLETE_PRESCRIPTION: Too few static statements.' }
        $title = ''; $dim = ''; $fno = $null; $epd = $null
        $wl = @(); $xan = @(); $yan = @(); $wtw = @(); $ref = $null
        $surfaceCount = 0; $elements = 0; $seenObject = $false; $seenImage = $false
        $seenRdm = $false; $seenLen = $false; $seenGo = $false
        $seenTrailerGo = $false; $removedTrailerCount = 0
        $stopCount = 0; $lastMedium = 'AIR'; $aspheric = $false; $activeAsphere = $false
        $materials = New-Object 'System.Collections.Generic.List[string]'
        $glassSurfaces = New-Object 'System.Collections.Generic.List[int]'
        $normalized = New-Object 'System.Collections.Generic.List[string]'
        $seenUnique = @{}
        foreach ($statement in $statements) {
            $tokens = Split-AutoLensTokens $statement
            if ($tokens.Count -eq 0) { continue }
            if ($statement -notmatch '^[A-Za-z][A-Za-z0-9_]*(?:\s|$)') { throw 'UNSUPPORTED_COMMAND_TOKEN: Command names must be unquoted literal words.' }
            $command = $tokens[0].ToUpperInvariant()
            if ($command -eq 'LENS') { $command = 'LEN' } # observed native long form
            $arguments = @()
            if ($tokens.Count -gt 1) { $arguments = @($tokens[1..($tokens.Count - 1)]) }
            $normalizedStatement = [string]$statement
            $dropStatement = $false
            if ($seenGo) {
                if ($seenTrailerGo) { throw 'COMMAND_AFTER_FINAL_GO: No statements are accepted after the final WRL metadata GO.' }
                if ($command -notin @('CLS','DER','GO')) { throw "COMMAND_AFTER_GO: '$command' is not recognized inert WRL trailer metadata." }
                if ($statement.IndexOf([char]34) -ge 0 -or $statement.IndexOf([char]39) -ge 0) { throw 'QUOTED_TRAILER_TOKEN: WRL trailer metadata must use unquoted literal keywords and numbers.' }
                # Validate every trailer statement below, then discard it. Never
                # truncate at GO and accidentally ignore a following macro command.
                $dropStatement = $true; $removedTrailerCount++
                if ($command -eq 'GO') { $seenTrailerGo = $true }
            }
            if ($command -match '^(AUT|IN|RUN|OUT|RES|SAV|CAN|EXI|SYS|GLO|MAC|RAY|ZOO|ZOM|NSO|REFL|DOE|DIF|HOR|GRAT|GRIN|GRA|TIL|DEC|DAR|XDE|YDE|ZDE|ADI|BDE|CDE)$') {
                throw "UNSUPPORTED_COMMAND: '$command' is not part of the supported static coaxial lens format."
            }
            if (-not $seenRdm -and $command -ne 'RDM') { throw 'MISSING_RESET: Prescription must begin with RDM;LEN.' }
            if ($seenRdm -and -not $seenLen -and $command -ne 'LEN') { throw 'MISSING_LEN: RDM must be immediately followed by LEN.' }
            if ($command -in @('TITLE','TIT','DIM','WL','REF','WTW','XAN','YAN','FNO','EPD','SO','SI')) {
                if ($seenUnique.ContainsKey($command)) { throw "REPEATED_SETTING: Repeated '$command' is unsupported." }
                $seenUnique[$command] = $true
            }
            switch ($command) {
                'RDM' {
                    if ($seenRdm -or $arguments.Count -ne 0) { throw 'INVALID_RESET: RDM must appear once without arguments.' }
                    $seenRdm = $true
                }
                'LEN' {
                    if ($seenLen -or $arguments.Count -gt 1) { throw 'INVALID_LEN: One static LEN header is required.' }
                    if ($arguments.Count -eq 1 -and $arguments[0] -notmatch '^VERSION:') { throw 'INVALID_LEN: Only the known VERSION header is supported.' }
                    $seenLen = $true
                }
                { $_ -in @('TITLE','TIT','INI') } {
                    if ($arguments.Count -ne 1) { throw "INVALID_TEXT: '$command' requires one quoted/static text token." }
                    if ($command -ne 'INI') { $title = [string]$arguments[0] }
                }
                'DIM' {
                    if ($arguments.Count -ne 1 -or $arguments[0].ToUpperInvariant() -ne 'M') { throw 'UNSUPPORTED_UNITS: Only explicit DIM M (millimetres) is supported.' }
                    $dim = 'M'
                }
                { $_ -in @('PRE','TEM','ATP','TMS','PRS') } {
                    # These observed global forms contain one data value. Surface,
                    # zoom, expression and path syntax is intentionally not inferred.
                    if ($arguments.Count -ne 1 -or $statement.IndexOf([char]34) -ge 0 -or $statement.IndexOf([char]39) -ge 0) { throw "UNSUPPORTED_ENVIRONMENT_SETTING: '$command' requires one unquoted static value." }
                    $argument = [string]$arguments[0]
                    if ($command -eq 'ATP') {
                        if ($argument.ToUpperInvariant() -notin @('Y','N')) { throw 'INVALID_ATP: Only ATP Y or ATP N is accepted.' }
                        $normalizedStatement = 'ATP ' + $argument.ToUpperInvariant()
                    } elseif (($command -eq 'TMS' -and $argument.ToUpperInvariant() -eq 'TEM') -or ($command -eq 'PRS' -and $argument.ToUpperInvariant() -eq 'PRE')) {
                        $normalizedStatement = $command + ' ' + $argument.ToUpperInvariant()
                    } else {
                        $value = ConvertTo-AutoLensNumber $argument
                        $normalizedStatement = $command + ' ' + $value.ToString('G17', [Globalization.CultureInfo]::InvariantCulture)
                    }
                }
                'SLB' {
                    if (-not $seenObject -or $arguments.Count -ne 1) { throw 'INVALID_SURFACE_LABEL: SLB requires one static text token on the current object, lens or image surface.' }
                    $label = [string]$arguments[0]
                    $rawLabel = $statement.Substring($tokens[0].Length).Trim()
                    $quotedLabel = ($rawLabel.StartsWith('"') -and $rawLabel.EndsWith('"')) -or ($rawLabel.StartsWith("'") -and $rawLabel.EndsWith("'"))
                    if ($label.Length -gt 255 -or $label -match '[\x00-\x1F\x7F;!^@$`]' -or (-not $quotedLabel -and $label -notmatch '^[\p{L}\p{N}_.+-]+$')) { throw 'INVALID_SURFACE_LABEL: Unsupported label controls, macro markers or nonliteral text.' }
                    if (-not $label.Contains('"')) { $normalizedStatement = 'SLB "' + $label + '"' }
                    elseif (-not $label.Contains("'")) { $normalizedStatement = "SLB '" + $label + "'" }
                    else { throw 'INVALID_SURFACE_LABEL: A label containing both quote delimiters is unsupported.' }
                }
                { $_ -in @('FNO','EPD') } {
                    if ($arguments.Count -ne 1) { throw 'INVALID_APERTURE: One literal aperture value is required.' }
                    $value = ConvertTo-AutoLensNumber $arguments[0]
                    if ($value -le 0) { throw 'INVALID_APERTURE: Aperture must be positive.' }
                    if ($command -eq 'FNO') { $fno = $value } else { $epd = $value }
                }
                { $_ -in @('WL','WTW','XAN','YAN','VUX','VLX','VUY','VLY','WTF','DOR') } {
                    if ($arguments.Count -eq 0 -or $arguments.Count -gt 41) { throw "INVALID_LIST: '$command' requires a finite complete numeric list." }
                    $values = @($arguments | ForEach-Object { ConvertTo-AutoLensNumber $_ })
                    switch ($command) {
                        'WL' { if (@($values | Where-Object { $_ -le 0 }).Count -gt 0) { throw 'INVALID_WAVELENGTH: Wavelengths must be positive.' }; $wl = $values }
                        'WTW' { if (@($values | Where-Object { $_ -lt 0 }).Count -gt 0) { throw 'INVALID_WEIGHTS: Negative wavelength weights.' }; $wtw = $values }
                        'XAN' { $xan = $values }
                        'YAN' { $yan = $values }
                        'DOR' { if ($values.Count -notin @(2,3)) { throw 'INVALID_DOR: Only two or three literal drawing ratios are supported.' } }
                        default {
                            if ($command -in @('VUX','VLX','VUY','VLY')) {
                                if (@($values | Where-Object { [math]::Abs($_) -gt 0.000001 }).Count -gt 0) {
                                    if (-not $warnings.Contains('SOURCE_VIGNETTING: Original prescription contains nonzero pupil vignetting; reset and verify at target specification.')) {
                                        $warnings.Add('SOURCE_VIGNETTING: Original prescription contains nonzero pupil vignetting; reset and verify at target specification.')
                                    }
                                }
                            }
                        }
                    }
                }
                'REF' {
                    if ($arguments.Count -ne 1 -or $arguments[0] -notmatch '^\d+$') { throw 'INVALID_REFERENCE: REF requires a single wavelength number.' }
                    $ref = [int]$arguments[0]
                }
                'CA' { if ($arguments.Count -ne 0) { throw 'UNSUPPORTED_APERTURE: Only standalone CA is supported.' } }
                'SO' {
                    if ($seenObject -or $surfaceCount -gt 0 -or $arguments.Count -lt 2 -or $arguments.Count -gt 3) { throw 'UNSUPPORTED_OBJECT: Expected one SO radius distance [AIR|AIRATP] before real surfaces.' }
                    # Native ATP Y exports name the atmospheric object medium explicitly.
                    # Accept only these literal air tokens; preserve their original spelling.
                    if ($arguments.Count -eq 3 -and ($arguments[2].ToUpperInvariant() -notin @('AIR','AIRATP') -or $statement -notmatch '\s(?:AIR|AIRATP)$')) { throw 'UNSUPPORTED_OBJECT_MEDIUM: Only a literal AIR or AIRATP object medium is supported.' }
                    $radius = ConvertTo-AutoLensNumber $arguments[0]
                    $distance = ConvertTo-AutoLensNumber $arguments[1]
                    if ($radius -ne 0 -or $distance -lt 1.0e9) { throw 'FINITE_OBJECT: Only a plane object at infinity is supported.' }
                    $seenObject = $true
                }
                'S' {
                    if (-not $seenObject -or $seenImage -or $arguments.Count -lt 2 -or $arguments.Count -gt 3) { throw 'UNSUPPORTED_SURFACE: Expected S radius thickness [glass].' }
                    $radius = ConvertTo-AutoLensNumber $arguments[0]
                    $thickness = ConvertTo-AutoLensNumber $arguments[1]
                    if ($thickness -lt 0) { throw 'NEGATIVE_GAP: Negative glass/air thickness is unsupported.' }
                    $surfaceCount++; $activeAsphere = $false; $lastMedium = 'AIR'
                    if ($arguments.Count -eq 3) {
                        $medium = [string]$arguments[2]
                        if ($medium.ToUpperInvariant() -in @('REFL','MIRROR','GRIN','GRADIENT')) { throw 'UNSUPPORTED_MEDIUM: Reflective or gradient-index medium.' }
                        # AIRATP is CODE V's atmospheric air, not a glass element. Keep the
                        # saved token in PrescriptionText so ATP/TEM/PRE semantics survive.
                        if ($medium.ToUpperInvariant() -eq 'AIRATP' -and $statement -notmatch '\sAIRATP$') { throw 'AMBIGUOUS_MEDIUM: AIRATP must be an unquoted literal medium token.' }
                        if ($medium.ToUpperInvariant() -notin @('AIR','AIRATP')) {
                            if ($medium -notmatch '^[A-Za-z0-9_+.-]+$') { throw 'AMBIGUOUS_MEDIUM: Glass expression or name syntax is unsupported.' }
                            $isModel = $medium -match '^[+-]?(?:\d+(?:\.\d*)?|\.\d+)(?:[eE][+-]?\d+)?$'
                            if ($isModel) {
                                $glassNumber = ConvertTo-AutoLensNumber $medium
                                if ($glassNumber -lt 100000 -or $glassNumber -ge 1000000) { throw 'AMBIGUOUS_MEDIUM: Numeric glass is not a recognized six-digit nd/Vd model glass.' }
                                if (-not $warnings.Contains('MODEL_GLASS: Numeric nd/Vd model glasses are not verified purchasable materials; material substitution and band/dispersion verification remain necessary.')) {
                                    $warnings.Add('MODEL_GLASS: Numeric nd/Vd model glasses are not verified purchasable materials; material substitution and band/dispersion verification remain necessary.')
                                }
                            }
                            if ($thickness -le 0) { throw 'INVALID_GLASS_THICKNESS: Glass segment thickness must be positive.' }
                            $elements++; $materials.Add($medium); $glassSurfaces.Add($surfaceCount); $lastMedium = $medium
                        }
                    }
                }
                'SI' {
                    if (-not $seenObject -or $seenImage -or $surfaceCount -lt 2 -or $arguments.Count -ne 2) { throw 'UNSUPPORTED_IMAGE: Expected one plane image in air.' }
                    $imageRadius = ConvertTo-AutoLensNumber $arguments[0]
                    $imageTail = ConvertTo-AutoLensNumber $arguments[1]
                    if ($imageRadius -ne 0 -or $lastMedium -ne 'AIR') { throw 'UNSUPPORTED_IMAGE: Only a flat image in air is supported.' }
                    $seenImage = $true
                }
                'STO' {
                    if ($arguments.Count -ne 0 -or $surfaceCount -eq 0 -or $seenImage) { throw 'INVALID_STOP: Only a stop marker on the current real surface is supported.' }
                    $stopCount++
                }
                'PIM' {
                    if ($arguments.Count -ne 0 -or $surfaceCount -eq 0 -or $seenImage) { throw 'INVALID_PIM: Unsupported paraxial image solve.' }
                }
                'CIR' {
                    if ($arguments.Count -ne 1 -or $surfaceCount -eq 0 -or $seenImage) { throw 'UNSUPPORTED_APERTURE: Only a single circular aperture on a real surface is supported.' }
                    if ((ConvertTo-AutoLensNumber $arguments[0]) -le 0) { throw 'INVALID_APERTURE: Circular aperture must be positive.' }
                }
                'ASP' {
                    if ($arguments.Count -ne 0 -or $surfaceCount -eq 0 -or $seenImage) { throw 'UNSUPPORTED_ASPHERE: Only a standard rotational asphere is supported.' }
                    $aspheric = $true; $activeAsphere = $true
                }
                { $_ -in @('K','A','B','C','D','E','F','G','H','J','IC','CUF') } {
                    if (-not $activeAsphere -or $seenImage -or $arguments.Count -ne 1) { throw 'UNSUPPORTED_ASPHERE: Only scalar asphere coefficients on the current ASP surface are supported.' }
                    $unused = ConvertTo-AutoLensNumber $arguments[0]
                }
                { $_ -in @('THC','CCY') } {
                    if ($arguments.Count -ne 1 -or $arguments[0] -ne '0' -or $surfaceCount -eq 0) { throw 'UNSUPPORTED_PARAMETER_CODE: Only the saved scalar THC 0 / CCY 0 forms are supported.' }
                }
                'DER' {
                    # Native WRL stores finite-increment optimizer state here. This
                    # exact literal form does not start AUT or change optical geometry.
                    if (-not $seenImage -or $arguments.Count -ne 3 -or $arguments[0].ToUpperInvariant() -ne 'VAL' -or $arguments[1] -notmatch '^I([1-9][0-9]?)$') {
                        throw 'UNSUPPORTED_DERIVATIVE_STATE: Only DER VAL I1..I64 literal-value after SI is supported.'
                    }
                    $derivativeIndex = [int]$arguments[1].Substring(1)
                    if ($derivativeIndex -gt 64) { throw 'UNSUPPORTED_DERIVATIVE_STATE: Derivative-state index exceeds the supported range.' }
                    $unused = ConvertTo-AutoLensNumber $arguments[2]
                }
                'CLS' {
                    if (-not $seenGo -or $arguments.Count -ne 4 -or (($arguments -join ' ').ToUpperInvariant()) -ne 'WVL FOR GRE RED') { throw 'UNSUPPORTED_COLOR_METADATA: Only the observed post-GO CLS WVL FOR GRE RED form is accepted.' }
                }
                'UID' {
                    # CODE V 2026's native per-surface identity, no macro expressions.
                    if (-not $seenImage -or $arguments.Count -ne 2 -or $arguments[0] -notmatch '^S[0-9]+$' -or $arguments[1] -notmatch '^[0-9A-Fa-f]{8}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{4}-[0-9A-Fa-f]{12}$') {
                        throw 'UNSUPPORTED_SURFACE_ID: UID requires S<number> and one standard UUID after SI.'
                    }
                    $identitySurface = [int]$arguments[0].Substring(1)
                    if ($identitySurface -gt ($surfaceCount + 1)) { throw 'UNSUPPORTED_SURFACE_ID: UID refers to an out-of-range surface.' }
                }
                'GO' {
                    if ($arguments.Count -ne 0 -or -not $seenImage) { throw 'INCOMPLETE_PRESCRIPTION: GO must finish the lens after SI.' }
                    $seenGo = $true
                }
                default { throw "UNSUPPORTED_COMMAND: '$command' is outside the restricted static prescription allowlist." }
            }
            if (-not $dropStatement) { $normalized.Add($normalizedStatement) }
        }
        if ($removedTrailerCount -gt 0) { $warnings.Add('WRL_TRAILER_REMOVED: Validated literal drawing/derivative metadata after the lens-data GO was removed from the executable prescription.') }
        if (-not $seenGo -or -not $seenObject -or -not $seenImage -or $dim -ne 'M') { throw 'INCOMPLETE_PRESCRIPTION: RDM/LEN, DIM M, SO, SI and final GO are required.' }
        if ($elements -lt 1 -or $stopCount -ne 1) { throw 'INVALID_STRUCTURE: At least one glass element and exactly one stop are required.' }
        if ($null -eq $fno -and $null -eq $epd) { throw 'UNKNOWN_APERTURE: Neither FNO nor EPD is defined.' }
        if ($null -ne $fno -and $null -ne $epd) { throw 'AMBIGUOUS_APERTURE: Simultaneous FNO and EPD settings are unsupported.' }
        if ($wl.Count -eq 0 -or $xan.Count -eq 0 -or $yan.Count -ne $xan.Count) { throw 'UNKNOWN_FIELDS: Explicit WL and matching whole-field XAN/YAN lists are required.' }
        if ($wtw.Count -gt 0 -and ($wtw.Count -ne $wl.Count -or ($wtw | Measure-Object -Sum).Sum -le 0)) { throw 'INVALID_WEIGHTS: Wavelength weights must match WL and have positive sum.' }
        if ($null -ne $ref -and ($ref -lt 1 -or $ref -gt $wl.Count)) { throw 'INVALID_REFERENCE: REF is outside the source wavelength list.' }
        $maxElements = [int](Get-AutoLensProperty $Spec 'max_elements' 99)
        $minElements = [int](Get-AutoLensProperty $Spec 'min_elements' 1)
        if ($elements -lt $minElements) { throw "TOO_FEW_ELEMENTS: Parsed glass segments $elements are below min_elements $minElements." }
        if ($elements -gt $maxElements) { throw "TOO_MANY_ELEMENTS: Parsed glass segments $elements exceed max_elements $maxElements." }
        if ($aspheric -and -not [bool](Get-AutoLensProperty $Spec 'allow_aspheres' $true)) { throw 'ASPHERES_NOT_ALLOWED: Candidate contains ASP surfaces.' }
        $targetWaves = @($Spec.wavelengths_nm | ForEach-Object { [double]$_ })
        $minWave = [double](($wl | Measure-Object -Minimum).Minimum)
        $maxWave = [double](($wl | Measure-Object -Maximum).Maximum)
        foreach ($wave in $targetWaves) {
            if ($minWave -eq $maxWave) {
                if ($targetWaves.Count -ne 1 -or [math]::Abs($wave - $minWave) -gt [math]::Max(0.000001, 0.000000001 * $minWave)) { throw 'MONOCHROMATIC_SOURCE: A single-wavelength source permits only that same single target wavelength.' }
            } elseif ($wave -lt $minWave * 0.995 -or $wave -gt $maxWave * 1.005) {
                throw "SOURCE_BAND_MISMATCH: Requested wavelength $wave nm lies outside the source design interval $minWave..$maxWave nm (+/-0.5%)."
            }
        }
        $halfField = 0.0
        for ($i = 0; $i -lt $xan.Count; $i++) {
            $angle = [math]::Sqrt($xan[$i] * $xan[$i] + $yan[$i] * $yan[$i])
            if ($angle -gt $halfField) { $halfField = $angle }
        }
        return [pscustomobject]@{
            Valid = $true; ReasonCode = ''; Reason = ''; Title = [string]$title
            SeedFNumber = $fno; SeedEntrancePupilDiameterMm = $epd
            SeedHalfFieldDeg = $halfField; SeedWavelengthsNm = @($wl)
            Elements = $elements; Surfaces = $surfaceCount; Materials = @($materials.ToArray())
            GlassSurfaceIndices = @($glassSurfaces.ToArray()); IsAspheric = $aspheric
            Warnings = @($warnings.ToArray()); PrescriptionText = [string]($normalized.ToArray() -join "`r`n")
        }
    } catch {
        $message = [string]$_.Exception.Message
        $reasonCode = 'STATIC_PARSE_ERROR'
        if ($message -match '^([A-Z_]+):') { $reasonCode = $Matches[1] }
        return [pscustomobject]@{ Valid = $false; ReasonCode = $reasonCode; Reason = $message; Warnings = @($warnings.ToArray()) }
    }
}

function New-AutoLensExclusion {
    param([string]$Id, [string]$SourcePath, [string]$ReasonCode, [string]$Reason)
    return [pscustomobject]@{ Id = $Id; SourcePath = $SourcePath; ReasonCode = $ReasonCode; Reason = $Reason }
}

function Get-AutoLensCatalog {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)][string]$CodeVHome,
          [string[]]$SeedDirs = @(),
          [Parameter(Mandatory=$true)]$Spec)
    # All path traversal is one level only, within these explicitly supplied roots.
    foreach ($required in @('efl_mm','f_number','half_field_deg','wavelengths_nm')) {
        if ($null -eq $Spec.PSObject.Properties[$required]) { throw "Missing required specification: $required" }
    }
    if ([double]$Spec.efl_mm -le 0 -or [double]$Spec.f_number -le 0 -or [double]$Spec.half_field_deg -lt 0) { throw 'Invalid focal length, F-number or half field.' }
    $targetWaves = @($Spec.wavelengths_nm | ForEach-Object { ConvertTo-AutoLensNumber ([string]$_) })
    if ($targetWaves.Count -eq 0 -or @($targetWaves | Where-Object { $_ -le 0 }).Count -gt 0) { throw 'Positive target wavelengths are required.' }
    $targetBand = Get-AutoLensBand $targetWaves
    $lensRoot = [IO.Path]::Combine([IO.Path]::GetFullPath($CodeVHome), 'lens')
    $entries = New-Object 'System.Collections.Generic.List[object]'
    $excluded = New-Object 'System.Collections.Generic.List[object]'
    $metadata = New-Object 'System.Collections.Generic.List[object]'
    $maxElements = [int](Get-AutoLensProperty $Spec 'max_elements' 99)
    $minElements = [int](Get-AutoLensProperty $Spec 'min_elements' 1)
    $runLimit = [int](Get-AutoLensProperty $Spec 'max_candidates' 12)
    $poolSize = [int](Get-AutoLensProperty $Spec 'catalog_pool_size' ([math]::Max(120, $runLimit * 10)))
    $poolSize = [math]::Min(600, [math]::Max(1, $poolSize))
    $counts = [ordered]@{ CatalogRecords = 0; PatentRecords = 0; ExampleFiles = 0; MetadataEligible = 0; PrescriptionChecked = 0; Accepted = 0; Excluded = 0; NotInspected = 0; PatentPoolLimit = $poolSize }
    $patentPath = [IO.Path]::Combine($lensRoot, 'patent.dat')
    if (Test-Path -LiteralPath $patentPath -PathType Leaf) {
        $rows = @(Import-Csv -LiteralPath $patentPath -Delimiter "`t")
        foreach ($row in $rows) {
            $id = [string]$row.File; $counts.PatentRecords++
            try {
                if ($id -notmatch '^or\d{5}$') { throw 'INVALID_RECORD_ID: Unsupported patent record identifier.' }
                $band = ([string]$row.Spe).Trim().ToUpperInvariant()
                $bandCompatible = ($targetBand -eq 'VIS' -and $band -eq 'VIS') -or
                    ($targetBand -eq 'IR' -and $band -in @('IR','NIR','MIR','FIR','SWIR','MWIR','LWIR')) -or
                    ($targetBand -eq 'UV' -and $band -eq 'UV')
                if (-not $bandCompatible) { throw "METADATA_BAND_MISMATCH: Source band '$band' does not match target band '$targetBand'." }
                if ([string]$row.OBJ -ne 'INF' -or [string]$row.IMG -ne 'FIN') { throw 'UNSUPPORTED_CONJUGATES: Only INF object / FIN image records are supported.' }
                $zoom = ConvertTo-AutoLensNumber ([string]$row.ZoomR)
                if ([math]::Abs($zoom - 1.0) -gt 0.000001) { throw 'ZOOM_NOT_SUPPORTED: Zoom ratio is not one.' }
                $elementCount = [int](ConvertTo-AutoLensNumber ([string]$row.'#_El'))
                if ($elementCount -lt [math]::Max(1,$minElements) -or $elementCount -gt $maxElements) { throw 'ELEMENT_LIMIT: Metadata element count is outside the requested min/max range.' }
                $seedFno = ConvertTo-AutoLensNumber ([string]$row.'F/num')
                $seedField = ConvertTo-AutoLensNumber ([string]$row.FOV)
                if ($seedFno -le 0 -or $seedField -lt 0) { throw 'INVALID_METADATA: F-number/half-field metadata is invalid.' }
                $metadata.Add([pscustomobject]@{
                    DatabaseId = $id; PatentId = [string]$row.Patent; Application = [string]$row.Appl
                    Band = $band; Elements = $elementCount; SeedFNumber = $seedFno
                    SeedHalfFieldDeg = $seedField; PreScore = (Get-AutoLensPreScore $seedFno $seedField $elementCount $Spec)
                })
            } catch {
                $message = [string]$_.Exception.Message; $code = 'INVALID_METADATA'
                if ($message -match '^([A-Z_]+):') { $code = $Matches[1] }
                $excluded.Add((New-AutoLensExclusion ("patent_" + $id) $patentPath $code $message))
            }
        }
    } else {
        $excluded.Add((New-AutoLensExclusion 'patent_database' $patentPath 'DATABASE_NOT_FOUND' 'Installed patent.dat was not found.'))
    }
    $counts.MetadataEligible = $metadata.Count
    $selected = @($metadata.ToArray() | Sort-Object PreScore, DatabaseId | Select-Object -First $poolSize)
    $counts.NotInspected = [math]::Max(0, $metadata.Count - $selected.Count)
    $wanted = @{}; $fragments = @{}; $fragmentPaths = @{}
    foreach ($candidate in $selected) { $wanted[$candidate.DatabaseId] = $candidate; $fragments[$candidate.DatabaseId] = New-Object 'System.Collections.Generic.List[string]' }
    if ($wanted.Count -gt 0 -and (Test-Path -LiteralPath $lensRoot -PathType Container)) {
        $cmbFiles = @(Get-ChildItem -LiteralPath $lensRoot -Filter 'cmb*.dat' -File | Sort-Object Name)
        foreach ($file in $cmbFiles) {
            foreach ($line in [IO.File]::ReadLines($file.FullName)) {
                $tab = $line.IndexOf([char]9)
                if ($tab -le 0) { continue }
                $key = $line.Substring(0, $tab)
                if (-not $key.EndsWith('_')) { continue }
                $key = $key.Substring(0, $key.Length - 1)
                if ($wanted.ContainsKey($key)) {
                    $fragments[$key].Add([string]$line.Substring($tab + 1))
                    if (-not $fragmentPaths.ContainsKey($key)) { $fragmentPaths[$key] = [string]$file.FullName }
                    elseif ($fragmentPaths[$key] -ne $file.FullName) { $fragmentPaths[$key] = 'DUPLICATE_DATABASE_RECORD' }
                }
            }
        }
        foreach ($candidate in $selected) {
            $id = [string]$candidate.DatabaseId; $entryId = 'patent_' + $id
            if ($fragments[$id].Count -eq 0) {
                $excluded.Add((New-AutoLensExclusion $entryId $patentPath 'PRESCRIPTION_NOT_FOUND' 'No matching cmb record was found.')); continue
            }
            if ($fragmentPaths[$id] -eq 'DUPLICATE_DATABASE_RECORD') {
                $excluded.Add((New-AutoLensExclusion $entryId $patentPath 'DUPLICATE_DATABASE_RECORD' 'Record is present in multiple cmb files.')); continue
            }
            $counts.PrescriptionChecked++
            $parsed = Test-AutoLensStaticPrescription -Text ([string]($fragments[$id].ToArray() -join "`r`n")) -Spec $Spec
            if (-not $parsed.Valid) {
                $excluded.Add((New-AutoLensExclusion $entryId $fragmentPaths[$id] $parsed.ReasonCode $parsed.Reason)); continue
            }
            $extraWarnings = @($parsed.Warnings)
            $candidateScore = Get-AutoLensPreScore $candidate.SeedFNumber $parsed.SeedHalfFieldDeg $parsed.Elements $Spec
            if (@($parsed.Warnings | Where-Object { $_ -like 'MODEL_GLASS:*' }).Count -gt 0) { $candidateScore += 1.0 }
            if ($parsed.Elements -ne $candidate.Elements) { $extraWarnings += 'ELEMENT_COUNT_DIFFERENCE: Parsed glass-segment count differs from patent metadata; parsed count is used.' }
            $entries.Add([pscustomobject]@{
                Id = $entryId; SourceType = 'patent'; SourcePath = [string]$fragmentPaths[$id]; SeqPath = $null
                MetadataPath = [string]$patentPath; DatabaseId = $id; PatentId = [string]$candidate.PatentId
                Title = [string]$parsed.Title; Band = [string]$candidate.Band
                SeedFNumber = [double]$candidate.SeedFNumber; SeedHalfFieldDeg = [double]$parsed.SeedHalfFieldDeg
                SeedWavelengthsNm = @($parsed.SeedWavelengthsNm); SeedEntrancePupilDiameterMm = $parsed.SeedEntrancePupilDiameterMm
                Elements = [int]$parsed.Elements; Surfaces = [int]$parsed.Surfaces; Materials = @($parsed.Materials)
                GlassSurfaceIndices = @($parsed.GlassSurfaceIndices); IsAspheric = [bool]$parsed.IsAspheric
                Warnings = @($extraWarnings); PreScore = $candidateScore
                PrescriptionText = [string]$parsed.PrescriptionText; RequiresDynamicVerification = $true
            })
        }
    }
    $directories = @{}; $directories[$lensRoot] = $true
    foreach ($dir in $SeedDirs) { if (-not [string]::IsNullOrWhiteSpace($dir)) { $directories[[IO.Path]::GetFullPath($dir)] = $true } }
    foreach ($dir in @($directories.Keys | Sort-Object)) {
        if (-not (Test-Path -LiteralPath $dir -PathType Container)) {
            $excluded.Add((New-AutoLensExclusion 'seed_directory' $dir 'DIRECTORY_NOT_FOUND' 'Requested seed directory was not found.')); continue
        }
        foreach ($file in @(Get-ChildItem -LiteralPath $dir -Filter '*.seq' -File | Sort-Object Name)) {
            $counts.ExampleFiles++
            $sha = [Security.Cryptography.SHA256]::Create()
            try { $hash = [BitConverter]::ToString($sha.ComputeHash([Text.Encoding]::UTF8.GetBytes($file.FullName.ToLowerInvariant()))).Replace('-','').Substring(0,10).ToLowerInvariant() } finally { $sha.Dispose() }
            $id = 'seed_' + ($file.BaseName -replace '[^A-Za-z0-9_-]','_') + '_' + $hash
            if ($file.Length -gt 524288) {
                $excluded.Add((New-AutoLensExclusion $id $file.FullName 'PRESCRIPTION_TOO_LARGE' 'Restricted static reader limit exceeded.')); continue
            }
            $counts.PrescriptionChecked++
            $parsed = Test-AutoLensStaticPrescription -Text ([IO.File]::ReadAllText($file.FullName)) -Spec $Spec
            if (-not $parsed.Valid) {
                $excluded.Add((New-AutoLensExclusion $id $file.FullName $parsed.ReasonCode $parsed.Reason)); continue
            }
            $candidateScore = Get-AutoLensPreScore $parsed.SeedFNumber $parsed.SeedHalfFieldDeg $parsed.Elements $Spec
            if (@($parsed.Warnings | Where-Object { $_ -like 'MODEL_GLASS:*' }).Count -gt 0) { $candidateScore += 1.0 }
            $entries.Add([pscustomobject]@{
                Id = $id; SourceType = 'static_seq'; SourcePath = [string]$file.FullName; SeqPath = [string]$file.FullName
                MetadataPath = [string]$file.FullName; DatabaseId = $null; PatentId = $null
                Title = [string]$parsed.Title; Band = (Get-AutoLensBand @($parsed.SeedWavelengthsNm))
                SeedFNumber = $parsed.SeedFNumber; SeedHalfFieldDeg = [double]$parsed.SeedHalfFieldDeg
                SeedWavelengthsNm = @($parsed.SeedWavelengthsNm); SeedEntrancePupilDiameterMm = $parsed.SeedEntrancePupilDiameterMm
                Elements = [int]$parsed.Elements; Surfaces = [int]$parsed.Surfaces; Materials = @($parsed.Materials)
                GlassSurfaceIndices = @($parsed.GlassSurfaceIndices); IsAspheric = [bool]$parsed.IsAspheric
                Warnings = @($parsed.Warnings); PreScore = $candidateScore
                PrescriptionText = [string]$parsed.PrescriptionText; RequiresDynamicVerification = $true
            })
        }
    }
    $sorted = @($entries.ToArray() | Sort-Object PreScore, Id)
    $counts.CatalogRecords = $counts.PatentRecords + $counts.ExampleFiles
    $counts.Accepted = $sorted.Count; $counts.Excluded = $excluded.Count
    return [pscustomobject]@{ Entries = $sorted; Excluded = @($excluded.ToArray()); Counts = [pscustomobject]$counts }
}

function Get-AutoLensPrescription {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)]$Entry, [string]$CodeVHome)
    # Return only the already-validated immutable-in-memory text, never re-read or run source files.
    if ($Entry.SourceType -in @('patent','static_seq') -and -not [string]::IsNullOrWhiteSpace([string]$Entry.PrescriptionText)) {
        return [string]$Entry.PrescriptionText
    }
    throw 'No validated static prescription is attached to this catalog entry.'
}
