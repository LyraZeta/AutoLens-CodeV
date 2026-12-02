# AutoLens Windows GUI. Windows PowerShell 5.1; no additional runtime required.
# Dot-source this file, then call Show-AutoLensGui -Root <project directory>.

function Get-AL4GuiSourceDiagnosticText {
    param($SourceSummary)
    if($null -eq $SourceSummary){return ''}
    $reasons=@(@($SourceSummary.generation_reasons)+@($SourceSummary.generation_error)|Where-Object{-not [string]::IsNullOrWhiteSpace([string]$_)}|Select-Object -Unique -First 2)
    if($reasons.Count -eq 0){return ''}
    $text=(@($reasons|ForEach-Object{([string]$_ -replace '[\r\n]+',' ').Trim()}) -join '；')
    if($text.Length -gt 150){$text=$text.Substring(0,150)+'…'}
    return '生成诊断：'+$text+'（完整原因见报告）'
}

function Assert-AL4GuiOpticalSettings {
    param([Parameter(Mandatory=$true)]$Document,[Parameter(Mandatory=$true)][hashtable]$Values)
    $efl=ConvertTo-AL2Number $Values.efl_mm '表单焦距'
    $fno=ConvertTo-AL2Number $Values.f_number '表单 F 数' 0.000001 1000000
    $half=ConvertTo-AL2Number $Values.half_field_deg '表单半视场' 0 85
    $actualFno=ConvertTo-AL2Number (Get-AL2Setting $Document 'requirements.first_order.paraxial_f_number_derived') '请求 F 数'
    $actualEpd=ConvertTo-AL2Number (Get-AL2Setting $Document 'requirements.first_order.entrance_pupil_diameter_mm') '请求名义入瞳'
    $actualHalf=ConvertTo-AL2Number (Get-AL2Setting $Document 'requirements.first_order.design_half_field_deg') '请求半视场'
    $epd=[Math]::Abs($efl)/$fno
    if([Math]::Abs($actualFno-$fno) -gt [Math]::Max(1e-9,1e-9*$fno)) { throw '光学联动校验失败：生成请求的 F 数与当前表单不一致。' }
    if([Math]::Abs($actualEpd-$epd) -gt [Math]::Max(1e-9,1e-9*$epd)) { throw '光学联动校验失败：名义入瞳必须等于当前表单的 |焦距| / F 数。' }
    if([Math]::Abs($actualHalf-$half) -gt 1e-7) { throw '光学联动校验失败：生成请求的半视场与当前显示值不一致。' }
}

function New-ALGuiRunDirectory {
    param([string]$Root, [string]$Json)
    $runsRoot = Join-Path $Root 'runs'
    [void][IO.Directory]::CreateDirectory($runsRoot)
    $id = [guid]::NewGuid().ToString('N')
    $name = '{0}_gui_{1}' -f (Get-Date -Format 'yyyyMMdd_HHmmss_fff'), $id.Substring(0,12)
    $runDir = Join-Path $runsRoot $name
    $snapshotPath = Join-Path $runDir 'effective_request.json'
    $configPath = Join-Path $Root 'spec.json'
    $tempPath = Join-Path $Root ('.spec.' + $id + '.tmp')
    try {
        [IO.File]::WriteAllText($tempPath, $Json, (New-Object Text.UTF8Encoding($false)))
        # Refuse existing directories. Copy also refuses an existing snapshot
        # if two creators reach the same directory between their existence checks.
        $null = New-Item -Path $runDir -ItemType Directory -ErrorAction Stop
        [IO.File]::Copy($tempPath, $snapshotPath, $false)
        try {
            # On Windows this .NET Framework overload uses MoveFileEx. Retry
            # brief sharing/access conflicts between concurrent renames.
            Add-Type -AssemblyName Microsoft.VisualBasic
            for ($attempt = 0; ; $attempt++) {
                try {
                    [Microsoft.VisualBasic.FileIO.FileSystem]::MoveFile($tempPath, $configPath, $true)
                    break
                } catch [IO.IOException], [UnauthorizedAccessException] {
                    if ($attempt -ge 5) { throw }
                    Start-Sleep -Milliseconds 40
                }
            }
        } catch {
            # No worker was started. Remove only this call's snapshot and empty directory.
            [IO.File]::Delete($snapshotPath)
            [IO.Directory]::Delete($runDir)
            throw
        }
        return $runDir
    } finally {
        [IO.File]::Delete($tempPath)
    }
}

function Show-AutoLensGui {
    param(
        [Parameter(Mandatory=$true)][string]$Root,
        [string]$InitialConfig = ''
    )

    Add-Type -AssemblyName System.Windows.Forms
    Add-Type -AssemblyName System.Drawing
    [System.Windows.Forms.Application]::EnableVisualStyles()
    $Root = [System.IO.Path]::GetFullPath($Root)
    $utf8 = New-Object System.Text.UTF8Encoding($false)
    $culture = [System.Globalization.CultureInfo]::InvariantCulture
    $defaults = @{
        schema_version = 1; name = 'visible_demo'; efl_mm = 50.0; f_number = 5.0
        half_field_deg = 15.0; wavelengths_nm = @(656.3, 546.1, 486.1)
        reference_index = 2; spectral_weights = @(1, 2, 1); min_elements = $null; max_elements = 8
        max_total_length_mm = 100.0; min_back_focus_mm = 5.0
        max_rms_wavefront_waves = 2.0; max_candidates = 6; keep_top = 3
        time_budget_s = 180; codev_home = 'C:\CODEV2026'; seed_dirs = @()
        architecture = 'auto'; stop_position = 'auto'
    }
    $values = @{} + $defaults
    $loadWarning = ''
    $configPath = Join-Path $Root 'spec.json'
    $startupConfig = $InitialConfig
    if ([string]::IsNullOrWhiteSpace($startupConfig) -and (Test-Path -LiteralPath $configPath -PathType Leaf)) { $startupConfig = $configPath }

    $form = New-Object System.Windows.Forms.Form
    $form.Text = 'AutoLens · 初始结构自动搜索'
    $form.Size = New-Object System.Drawing.Size(1120, 900)
    $form.MinimumSize = New-Object System.Drawing.Size(1040, 740)
    $form.StartPosition = 'CenterScreen'
    $form.AutoScaleMode = 'Dpi'
    $form.Font = New-Object System.Drawing.Font('Microsoft YaHei UI', 9)
    $form.BackColor = [System.Drawing.Color]::FromArgb(247, 249, 252)

    $main = New-Object System.Windows.Forms.TableLayoutPanel
    $main.Dock = 'Fill'; $main.Padding = New-Object System.Windows.Forms.Padding(20)
    $main.ColumnCount = 1; $main.RowCount = 7
    foreach ($height in @(98, 42, 52)) {
        [void]$main.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', $height)))
    }
    [void]$main.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Percent', 100)))
    foreach ($height in @(48, 24, 74)) {
        [void]$main.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', $height)))
    }
    $form.Controls.Add($main)

    $heading = New-Object System.Windows.Forms.Panel
    $heading.Dock = 'Fill'
    $title = New-Object System.Windows.Forms.Label
    $title.Text = 'AutoLens'; $title.Font = New-Object System.Drawing.Font('Segoe UI', 23, [System.Drawing.FontStyle]::Bold)
    $title.Dock = 'Top'; $title.Height = 43
    $subtitle = New-Object System.Windows.Forms.Label
    $subtitle.Text = "读取设计指标 → 选择构型 → 结构硬筛选 → 优化与复核`r`n结构可用与光学通过分别报告；失败处方仅作诊断，不作为推荐初始结构。"
    $subtitle.Dock = 'Bottom'; $subtitle.Height = 47
    $subtitle.ForeColor = [System.Drawing.Color]::FromArgb(70, 82, 102)
    $heading.Controls.Add($title); $heading.Controls.Add($subtitle)
    $main.Controls.Add($heading, 0, 0)

    $presetBar = New-Object System.Windows.Forms.FlowLayoutPanel
    $presetBar.Dock = 'Fill'; $presetBar.WrapContents = $false
    $presetLabel = New-Object System.Windows.Forms.Label
    $presetLabel.Text = '载入参数'; $presetLabel.AutoSize = $true
    $presetLabel.Margin = New-Object System.Windows.Forms.Padding(0, 8, 12, 0)
    $importJson = New-Object System.Windows.Forms.Button
    $importJson.Name = 'ImportJsonButton'; $importJson.Text = '导入 JSON…'
    $importJson.Width = 120; $importJson.Height = 30
    $importDetails = New-Object System.Windows.Forms.Button
    $importDetails.Name = 'ImportDetailsButton'; $importDetails.Text = '导入说明'
    $importDetails.Width = 100; $importDetails.Height = 30; $importDetails.Enabled = $false
    $visibleButton = New-Object System.Windows.Forms.Button
    $visibleButton.Text = '可见光演示'; $visibleButton.Width = 125; $visibleButton.Height = 30
    $irButton = New-Object System.Windows.Forms.Button
    $irButton.Text = '中波红外示例'; $irButton.Width = 140; $irButton.Height = 30
    $presetNote = New-Object System.Windows.Forms.Label
    $presetNote.Text = '导入后核对参数，再点击开始。'
    $presetNote.AutoSize = $true; $presetNote.Margin = New-Object System.Windows.Forms.Padding(15, 8, 0, 0)
    $presetBar.Controls.AddRange(@($presetLabel, $importJson, $importDetails, $visibleButton, $irButton, $presetNote))
    $main.Controls.Add($presetBar, 0, 1)

    $importBanner = New-Object System.Windows.Forms.Label
    $importBanner.Name = 'ImportStatusLabel'; $importBanner.Dock = 'Fill'
    $importBanner.Padding = New-Object System.Windows.Forms.Padding(9, 5, 9, 4)
    $importBanner.Margin = New-Object System.Windows.Forms.Padding(3, 0, 9, 5)
    $importBanner.AutoEllipsis = $true
    $importBanner.BackColor = [System.Drawing.Color]::FromArgb(235, 241, 250)
    $importBanner.ForeColor = [System.Drawing.Color]::FromArgb(49, 74, 110)
    $importBanner.Text = "可导入 AutoLens 运行配置或完整设计指标 JSON。`r`n导入只更新当前表单，不自动计算，也不覆盖配置文件。"
    $main.Controls.Add($importBanner, 0, 2)

    $body = New-Object System.Windows.Forms.TableLayoutPanel
    $body.Dock = 'Fill'; $body.ColumnCount = 2; $body.RowCount = 1
    [void]$body.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 50)))
    [void]$body.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 50)))
    $main.Controls.Add($body, 0, 3)
    $boxes = @{}
    $fieldLabels = @{}
    $choices = @{
        architecture = @(
            @('auto','自动规划'), @('normal','普通成像'), @('double_gauss','双高斯'),
            @('telephoto','远摄'), @('retrofocus','反远摄'), @('relay','中继'),
            @('reflective','反射（此内核不支持）'), @('catadioptric','折反射（此内核不支持）')
        )
        stop_position = @(@('auto','自动 / 多位置候选'), @('front','前置'), @('internal','内部'), @('rear','后置'))
    }
    $tables = @()
    foreach ($caption in @('光学规格', '结构约束与搜索预算')) {
        $group = New-Object System.Windows.Forms.GroupBox
        $group.Text = $caption; $group.Dock = 'Fill'; $group.Padding = New-Object System.Windows.Forms.Padding(12)
        $group.Margin = New-Object System.Windows.Forms.Padding(3, 3, 9, 6)
        $scroll = New-Object System.Windows.Forms.Panel
        $scroll.Dock = 'Fill'; $scroll.AutoScroll = $true
        $table = New-Object System.Windows.Forms.TableLayoutPanel
        $table.Dock = 'Top'; $table.AutoSize = $true; $table.ColumnCount = 2
        [void]$table.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 51)))
        [void]$table.ColumnStyles.Add((New-Object System.Windows.Forms.ColumnStyle('Percent', 49)))
        $scroll.Controls.Add($table); $group.Controls.Add($scroll)
        $body.Controls.Add($group, $tables.Count, 0); $tables += $table
    }
    $fields = @(
        @(0, 'name', '任务名称'), @(0, 'efl_mm', '有效焦距 (mm，保留正负号)'),
        @(0, 'f_number', 'F 数'), @(0, 'half_field_deg', '半视场角 (°)，全视场为 2×'),
        @(0, 'wavelengths_nm', '波长列表 (nm)，逗号分隔'),
        @(0, 'reference_index', '参考波长序号 (从 1 开始)'),
        @(0, 'spectral_weights', '波长权重，与波长一一对应'),
        @(0, 'codev_home', 'CODE V 安装目录'),
        @(1, 'architecture', '构型选择（搜索策略）'), @(1, 'stop_position', '实体孔径光阑位置'),
        @(1, 'min_elements', '最小镜片数 (可留空)'), @(1, 'max_elements', '最大镜片数'),
        @(1, 'max_total_length_mm', '最大总长 (mm，可留空)'),
        @(1, 'min_back_focus_mm', '最小像面间隙 (mm，可留空)'),
        @(1, 'max_rms_wavefront_waves', '最大 RMS 波前 (waves，可留空)'),
        @(1, 'max_candidates', '最多试算候选数'), @(1, 'keep_top', '最多保留结果数'),
        @(1, 'time_budget_s', '计算预算 (秒)')
    )
    foreach ($field in $fields) {
        $table = $tables[[int]$field[0]]; $row = $table.RowCount; $table.RowCount++
        [void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 36)))
        $label = New-Object System.Windows.Forms.Label
        $label.Text = $field[2]; $label.Dock = 'Fill'; $label.TextAlign = 'MiddleLeft'
        if ($choices.ContainsKey([string]$field[1])) {
            $box = New-Object System.Windows.Forms.ComboBox
            $box.DropDownStyle = 'DropDownList'; $box.DisplayMember = 'Label'; $box.DropDownWidth = 300
            foreach ($choice in $choices[[string]$field[1]]) { [void]$box.Items.Add([pscustomobject]@{Value=[string]$choice[0];Label=[string]$choice[1]}) }
        } else { $box = New-Object System.Windows.Forms.TextBox }
        $box.Name = [string]$field[1]
        $box.Dock = 'Fill'; $box.Margin = New-Object System.Windows.Forms.Padding(3, 6, 0, 5)
        $boxes[$field[1]] = $box
        $fieldLabels[$field[1]] = [string]$field[2]
        $table.Controls.Add($label, 0, $row); $table.Controls.Add($box, 1, $row)
        if ([string]$field[1] -eq 'half_field_deg') {
            $previewRow=$table.RowCount; $table.RowCount++
            [void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 92)))
            $opticalPreview=New-Object System.Windows.Forms.TextBox
            $opticalPreview.Name='OpticalLinkagePreview'; $opticalPreview.ReadOnly=$true
            $opticalPreview.Multiline=$true; $opticalPreview.ScrollBars='Vertical'; $opticalPreview.Dock='Fill'
            $opticalPreview.BackColor=[System.Drawing.Color]::FromArgb(235, 243, 252)
            $opticalPreview.Margin=New-Object System.Windows.Forms.Padding(0, 3, 0, 5)
            $table.Controls.Add($opticalPreview, 0, $previewRow); $table.SetColumnSpan($opticalPreview, 2)
        }
    }
    $table = $tables[0]; $seedRow = $table.RowCount; $table.RowCount += 3
    [void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 31)))
    [void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 72)))
    [void]$table.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 38)))
    $seedLabel = New-Object System.Windows.Forms.Label
    $seedLabel.Text = '附加结构目录（每行一个，可留空）'; $seedLabel.Dock = 'Fill'; $seedLabel.TextAlign = 'MiddleLeft'
    $table.Controls.Add($seedLabel, 0, $seedRow); $table.SetColumnSpan($seedLabel, 2)
    $seedBox = New-Object System.Windows.Forms.TextBox
    $seedBox.Name = 'seed_dirs'
    $seedBox.Multiline = $true; $seedBox.ScrollBars = 'Vertical'; $seedBox.Dock = 'Fill'
    $table.Controls.Add($seedBox, 0, ($seedRow + 1)); $table.SetColumnSpan($seedBox, 2)
    $addDir = New-Object System.Windows.Forms.Button
    $addDir.Text = '添加结构目录…'; $addDir.Dock = 'Left'; $addDir.Width = 150
    $table.Controls.Add($addDir, 0, ($seedRow + 2)); $table.SetColumnSpan($addDir, 2)

    $policySummary = New-Object System.Windows.Forms.TextBox
    $policySummary.Name = 'StructurePolicySummary'; $policySummary.ReadOnly = $true
    $policySummary.Multiline = $true; $policySummary.ScrollBars = 'Vertical'
    $policySummary.Dock = 'Fill'; $policySummary.BackColor = [System.Drawing.Color]::FromArgb(242, 246, 250)
    $policySummary.Margin = New-Object System.Windows.Forms.Padding(3, 10, 0, 0)
    $t = $tables[1]; $r = $t.RowCount; $t.RowCount++
    [void]$t.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 124)))
    $t.Controls.Add($policySummary, 0, $r); $t.SetColumnSpan($policySummary, 2)
    $hint = New-Object System.Windows.Forms.Label
    $hint.Text = "最小/最大镜片数均按玻璃材料段计片；模型内保护片计入。`r`n构型与光阑选择是搜索策略，不改写原始正式指标。`r`n完整 JSON 可覆盖六项结构限制；未展开的字段全部保留。`r`n实体光阑位置不等于入瞳位置，结构可用不等于像质通过。`r`n可选阈值留空表示未单独设置；预算在计算步骤之间检查。"
    $hint.Dock = 'Fill'; $hint.ForeColor = [System.Drawing.Color]::FromArgb(77, 91, 111)
    $hint.Margin = New-Object System.Windows.Forms.Padding(3, 14, 0, 0)
    $t = $tables[1]; $r = $t.RowCount; $t.RowCount++
    [void]$t.RowStyles.Add((New-Object System.Windows.Forms.RowStyle('Absolute', 136)))
    $t.Controls.Add($hint, 0, $r); $t.SetColumnSpan($hint, 2)

    $actions = New-Object System.Windows.Forms.FlowLayoutPanel
    $actions.Dock = 'Fill'; $actions.WrapContents = $false
    $search = New-Object System.Windows.Forms.Button
    $search.Text = '开始查找初始结构'; $search.Width = 190; $search.Height = 36
    $search.BackColor = [System.Drawing.Color]::FromArgb(28, 82, 167)
    $search.ForeColor = [System.Drawing.Color]::White; $search.FlatStyle = 'Flat'
    $cancel = New-Object System.Windows.Forms.Button
    $cancel.Text = '停止后续计算'; $cancel.Width = 140; $cancel.Height = 36; $cancel.Enabled = $false
    $openReport = New-Object System.Windows.Forms.Button
    $openReport.Text = '查看结果报告'; $openReport.Width = 140; $openReport.Height = 36; $openReport.Enabled = $false
    $openFolder = New-Object System.Windows.Forms.Button
    $openFolder.Text = '打开结果目录'; $openFolder.Width = 140; $openFolder.Height = 36; $openFolder.Enabled = $false
    $actions.Controls.AddRange(@($search, $cancel, $openReport, $openFolder))
    $main.Controls.Add($actions, 0, 4)
    $progress = New-Object System.Windows.Forms.ProgressBar
    $progress.Dock = 'Fill'; $progress.Minimum = 0; $progress.Maximum = 100
    $main.Controls.Add($progress, 0, 5)
    $status = New-Object System.Windows.Forms.Label
    $status.Dock = 'Fill'; $status.Padding = New-Object System.Windows.Forms.Padding(0, 9, 0, 0)
    $status.AutoEllipsis = $true
    $statusTip = New-Object System.Windows.Forms.ToolTip
    $statusTip.AutoPopDelay = 20000; $statusTip.InitialDelay = 400
    $status.Text = "就绪。载入指标后，可在指定预算内进行搜索。`r`n$loadWarning"
    $main.Controls.Add($status, 0, 6)

    $state = [pscustomobject]@{
        Active = $false; Process = $null; RunDir = ''; ReportPath = ''; TerminalState = ''
        CancelRequested = $false; Values = $values; LastStatus = $null
        ImportResult = $null; ImportApplying = $false
        AutoFieldBinding = $false; OpticsUpdating = $false; ImageFieldDiameterMm = $null
    }
    $runsRoot = Join-Path $Root 'runs'
    if (Test-Path -LiteralPath $runsRoot) {
        $latest = Get-ChildItem -LiteralPath $runsRoot -Directory | Where-Object { Test-Path -LiteralPath (Join-Path $_.FullName 'report.html') } | Sort-Object LastWriteTime -Descending | Select-Object -First 1
        if ($latest) {
            $state.RunDir = $latest.FullName
            $state.ReportPath = Join-Path $latest.FullName 'report.html'
            $openReport.Enabled = $true; $openFolder.Enabled = $true
            $status.Text = "就绪。可查看上次结果，也可修改参数开始新一轮检索。`r`n$loadWarning"
        }
    }
    $getFieldValue = {
        param([string]$Key)
        if ($choices.ContainsKey($Key)) {
            if ($null -eq $boxes[$Key].SelectedItem) { return '' }
            return [string]$boxes[$Key].SelectedItem.Value
        }
        return $boxes[$Key].Text.Trim()
    }.GetNewClosure()
    $setFieldValue = {
        param([string]$Key,[string]$Value)
        if ($choices.ContainsKey($Key)) {
            $index=-1
            for ($i=0; $i -lt $boxes[$Key].Items.Count; $i++) { if ([string]$boxes[$Key].Items[$i].Value -eq $Value) { $index=$i; break } }
            if ($index -lt 0 -and $Key -eq 'architecture' -and $Value -eq 'fisheye') {
                $index=$boxes[$Key].Items.Add([pscustomobject]@{Value='fisheye';Label='鱼眼（仅保留导入，暂无模板）'})
            }
            if ($index -lt 0) { throw ('不能在表单中显示结构策略：'+$Key+'='+$Value) }
            $boxes[$Key].SelectedIndex=$index
        } else { $boxes[$Key].Text=$Value }
    }.GetNewClosure()
    $readValues = {
        $cfg=@{}
        foreach ($key in $boxes.Keys) {
            $valueText=[string](& $getFieldValue $key)
            if ([string]::IsNullOrWhiteSpace($valueText)) { $cfg[$key]=$null }
            elseif ($key -in @('wavelengths_nm','spectral_weights')) { $cfg[$key]=@($valueText -split '[,;，；\s]+' | Where-Object { $_ }) }
            else { $cfg[$key]=$valueText }
        }
        $cfg.seed_dirs=@($seedBox.Lines | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
        return $cfg
    }.GetNewClosure()
    $fill = {
        param($source)
        foreach ($key in $boxes.Keys) {
            if ($key -in @('wavelengths_nm', 'spectral_weights')) { $boxes[$key].Text = @($source[$key]) -join ', ' }
            else { & $setFieldValue $key ([Convert]::ToString($source[$key], $culture)) }
        }
        $seedBox.Text = @($source['seed_dirs']) -join [Environment]::NewLine
    }.GetNewClosure()
    & $fill $values
    $refreshOptics = {
        $efl=0.0; $fno=0.0; $half=0.0
        $eflValid=[double]::TryParse($boxes.efl_mm.Text.Trim(), [Globalization.NumberStyles]::Float, $culture, [ref]$efl)
        $eflValid=$eflValid -and $efl -ne 0 -and -not [double]::IsNaN($efl) -and -not [double]::IsInfinity($efl)
        $fnoValid=[double]::TryParse($boxes.f_number.Text.Trim(), [Globalization.NumberStyles]::Float, $culture, [ref]$fno)
        $fnoValid=$fnoValid -and $fno -gt 0 -and -not [double]::IsNaN($fno) -and -not [double]::IsInfinity($fno)
        if ($state.AutoFieldBinding -and $eflValid -and $null -ne $state.ImageFieldDiameterMm) {
            $autoHalf=[Math]::Atan(([double]$state.ImageFieldDiameterMm/2.0)/[Math]::Abs($efl))*180.0/[Math]::PI
            $state.OpticsUpdating=$true
            try { $boxes.half_field_deg.Text=$autoHalf.ToString('G15',$culture) }
            finally { $state.OpticsUpdating=$false }
        }
        $lines=@()
        if ($eflValid -and $fnoValid) {
            $epd=[Math]::Abs($efl)/$fno
            if ([double]::IsNaN($epd) -or [double]::IsInfinity($epd)) { $lines+='名义 EPD：请检查焦距和 F 数范围。' }
            else { $lines+=('名义 EPD = '+$epd.ToString('G12',$culture)+' mm（|'+$efl.ToString('G12',$culture)+'| / F'+$fno.ToString('G12',$culture)+'）') }
        } else { $lines+='名义 EPD = |焦距| / F 数；请填写有效数值。' }
        $halfValid=[double]::TryParse($boxes.half_field_deg.Text.Trim(), [Globalization.NumberStyles]::Float, $culture, [ref]$half)
        $halfValid=$halfValid -and $half -ge 0 -and $half -le 85 -and -not [double]::IsNaN($half)
        if ($state.AutoFieldBinding) {
            $lines+=('保持设计像面 φ'+([double]$state.ImageFieldDiameterMm).ToString('G12',$culture)+' mm；各指定像高重新换算场角。')
        } elseif ($null -ne $state.ImageFieldDiameterMm) {
            $lines+='已切换为手动场角；修改焦距不再自动保持像面尺寸。'
        } else { $lines+='角度输入模式；没有匹配的设计像面尺寸用于自动联动。' }
        if ($halfValid) { $lines+=('半视场 '+$half.ToString('G12',$culture)+'°；全视场 '+(2.0*$half).ToString('G12',$culture)+'°。') }
        if ($state.AutoFieldBinding) { $lines+='手动修改半视场可切换角度模式；实体 STOP/F 数另由实光线验证。' }
        else { $lines+='名义 EPD 与实体 STOP 区分；实体 F 数另由实光线验证。' }
        $opticalPreview.Text=$lines -join [Environment]::NewLine
    }.GetNewClosure()
    $refreshPolicy = {
        & $refreshOptics
        try {
            $previewArgs=@{SourceDocument=$null;Values=(& $readValues);Root=$Root;PreserveImageHeight=[bool]$state.AutoFieldBinding}
            if ($null -ne $state.ImportResult) { $previewArgs.SourceDocument=$state.ImportResult.SourceDocument; $previewArgs.SourcePath=[string]$state.ImportResult.SourcePath }
            $document=New-AutoLensRunDocument @previewArgs
            Assert-AL4GuiOpticalSettings -Document $document -Values $previewArgs.Values
            $request=ConvertTo-AL2Request -Document $document -SourcePath $configPath
            $plan=$request.Spec.architecture_plan
            if (-not $plan.supported) { $policySummary.Text='结构策略尚不可执行：'+[string]$plan.reason; return }
            $lines=@(('规划构型：'+[string]$plan.family+'；光阑：'+[string]$plan.stop_position))
            if ($null -ne $request.Spec.min_elements) {
                $lines+=('用户片数硬约束 '+[string]$request.Spec.min_elements+'–'+[string]$request.Spec.max_elements+'；所有候选均需满足。')
            } else { $lines+='规划最少片数仅是生成偏好；已有处方仍须满足用户最大片数。' }
            $templateCounts=@($plan.candidates | ForEach-Object { if ($null -ne $_.elements) { [int]$_.elements } } | Sort-Object -Unique)
            if ($templateCounts.Count -gt 0) { $lines+=('当前实际生成模板片数：'+($templateCounts -join ' / ')+'。') }
            $limits=$plan.limits
            $lines+=('曲面斜率 ≤ '+[string]$limits.max_surface_slope_deg+'°；入射角 ≤ '+[string]$limits.max_incidence_angle_deg+'°；光线偏折 ≤ '+[string]$limits.max_ray_bend_deg+'°')
            $lines+=('功率集中 ≤ '+[string]$limits.max_power_concentration_ratio+'；正负抵消 ≤ '+[string]$limits.max_power_cancellation_ratio+'；光阑净空 ≥ '+[string]$limits.min_stop_clearance_mm+' mm')
            if (-not $request.Spec.structure.enabled) { $lines+='额外工程偏好已关闭；基础几何及完整光束证据门禁仍执行。' }
            $policySummary.Text=$lines -join [Environment]::NewLine
        } catch {
            $policySummary.Text='结构策略预览：'+$_.Exception.Message
            $opticalPreview.AppendText([Environment]::NewLine+'本轮参数尚未通过完整校验：'+$_.Exception.Message)
        }
    }.GetNewClosure()

    $pendingFields = {
        $pending = @()
        foreach ($field in $fields) {
            $key = [string]$field[1]
            if ($key -in @('min_elements', 'max_rms_wavefront_waves', 'min_back_focus_mm', 'max_total_length_mm')) { continue }
            if ([string]::IsNullOrWhiteSpace($boxes[$key].Text)) { $pending += $fieldLabels[$key] }
        }
        return ,$pending
    }.GetNewClosure()
    $refreshImport = {
        if ($state.ImportApplying -or $state.OpticsUpdating) { return }
        & $refreshPolicy
        $hasImport = $null -ne $state.ImportResult
        $importDetails.Enabled = $hasImport -and -not $state.Active
        if (-not $hasImport) {
            foreach ($box in $boxes.Values) { $box.BackColor = [System.Drawing.SystemColors]::Window }
            $importBanner.BackColor = [System.Drawing.Color]::FromArgb(235, 241, 250)
            $importBanner.ForeColor = [System.Drawing.Color]::FromArgb(49, 74, 110)
            $importBanner.Text = "可导入 AutoLens 运行配置或完整设计指标 JSON。`r`n导入只更新当前表单，不自动计算，也不覆盖配置文件。"
            $search.Enabled = -not $state.Active
            return
        }
        $result = $state.ImportResult
        $warnings = @($result.Warnings | Where-Object { -not [string]::IsNullOrWhiteSpace([string]$_) })
        $pending = & $pendingFields
        foreach ($key in $boxes.Keys) {
            $box = $boxes[$key]
            $missingRequired = [string]::IsNullOrWhiteSpace($box.Text) -and $key -notin @('min_elements', 'max_rms_wavefront_waves', 'min_back_focus_mm', 'max_total_length_mm')
            $box.BackColor = if ($missingRequired) { [System.Drawing.Color]::FromArgb(255, 248, 217) } else { [System.Drawing.SystemColors]::Window }
        }
        $headingText = '已导入 {0} · {1} · 已识别 {2} 项' -f [IO.Path]::GetFileName([string]$result.SourcePath), [string]$result.Format, @($result.ImportedFields).Count
        $notes = @()
        if ($pending.Count -gt 0) { $notes += ('待补齐：' + ($pending -join '、')) }
        if ($pending.Count -gt 0 -or $warnings.Count -gt 0) {
            if ($warnings.Count -gt 0) { $notes += ('完整指标已保留；另有 {0} 项说明，可查看“导入说明”' -f $warnings.Count) }
            $importBanner.BackColor = [System.Drawing.Color]::FromArgb(255, 247, 224)
            $importBanner.ForeColor = [System.Drawing.Color]::FromArgb(125, 79, 15)
        } else {
            $notes += '完整指标已载入；点击“开始查找初始结构”后生成本轮请求并搜索'
            $importBanner.BackColor = [System.Drawing.Color]::FromArgb(233, 246, 238)
            $importBanner.ForeColor = [System.Drawing.Color]::FromArgb(35, 102, 65)
        }
        $importBanner.Text = $headingText + [Environment]::NewLine + ($notes -join '；')
        $search.Enabled = (-not $state.Active -and $pending.Count -eq 0)
    }.GetNewClosure()

    # Parsing and text formatting finish before any live field is changed.
    # This block is also used by -Mode Gui -Config and never saves or runs a search.
    $importFile = {
        param([Parameter(Mandatory=$true)][string]$Path)
        if ($state.Active) { throw '计算期间不能导入配置。请等待本轮结束。' }
        $inherited = @{} + $defaults
        if (-not [string]::IsNullOrWhiteSpace($boxes.codev_home.Text)) { $inherited.codev_home = $boxes.codev_home.Text.Trim() }
        $inherited.seed_dirs = @($seedBox.Lines | ForEach-Object { $_.Trim() } | Where-Object { $_ } | Select-Object -Unique)
        foreach ($key in @('max_candidates', 'keep_top')) {
            $n = 0
            if ([int]::TryParse($boxes[$key].Text.Trim(), [ref]$n) -and $n -gt 0) { $inherited[$key] = $n }
        }
        $budget = 0.0
        if ([double]::TryParse($boxes.time_budget_s.Text.Trim(), [Globalization.NumberStyles]::Float, $culture, [ref]$budget) -and $budget -gt 0 -and -not [double]::IsInfinity($budget) -and -not [double]::IsNaN($budget)) { $inherited.time_budget_s = $budget }
        $result = Read-AutoLensGuiConfig -Path $Path -Defaults $inherited
        if ($null -eq $result -or $result.Values -isnot [hashtable]) { throw '配置解析器返回了无效结果。' }
        $binding = Get-AL2DesignImageFieldBinding -Spec $result.Request.Spec
        $texts = @{}
        foreach ($key in $boxes.Keys) {
            if (-not $result.Values.ContainsKey($key)) { throw "配置解析结果缺少表单字段：$key" }
            if ($null -eq $result.Values[$key]) { $texts[$key] = '' }
            elseif ($key -in @('wavelengths_nm', 'spectral_weights')) {
                $texts[$key] = (@($result.Values[$key]) | ForEach-Object { [Convert]::ToString($_, $culture) }) -join ', '
            } else { $texts[$key] = [Convert]::ToString($result.Values[$key], $culture) }
        }
        $seedsText = @($result.Values['seed_dirs']) -join [Environment]::NewLine
        $oldTexts = @{}; foreach ($key in $boxes.Keys) { $oldTexts[$key] = [string](& $getFieldValue $key) }
        $oldSeeds = $seedBox.Text; $oldValues = $state.Values; $oldResult = $state.ImportResult
        $oldBinding = $state.AutoFieldBinding; $oldDiameter = $state.ImageFieldDiameterMm
        $state.ImportApplying = $true; $body.SuspendLayout()
        try {
            foreach ($key in $boxes.Keys) { & $setFieldValue $key $texts[$key] }
            $seedBox.Text = $seedsText
            $state.Values = @{} + $result.Values
            $state.ImportResult = $result
            $state.AutoFieldBinding = [bool]$binding.available
            $state.ImageFieldDiameterMm = if ($binding.available) { [double]$binding.diameter_mm } else { $null }
        } catch {
            foreach ($key in $boxes.Keys) { & $setFieldValue $key $oldTexts[$key] }
            $seedBox.Text = $oldSeeds; $state.Values = $oldValues; $state.ImportResult = $oldResult
            $state.AutoFieldBinding = $oldBinding; $state.ImageFieldDiameterMm = $oldDiameter
            throw
        } finally { $body.ResumeLayout(); $state.ImportApplying = $false }
        & $refreshImport
        $status.Text = '已载入参数。当前表单尚未写入 spec.json，也未启动计算。'
    }.GetNewClosure()
    foreach ($key in $boxes.Keys) {
        $fieldKey=[string]$key
        $boxes[$fieldKey].Add_TextChanged({
            if ($state.Active -or $state.ImportApplying -or $state.OpticsUpdating) { return }
            if ($fieldKey -eq 'half_field_deg') { $state.AutoFieldBinding=$false }
            & $refreshImport
        }.GetNewClosure())
    }

    $importJson.Add_Click({
        if ($state.Active) { return }
        $dialog = New-Object System.Windows.Forms.OpenFileDialog
        $dialog.Title = '导入 AutoLens 运行配置或完整设计指标'
        $dialog.Filter = 'JSON 配置 (*.json)|*.json|所有文件 (*.*)|*.*'
        $dialog.InitialDirectory = $Root; $dialog.CheckFileExists = $true
        $dialog.Multiselect = $false; $dialog.RestoreDirectory = $true
        try {
            if ($dialog.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) { & $importFile $dialog.FileName }
        } catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, "配置未导入，原参数保持不变。`r`n" + $_.Exception.Message, '导入失败', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning)
        } finally { $dialog.Dispose() }
    }.GetNewClosure())
    $importDetails.Add_Click({
        if ($null -eq $state.ImportResult) { return }
        $result = $state.ImportResult
        $pending = & $pendingFields
        $lines = @(('文件：' + [string]$result.SourcePath), ('格式：' + [string]$result.Format), '')
        $lines += '当前待补齐的表单项：'
        if ($pending.Count -gt 0) { $lines += @($pending | ForEach-Object { '  • ' + $_ }) } else { $lines += '  无空白必填项；数值仍会在开始前校验。' }
        $lines += @('', '当前光学联动：', $opticalPreview.Text)
        $lines += @('', '运行方式：', '  完整设计指标会随本轮请求传入搜索与验证；表单中未展开的项目不会被丢弃。', '  最小镜片数、最大总长、像面间隙、RMS 阈值可以留空；未设阈值不等于零，也不代替文件中的其他要求。', '  最小与最大镜片数使用相同玻璃材料段计数，模型内保护片计入。重新导入可恢复符合条件的像面尺寸联动。')
        $lines += @('', '字段映射：')
        if (@($result.Mappings).Count -gt 0) { $lines += @($result.Mappings | ForEach-Object { '  • ' + $_ }) } else { $lines += '  无。' }
        $lines += @('', '映射说明与运行假设：')
        if (@($result.Warnings).Count -gt 0) { $lines += @($result.Warnings | ForEach-Object { '  • ' + $_ }) } else { $lines += '  无。' }
        if ($null -ne $result.SourceDocument) {
            $lines += @('', '导入的完整指标原文（表单修改会另行记录到本轮请求中）：', ($result.SourceDocument | ConvertTo-Json -Depth 64))
        }
        $details = New-Object System.Windows.Forms.Form
        $details.Text = '导入说明 · 参数映射与能力范围'; $details.Size = New-Object System.Drawing.Size(890, 650)
        $details.MinimumSize = New-Object System.Drawing.Size(680, 450); $details.StartPosition = 'CenterParent'
        $details.Font = $form.Font; $details.AutoScaleMode = 'Dpi'; $details.Padding = New-Object System.Windows.Forms.Padding(14)
        $text = New-Object System.Windows.Forms.TextBox
        $text.ReadOnly = $true; $text.Multiline = $true; $text.ScrollBars = 'Vertical'; $text.WordWrap = $true
        $text.Dock = 'Fill'; $text.Text = $lines -join [Environment]::NewLine
        $close = New-Object System.Windows.Forms.Button
        $close.Text = '关闭说明'; $close.Dock = 'Bottom'; $close.Height = 36; $close.DialogResult = 'OK'
        $details.Controls.Add($text); $details.Controls.Add($close); $details.CancelButton = $close; $details.AcceptButton = $close
        try { [void]$details.ShowDialog($form) } finally { $details.Dispose() }
    }.GetNewClosure())

    $visibleButton.Add_Click({
        $state.ImportApplying = $true
        try { $state.Values = @{} + $defaults; $state.ImportResult = $null; $state.AutoFieldBinding=$false; $state.ImageFieldDiameterMm=$null; & $fill $defaults }
        finally { $state.ImportApplying = $false }
        & $refreshImport
        $status.Text = '已载入可见光演示规格。请按实际需要修改；点击开始后才会运行。'
    }.GetNewClosure())
    $irButton.Add_Click({
        $ir = @{} + $defaults
        $ir.name = 'mwir_example'; $ir.efl_mm = 50.0; $ir.f_number = 2.0
        $ir.half_field_deg = 10.0; $ir.wavelengths_nm = @(4300, 3500, 2700)
        $ir.spectral_weights = @(1, 2, 1); $ir.seed_dirs = @($seedBox.Lines | Where-Object { $_.Trim() })
        $ir.codev_home = $boxes.codev_home.Text
        $state.ImportApplying = $true
        try { $state.Values = @{} + $ir; $state.ImportResult = $null; $state.AutoFieldBinding=$false; $state.ImageFieldDiameterMm=$null; & $fill $ir }
        finally { $state.ImportApplying = $false }
        & $refreshImport
        $status.Text = '已载入 2.7–4.3 μm 中波红外示例。MWIR7 完整项目请导入原 JSON；程序将在预算内搜索并报告约束缺口。'
    }.GetNewClosure())
    $addDir.Add_Click({
        $picker = New-Object System.Windows.Forms.FolderBrowserDialog
        $picker.Description = '选择包含光学初始结构的目录'; $picker.ShowNewFolderButton = $false
        try {
            if ($picker.ShowDialog($form) -eq [System.Windows.Forms.DialogResult]::OK) {
                $existing = @($seedBox.Lines | ForEach-Object { $_.Trim() } | Where-Object { $_ })
                if ($existing -notcontains $picker.SelectedPath) { $seedBox.Text = @($existing + $picker.SelectedPath) -join [Environment]::NewLine }
            }
        } finally { $picker.Dispose() }
    }.GetNewClosure())

    $search.Add_Click({
        if ($state.Active) { return }
        try {
            & $refreshOptics
            $pending = & $pendingFields
            if ($pending.Count -gt 0) { throw ('请先补齐：' + ($pending -join '、')) }
            # The request helper owns validation and optical semantics. In particular,
            # signed focal lengths and null optional limits must reach it unchanged.
            $cfg = & $readValues
            $requestArgs = @{SourceDocument=$null; Values=$cfg; Root=$Root; PreserveImageHeight=[bool]$state.AutoFieldBinding}
            if ($null -ne $state.ImportResult) {
                $requestArgs.SourceDocument = $state.ImportResult.SourceDocument
                if (-not [string]::IsNullOrWhiteSpace([string]$state.ImportResult.SourcePath)) { $requestArgs.SourcePath = [string]$state.ImportResult.SourcePath }
            }
            $runDocument = New-AutoLensRunDocument @requestArgs
            if ($null -eq $runDocument -or $runDocument.schema_version -ne 2 -or $null -eq $runDocument.requirements -or $null -eq $runDocument.search) { throw '未生成完整的 v2 搜索请求。' }
            Assert-AL4GuiOpticalSettings -Document $runDocument -Values $cfg
            $entry = Join-Path $Root 'AutoLens.ps1'
            if (-not (Test-Path -LiteralPath $entry -PathType Leaf)) { throw "未找到程序入口：$entry" }
            foreach ($p in @($Root, $entry, $configPath)) {
                if ($p -match '["\r\n]') { throw '项目路径含不支持的引号或换行。' }
            }
            $json = $runDocument | ConvertTo-Json -Depth 64
            $runDir = New-ALGuiRunDirectory -Root $Root -Json $json
            $snapshotPath = Join-Path $runDir 'effective_request.json'
            $argsText = '-NoProfile -STA -ExecutionPolicy RemoteSigned -File "{0}" -Mode Search -Config "{1}" -OutDir "{2}"' -f $entry, $snapshotPath, $runDir
            $proc = Start-Process -FilePath (Join-Path $PSHOME 'powershell.exe') -ArgumentList $argsText -WorkingDirectory $Root -WindowStyle Hidden -PassThru -RedirectStandardOutput (Join-Path $runDir 'worker.stdout.log') -RedirectStandardError (Join-Path $runDir 'worker.stderr.log')
            $state.Values = $cfg; $state.Process = $proc; $state.RunDir = $runDir
            $state.Active = $true; $state.ReportPath = ''; $state.TerminalState = ''; $state.LastStatus = $null; $state.CancelRequested = $false
            $body.Enabled = $false; $presetBar.Enabled = $false; $search.Enabled = $false
            $cancel.Enabled = $true; $openFolder.Enabled = $true; $openReport.Enabled = $false
            $openReport.Text = '查看结果报告'; $statusTip.SetToolTip($status,'')
            $progress.Style = 'Marquee'; $status.Text = '已保存完整本轮请求，正在启动搜索…'
            & $refreshImport
        } catch {
            [void][System.Windows.Forms.MessageBox]::Show($form, $_.Exception.Message, '检查输入', [System.Windows.Forms.MessageBoxButtons]::OK, [System.Windows.Forms.MessageBoxIcon]::Warning)
        }
    }.GetNewClosure())

    $cancel.Add_Click({
        if ($state.Active -and -not $state.CancelRequested) {
            try {
                [System.IO.File]::WriteAllText((Join-Path $state.RunDir 'cancel.request'), 'cancel', $utf8)
                $state.CancelRequested = $true; $cancel.Enabled = $false
                $status.Text = '已请求停止。正在完成当前计算步骤，然后保存已有候选并退出。'
            } catch { $status.Text = '无法写入停止请求：' + $_.Exception.Message }
        }
    }.GetNewClosure())
    $openFolder.Add_Click({
        if ($state.RunDir -and (Test-Path -LiteralPath $state.RunDir)) { Start-Process -FilePath 'explorer.exe' -ArgumentList ('"{0}"' -f $state.RunDir) }
    }.GetNewClosure())
    $openReport.Add_Click({
        if ($state.ReportPath -and (Test-Path -LiteralPath $state.ReportPath -PathType Leaf)) { Start-Process -FilePath $state.ReportPath }
    }.GetNewClosure())

    $phaseLabels = @{
        sourcing = '检索与生成'; startup = '启动计算'; screening = '候选评价'
        optimization = '局部优化'; refinement = '继续精修'; refining = '继续精修'
        verification = '独立复核'; finished = '已结束'; input_or_runtime = '输入或运行检查'
    }
    $formatProgress = {
        param($Snapshot)
        if ($null -eq $Snapshot) { return '' }
        $parts = @()
        $phase = [string]$Snapshot.phase
        if (-not [string]::IsNullOrWhiteSpace($phase)) {
            if ($phaseLabels.ContainsKey($phase)) { $phase = [string]$phaseLabels[$phase] }
            $parts += ('阶段：' + $phase)
        }
        $elapsed = 0.0
        if ([double]::TryParse([string]$Snapshot.elapsed_seconds, [ref]$elapsed) -and $elapsed -ge 0 -and $elapsed -lt [int]::MaxValue) {
            $whole = [long][Math]::Floor($elapsed)
            $parts += ('已用 {0}分{1:00}秒' -f [long][Math]::Floor($whole / 60.0), ($whole % 60))
        }
        $updated = [DateTimeOffset]::MinValue
        if ([DateTimeOffset]::TryParse([string]$Snapshot.updated, [ref]$updated)) { $parts += ('状态更新 ' + $updated.ToLocalTime().ToString('HH:mm:ss')) }
        if ($null -ne $Snapshot.counts) {
            foreach ($item in @(@('optimized','已优化'), @('verified','已复核'), @('usable_seed','结构可用'), @('structure_unusable','结构不可用'))) {
                $countKey = [string]$item[0]
                $countProperty = $Snapshot.counts.PSObject.Properties[$countKey]
                if ($null -ne $countProperty) { $parts += ([string]$item[1] + ' ' + [string]$countProperty.Value) }
            }
            $optical=$Snapshot.counts.PSObject.Properties['optical_feasible']
            if ($null -eq $optical) { $optical=$Snapshot.counts.PSObject.Properties['feasible'] }
            if ($null -ne $optical) { $parts+=('光学验收通过 '+[string]$optical.Value) }
        }
        return ($parts -join ' · ')
    }.GetNewClosure()
    $applySnapshot = {
        param($Snapshot)
        if ($null -eq $Snapshot) { return }
        $state.LastStatus = $Snapshot
        $progressText = & $formatProgress $Snapshot
        $messageText = if ($state.CancelRequested) { '已请求停止，等待当前计算步骤结束并保存已有候选。' } elseif ($Snapshot.message) { [string]$Snapshot.message } else { '搜索进行中…' }
        $status.Text = $messageText
        if ($progressText) { $status.Text += [Environment]::NewLine + $progressText }
        if ($Snapshot.report_path) {
            $report = [string]$Snapshot.report_path
            if (-not [System.IO.Path]::IsPathRooted($report)) { $report = Join-Path $state.RunDir $report }
            $state.ReportPath = $report
            $openReport.Enabled = Test-Path -LiteralPath $report -PathType Leaf
        }
        if ($Snapshot.total -and [double]$Snapshot.total -gt 0) {
            $progress.Style = 'Blocks'
            $cap = if ([string]$Snapshot.state -eq 'completed') { 100 } else { 99 }
            $progress.Value = [int][Math]::Max(0, [Math]::Min($cap, 100 * [double]$Snapshot.completed / [double]$Snapshot.total))
        } else { $progress.Style = 'Marquee' }
        if ([string]$Snapshot.state -in @('completed', 'failed', 'cancelled')) { $state.TerminalState = [string]$Snapshot.state }
    }.GetNewClosure()
    $readSnapshot = {
        $path = Join-Path $state.RunDir 'status.json'
        if (Test-Path -LiteralPath $path -PathType Leaf) {
            try { & $applySnapshot ([System.IO.File]::ReadAllText($path) | ConvertFrom-Json) }
            catch { } # An atomic replacement can be retried on the next tick or exit read.
        }
    }.GetNewClosure()
    $timer = New-Object System.Windows.Forms.Timer
    $timer.Interval = 700
    $timer.Add_Tick({
        if (-not $state.Active) { return }
        try {
            & $readSnapshot
            $state.Process.Refresh()
            if ($state.Process.HasExited) {
                $exitCode = $state.Process.ExitCode
                # The final status/report may have been written after the first read
                # and before HasExited became true. Read once more before freezing UI.
                & $readSnapshot
                $report = $state.ReportPath
                if ([string]::IsNullOrWhiteSpace($report) -or -not (Test-Path -LiteralPath $report -PathType Leaf)) { $report = Join-Path $state.RunDir 'report.html' }
                $openReport.Enabled = Test-Path -LiteralPath $report -PathType Leaf
                if ($openReport.Enabled) { $state.ReportPath = $report }
                $state.Active = $false; $cancel.Enabled = $false
                $body.Enabled = $true; $presetBar.Enabled = $true; $search.Enabled = $true
                $progress.Style = 'Blocks'
                if ($state.TerminalState -eq 'completed') {
                    $progress.Value = 100
                    $status.Text = '本轮搜索已结束。' + [string]$state.LastStatus.message
                } elseif ($state.TerminalState -eq 'cancelled') {
                    $status.Text = if ($openReport.Enabled) { '已停止后续计算。已保存候选和未完成项可在结果报告中查看。' } else { '已停止后续计算。已有记录可在结果目录中查看。' }
                } elseif ($state.TerminalState -eq 'failed') {
                    $status.Text = '本轮未能完成：' + [string]$state.LastStatus.message
                    if ($openReport.Enabled) { $status.Text += ' 已保存的结果可查看报告。' }
                } else {
                    $status.Text = "后台进程已退出 (代码 $exitCode)，但未报告完成。请查看结果目录中的 worker.stderr.log。"
                }
                $noCandidates=($null -ne $state.LastStatus -and $null -ne $state.LastStatus.completed -and [int]$state.LastStatus.completed -eq 0)
                if($noCandidates){
                    $summaryPath=Join-Path $state.RunDir 'source_summary.json'
                    if(Test-Path -LiteralPath $summaryPath -PathType Leaf){
                        try{
                            $diagnostic=Get-AL4GuiSourceDiagnosticText ([IO.File]::ReadAllText($summaryPath)|ConvertFrom-Json)
                            if($diagnostic){$status.Text+=[Environment]::NewLine+$diagnostic}
                        }catch{} # Keep the actual worker outcome when optional diagnostic text is unavailable.
                    }
                    if($openReport.Enabled){$openReport.Text='查看本轮诊断'}
                }
                $progressText = & $formatProgress $state.LastStatus
                if ($progressText) { $status.Text += [Environment]::NewLine + $progressText }
                $statusTip.SetToolTip($status,$status.Text)
                $state.Process.Dispose(); $state.Process = $null
                & $refreshImport
            }
        } catch { $status.Text = '读取后台状态失败：' + $_.Exception.Message }
    }.GetNewClosure())
    $form.Add_FormClosing({
        param($sender, $eventArgs)
        if ($state.Active) {
            $answer = [System.Windows.Forms.MessageBox]::Show($form, '后台计算仍在运行。关闭窗口后计算将继续，结果仍保存到结果目录。是否关闭窗口？若要停止计算，请先点“停止后续计算”。', '计算仍在运行', [System.Windows.Forms.MessageBoxButtons]::YesNo, [System.Windows.Forms.MessageBoxIcon]::Question)
            if ($answer -ne [System.Windows.Forms.DialogResult]::Yes) { $eventArgs.Cancel = $true }
        }
    }.GetNewClosure())
    if (-not [string]::IsNullOrWhiteSpace($startupConfig)) {
        try { & $importFile $startupConfig }
        catch { $status.Text = '启动配置未导入，原参数保持不变：' + $_.Exception.Message }
    }
    & $refreshImport
    $timer.Start()
    try { [void]$form.ShowDialog() }
    finally { $timer.Stop(); $timer.Dispose(); $statusTip.Dispose(); $form.Dispose() }
}
