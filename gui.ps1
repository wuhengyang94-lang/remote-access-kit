#Requires -Version 5.1
<#
Remote access kit - role-guided GUI.
Double-click start.cmd (or gui.cmd). Start by picking whether this PC is the
controlled site machine (target) or your local PC (master), then enter only
the fields needed for that role. Run as Administrator (self-elevates).
#>
Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing
$ErrorActionPreference = 'Stop'

$script:root = $PSScriptRoot
$configPath = Join-Path $script:root 'config.json'
. (Join-Path $script:root 'zc-config.ps1')
. (Join-Path $script:root 'zc-process.ps1')
$script:CredentialRoot = $null
$script:LogRoot = $null
$script:actionButtons = @()
$script:inputControls = @()
$script:undoPreviewSignature = $null
$script:activeAction = ''
$script:activeLogStart = 0
$script:currentPage = 'Home'
$script:lastSetupIp = ''
$script:cancelled = $false
$script:authKeyPortalUrl = 'https://login.tailscale.com/admin/settings/keys'

$identity = [Security.Principal.WindowsIdentity]::GetCurrent()
$principal = New-Object Security.Principal.WindowsPrincipal($identity)
if (-not $principal.IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)) {
    try {
        Start-Process -FilePath "$env:SystemRoot\System32\WindowsPowerShell\v1.0\powershell.exe" -ArgumentList (Get-ZcPowerShellArguments -ScriptPath $PSCommandPath) -Verb RunAs
    } catch {
        [void][Windows.Forms.MessageBox]::Show('未能以管理员身份启动（可能已取消 UAC 授权）。请右键以管理员身份重试。', '启动已取消', 'OK', 'Warning')
        exit 1
    }
    exit
}

$script:cfg = $null
if (Test-Path -LiteralPath $configPath) {
    try {
        $script:cfg = Read-ZcConfig -Path $configPath -AllowMissingCredentials
    } catch {
        [void][Windows.Forms.MessageBox]::Show("读取配置文件 config.json 失败：$($_.Exception.Message)`r`n将按空白配置启动，重新填写并保存即可恢复。", '配置读取提示', 'OK', 'Warning')
        $script:cfg = $null
    }
}
function Cfg([string]$name, $default) {
    if ($script:cfg -and ($script:cfg.PSObject.Properties.Name -contains $name) -and $null -ne $script:cfg.$name) { return $script:cfg.$name }
    return $default
}
function ToInt([string]$s, [int]$def) {
    $v = 0
    if ([int]::TryParse($s.Trim(), [ref]$v)) { return $v }
    throw '端口必须填写整数。'
}

# --- theme colors ---
$colorBg       = [Drawing.Color]::FromArgb(245, 247, 250)
$colorCard     = [Drawing.Color]::White
$colorBorder   = [Drawing.Color]::FromArgb(218, 224, 232)
$colorPrimary  = [Drawing.Color]::FromArgb(29, 99, 237)
$colorPrimaryHover = [Drawing.Color]::FromArgb(21, 80, 198)
$colorGreen    = [Drawing.Color]::FromArgb(22, 130, 82)
$colorGreenBg  = [Drawing.Color]::FromArgb(232, 247, 239)
$colorGreenBd  = [Drawing.Color]::FromArgb(147, 213, 178)
$colorDanger   = [Drawing.Color]::FromArgb(196, 43, 28)
$colorText     = [Drawing.Color]::FromArgb(30, 35, 42)
$colorMuted    = [Drawing.Color]::FromArgb(100, 110, 124)
$colorBadgeB   = [Drawing.Color]::FromArgb(232, 240, 254)
$colorBadgeG   = [Drawing.Color]::FromArgb(230, 246, 237)

$fontBase   = New-Object Drawing.Font('Microsoft YaHei UI', 9)
$fontSmall  = New-Object Drawing.Font('Microsoft YaHei UI', 8.5)
$fontBold   = New-Object Drawing.Font('Microsoft YaHei UI', 9, [Drawing.FontStyle]::Bold)
$fontTitle  = New-Object Drawing.Font('Microsoft YaHei UI', 16, [Drawing.FontStyle]::Bold)
$fontPage   = New-Object Drawing.Font('Microsoft YaHei UI', 12, [Drawing.FontStyle]::Bold)
$fontCardH  = New-Object Drawing.Font('Microsoft YaHei UI', 13, [Drawing.FontStyle]::Bold)
$fontMono   = New-Object Drawing.Font('Consolas', 8.5)

$form = New-Object Windows.Forms.Form
$form.Text = '现场远程接入工具'
$form.ClientSize = New-Object Drawing.Size(860, 470)
$form.StartPosition = 'CenterScreen'
$form.MaximizeBox = $false
$form.FormBorderStyle = 'FixedSingle'
$form.BackColor = $colorBg
$form.ForeColor = $colorText
$form.Font = $fontBase

function New-Label($parent, [int]$x, [int]$y, [int]$w, [int]$h, [string]$text, $font = $null, $color = $null) {
    $l = New-Object Windows.Forms.Label
    $l.Left = $x; $l.Top = $y; $l.Width = $w; $l.Height = $h; $l.Text = $text
    $l.BackColor = [Drawing.Color]::Transparent
    if ($font) { $l.Font = $font }
    if ($color) { $l.ForeColor = $color }
    $parent.Controls.Add($l)
    return $l
}
function New-FieldLabel($parent, [int]$x, [int]$y, [int]$w, [string]$text, [switch]$Required) {
    $labelText = $(if ($Required) { "* $text" } else { $text })
    return (New-Label $parent $x $y $w 24 $labelText $fontBold $colorText)
}
function New-Text($parent, [int]$x, [int]$y, [int]$w, [string]$text, [switch]$Password, [switch]$Multiline, [int]$h = 26) {
    $t = New-Object Windows.Forms.TextBox
    $t.Left = $x; $t.Top = $y; $t.Width = $w; $t.Height = $h; $t.Text = $text
    if ($Password) { $t.UseSystemPasswordChar = $true }
    if ($Multiline) { $t.Multiline = $true; $t.ScrollBars = 'Vertical'; $t.AcceptsReturn = $true }
    if ($null -ne $parent) { $parent.Controls.Add($t) }
    return $t
}
function New-Btn($parent, [int]$x, [int]$y, [int]$w, [int]$h, [string]$text, [scriptblock]$onClick, [string]$Variant = 'Secondary', [switch]$NoTrack) {
    $b = New-Object Windows.Forms.Button
    $b.Left = $x; $b.Top = $y; $b.Width = $w; $b.Height = $h; $b.Text = $text
    $b.FlatStyle = 'Flat'
    $b.Cursor = 'Hand'
    if ($Variant -eq 'Primary') {
        $b.BackColor = $colorPrimary; $b.ForeColor = [Drawing.Color]::White
        $b.FlatAppearance.BorderSize = 0
        $b.FlatAppearance.MouseOverBackColor = $colorPrimaryHover
        $b.Font = $fontBold
    } elseif ($Variant -eq 'Success') {
        $b.BackColor = $colorGreen; $b.ForeColor = [Drawing.Color]::White
        $b.FlatAppearance.BorderSize = 0
        $b.Font = $fontBold
    } elseif ($Variant -eq 'Danger') {
        $b.BackColor = [Drawing.Color]::White; $b.ForeColor = $colorDanger
        $b.FlatAppearance.BorderColor = $colorDanger; $b.FlatAppearance.BorderSize = 1
        $b.Font = $fontBold
    } elseif ($Variant -eq 'Ghost') {
        $b.BackColor = [Drawing.Color]::Transparent; $b.ForeColor = $colorPrimary
        $b.FlatAppearance.BorderSize = 0
        $b.FlatAppearance.MouseOverBackColor = [Drawing.Color]::FromArgb(232, 238, 248)
    } else {
        $b.BackColor = [Drawing.Color]::White; $b.ForeColor = $colorText
        $b.FlatAppearance.BorderColor = $colorBorder; $b.FlatAppearance.BorderSize = 1
    }
    $b.Add_Click($onClick)
    $parent.Controls.Add($b)
    if (-not $NoTrack) { $script:actionButtons += $b }
    return $b
}
function New-Card($parent, [int]$x, [int]$y, [int]$w, [int]$h) {
    $p = New-Object Windows.Forms.Panel
    $p.Left = $x; $p.Top = $y; $p.Width = $w; $p.Height = $h
    $p.BackColor = $colorCard
    $p.BorderStyle = 'FixedSingle'
    $parent.Controls.Add($p)
    return $p
}
function New-Check($parent, [int]$x, [int]$y, [int]$w, [string]$text, [bool]$checked, $color = $null) {
    $c = New-Object Windows.Forms.CheckBox
    $c.Left = $x; $c.Top = $y; $c.Width = $w; $c.Height = 24; $c.Text = $text; $c.Checked = $checked
    $c.BackColor = [Drawing.Color]::Transparent
    if ($color) { $c.ForeColor = $color }
    $parent.Controls.Add($c)
    return $c
}
function Copy-TextSafe([string]$Text, [string]$OkMessage) {
    if (-not $Text) { return }
    try {
        [Windows.Forms.Clipboard]::SetText($Text)
        if ($script:status) { $script:status.Text = $OkMessage }
    } catch {
        if ($script:status) { $script:status.Text = '复制失败：' + $_.Exception.Message }
    }
}
function Add-PageHeader($parent, [string]$Title, [string]$Subtitle) {
    $bar = New-Object Windows.Forms.Panel
    $bar.Left = 0; $bar.Top = 0; $bar.Width = 860; $bar.Height = 60
    $bar.BackColor = $colorCard
    $parent.Controls.Add($bar)
    $line = New-Object Windows.Forms.Panel
    $line.Left = 0; $line.Top = 59; $line.Width = 860; $line.Height = 1
    $line.BackColor = $colorBorder
    $bar.Controls.Add($line)
    $backBtn = New-Btn $bar 16 14 128 32 '← 返回选择角色' { Show-Page 'Home' } 'Secondary'
    New-Label $bar 162 10 660 24 $Title $fontPage $colorText | Out-Null
    New-Label $bar 162 34 660 20 $Subtitle $fontSmall $colorMuted | Out-Null
    return $backBtn
}
function Add-LogHost($parent, [int]$x, [int]$y, [int]$w, [int]$h) {
    $container = New-Object Windows.Forms.Panel
    $container.Left = $x; $container.Top = $y; $container.Width = $w; $container.Height = $h
    $container.BackColor = [Drawing.Color]::Transparent
    $parent.Controls.Add($container)
    return $container
}

function Set-CueBanner($TextBox, [string]$Placeholder) {
    if ($null -eq $TextBox -or -not $Placeholder) { return }
    try {
        if (-not ('ZcWin32Cue' -as [type])) {
            Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;
public static class ZcWin32Cue {
    [DllImport("user32.dll", CharSet = CharSet.Unicode)]
    public static extern IntPtr SendMessage(IntPtr hWnd, int msg, IntPtr wParam, string lParam);
}
'@ -ErrorAction Stop
        }
        $apply = {
            param($sender)
            try { [void][ZcWin32Cue]::SendMessage($sender.Handle, 0x1501, [IntPtr]1, [string]$sender.Tag) } catch { }
        }
        $TextBox.Tag = $Placeholder
        if ($TextBox.IsHandleCreated) { & $apply $TextBox }
        else { $TextBox.Add_HandleCreated({ param($s, $e) try { [void][ZcWin32Cue]::SendMessage($s.Handle, 0x1501, [IntPtr]1, [string]$s.Tag) } catch { } }) }
    } catch { }
}

# --- shared single-source input controls (never parented to $form directly; re-parented on sub-page switch) ---
$script:tbOpsUser = New-Text $null 0 0 260 ([string](Cfg 'opsUser' 'zcode_ops'))
$script:tbOpsPass = New-Text $null 0 0 260 ([string](Cfg 'opsPassword' '')) -Password
$script:tbSite    = New-Text $null 0 0 260 ([string](Cfg 'siteName' ''))
Set-CueBanner $script:tbOpsUser '例如：zcode_ops'
Set-CueBanner $script:tbOpsPass '例如：MyOps!2026'
Set-CueBanner $script:tbSite    '例如：site_01'

# --- shared log box & footer status (re-parented on sub-pages) ---
function Update-StopButtonStyle([bool]$Enabled) {
    if (-not $script:btnStop) { return }
    $script:btnStop.Enabled = $Enabled
    $script:btnStop.BackColor = [Drawing.Color]::White
    if ($Enabled) {
        $script:btnStop.ForeColor = $colorDanger
        $script:btnStop.FlatAppearance.BorderColor = $colorDanger
    } else {
        $script:btnStop.ForeColor = $colorMuted
        $script:btnStop.FlatAppearance.BorderColor = $colorBorder
    }
}
$script:logPanel = New-Object Windows.Forms.Panel
$script:logPanel.Width = 820; $script:logPanel.Height = 175
$script:logPanel.BackColor = [Drawing.Color]::Transparent
New-Label $script:logPanel 0 2 120 22 '执行日志' $fontBold $colorText | Out-Null
$script:btnStop = New-Btn $script:logPanel 608 0 88 26 '停止任务' {
    if (-not $script:proc -or $script:proc.HasExited) { return }
    if (-not (Confirm-GuiAction '强制停止当前任务可能导致远端或本机配置停留在半途状态，仍要停止吗？')) { return }
    if (-not $script:proc -or $script:proc.HasExited) { return }
    Update-StopButtonStyle $false
    try {
        $script:proc.Kill()
        $script:cancelled = $true
        $script:status.Text = '正在停止任务...'
    } catch {
        $script:cancelled = $false
        $script:status.Text = '停止失败：' + $_.Exception.Message
    }
} 'Danger' -NoTrack
Update-StopButtonStyle $false
$script:btnOpenDir = New-Btn $script:logPanel 704 0 116 26 '打开工具目录' { Start-Process explorer.exe ('"' + $script:root + '"') } 'Secondary' -NoTrack
$script:log = New-Object Windows.Forms.TextBox
$script:log.Left = 0; $script:log.Top = 30; $script:log.Width = 820; $script:log.Height = 145
$script:log.Multiline = $true; $script:log.ReadOnly = $true; $script:log.ScrollBars = 'Vertical'
$script:log.Font = $fontMono
$script:log.BackColor = [Drawing.Color]::White
$script:logPanel.Controls.Add($script:log)

$script:footer = New-Object Windows.Forms.Panel
$script:footer.Dock = 'Bottom'
$script:footer.Height = 34
$script:footer.BackColor = $colorCard
$footerLine = New-Object Windows.Forms.Panel
$footerLine.Dock = 'Top'
$footerLine.Height = 1
$footerLine.BackColor = $colorBorder
$script:footer.Controls.Add($footerLine)
$script:status = New-Label $script:footer 20 8 820 20 '就绪' $fontSmall $colorMuted
$form.Controls.Add($script:footer)

# =====================================================================
# PAGE 1: HOME (Role picker)
# =====================================================================
$script:pageHome = New-Object Windows.Forms.Panel
$script:pageHome.Left = 0; $script:pageHome.Top = 0; $script:pageHome.Width = 860; $script:pageHome.Height = 470
$script:pageHome.BackColor = $colorBg
$form.Controls.Add($script:pageHome)

New-Label $script:pageHome 40 34 780 32 '请选择当前这台电脑的角色' $fontTitle $colorText | Out-Null
New-Label $script:pageHome 40 72 780 24 '先在【被控端】完成初始化拿到 IP，再在【主控端】输入这个 IP 建立连接。' $fontBase $colorMuted | Out-Null

# Card: Target (controlled site PC)
$cardTarget = New-Card $script:pageHome 40 120 375 245
$badgeTarget = New-Label $cardTarget 26 24 148 24 '第 1 步 · 现场电脑' $fontSmall $colorGreen
$badgeTarget.BackColor = $colorBadgeG; $badgeTarget.TextAlign = 'MiddleCenter'
$lblTargetH = New-Label $cardTarget 26 62 325 32 '我是被控端' $fontCardH $colorText
$lblTargetD = New-Label $cardTarget 26 100 325 64 "在需要被远程的现场电脑 / 跳板机上运行。`r`n只需填 4 项，自动加入 Tailscale 并开启 WinRM。" $fontBase $colorMuted
$script:btnRoleTarget = New-Btn $cardTarget 26 182 323 40 '进入被控端初始化  →' { Show-Page 'Target' } 'Success'

# Card: Master (local control PC)
$cardMaster = New-Card $script:pageHome 445 120 375 245
$badgeMaster = New-Label $cardMaster 26 24 148 24 '第 2 步 · 自己电脑' $fontSmall $colorPrimary
$badgeMaster.BackColor = $colorBadgeB; $badgeMaster.TextAlign = 'MiddleCenter'
$lblMasterH = New-Label $cardMaster 26 62 325 32 '我是主控端' $fontCardH $colorText
$lblMasterD = New-Label $cardMaster 26 100 325 64 "在你自己的办公电脑上运行。`r`n填入现场电脑生成的 Tailscale IP，验证并打通远程连接。" $fontBase $colorMuted
$script:btnRoleMaster = New-Btn $cardMaster 26 182 323 40 '进入主控端连接  →' { Show-Page 'Master' } 'Primary'

# Make whole cards clickable
foreach ($c in @($cardTarget, $badgeTarget, $lblTargetH, $lblTargetD)) {
    $c.Cursor = 'Hand'
    $c.Add_Click({ if ($script:btnRoleTarget.Enabled) { Show-Page 'Target' } })
}
foreach ($c in @($cardMaster, $badgeMaster, $lblMasterH, $lblMasterD)) {
    $c.Cursor = 'Hand'
    $c.Add_Click({ if ($script:btnRoleMaster.Enabled) { Show-Page 'Master' } })
}

New-Label $script:pageHome 40 388 490 36 "提示：本工具需以管理员身份运行，配置文件与口令分开加密保存在本机。`r`n不用或想卸载时，点右侧入口可清理已写入的规则、账号等改动（先预览再执行）。" $fontSmall $colorMuted | Out-Null
$script:btnRoleUndo = New-Btn $script:pageHome 600 386 220 34 '撤销 / 清理已安装的配置' { Show-Page 'Undo' } 'Ghost'

# =====================================================================
# PAGE 2: TARGET (Controlled / site jump host setup)
# =====================================================================
$script:pageTarget = New-Object Windows.Forms.Panel
$script:pageTarget.Left = 0; $script:pageTarget.Top = 0; $script:pageTarget.Width = 860; $script:pageTarget.Height = 680
$script:pageTarget.BackColor = $colorBg
$script:pageTarget.Visible = $false
$form.Controls.Add($script:pageTarget)

$script:btnBackTarget = Add-PageHeader $script:pageTarget '被控端初始化（现场电脑 / 跳板机）' '第 1 步 · 只需填写以下 4 项，完成后把生成的 Tailscale IP 交给主控端。'

$targetCard = New-Card $script:pageTarget 20 74 820 266
New-FieldLabel $targetCard 28 24 140 '现场名' -Required | Out-Null
New-Label $targetCard 510 26 290 22 '仅英文、数字、下划线（例如：site_01）' $fontSmall $colorMuted | Out-Null

New-FieldLabel $targetCard 28 68 140 '运维账号' -Required | Out-Null
New-Label $targetCard 510 70 290 22 '默认 zcode_ops，一般无需修改' $fontSmall $colorMuted | Out-Null

New-FieldLabel $targetCard 28 112 140 '运维口令' -Required | Out-Null
$script:btnShowPassTarget = New-Btn $targetCard 442 108 58 26 '显示' {
    $show = $script:tbOpsPass.UseSystemPasswordChar
    $script:tbOpsPass.UseSystemPasswordChar = -not $show
    $script:btnShowPassTarget.Text = $(if ($show) { '隐藏' } else { '显示' })
    $script:btnShowPassMaster.Text = $script:btnShowPassTarget.Text
} 'Secondary' -NoTrack
New-Label $targetCard 510 107 295 36 '自行新设强口令（例如：MyOps!2026，非系统密码）；主控端要填同一个。' $fontSmall $colorMuted | Out-Null

New-FieldLabel $targetCard 28 162 140 'Tailscale Auth Key' -Required | Out-Null
$script:tbAuthKey = New-Text $targetCard 180 159 254 ([string](Cfg 'authKey' '')) -Password
Set-CueBanner $script:tbAuthKey '例如：tskey-auth-xxxxxx'
$script:btnShowAuth = New-Btn $targetCard 442 158 58 26 '显示' {
    $show = $script:tbAuthKey.UseSystemPasswordChar
    $script:tbAuthKey.UseSystemPasswordChar = -not $show
    $script:btnShowAuth.Text = $(if ($show) { '隐藏' } else { '显示' })
} 'Secondary' -NoTrack
$script:btnCopyKeyUrl = New-Btn $targetCard 510 158 146 26 '复制生成页网址' {
    Copy-TextSafe $script:authKeyPortalUrl '已复制网址，请在主控端浏览器打开生成 Auth Key（Reusable / Ephemeral 保持关闭）'
} 'Secondary' -NoTrack
New-Label $targetCard 180 190 615 20 '在自己电脑浏览器打开 tailscale.com/admin/settings/keys 生成一次性 key；Reusable / Ephemeral 均保持关闭。' $fontSmall $colorMuted | Out-Null

$script:chkOnline = New-Check $targetCard 180 226 520 '在线下载安装包（默认使用内置离线 MSI，一般无需勾选）' ([bool](Cfg 'useOnlineInstaller' $false)) $colorMuted

# Action bar + generated IP banner
$script:btnInit = New-Btn $script:pageTarget 20 354 190 38 '开始初始化' {
    Invoke-GuiAction {
        if ([string]::IsNullOrWhiteSpace($script:tbSite.Text) -or [string]::IsNullOrWhiteSpace($script:tbOpsUser.Text) -or [string]::IsNullOrWhiteSpace($script:tbOpsPass.Text) -or [string]::IsNullOrWhiteSpace($script:tbAuthKey.Text)) {
            throw '请先填写带 * 的 4 个必填项：现场名、运维账号、运维口令、Tailscale Auth Key。'
        }
        if ($script:tbSite.Text.Trim() -notmatch '^[A-Za-z0-9_]+$') {
            throw '现场名仅支持英文、数字和下划线（例如：site_01）。'
        }
        if (-not (Confirm-GuiAction '即将在当前电脑安装 Tailscale、开启 WinRM 并创建运维账号。确认当前是现场被控端或隔离测试机？')) { return }
        $script:lastSetupIp = ''
        if ($script:resultBanner) { $script:resultBanner.Visible = $false }
        if ($script:targetTipLabel) { $script:targetTipLabel.Visible = $true }
        Save-Config
        $engineArgs = @('-Mode', '1', '-AllowExperimentalSiteSetup')
        if ($script:chkOnline.Checked) { $engineArgs += '-OnlineInstaller' }
        Start-Engine 'run.ps1' $engineArgs -Action 'SiteSetup'
    }
} 'Success'

$script:targetTipLabel = New-Label $script:pageTarget 226 364 610 22 '实验功能：初始化完成后，此电脑的 Tailscale IP 会显示在右侧，本地 Auth Key 会自动清除。' $fontSmall $colorMuted

$script:resultBanner = New-Object Windows.Forms.Panel
$script:resultBanner.Left = 226; $script:resultBanner.Top = 352; $script:resultBanner.Width = 614; $script:resultBanner.Height = 42
$script:resultBanner.BackColor = $colorGreenBg
$script:resultBanner.BorderStyle = 'FixedSingle'
$script:resultBanner.Visible = $false
$script:pageTarget.Controls.Add($script:resultBanner)
$script:lblResultIp = New-Label $script:resultBanner 14 10 460 22 '' $fontBold $colorGreen
$script:btnCopyIp = New-Btn $script:resultBanner 490 7 110 26 '复制 IP' {
    $ipToCopy = $(if ($script:lastSetupIp) { $script:lastSetupIp } else { [string]$script:tbJump.Text.Trim() })
    Copy-TextSafe $ipToCopy ("已复制 Tailscale IP：$ipToCopy")
} 'Success' -NoTrack

$script:targetLogSlot = Add-LogHost $script:pageTarget 20 410 820 175

# =====================================================================
# PAGE 3: MASTER (Local control PC connect)
# =====================================================================
$script:pageMaster = New-Object Windows.Forms.Panel
$script:pageMaster.Left = 0; $script:pageMaster.Top = 0; $script:pageMaster.Width = 860; $script:pageMaster.Height = 680
$script:pageMaster.BackColor = $colorBg
$script:pageMaster.Visible = $false
$form.Controls.Add($script:pageMaster)

$script:btnBackMaster = Add-PageHeader $script:pageMaster '主控端连接（我自己的电脑）' '第 2 步 · 填入被控端生成的 Tailscale IP 和同一个运维口令即可连接。'

$script:masterCard = New-Card $script:pageMaster 20 74 820 220
New-FieldLabel $script:masterCard 28 24 140 '连接方式' | Out-Null
$script:cmbMode = New-Object Windows.Forms.ComboBox
$script:cmbMode.Left = 180; $script:cmbMode.Top = 21; $script:cmbMode.Width = 260
$script:cmbMode.DropDownStyle = 'DropDownList'
[void]$script:cmbMode.Items.AddRange(@('直连另一台电脑', '经跳板机访问内网服务器'))
$script:cmbMode.SelectedIndex = $(if ((Cfg 'connectionMode' 'Direct') -eq 'Forward') { 1 } else { 0 })
$script:masterCard.Controls.Add($script:cmbMode)
$script:lblModeHint = New-Label $script:masterCard 456 24 344 22 '只需验证远程命令，不配置端口转发。' $fontSmall $colorMuted

New-FieldLabel $script:masterCard 28 64 140 '被控端 Tailscale IP' -Required | Out-Null
$script:tbJump = New-Text $script:masterCard 180 61 260 ([string](Cfg 'jumpHost' ''))
Set-CueBanner $script:tbJump '例如：100.64.0.10'
New-Label $script:masterCard 456 64 344 22 '被控端初始化成功后显示的 IP（例如：100.64.0.10）' $fontSmall $colorMuted | Out-Null

New-FieldLabel $script:masterCard 28 104 140 '现场名' -Required | Out-Null
New-Label $script:masterCard 456 104 344 22 '与被控端保持一致（例如：site_01）' $fontSmall $colorMuted | Out-Null

New-FieldLabel $script:masterCard 28 144 140 '运维账号' -Required | Out-Null
New-Label $script:masterCard 456 144 344 22 '与被控端一致（例如：zcode_ops）' $fontSmall $colorMuted | Out-Null

New-FieldLabel $script:masterCard 28 184 140 '运维口令' -Required | Out-Null
$script:btnShowPassMaster = New-Btn $script:masterCard 448 180 58 26 '显示' {
    $show = $script:tbOpsPass.UseSystemPasswordChar
    $script:tbOpsPass.UseSystemPasswordChar = -not $show
    $script:btnShowPassMaster.Text = $(if ($show) { '隐藏' } else { '显示' })
    $script:btnShowPassTarget.Text = $script:btnShowPassMaster.Text
} 'Secondary' -NoTrack
New-Label $script:masterCard 516 184 284 22 '与被控端相同（例如：MyOps!2026）' $fontSmall $colorMuted | Out-Null

# Forward-only panel (hidden when Direct is selected)
$script:panelForward = New-Object Windows.Forms.Panel
$script:panelForward.Left = 0; $script:panelForward.Top = 216; $script:panelForward.Width = 816; $script:panelForward.Height = 128
$script:panelForward.BackColor = [Drawing.Color]::FromArgb(249, 251, 254)
$fwdSep = New-Object Windows.Forms.Panel
$fwdSep.Left = 24; $fwdSep.Top = 4; $fwdSep.Width = 768; $fwdSep.Height = 1
$fwdSep.BackColor = $colorBorder
$script:panelForward.Controls.Add($fwdSep)
New-FieldLabel $script:panelForward 28 18 140 '目标服务器内网 IP' -Required | Out-Null
$script:tbTarget = New-Text $script:panelForward 180 15 260 ([string](Cfg 'targetServer' ''))
Set-CueBanner $script:tbTarget '例如：192.168.1.100'
New-Label $script:panelForward 456 18 340 22 '填内网服务器真实 IP（例如：192.168.1.100）' $fontSmall $colorMuted | Out-Null

New-Label $script:panelForward 28 58 60 22 'MySQL' $fontBold $colorText | Out-Null
$script:tbDb = New-Text $script:panelForward 88 55 72 ([string](Cfg 'dbPort' 13306))
New-Label $script:panelForward 176 58 46 22 'Web' $fontBold $colorText | Out-Null
$script:tbWeb = New-Text $script:panelForward 222 55 72 ([string](Cfg 'webPort' 18080))
New-Label $script:panelForward 310 58 46 22 'RDP' $fontBold $colorText | Out-Null
$script:tbRdp = New-Text $script:panelForward 356 55 72 ([string](Cfg 'rdpPort' 13389))

New-Label $script:panelForward 456 54 90 22 '额外转发' $fontBold $colorText | Out-Null
$extraText = (@(Cfg 'extraForwards' @()) -join "`r`n")
$script:tbExtra = New-Text $script:panelForward 536 52 256 $extraText -Multiline -h 54
New-Label $script:panelForward 28 92 490 20 '额外转发格式：例如 23389:192.168.1.20:3389，每行一条。' $fontSmall $colorMuted | Out-Null
$script:masterCard.Controls.Add($script:panelForward)

# Action buttons (repositioned dynamically when Forward toggles)
$script:masterActionPanel = New-Object Windows.Forms.Panel
$script:masterActionPanel.Left = 20; $script:masterActionPanel.Top = 308; $script:masterActionPanel.Width = 820; $script:masterActionPanel.Height = 42
$script:masterActionPanel.BackColor = [Drawing.Color]::Transparent
$script:pageMaster.Controls.Add($script:masterActionPanel)

$script:btnConnect = New-Btn $script:masterActionPanel 0 2 150 38 '连接 / 配置' {
    Invoke-GuiAction {
        Assert-ConnectionFields
        Save-Config
        Start-Engine 'run.ps1' @('-Mode', '2')
    }
} 'Primary'
$script:btnVerify = New-Btn $script:masterActionPanel 162 2 130 38 '只读检查' {
    Invoke-GuiAction {
        Assert-ConnectionFields
        Save-Config
        Start-Engine 'run.ps1' @('-Mode', '2', '-VerifyOnly')
    }
} 'Secondary'
$script:btnSaveMaster = New-Btn $script:masterActionPanel 304 2 110 38 '保存配置' {
    Invoke-GuiAction {
        if ($script:tbSite.Text.Trim() -and $script:tbSite.Text.Trim() -notmatch '^[A-Za-z0-9_]+$') {
            throw '现场名仅支持英文、数字和下划线（例如：site_01）。'
        }
        if ($script:cmbMode.SelectedIndex -eq 1) {
            Assert-ExtraForwardsFormat
        }
        Save-Config
        $script:status.Text = '设置已保存；凭据已加密保存在当前 Windows 用户下'
    }
} 'Secondary'
New-Label $script:masterActionPanel 430 12 380 22 '首次接入点“连接 / 配置”；以后复核可用“只读检查”。' $fontSmall $colorMuted | Out-Null

$script:masterLogSlot = Add-LogHost $script:pageMaster 20 364 820 175

# =====================================================================
# PAGE 4: UNDO (Cleanup)
# =====================================================================
$script:pageUndo = New-Object Windows.Forms.Panel
$script:pageUndo.Left = 0; $script:pageUndo.Top = 0; $script:pageUndo.Width = 860; $script:pageUndo.Height = 640
$script:pageUndo.BackColor = $colorBg
$script:pageUndo.Visible = $false
$form.Controls.Add($script:pageUndo)

$script:btnBackUndo = Add-PageHeader $script:pageUndo '撤销 / 清理已安装的配置' '先点击“预览撤销”查看受影响记录，确认无误后再执行撤销。'

$undoCard = New-Card $script:pageUndo 20 74 820 172
New-FieldLabel $undoCard 28 24 120 '撤销范围' -Required | Out-Null
$script:cmbScope = New-Object Windows.Forms.ComboBox
$script:cmbScope.Left = 180; $script:cmbScope.Top = 21; $script:cmbScope.Width = 340
$script:cmbScope.DropDownStyle = 'DropDownList'
[void]$script:cmbScope.Items.AddRange(@('仅撤销当前主控端（Local）', '仅撤销当前被控端（Site，须在现场电脑运行）', '同时撤销当前电脑的两类记录（All）'))
$script:cmbScope.SelectedIndex = 0
$undoCard.Controls.Add($script:cmbScope)

New-FieldLabel $undoCard 28 68 120 '现场名（可选）' | Out-Null
$script:tbUndoSite = New-Text $undoCard 180 65 260 ''
Set-CueBanner $script:tbUndoSite '留空表示全部记录，例如：site_01'
New-Label $undoCard 456 70 340 22 '留空表示全部记录（例如：site_01）' $fontSmall $colorMuted | Out-Null

$script:chkRemove = New-Check $undoCard 180 110 190 '同时卸载 Tailscale' $false
$script:chkUnjoin = New-Check $undoCard 380 110 190 '同时登出节点' $false
New-Label $undoCard 28 140 760 20 '默认保留 Tailscale 安装和登录；更改范围、现场名或勾选项后必须重新预览。' $fontSmall $colorMuted | Out-Null

$script:btnUndoPreview = New-Btn $script:pageUndo 20 262 150 38 '预览撤销' {
    Invoke-GuiAction {
        $script:undoPreviewSignature = $null
        Start-Engine '03-undo.ps1' ((Get-UndoArguments) + @('-DryRun')) -Action 'UndoPreview'
    }
} 'Secondary'
$script:btnUndoExecute = New-Btn $script:pageUndo 184 262 150 38 '执行撤销' {
    Invoke-GuiAction {
        $engineArgs = @(Get-UndoArguments)
        if ($script:undoPreviewSignature -cne ($engineArgs -join "`n")) { throw '请先对当前范围、现场名和卸载选项成功执行一次“预览撤销”，并查看输出。' }
        $scopeCode = Get-UndoScopeCode
        $siteHint = $(if ($script:tbUndoSite.Text.Trim()) { $script:tbUndoSite.Text.Trim() } else { '当前主机该范围的全部现场' })
        if (-not (Confirm-GuiAction "将执行日志中的撤销计划。范围：$scopeCode；现场：$siteHint。继续？")) { return }
        $script:undoPreviewSignature = $null
        Start-Engine '03-undo.ps1' ($engineArgs + @('-Force')) -Action 'Undo'
    }
} 'Danger'
New-Label $script:pageUndo 350 272 480 22 '注意：Site 撤销必须在被控端电脑本机运行，不能在主控端远程替代。' $fontSmall $colorMuted | Out-Null

$script:undoLogSlot = Add-LogHost $script:pageUndo 20 318 820 175

$script:inputControls = @(
    $script:tbOpsUser, $script:tbOpsPass, $script:tbSite, $script:tbUndoSite,
    $script:tbJump, $script:tbTarget, $script:tbDb, $script:tbWeb, $script:tbRdp, $script:tbExtra,
    $script:tbAuthKey, $script:chkOnline, $script:cmbMode, $script:cmbScope, $script:chkRemove, $script:chkUnjoin
)

# --- layout & state helpers ---
function Reset-SecretVisibility {
    if ($script:tbOpsPass) { $script:tbOpsPass.UseSystemPasswordChar = $true }
    if ($script:tbAuthKey) { $script:tbAuthKey.UseSystemPasswordChar = $true }
    if ($script:btnShowPassTarget) { $script:btnShowPassTarget.Text = '显示' }
    if ($script:btnShowPassMaster) { $script:btnShowPassMaster.Text = '显示' }
    if ($script:btnShowAuth)       { $script:btnShowAuth.Text = '显示' }
}

function Set-PageTabOrder([string]$Page) {
    if ($Page -eq 'Target') {
        $targetCard.TabIndex               = 0
        $script:btnInit.TabIndex           = 1
        $script:resultBanner.TabIndex      = 2
        $script:targetLogSlot.TabIndex     = 3
        if ($script:btnBackTarget -and $script:btnBackTarget.Parent) { $script:btnBackTarget.Parent.TabIndex = 4 }
        $script:tbSite.TabIndex            = 0
        $script:tbOpsUser.TabIndex         = 1
        $script:tbOpsPass.TabIndex         = 2
        $script:btnShowPassTarget.TabIndex = 3
        $script:tbAuthKey.TabIndex         = 4
        $script:btnShowAuth.TabIndex       = 5
        $script:btnCopyKeyUrl.TabIndex     = 6
        $script:chkOnline.TabIndex         = 7
        $script:btnBackTarget.TabIndex     = 11
    } elseif ($Page -eq 'Master') {
        $script:masterCard.TabIndex        = 0
        $script:masterActionPanel.TabIndex = 1
        $script:masterLogSlot.TabIndex     = 2
        if ($script:btnBackMaster -and $script:btnBackMaster.Parent) { $script:btnBackMaster.Parent.TabIndex = 3 }
        $script:cmbMode.TabIndex           = 0
        $script:tbJump.TabIndex            = 1
        $script:tbSite.TabIndex            = 2
        $script:tbOpsUser.TabIndex         = 3
        $script:tbOpsPass.TabIndex         = 4
        $script:btnShowPassMaster.TabIndex = 5
        if ($script:panelForward) { $script:panelForward.TabIndex = 6 }
        $script:tbTarget.TabIndex          = 6
        $script:tbDb.TabIndex              = 7
        $script:tbWeb.TabIndex             = 8
        $script:tbRdp.TabIndex             = 9
        $script:tbExtra.TabIndex           = 10
        $script:btnConnect.TabIndex        = 11
        $script:btnVerify.TabIndex         = 12
        $script:btnSaveMaster.TabIndex     = 13
        $script:btnBackMaster.TabIndex     = 14
    } elseif ($Page -eq 'Undo') {
        $undoCard.TabIndex                 = 0
        $script:btnUndoPreview.TabIndex    = 1
        $script:btnUndoExecute.TabIndex    = 2
        $script:undoLogSlot.TabIndex       = 3
        if ($script:btnBackUndo -and $script:btnBackUndo.Parent) { $script:btnBackUndo.Parent.TabIndex = 4 }
        $script:cmbScope.TabIndex          = 0
        $script:tbUndoSite.TabIndex        = 1
        $script:chkRemove.TabIndex         = 2
        $script:chkUnjoin.TabIndex         = 3
        $script:btnBackUndo.TabIndex       = 12
    }
}

function Set-FormSizeForPage([int]$TargetHeight) {
    if (-not $form) { return }
    $wa = [Windows.Forms.Screen]::PrimaryScreen.WorkingArea
    if ($form.Visible -and $form.Left -gt -10000) {
        try { $wa = [Windows.Forms.Screen]::FromControl($form).WorkingArea } catch { }
    }
    $chromeH = [Math]::Max(32, $form.Height - $form.ClientSize.Height)
    $maxClientH = [Math]::Max(360, $wa.Height - $chromeH - 16)
    $clientH = [Math]::Min($TargetHeight, $maxClientH)
    $needScroll = ($TargetHeight -gt $clientH)
    $clientW = $(if ($needScroll) { 860 + [Windows.Forms.SystemInformation]::VerticalScrollBarWidth } else { 860 })
    $form.AutoScroll = $needScroll
    if ($needScroll) {
        $form.AutoScrollMinSize = New-Object Drawing.Size(860, $TargetHeight)
    } else {
        $form.AutoScrollMinSize = New-Object Drawing.Size(0, 0)
    }
    $form.ClientSize = New-Object Drawing.Size($clientW, $clientH)
    if ($form.Visible -and $form.Left -gt -10000) {
        if ($form.Bottom -gt $wa.Bottom) {
            $form.Top = [Math]::Max($wa.Top, $wa.Bottom - $form.Height)
        }
        if ($form.Top -lt $wa.Top) { $form.Top = $wa.Top }
    }
    $script:pageHome.Height   = $TargetHeight - 34
    $script:pageTarget.Height = $TargetHeight - 34
    $script:pageMaster.Height = $TargetHeight - 34
    $script:pageUndo.Height   = $TargetHeight - 34
    $script:footer.BringToFront()
}

# --- page navigation ---
function Show-Page([ValidateSet('Home','Target','Master','Undo')][string]$Page) {
    $script:currentPage = $Page
    $script:pageHome.Visible   = ($Page -eq 'Home')
    $script:pageTarget.Visible = ($Page -eq 'Target')
    $script:pageMaster.Visible = ($Page -eq 'Master')
    $script:pageUndo.Visible   = ($Page -eq 'Undo')

    $targetHeight = 470
    if ($Page -eq 'Target') {
        $targetCard.Controls.Add($script:tbSite)
        $targetCard.Controls.Add($script:tbOpsUser)
        $targetCard.Controls.Add($script:tbOpsPass)
        $script:tbSite.SetBounds(180, 21, 318, 26)
        $script:tbOpsUser.SetBounds(180, 65, 318, 26)
        $script:tbOpsPass.SetBounds(180, 109, 254, 26)
        $script:targetLogSlot.Controls.Add($script:logPanel)
        $script:logPanel.SetBounds(0, 0, 820, 175)
        Set-PageTabOrder 'Target'
        $script:status.Text = '被控端初始化：填完带 * 的 4 项后点击“开始初始化”'
        $targetHeight = 640
    } elseif ($Page -eq 'Master') {
        $script:masterCard.Controls.Add($script:tbSite)
        $script:masterCard.Controls.Add($script:tbOpsUser)
        $script:masterCard.Controls.Add($script:tbOpsPass)
        $script:tbSite.SetBounds(180, 101, 260, 26)
        $script:tbOpsUser.SetBounds(180, 141, 260, 26)
        $script:tbOpsPass.SetBounds(180, 181, 260, 26)
        $script:masterLogSlot.Controls.Add($script:logPanel)
        $script:logPanel.SetBounds(0, 0, 820, 175)
        Set-PageTabOrder 'Master'
        Update-ConnectionFields
        $script:status.Text = '主控端连接：首次接入请点击“连接 / 配置”'
        $targetHeight = $script:masterLogSlot.Top + 175 + 48
    } elseif ($Page -eq 'Undo') {
        $script:undoLogSlot.Controls.Add($script:logPanel)
        $script:logPanel.SetBounds(0, 0, 820, 175)
        Set-PageTabOrder 'Undo'
        Update-ConnectionFields
        $script:status.Text = '撤销配置：先点击“预览撤销”查看受影响记录'
        $targetHeight = 560
    } else {
        Reset-SecretVisibility
        if ($form) { $form.ActiveControl = $null }
        $script:status.Text = '请选择当前这台电脑的角色：被控端 或 主控端'
        $targetHeight = 470
    }

    Set-FormSizeForPage $targetHeight
}

# --- config persistence ---
function Save-Config {
    $isForwardActive = ($script:currentPage -eq 'Master' -and $script:cmbMode.SelectedIndex -eq 1)
    $parsedDb = 0; $parsedWeb = 0; $parsedRdp = 0
    if ($isForwardActive) {
        $dbPort  = (ToInt $script:tbDb.Text 13306)
        $webPort = (ToInt $script:tbWeb.Text 18080)
        $rdpPort = (ToInt $script:tbRdp.Text 13389)
        foreach ($port in @($dbPort, $webPort, $rdpPort)) { if ($port -lt 1 -or $port -gt 65535) { throw '端口必须在 1 到 65535 之间。' } }
    } else {
        $defDb  = [int](Cfg 'dbPort' 13306)
        $defWeb = [int](Cfg 'webPort' 18080)
        $defRdp = [int](Cfg 'rdpPort' 13389)
        $dbPort  = $(if ([int]::TryParse($script:tbDb.Text.Trim(), [ref]$parsedDb) -and $parsedDb -ge 1 -and $parsedDb -le 65535) { $parsedDb } else { $defDb })
        $webPort = $(if ([int]::TryParse($script:tbWeb.Text.Trim(), [ref]$parsedWeb) -and $parsedWeb -ge 1 -and $parsedWeb -le 65535) { $parsedWeb } else { $defWeb })
        $rdpPort = $(if ([int]::TryParse($script:tbRdp.Text.Trim(), [ref]$parsedRdp) -and $parsedRdp -ge 1 -and $parsedRdp -le 65535) { $parsedRdp } else { $defRdp })
    }
    $obj = [ordered]@{
        authKey = $script:tbAuthKey.Text.Trim()
        opsUser = $script:tbOpsUser.Text.Trim()
        opsPassword = $script:tbOpsPass.Text
        siteName = $script:tbSite.Text.Trim()
        jumpHost = $script:tbJump.Text.Trim()
        targetServer = $script:tbTarget.Text.Trim()
        dbPort = $dbPort
        webPort = $webPort
        rdpPort = $rdpPort
        extraForwards = @($script:tbExtra.Lines | ForEach-Object { $_.Trim() } | Where-Object { $_ })
        advertiseRoutes = @(Cfg 'advertiseRoutes' @())
        useOnlineInstaller = [bool]$script:chkOnline.Checked
        profilePath = [string](Cfg 'profilePath' '')
        connectionMode = $(if ($script:cmbMode.SelectedIndex -eq 1) { 'Forward' } else { 'Direct' })
        credentialId = [string](Cfg 'credentialId' '')
    }
    $script:cfg = Save-ZcConfig -Path $configPath -Config $obj -CredentialRoot $script:CredentialRoot
}

# --- engine runner (child process; secrets stay in config.json, not the command line) ---
$script:io = $null
$script:proc = $null
$script:job = $null
function Invoke-GuiAction([scriptblock]$Action) {
    try { & $Action } catch {
        $message = $_.Exception.Message
        $script:status.Text = '未执行：' + $message
        $script:log.AppendText("`r`n[FAIL] $message`r`n")
        Show-GuiError $message
    }
}
function Confirm-GuiAction([string]$Text) {
    return ([Windows.Forms.MessageBox]::Show($Text, '确认', 'YesNo', 'Warning') -eq 'Yes')
}
function Show-GuiError([string]$Text) {
    [void][Windows.Forms.MessageBox]::Show($Text, '操作未完成', 'OK', 'Error')
}
function Assert-ExtraForwardsFormat {
    foreach ($rawLine in @($script:tbExtra.Lines)) {
        $line = $rawLine.Trim()
        if (-not $line) { continue }
        if ($line -notmatch '^(\d{1,5}):([^:\s]+):(\d{1,5})$') {
            throw "额外转发格式不正确：$line（请使用英文冒号，例如 23389:192.168.1.20:3389）"
        }
        $lp = [int]$Matches[1]; $tp = [int]$Matches[3]
        if ($lp -lt 1 -or $lp -gt 65535 -or $tp -lt 1 -or $tp -gt 65535) {
            throw "额外转发端口必须在 1 到 65535 之间：$line"
        }
    }
}
function Assert-ConnectionFields {
    if ([string]::IsNullOrWhiteSpace($script:tbJump.Text)) { throw '请填写被控端电脑的 Tailscale IP。' }
    if ([string]::IsNullOrWhiteSpace($script:tbSite.Text)) { throw '请填写现场名（例如：site_01）。' }
    if ($script:tbSite.Text.Trim() -notmatch '^[A-Za-z0-9_]+$') { throw '现场名仅支持英文、数字和下划线（例如：site_01）。' }
    if ([string]::IsNullOrWhiteSpace($script:tbOpsUser.Text) -or [string]::IsNullOrWhiteSpace($script:tbOpsPass.Text)) { throw '请填写与被控端一致的运维账号和口令（不能只填空格）。' }
    if ($script:cmbMode.SelectedIndex -eq 1) {
        if ([string]::IsNullOrWhiteSpace($script:tbTarget.Text)) { throw '转发模式必须明确填写目标服务器的内网 IP。' }
        Assert-ExtraForwardsFormat
    }
}
function Get-UndoScopeCode {
    if (-not $script:cmbScope) { return 'Local' }
    $raw = [string]$script:cmbScope.SelectedItem
    if ($raw -eq 'Site' -or $raw -match '（Site|Site，') { return 'Site' }
    if ($raw -eq 'All'  -or $raw -match '（All）') { return 'All' }
    if ($raw -eq 'Local' -or $raw -match '（Local）') { return 'Local' }
    switch ($script:cmbScope.SelectedIndex) {
        1 { return 'Site' }
        2 { return 'All' }
        default { return 'Local' }
    }
}
function Update-ConnectionFields {
    $forward = ($script:cmbMode -and $script:cmbMode.SelectedIndex -eq 1)
    if ($script:panelForward) { $script:panelForward.Visible = $forward }
    foreach ($control in @($script:tbTarget, $script:tbDb, $script:tbWeb, $script:tbRdp, $script:tbExtra)) {
        if ($control) { $control.Enabled = $forward }
    }
    if ($script:lblModeHint) {
        $script:lblModeHint.Text = $(if ($forward) { '经跳板机转发端口访问内网服务器，需填服务器 IP。' } else { '只需验证远程命令，不配置端口转发。' })
    }
    if ($script:masterCard -and $script:masterActionPanel -and $script:masterLogSlot) {
        $cardH = $(if ($forward) { 352 } else { 222 })
        $script:masterCard.Height = $cardH
        $script:masterActionPanel.Top = 74 + $cardH + 14
        $script:masterLogSlot.Top = $script:masterActionPanel.Top + 50
        if ($script:currentPage -eq 'Master' -and $form -and $script:footer) {
            Set-FormSizeForPage ($script:masterLogSlot.Top + 175 + 48)
        }
    }
    $optional = ((Get-UndoScopeCode) -ne 'Local')
    if ($script:chkRemove) {
        $script:chkRemove.Enabled = $optional
        if (-not $optional) { $script:chkRemove.Checked = $false }
    }
    if ($script:chkUnjoin) {
        $script:chkUnjoin.Enabled = $optional
        if (-not $optional) { $script:chkUnjoin.Checked = $false }
    }
}
function Set-GuiBusy([bool]$Busy) {
    foreach ($control in @($script:actionButtons) + @($script:inputControls)) {
        if ($control) { $control.Enabled = -not $Busy }
    }
    if ($script:btnStop) { Update-StopButtonStyle $Busy }
    if (-not $Busy -and $script:cmbMode) { Update-ConnectionFields }
}
function Get-UndoArguments {
    $scope = Get-UndoScopeCode
    $engineArgs = @('-Scope', $scope)
    $undoSite = $script:tbUndoSite.Text.Trim()
    if ($undoSite) {
        if ($undoSite -match '[<>:"/\\|?*]') { throw '撤销现场名不能包含路径非法字符。' }
        $engineArgs += @('-SiteName', $undoSite)
    }
    if ($scope -ne 'Local') {
        if ($script:chkRemove.Checked) { $engineArgs += '-RemoveTailscale' }
        if ($script:chkUnjoin.Checked) { $engineArgs += '-UnjoinTailscale' }
    }
    return $engineArgs
}
function Read-IntoLog {
    if (-not $script:job) { return }
    foreach ($stream in @(@('OutPath', 'OutPosition'), @('ErrPath', 'ErrPosition'))) {
        $p = [string]$script:job.($stream[0])
        if ($p -and (Test-Path -LiteralPath $p)) {
            $txt = Get-Content -LiteralPath $p -Raw -Encoding UTF8 -ErrorAction SilentlyContinue
            if ($txt) {
                $pos = [int]$script:job.($stream[1])
                if ($txt.Length -gt $pos) {
                    $script:log.AppendText($txt.Substring($pos))
                    $script:job.($stream[1]) = $txt.Length
                }
            }
        }
    }
}
function Start-Engine([string]$scriptName, [string[]]$argList, [string]$Action = '') {
    if ($script:proc -and -not $script:proc.HasExited) {
        [void][Windows.Forms.MessageBox]::Show('已有任务在运行，请等待完成。', '提示')
        return
    }
    if ($Action -ne 'UndoPreview') { $script:undoPreviewSignature = $null }
    $script:cancelled = $false
    $script:activeAction = $Action
    $script:activeArguments = @($argList)
    $script:activeLogStart = $(if ($script:log -and $script:log.PSObject.Properties['Text'] -and $null -ne $script:log.Text) { ([string]$script:log.Text).Length } else { 0 })
    $script:log.AppendText("`r`n===== $scriptName $($argList -join ' ') =====`r`n")
    $script:job = Start-ZcScriptProcess -ScriptPath (Join-Path $script:root $scriptName) -Arguments $argList -LogRoot $script:LogRoot
    $script:proc = $script:job.Process
    Set-GuiBusy $true
    $script:status.Text = "运行中：$scriptName"
    $script:timer.Start()
}

function Complete-Engine {
    $script:timer.Stop()
    try {
        $result = Get-ZcProcessResult -Job $script:job
        Read-IntoLog
        $script:log.AppendText("`r`n===== 结束 (exit=$($result.ExitCode)) =====`r`n")
        if ($script:cancelled) {
            $script:undoPreviewSignature = $null
            $script:status.Text = '任务已手动停止；请检查日志确认当前状态'
        } elseif (-not $result.Succeeded) {
            $script:undoPreviewSignature = $null
            $script:status.Text = "执行失败（退出码 $($result.ExitCode)），请查看输出日志"
        } else {
            $script:status.Text = '执行成功'
            if ($script:activeAction -eq 'UndoPreview') {
                $script:undoPreviewSignature = (@($script:activeArguments | Where-Object { $_ -ne '-DryRun' }) -join "`n")
                $fullLog = $(if ($script:log -and $script:log.PSObject.Properties['Text'] -and $null -ne $script:log.Text) { [string]$script:log.Text } else { '' })
                $startIdx = [Math]::Max(0, [Math]::Min($script:activeLogStart, $fullLog.Length))
                $runLog = $fullLog.Substring($startIdx)
                if ($runLog -match 'No journals found|Nothing to undo|No owned resources') {
                    $script:status.Text = '预览完成：未找到匹配的可撤销记录（无需执行）'
                } else {
                    $script:status.Text = '预览成功；查看日志后可执行撤销'
                }
            } elseif ($script:activeAction -eq 'SiteSetup') {
                $script:cfg = Read-ZcConfig -Path $configPath -CredentialRoot $script:CredentialRoot -AllowMissingCredentials
                $resolvedIp = ''
                $resPath = Join-Path $script:root 'access-result.txt'
                if (Test-Path -LiteralPath $resPath) {
                    foreach ($line in Get-Content -LiteralPath $resPath -Encoding UTF8) {
                        if ($line -match '^JumpHost=(.+)$') { $resolvedIp = $Matches[1].Trim(); break }
                    }
                }
                if (-not $resolvedIp -and $script:cfg) {
                    $resolvedIp = [string]$script:cfg.jumpHost
                }
                $script:tbAuthKey.Text = ''
                Reset-SecretVisibility
                if ($resolvedIp) {
                    $script:lastSetupIp = $resolvedIp
                    $script:tbJump.Text = $resolvedIp
                    Save-Config
                    if ($script:resultBanner -and $script:lblResultIp) {
                        $script:lblResultIp.Text = "初始化成功！Tailscale IP：$resolvedIp"
                        $script:targetTipLabel.Visible = $false
                        $script:resultBanner.Visible = $true
                    }
                    $script:status.Text = '初始化成功；请将生成的 Tailscale IP 复制给主控端，Auth Key 已自动清除'
                } else {
                    Save-Config
                    $script:status.Text = '初始化已结束，但未读到 Tailscale IP，请查看日志和 access-result.txt'
                }
            }
        }
    } catch {
        $script:undoPreviewSignature = $null
        $script:status.Text = '无法确认结果：' + $_.Exception.Message
        $script:log.AppendText("`r`n[FAIL] $($_.Exception.Message)`r`n")
    } finally {
        $script:cancelled = $false
        try { Close-ZcProcessJob -Job $script:job } catch { $script:log.AppendText("`r`n[warn] Log cleanup: $($_.Exception.Message)`r`n") }
        $script:job = $null; $script:proc = $null
        Set-GuiBusy $false
    }
}

$script:timer = New-Object Windows.Forms.Timer
$script:timer.Interval = 600
$script:timer.Add_Tick({
    Read-IntoLog
    $script:log.SelectionStart = $script:log.Text.Length
    $script:log.ScrollToCaret()
    if ($script:proc -and $script:proc.HasExited) {
        Complete-Engine
    }
})

$script:cmbMode.Add_SelectedIndexChanged({ Update-ConnectionFields })
$script:cmbScope.Add_SelectedIndexChanged({ Update-ConnectionFields })
$form.Add_FormClosing({
    param($sender, $eventArgs)
    if ($script:proc -and -not $script:proc.HasExited) {
        $eventArgs.Cancel = $true
        [void][Windows.Forms.MessageBox]::Show('任务仍在执行，请等待结束后关闭，避免留下后台操作。', '任务执行中')
    } elseif ($script:job) { Complete-Engine }
})

Show-Page 'Home'

[void]$form.ShowDialog()
