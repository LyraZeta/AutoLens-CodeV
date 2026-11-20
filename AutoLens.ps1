[CmdletBinding()]
param(
    [ValidateSet('Gui','Search','Inspect')][string]$Mode='Gui',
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
    }else{
        foreach($module in @('catalog.ps1','synthesis.ps1','metrics.ps1','structure_rays.ps1','structure_metrics.ps1','native_mtf.ps1','geometry_constraints.ps1','structure_constraints.ps1','material_restarts.ps1','search.ps1','selection.ps1','trajectory.ps1','refinement.ps1','report.ps1')){. (Join-Path $root $module)}
        if(-not $Config){$Config=Join-Path $root 'MWIR7_requirements.json'}
        $request=Read-AutoLensRequest -Path $Config
        if(-not [IO.File]::Exists((Join-Path $request.Spec.codev_home 'codevm.exe'))){throw ('CODE V executable not found: '+$request.Spec.codev_home)}
        if($Mode -eq 'Inspect'){
            $proxy=Copy-AL2Object $request.Spec;$proxy.efl_mm=[Math]::Abs($proxy.efl_mm)
            $catalog=Get-AutoLensCatalog -CodeVHome $proxy.codev_home -SeedDirs @($proxy.seed_dirs) -Spec $proxy
            [pscustomobject]@{name=$request.Spec.name;signed_efl_mm=$request.Spec.efl_mm;entrance_pupil_mm=$request.Spec.entrance_pupil_mm;fields_deg=$request.Spec.fields_deg;wavelengths_nm=$request.Spec.wavelengths_nm;counts=$catalog.Counts;assumptions=$request.Assumptions;warnings=$request.Warnings;unverified_requirements=$request.Spec.unverified_requirements;candidates=@($catalog.Entries|Select-Object -First 12 Id,Title,Elements,PreScore,SourceType)}|ConvertTo-Json -Depth 20
        }else{
            if(-not $OutDir){$OutDir=Join-Path $root ('runs\'+(Get-Date -Format 'yyyyMMdd_HHmmss_fff'))}
            $result=Invoke-AutoLensSearch -Request $request -ConfigPath $Config -OutDir $OutDir -Root $root
            [pscustomobject]@{state=$result.state;reason=$result.termination_reason;counts=$result.counts;report=(Join-Path $OutDir 'report.html');results=(Join-Path $OutDir 'results.json')}|ConvertTo-Json -Depth 8
            if($result.state -eq 'failed'){exit 1}
        }
    }
}catch{
    $msg=$_.Exception.Message
    if($OutDir -and [IO.Directory]::Exists($OutDir)){
        $failure=[pscustomobject]@{state='failed';phase='input_or_runtime';message=$msg;completed=0;total=0;report_path=''}
        Write-ALJson $failure (Join-Path $OutDir 'status.json')
    }
    Write-Error $msg
    exit 1
}

