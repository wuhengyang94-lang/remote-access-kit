#Requires -Version 5.1
# Build real WinForms controls and invoke their real Click handlers. Child
# engines and confirmation/error dialogs are replaced; no system setup runs.
$ErrorActionPreference='Stop'
$sourceKit=Split-Path $PSScriptRoot -Parent
$testWorkspace=Join-Path $env:TEMP ('kit-gui-behavior-'+[guid]::NewGuid().ToString('N'))
$sandbox=Join-Path $testWorkspace 'folder with spaces'
New-Item -ItemType Directory -Path $sandbox -Force | Out-Null
foreach($lib in @('zc-config.ps1','zc-process.ps1','config.json')){Copy-Item -LiteralPath (Join-Path $sourceKit $lib) -Destination (Join-Path $sandbox $lib)}
$guiSource=[IO.File]::ReadAllText((Join-Path $sourceKit 'gui.ps1'),[Text.Encoding]::UTF8)
$tokens=$null;$errors=$null
$ast=[Management.Automation.Language.Parser]::ParseInput($guiSource,[ref]$tokens,[ref]$errors)
$exclude=@($ast.EndBlock.Statements | Where-Object { $_.Extent.Text.StartsWith('if (-not $principal.IsInRole(') -or $_.Extent.Text -eq '[void]$form.ShowDialog()' })
if($exclude.Count -ne 2){throw 'Expected exactly the elevation guard and dialog entry to be omitted in this harness.'}
foreach($statement in ($exclude | Sort-Object {$_.Extent.StartOffset} -Descending)){$guiSource=$guiSource.Remove($statement.Extent.StartOffset,$statement.Extent.EndOffset-$statement.Extent.StartOffset)}
$guiPath=Join-Path $sandbox 'gui-test.ps1'
[IO.File]::WriteAllText($guiPath,$guiSource,[Text.UTF8Encoding]::new($true))
$stub=@'
param([int]$Mode,[switch]$VerifyOnly,[switch]$AllowExperimentalSiteSetup,[switch]$OnlineInstaller)
$ErrorActionPreference='Stop'
[Console]::OutputEncoding=New-Object Text.UTF8Encoding($false)
. (Join-Path $PSScriptRoot 'zc-config.ps1')
$cfg=Read-ZcConfig -Path (Join-Path $PSScriptRoot 'config.json') -CredentialRoot $env:KIT_GUI_TEST_VAULT
if($cfg.opsPassword -ne 'synthetic-password'){throw 'Private credentials did not reach the stub.'}
[ordered]@{Mode=$Mode;VerifyOnly=[bool]$VerifyOnly;ConnectionMode=$cfg.connectionMode;Target=$cfg.targetServer;Online=[bool]$OnlineInstaller} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $PSScriptRoot 'received.json') -Encoding UTF8
if($Mode -eq 1){
$resultIp = $(if($env:KIT_GUI_TEST_RESULT_JUMP){$env:KIT_GUI_TEST_RESULT_JUMP}else{'100.64.0.20'})
$configIp = $(if($env:KIT_GUI_TEST_CONFIG_JUMP){$env:KIT_GUI_TEST_CONFIG_JUMP}else{$resultIp})
$resPath = Join-Path $PSScriptRoot 'access-result.txt'
if($env:KIT_GUI_TEST_NO_RESULT_FILE -eq '1'){
if(Test-Path -LiteralPath $resPath){Remove-Item -LiteralPath $resPath -Force}
}else{
[IO.File]::WriteAllText($resPath,"JumpHost=$resultIp")
}
$public=Get-Content -LiteralPath (Join-Path $PSScriptRoot 'config.json') -Raw | ConvertFrom-Json
$public.jumpHost=$configIp
$public | ConvertTo-Json -Depth 6 | Set-Content -LiteralPath (Join-Path $PSScriptRoot 'config.json') -Encoding UTF8
}
if($env:KIT_GUI_TEST_SLEEP_MS){Start-Sleep -Milliseconds ([int]$env:KIT_GUI_TEST_SLEEP_MS)}
Write-Output 'STUB_EXECUTED'
if($env:KIT_GUI_TEST_EXIT){exit ([int]$env:KIT_GUI_TEST_EXIT)}
exit 0
'@
[IO.File]::WriteAllText((Join-Path $sandbox 'run.ps1'),$stub)
$undoStub=@'
param([string]$Scope,[string]$SiteName,[switch]$DryRun,[switch]$Force,[switch]$RemoveTailscale,[switch]$UnjoinTailscale)
[ordered]@{Scope=$Scope;SiteName=$SiteName;DryRun=[bool]$DryRun;Force=[bool]$Force} | ConvertTo-Json | Set-Content -LiteralPath (Join-Path $PSScriptRoot 'undo-received.json') -Encoding UTF8
if($env:KIT_GUI_TEST_UNDO_OUT){Write-Output $env:KIT_GUI_TEST_UNDO_OUT}else{Write-Output 'STUB_UNDO_PLAN_OR_EXECUTION'}
exit 0
'@
[IO.File]::WriteAllText((Join-Path $sandbox '03-undo.ps1'),$undoStub)
$priorVault=$env:KIT_GUI_TEST_VAULT;$priorExit=$env:KIT_GUI_TEST_EXIT
$priorResultJump=$env:KIT_GUI_TEST_RESULT_JUMP;$priorConfigJump=$env:KIT_GUI_TEST_CONFIG_JUMP
$priorNoResultFile=$env:KIT_GUI_TEST_NO_RESULT_FILE;$priorSleepMs=$env:KIT_GUI_TEST_SLEEP_MS
$priorUndoOut=$env:KIT_GUI_TEST_UNDO_OUT
try {
    . $guiPath
    $script:CredentialRoot=Join-Path $testWorkspace 'credentials'
    $script:LogRoot=Join-Path $testWorkspace 'logs'
    $env:KIT_GUI_TEST_VAULT=$script:CredentialRoot
    $env:KIT_GUI_TEST_EXIT=''
    $script:alerts=New-Object Collections.ArrayList
    function Confirm-GuiAction([string]$Text){return $true}
    function Show-GuiError([string]$Text){[void]$script:alerts.Add($Text)}
    function Invoke-ControlClick($Button){
        $method=$Button.GetType().GetMethod('OnClick',[Reflection.BindingFlags]'Instance,NonPublic')
        [void]$method.Invoke($Button,@([EventArgs]::Empty))
    }
    function Wait-TestJob {
        $deadline=(Get-Date).AddSeconds(15)
        while($script:proc -and -not $script:proc.HasExited -and (Get-Date) -lt $deadline){[Windows.Forms.Application]::DoEvents();Start-Sleep -Milliseconds 40}
        if($script:proc -and -not $script:proc.HasExited){$script:proc.Kill();throw 'GUI stub exceeded 15 seconds.'}
        if($script:job){Complete-Engine}
    }
    function Assert-True([bool]$Value,[string]$Message){if(-not $Value){throw "ASSERT: $Message"}}
    function Save-Screenshot([string]$FileName){
        $form.PerformLayout();[Windows.Forms.Application]::DoEvents()
        $bitmap=New-Object Drawing.Bitmap($form.Width,$form.Height)
        $form.DrawToBitmap($bitmap,(New-Object Drawing.Rectangle(0,0,$form.Width,$form.Height)))
        $png=Join-Path $testWorkspace $FileName
        $bitmap.Save($png,[Drawing.Imaging.ImageFormat]::Png)
        $bitmap.Dispose()
        return $png
    }

    $form.StartPosition='Manual';$form.Location=New-Object Drawing.Point(-20000,-20000)
    $form.ShowInTaskbar=$false
    $form.Show();$form.PerformLayout();[Windows.Forms.Application]::DoEvents()

    $passed=0
    # 1. Starts on Home role picker with only role buttons visible and no stray TextBoxes on $form
    Assert-True ($script:currentPage -eq 'Home' -and $script:pageHome.Visible -and -not $script:pageTarget.Visible -and -not $script:pageMaster.Visible -and -not $script:pageUndo.Visible) 'GUI must open on the Home role picker.'
    $strayInputs = @($form.Controls | Where-Object { $_ -is [Windows.Forms.TextBox] })
    Assert-True ($strayInputs.Count -eq 0) 'No TextBox may be parented directly to the root form.'
    $pngHome = Save-Screenshot 'gui-home.png'
    $passed++

    # 2. Navigate to Master, verify Direct hides forward panel, run connect & verify
    Invoke-ControlClick $script:btnRoleMaster
    Assert-True ($script:currentPage -eq 'Master' -and $script:pageMaster.Visible -and -not $script:panelForward.Visible) 'Master Direct mode must hide forwarding fields.'
    $script:tbOpsUser.Text='fake_ops';$script:tbOpsPass.Text='synthetic-password';$script:tbSite.Text='offline'
    $script:tbJump.Text='100.64.0.10'
    $pngMasterDirect = Save-Screenshot 'gui-master-direct.png'

    Invoke-ControlClick $script:btnConnect
    Assert-True (-not $script:btnConnect.Enabled -and -not $script:btnBackMaster.Enabled) 'Action and back buttons must be disabled while a job is active.'
    Wait-TestJob
    $received=Get-Content -LiteralPath (Join-Path $sandbox 'received.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($received.Mode -eq 2 -and $received.ConnectionMode -eq 'Direct' -and -not $received.Target) 'Direct connect Click must launch direct access with no target server.'
    Assert-True ($script:log.Text -match 'exit=0') 'GUI must report successful completion.'
    $passed++

    Invoke-ControlClick $script:btnVerify;Wait-TestJob
    $received=Get-Content -LiteralPath (Join-Path $sandbox 'received.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($received.VerifyOnly) 'Read-only Click must reach the engine as VerifyOnly.'
    $passed++

    # 3. Switch to Forward mode, verify forward panel expands
    $script:cmbMode.SelectedIndex=1;$script:tbTarget.Text='10.0.0.10'
    Assert-True ($script:panelForward.Visible) 'Forward mode must reveal forwarding fields.'
    $pngMasterForward = Save-Screenshot 'gui-master-forward.png'
    Invoke-ControlClick $script:btnConnect;Wait-TestJob
    $received=Get-Content -LiteralPath (Join-Path $sandbox 'received.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($received.ConnectionMode -eq 'Forward' -and $received.Target -eq '10.0.0.10') 'Forward Click must preserve the server address.'
    $passed++

    # 4. Child failure surfaced in status
    $env:KIT_GUI_TEST_EXIT='7'
    Invoke-ControlClick $script:btnConnect;Wait-TestJob
    Assert-True ($script:status.Text -match '7') 'A child failure must remain visible in the status.'
    $env:KIT_GUI_TEST_EXIT=''
    $passed++

    # 5. Back to Home -> Undo page preview guard, isolated site input, checkbox reset, and invalidation
    Invoke-ControlClick $script:btnBackMaster
    Assert-True ($script:currentPage -eq 'Home') 'Back button must return to Home.'
    Invoke-ControlClick $script:btnRoleUndo
    Assert-True ($script:currentPage -eq 'Undo' -and $script:pageUndo.Visible) 'Undo button must open the Undo page.'
    # Check Site -> Local clears remove/unjoin checkboxes
    $script:cmbScope.SelectedIndex = 1
    $script:chkRemove.Checked = $true
    $script:chkUnjoin.Checked = $true
    $script:cmbScope.SelectedIndex = 0
    Assert-True (-not $script:chkRemove.Enabled -and -not $script:chkRemove.Checked -and -not $script:chkUnjoin.Enabled -and -not $script:chkUnjoin.Checked) 'Switching Undo scope back to Local must disable and uncheck removal options.'
    # Check clearing undo site name does not wipe master/target siteName
    $script:tbUndoSite.Text = ''
    Assert-True ($script:tbSite.Text -eq 'offline') 'Undo site field must be isolated from Master/Target siteName.'
    $script:tbUndoSite.Text = 'offline'
    $pngUndo = Save-Screenshot 'gui-undo.png'

    Invoke-ControlClick $script:btnUndoExecute
    Assert-True ($script:alerts.Count -eq 1 -and -not (Test-Path -LiteralPath (Join-Path $sandbox 'undo-received.json'))) 'Undo execution must require a preview.'
    $script:alerts.Clear()
    Invoke-ControlClick $script:btnUndoPreview;Wait-TestJob
    Assert-True ([bool]$script:undoPreviewSignature) 'A successful undo preview must be recorded.'

    Invoke-ControlClick $script:btnBackUndo
    Invoke-ControlClick $script:btnRoleMaster
    Invoke-ControlClick $script:btnConnect;Wait-TestJob
    Assert-True (-not $script:undoPreviewSignature) 'A connection after preview changes journals and must invalidate the old undo preview.'

    Invoke-ControlClick $script:btnBackMaster
    Invoke-ControlClick $script:btnRoleUndo
    Invoke-ControlClick $script:btnUndoPreview;Wait-TestJob
    Invoke-ControlClick $script:btnUndoExecute;Wait-TestJob
    $undo=Get-Content -LiteralPath (Join-Path $sandbox 'undo-received.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    Assert-True ($undo.Force -and -not $undo.DryRun -and $undo.Scope -eq 'Local' -and $undo.SiteName -eq 'offline') 'The reviewed undo selection must reach execution.'
    $passed++

    # 6. Back to Home -> Target page init refreshes IP, shows banner, clears authKey, hides stale banner on rerun
    Invoke-ControlClick $script:btnBackUndo
    Invoke-ControlClick $script:btnRoleTarget
    Assert-True ($script:currentPage -eq 'Target' -and $script:pageTarget.Visible) 'Target button must open the Target setup page.'
    $script:tbAuthKey.Text='synthetic-key';$script:chkOnline.Checked=$true
    $pngTargetBefore = Save-Screenshot 'gui-target.png'
    Invoke-ControlClick $script:btnInit;Wait-TestJob
    $received=Get-Content -LiteralPath (Join-Path $sandbox 'received.json') -Raw -Encoding UTF8 | ConvertFrom-Json
    $saved=Read-ZcConfig -Path (Join-Path $sandbox 'config.json') -CredentialRoot $script:CredentialRoot
    Assert-True ($received.Mode -eq 1 -and $received.Online -and $script:tbJump.Text -eq '100.64.0.20' -and $script:lastSetupIp -eq '100.64.0.20' -and -not $saved.authKey -and -not $script:tbAuthKey.Text -and $script:resultBanner.Visible) 'Initialization must refresh the address, show result banner, and clear the stored auth key.'
    $pngTargetAfter = Save-Screenshot 'gui-target-done.png'
    $passed++

    # 7. Audit regression checks: whitespace password, siteName validation, hidden port isolation,
    #    tab order, consistent Master height, secret visibility reset, extraForwards validation,
    #    stale banner cleared on failed rerun, and advertisedRoutes/profilePath preserved.
    $script:tbJump.Text = '100.64.0.99'
    Assert-True ($script:lastSetupIp -eq '100.64.0.20') 'Modifying Master IP must not corrupt Target lastSetupIp.'
    $script:tbAuthKey.Text = 'synthetic-key'
    $env:KIT_GUI_TEST_EXIT = '9'
    Invoke-ControlClick $script:btnInit;Wait-TestJob
    Assert-True (-not $script:resultBanner.Visible -and $script:targetTipLabel.Visible) 'Failed rerun must not keep a stale green success banner.'
    $env:KIT_GUI_TEST_EXIT = ''

    # Tab order checks (Target)
    Assert-True ($script:tbSite.TabIndex -lt $script:tbOpsUser.TabIndex -and $script:tbOpsUser.TabIndex -lt $script:tbOpsPass.TabIndex -and $script:tbOpsPass.TabIndex -lt $script:tbAuthKey.TabIndex) 'Target TabIndex must follow visual field order.'

    # Secret visibility reset on Home
    $script:tbOpsPass.UseSystemPasswordChar = $false
    $script:tbAuthKey.UseSystemPasswordChar = $false
    Invoke-ControlClick $script:btnBackTarget
    Assert-True ($script:tbOpsPass.UseSystemPasswordChar -and $script:tbAuthKey.UseSystemPasswordChar -and $script:btnShowPassTarget.Text -eq '显示' -and $script:btnShowAuth.Text -eq '显示') 'Returning Home must hide revealed secrets.'

    # Master height consistency, Tab order, whitespace/siteName/extraForwards validation, hidden port isolation
    Invoke-ControlClick $script:btnRoleMaster
    $script:cmbMode.SelectedIndex = 0
    Invoke-ControlClick $script:btnBackMaster
    Invoke-ControlClick $script:btnRoleMaster
    $hEnter = $form.ClientSize.Height
    $script:cmbMode.SelectedIndex = 1
    $script:cmbMode.SelectedIndex = 0
    $hToggle = $form.ClientSize.Height
    Assert-True ($hEnter -eq $hToggle) "Master Direct height must be consistent (enter=$hEnter, toggle=$hToggle)."
    Assert-True ($script:cmbMode.TabIndex -lt $script:tbJump.TabIndex -and $script:tbJump.TabIndex -lt $script:tbSite.TabIndex -and $script:tbSite.TabIndex -lt $script:tbOpsUser.TabIndex -and $script:tbOpsPass.TabIndex -lt $script:btnShowPassMaster.TabIndex) 'Master TabIndex must follow visual field order.'

    $script:tbDb.Text = ''
    Save-Config
    $script:tbDb.Text = '13306'

    $oldPass = $script:tbOpsPass.Text; $oldSite = $script:tbSite.Text
    $script:tbOpsPass.Text = '   '
    $threw = $false; try { Assert-ConnectionFields } catch { $threw = $true }
    Assert-True $threw 'Whitespace-only password must be rejected in Master.'
    $script:tbOpsPass.Text = $oldPass

    $script:tbSite.Text = ''
    $threw = $false; try { Assert-ConnectionFields } catch { $threw = $true }
    Assert-True $threw 'Empty siteName must be rejected in Master.'
    $script:tbSite.Text = 'bad site!'
    $threw = $false; try { Assert-ConnectionFields } catch { $threw = $true }
    Assert-True $threw 'Invalid siteName characters must be rejected in Master.'
    $script:tbSite.Text = $oldSite

    $script:cmbMode.SelectedIndex = 1
    $script:tbTarget.Text = '192.168.1.100'
    $script:tbExtra.Text = '23389：192.168.1.20:3389'
    $threw = $false; try { Assert-ConnectionFields } catch { $threw = $true }
    Assert-True $threw 'extraForwards with fullwidth colon must be rejected.'
    $script:tbExtra.Text = ''
    $script:cmbMode.SelectedIndex = 0

    # Preserve advertiseRoutes and profilePath on Save-Config
    $script:cfg | Add-Member -NotePropertyName advertiseRoutes -NotePropertyValue @('10.20.0.0/24') -Force
    $script:cfg | Add-Member -NotePropertyName profilePath -NotePropertyValue 'D:\custom-profile.md' -Force
    Save-Config
    $preserved = Read-ZcConfig -Path (Join-Path $sandbox 'config.json') -CredentialRoot $script:CredentialRoot
    Assert-True ((@($preserved.advertiseRoutes) -join ',') -eq '10.20.0.0/24' -and $preserved.profilePath -eq 'D:\custom-profile.md') 'Save-Config must preserve existing advertiseRoutes and profilePath.'
    $passed++

    # 8. Second-round audit regression checks (5 fixes):
    #    8a. UndoPreview history log isolation
    Invoke-ControlClick $script:btnBackMaster
    Invoke-ControlClick $script:btnRoleUndo
    $env:KIT_GUI_TEST_UNDO_OUT = 'No journals found'
    Invoke-ControlClick $script:btnUndoPreview;Wait-TestJob
    Assert-True ($script:status.Text -match '未找到匹配的可撤销记录') "Empty undo preview should report no records; got '$($script:status.Text)'."
    $env:KIT_GUI_TEST_UNDO_OUT = 'WOULD_REMOVE_ITEM'
    Invoke-ControlClick $script:btnUndoPreview;Wait-TestJob
    $env:KIT_GUI_TEST_UNDO_OUT = ''
    Assert-True ($script:log.Text -match 'No journals found' -and $script:status.Text -match '预览成功；查看日志后可执行撤销') "Second undo preview must ignore prior run logs; got '$($script:status.Text)'."
    $passed++

    #    8b. Undo container-level TabIndex order
    Assert-True ($undoCard.TabIndex -eq 0 -and $script:btnUndoPreview.TabIndex -eq 1 -and $script:btnUndoExecute.TabIndex -eq 2 -and $script:undoLogSlot.TabIndex -eq 3 -and $script:btnBackUndo.Parent.TabIndex -eq 4) 'Undo top-level container TabIndex order must match visual layout.'
    $passed++

    #    8c. SiteSetup prefers authoritative access-result.txt over stale config.json; falls back if missing
    Invoke-ControlClick $script:btnBackUndo
    Invoke-ControlClick $script:btnRoleTarget
    Assert-True ($targetCard.TabIndex -eq 0 -and $script:btnInit.TabIndex -eq 1 -and $script:resultBanner.TabIndex -eq 2 -and $script:targetLogSlot.TabIndex -eq 3 -and $script:btnBackTarget.Parent.TabIndex -eq 4) 'Target top-level container TabIndex order must match visual layout.'
    $script:tbAuthKey.Text = 'synthetic-key'
    $env:KIT_GUI_TEST_RESULT_JUMP = '100.64.0.25'
    $env:KIT_GUI_TEST_CONFIG_JUMP = '100.64.0.11'
    Invoke-ControlClick $script:btnInit;Wait-TestJob
    $env:KIT_GUI_TEST_RESULT_JUMP = '';$env:KIT_GUI_TEST_CONFIG_JUMP = ''
    Assert-True ($script:lastSetupIp -eq '100.64.0.25' -and $script:tbJump.Text -eq '100.64.0.25') "SiteSetup must prefer access-result.txt IP over stale config.json; got '$($script:lastSetupIp)'."
    $savedNew = Read-ZcConfig -Path (Join-Path $sandbox 'config.json') -CredentialRoot $script:CredentialRoot
    Assert-True ($savedNew.jumpHost -eq '100.64.0.25') 'SiteSetup must persist the authoritative IP back into config.json.'

    $script:tbAuthKey.Text = 'synthetic-key'
    $env:KIT_GUI_TEST_NO_RESULT_FILE = '1'
    $env:KIT_GUI_TEST_CONFIG_JUMP = '100.64.0.33'
    Invoke-ControlClick $script:btnInit;Wait-TestJob
    $env:KIT_GUI_TEST_NO_RESULT_FILE = '';$env:KIT_GUI_TEST_CONFIG_JUMP = ''
    Assert-True ($script:lastSetupIp -eq '100.64.0.33' -and $script:tbJump.Text -eq '100.64.0.33') "SiteSetup must fall back to config.json jumpHost when access-result.txt is absent; got '$($script:lastSetupIp)'."
    $passed++

    #    8d. Master container-level TabIndex order & btnSaveMaster validates extraForwards in Forward mode
    Invoke-ControlClick $script:btnBackTarget
    Invoke-ControlClick $script:btnRoleMaster
    Assert-True ($script:masterCard.TabIndex -eq 0 -and $script:masterActionPanel.TabIndex -eq 1 -and $script:masterLogSlot.TabIndex -eq 2 -and $script:btnBackMaster.Parent.TabIndex -eq 3 -and $script:panelForward.TabIndex -eq 6) 'Master top-level container TabIndex order must match visual layout.'
    $script:cmbMode.SelectedIndex = 1
    $script:tbTarget.Text = '192.168.1.100'
    $script:tbExtra.Text = '23389:192.168.1.20:3389'
    Invoke-ControlClick $script:btnSaveMaster
    Assert-True ($script:alerts.Count -eq 0) 'Valid extraForwards must save without error.'
    $script:tbExtra.Text = '23389：192.168.1.20:3389'
    Invoke-ControlClick $script:btnSaveMaster
    Assert-True ($script:alerts.Count -eq 1) 'btnSaveMaster must reject fullwidth colon extraForwards in Forward mode.'
    $script:alerts.Clear()
    $afterBad1 = Read-ZcConfig -Path (Join-Path $sandbox 'config.json') -CredentialRoot $script:CredentialRoot
    Assert-True ((@($afterBad1.extraForwards) -join ',') -eq '23389:192.168.1.20:3389') 'Invalid fullwidth extraForwards must not be written to config.json.'
    $script:tbExtra.Text = '70000:192.168.1.20:3389'
    Invoke-ControlClick $script:btnSaveMaster
    Assert-True ($script:alerts.Count -eq 1) 'btnSaveMaster must reject out-of-range port in extraForwards in Forward mode.'
    $script:alerts.Clear()
    $afterBad2 = Read-ZcConfig -Path (Join-Path $sandbox 'config.json') -CredentialRoot $script:CredentialRoot
    Assert-True ((@($afterBad2.extraForwards) -join ',') -eq '23389:192.168.1.20:3389') 'Out-of-range extraForwards must not be written to config.json.'
    $script:tbExtra.Text = ''
    $script:cmbMode.SelectedIndex = 0
    $passed++

    #    8e. btnStop disabled/enabled visual styling & confirm-dialog exit race condition
    Assert-True (-not $script:btnStop.Enabled -and $script:btnStop.BackColor -eq [Drawing.Color]::White -and $script:btnStop.ForeColor -eq $colorMuted -and $script:btnStop.FlatAppearance.BorderColor -eq $colorBorder) 'Idle btnStop must be disabled with white bg, muted text, and border color.'
    $env:KIT_GUI_TEST_SLEEP_MS = '3000'
    Invoke-ControlClick $script:btnConnect
    Assert-True ($script:btnStop.Enabled -and $script:btnStop.BackColor -eq [Drawing.Color]::White -and $script:btnStop.ForeColor -eq $colorDanger -and $script:btnStop.FlatAppearance.BorderColor -eq $colorDanger) 'Running btnStop must be enabled with white bg, danger text, and danger border.'
    # Simulate process exiting while confirmation dialog is open
    $script:raceStatusBefore = ''
    function Confirm-GuiAction([string]$Text){
        if ($script:proc -and -not $script:proc.HasExited) { $script:proc.Kill(); [void]$script:proc.WaitForExit(3000) }
        Complete-Engine
        $script:raceStatusBefore = $script:status.Text
        return $true
    }
    Invoke-ControlClick $script:btnStop
    Assert-True ($script:alerts.Count -eq 0 -and -not $script:cancelled -and $script:status.Text -eq $script:raceStatusBefore) 'Confirming stop after process already exited must not throw or overwrite status.'
    # Restore confirm mock and verify normal stop kills active job and resets style
    function Confirm-GuiAction([string]$Text){return $true}
    Invoke-ControlClick $script:btnConnect
    Invoke-ControlClick $script:btnStop
    Assert-True (-not $script:btnStop.Enabled -and $script:cancelled) 'Stopping an active job must disable btnStop and mark cancelled after Kill succeeds.'
    Wait-TestJob
    $env:KIT_GUI_TEST_SLEEP_MS = ''
    Assert-True ($script:status.Text -match '任务已手动停止' -and -not $script:btnStop.Enabled -and $script:btnStop.ForeColor -eq $colorMuted -and $script:btnStop.FlatAppearance.BorderColor -eq $colorBorder) 'Completed stopped job must report manual stop and restore muted disabled style.'
    $passed++

    # 9. No unexpected dialogs or plaintext secrets
    Assert-True ($script:alerts.Count -eq 0) 'No unexpected GUI error dialog is allowed.'
    Assert-True (-not ([IO.File]::ReadAllText((Join-Path $sandbox 'config.json')) -match 'synthetic-password|synthetic-key')) 'GUI actions must not persist plaintext secrets.'
    $passed++

    Write-Output "PASS: $passed GUI event checks (actual controls; stub engines and dialogs; no remote access)."
    Write-Output "PREVIEW_HOME: $pngHome"
    Write-Output "PREVIEW_TARGET: $pngTargetBefore"
    Write-Output "PREVIEW_TARGET_DONE: $pngTargetAfter"
    Write-Output "PREVIEW_MASTER_DIRECT: $pngMasterDirect"
    Write-Output "PREVIEW_MASTER_FORWARD: $pngMasterForward"
    Write-Output "PREVIEW_UNDO: $pngUndo"
} finally {
    if($script:proc -and -not $script:proc.HasExited){$script:proc.Kill()}
    if($form){$form.Dispose()}
    $env:KIT_GUI_TEST_VAULT=$priorVault;$env:KIT_GUI_TEST_EXIT=$priorExit
    $env:KIT_GUI_TEST_RESULT_JUMP=$priorResultJump;$env:KIT_GUI_TEST_CONFIG_JUMP=$priorConfigJump
    $env:KIT_GUI_TEST_NO_RESULT_FILE=$priorNoResultFile;$env:KIT_GUI_TEST_SLEEP_MS=$priorSleepMs
    $env:KIT_GUI_TEST_UNDO_OUT=$priorUndoOut
}
