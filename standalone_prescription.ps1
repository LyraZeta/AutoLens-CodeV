# Independent visible-light prescription reader. Reuse the catalog's literal
# tokenizer and invariant finite-number parser. No SEQ statement is executed.
. (Join-Path $PSScriptRoot 'catalog.ps1')

function ConvertTo-ALStandaloneMaterial([string]$Material) {
    switch -Regex ($Material.Trim().ToUpperInvariant()) {
        '^AIR(ATP)?$'        { return 'AIR' }
        '^BK7(_SCHOTT)?$'    { return 'BK7' }
        '^F2(_SCHOTT)?$'     { return 'F2' }
        default { throw "Unsupported material '$Material'. Standalone supports AIR, BK7_SCHOTT and F2_SCHOTT." }
    }
}

function Get-ALStandaloneIndex {
    param([Parameter(Mandatory=$true)][string]$Material, [Parameter(Mandatory=$true)][double]$WavelengthNm)
    if ([double]::IsNaN($WavelengthNm) -or $WavelengthNm -lt 380 -or $WavelengthNm -gt 780) {
        throw 'Standalone material dispersion supports wavelengths from 380 to 780 nm.'
    }
    # SCHOTT optical glass data sheets, Constants of Dispersion Formula.
    # These coefficients also match the BK7 and F2 entries in SCHOTT.xml.
    # Relative index at catalog conditions, with ambient air represented by n=1.
    $lambda2 = [Math]::Pow(0.001 * $WavelengthNm, 2)
    switch (ConvertTo-ALStandaloneMaterial $Material) {
        'AIR' { return 1.0 }
        'BK7' { $b=@(1.03961212,0.231792344,1.01046945); $c=@(0.00600069867,0.0200179144,103.560653) }
        'F2'  { $b=@(1.34533359,0.209073176,0.937357162); $c=@(0.00997743871,0.0470450767,111.886764) }
    }
    $n2 = 1.0
    for ($i=0; $i -lt 3; $i++) { $n2 += $b[$i] * $lambda2 / ($lambda2 - $c[$i]) }
    return [Math]::Sqrt($n2)
}

function Get-ALStandalonePrescription {
    param([string]$Path='', $Spec)
    if (-not $Path) {
        # Publicly distributed AutoLens spherical_3 seed 20261112, originally
        # generated for 50 mm, F/10. The third row is a separate stop in air.
        [double[]]$radii = @(84.2696780193961,-46.3151424276292,0,-100.370053769482,197.964935358583,50.3286362806825,-134.584420101615)
        [double[]]$thickness = @(3.26158598871412,4.62130560072674,4.62130560072674,2.3452410501155,6.34818609977738,2.88968978341932,35.8592035155088)
        [double[]]$apertures = @(3.29911777182281,3.29911777182281,2.26815166411384,2.74544049143295,2.74544049143295,3.35112917359939,3.35112917359939)
        $materials = @('BK7','AIR','AIR','F2','AIR','BK7','AIR')
        $target = 50.0
        $wave = 546.1
        if ($null -ne $Spec) {
            $target = [double]$Spec.efl_mm
            if ($Spec.wavelengths_nm) {
                $ref = [int]$Spec.reference_index
                if ($ref -lt 1 -or $ref -gt $Spec.wavelengths_nm.Count) { throw 'Invalid reference wavelength index for the built-in triplet.' }
                $wave = [double]$Spec.wavelengths_nm[$ref-1]
            }
        }
        if ([double]::IsNaN($target) -or [double]::IsInfinity($target) -or $target -le 0) { throw 'The built-in triplet needs a finite positive target EFL.' }
        $h=1.0; $reducedSlope=0.0; $nBefore=1.0
        for ($i=0; $i -lt $radii.Count; $i++) {
            $nAfter=Get-ALStandaloneIndex $materials[$i] $wave
            if ($radii[$i] -ne 0) { $reducedSlope -= $h*($nAfter-$nBefore)/$radii[$i] }
            $h += $thickness[$i]*$reducedSlope/$nAfter
            $nBefore=$nAfter
        }
        $scale = -$target * $reducedSlope
        for ($i=0; $i -lt $radii.Count; $i++) {
            $radii[$i] *= $scale; $thickness[$i] *= $scale; $apertures[$i] *= $scale
        }
        return [pscustomobject]@{
            title='AutoLens BK7/F2/BK7 triplet'; source='builtin'; radii=$radii; thickness=$thickness
            materials=$materials; semi_diameters=$apertures; stop_index=2; stop_surface=3; surfaces_count=7
            entrance_pupil_mm=(5*$scale); nominal_f_number=$null; scale=$scale
        }
    }

    $fullPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($Path)
    if ([IO.Path]::GetExtension($fullPath) -ne '.seq') { throw 'Standalone import requires a static .seq prescription.' }
    $file = Get-Item -LiteralPath $fullPath -ErrorAction Stop
    if ($file.Length -gt 524288) { throw 'SEQ exceeds the 512 KiB static reader limit.' }
    $text = [IO.File]::ReadAllText($fullPath)
    if ($text -match '[\x00-\x08\x0B\x0C\x0E-\x1F\x7F\u0085\u2028\u2029]') { throw 'Unsupported control character in SEQ.' }
    $statements = Split-AutoLensStatements $text
    if ($statements.Count -lt 6 -or $statements[0] -ne 'RDM') { throw 'Expected a complete static RDM;LEN prescription.' }
    $surfaces = New-Object 'Collections.Generic.List[object]'
    $seen = @{}; $lists = @{}
    $title=$file.BaseName; $epd=$null; $fno=$null; $ref=$null; $stop=-1
    $objectSeen=$false; $imageSeen=$false; $ended=$false; $trailerEnded=$false
    for ($i=1; $i -lt $statements.Count; $i++) {
        $line=$statements[$i]
        if ($line -notmatch '^[A-Za-z][A-Za-z0-9_]*(?:\s|$)') { throw "Expected a literal command in '$line'." }
        $tokens=Split-AutoLensTokens $line
        $cmd=$tokens[0].ToUpperInvariant()
        if ($i -eq 1) {
            if ($cmd -notin @('LEN','LENS') -or $tokens.Count -gt 2 -or ($tokens.Count -eq 2 -and $tokens[1] -notmatch '^VERSION:')) { throw 'Expected LEN directly after RDM.' }
            continue
        }
        if ($ended) {
            if ($trailerEnded) { throw 'Unexpected statement after final GO.' }
            if ($line -match '^DER\s+VAL\s+I([1-9][0-9]?)\s+(\S+)$' -and [int]$Matches[1] -le 64) { $null=ConvertTo-AutoLensNumber $Matches[2]; continue }
            if ($line -match '^CLS\s+WVL\s+FOR\s+GRE\s+RED$') { continue }
            if ($line -eq 'GO') { $trailerEnded=$true; continue }
            throw "Unsupported SEQ trailer '$line'."
        }
        if ($cmd -in @('DIM','EPD','FNO','WL','REF','WTW','XAN','YAN','WTF','VUX','VLX','VUY','VLY','ATP','PRE','DOR','TITLE','TIT','INI')) {
            if ($objectSeen -or $seen.ContainsKey($cmd)) { throw "Repeated or misplaced SEQ setting '$cmd'." }
            $seen[$cmd]=$true
        }
        switch ($cmd) {
            { $_ -in @('TITLE','TIT','INI') } {
                if ($tokens.Count -ne 2) { throw "Invalid $cmd." }
                if ($cmd -ne 'INI') { $title=$tokens[1] }
            }
            'DIM' { if ($line -notmatch '^DIM\s+M$') { throw 'Only millimetre dimensions (DIM M) are supported.' } }
            { $_ -in @('EPD','FNO') } {
                if ($tokens.Count -ne 2) { throw "Invalid $cmd." }
                $value=ConvertTo-AutoLensNumber $tokens[1]
                if ($value -le 0 -or $null -ne $epd -or $null -ne $fno) { throw 'Expected one positive EPD or FNO.' }
                if ($cmd -eq 'EPD') { $epd=$value } else { $fno=$value }
            }
            { $_ -in @('WL','WTW','WTF','XAN','YAN','VUX','VLX','VUY','VLY','DOR') } {
                if ($tokens.Count -lt 2 -or $tokens.Count -gt 42) { throw "Invalid $cmd list length." }
                $values=@(for ($j=1; $j -lt $tokens.Count; $j++) { ConvertTo-AutoLensNumber $tokens[$j] })
                if ($cmd -in @('VUX','VLX','VUY','VLY','XAN') -and @($values | Where-Object {$_ -ne 0}).Count) { throw "Standalone only supports zero $cmd values." }
                if ($cmd -eq 'WL' -and @($values | Where-Object {$_ -lt 380 -or $_ -gt 780}).Count) { throw 'Only visible (380 to 780 nm) source wavelengths are supported.' }
                if ($cmd -in @('WTW','WTF') -and (@($values | Where-Object {$_ -lt 0}).Count -or ($values|Measure-Object -Sum).Sum -le 0)) { throw "Invalid $cmd weights." }
                if ($cmd -eq 'DOR' -and $values.Count -notin @(2,3)) { throw 'Invalid DOR display metadata.' }
                $lists[$cmd]=$values
            }
            'REF' { if ($line -notmatch '^REF\s+([1-9][0-9]?)$') { throw 'Invalid REF index.' }; $ref=[int]$Matches[1] }
            'PRE' { if ($tokens.Count -ne 2 -or (ConvertTo-AutoLensNumber $tokens[1]) -ne 760) { throw 'Only standard pressure PRE 760 is supported.' } }
            'ATP' { if ($line -notmatch '^ATP\s+[YN]$') { throw 'Unsupported ATP setting.' } }
            'SO' {
                if ($objectSeen -or -not $seen.DIM -or $tokens.Count -notin @(3,4) -or
                    (ConvertTo-AutoLensNumber $tokens[1]) -ne 0 -or (ConvertTo-AutoLensNumber $tokens[2]) -lt 1e9 -or
                    ($tokens.Count -eq 4 -and $tokens[3] -notin @('AIR','AIRATP'))) { throw 'Expected a plane object at infinity in air, following DIM M.' }
                $objectSeen=$true
            }
            'S' {
                if (-not $objectSeen -or $imageSeen -or $tokens.Count -notin @(3,4)) { throw 'Expected S radius thickness [material] between SO and SI.' }
                $material=if ($tokens.Count -eq 4) { ConvertTo-ALStandaloneMaterial $tokens[3] } else { 'AIR' }
                $r=ConvertTo-AutoLensNumber $tokens[1]; $d=ConvertTo-AutoLensNumber $tokens[2]
                if ($d -lt 0 -or ($material -ne 'AIR' -and $d -eq 0)) { throw 'Negative gaps or zero glass thickness are unsupported.' }
                $surfaces.Add([pscustomobject]@{radius=$r; distance=$d; material=$material; aperture=[double]::PositiveInfinity})
            }
            { $_ -in @('CIR','STO','THC','CCY') } {
                if ($imageSeen -or $surfaces.Count -eq 0) { throw "$cmd must occur on a real surface." }
                if ($cmd -eq 'CIR') {
                    if ($tokens.Count -ne 2 -or -not [double]::IsPositiveInfinity($surfaces[$surfaces.Count-1].aperture)) { throw 'Expected one centered circular semi-diameter per surface.' }
                    $r=ConvertTo-AutoLensNumber $tokens[1]
                    if ($r -le 0) { throw 'CIR must have a positive semi-diameter.' }
                    $surfaces[$surfaces.Count-1].aperture=$r
                } elseif ($cmd -eq 'STO') {
                    if ($tokens.Count -ne 1 -or $stop -ge 0) { throw 'Only one STO on the current surface is supported.' }
                    $stop=$surfaces.Count-1
                } elseif ($tokens.Count -ne 2 -or $tokens[1] -ne '0') { throw "Only the inert $cmd 0 flag is supported." }
            }
            'SI' {
                if ($imageSeen -or $surfaces.Count -lt 1 -or $surfaces[$surfaces.Count-1].material -ne 'AIR' -or $tokens.Count -ne 3 -or
                    (ConvertTo-AutoLensNumber $tokens[1]) -ne 0 -or (ConvertTo-AutoLensNumber $tokens[2]) -ne 0) { throw 'Expected a flat SI 0 0 after an explicit image-space air gap.' }
                $imageSeen=$true
            }
            'UID' {
                if (-not $imageSeen -or $tokens.Count -ne 3 -or $tokens[1] -notmatch '^S([0-9]+)$' -or
                    [int]$Matches[1] -gt $surfaces.Count+1 -or $tokens[2] -notmatch '^[0-9a-f]{8}(?:-[0-9a-f]{4}){3}-[0-9a-f]{12}$') { throw 'Invalid surface identity metadata.' }
            }
            'GO' { if (-not $imageSeen -or $tokens.Count -ne 1) { throw 'Expected GO after SI.' }; $ended=$true }
            default { throw "Unsupported standalone SEQ command '$cmd'. Only centered spherical surfaces, static gaps and circular apertures are supported." }
        }
    }
    if (-not $ended) { throw 'Incomplete static SEQ: missing SI or GO.' }
    if ($stop -ge 0 -and [double]::IsInfinity($surfaces[$stop].aperture)) {
        throw 'Standalone requires an explicit CIR semi-diameter on a marked STO surface.'
    }
    if ($null -ne $ref -and $ref -gt $lists.WL.Count) { throw 'Reference wavelength index exceeds the source wavelength list.' }
    if ($lists.WTW -and $lists.WTW.Count -ne $lists.WL.Count) { throw 'WTW must match the source wavelength list.' }
    foreach ($fieldSetting in @('XAN','WTF','VUX','VLX','VUY','VLY')) {
        if ($lists.ContainsKey($fieldSetting) -and $lists[$fieldSetting].Count -ne $lists.YAN.Count) { throw "$fieldSetting must match the YAN field count." }
    }
    return [pscustomobject]@{
        title=$title; source=$fullPath; radii=[double[]]$surfaces.radius; thickness=[double[]]$surfaces.distance
        materials=[string[]]$surfaces.material; semi_diameters=[double[]]$surfaces.aperture
        stop_index=$stop; stop_surface=($stop+1); surfaces_count=$surfaces.Count
        entrance_pupil_mm=$epd; nominal_f_number=$fno; scale=1.0
    }
}
