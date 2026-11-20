# AutoLens V4 - construction families with mandatory physical initialization gates.
# Windows PowerShell 5.1 / .NET Framework. No CODE V or Python dependency.
# Dot sourcing defines functions only. Get-AL2GeneratedSeeds writes generated
# static prescriptions to its explicit OutDir, never changes a source lens.
# Approximate material indices are INITIALIZATION data, not material validation.

function Get-AL2SynthesisValue {
    param($Object, [string]$Path, $Default = $null, [switch]$PreserveArray)
    $value = $Object
    foreach ($part in ($Path -split '\.')) {
        if ($null -eq $value) { return $Default }
        if ($value -is [System.Collections.IDictionary]) {
            if (-not $value.Contains($part)) { return $Default }
            $value = $value[$part]
        } else {
            if ($null -eq $value.PSObject.Properties[$part]) { return $Default }
            $value = $value.PSObject.Properties[$part].Value
        }
    }
    if ($null -eq $value) { return $Default }
    if ($PreserveArray) { return ,$value }
    return $value
}

function ConvertTo-AL2SynthesisNumber {
    param($Value, [string]$Name)
    if ($null -eq $Value -or $Value -is [bool]) { throw "SYNTHESIS_INVALID_NUMBER: $Name" }
    $number = 0.0
    if (-not [double]::TryParse([string]$Value, [Globalization.NumberStyles]::Float,
        [Globalization.CultureInfo]::InvariantCulture, [ref]$number) -or
        [double]::IsNaN($number) -or [double]::IsInfinity($number)) {
        throw "SYNTHESIS_INVALID_NUMBER: $Name"
    }
    return $number
}

function Format-AL2SynthesisNumber {
    param([double]$Value)
    if ([double]::IsNaN($Value) -or [double]::IsInfinity($Value)) { throw 'SYNTHESIS_NONFINITE_OUTPUT' }
    return $Value.ToString('G15', [Globalization.CultureInfo]::InvariantCulture)
}

function Get-AL4SynthesisFNumberRange {
    param($Spec)
    # Match the independent physical-STOP checker: explicit ranges intersect;
    # a single supplied endpoint stays open on the other side. The nominal
    # +/-1 percent engineering range applies only when no endpoint is supplied.
    $lo=$null;$hi=$null;$sources=New-Object 'Collections.Generic.List[string]'
    foreach($path in @('first_order.competition_f_number_range','first_order.f_number_range')){
        $range=Get-AL2SynthesisValue $Spec $path
        $lower=Get-AL2SynthesisValue $range 'min';$upper=Get-AL2SynthesisValue $range 'max'
        if($null -eq $lower -and $null -eq $upper){continue}
        $sources.Add($path)
        if($null -ne $lower){
            $lower=ConvertTo-AL2SynthesisNumber $lower ($path+'.min')
            if($lower -le 0){throw ('SYNTHESIS_INVALID_PHYSICAL_FNUMBER_RANGE: '+$path+'.min must be positive.')}
            if($null -eq $lo){$lo=$lower}else{$lo=[math]::Max($lo,$lower)}
        }
        if($null -ne $upper){
            $upper=ConvertTo-AL2SynthesisNumber $upper ($path+'.max')
            if($upper -le 0){throw ('SYNTHESIS_INVALID_PHYSICAL_FNUMBER_RANGE: '+$path+'.max must be positive.')}
            if($null -eq $hi){$hi=$upper}else{$hi=[math]::Min($hi,$upper)}
        }
    }
    $formal=$sources.Count -gt 0
    if($formal){
        if($null -ne $lo -and $null -ne $hi -and $lo -gt $hi){throw 'SYNTHESIS_EMPTY_PHYSICAL_FNUMBER_RANGE: The explicit F-number ranges have no common value.'}
        $source='intersection of explicit ranges: '+($sources.ToArray() -join ' & ')
    }else{
        $nominal=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $Spec 'f_number') 'f_number'
        if($nominal -le 0){throw 'SYNTHESIS_INVALID_FNUMBER'}
        $lo=$nominal*.99;$hi=$nominal*1.01
        $source='disclosed engineering default: nominal F-number +/-1%'
    }
    return [pscustomobject]@{min=$lo;max=$hi;formal_range=$formal;formal_range_sources=$sources.ToArray();source=$source}
}

function Get-AL2SynthesisMaterialPool {
    param($Spec,[double[]]$WavelengthsNm,[int]$ReferenceIndex)
    $policy = Get-AL2SynthesisValue $Spec 'materials'
    $fixed = Get-AL2SynthesisValue $policy 'fixed_material_sequence_required' $false
    if ($fixed -isnot [bool]) { throw 'SYNTHESIS_INVALID_FIXED_MATERIAL_FLAG: fixed_material_sequence_required must be a boolean.' }
    $orderedSequence = Get-AL2SynthesisValue $policy 'fixed_material_sequence' -PreserveArray
    foreach ($key in @('fixed_sequence_grades','material_sequence')) {
        if ($null -ne (Get-AL2SynthesisValue $policy $key)) { throw 'SYNTHESIS_AMBIGUOUS_MATERIAL_SEQUENCE: Use the one ordered field materials.fixed_material_sequence.' }
    }
    if ($null -ne $orderedSequence -and $orderedSequence -isnot [array]) { throw 'SYNTHESIS_INVALID_FIXED_SEQUENCE: fixed_material_sequence must be an array of exact GLASS_CATALOG names.' }
    $sequence=@()
    if ($null -ne $orderedSequence) {
        $sequence=@($orderedSequence)
        foreach ($grade in $sequence) { if ($grade -isnot [string] -or [string]::IsNullOrWhiteSpace($grade)) { throw 'SYNTHESIS_INVALID_FIXED_SEQUENCE_MEMBER: Every ordered entry must be a nonempty exact catalog-grade string; null entries cannot be dropped.' } }
    }
    if ($fixed -and $sequence.Count -eq 0) { throw 'SYNTHESIS_FIXED_SEQUENCE_MISSING: fixed_material_sequence_required=true needs an explicit ordered materials.fixed_material_sequence; historical candidates and allowed-grade sets do not define an order.' }
    if (-not $fixed -and $sequence.Count -gt 0) { throw 'SYNTHESIS_CONFLICTING_FIXED_SEQUENCE: A nonempty fixed_material_sequence requires fixed_material_sequence_required=true.' }
    $allowedRaw = Get-AL2SynthesisValue $policy 'final_allowed_grades' -PreserveArray
    if ($null -ne $allowedRaw -and $allowedRaw -isnot [array]) { throw 'SYNTHESIS_INVALID_ALLOWED_GRADES: final_allowed_grades must be an array of exact GLASS_CATALOG names or null.' }
    $explicit = $null -ne $allowedRaw -and @($allowedRaw).Count -gt 0
    if ($fixed) { $requested = @($sequence); $sourceSet = 'explicit_fixed_material_sequence' }
    elseif ($explicit) { $requested = @($allowedRaw); $sourceSet = 'explicit_final_allowed_grades' }
    else {
        # Prefer conventional glasses for visible-only defaults. At longer
        # wavelengths all of these named candidates are tested against their
        # installed catalog fit range; there is no hardcoded band boundary.
        $requested = @('BK7_SCHOTT','F2_SCHOTT','SF5_SCHOTT','NSSK2_SCHOTT','NSK2_SCHOTT','NSK16_SCHOTT','F5_SCHOTT')
        if (($WavelengthsNm | Measure-Object -Maximum).Maximum -gt 780) {
            $requested += @('SILICN_SPECIAL','GERMMW_SPECIAL','GERMLW_SPECIAL','ZNS_SPECIAL','ZNSE_SPECIAL')
        }
        $sourceSet = 'default_named_catalog_pool'
    }
    $homePath = [string](Get-AL2SynthesisValue $Spec 'codev_home' 'C:\CODEV2026')
    if (-not [IO.Path]::IsPathRooted($homePath)) { throw 'SYNTHESIS_INVALID_CODEV_HOME: codev_home must be an absolute installation directory.' }
    $glassRoot = Join-Path ([IO.Path]::GetFullPath($homePath)) 'glass'
    if (-not [IO.Directory]::Exists($glassRoot)) { throw ('SYNTHESIS_CATALOG_UNAVAILABLE: '+$glassRoot) }
    $cache = @{}; $seen = @{}
    $entries = New-Object 'System.Collections.Generic.List[object]'
    $excluded = New-Object 'System.Collections.Generic.List[object]'
    $warnings = New-Object 'System.Collections.Generic.List[string]'
    $refNm = $WavelengthsNm[$ReferenceIndex-1]
    foreach ($raw in $requested) {
        $name = ([string]$raw).Trim().ToUpperInvariant()
        if ($seen.ContainsKey($name)) { continue }; $seen[$name]=$true
        $catalogPath=$null
        try {
            if ($raw -isnot [string] -or $name -notmatch '^([A-Z0-9][A-Z0-9_+.-]*)_([A-Z0-9][A-Z0-9-]*)$') { throw 'INVALID_CATALOG_GRADE: Expected an exact GLASS_CATALOG name.' }
            $glassName=$matches[1]; $catalogName=$matches[2]
            if ($fixed -and $explicit -and $allowedRaw -notcontains $name) { throw 'FIXED_GRADE_NOT_ALLOWED: A fixed-sequence member is outside final_allowed_grades.' }
            $catalogPath=Join-Path $glassRoot ($catalogName+'.xml')
            if (-not [IO.File]::Exists($catalogPath)) { throw 'CATALOG_FILE_MISSING' }
            if (-not $cache.ContainsKey($catalogPath)) {
                $settings=New-Object Xml.XmlReaderSettings
                $settings.DtdProcessing=[Xml.DtdProcessing]::Prohibit; $settings.XmlResolver=$null
                $settings.MaxCharactersInDocument=33554432
                $reader=[Xml.XmlReader]::Create($catalogPath,$settings)
                try { $document=New-Object Xml.XmlDocument; $document.XmlResolver=$null; $document.Load($reader); $cache[$catalogPath]=$document }
                finally { $reader.Close() }
            }
            $matchesInCatalog=@($cache[$catalogPath].Catalog.Glasses.Glass | Where-Object { [string]$_.GlassName -eq $glassName })
            if ($matchesInCatalog.Count -ne 1) { throw 'CATALOG_GRADE_NOT_UNIQUE_OR_MISSING' }
            $glass=$matchesInCatalog[0]
            $low=ConvertTo-AL2SynthesisNumber ([string]$glass.LowWavelength) ($name+'.LowWavelength')
            $high=ConvertTo-AL2SynthesisNumber ([string]$glass.HighWavelength) ($name+'.HighWavelength')
            if ($low -le 0 -or $high -le $low) { throw 'INVALID_CATALOG_FIT_RANGE' }
            if (@($WavelengthsNm | Where-Object { $_ -lt $low -or $_ -gt $high }).Count -gt 0) { throw ('OUTSIDE_CATALOG_FIT: all requested wavelengths must lie within '+$low+'..'+$high+' nm.') }
            $equation=[string]$glass.EquationType
            if ($equation -notin @('Standard Sellmeier','Glass Manufacturer Sellmeier')) { throw ('UNSUPPORTED_INDEX_EQUATION: '+$equation) }
            $coefficients=@($glass.DispersionCoefficients.Coefficient | ForEach-Object { ConvertTo-AL2SynthesisNumber ([string]$_) ($name+'.dispersion_coefficient') })
            if ($coefficients.Count -lt 2 -or $coefficients.Count -gt 12 -or ($coefficients.Count % 2) -ne 0) { throw 'INVALID_SELLMEIER_COEFFICIENTS' }
            # CODE V catalog uses alternating strength/pole coefficients.
            # Standard Sellmeier poles are wavelengths in um; manufacturer
            # Sellmeier poles are already squared. This reference-index model
            # omits the catalog/environment temperature and pressure corrections.
            $waveIndices=@(foreach($nm in $WavelengthsNm){
                $lambda2=($nm*0.001)*($nm*0.001); $n2=1.0
                for ($j=0;$j -lt $coefficients.Count;$j+=2) {
                    $pole=[double]$coefficients[$j+1]
                    if ($equation -eq 'Standard Sellmeier') { $pole*=$pole }
                    $denominator=$lambda2-$pole
                    if ([math]::Abs($denominator) -lt 1e-12) { throw 'WAVELENGTH_AT_DISPERSION_POLE' }
                    $n2 += [double]$coefficients[$j]*$lambda2/$denominator
                }
                if ([double]::IsNaN($n2) -or [double]::IsInfinity($n2) -or $n2 -le 1.0002 -or $n2 -gt 100) { throw 'INVALID_INITIALIZATION_INDEX' }
                [math]::Sqrt($n2)
            })
            $temperature=$null
            if (-not [string]::IsNullOrWhiteSpace([string]$glass.DispersionTemperature)) { $temperature=ConvertTo-AL2SynthesisNumber ([string]$glass.DispersionTemperature) ($name+'.DispersionTemperature') }
            $entries.Add([pscustomobject]@{name=([string]$glass.GlassName).ToUpperInvariant()+'_'+$catalogName;catalog_path=[string]$catalogPath;fit_min_nm=$low;fit_max_nm=$high;all_target_wavelengths_in_fit=$true;reference_wavelength_nm=$refNm;initialization_index=[double]$waveIndices[$ReferenceIndex-1];initialization_indices_by_wavelength=[double[]]$waveIndices;initialization_wavelengths_nm=[double[]]$WavelengthsNm;index_method='catalog_Sellmeier_at_all_requested_wavelengths_without_environment_correction';index_model_reference='CODE V 2026 help/lens_system/materials.11.38.html, GMS and SLM, wavelength in um';equation_type=$equation;dispersion_temperature_c=$temperature;availability_code=[string]$glass.Availability;transmission_validated=$false})
        } catch {
            $excluded.Add([pscustomobject]@{name=$name;catalog_path=$catalogPath;reason=[string]$_.Exception.Message})
        }
    }
    if ($fixed -and $excluded.Count -gt 0) {
        throw ('SYNTHESIS_FIXED_SEQUENCE_INCOMPATIBLE: '+(@($excluded | ForEach-Object { $_.name+': '+$_.reason }) -join '; '))
    }
    if ($entries.Count -eq 0) {
        $reasons=@($excluded | ForEach-Object { $_.name+': '+$_.reason }) -join '; '
        throw ('SYNTHESIS_NO_COMPATIBLE_MATERIALS: No requested/default grade has a supported initialization model and covers every target wavelength. '+$reasons)
    }
    if ($explicit -and $excluded.Count -gt 0) { $warnings.Add('ALLOWED_GRADES_FILTERED: Some allowed catalog grades were unusable at this spectrum or lacked a supported index equation; see material_selection.excluded. No grade outside the allowed set was introduced.') }
    $warnings.Add('CATALOG_FIT_ONLY: Dispersion-fit coverage is not proof of bulk transmission, coating performance, thermal qualification, current supply or purchasable grade.')
    return [pscustomobject]@{source_set=$sourceSet;catalog_root=[string]$glassRoot;requested_grades=[string[]]$requested;entries=$entries.ToArray();excluded=$excluded.ToArray();fixed_sequence_required=[bool]$fixed;fixed_material_sequence=[string[]]@($sequence | ForEach-Object { ([string]$_).Trim().ToUpperInvariant() });reference_wavelength_nm=$refNm;warnings=$warnings.ToArray()}
}

function Initialize-AL2SynthesisMath {
    if ('AutoLensSynthesisV4.Solver' -as [type]) { return }
    $source = @'
using System;
using System.Collections.Generic;
namespace AutoLensSynthesisV4 {
 public sealed class Input {
  public double Efl, EntrancePupil, HalfField, TtlMin, TtlMax, TtlTarget;
  public double BackMin, BackMax, BackTarget, CtMin, CtMax, GlassSumMax;
  public double GapMin, GapMax, GlassEdgeMin, AirEdgeMin, SlopeMax;
  public double ThicknessRatioMax, DiameterThicknessMax, StopDistance, StopClearance;
  public double IncidenceMax, BendMax, ConcentrationMax, CancellationMax, StopFraction, MinAreaFraction, PhysicalFNumberMin, PhysicalFNumberMax;
  public double InitialStopScale=1.0;
  public Action ActivityCheck;
  public int Elements, Group1, Trials, StopGap, ReferenceIndex, FullRayRings, FullRayAngles;
  public bool Relay, ColdStop, FixedMaterials, StrictRetrofocus, StrictTelephoto;
  public string Family;
  public double[] Indices, Fields, Weights, Bends;
  public double[] InitialCtRatios, InitialGapRatios, InitialRadiusRatios;
  public string[] PreferredMaterials;
  public double[][] SpectralIndices;
  public string[] Materials;
 }
 public sealed class ScreenCheck {
  public int Rings, Angles, AreaAttempted, AreaAccepted, StopEdgeAndChiefAttempted, StopEdgeAndChiefAccepted, TraceFailures, AimFailures;
  public double MinimumAreaFraction, MaximumIncidenceDeg, MaximumBendDeg, PhysicalFNumber;
  public bool Passed;
 }
 public sealed class ApertureTrial {
  public double Scale, PhysicalFNumber, MinimumAreaFraction, MinimumGlassThickness, StopClearance, MaximumIncidenceDeg, GeometryPenalty;
  public bool GeometryPassed, RaysPassed, Accepted;
 }
 public sealed class Result {
  public int Elements, Group1, StopGap, Iterations, TrialsUsed, RaysAttempted, RaysPassed, FixedPupilFailures, StopAimFailures, TrainingWave=-1;
  public bool Relay, ColdStop, ParaxialConverged, GeometryProxyFeasible, RayScreenPassed, Accepted;
  public double Efl, Back, Ttl, TargetBack, StopDistance, StopOffset, StopRadius, NominalStopRadius;
  public double StopScale=1.0;
  public ScreenCheck[] ScreenChecks;
  public ApertureTrial[] ApertureSearch;
  public double StopA, StopB, StopZ, EntrancePupilPosition, Cost, GeometryPenalty;
  public double IntermediateAfterGroup, IntermediateTarget, IntermediateResidual;
  public double MinGlassThickness, MinAirClearance, MaxSlopeDeg, StopClearance, StopClearanceBefore, StopClearanceAfter;
  public double MaxThicknessRatio, MaxDiameterThicknessRatio, MaxIncidenceDeg, MaxRayBendDeg;
  public double PowerConcentration, PowerCancellation, RayRmsRadius, AxialFocusDistance, Rank, MinAreaFraction, PhysicalEntrancePupil, PhysicalFNumber;
  public int PrimaryAreaAttempted, PrimaryAreaAccepted, StopEdgeAttempted, StopEdgeAccepted;
  public double[] N, Ct, Gaps, Bend, Powers, C1, C2, Radius, RadiusFloor, Matrix, FrontZ, BackZ;
  public double[][] NWaves;
  public string[] Materials, FailureReasons;
  public string RepairLog;
  public string InitializationOrigin;
 }
 internal sealed class Mat {
  public double A=1,B=0,C=0,D=1;
  public Mat Copy(){return new Mat{A=A,B=B,C=C,D=D};}
  public void Ref(double p){C-=p*A;D-=p*B;}
  public void Move(double d){A+=d*C;B+=d*D;}
 }
 internal struct Vec {
  public double X,Y,Z; public Vec(double x,double y,double z){X=x;Y=y;Z=z;}
  public static Vec operator +(Vec a,Vec b){return new Vec(a.X+b.X,a.Y+b.Y,a.Z+b.Z);}
  public static Vec operator *(double s,Vec a){return new Vec(s*a.X,s*a.Y,s*a.Z);}
  public static double Dot(Vec a,Vec b){return a.X*b.X+a.Y*b.Y+a.Z*b.Z;}
 }
 public static class Solver {
  static double Rad=Math.PI/180.0;
  static bool Fin(double x){return !Double.IsNaN(x)&&!Double.IsInfinity(x);}
  static double Clip(double x,double lo,double hi){return Math.Max(lo,Math.Min(hi,x));}
  static double Sum(double[] x){double s=0;foreach(double a in x)s+=a;return s;}
  static double Sqr(double x){return x*x;}
  static double Sag(double c,double r){double d=1-c*c*r*r;return d>1e-12?c*r*r/(1+Math.Sqrt(d)):Double.NaN;}
  static double SafeSag(double c,double r){return Sag(c,Math.Min(r,.999999/Math.Max(1e-15,Math.Abs(c))));}
  static double Norm(Vec d){return Math.Sqrt(Vec.Dot(d,d));}
  static double Cost(double[] a){double s=0;foreach(double x in a){if(!Fin(x))return 1e40;s+=x*x;}return s;}
  static void Limit(Input p,double[] x){
   int n=p.Elements;double f=Math.Abs(p.Efl);
   for(int i=0;i<n;i++){
    x[i]=p.Weights[i]>0?Clip(x[i],.015,10):Clip(x[i],-10,-.015);
    x[n+i]=Clip(x[n+i],-4,4);
    x[2*n+i]=Clip(x[2*n+i],p.CtMin/f,p.CtMax/f);
   }
   for(int i=0;i<n-1;i++)x[3*n+i]=Clip(x[3*n+i],p.GapMin/f,p.GapMax/f);
  }
  static Mat StopMatrix(Input p,Result r,Mat[] rear,Mat end){
   Mat s;
   if(r.StopGap<0){s=new Mat();s.Move(r.StopOffset);r.StopZ=r.StopOffset;}
   else if(r.StopGap>=p.Elements-1){s=end.Copy();s.Move(r.StopOffset);r.StopZ=r.BackZ[p.Elements-1]+r.StopOffset;}
   else{s=rear[r.StopGap].Copy();s.Move(r.StopOffset);r.StopZ=r.BackZ[r.StopGap]+r.StopOffset;}
   r.StopA=s.A;r.StopB=s.B;
   r.EntrancePupilPosition=Math.Abs(s.A)>1e-10?s.B/s.A:Double.NaN;
   r.NominalStopRadius=Math.Abs(s.A)*p.EntrancePupil/2;
   r.StopRadius=r.NominalStopRadius*r.StopScale;return s;
  }
  static void Build(Input p,Result r,double[] x){
   int n=p.Elements;double f=Math.Abs(p.Efl),z=0;
   r.Ct=new double[n];r.Gaps=new double[n-1];r.Bend=new double[n];r.Powers=new double[n];
   r.C1=new double[n];r.C2=new double[n];r.FrontZ=new double[n];r.BackZ=new double[n];r.Radius=new double[n];
   Mat m=new Mat(),group=null;Mat[] front=new Mat[n],back=new Mat[n],after=new Mat[n];
   for(int i=0;i<n;i++){
    r.Ct[i]=x[2*n+i]*f;r.Bend[i]=x[n+i];r.Powers[i]=x[i]/f;
    if(i<n-1)r.Gaps[i]=x[3*n+i]*f;
    double nm=r.N[i]-1;r.C1[i]=r.Powers[i]*(1+r.Bend[i])/(2*nm);
    double den=nm-nm*nm/r.N[i]*r.Ct[i]*r.C1[i];
    r.C2[i]=Math.Abs(den)>1e-10?(nm*r.C1[i]-r.Powers[i])/den:1e6/f;
    r.FrontZ[i]=z;front[i]=m.Copy();m.Ref(nm*r.C1[i]);m.Move(r.Ct[i]/r.N[i]);z+=r.Ct[i];
    r.BackZ[i]=z;back[i]=m.Copy();m.Ref(-nm*r.C2[i]);after[i]=m.Copy();
    if(p.Relay&&i==p.Group1-1)group=m.Copy();
    if(i<n-1){m.Move(r.Gaps[i]);z+=r.Gaps[i];}
   }
   r.Matrix=new double[]{m.A,m.B,m.C,m.D};r.Efl=Math.Abs(m.C)>1e-12?-1/m.C:Double.NaN;
   r.Back=Math.Abs(m.C)>1e-12?-m.A/m.C:Double.NaN;r.Ttl=z+r.TargetBack;
   r.IntermediateTarget=p.Relay?r.Gaps[p.Group1-1]*.5:0;
   r.IntermediateAfterGroup=p.Relay&&Math.Abs(group.C)>1e-12?-group.A/group.C:Double.NaN;
   r.IntermediateResidual=p.Relay?group.A+r.IntermediateTarget*group.C:0;
   r.Cost=Sqr((m.C+1/p.Efl)*f)+Sqr(m.A+r.TargetBack*m.C)+(p.Relay?Sqr(r.IntermediateResidual):0);
   r.ParaxialConverged=Fin(r.Cost)&&r.Cost<1e-6;
   double stopGuard=1.02*p.StopClearance;
   if(r.StopGap<0)r.StopOffset=-stopGuard;
   else if(r.StopGap>=n-1)r.StopOffset=p.ColdStop?r.TargetBack-p.StopDistance:Math.Min(r.TargetBack*.5,Math.Max(p.StopClearance,.05*f));
   else r.StopOffset=r.Gaps[r.StopGap]*p.StopFraction;
   for(int repeat=0;repeat<3;repeat++){
    StopMatrix(p,r,after,m);
    double u=Math.Tan(p.HalfField*Rad),pupil=Fin(r.EntrancePupilPosition)?r.EntrancePupilPosition:1e3*f;
    for(int i=0;i<n;i++){
     double a=Math.Abs(front[i].A)*p.EntrancePupil/2+Math.Abs(front[i].B-front[i].A*pupil)*u;
     double b=Math.Abs(back[i].A)*p.EntrancePupil/2+Math.Abs(back[i].B-back[i].A*pupil)*u;
     r.Radius[i]=Math.Max(.001,1.025*Math.Max(a,b));
     if(r.RadiusFloor!=null)r.Radius[i]=Math.Max(r.Radius[i],r.RadiusFloor[i]);
    }
    if(r.StopGap<0)r.StopOffset=Math.Min(0,SafeSag(r.C1[0],r.Radius[0]))-stopGuard;
    else if(r.StopGap>=n-1){if(!p.ColdStop)r.StopOffset=Math.Max(r.StopOffset,Math.Max(0,SafeSag(r.C2[n-1],r.Radius[n-1]))+stopGuard);}
    else{
     int i=r.StopGap;double lo=Math.Max(0,SafeSag(r.C2[i],r.Radius[i]))+stopGuard;
     double hi=r.Gaps[i]+Math.Min(0,SafeSag(r.C1[i+1],r.Radius[i+1]))-stopGuard;
     r.StopOffset=lo<=hi?Clip(r.Gaps[i]*p.StopFraction,lo,hi):.5*(lo+hi);
    }
   }
   StopMatrix(p,r,after,m);
   double abs=0,mx=0;foreach(double phi in r.Powers){abs+=Math.Abs(phi);mx=Math.Max(mx,Math.Abs(phi));}
   r.PowerConcentration=abs>0?mx/abs:1;r.PowerCancellation=abs*f;
  }
  static double[] Geometry(Input p,Result r){
   int n=p.Elements;double f=Math.Abs(p.Efl);List<double> residual=new List<double>();
   r.MinGlassThickness=Double.PositiveInfinity;r.MinAirClearance=Double.PositiveInfinity;
   r.MaxSlopeDeg=0;r.MaxThicknessRatio=0;r.MaxDiameterThicknessRatio=0;
   for(int i=0;i<n;i++){
    double cr=Math.Max(Math.Abs(r.C1[i]*r.Radius[i]),Math.Abs(r.C2[i]*r.Radius[i]));
    double slope=cr<1?Math.Asin(cr)/Rad:90+90*(cr-1);r.MaxSlopeDeg=Math.Max(r.MaxSlopeDeg,slope);
    double edge=r.Ct[i]+SafeSag(r.C2[i],r.Radius[i])-SafeSag(r.C1[i],r.Radius[i]);
    double lo=Math.Min(r.Ct[i],edge),hi=Math.Max(r.Ct[i],edge),ratio=lo>0?hi/lo:1e4;
    double dct=2*r.Radius[i]/r.Ct[i];
    r.MinGlassThickness=Math.Min(r.MinGlassThickness,lo);r.MaxThicknessRatio=Math.Max(r.MaxThicknessRatio,ratio);r.MaxDiameterThicknessRatio=Math.Max(r.MaxDiameterThicknessRatio,dct);
    residual.Add(8*Math.Max(0,(p.GlassEdgeMin*1.02-lo)/f));
    residual.Add(3*Math.Max(0,(cr-Math.Sin(p.SlopeMax*Rad)*.995)));
    residual.Add(2*Math.Max(0,(hi-p.ThicknessRatioMax*.995*lo)/f));
    residual.Add(2*Math.Max(0,(2*r.Radius[i]-p.DiameterThicknessMax*.995*r.Ct[i])/f));
    if(i<n-1){
     double rad=Math.Min(r.Radius[i],r.Radius[i+1]);
     double clearance=Math.Min(r.Gaps[i],r.Gaps[i]+SafeSag(r.C1[i+1],rad)-SafeSag(r.C2[i],rad));
     r.MinAirClearance=Math.Min(r.MinAirClearance,clearance);residual.Add(8*Math.Max(0,(p.AirEdgeMin*1.02-clearance)/f));
    }
   }
   r.StopClearanceBefore=Double.PositiveInfinity;r.StopClearanceAfter=Double.PositiveInfinity;
   if(r.StopGap<0){r.StopClearanceAfter=Math.Min(0,SafeSag(r.C1[0],r.Radius[0]))-r.StopOffset;}
   else if(r.StopGap>=n-1){r.StopClearanceBefore=r.StopOffset-Math.Max(0,SafeSag(r.C2[n-1],r.Radius[n-1]));r.StopClearanceAfter=r.TargetBack-r.StopOffset;}
   else{
    int i=r.StopGap;r.StopClearanceBefore=r.StopOffset-Math.Max(0,SafeSag(r.C2[i],r.Radius[i]));
    r.StopClearanceAfter=r.Gaps[i]+Math.Min(0,SafeSag(r.C1[i+1],r.Radius[i+1]))-r.StopOffset;
   }
   r.StopClearance=Math.Min(r.StopClearanceBefore,r.StopClearanceAfter);
   residual.Add(10*Math.Max(0,(p.StopClearance*1.02-r.StopClearance)/f));
   residual.Add(4*Math.Max(0,(p.TtlMin-r.Ttl)/f));residual.Add(4*Math.Max(0,(r.Ttl-(p.TtlMax-Math.Min(.0001*p.TtlMax,.25*(p.TtlMax-p.TtlMin))))/f));
   residual.Add(4*Math.Max(0,(Sum(r.Ct)-p.GlassSumMax)/f));
   residual.Add(2*Math.Max(0,r.PowerConcentration-p.ConcentrationMax*.995));
   residual.Add(2*Math.Max(0,(r.PowerCancellation-p.CancellationMax*.995)/p.CancellationMax));
   if(p.StrictRetrofocus)residual.Add(20*Math.Max(0,(Math.Abs(r.Efl)*1.0001-r.Back)/f));
   if(p.StrictTelephoto)residual.Add(20*Math.Max(0,(r.Ttl-Math.Abs(r.Efl)*.9999)/f));
   r.GeometryPenalty=Cost(residual.ToArray());
   r.GeometryProxyFeasible=Fin(r.GeometryPenalty)&&r.MinGlassThickness>=p.GlassEdgeMin-1e-9&&r.MinAirClearance>=p.AirEdgeMin-1e-9&&r.MaxSlopeDeg<=p.SlopeMax+1e-8&&r.MaxThicknessRatio<=p.ThicknessRatioMax+1e-8&&r.MaxDiameterThicknessRatio<=p.DiameterThicknessMax+1e-8&&r.StopClearance>=p.StopClearance-1e-9&&r.Ttl>=p.TtlMin-1e-8&&r.Ttl<=p.TtlMax+1e-8&&Sum(r.Ct)<=p.GlassSumMax+1e-8&&r.PowerConcentration<=p.ConcentrationMax+1e-9&&r.PowerCancellation<=p.CancellationMax+1e-9;
   if(p.StrictRetrofocus&&!(r.Back>Math.Abs(r.Efl)))r.GeometryProxyFeasible=false;
   if(p.StrictTelephoto&&!(r.Ttl<Math.Abs(r.Efl)))r.GeometryProxyFeasible=false;
   return residual.ToArray();
  }
  static bool Hit(ref Vec point,ref Vec dir,double vertex,double c,double n1,double n2,out double radius,out double aoi,out double bend){
   radius=0;aoi=0;bend=0;double oz=point.Z-vertex,t=Double.NaN;
   if(Math.Abs(c)<1e-12){if(dir.Z<=1e-10)return false;t=-oz/dir.Z;}
   else{
    double aa=c,bb=2*(c*(point.X*dir.X+point.Y*dir.Y+oz*dir.Z)-dir.Z),cc=c*(point.X*point.X+point.Y*point.Y+oz*oz)-2*oz;
    double disc=bb*bb-4*aa*cc;if(disc<0||!Fin(disc))return false;
    double sq=Math.Sqrt(disc),q=-.5*(bb+(bb>=0?sq:-sq));double t1=q/aa,t2=Math.Abs(q)>1e-16?cc/q:(-bb+sq)/(2*aa);
    if(t1>t2){double tmp=t1;t1=t2;t2=tmp;}
    if(t1>=-1e-9&&1-c*(oz+t1*dir.Z)>=-1e-9)t=t1;
    else if(t2>=-1e-9&&1-c*(oz+t2*dir.Z)>=-1e-9)t=t2;
   }
   if(!Fin(t)||t< -1e-8||dir.Z<=1e-10)return false;
   point=point+Math.Max(0,t)*dir;radius=Math.Sqrt(point.X*point.X+point.Y*point.Y);
   Vec normal=new Vec(-c*point.X,-c*point.Y,1-c*(point.Z-vertex));double nn=Norm(normal);if(nn<1e-10)return false;normal=(1/nn)*normal;
   double cos=Vec.Dot(dir,normal);if(cos<=1e-9)return false;aoi=Math.Acos(Clip(cos,-1,1))/Rad;
   double eta=n1/n2,k=1-eta*eta*(1-cos*cos);if(k<=0)return false;
   Vec next=eta*dir+(Math.Sqrt(k)-eta*cos)*normal;double norm=Norm(next);if(!Fin(norm)||norm<=0)return false;next=(1/norm)*next;
   bend=Math.Acos(Clip(Vec.Dot(dir,next),-1,1))/Rad;dir=next;return dir.Z>1e-9;
  }
  static bool Trace(Input p,Result r,int wave,double field,double x0,double y0,bool onlyStop,out Vec point,out Vec dir,double[] footprints,ref double maxInc,ref double maxBend,out double stopRadius,bool stopClip=false){
   double f=Math.Abs(p.Efl),theta=field*Rad,zstart=Math.Min(-2*f,r.StopZ-f);dir=new Vec(0,Math.Sin(theta),Math.Cos(theta));
   point=new Vec(x0,y0+zstart*Math.Tan(theta),zstart);stopRadius=Double.NaN;bool stopSeen=false;
   for(int i=0;i<p.Elements;i++){
    if(!stopSeen&&r.StopGap==i-1){
     double t=(r.StopZ-point.Z)/dir.Z;if(t< -1e-8||!Fin(t))return false;Vec hit=point+t*dir;stopRadius=Math.Sqrt(hit.X*hit.X+hit.Y*hit.Y);stopSeen=true;
     if(stopClip&&stopRadius>r.StopRadius*(1+1e-9)){point=hit;return false;}
     if(onlyStop){point=hit;return true;}
    }
    double n=r.NWaves[i][wave],radius,aoi,bend;
    if(!Hit(ref point,ref dir,r.FrontZ[i],r.C1[i],1,n,out radius,out aoi,out bend))return false;
    if(footprints!=null)footprints[i]=Math.Max(footprints[i],radius);maxInc=Math.Max(maxInc,aoi);maxBend=Math.Max(maxBend,bend);
    if(!Hit(ref point,ref dir,r.BackZ[i],r.C2[i],n,1,out radius,out aoi,out bend))return false;
    if(footprints!=null)footprints[i]=Math.Max(footprints[i],radius);maxInc=Math.Max(maxInc,aoi);maxBend=Math.Max(maxBend,bend);
   }
   if(!stopSeen){double t=(r.StopZ-point.Z)/dir.Z;if(t< -1e-8||!Fin(t))return false;Vec hit=point+t*dir;stopRadius=Math.Sqrt(hit.X*hit.X+hit.Y*hit.Y);if(stopClip&&stopRadius>r.StopRadius*(1+1e-9)){point=hit;return false;}if(onlyStop){point=hit;return true;}}
   return true;
  }
  static bool Aim(Input p,Result r,int wave,double field,double tx,double ty,out double x0,out double y0){
   x0=tx/r.StopA;y0=(ty-r.StopB*Math.Tan(field*Rad))/r.StopA;double f=Math.Abs(p.Efl),h=1e-5*f;
   for(int iteration=0;iteration<20;iteration++){
    Vec q,d,qx,dx,qy,dy;double a=0,b=0,s;
    if(!Trace(p,r,wave,field,x0,y0,true,out q,out d,null,ref a,ref b,out s))return false;
    // Aim substantially more accurately than the 1e-7 physical-edge inset.
    // A looser f-scaled tolerance can put a mathematically valid edge ray just
    // outside the very aperture it was aimed at and create false blocking.
    double ex=q.X-tx,ey=q.Y-ty;if(Math.Sqrt(ex*ex+ey*ey)<1e-10*Math.Max(1,f))return true;
    if(!Trace(p,r,wave,field,x0+h,y0,true,out qx,out dx,null,ref a,ref b,out s)||!Trace(p,r,wave,field,x0,y0+h,true,out qy,out dy,null,ref a,ref b,out s))return false;
    double aa=(qx.X-q.X)/h,bb=(qy.X-q.X)/h,cc=(qx.Y-q.Y)/h,dd=(qy.Y-q.Y)/h,det=aa*dd-bb*cc;if(Math.Abs(det)<1e-10)return false;
    double sx=Clip((dd*ex-bb*ey)/det,-f,f),sy=Clip((-cc*ex+aa*ey)/det,-f,f);bool moved=false;
    for(int damp=0;damp<9;damp++){
     double scale=Math.Pow(.5,damp),xx=x0-scale*sx,yy=y0-scale*sy;
     if(Trace(p,r,wave,field,xx,yy,true,out qx,out dx,null,ref a,ref b,out s)&&Sqr(qx.X-tx)+Sqr(qx.Y-ty)<ex*ex+ey*ey){x0=xx;y0=yy;moved=true;break;}
    }
    if(!moved)return false;
   }
   return false;
  }
  static double[] RayResidual(Input p,Result r,bool full,int ringsOverride=0,int anglesOverride=0){
   List<double> residual=new List<double>();double f=Math.Abs(p.Efl);
   int attempted=0,passed=0,fixedFailures=0,aimFailures=0,areaAttempted=0,areaPassed=0,stopAttempted=0,stopPassed=0;
   double[] footprints=new double[p.Elements];double maxInc=0,maxBend=0,spot2=0,minFraction=1;int spotN=0;
   double[] fs=full?p.Fields:new double[]{0,p.HalfField*.7,p.HalfField};
   int nw=full?r.NWaves[0].Length:1;
   int rings=full?(ringsOverride>0?ringsOverride:Math.Max(6,p.FullRayRings)):1;
   int angles=full?(anglesOverride>0?anglesOverride:Math.Max(32,p.FullRayAngles)):8,edgeAngles=full?angles:4;
   double axialFocus=0;int axialN=0;bool converging=true;int worstWave=p.ReferenceIndex;
   // Keep the configured EPD sampling unchanged. The physical STOP is an
   // explicitly reported design variable, constrained by its independently
   // inverse-aimed physical F-number. Each changed edge is traced anew.
   r.StopRadius=r.NominalStopRadius*r.StopScale;
   for(int w=0;w<nw;w++){
    if(full&&p.ActivityCheck!=null)p.ActivityCheck();
    int wi=full?w:(r.TrainingWave>=0?r.TrainingWave:p.ReferenceIndex);double beforeInc=maxInc;
    for(int fi=0;fi<fs.Length;fi++){
     double field=fs[fi],chiefX,chiefY,meanX=0,meanY=0;List<Vec> intercepts=new List<Vec>();
     bool chiefValid=Aim(p,r,wi,field,0,0,out chiefX,out chiefY);int thisAreaPassed=0;
     for(int ring=0;ring<rings;ring++)for(int az=0;az<angles;az++){
      double pr=Math.Sqrt((ring+.5)/rings),angle=2*Math.PI*(az+.5*(ring%2))/angles;
      double x0=chiefX+pr*Math.Cos(angle)*p.EntrancePupil/2,y0=chiefY+pr*Math.Sin(angle)*p.EntrancePupil/2;
      attempted++;areaAttempted++;Vec q=new Vec(),d=new Vec();double sr=Double.NaN,aoi=0,bend=0;double[] fp=new double[p.Elements];
      bool ok=chiefValid&&Trace(p,r,wi,field,x0,y0,false,out q,out d,fp,ref aoi,ref bend,out sr,true);
      bool blockedAtStop=!ok&&Fin(sr)&&sr>r.StopRadius*(1+1e-9);
      for(int i=0;i<p.Elements;i++)footprints[i]=Math.Max(footprints[i],fp[i]);
      if(!ok){
       if(!blockedAtStop)fixedFailures++;
       // A stopped ray is kept in the original area denominator. Its actual
       // path ends at STOP; no fictitious downstream envelope is accumulated.
       residual.Add(blockedAtStop?0:.8);residual.Add(blockedAtStop?0:.8);continue;
      }
      double distance=(r.BackZ[p.Elements-1]+r.TargetBack-q.Z)/d.Z;Vec image=q+distance*d;
      if(!Fin(image.X)||!Fin(image.Y)||distance<=0){fixedFailures++;residual.Add(.8);residual.Add(.8);continue;}
      passed++;areaPassed++;thisAreaPassed++;maxInc=Math.Max(maxInc,aoi);maxBend=Math.Max(maxBend,bend);
      intercepts.Add(image);meanX+=image.X;meanY+=image.Y;
      double ideal=p.Efl*Math.Tan(field*Rad);residual.Add(.08*image.X/f);residual.Add(.08*(image.Y-ideal)/f);
     }
     double fraction=(double)thisAreaPassed/(rings*angles);minFraction=Math.Min(minFraction,fraction);
     if(intercepts.Count>0){meanX/=intercepts.Count;meanY/=intercepts.Count;foreach(Vec im in intercepts){spot2+=Sqr(im.X-meanX)+Sqr(im.Y-meanY);spotN++;}}
     // These rays define the actual aperture edge. They are not an equal-area
     // entrance-pupil transmission estimate and never alter that denominator.
     for(int edge=0;edge<=edgeAngles;edge++){
      double radius=edge==edgeAngles?0:r.StopRadius*(1-1e-7),angle=2*Math.PI*edge/edgeAngles;
      attempted++;stopAttempted++;double x0,y0,aoi=0,bend=0,sr=Double.NaN;Vec q=new Vec(),d=new Vec();double[] fp=new double[p.Elements];
      bool ok=Aim(p,r,wi,field,radius*Math.Cos(angle),radius*Math.Sin(angle),out x0,out y0)&&Trace(p,r,wi,field,x0,y0,false,out q,out d,fp,ref aoi,ref bend,out sr,true);
      if(!ok){aimFailures++;residual.Add(.8);residual.Add(.8);continue;}
      double distance=(r.BackZ[p.Elements-1]+r.TargetBack-q.Z)/d.Z;Vec image=q+distance*d;
      if(!Fin(image.X)||!Fin(image.Y)||distance<=0){aimFailures++;residual.Add(.8);residual.Add(.8);continue;}
      passed++;stopPassed++;maxInc=Math.Max(maxInc,aoi);maxBend=Math.Max(maxBend,bend);
      for(int i=0;i<p.Elements;i++)footprints[i]=Math.Max(footprints[i],fp[i]);
      residual.Add(.03*image.X/f);residual.Add(.03*(image.Y-p.Efl*Math.Tan(field*Rad))/f);
      if(Math.Abs(field)<1e-10&&radius>0){double ud=q.X*d.X+q.Y*d.Y,dd=d.X*d.X+d.Y*d.Y;if(ud>=0||dd<1e-16)converging=false;else{axialFocus+=-ud/dd*d.Z;axialN++;}}
     }
    }
    if(maxInc>beforeInc)worstWave=wi;
   }
   for(int i=0;i<p.Elements;i++)r.Radius[i]=Math.Max(r.Radius[i],footprints[i]*1.015);
   r.MaxIncidenceDeg=maxInc;r.MaxRayBendDeg=maxBend;r.RaysAttempted=attempted;r.RaysPassed=passed;r.FixedPupilFailures=fixedFailures;r.StopAimFailures=aimFailures;
   r.PrimaryAreaAttempted=areaAttempted;r.PrimaryAreaAccepted=areaPassed;r.StopEdgeAttempted=stopAttempted;r.StopEdgeAccepted=stopPassed;r.MinAreaFraction=minFraction;
   r.RayRmsRadius=spotN>0?Math.Sqrt(spot2/spotN):Double.PositiveInfinity;r.AxialFocusDistance=axialN>0?axialFocus/axialN:Double.NaN;
   // Stop-derived axial EPD is explicitly separate from the configured
   // paraxial EPD. Native aperture and first-order validation remain mandatory.
   double ax,ay;r.PhysicalEntrancePupil=Double.NaN;r.PhysicalFNumber=Double.NaN;
   if(Aim(p,r,p.ReferenceIndex,0,r.StopRadius,0,out ax,out ay)){r.PhysicalEntrancePupil=2*Math.Sqrt(ax*ax+ay*ay);if(r.PhysicalEntrancePupil>0)r.PhysicalFNumber=Math.Abs(r.Efl)/r.PhysicalEntrancePupil;}
   bool physicalFno=Fin(r.PhysicalFNumber)&&(p.PhysicalFNumberMin<=0||r.PhysicalFNumber>=p.PhysicalFNumberMin)&&(p.PhysicalFNumberMax<=0||r.PhysicalFNumber<=p.PhysicalFNumberMax);
   r.RayScreenPassed=fixedFailures==0&&aimFailures==0&&minFraction>=p.MinAreaFraction-1e-12&&maxInc<=p.IncidenceMax+1e-8&&maxBend<=p.BendMax+1e-8&&converging&&axialN>0&&Fin(r.AxialFocusDistance)&&r.AxialFocusDistance>0&&physicalFno;
   if(full)r.TrainingWave=worstWave;
   residual.Add(4*Math.Max(0,p.MinAreaFraction-minFraction));
   residual.Add(2*Math.Max(0,(maxInc-p.IncidenceMax*.98)/90));residual.Add(2*Math.Max(0,(maxBend-p.BendMax*.98)/90));
   if(p.PhysicalFNumberMin>0)residual.Add(Fin(r.PhysicalFNumber)?2*Math.Max(0,(p.PhysicalFNumberMin-r.PhysicalFNumber)/p.PhysicalFNumberMin):1);
   if(p.PhysicalFNumberMax>0)residual.Add(Fin(r.PhysicalFNumber)?2*Math.Max(0,(r.PhysicalFNumber-p.PhysicalFNumberMax)/p.PhysicalFNumberMax):1);
   return residual.ToArray();
  }
  static ScreenCheck CaptureScreen(Result r,int rings,int angles){
   return new ScreenCheck{Rings=rings,Angles=angles,AreaAttempted=r.PrimaryAreaAttempted,AreaAccepted=r.PrimaryAreaAccepted,StopEdgeAndChiefAttempted=r.StopEdgeAttempted,StopEdgeAndChiefAccepted=r.StopEdgeAccepted,TraceFailures=r.FixedPupilFailures,AimFailures=r.StopAimFailures,MinimumAreaFraction=r.MinAreaFraction,MaximumIncidenceDeg=r.MaxIncidenceDeg,MaximumBendDeg=r.MaxRayBendDeg,PhysicalFNumber=r.PhysicalFNumber,Passed=r.RayScreenPassed};
  }
  static void FullScreen(Input p,Result r,double[] x){
   int rings=Math.Max(6,p.FullRayRings),angles=Math.Max(32,p.FullRayAngles);
   int confirmRings=Math.Max(8,rings+2),confirmAngles=Math.Max(48,angles+16);
   // Real edge footprints may require a slightly different independent AIR
   // stop position. Rebuild that position against the newly measured glass
   // profiles; no optical trace or clearance result is inherited.
   for(int settle=0;settle<4;settle++){
    Build(p,r,x);RayResidual(p,r,true,rings,angles);ScreenCheck first=CaptureScreen(r,rings,angles);
    RayResidual(p,r,true,confirmRings,confirmAngles);ScreenCheck second=CaptureScreen(r,confirmRings,confirmAngles);
    r.ScreenChecks=new ScreenCheck[]{first,second};r.RayScreenPassed=first.Passed&&second.Passed;
    r.MinAreaFraction=Math.Min(first.MinimumAreaFraction,second.MinimumAreaFraction);
    r.MaxIncidenceDeg=Math.Max(first.MaximumIncidenceDeg,second.MaximumIncidenceDeg);r.MaxRayBendDeg=Math.Max(first.MaximumBendDeg,second.MaximumBendDeg);
    Geometry(p,r);
    if(r.StopClearance>=p.StopClearance-1e-9||settle==3)break;
    r.RadiusFloor=(double[])r.Radius.Clone();
   }
  }
  static bool SearchStopAperture(Input p,Result r,double[] x){
   double[] initialFloor=r.RadiusFloor==null?null:(double[])r.RadiusFloor.Clone();
   List<double> scales=new List<double>();scales.Add(r.StopScale);
   double[] near=new double[]{1,1.0025,1.005,1.0075,1.01,1.015,1.02,1.025,1.03,1.04,1.05,1.075,1.1,.9975,.995,.99,.985,.98,.975,.95,.925,.9};
   foreach(double scale in near){if(!scales.Contains(scale))scales.Add(scale);}
   List<ApertureTrial> attempts=new List<ApertureTrial>();double best=Double.PositiveInfinity,bestScale=r.StopScale;
   foreach(double scale in scales){
    if(p.ActivityCheck!=null)p.ActivityCheck();
    r.StopScale=scale;r.RadiusFloor=initialFloor==null?null:(double[])initialFloor.Clone();FullScreen(p,r,x);
    bool accepted=r.ParaxialConverged&&r.GeometryProxyFeasible&&r.RayScreenPassed;
    attempts.Add(new ApertureTrial{Scale=scale,PhysicalFNumber=r.PhysicalFNumber,MinimumAreaFraction=r.MinAreaFraction,MinimumGlassThickness=r.MinGlassThickness,StopClearance=r.StopClearance,MaximumIncidenceDeg=r.MaxIncidenceDeg,GeometryPenalty=r.GeometryPenalty,GeometryPassed=r.GeometryProxyFeasible,RaysPassed=r.RayScreenPassed,Accepted=accepted});
    if(accepted){r.ApertureSearch=attempts.ToArray();return true;}
    // A tiny discrete area-count shortfall must not repeatedly win over an
    // aperture whose small continuous profile deficit can be repaired. This
    // only selects the next working construction; Accepted still requires
    // every unmodified geometry, ray and physical-F-number threshold.
    double penalty=50*r.GeometryPenalty+1000*Sqr(Math.Max(0,p.MinAreaFraction-r.MinAreaFraction))+20*Sqr(Math.Max(0,(r.MaxIncidenceDeg-p.IncidenceMax)/90))+20*Sqr(Math.Max(0,(r.MaxRayBendDeg-p.BendMax)/90))+.0001*Sqr(scale-1);
    if(r.MinAreaFraction<p.MinAreaFraction-1e-12)penalty+=1;
    foreach(ScreenCheck screen in r.ScreenChecks)penalty+=100*(screen.TraceFailures+screen.AimFailures);
    if(!Fin(r.PhysicalFNumber))penalty+=1e6;
    else{
     if(p.PhysicalFNumberMin>0)penalty+=100*Sqr(Math.Max(0,(p.PhysicalFNumberMin-r.PhysicalFNumber)/p.PhysicalFNumberMin));
     if(p.PhysicalFNumberMax>0)penalty+=100*Sqr(Math.Max(0,(r.PhysicalFNumber-p.PhysicalFNumberMax)/p.PhysicalFNumberMax));
    }
    if(Fin(penalty)&&penalty<best){best=penalty;bestScale=scale;}
   }
   r.StopScale=bestScale;r.RadiusFloor=initialFloor==null?null:(double[])initialFloor.Clone();FullScreen(p,r,x);r.ApertureSearch=attempts.ToArray();return false;
  }
  static double[] Residual(Input p,Result r,double[] x,bool rays){
   Build(p,r,x);List<double> y=new List<double>();double f=Math.Abs(p.Efl);
   y.Add(60*(r.Matrix[2]+1/p.Efl)*f);y.Add(40*(r.Matrix[0]+r.TargetBack*r.Matrix[2]));
   if(p.Relay)y.Add(40*r.IntermediateResidual);
   if(p.Relay&&p.ColdStop)y.Add(.15*r.StopB/f);
   if(rays)y.AddRange(RayResidual(p,r,false));
   y.AddRange(Geometry(p,r));
   for(int i=0;i<p.Elements;i++){y.Add(.0005*(x[i]-p.Weights[i]));y.Add(.0003*(x[p.Elements+i]-p.Bends[i]));}
   return y.ToArray();
  }
  static double[] Linear(double[,] a,double[] b){
   int n=b.Length;double[,] m=new double[n,n+1];for(int i=0;i<n;i++){for(int j=0;j<n;j++)m[i,j]=a[i,j];m[i,n]=b[i];}
   for(int k=0;k<n;k++){
    int pivot=k;for(int i=k+1;i<n;i++)if(Math.Abs(m[i,k])>Math.Abs(m[pivot,k]))pivot=i;if(Math.Abs(m[pivot,k])<1e-18)return null;
    if(pivot!=k)for(int j=k;j<=n;j++){double v=m[k,j];m[k,j]=m[pivot,j];m[pivot,j]=v;}
    double d=m[k,k];for(int j=k;j<=n;j++)m[k,j]/=d;
    for(int i=0;i<n;i++)if(i!=k){double s=m[i,k];for(int j=k;j<=n;j++)m[i,j]-=s*m[k,j];}
   }
   double[] x=new double[n];for(int i=0;i<n;i++)x[i]=m[i,n];return x;
  }
  static double[] Optimize(Input p,Result r,double[] initial,bool rays,int cycles){
   double[] x=(double[])initial.Clone();Limit(p,x);double[] y=Residual(p,r,x,rays);double cost=Cost(y),lambda=.003;int n=x.Length;
   for(int iter=0;iter<cycles;iter++){
    if(iter%10==0&&p.ActivityCheck!=null)p.ActivityCheck();
    r.Iterations++;int nr=y.Length;double[,] jac=new double[nr,n];
    for(int j=0;j<n;j++){
     double h=j<2*p.Elements?1e-5*(1+Math.Abs(x[j])):2e-6;double[] xp=(double[])x.Clone();xp[j]+=h;double[] yp=Residual(p,r,xp,rays);
     if(yp.Length!=nr)continue;for(int k=0;k<nr;k++)jac[k,j]=(yp[k]-y[k])/h;
    }
    double[,] aa=new double[n,n];double[] bb=new double[n];
    for(int i=0;i<n;i++){for(int k=0;k<nr;k++)bb[i]-=jac[k,i]*y[k];for(int j=0;j<n;j++)for(int k=0;k<nr;k++)aa[i,j]+=jac[k,i]*jac[k,j];aa[i,i]+=lambda*(1+aa[i,i]);}
    double[] step=Linear(aa,bb);if(step==null){lambda*=10;continue;}
    double[] xc=(double[])x.Clone();for(int j=0;j<n;j++){double mx=j<p.Elements?.75:(j<2*p.Elements?.3:.035);xc[j]+=Clip(step[j],-mx,mx);}Limit(p,xc);
    double[] yc=Residual(p,r,xc,rays);double cc=Cost(yc);
    if(cc<cost){double decrease=cost-cc;x=xc;y=yc;cost=cc;lambda=Math.Max(1e-9,lambda*.4);if(cost<1e-10||decrease<1e-14)break;}
    else{lambda=Math.Min(1e10,lambda*5);if(lambda>1e9)break;}
   }
   return x;
  }
  static Result Create(Input p,Random random,int trial,int variant){
   int n=p.Elements;double f=Math.Abs(p.Efl);
   Result r=new Result{Elements=n,Group1=p.Group1,Relay=p.Relay,ColdStop=p.ColdStop,StopGap=p.StopGap,StopDistance=p.StopDistance,StopScale=(trial==0&&p.InitialStopScale>0?p.InitialStopScale:1.0)};
   r.N=new double[n];r.NWaves=new double[n][];r.Materials=new string[n];
   for(int i=0;i<n;i++){
    int mat=p.FixedMaterials?i:(i+variant+trial)%p.Materials.Length;
    if(!p.FixedMaterials){
     if(trial==0&&p.PreferredMaterials!=null&&p.PreferredMaterials.Length==n){int preferredIndex=Array.IndexOf(p.Materials,p.PreferredMaterials[i]);if(preferredIndex>=0)mat=preferredIndex;else mat=(i+variant+trial)%p.Materials.Length;}
     else{
     string[] preferred=p.Family=="double_gauss"?new string[]{"NSSK2_SCHOTT","NSK2_SCHOTT","F5_SCHOTT","F5_SCHOTT","NSK16_SCHOTT","NSK16_SCHOTT"}:new string[0];
     if(trial%3==0&&n==6&&preferred.Length==6){int found=Array.IndexOf(p.Materials,preferred[i]);if(found>=0)mat=found;}
     else if(trial%3==1)mat=random.Next(p.Materials.Length);
     else if(trial%3==2){int best=0;double merit=-1;for(int k=0;k<p.Materials.Length;k++){double disper=Math.Abs(p.SpectralIndices[k][0]-p.SpectralIndices[k][p.SpectralIndices[k].Length-1]);double value=p.Weights[i]>0?(p.Indices[k]-1)/Math.Max(.001,disper):disper;if(value>merit){best=k;merit=value;}}mat=best;}
     }
    }
    r.N[i]=p.Indices[mat];r.NWaves[i]=(double[])p.SpectralIndices[mat].Clone();r.Materials[i]=p.Materials[mat];
   }
   double back=p.BackTarget*(trial==0?1:(.85+.3*random.NextDouble()));
   if(p.ColdStop)back=Math.Max(back,p.StopDistance+p.StopClearance+Math.Max(.5,.02*f));
   r.TargetBack=Clip(back,p.BackMin,p.BackMax);return r;
  }
  public static Result Generate(Input p,int seed,int variant){
   Random random=new Random(seed);Result best=null,diagnostic=null;double bestRank=Double.PositiveInfinity,diagnosticRank=Double.PositiveInfinity;int n=p.Elements;double f=Math.Abs(p.Efl);
   for(int trial=0;trial<p.Trials;trial++){
    if(p.ActivityCheck!=null)p.ActivityCheck();
    Result r=Create(p,random,trial,variant);double[] x=new double[4*n-1];
    double ctTarget=Clip(Math.Min(p.GlassSumMax*.94,n*f*.065),n*p.CtMin,n*p.CtMax);
    double ttl=Clip(p.TtlTarget*(trial==0?1:(.9+.2*random.NextDouble())),p.TtlMin,p.TtlMax);
    double gapTotal=ttl-r.TargetBack-ctTarget;
    if(gapTotal<(n-1)*p.GapMin){ctTarget=Math.Max(n*p.CtMin,ttl-r.TargetBack-(n-1)*p.GapMin);gapTotal=ttl-r.TargetBack-ctTarget;}
    double ctw=0;for(int i=0;i<n;i++)ctw+=p.Weights[i]>0?1.35:.65;
    double gapWeights=0;for(int i=0;i<n-1;i++)gapWeights+=i==p.StopGap?4:(p.Relay&&i==p.Group1-1?5:1);
    for(int i=0;i<n;i++){
     x[i]=p.Weights[i]*(trial==0?1:(.85+.3*random.NextDouble()));x[n+i]=p.Bends[i]+(trial==0?0:(random.NextDouble()-.5)*.7);
     x[2*n+i]=ctTarget/f*(p.Weights[i]>0?1.35:.65)/ctw;
     if(i<n-1)x[3*n+i]=gapTotal/f*(i==p.StopGap?4:(p.Relay&&i==p.Group1-1?5:1))/gapWeights;
    }
    bool reference=trial==0&&p.InitialCtRatios!=null&&p.InitialCtRatios.Length==n&&p.InitialGapRatios!=null&&p.InitialGapRatios.Length==n-1;
    r.InitializationOrigin=reference?"normalized_reference_shape":"randomized_family_construction";
    if(reference){
     for(int i=0;i<n;i++){x[2*n+i]=p.InitialCtRatios[i];if(i<n-1)x[3*n+i]=p.InitialGapRatios[i];}
     if(p.InitialRadiusRatios!=null&&p.InitialRadiusRatios.Length==n){r.RadiusFloor=new double[n];for(int i=0;i<n;i++)r.RadiusFloor[i]=p.InitialRadiusRatios[i]*f;}
     Limit(p,x);SearchStopAperture(p,r,x);
     if(r.ParaxialConverged&&r.GeometryProxyFeasible&&r.RayScreenPassed){r.Accepted=true;r.FailureReasons=new string[0];r.TrialsUsed=1;r.Rank=r.RayRmsRadius/f+.002*r.PowerCancellation+.01*r.PowerConcentration;return r;}
     r.InitializationOrigin="normalized_reference_shape_refined";
    }
    if(p.Relay){
     double f1=f*(ttl-r.TargetBack)/(f+r.TargetBack),obj=r.TargetBack*(ttl-r.TargetBack)/(f+r.TargetBack),f2=obj*r.TargetBack/(obj+r.TargetBack);double s1=0,s2=0;
     for(int i=0;i<n;i++)if(i<p.Group1)s1+=p.Weights[i];else s2+=p.Weights[i];
     for(int i=0;i<n;i++)x[i]=p.Weights[i]*f/(i<p.Group1?f1*s1:f2*s2);
    }
    Limit(p,x);x=Optimize(p,r,x,false,55);x=Optimize(p,r,x,true,70);
    SearchStopAperture(p,r,x);
    r.RepairLog="initial="+r.MinGlassThickness.ToString("G4")+","+r.GeometryPenalty.ToString("G4");
    // Full-field/full-spectrum footprints feed back into the construction
    // constraints. Sparse training rays must never define the released glass edge.
    for(int repair=0;repair<4&&(!r.GeometryProxyFeasible||!r.RayScreenPassed);repair++){
     r.RadiusFloor=(double[])r.Radius.Clone();
     x=Optimize(p,r,x,false,50);x=Optimize(p,r,x,true,45);
     SearchStopAperture(p,r,x);
     r.RepairLog+=";repair="+r.MinGlassThickness.ToString("G4")+","+r.GeometryPenalty.ToString("G4");
    }
    r.Accepted=r.ParaxialConverged&&r.GeometryProxyFeasible&&r.RayScreenPassed;
    List<string> fail=new List<string>();if(!r.ParaxialConverged)fail.Add("paraxial_target_residual");if(!r.GeometryProxyFeasible)fail.Add("full_aperture_geometry_or_power_limit");if(!r.RayScreenPassed)fail.Add("finite_pupil_ray_screen");r.FailureReasons=fail.ToArray();
    r.Rank=r.RayRmsRadius/f+.002*r.PowerCancellation+.01*r.PowerConcentration;
    // A completed reference repair is already a useful starting structure.
    // Return it before exploring another random trial that could consume the
    // source time slice and discard this fully checked result.
    if(reference&&r.Accepted){r.TrialsUsed=trial+1;return r;}
    double dr=100*r.Cost+10*r.GeometryPenalty+(r.RaysAttempted>0?1-(double)r.RaysPassed/r.RaysAttempted:1)+.01*r.Rank;
    if(Fin(dr)&&dr<diagnosticRank){diagnostic=r;diagnosticRank=dr;}
    if(r.Accepted&&r.Rank<bestRank){best=r;bestRank=r.Rank;}
    if(best!=null)best.TrialsUsed=trial+1;if(diagnostic!=null)diagnostic.TrialsUsed=trial+1;
    if(best!=null&&trial>=1)break;
   }
   if(best!=null)return best;
   if(diagnostic!=null)return diagnostic;
   throw new InvalidOperationException("SYNTHESIS_NO_NUMERIC_CONSTRUCTION: No finite construction was found within the bounded template trials.");
  }
 }
}
'@
    Add-Type -TypeDefinition $source -Language CSharp -ErrorAction Stop | Out-Null
}

function Get-AL2GeneratedSeeds {
    [CmdletBinding()]
    param([Parameter(Mandatory=$true)]$Spec,
          [Parameter(Mandatory=$true)][string]$OutDir,
          [ValidateRange(1,1000)][int]$Count=6,
          [ValidateRange(0,86400)][double]$TimeBudgetSeconds=0)
    $generationClock=[Diagnostics.Stopwatch]::StartNew()
    Initialize-AL2SynthesisMath
    if(-not (Get-Command Get-AL4ArchitecturePlan -ErrorAction SilentlyContinue)){
        $planner=Join-Path $PSScriptRoot 'architecture.ps1'
        if(-not [IO.File]::Exists($planner)){throw 'SYNTHESIS_ARCHITECTURE_MODULE_MISSING'}
        . $planner
    }
    $plan=Get-AL2SynthesisValue $Spec 'architecture_plan'
    if($null -eq $plan){$plan=Get-AL4ArchitecturePlan -Spec $Spec}
    $outFull=[IO.Path]::GetFullPath($OutDir);[void][IO.Directory]::CreateDirectory($outFull)
    $utf8=New-Object Text.UTF8Encoding($false)
    $diagnostics=New-Object 'Collections.Generic.List[object]'
    $diagnosticPath=Join-Path $outFull 'generation_diagnostics.json'
    if(-not [bool]$plan.supported){
        [IO.File]::WriteAllText($diagnosticPath,([pscustomobject]@{schema_version=4;architecture=$plan;accepted=0;reason=[string]$plan.reason}|ConvertTo-Json -Depth 30),$utf8)
        return @()
    }
    $minimumElements=Get-AL2SynthesisValue $Spec 'min_elements' (Get-AL2SynthesisValue $Spec 'system.min_lens_elements')
    $maximumElements=[int](Get-AL2SynthesisValue $Spec 'max_elements' 7)
    if($null -ne $minimumElements){
        $minimumElements=ConvertTo-AL2SynthesisNumber $minimumElements 'min_elements'
        if($minimumElements -lt 1 -or $minimumElements -gt 30 -or $minimumElements -ne [math]::Floor($minimumElements) -or $minimumElements -gt $maximumElements){throw 'SYNTHESIS_INVALID_ELEMENT_RANGE: min_elements must be an integer from 1 to max_elements (at most 30).'}
    }
    # A previously resolved plan can outlive a GUI minimum-count change. Check
    # its concrete templates again; the serialized plan is not an exemption.
    $planChoices=@($plan.candidates|Where-Object{($null -eq $minimumElements -or [int]$_.elements -ge $minimumElements) -and [int]$_.elements -le $maximumElements})
    if($planChoices.Count -eq 0){
        [IO.File]::WriteAllText($diagnosticPath,([pscustomobject]@{schema_version=4;architecture=$plan;accepted=0;requested_min_elements=$minimumElements;requested_max_elements=$maximumElements;reason='No resolved construction template satisfies the requested min/max element range.';invalid_attempts_exported=$false}|ConvertTo-Json -Depth 30),$utf8)
        return @()
    }
    $efl=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $Spec 'efl_mm') 'efl_mm';$f=[math]::Abs($efl)
    $epdValue=Get-AL2SynthesisValue $Spec 'entrance_pupil_mm'
    if($null -eq $epdValue){$fno=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $Spec 'f_number') 'f_number';if($fno -le 0){throw 'SYNTHESIS_INVALID_FNUMBER'};$epdValue=$f/$fno}
    $epd=ConvertTo-AL2SynthesisNumber $epdValue 'entrance_pupil_mm'
    $physicalFRange=Get-AL4SynthesisFNumberRange -Spec $Spec
    $halfField=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $Spec 'half_field_deg') 'half_field_deg'
    if($f -lt .1 -or $epd -le 0 -or $halfField -lt 0 -or $halfField -ge 70){throw 'SYNTHESIS_INVALID_SCALE_APERTURE_FIELD'}
    $wavelengths=@((Get-AL2SynthesisValue $Spec 'wavelengths_nm' @())|ForEach-Object{ConvertTo-AL2SynthesisNumber $_ 'wavelengths_nm'})
    if($wavelengths.Count -lt 1 -or $wavelengths.Count -gt 21 -or @($wavelengths|Where-Object{$_ -le 0}).Count){throw 'SYNTHESIS_INVALID_SPECTRUM'}
    $reference=[int](Get-AL2SynthesisValue $Spec 'reference_index' 1)
    if($reference -lt 1 -or $reference -gt $wavelengths.Count){throw 'SYNTHESIS_INVALID_REFERENCE_INDEX'}
    $materialSelection=Get-AL2SynthesisMaterialPool -Spec $Spec -WavelengthsNm ([double[]]$wavelengths) -ReferenceIndex $reference
    $fixedMaterials=[bool]$materialSelection.fixed_sequence_required
    $selected=if($fixedMaterials){@(foreach($grade in $materialSelection.fixed_material_sequence){$materialSelection.entries|Where-Object{$_.name -eq $grade}|Select-Object -First 1})}else{@($materialSelection.entries)}
    $materialNames=[string[]]@($selected|ForEach-Object{[string]$_.name});$materialN=[double[]]@($selected|ForEach-Object{[double]$_.initialization_index})
    $materialNWaves=New-Object 'double[][]' $selected.Count
    for($i=0;$i -lt $selected.Count;$i++){$materialNWaves[$i]=[double[]]$selected[$i].initialization_indices_by_wavelength}
    $spectralWeights=@((Get-AL2SynthesisValue $Spec 'spectral_weights' @())|ForEach-Object{ConvertTo-AL2SynthesisNumber $_ 'spectral_weights'})
    if($spectralWeights.Count -eq 0){$spectralWeights=@(foreach($wl in $wavelengths){1.0})}
    if($spectralWeights.Count -ne $wavelengths.Count -or @($spectralWeights|Where-Object{$_ -lt 0}).Count -gt 0 -or ($spectralWeights|Measure-Object -Sum).Sum -le 0){throw 'SYNTHESIS_INVALID_SPECTRAL_WEIGHTS'}
    $fields=@((Get-AL2SynthesisValue $Spec 'fields_deg' @())|ForEach-Object{ConvertTo-AL2SynthesisNumber $_ 'fields_deg'})
    if($fields.Count -eq 0){$fields=@(0.0,.7*$halfField,$halfField)}
    if($fields.Count -gt 41 -or @($fields|Where-Object{[math]::Abs($_) -gt $halfField+1e-8}).Count -gt 0){throw 'SYNTHESIS_INVALID_FIELDS'}
    $screenFields=[double[]]@(@(0.0)+$fields|Sort-Object -Unique)
    $mechanical=Get-AL2SynthesisValue $Spec 'mechanical';$coldRaw=Get-AL2SynthesisValue $Spec 'cold_stop'
    $baseSeed=[int](Get-AL2SynthesisValue $Spec 'search_options.random_seed' 1729)
    $trials=[math]::Max(8,[math]::Min(128,[int](Get-AL2SynthesisValue $Spec 'search_options.generation_trials_per_seed' 8)))
    # A known normalized family shape is inexpensive to re-screen. Test it
    # before spending the construction budget on broader random starts.
    $choices=@($planChoices|Where-Object{$null -ne (Get-AL2SynthesisValue $_ 'initial_reference')})+@($planChoices|Where-Object{$null -eq (Get-AL2SynthesisValue $_ 'initial_reference')})
    $results=New-Object 'Collections.Generic.List[object]'
    $maxAttempts=[math]::Min(64,[math]::Max($choices.Count,2*$Count))
    $activityAvailable=$null -ne (Get-Command Assert-AL2Active -ErrorAction SilentlyContinue)
    $generationActivity=[Action]{
        # Cancellation and the total run budget always take precedence over
        # this source-only time slice and retain their original exceptions.
        if($activityAvailable){Assert-AL2Active}
        if($TimeBudgetSeconds -gt 0 -and $generationClock.Elapsed.TotalSeconds -ge $TimeBudgetSeconds){throw 'AUTOLENS_GENERATION_SLICE'}
    }
    $interruptedReason=$null
    try {
    for($candidate=0;$candidate -lt $maxAttempts -and $results.Count -lt $Count;$candidate++){
        $generationActivity.Invoke()
        $template=$choices[$candidate%$choices.Count];$limits=$template.limits
        $synthInput=New-Object AutoLensSynthesisV4.Input
        $synthInput.Efl=$efl;$synthInput.EntrancePupil=$epd;$synthInput.HalfField=$halfField
        $synthInput.Elements=[int]$template.elements;$synthInput.Group1=[int]$template.group_elements[0]
        $synthInput.Family=[string]$template.family;$synthInput.Relay=($template.family -eq 'relay');$synthInput.ColdStop=[bool]$template.cold_stop
        $synthInput.StrictRetrofocus=([string]$template.requested_architecture -eq 'retrofocus');$synthInput.StrictTelephoto=([string]$template.requested_architecture -eq 'telephoto')
        $synthInput.Trials=$trials;$synthInput.FixedMaterials=$fixedMaterials;$synthInput.Indices=$materialN;$synthInput.Materials=$materialNames
        $synthInput.ActivityCheck=$generationActivity
        $synthInput.MinAreaFraction=[math]::Max(.98,[double](Get-AL2SynthesisValue $Spec 'image_quality.geometric_effective_ray_fraction_min' .98))
        $synthInput.PhysicalFNumberMin=[double]$physicalFRange.min
        $synthInput.PhysicalFNumberMax=[double]$physicalFRange.max
        $synthInput.FullRayRings=[math]::Max(6,2*[int](Get-AL2SynthesisValue $Spec 'search_options.ray_rings' 3))
        $synthInput.FullRayAngles=[math]::Max(32,2*[int](Get-AL2SynthesisValue $Spec 'search_options.ray_angles' 16))
        $synthInput.SpectralIndices=$materialNWaves;$synthInput.ReferenceIndex=$reference-1;$synthInput.Fields=$screenFields
        $synthInput.Weights=[double[]]$template.power_weights;$synthInput.Bends=[double[]]$template.bending_targets
        $referenceShape=Get-AL2SynthesisValue $template 'initial_reference'
        if($null -ne $referenceShape){$synthInput.InitialCtRatios=[double[]]$referenceShape.center_thickness_ratios;$synthInput.InitialGapRatios=[double[]]$referenceShape.air_gap_ratios;$synthInput.InitialRadiusRatios=[double[]]$referenceShape.clear_radius_ratios;$synthInput.PreferredMaterials=[string[]]$referenceShape.preferred_materials;$synthInput.InitialStopScale=[double](Get-AL2SynthesisValue $referenceShape 'physical_stop_initial_scale' 1.0)}
        $synthInput.StopGap=[int]$template.stop_gap_index;$synthInput.StopFraction=[double]$template.stop_fraction
        $synthInput.TtlMin=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'ttl_mm.min' (.5*$f)) 'ttl_mm.min'
        $synthInput.TtlMax=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'ttl_mm.max' (2.5*$f)) 'ttl_mm.max'
        $synthInput.TtlTarget=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'ttl_mm.target' ([double]$template.ttl_to_efl_target*$f)) 'ttl_mm.target'
        $synthInput.BackMin=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'last_refracting_vertex_to_image_mm.min' (.15*$f)) 'last_refracting_vertex_to_image_mm.min'
        $synthInput.BackMax=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'last_refracting_vertex_to_image_mm.max' (1.6*$f)) 'last_refracting_vertex_to_image_mm.max'
        $synthInput.BackTarget=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'last_refracting_vertex_to_image_mm.target' ([double]$template.back_to_efl_target*$f)) 'last_refracting_vertex_to_image_mm.target'
        if($synthInput.StrictRetrofocus){$synthInput.BackMin=[math]::Max($synthInput.BackMin,1.0001*$f);$synthInput.BackTarget=[math]::Max($synthInput.BackTarget,1.05*$f)}
        if($synthInput.StrictTelephoto){$synthInput.TtlMax=[math]::Min($synthInput.TtlMax,.9999*$f);$synthInput.TtlTarget=[math]::Min($synthInput.TtlTarget,.90*$f)}
        $synthInput.CtMin=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'element_center_thickness_mm.min' ([math]::Max(.15,.02*$f))) 'element_center_thickness_mm.min'
        $synthInput.CtMax=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'element_center_thickness_mm.max' ([math]::Max(2.0,.20*$f))) 'element_center_thickness_mm.max'
        $synthInput.GlassSumMax=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'total_glass_center_thickness_max_mm' ($synthInput.Elements*[math]::Max(.75,.12*$f))) 'total_glass_center_thickness_max_mm'
        $synthInput.GapMin=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'adjacent_lens_center_air_gap_mm.min' ([math]::Max(.05,.006*$f))) 'adjacent_lens_center_air_gap_mm.min'
        $synthInput.GapMax=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'adjacent_lens_center_air_gap_mm.max' ([math]::Max(2.0,.35*$f))) 'adjacent_lens_center_air_gap_mm.max'
        $synthInput.GlassEdgeMin=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'element_full_aperture_thickness_min_mm' ([math]::Min(.5,$synthInput.CtMin))) 'element_full_aperture_thickness_min_mm'
        $synthInput.CtMin=[math]::Max($synthInput.CtMin,$synthInput.GlassEdgeMin)
        $synthInput.AirEdgeMin=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'adjacent_lens_full_aperture_air_clearance_min_mm' ([math]::Min(.05,$synthInput.GapMin))) 'adjacent_lens_full_aperture_air_clearance_min_mm'
        $synthInput.SlopeMax=[double]$limits.max_surface_slope_deg;$synthInput.IncidenceMax=[double]$limits.max_incidence_angle_deg;$synthInput.BendMax=[double]$limits.max_ray_bend_deg
        $synthInput.ConcentrationMax=[double]$limits.max_power_concentration_ratio;$synthInput.CancellationMax=[double]$limits.max_power_cancellation_ratio
        $synthInput.ThicknessRatioMax=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'element_max_to_min_thickness_ratio_max' 10) 'element_max_to_min_thickness_ratio_max'
        $synthInput.DiameterThicknessMax=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $mechanical 'effective_diameter_to_center_thickness_ratio_max' 30) 'effective_diameter_to_center_thickness_ratio_max'
        $synthInput.StopClearance=[double]$limits.min_stop_clearance_mm
        if($synthInput.ColdStop){
            $synthInput.StopDistance=ConvertTo-AL2SynthesisNumber (Get-AL2SynthesisValue $coldRaw 'stop_to_focal_plane_mm.target' (.25*$f)) 'stop_to_focal_plane_mm.target'
            $synthInput.StopClearance=[math]::Max($synthInput.StopClearance,[double](Get-AL2SynthesisValue $coldRaw 'last_powered_surface_to_stop_clearance_min_mm' 0))
        }
        if($synthInput.TtlMin -le 0 -or $synthInput.TtlMax -lt $synthInput.TtlMin -or $synthInput.BackMin -le 0 -or $synthInput.BackMax -lt $synthInput.BackMin -or $synthInput.CtMin -le 0 -or $synthInput.CtMax -lt $synthInput.CtMin -or $synthInput.GapMin -le 0 -or $synthInput.GapMax -lt $synthInput.GapMin -or $synthInput.GlassSumMax -lt $synthInput.Elements*$synthInput.CtMin -or $synthInput.ThicknessRatioMax -lt 1 -or $synthInput.DiameterThicknessMax -le 0){throw 'SYNTHESIS_INVALID_MECHANICAL_BOUNDS'}
        $seed=[int](([long]$baseSeed+104729*[long]$candidate)%2147483647)
        try{$solved=[AutoLensSynthesisV4.Solver]::Generate($synthInput,$seed,$candidate)}catch{
            if($_.Exception.ToString() -match 'AUTOLENS_(CANCELLED|BUDGET)'){$interruptedReason='AUTOLENS_'+$matches[1];throw $interruptedReason}
            if($_.Exception.ToString() -match 'AUTOLENS_GENERATION_SLICE'){$interruptedReason='AUTOLENS_GENERATION_SLICE';$diagnostics.Add([pscustomobject]@{template=[string]$template.id;random_seed=$seed;accepted=$false;reason=$interruptedReason;partial_numeric_result_exported=$false});break}
            $diagnostics.Add([pscustomobject]@{template=[string]$template.id;random_seed=$seed;accepted=$false;reason=[string]$_.Exception.Message});continue
        }
        if($activityAvailable){Assert-AL2Active}
        $diagnostics.Add([pscustomobject]@{template=[string]$template.id;random_seed=$seed;accepted=[bool]$solved.Accepted;failures=[string[]]$solved.FailureReasons;paraxial_residual=[double]$solved.Cost;geometry_penalty=[double]$solved.GeometryPenalty;rays_passed=[int]$solved.RaysPassed;rays_attempted=[int]$solved.RaysAttempted;fixed_pupil_failures=[int]$solved.FixedPupilFailures;stop_aim_failures=[int]$solved.StopAimFailures;primary_area_fraction_min=[double]$solved.MinAreaFraction;primary_area_attempted=[int]$solved.PrimaryAreaAttempted;primary_area_accepted=[int]$solved.PrimaryAreaAccepted;stop_edge_attempted=[int]$solved.StopEdgeAttempted;stop_edge_accepted=[int]$solved.StopEdgeAccepted;physical_f_number=[double]$solved.PhysicalFNumber;physical_stop_scale=[double]$solved.StopScale;aperture_search=@($solved.ApertureSearch);initialization_ray_screens=@($solved.ScreenChecks);max_slope_deg=[double]$solved.MaxSlopeDeg;max_incidence_deg=[double]$solved.MaxIncidenceDeg;max_bend_deg=[double]$solved.MaxRayBendDeg;min_glass_mm=[double]$solved.MinGlassThickness;min_air_mm=[double]$solved.MinAirClearance;min_stop_clearance_mm=[double]$solved.StopClearance;power_concentration=[double]$solved.PowerConcentration;power_cancellation=[double]$solved.PowerCancellation;ct=[double[]]$solved.Ct;gaps=[double[]]$solved.Gaps;radius=[double[]]$solved.Radius;c1=[double[]]$solved.C1;c2=[double[]]$solved.C2;n=[double[]]$solved.N;ttl=[double]$solved.Ttl;log=[string]$solved.RepairLog})
        # The diagnostic result can be the best failed numeric attempt. It is NEVER
        # exported as a search candidate, and therefore cannot acquire a usable badge.
        if(-not $solved.Accepted){continue}
        $family=[string]$template.id;$id='generated_{0}_{1:d3}_{2}' -f $family,($results.Count+1),$seed
        $title='AutoLens V4 '+$family+' seed '+$seed
        $rows=New-Object 'Collections.Generic.List[object]';$lensMetadata=New-Object 'Collections.Generic.List[object]';$glassIndices=New-Object 'Collections.Generic.List[int]'
        $z=0.0;$stopIndex=$null;$intermediateIndex=$null;$firstGlassShift=0.0
        if($solved.StopGap -lt 0){
            $firstGlassShift=-[double]$solved.StopOffset;$stopIndex=1
            $rows.Add([pscustomobject]@{index=1;kind='stop';element=$null;radius_mm=0.0;thickness_mm=$firstGlassShift;material='AIR';semi_diameter_mm=[double]$solved.StopRadius;z_mm=0.0});$z=$firstGlassShift
        }
        for($i=0;$i -lt $synthInput.Elements;$i++){
            $frontIndex=$rows.Count+1;$glassIndices.Add($frontIndex);$frontZ=$z
            $r1=if([math]::Abs($solved.C1[$i]) -lt 1e-14){0.0}else{1.0/$solved.C1[$i]};$r2=if([math]::Abs($solved.C2[$i]) -lt 1e-14){0.0}else{1.0/$solved.C2[$i]}
            $rows.Add([pscustomobject]@{index=$frontIndex;kind='refracting';element=$i+1;radius_mm=$r1;thickness_mm=[double]$solved.Ct[$i];material=[string]$solved.Materials[$i];semi_diameter_mm=[double]$solved.Radius[$i];z_mm=$z});$z+=$solved.Ct[$i]
            $gap=if($i -lt $synthInput.Elements-1){[double]$solved.Gaps[$i]}else{[double]$solved.TargetBack}
            $nodes=New-Object 'Collections.Generic.List[object]'
            if($synthInput.Relay -and $i -eq $synthInput.Group1-1){$nodes.Add([pscustomobject]@{offset=[double]$solved.IntermediateTarget;kind='intermediate_plane';is_stop=$false;radius=[math]::Max($solved.Radius[$i],$solved.Radius[$i+1])})}
            if($i -eq $solved.StopGap){
                $existing=@($nodes|Where-Object{[math]::Abs($_.offset-$solved.StopOffset) -lt 1e-8})
                if($existing.Count){$existing[0].is_stop=$true;$existing[0].radius=[math]::Max($existing[0].radius,$solved.StopRadius)}
                else{$nodes.Add([pscustomobject]@{offset=[double]$solved.StopOffset;kind='stop';is_stop=$true;radius=[double]$solved.StopRadius})}
            }
            $orderedNodes=@($nodes|Sort-Object offset);$firstAir=if($orderedNodes.Count){[double]$orderedNodes[0].offset}else{$gap};$backIndex=$rows.Count+1
            $rows.Add([pscustomobject]@{index=$backIndex;kind='refracting';element=$i+1;radius_mm=$r2;thickness_mm=$firstAir;material='AIR';semi_diameter_mm=[double]$solved.Radius[$i];z_mm=$z})
            $lensMetadata.Add([pscustomobject]@{element=$i+1;group=$(if($i -ge $synthInput.Group1){2}else{1});front_surface=$frontIndex;back_surface=$backIndex;front_vertex_z_mm=$frontZ;back_vertex_z_mm=$z;material=[string]$solved.Materials[$i];approximate_index=[double]$solved.N[$i];center_thickness_mm=[double]$solved.Ct[$i];clear_semi_diameter_mm=[double]$solved.Radius[$i];paraxial_element_power_per_mm=[double]$solved.Powers[$i];physical_air_gap_after_mm=$gap})
            $z+=$firstAir
            for($k=0;$k -lt $orderedNodes.Count;$k++){
                $node=$orderedNodes[$k];$idx=$rows.Count+1;$remaining=if($k+1 -lt $orderedNodes.Count){$orderedNodes[$k+1].offset-$node.offset}else{$gap-$node.offset}
                if($node.kind -eq 'intermediate_plane'){$intermediateIndex=$idx};if($node.is_stop){$stopIndex=$idx}
                $rows.Add([pscustomobject]@{index=$idx;kind=[string]$node.kind;element=$null;radius_mm=0.0;thickness_mm=[double]$remaining;material='AIR';semi_diameter_mm=[double]$node.radius;z_mm=$z});$z+=$remaining
            }
        }
        if($null -eq $stopIndex){throw 'SYNTHESIS_INTERNAL_STOP_EXPORT_ERROR'}
        $seq=New-Object 'Collections.Generic.List[string]';$seq.Add('RDM;LEN');$seq.Add("TITLE '$title'");$seq.Add('DIM M');$seq.Add('EPD '+(Format-AL2SynthesisNumber $epd))
        $seq.Add('WL '+(($wavelengths|ForEach-Object{Format-AL2SynthesisNumber $_}) -join ' '));$seq.Add('REF '+$reference);$seq.Add('WTW '+(($spectralWeights|ForEach-Object{Format-AL2SynthesisNumber $_}) -join ' '))
        $zeros=(@($fields|ForEach-Object{'0'}) -join ' ');$seq.Add('XAN '+$zeros);$seq.Add('YAN '+(($fields|ForEach-Object{Format-AL2SynthesisNumber $_}) -join ' '));foreach($v in @('VUX','VLX','VUY','VLY')){$seq.Add($v+' '+$zeros)}
        $seq.Add('SO 0 1e12')
        foreach($row in $rows){
            $line='S '+(Format-AL2SynthesisNumber $row.radius_mm)+' '+(Format-AL2SynthesisNumber $row.thickness_mm);if($row.material -ne 'AIR'){$line+=' '+$row.material};$seq.Add($line);$seq.Add(' CIR '+(Format-AL2SynthesisNumber $row.semi_diameter_mm))
            if($row.kind -ne 'refracting'){$seq.Add(' CCY 0');$seq.Add(' THC 0')};if($row.index -eq $stopIndex){$seq.Add(' STO')}
        }
        $seq.Add('SI 0 0');$seq.Add('GO');$prescription=[string](($seq -join "`r`n")+"`r`n");$path=Join-Path $outFull ($id+'.seq');[IO.File]::WriteAllText($path,$prescription,$utf8)
        $warnings=@('GENERATED_NATIVE_UNVERIFIED: Passed only the declared initialization geometry and finite spherical-ray screen; CODE V must independently verify first order, all input constraints and image quality.',
            'CATALOG_ENVIRONMENT_PENDING: All requested wavelengths use installed Sellmeier data, without temperature/pressure corrections. Native material/environment and bulk transmission validation remain required.',
            'PUPIL_CONVENTIONS: Equal-area EPD rays are centered on each field/wavelength real chief; the unchanged denominator includes STOP blocking. Physical STOP scale is a disclosed design variable within the accepted actual F-number range; both full-pupil grids, actual edge rings and full-aperture geometry are recomputed after every change. Fixed-EPD boundary rays do not define the physical-stop edge.',
            'SPHERICAL_TEMPLATE: Architecture and power signs are construction preferences; the initializer does not prove MTF performance or global optimality.')+@($materialSelection.warnings)
        $details=[pscustomobject]@{
            method='Original bounded architecture-template optimization; thick-lens ABCD, full-profile sphere geometry, vector Snell finite rays and independent air stop; no DeepLens code copied'
            version=4;family=[string]$template.family;construction_label=[string]$template.construction_label;template_id=[string]$template.id;architecture=$template;architecture_assumptions=@($plan.assumptions);random_seed=$seed;units='mm';status='initialization_screen_passed';native_verified=$false
            initialization_origin=[string]$solved.InitializationOrigin;normalized_reference=$referenceShape;reference_pass_inherited=$false;new_parameters_physically_rescreened=$true
            construction_bounds_mm=[pscustomobject]@{ttl_min=$synthInput.TtlMin;ttl_max=$synthInput.TtlMax;back_min=$synthInput.BackMin;back_max=$synthInput.BackMax;center_thickness_min=$synthInput.CtMin;center_thickness_max=$synthInput.CtMax;total_glass_max=$synthInput.GlassSumMax;air_gap_min=$synthInput.GapMin;air_gap_max=$synthInput.GapMax;full_glass_min=$synthInput.GlassEdgeMin;full_air_min=$synthInput.AirEdgeMin;stop_clearance_min=$synthInput.StopClearance}
            construction_bounds_note='Declared mechanical bounds take precedence. Unspecified axial bounds are finite initialization preferences, not newly asserted user requirements. Internal positive clearance/thickness targets include 2 percent extra margin; final screening uses the original resolved bounds.'
            material_selection=$materialSelection;requested_signed_efl_mm=$efl;approximate_signed_efl_mm=[double]$solved.Efl;paraxial_converged=[bool]$solved.ParaxialConverged;paraxial_residual_sum_squares=[double]$solved.Cost
            geometry_proxy_feasible=$true;geometry_proxy_penalty=[double]$solved.GeometryPenalty;finite_ray_screen_passed=$true;initialization_limits=$limits
            rays_attempted=[int]$solved.RaysAttempted;rays_passed=[int]$solved.RaysPassed;ray_sample_definition='Every requested field plus on-axis and every wavelength: two independent equal-area annulus grids in the unchanged full EPD around the actual chief; separate actual STOP boundary rings at radius (1-1e-7) and a chief. Both grids must pass. See initialization_ray_screens for exact rings, angles and counts. Blocked area rays retain the original denominator and terminate at STOP; final aggregate counts refer to the denser grid.'
            initialization_ray_screens=@($solved.ScreenChecks);physical_stop_scale=[double]$solved.StopScale;physical_stop_scale_search=[pscustomobject]@{method='bounded discrete aperture-design search; complete retrace and geometry check for every scale';minimum_scale=.9;maximum_scale=1.1;attempts=@($solved.ApertureSearch);nominal_epd_unchanged_mm=$epd;physical_f_number_acceptance=$physicalFRange}
            primary_area_attempted=[int]$solved.PrimaryAreaAttempted;primary_area_accepted=[int]$solved.PrimaryAreaAccepted;primary_area_fraction_min=[double]$solved.MinAreaFraction;primary_area_fraction_required=$synthInput.MinAreaFraction;physical_stop_edge_and_chief_attempted=[int]$solved.StopEdgeAttempted;physical_stop_edge_and_chief_accepted=[int]$solved.StopEdgeAccepted
            physical_stop_inferred_reference_epd_mm=[double]$solved.PhysicalEntrancePupil;physical_stop_inferred_reference_f_number=[double]$solved.PhysicalFNumber;physical_stop_f_number_range=$physicalFRange;physical_stop_inference_note='Reference-wavelength on-axis inverse aiming at the actual circular STOP edge. This is separate from nominal EFL/EPD; independent native finite-ray verification is mandatory.'
            initializer_rms_radius_mm=[double]$solved.RayRmsRadius;initializer_axial_focus_distance_mm=[double]$solved.AxialFocusDistance
            max_incidence_angle_estimate_deg=[double]$solved.MaxIncidenceDeg;max_ray_bend_estimate_deg=[double]$solved.MaxRayBendDeg;power_concentration_ratio=[double]$solved.PowerConcentration;power_cancellation_proxy_ratio=[double]$solved.PowerCancellation
            power_metric_definition='Concentration=max|element thick-lens power|/sum|powers|. Cancellation proxy=sum|element powers|*abs(EFL); includes spacing effects and is not a universal optical invariant.'
            axial_ttl_mm=[double]$solved.Ttl;last_refracting_vertex_to_image_mm=[double]$solved.TargetBack;approximate_paraxial_bfl_mm=[double]$solved.Back;group_elements=[int[]]$template.group_elements
            stop_surface=$stopIndex;first_refracting_surface=$lensMetadata[0].front_surface;first_refracting_vertex_z_mm=$firstGlassShift;last_refracting_surface=$lensMetadata[$lensMetadata.Count-1].back_surface;intermediate_surface=$intermediateIndex;image_surface=$rows.Count+1
            intermediate_after_group_mm=$(if($synthInput.Relay){[double]$solved.IntermediateAfterGroup}else{$null});intermediate_target_after_group_mm=$(if($synthInput.Relay){[double]$solved.IntermediateTarget}else{$null})
            stop_to_image_mm=[double]($solved.Ttl-$solved.StopZ);stop_clear_radius_estimate_mm=[double]$solved.StopRadius;stop_paraxial_epd_radius_mm=[double]$solved.NominalStopRadius
            stop_clearance_before_mm=$(if([double]::IsInfinity($solved.StopClearanceBefore)){$null}else{[double]$solved.StopClearanceBefore});stop_clearance_after_mm=$(if([double]::IsInfinity($solved.StopClearanceAfter)){$null}else{[double]$solved.StopClearanceAfter});stop_medium='AIR';entrance_pupil_axial_position_estimate_mm=[double]$solved.EntrancePupilPosition
            min_glass_thickness_estimate_mm=[double]$solved.MinGlassThickness;min_physical_air_clearance_estimate_mm=[double]$solved.MinAirClearance;max_surface_slope_estimate_deg=[double]$solved.MaxSlopeDeg;max_thickness_ratio_estimate=[double]$solved.MaxThicknessRatio;max_diameter_thickness_ratio_estimate=[double]$solved.MaxDiameterThicknessRatio
            profile_method='Exact center/edge extrema of coaxial spherical profiles; invalid spherical domains are rejected. Air overlap checked on common aperture; stop clearance checked against adjacent full profiles.';clear_aperture_radius_margin=1.015;iterations=[int]$solved.Iterations;generation_trials=[int]$solved.TrialsUsed
            temperature_c=Get-AL2SynthesisValue $Spec 'temperature_c';pressure_atm=Get-AL2SynthesisValue $Spec 'pressure_atm';environment_encoded=$false
            surfaces=$rows.ToArray();lenses=$lensMetadata.ToArray();physical_inter_lens_air_gaps_mm=[double[]]$solved.Gaps;reduced_angle_matrix=[double[]]$solved.Matrix;approximate_material_indices=[double[]]$solved.N;warnings=[string[]]$warnings
        }
        $results.Add([pscustomobject]@{Id=$id;Title=$title;SourceType='generated';SourcePath=[string]$path;SeqPath=[string]$path;PrescriptionText=$prescription;Elements=[int]$synthInput.Elements;Surfaces=$rows.Count;Materials=[string[]]$solved.Materials;GlassSurfaceIndices=$glassIndices.ToArray();IsAspheric=$false;SeedFNumber=$f/$epd;SeedHalfFieldDeg=$halfField;SeedWavelengthsNm=[double[]]$wavelengths;Warnings=[string[]]$warnings;PreScore=[double]$solved.Rank;RequiresDynamicVerification=$true;GenerationDetails=$details})
    }
    } catch {
        if($_.Exception.ToString() -match 'AUTOLENS_(CANCELLED|BUDGET)'){$interruptedReason='AUTOLENS_'+$matches[1];throw $interruptedReason}
        if($_.Exception.ToString() -match 'AUTOLENS_GENERATION_SLICE'){$interruptedReason='AUTOLENS_GENERATION_SLICE'}else{throw}
    } finally {
        [IO.File]::WriteAllText($diagnosticPath,([pscustomobject]@{schema_version=4;architecture=$plan;requested=$Count;accepted=$results.Count;termination_reason=$interruptedReason;termination_context=$(if($interruptedReason -eq 'AUTOLENS_GENERATION_SLICE'){'The source-generation time slice expired; completed physically screened seeds are retained, and the interrupted numeric trial is not exported.'}else{$null});local_time_budget_seconds=$TimeBudgetSeconds;local_elapsed_seconds=$generationClock.Elapsed.TotalSeconds;attempts=$diagnostics.ToArray();invalid_attempts_exported=$false}|ConvertTo-Json -Depth 40),$utf8)
    }
    return $results.ToArray()
}
