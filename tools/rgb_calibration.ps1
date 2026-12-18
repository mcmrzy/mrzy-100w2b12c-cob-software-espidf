[CmdletBinding()]
param(
    [switch]$SelfTest,
    [switch]$SmokeTest
)

$ErrorActionPreference = 'Stop'

function ConvertFrom-CalLine([string]$Line) {
    $clean = $Line -replace '\x1B\[[0-?]*[ -/]*[@-~]', ''
    if ($clean -cmatch 'CAL ERR(?:OR)?\s+(.+)$') {
        return @{ DeviceError = $Matches[1].Trim() }
    }
    if ($clean -cnotmatch 'CAL\s+(\{.*\})\s*$') { return }
    try {
        $reading = ConvertFrom-Json -InputObject $Matches[1] -ErrorAction Stop
        $keys = @('cmd', 'ready', 'mode', 'cct', 'brightness', 'h', 's', 'l', 'r', 'g', 'b',
                  'green', 'saved_green', 'on', 'period', 'en', 'en_max', 'points',
                  'default_green', 'effective_x100', 'green_override')
        foreach ($key in $keys) {
            if ($null -eq $reading.PSObject.Properties[$key].Value) { return }
        }
        if ($reading.on.Count -ne 3 -or $reading.period -le 0) { return }
        return @{ Reading = $reading }
    } catch {
        return
    }
}

function Get-CalFrames([string]$InputBuffer) {
    $parts = $InputBuffer -split '\r\n|\r|\n'
    $complete = for ($index = 0; $index -lt $parts.Count - 1; $index++) {
        ConvertFrom-CalLine $parts[$index]
    }
    return @{
        Frames = @($complete)
        Tail = $parts[-1]
    }
}

function Get-GreenRecommendation([int[]]$Values) {
    $samples = @($Values | Where-Object { $_ -ge 1 -and $_ -le 100 } | Sort-Object)
    if ($samples.Count -lt 2) { return }
    if ($samples.Count -eq 2) {
        return [int][Math]::Round([Math]::Sqrt($samples[0] * $samples[1]),
                                 [MidpointRounding]::AwayFromZero)
    }
    return $samples[1]
}

function Get-CurveWeight($Reading, [int]$Brightness) {
    if ($null -eq $Reading) { return 16 }
    $previous = $null
    foreach ($point in $Reading.points) {
        if ($Brightness -le $point[0]) {
            if ($null -eq $previous) { return $point[1] }
            $weight = $previous[1] + ($point[1] - $previous[1]) *
                ($Brightness - $previous[0]) / ($point[0] - $previous[0])
            return [int][Math]::Floor($weight + 0.5)
        }
        $previous = $point
    }
    if ($null -ne $previous) { return $previous[1] }
    return $Reading.default_green
}

function Get-CurvePoint($Reading, [int]$Brightness) {
    foreach ($point in $Reading.points) {
        if ($point[0] -eq $Brightness) { return $point[1] }
    }
}

function Get-TargetSwatch([int]$Hue) {
    $sector = [int][Math]::Floor($Hue / 60)
    $ramp = $Hue % 60
    if ($sector % 2) { $ramp = 60 - $ramp }
    $mid = [int][Math]::Floor(([Math]::Floor(10000 * $ramp / 60) * 255 + 5000) / 10000)
    $rgb = switch ($sector) {
        0 { @(255, $mid, 0) }
        1 { @($mid, 255, 0) }
        2 { @(0, 255, $mid) }
        3 { @(0, $mid, 255) }
        4 { @($mid, 0, 255) }
        5 { @(255, 0, $mid) }
    }
    return '#{0:X2}{1:X2}{2:X2}' -f $rgb[0], $rgb[1], $rgb[2]
}

$testFrame = 'CAL {"cmd":"status","ready":true,"mode":"HSL","cct":4600,"brightness":8,"h":218,"s":100,"l":50,"r":0,"g":93,"b":255,"green":8,"saved_green":8,"on":[0,137,2359],"period":2560,"en":7,"en_max":86,"points":[[10,8],[50,20]],"default_green":16,"effective_x100":800,"green_override":false}'
if ($SelfTest) {
    $part = Get-CalFrames ("`e" + '[32mboot' + "`r`n" + 'coblux> ' + $testFrame.Substring(0, 60))
    if ($part.Frames.Count -ne 0) { throw 'Incomplete serial line parsed prematurely.' }
    $joined = Get-CalFrames ($part.Tail + $testFrame.Substring(60) + "`r`nCAL ERR range`nnext")
    if ($joined.Frames.Count -ne 2 -or $joined.Frames[0].Reading.on[1] -ne 137 -or
        $joined.Frames[1].DeviceError -ne 'range' -or $joined.Tail -ne 'next') {
        throw 'Serial frame parsing failed.'
    }
    if ($null -ne (ConvertFrom-CalLine 'CAL {"mode":"HSL"}') -or
        $null -ne (ConvertFrom-CalLine ($testFrame.Replace('CAL ', 'CAL WATCH '))) -or
        $null -ne (Get-GreenRecommendation @(5, 0, 0)) -or
        (Get-GreenRecommendation @(9, 16, 0)) -ne 12 -or
        (Get-GreenRecommendation @(36, 7, 19)) -ne 19 -or
        (Get-TargetSwatch 218) -cne '#005DFF' -or
        (Get-TargetSwatch 180) -cne '#00FFFF') {
        throw 'Calibration calculation or target swatch failed.'
    }
    $mock = (ConvertFrom-CalLine $testFrame).Reading
    if ((Get-CurveWeight $mock 1) -ne 8 -or (Get-CurveWeight $mock 30) -ne 14 -or
        (Get-CurveWeight $mock 100) -ne 20 -or (Get-CurvePoint $mock 50) -ne 20 -or
        $null -ne (Get-CurvePoint $mock 30)) {
        throw 'Brightness curve interpolation failed.'
    }
    Write-Output 'PASS: serial framing, calibration calculation, and HSL reference colors'
    return
}

Add-Type -AssemblyName System.Windows.Forms, System.Drawing
[Windows.Forms.Application]::EnableVisualStyles()

$script:port = $null
$script:buffer = ''
$script:reading = $null
$script:lastReadingAt = [DateTime]::MinValue
$script:nextPollAt = [DateTime]::MinValue
$script:pending = $null
$script:queued = $null
$script:liveRequested = $false
$script:previewDue = $null
$script:stopping = $null
$script:allowClose = $false
$script:result = $null
$script:samplesByBrightness = @{}
$script:loadingSamples = $false

$ink = [Drawing.ColorTranslator]::FromHtml('#142739')
$muted = [Drawing.ColorTranslator]::FromHtml('#536677')
$accent = [Drawing.ColorTranslator]::FromHtml('#126456')
$paper = [Drawing.ColorTranslator]::FromHtml('#FFFFFF')
$canvas = [Drawing.ColorTranslator]::FromHtml('#EDF3F4')
$form = New-Object Windows.Forms.Form
$form.Text = 'CobLux · RGB 校准'
$form.KeyPreview = $true
$form.StartPosition = 'CenterScreen'
$form.Size = New-Object Drawing.Size(940, 785)
$form.MinimumSize = New-Object Drawing.Size(940, 785)
$form.AutoScaleMode = 'Dpi'
$form.Font = New-Object Drawing.Font('Microsoft YaHei UI', 10)
$form.BackColor = $canvas
$form.ForeColor = $ink

function New-Label([string]$Caption, [int]$X, [int]$Y, [int]$Width, [int]$Height = 25) {
    $label = New-Object Windows.Forms.Label
    $label.Text = $Caption
    $label.SetBounds($X, $Y, $Width, $Height)
    $label.TextAlign = 'MiddleLeft'
    return $label
}

function New-Button([string]$Caption, [int]$X, [int]$Y, [int]$Width = 110) {
    $button = New-Object Windows.Forms.Button
    $button.Text = $Caption
    $button.SetBounds($X, $Y, $Width, 31)
    return $button
}

function New-Card([int]$X, [int]$Y, [int]$Width, [int]$Height) {
    $panel = New-Object Windows.Forms.Panel
    $panel.SetBounds($X, $Y, $Width, $Height)
    $panel.BackColor = $paper
    [void]$form.Controls.Add($panel)
    return $panel
}

function New-NumberInput([int]$Min, [int]$Initial, [int]$X, [int]$Y) {
    $inputBox = New-Object Windows.Forms.NumericUpDown
    $inputBox.Minimum = $Min
    $inputBox.Maximum = 100
    $inputBox.Value = $Initial
    $inputBox.SetBounds($X, $Y, 80, 30)
    $inputBox.TextAlign = 'Right'
    return $inputBox
}

function Initialize-Ports {
    $oldSelection = $portSelect.Text
    $portSelect.Items.Clear()
    [void]$portSelect.Items.AddRange([string[]]@([IO.Ports.SerialPort]::GetPortNames() | Sort-Object))
    if ($oldSelection) { $portSelect.Text = $oldSelection } else { $portSelect.Text = 'COM3' }
}

$heading = New-Label 'RGB 亮度分段校准' 24 14 400 38
$heading.Font = New-Object Drawing.Font('Microsoft YaHei UI', 18, [Drawing.FontStyle]::Bold)
$portSelect = New-Object Windows.Forms.ComboBox
$portSelect.SetBounds(585, 20, 84, 30)
$portSelect.MaxLength = 10
$rescan = New-Button '刷新端口' 676 17 94
$connect = New-Button '连接' 781 17 116
$form.Controls.AddRange(@($heading, $portSelect, $rescan, $connect))

$live = New-Card 24 64 873 130
$liveHeading = New-Label '设备实时状态' 16 7 180
$liveHeading.Font = New-Object Drawing.Font('Microsoft YaHei UI', 11, [Drawing.FontStyle]::Bold)
$frequencyLabel = New-Label 'RGB 频率对照' 524 7 116 29
$frequencyA = New-Button '31.25 kHz' 646 6 100
$frequencyB = New-Button '10 kHz' 752 6 100
$liveMode = New-Label '模式 —     色温 —     亮度 —' 16 36 829
$liveColor = New-Label 'HSL —     RGB —     绿色权重 —' 16 64 829
$livePwm = New-Label 'RGB 导通时间 —     EN_PWM —' 16 92 829
$livePwm.ForeColor = $muted
$live.Controls.AddRange(@($liveHeading, $frequencyLabel, $frequencyA, $frequencyB, $liveMode,
                         $liveColor, $livePwm))

$visual = New-Card 24 207 452 365
$visualHeading = New-Label '目标色样（屏幕参考）' 16 9 260
$visualHeading.Font = New-Object Drawing.Font('Microsoft YaHei UI', 11, [Drawing.FontStyle]::Bold)
$target = New-Object Windows.Forms.ComboBox
$target.DropDownStyle = 'DropDownList'
$target.SetBounds(16, 42, 420, 28)
$swatch = New-Object Windows.Forms.Panel
$swatch.SetBounds(16, 81, 420, 114)
$swatchLabel = New-Label '' 11 76 390 28
$swatch.Controls.Add($swatchLabel)
$tip = New-Label '开始试色后，调整数值会自动更新灯光。' 16 202 420
$tip.ForeColor = $muted
$brightnessCaption = New-Label '灯亮度 %' 16 240 78
$brightness = New-NumberInput 1 10 99 240
$candidateCaption = New-Label '绿色权重 %' 203 240 91
$candidate = New-NumberInput 1 16 302 240
$preview = New-Button '开始试色' 16 290 122
$record = New-Button '记录这组' 147 290 113
$off = New-Button '关灯  Esc' 269 290 167
$visual.Controls.AddRange(@($visualHeading, $target, $swatch, $tip, $brightnessCaption,
                            $brightness, $candidateCaption, $candidate, $preview, $record,
                            $off))

$results = New-Card 489 207 408 365
$sampleHeading = New-Label '当前亮度采样' 16 9 360
$sampleHeading.Font = New-Object Drawing.Font('Microsoft YaHei UI', 11, [Drawing.FontStyle]::Bold)
$sampleHint = New-Label '可直接保存当前值，记录两组可计算建议值。' 16 42 370
$sampleHint.ForeColor = $muted
$results.Controls.AddRange(@($sampleHeading, $sampleHint))
$samples = @(
    [PSCustomObject]@{ Hue = 45; Name = '黄橙'; Field = $null },
    [PSCustomObject]@{ Hue = 180; Name = '青色'; Field = $null },
    [PSCustomObject]@{ Hue = 218; Name = '蓝青'; Field = $null }
)
for ($index = 0; $index -lt $samples.Count; $index++) {
    $sample = $samples[$index]
    $row = 76 + $index * 40
    $label = New-Label ('{0}   H={1}°' -f $sample.Name, $sample.Hue) 49 $row 231
    $dot = New-Object Windows.Forms.Panel
    $dot.SetBounds(16, ($row + 5), 22, 17)
    $dot.BackColor = [Drawing.ColorTranslator]::FromHtml((Get-TargetSwatch $sample.Hue))
    $sample.Field = New-NumberInput 0 0 291 $row
    $sample.Field.AccessibleName = $sample.Name + '校准权重'
    $results.Controls.AddRange(@($label, $dot, $sample.Field))
    [void]$target.Items.Add(('{0}   H={1}°' -f $sample.Name, $sample.Hue))
}

$recommendation = New-Label '建议绿色权重  —' 16 205 369 37
$recommendation.Font = New-Object Drawing.Font('Microsoft YaHei UI', 14, [Drawing.FontStyle]::Bold)
$recommendation.ForeColor = $accent
$range = New-Label '' 16 244 373
$range.ForeColor = $muted
$tryValue = New-Button '试用建议值' 16 290 139
$save = New-Button '保存此亮度点' 169 290 152
$results.Controls.AddRange(@($recommendation, $range, $tryValue, $save))

$curveCard = New-Card 24 582 873 79
$curveTitle = New-Label '已保存的亮度点' 16 6 360
$curveTitle.Font = New-Object Drawing.Font('Microsoft YaHei UI', 11, [Drawing.FontStyle]::Bold)
$curveText = New-Label '连接后显示' 16 28 687 46
$curveText.ForeColor = $muted
$remove = New-Button '删除此亮度点' 707 24 150
$curveCard.Controls.AddRange(@($curveTitle, $curveText, $remove))

$status = New-Label '请选择端口并连接。' 24 669 873 43
$status.ForeColor = $muted
$form.Controls.Add($status)

function Update-Target {
    $sample = $samples[$target.SelectedIndex]
    $hex = Get-TargetSwatch $sample.Hue
    $swatch.BackColor = [Drawing.ColorTranslator]::FromHtml($hex)
    $swatchLabel.Text = '{0}  ·  {1}' -f $sample.Name, $hex
    $luma = 299 * [int]$swatch.BackColor.R + 587 * [int]$swatch.BackColor.G +
        114 * [int]$swatch.BackColor.B
    $swatchLabel.ForeColor = if ($luma -gt 128000) { [Drawing.Color]::Black } else { $paper }
    $candidate.Value = if ($sample.Field.Value -gt 0) { $sample.Field.Value } else {
        Get-CurveWeight $script:reading ([int]$brightness.Value)
    }
    Update-Controls
}

function Select-Brightness {
    $level = [int]$brightness.Value
    $script:loadingSamples = $true
    for ($index = 0; $index -lt $samples.Count; $index++) {
        $samples[$index].Field.Value = if ($script:samplesByBrightness.ContainsKey($level)) {
            $script:samplesByBrightness[$level][$index]
        } else { 0 }
    }
    $script:loadingSamples = $false
    $sampleHeading.Text = '{0}% 亮度采样' -f $level
    Update-Target
    Update-Recommendation
}

function Update-Recommendation {
    if ($script:loadingSamples) { return }
    $values = @($samples | ForEach-Object { [int]$_.Field.Value })
    $script:samplesByBrightness[[int]$brightness.Value] = $values
    $entered = @($values | Where-Object { $_ -gt 0 })
    $script:result = Get-GreenRecommendation $entered
    if ($null -eq $script:result) {
        $recommendation.Text = '建议绿色权重  —'
        $range.Text = ''
    } else {
        $recommendation.Text = '建议绿色权重  {0}%' -f $script:result
        $sorted = @($entered | Sort-Object)
        $method = if ($sorted.Count -eq 2) { '两组取几何平均' } else { '三组取中位数' }
        $range.Text = '{0}    样本范围 {1}%–{2}%' -f $method, $sorted[0], $sorted[-1]
    }
    Update-Controls
}

function Update-Controls {
    $connected = ($null -ne $script:port -and $script:port.IsOpen)
    $fresh = ($null -ne $script:reading -and
        ([DateTime]::UtcNow - $script:lastReadingAt).TotalSeconds -lt 2)
    $busy = ($null -ne $script:stopping -or $null -ne $script:queued -or
        ($null -ne $script:pending -and $script:pending.Kind -notin @('status', 'hold')))
    $ready = $connected -and $fresh -and $script:reading.ready -and -not $busy
    $canCompare = $ready -and $script:reading.rgb_hz -gt 0 -and $null -eq $script:previewDue
    $frequencyA.Enabled = $canCompare -and $script:reading.rgb_hz -ne 31250
    $frequencyB.Enabled = $canCompare -and $script:reading.rgb_hz -ne 10000
    $preview.Enabled = $ready -and -not $script:liveRequested
    $preview.Text = if ($script:liveRequested) { '试色中' } else { '开始试色' }
    $off.Enabled = $connected
    $tryValue.Enabled = $ready -and $null -ne $script:result
    $savedAtLevel = Get-CurvePoint $script:reading ([int]$brightness.Value)
    $save.Enabled = $ready -and
        ($script:reading.points.Count -lt 12 -or $null -ne $savedAtLevel)
    $remove.Enabled = $ready -and $null -ne $savedAtLevel
    $record.Enabled = $ready -and $script:liveRequested -and
        ($script:reading.live -or !$script:reading.live_timeout_ms) -and
        $null -eq $script:previewDue -and
        $script:reading.mode -eq 'HSL' -and $script:reading.brightness -eq $brightness.Value -and
        $script:reading.h -eq $samples[$target.SelectedIndex].Hue -and
        $script:reading.s -eq 100 -and $script:reading.l -eq 50 -and
        $script:reading.green -eq $candidate.Value
}

function Show-Reading($Reading) {
    $script:reading = $Reading
    $script:lastReadingAt = [DateTime]::UtcNow
    $mode = if ($Reading.mode -eq 'HSL') { 'RGB 混色' } else { '白光' }
    $modeNote = if ($Reading.mode -eq 'HSL') { '白光设定色温' } else { '色温' }
    $liveMode.Text = '模式 {0}     {1} {2} K     亮度 {3}%' -f
        $mode, $modeNote, $Reading.cct, $Reading.brightness
    if ($Reading.mode -eq 'HSL' -and $Reading.effective_x100 -ne $Reading.brightness * 100) {
        $liveMode.Text += '     校准参考亮度 {0:0.##}%' -f ($Reading.effective_x100 / 100)
    }
    $weightMode = if ($Reading.green_override) { '试用' } else { '自动' }
    $liveColor.Text = 'HSL {0}° / {1}% / {2}%     逻辑 RGB {3}, {4}, {5}     绿色权重 {6}%（{7}）' -f
        $Reading.h, $Reading.s, $Reading.l, $Reading.r, $Reading.g, $Reading.b,
        $Reading.green, $weightMode
    $livePwm.Text = 'RGB 导通时间 {0} / {1} / {2} ticks（周期 {3}）     EN_PWM {4} / {5} 上限' -f
        $Reading.on[0], $Reading.on[1], $Reading.on[2], $Reading.period, $Reading.en, $Reading.en_max
    if ($Reading.rgb_hz -gt 0) {
        $livePwm.Text += '     {0:0.##} kHz' -f ($Reading.rgb_hz / 1000)
    }
    $curveText.Text = if ($Reading.points.Count -gt 0) {
        (($Reading.points | ForEach-Object { '{0}% → {1}%' -f $_[0], $_[1] }) -join '  ·  ')
    } else { '尚未校准  ·  全亮度使用原权重 {0}%' -f $Reading.default_green }
    Update-Controls
}

function Disconnect-Device {
    if ($null -ne $script:port) {
        try {
            $script:port.Dispose()
        } catch {
            # A removed USB device may throw while its handle is being closed.
        } finally {
            $script:port = $null
        }
    }
    $script:buffer = ''
    $script:pending = $null
    $script:queued = $null
    $script:reading = $null
    $script:liveRequested = $false
    $script:previewDue = $null
    $script:stopping = $null
    $portSelect.Enabled = $true
    $rescan.Enabled = $true
    $connect.Text = '连接'
    $liveMode.Text = '模式 —     色温 —     亮度 —'
    $liveColor.Text = 'HSL —     RGB —     绿色权重 —'
    $livePwm.Text = 'RGB 导通时间 —     EN_PWM —'
    $curveText.Text = '连接后显示'
    Update-Controls
}

function Complete-Stop([bool]$Confirmed, [bool]$LinkLost = $false) {
    $intent = $script:stopping.Intent
    $guarded = $script:stopping.Guarded
    $script:stopping = $null
    if ($intent -in @('close', 'disconnect') -or $LinkLost) { Disconnect-Device }
    $status.Text = if ($Confirmed) {
        if ($intent -eq 'disconnect') { '灯已关，串口已断开。' } else { '灯已关。' }
    } elseif ($guarded) {
        '未收到关灯确认。试色续期已停止，灯会在约 2.5 秒后自动熄灭。'
    } else {
        '未收到关灯确认。请检查串口或使用灯的电源开关。'
    }
    if ($intent -eq 'close') {
        $script:allowClose = $true
        [void]$form.BeginInvoke([Windows.Forms.MethodInvoker]{ $form.Close() })
    } else { Update-Controls }
}

function Send-Stop([DateTime]$Now) {
    $script:stopping.NextSend = $Now.AddMilliseconds(250)
    try {
        $script:port.Write("rgb_cal restore`r")
    } catch {
        Complete-Stop $false $true
    }
}

function Stop-Preview([string]$Intent) {
    if ($null -ne $script:stopping) {
        if ($Intent -eq 'close' -or ($Intent -eq 'disconnect' -and $script:stopping.Intent -eq 'off')) {
            $script:stopping.Intent = $Intent
        }
        return
    }
    if ($null -eq $script:port) { return }
    $now = [DateTime]::UtcNow
    $guarded = $script:reading.live -or $script:pending.Kind -eq 'live'
    $script:liveRequested = $false
    $script:previewDue = $null
    $script:queued = $null
    $script:pending = $null
    $script:stopping = @{ Intent = $Intent; Deadline = $now.AddMilliseconds(1100); Guarded = $guarded }
    $status.Text = '正在关灯…'
    Send-Stop $now
    Update-Controls
}

function Queue-Command([string]$Kind, [string]$Arguments = '', [int]$Expected = 0, [int]$Level = 0) {
    $command = "rgb_cal $Kind"
    if ($Arguments) { $command += " $Arguments" }
    $script:queued = @{ Kind = $Kind; Text = $command; Expected = $Expected; Level = $Level }
    Update-Controls
}

function Receive-Frame($Frame) {
    $request = $script:pending
    if ($Frame.DeviceError) {
        if ($null -ne $script:stopping) { return }
        $script:pending = $null
        $status.Text = '设备拒绝命令 · ' + $Frame.DeviceError
        Update-Controls
        return
    }
    $firstReading = $null -eq $script:reading
    $reading = $Frame.Reading
    Show-Reading $reading
    if ($null -ne $script:stopping) {
        if ($reading.cmd -eq 'restore' -and $reading.brightness -eq 0 -and $reading.en -eq 0) {
            Complete-Stop $true
        }
        return
    }
    if ($firstReading) {
        Update-Target
        $status.Text = if ($reading.live_timeout_ms -gt 0) {
            '已连接 ' + $script:port.PortName + '。点击“开始试色”后可直接调数值。'
        } else { '已连接旧版固件。拔线自动关灯需更新固件。' }
    }
    if ($null -eq $request -or $reading.cmd -ne $request.Kind) { return }
    $script:pending = $null
    switch ($request.Kind) {
        'freq' {
            $status.Text = if ($reading.rgb_hz -eq $request.Expected -and $reading.ready) {
                '已切换至 {0:0.##} kHz。请对比同一色样。' -f ($reading.rgb_hz / 1000)
            } else { '未确认新频率，请核对设备状态。' }
        }
        { $_ -in @('live', 'preview') } {
            $status.Text = if ($reading.ready -and ($reading.live -or !$reading.live_timeout_ms) -and
                $reading.brightness -eq $request.Level -and $reading.green -eq $request.Expected) {
                '试色中。可直接保存当前值，或按 Esc 关灯。'
            } else {
                '设备未确认试色，请核对实时读数。'
            }
        }
        'hold' {
            if (!$reading.live -and $null -eq $script:previewDue) {
                $script:liveRequested = $false
                $status.Text = '试色已停止。可重新点击“开始试色”。'
            }
        }
        'point' {
            if ((Get-CurvePoint $reading $request.Level) -eq $request.Expected) {
                $status.Text = '已保存 {0}% 亮度 → {1}% 绿色权重。可切换亮度继续校准。' -f
                    $request.Level, $request.Expected
            } else {
                $status.Text = '设备未确认保存，请核对实时读数。'
            }
        }
        'remove' {
            $status.Text = if ($null -eq (Get-CurvePoint $reading $request.Level)) {
                '已删除 {0}% 亮度点。' -f $request.Level
            } else { '设备未确认删除。' }
            Update-Target
        }
    }
    Update-Controls
}

$timer = New-Object Windows.Forms.Timer
$timer.Interval = 30
function Invoke-SerialTick {
    if ($null -eq $script:port) { return }
    try {
        $script:buffer += $script:port.ReadExisting()
        $batch = Get-CalFrames $script:buffer
        $script:buffer = $batch.Tail
        if ($script:buffer.Length -gt 4096) { $script:buffer = $script:buffer.Substring($script:buffer.Length - 4096) }
        foreach ($frame in $batch.Frames) {
            Receive-Frame $frame
            if ($null -eq $script:port) { return }
        }
        $now = [DateTime]::UtcNow
        if ($null -ne $script:stopping) {
            if ($now -ge $script:stopping.Deadline) { Complete-Stop $false }
            elseif ($now -ge $script:stopping.NextSend) { Send-Stop $now }
            return
        }
        if ($null -ne $script:pending -and $now -ge $script:pending.Deadline) {
            if ($script:pending.Kind -in @('status', 'hold')) {
                $status.Text = '等待设备数据。请确认串口和支持亮度分段校准的固件。'
            } else {
                $status.Text = '命令未收到确认。请核对设备实时读数。'
            }
            $script:pending = $null
        }
        if ($null -eq $script:pending) {
            if ($null -ne $script:queued) {
                $script:pending = $script:queued
                $script:queued = $null
            } elseif ($script:liveRequested -and $null -ne $script:previewDue -and
                $now -ge $script:previewDue) {
                $level = [int]$brightness.Value
                $weight = [int]$candidate.Value
                $kind = if ($script:reading.live_timeout_ms -gt 0) { 'live' } else { 'preview' }
                $script:previewDue = $null
                $script:pending = @{
                    Kind = $kind
                    Text = ('rgb_cal {0} {1} {2} {3}' -f $kind, $samples[$target.SelectedIndex].Hue, $weight, $level)
                    Level = $level
                    Expected = $weight
                }
            } elseif ($now -ge $script:nextPollAt) {
                $kind = if ($script:liveRequested -and $script:reading.live_timeout_ms -gt 0) { 'hold' } else { 'status' }
                $script:pending = @{ Kind = $kind; Text = "rgb_cal $kind" }
            }
            if ($null -ne $script:pending) {
                $script:port.Write($script:pending.Text + "`r")
                $wait = if ($script:pending.Kind -in @('status', 'hold')) { 400 } else { 850 }
                $script:pending.Deadline = $now.AddMilliseconds($wait)
                $script:nextPollAt = $now.AddMilliseconds(300)
            }
        }
        Update-Controls
    } catch {
        $reason = $_.Exception.GetBaseException().Message
        if ($null -ne $script:stopping) { Complete-Stop $false $true }
        else {
            $guarded = $script:reading.live -or $script:pending.Kind -eq 'live'
            Disconnect-Device
            $status.Text = if ($guarded) { '串口断开。试色灯会在约 2.5 秒后自动熄灭。' }
                           else { '串口通信中断 · ' + $reason }
        }
    }
}
$timer.Add_Tick({ Invoke-SerialTick })

$rescan.Add_Click({ Initialize-Ports })
$connect.Add_Click({
    if ($null -ne $script:port) {
        if ($script:liveRequested -or $script:reading.live -or $null -ne $script:stopping) {
            Stop-Preview disconnect
        } else {
            Disconnect-Device
            $status.Text = '已断开。'
        }
        return
    }
    $name = $portSelect.Text.Trim().ToUpperInvariant()
    if ($name -notmatch '^COM[1-9][0-9]*$') {
        $status.Text = '请选择有效的串口，例如 COM3。'
        return
    }
    try {
        $script:port = New-Object IO.Ports.SerialPort($name, 115200)
        $script:port.DtrEnable = $false
        $script:port.RtsEnable = $false
        $script:port.WriteTimeout = 250
        $script:port.Open()
        $status.Text = '正在读取 ' + $name + ' 的状态…'
        $script:nextPollAt = [DateTime]::UtcNow
        $connect.Text = '断开'
        $portSelect.Enabled = $false
        $rescan.Enabled = $false
        Update-Controls
    } catch {
        $reason = $_.Exception.GetBaseException().Message
        Disconnect-Device
        $status.Text = '无法打开 ' + $name + '。请关闭占用该端口的监视器。' + $reason
    }
})
function Schedule-Preview {
    if ($script:liveRequested) { $script:previewDue = [DateTime]::UtcNow.AddMilliseconds(100) }
    Update-Controls
}
$target.Add_SelectedIndexChanged({ Update-Target; Schedule-Preview })
$brightness.Add_ValueChanged({ Select-Brightness; Schedule-Preview })
$candidate.Add_ValueChanged({ Schedule-Preview })
foreach ($sample in $samples) { $sample.Field.Add_ValueChanged({ Update-Recommendation }) }
function Start-Preview {
    $script:liveRequested = $true
    $script:previewDue = [DateTime]::UtcNow
    Update-Controls
}
$preview.Add_Click({ Start-Preview })
$frequencyA.Add_Click({ Queue-Command freq '31250' 31250 })
$frequencyB.Add_Click({ Queue-Command freq '10000' 10000 })
$record.Add_Click({
    $sample = $samples[$target.SelectedIndex]
    $sample.Field.Value = $script:reading.green
    $status.Text = '已记录 {0}% 亮度的{1}，绿色权重 {2}%。' -f
        $brightness.Value, $sample.Name, $sample.Field.Value
})
$tryValue.Add_Click({
    $candidate.Value = $script:result
    Start-Preview
})
$save.Add_Click({
    $level = [int]$brightness.Value
    $weight = [int]$candidate.Value
    $script:previewDue = $null
    Queue-Command point ('{0} {1}' -f $level, $weight) $weight $level
})
$remove.Add_Click({
    $level = [int]$brightness.Value
    Queue-Command remove ([string]$level) 0 $level
})
$off.Add_Click({ Stop-Preview off })
$form.Add_KeyDown({
    param($sender, $eventArgs)
    if ($eventArgs.KeyCode -eq 'Escape' -and $null -ne $script:port) {
        $eventArgs.SuppressKeyPress = $true
        Stop-Preview off
    }
})
$form.Add_FormClosing({
    param($sender, $eventArgs)
    if (!$script:allowClose -and $null -ne $script:port -and
        ($script:liveRequested -or $script:reading.live -or $null -ne $script:stopping)) {
        $eventArgs.Cancel = $true
        Stop-Preview close
    } else {
        $timer.Stop()
        Disconnect-Device
    }
})

Initialize-Ports
$target.SelectedIndex = 2
Select-Brightness
if ($SmokeTest) {
    Show-Reading (ConvertFrom-CalLine $testFrame).Reading
    $samples[0].Field.Value = 16
    $samples[1].Field.Value = 9
    if ($recommendation.Text -notlike '*12%' -or $liveColor.Text -notlike '*0, 93, 255*' -or
        $preview.Enabled -or $null -ne $script:port -or $swatchLabel.Text -notlike '*#005DFF') {
        throw 'Calibration UI initialization failed.'
    }
    $brightness.Value = 30
    if ($null -ne $script:result -or $candidate.Value -ne 14) {
        throw 'Samples or suggested weight leaked across brightness levels.'
    }
    $brightness.Value = 10
    if ($script:result -ne 12 -or $curveText.Text -notlike '*50% → 20%*') {
        throw 'Saved curve or per-brightness samples could not be displayed.'
    }

    $mockPort = [PSCustomObject]@{
        PortName = 'TEST'
        IsOpen = $true
        Writes = [Collections.Generic.List[string]]::new()
    }
    $mockPort | Add-Member ScriptMethod Write { param($text) $this.Writes.Add($text.Trim()) }
    $mockPort | Add-Member ScriptMethod ReadExisting { return '' }
    $mockPort | Add-Member ScriptMethod Dispose { $this.IsOpen = $false }
    $script:port = $mockPort
    Add-Member -InputObject $script:reading -NotePropertyName live_timeout_ms -NotePropertyValue 2500
    Add-Member -InputObject $script:reading -NotePropertyName live -NotePropertyValue $true
    Add-Member -InputObject $script:reading -NotePropertyName rgb_hz -NotePropertyValue 31250
    Update-Controls
    if ($frequencyA.Enabled -or !$frequencyB.Enabled) { throw 'A/B frequency controls are unavailable.' }
    Queue-Command freq '10000' 10000
    Invoke-SerialTick
    if ($mockPort.Writes[-1] -ne 'rgb_cal freq 10000') { throw 'A/B frequency command did not reach the port.' }
    $script:reading.cmd = 'freq'
    $script:reading.rgb_hz = 10000
    $script:reading.period = 8000
    Receive-Frame @{ Reading = $script:reading }
    if (!$frequencyA.Enabled -or $frequencyB.Enabled -or $livePwm.Text -notlike '*10 kHz') {
        throw 'A/B frequency readback was not reflected in the controls.'
    }
    $mockPort.Writes.Clear()
    Start-Preview
    $candidate.Value = 17
    $candidate.Value = 9
    $script:previewDue = [DateTime]::UtcNow.AddMilliseconds(-1)
    Invoke-SerialTick
    if ($mockPort.Writes.Count -ne 1 -or $mockPort.Writes[0] -ne 'rgb_cal live 218 9 10' -or !$off.Enabled) {
        throw 'Live adjustment did not coalesce or blocked the off button.'
    }
    $candidate.Value = 12
    Stop-Preview off
    if ($mockPort.Writes[-1] -ne 'rgb_cal restore' -or $null -ne $script:previewDue -or $script:liveRequested) {
        throw 'Off did not preempt queued preview.'
    }
    $stopped = (ConvertFrom-CalLine $testFrame).Reading
    $stopped.cmd = 'restore'
    $stopped.brightness = 0
    $stopped.en = 0
    Receive-Frame @{ Reading = $stopped }
    $candidate.Value = 15
    Invoke-SerialTick
    if ($null -ne $script:stopping -or $status.Text -ne '灯已关。' -or
        @($mockPort.Writes | Where-Object { $_ -like 'rgb_cal live *' }).Count -ne 1) {
        throw 'The lamp could re-arm after an acknowledged off.'
    }
    $form.ShowInTaskbar = $false
    $form.Show()
    Start-Preview
    $form.Close()
    if ($null -eq $script:stopping -or $script:stopping.Intent -ne 'close' -or
        $mockPort.Writes[-1] -ne 'rgb_cal restore') {
        throw 'Closing the window did not request a lamp shutdown.'
    }
    $script:stopping.Deadline = [DateTime]::UtcNow.AddMilliseconds(-1)
    Invoke-SerialTick
    [Windows.Forms.Application]::DoEvents()
    if ($mockPort.IsOpen -or $form.Visible -or !$script:allowClose) {
        throw 'The window could not close after a missing shutdown response.'
    }
    $form.Dispose()
    Write-Output 'PASS: calibration UI, coalesced adjustment, prioritized off and close timeout (mock serial port)'
    return
}

$timer.Start()
[void]$form.ShowDialog()
$form.Dispose()
