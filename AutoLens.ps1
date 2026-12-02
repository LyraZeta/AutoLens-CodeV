[CmdletBinding()]
param(
    [ValidateSet('Gui','Search','Inspect','Standalone')][string]$Mode='Gui',
    [string]$Config='',
    [string]$OutDir=''
)
$ErrorActionPreference='Stop'
$root=$PSScriptRoot
try {
    foreach($module in @('engine.ps1','architecture.ps1','request.ps1')){. (Join-Path $root $module)}
    if($Mode -eq 'Gui'){
        . (Join-Path $root 'gui.ps1')
        Show-AutoLensGui -Root $root -InitialConfig $Config
    }elseif($Mode -eq 'Standalone'){
        if(-not $Config){$Config=Join-Path $root 'examples\standalone_triplet.json'}
        if(-not $OutDir){$OutDir=Join-Path $root ('runs\standalone_'+(Get-Date -Format 'yyyyMMdd_HHmmss_fff'))}
        . (Join-Path $root 'standalone_prescription.ps1')
        . (Join-Path $root 'standalone.ps1')
        $request=Read-AutoLensRequest -Path $Config
        $result=Invoke-ALStandalone -Request $request -Directory $OutDir
        [pscustomobject]@{backend=$result.backend;status=$result.status;efl_mm=$result.optimized.efl_mm;worst_rms_spot_radius_mm=$result.optimized.worst_rms_spot_radius_mm;results=[IO.Path]::GetFullPath((Join-Path $OutDir 'results.json'))}|ConvertTo-Json
    }else{
        . (Join-Path $root 'catalog.ps1')
        if(-not $Config){$Config=Join-Path $root 'MWIR7_requirements.json'}
        $request=Read-AutoLensRequest -Path $Config
        $codevExecutable = [IO.Path]::Combine($request.Spec.codev_home, 'codevm.exe')
        $executableFound = [IO.File]::Exists($codevExecutable)
        if($Mode -eq 'Inspect'){
            $proxy=Copy-AL2Object $request.Spec;$proxy.efl_mm=[Math]::Abs($proxy.efl_mm)
            $catalog=Get-AutoLensCatalog -CodeVHome $proxy.codev_home -SeedDirs @($proxy.seed_dirs) -Spec $proxy
            $exclusionCounts = [ordered]@{}
            foreach ($group in ($catalog.Excluded | Group-Object ReasonCode)) {
                $exclusionCounts[$group.Name] = $group.Count
            }
            [pscustomobject][ordered]@{
                name = $request.Spec.name
                signed_efl_mm = $request.Spec.efl_mm
                entrance_pupil_mm = $request.Spec.entrance_pupil_mm
                fields_deg = $request.Spec.fields_deg
                wavelengths_nm = $request.Spec.wavelengths_nm
                codev_home = $request.Spec.codev_home
                codev_executable_found = $executableFound
                counts = $catalog.Counts
                catalog_exclusion_counts = $exclusionCounts
                assumptions = $request.Assumptions
                warnings = $request.Warnings
                unverified_requirements = $request.Spec.unverified_requirements
                candidates = @($catalog.Entries | Select-Object -First 12 Id,Title,Elements,PreScore,SourceType)
            } | ConvertTo-Json -Depth 20
        }else{
            if (-not $executableFound) { throw ('CODE V executable not found: ' + $codevExecutable) }
            foreach($module in @('synthesis.ps1','metrics.ps1','structure_rays.ps1','structure_metrics.ps1','native_mtf.ps1','geometry_constraints.ps1','structure_constraints.ps1','material_restarts.ps1','search.ps1','selection.ps1','trajectory.ps1','refinement.ps1','report.ps1')){. (Join-Path $root $module)}
            if(-not $OutDir){$OutDir=Join-Path $root ('runs\'+(Get-Date -Format 'yyyyMMdd_HHmmss_fff'))}
            $result=Invoke-AutoLensSearch -Request $request -ConfigPath $Config -OutDir $OutDir -Root $root
            [pscustomobject]@{state=$result.state;reason=$result.termination_reason;counts=$result.counts;report=(Join-Path $OutDir 'report.html');results=(Join-Path $OutDir 'results.json')}|ConvertTo-Json -Depth 8
            if($result.state -eq 'failed'){exit 1}
        }
    }
}catch{
    Write-Error $_.Exception.Message -ErrorAction Continue
    exit 1
}

