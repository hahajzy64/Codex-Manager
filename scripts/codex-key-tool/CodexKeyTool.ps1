[CmdletBinding()]
param()

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

Add-Type -AssemblyName System.Windows.Forms
Add-Type -AssemblyName System.Drawing

$CodexManagerBaseUrl = "https://codexmanager.tools.home.arpa/v1"
$ConfigTemplatePath = Join-Path $PSScriptRoot "CodexManager.config.toml"

function Get-CodexPaths {
    $userProfile = [Environment]::GetFolderPath([Environment+SpecialFolder]::UserProfile)
    if ([string]::IsNullOrWhiteSpace($userProfile)) {
        throw "Unable to resolve the current Windows user profile."
    }

    $codexDir = Join-Path $userProfile ".codex"
    return [pscustomobject]@{
        CodexDir  = $codexDir
        AuthPath  = Join-Path $codexDir "auth.json"
        ConfigPath = Join-Path $codexDir "config.toml"
        BackupRoot = Join-Path $codexDir "backups\codex-key-tool"
    }
}

function Normalize-BaseUrl {
    param([Parameter(Mandatory = $true)][string]$Value)

    $candidate = $Value.Trim().TrimEnd('/')
    if ([string]::IsNullOrWhiteSpace($candidate)) {
        throw "Base URL is required."
    }

    $uri = $null
    if (-not [Uri]::TryCreate($candidate, [UriKind]::Absolute, [ref]$uri)) {
        throw "Base URL must be an absolute HTTP or HTTPS URL."
    }
    if ($uri.Scheme -ne "http" -and $uri.Scheme -ne "https") {
        throw "Base URL must use HTTP or HTTPS."
    }
    if (-not [string]::IsNullOrEmpty($uri.UserInfo) -or
        -not [string]::IsNullOrEmpty($uri.Query) -or
        -not [string]::IsNullOrEmpty($uri.Fragment)) {
        throw "Base URL cannot contain credentials, a query string, or a fragment."
    }

    if (-not $candidate.EndsWith("/v1", [StringComparison]::OrdinalIgnoreCase)) {
        $candidate += "/v1"
    }
    return $candidate
}

function Escape-TomlString {
    param([Parameter(Mandatory = $true)][string]$Value)
    return $Value.Replace('\', '\\').Replace('"', '\"')
}

function Build-AuthJson {
    param([Parameter(Mandatory = $true)][string]$ApiKey)

    $auth = [ordered]@{
        OPENAI_API_KEY = $ApiKey
        auth_mode = "apikey"
    }
    return (($auth | ConvertTo-Json -Depth 4) + [Environment]::NewLine)
}

function Set-RootTomlValue {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$Lines,
        [Parameter(Mandatory = $true)][string]$Key,
        [Parameter(Mandatory = $true)][string]$RenderedValue
    )

    $firstSection = $Lines.Count
    for ($index = 0; $index -lt $Lines.Count; $index++) {
        if ($Lines[$index] -match '^\s*\[') {
            $firstSection = $index
            break
        }
    }

    $pattern = '^\s*' + [regex]::Escape($Key) + '\s*='
    for ($index = 0; $index -lt $firstSection; $index++) {
        if ($Lines[$index] -match $pattern) {
            $Lines[$index] = "$Key = $RenderedValue"
            return
        }
    }

    $Lines.Insert($firstSection, "$Key = $RenderedValue")
}

function Set-ProviderTomlValue {
    param(
        [Parameter(Mandatory = $true)]
        [AllowEmptyCollection()]
        [System.Collections.Generic.List[string]]$Lines,
        [Parameter(Mandatory = $true)][string]$Key,
        [Parameter(Mandatory = $true)][string]$RenderedValue
    )

    $sectionStart = -1
    for ($index = 0; $index -lt $Lines.Count; $index++) {
        if ($Lines[$index] -match '^\s*\[\s*model_providers\.cm\s*\]\s*(?:#.*)?$') {
            $sectionStart = $index
            break
        }
    }

    if ($sectionStart -lt 0) {
        if ($Lines.Count -gt 0 -and -not [string]::IsNullOrWhiteSpace($Lines[$Lines.Count - 1])) {
            $Lines.Add("")
        }
        $Lines.Add("[model_providers.cm]")
        $Lines.Add("$Key = $RenderedValue")
        return
    }

    $sectionEnd = $Lines.Count
    for ($index = $sectionStart + 1; $index -lt $Lines.Count; $index++) {
        if ($Lines[$index] -match '^\s*\[') {
            $sectionEnd = $index
            break
        }
    }

    $pattern = '^\s*' + [regex]::Escape($Key) + '\s*='
    for ($index = $sectionStart + 1; $index -lt $sectionEnd; $index++) {
        if ($Lines[$index] -match $pattern) {
            $Lines[$index] = "$Key = $RenderedValue"
            return
        }
    }

    $Lines.Insert($sectionEnd, "$Key = $RenderedValue")
}

function Build-ConfigToml {
    param(
        [Parameter(Mandatory = $true)][string]$ConfigPath,
        [Parameter(Mandatory = $true)][string]$BaseUrl
    )

    $content = if (Test-Path -LiteralPath $ConfigPath) {
        [System.IO.File]::ReadAllText($ConfigPath)
    }
    else {
        ""
    }

    $lines = [System.Collections.Generic.List[string]]::new()
    if (-not [string]::IsNullOrEmpty($content)) {
        foreach ($line in ($content -split '\r?\n')) {
            $lines.Add($line)
        }
        while ($lines.Count -gt 0 -and $lines[$lines.Count - 1] -eq "") {
            $lines.RemoveAt($lines.Count - 1)
        }
    }

    Set-RootTomlValue -Lines $lines -Key "model_provider" -RenderedValue '"cm"'
    Set-ProviderTomlValue -Lines $lines -Key "name" -RenderedValue '"CodexManager"'
    Set-ProviderTomlValue -Lines $lines -Key "base_url" -RenderedValue ('"' + (Escape-TomlString $BaseUrl) + '"')
    Set-ProviderTomlValue -Lines $lines -Key "wire_api" -RenderedValue '"responses"'
    Set-ProviderTomlValue -Lines $lines -Key "supports_websockets" -RenderedValue "true"

    return (($lines -join [Environment]::NewLine) + [Environment]::NewLine)
}

function Write-Utf8Atomic {
    param(
        [Parameter(Mandatory = $true)][string]$Path,
        [Parameter(Mandatory = $true)][string]$Content
    )

    $tempPath = "$Path.codex-key-tool.tmp"
    $encoding = New-Object System.Text.UTF8Encoding($false)
    try {
        [System.IO.File]::WriteAllText($tempPath, $Content, $encoding)
        Move-Item -LiteralPath $tempPath -Destination $Path -Force
    }
    finally {
        if (Test-Path -LiteralPath $tempPath) {
            Remove-Item -LiteralPath $tempPath -Force
        }
    }
}

function Copy-FileAtomic {
    param(
        [Parameter(Mandatory = $true)][string]$SourcePath,
        [Parameter(Mandatory = $true)][string]$DestinationPath
    )

    if (-not (Test-Path -LiteralPath $SourcePath -PathType Leaf)) {
        throw "Prebuilt Codex config was not found: $SourcePath"
    }

    $tempPath = "$DestinationPath.codex-key-tool.tmp"
    try {
        Copy-Item -LiteralPath $SourcePath -Destination $tempPath -Force
        Move-Item -LiteralPath $tempPath -Destination $DestinationPath -Force
    }
    finally {
        if (Test-Path -LiteralPath $tempPath) {
            Remove-Item -LiteralPath $tempPath -Force
        }
    }
}

function Protect-SecretFile {
    param([Parameter(Mandatory = $true)][string]$Path)

    try {
        $currentUser = [Security.Principal.WindowsIdentity]::GetCurrent()
        $acl = New-Object Security.AccessControl.FileSecurity
        $acl.SetAccessRuleProtection($true, $false)
        $acl.SetOwner($currentUser.User)

        $sids = @(
            $currentUser.User,
            (New-Object Security.Principal.SecurityIdentifier("S-1-5-18")),
            (New-Object Security.Principal.SecurityIdentifier("S-1-5-32-544"))
        )
        foreach ($sid in $sids) {
            $rule = New-Object Security.AccessControl.FileSystemAccessRule(
                $sid,
                [Security.AccessControl.FileSystemRights]::FullControl,
                [Security.AccessControl.AccessControlType]::Allow
            )
            $acl.AddAccessRule($rule)
        }
        Set-Acl -LiteralPath $Path -AclObject $acl
        return $null
    }
    catch {
        return "Could not tighten file permissions: $($_.Exception.Message)"
    }
}

function New-ConfigBackup {
    param([Parameter(Mandatory = $true)]$Paths)

    New-Item -ItemType Directory -Path $Paths.BackupRoot -Force | Out-Null
    $stamp = Get-Date -Format "yyyyMMdd-HHmmss-fff"
    $backupDir = Join-Path $Paths.BackupRoot $stamp
    New-Item -ItemType Directory -Path $backupDir -Force | Out-Null

    foreach ($item in @(
        @{ Path = $Paths.AuthPath; Name = "auth.json" },
        @{ Path = $Paths.ConfigPath; Name = "config.toml" }
    )) {
        if (Test-Path -LiteralPath $item.Path) {
            $backupFile = Join-Path $backupDir $item.Name
            Copy-Item -LiteralPath $item.Path -Destination $backupFile
            if ($item.Name -eq "auth.json") {
                Protect-SecretFile -Path $backupFile | Out-Null
            }
        }
        else {
            New-Item -ItemType File -Path (Join-Path $backupDir ($item.Name + ".absent")) | Out-Null
        }
    }

    return $backupDir
}

function Restore-ConfigBackup {
    param(
        [Parameter(Mandatory = $true)]$Paths,
        [Parameter(Mandatory = $true)][string]$BackupDir
    )

    New-Item -ItemType Directory -Path $Paths.CodexDir -Force | Out-Null
    foreach ($item in @(
        @{ Path = $Paths.AuthPath; Name = "auth.json" },
        @{ Path = $Paths.ConfigPath; Name = "config.toml" }
    )) {
        $backupFile = Join-Path $BackupDir $item.Name
        $absentMarker = Join-Path $BackupDir ($item.Name + ".absent")
        if (Test-Path -LiteralPath $backupFile) {
            Copy-Item -LiteralPath $backupFile -Destination $item.Path -Force
        }
        elseif (Test-Path -LiteralPath $absentMarker) {
            if (Test-Path -LiteralPath $item.Path) {
                Remove-Item -LiteralPath $item.Path -Force
            }
        }
        else {
            throw "Backup is incomplete: $BackupDir"
        }
    }

    if (Test-Path -LiteralPath $Paths.AuthPath) {
        Protect-SecretFile -Path $Paths.AuthPath | Out-Null
    }
}

function Apply-CodexConfiguration {
    param(
        [Parameter(Mandatory = $true)]$Paths,
        [Parameter(Mandatory = $true)][string]$BaseUrl,
        [Parameter(Mandatory = $true)][string]$ConfigTemplatePath
    )

    $normalizedUrl = Normalize-BaseUrl $BaseUrl

    New-Item -ItemType Directory -Path $Paths.CodexDir -Force | Out-Null
    $backupDir = New-ConfigBackup -Paths $Paths
    try {
        Copy-FileAtomic -SourcePath $ConfigTemplatePath -DestinationPath $Paths.ConfigPath
        if (Test-Path -LiteralPath $Paths.AuthPath) {
            Remove-Item -LiteralPath $Paths.AuthPath -Force
        }
        return [pscustomobject]@{
            BaseUrl = $normalizedUrl
            BackupDir = $backupDir
        }
    }
    catch {
        Restore-ConfigBackup -Paths $Paths -BackupDir $backupDir
        throw
    }
}

$paths = Get-CodexPaths
$form = New-Object Windows.Forms.Form
$form.Text = "CodexManager Setup Tool"
$form.StartPosition = "CenterScreen"
$form.Size = New-Object Drawing.Size(620, 280)
$form.MinimumSize = New-Object Drawing.Size(620, 280)
$form.MaximizeBox = $false
$form.Font = New-Object Drawing.Font("Segoe UI", 10)

$title = New-Object Windows.Forms.Label
$title.Text = "Prepare Codex App for CodexManager"
$title.Location = New-Object Drawing.Point(24, 20)
$title.AutoSize = $true
$title.Font = New-Object Drawing.Font("Segoe UI Semibold", 13)
$form.Controls.Add($title)

$baseLabel = New-Object Windows.Forms.Label
$baseLabel.Text = "CodexManager Base URL"
$baseLabel.Location = New-Object Drawing.Point(24, 64)
$baseLabel.AutoSize = $true
$form.Controls.Add($baseLabel)

$baseText = New-Object Windows.Forms.TextBox
$baseText.Location = New-Object Drawing.Point(24, 87)
$baseText.Size = New-Object Drawing.Size(552, 26)
$baseText.Anchor = "Top,Left,Right"
$baseText.Text = $CodexManagerBaseUrl
$baseText.ReadOnly = $true
$form.Controls.Add($baseText)

$status = New-Object Windows.Forms.Label
$status.Text = "Backs up auth.json and config.toml, installs the provider config, and signs Codex out. Fully quit Codex App before applying."
$status.Location = New-Object Drawing.Point(24, 128)
$status.Size = New-Object Drawing.Size(552, 58)
$status.ForeColor = [Drawing.Color]::DimGray
$status.Anchor = "Top,Left,Right"
$form.Controls.Add($status)

$applyButton = New-Object Windows.Forms.Button
$applyButton.Text = "Apply config"
$applyButton.Location = New-Object Drawing.Point(456, 198)
$applyButton.Size = New-Object Drawing.Size(100, 34)
$applyButton.Anchor = "Bottom,Right"
$form.AcceptButton = $applyButton
$form.Controls.Add($applyButton)

$restoreButton = New-Object Windows.Forms.Button
$restoreButton.Text = "Restore latest"
$restoreButton.Location = New-Object Drawing.Point(320, 198)
$restoreButton.Size = New-Object Drawing.Size(124, 34)
$restoreButton.Anchor = "Bottom,Right"
$form.Controls.Add($restoreButton)

$openButton = New-Object Windows.Forms.Button
$openButton.Text = "Open .codex"
$openButton.Location = New-Object Drawing.Point(24, 198)
$openButton.Size = New-Object Drawing.Size(124, 34)
$openButton.Anchor = "Bottom,Left"
$form.Controls.Add($openButton)

$openButton.Add_Click({
    try {
        New-Item -ItemType Directory -Path $paths.CodexDir -Force | Out-Null
        Start-Process explorer.exe -ArgumentList $paths.CodexDir
    }
    catch {
        [Windows.Forms.MessageBox]::Show($_.Exception.Message, "Open failed", "OK", "Error") | Out-Null
    }
})

$restoreButton.Add_Click({
    try {
        $latest = Get-ChildItem -LiteralPath $paths.BackupRoot -Directory -ErrorAction SilentlyContinue |
            Sort-Object Name -Descending |
            Select-Object -First 1
        if ($null -eq $latest) {
            [Windows.Forms.MessageBox]::Show("No backup was found.", "Restore", "OK", "Information") | Out-Null
            return
        }

        $answer = [Windows.Forms.MessageBox]::Show(
            "Restore auth.json and config.toml from:`r`n$($latest.FullName)?",
            "Confirm restore",
            "YesNo",
            "Question"
        )
        if ($answer -ne [Windows.Forms.DialogResult]::Yes) {
            return
        }

        Restore-ConfigBackup -Paths $paths -BackupDir $latest.FullName
        $baseText.Text = $CodexManagerBaseUrl
        [Windows.Forms.MessageBox]::Show(
            "Configuration restored. Fully quit and restart Codex App before using it.",
            "Restore complete",
            "OK",
            "Information"
        ) | Out-Null
    }
    catch {
        [Windows.Forms.MessageBox]::Show($_.Exception.Message, "Restore failed", "OK", "Error") | Out-Null
    }
})

$applyButton.Add_Click({
    $applyButton.Enabled = $false
    try {
        $result = Apply-CodexConfiguration `
            -Paths $paths `
            -BaseUrl $baseText.Text `
            -ConfigTemplatePath $ConfigTemplatePath
        $baseText.Text = $result.BaseUrl

        $message = "CodexManager configuration installed.`r`n`r`nBase URL: $($result.BaseUrl)`r`nBackup: $($result.BackupDir)`r`n`r`nNext: start Codex App, select Sign in another way -> API Key, paste this PC's Platform Key, and continue."
        [Windows.Forms.MessageBox]::Show($message, "Update complete", "OK", "Information") | Out-Null
    }
    catch {
        [Windows.Forms.MessageBox]::Show($_.Exception.Message, "Update failed", "OK", "Error") | Out-Null
    }
    finally {
        $applyButton.Enabled = $true
    }
})

[void]$form.ShowDialog()
