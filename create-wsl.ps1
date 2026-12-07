<#
.SYNOPSIS
    Interactive wizard to create and provision a new WSL2 distribution.

.DESCRIPTION
    Creates a named WSL2 distribution (default: kali-linux), configures optional
    storage location and global .wslconfig CPU/memory limits, creates the Linux
    user/password, updates the distro, configures zsh or bash (with automatic
    terminal tab title = WSL name), sets up Python + uv with auto-activating
    venvs, optional SSH key, optional native Docker Engine (no Docker Desktop),
    optional PlatformIO, and developer CLIs with optional version pinning.

.EXAMPLE
    .\create-wsl.ps1

.EXAMPLE
    .\create-wsl.ps1 -Name kali-work -BaseDistro kali-linux -Username dev -WithDocker -NonInteractive

.EXAMPLE
    .\create-wsl.ps1 -DryRun
#>

[CmdletBinding()]
param(
    [string]$Name = "",
    [string]$BaseDistro = "",
    [string]$Username = "",
    [string]$Shell = "",
    [string]$MaxCpu = "",
    [string]$MaxMemory = "",
    [string]$StoragePath = "",

    [switch]$SkipUpdate,
    [switch]$CreateSshKey,
    [switch]$NoSshKey,
    [string]$SshComment = "",

    [switch]$WithDocker,
    [switch]$WithPio,

    [switch]$WithoutChrome,
    [switch]$WithoutGo,
    [switch]$WithoutPythonUv,
    [switch]$WithoutNode,
    [switch]$WithoutTerraform,
    [switch]$WithoutAws,
    [switch]$WithoutClaude,
    [switch]$WithoutKiro,
    [switch]$WithoutAntigravity,
    [switch]$WithoutCodex,
    [switch]$WithoutCode,
    [switch]$WithoutSetupScripts,

    [string]$GoVersion = "latest",
    [string]$PythonVersion = "latest",
    [string]$UvVersion = "latest",
    [string]$NodeVersion = "lts",
    [string]$TerraformVersion = "latest",
    [string]$AwsVersion = "latest",
    [string]$ClaudeVersion = "latest",
    [string]$KiroVersion = "latest",
    [string]$CodexVersion = "latest",
    [string]$PioVersion = "latest",

    [switch]$NonInteractive,
    [switch]$DryRun
)

Set-StrictMode -Version Latest
$ErrorActionPreference = "Stop"

# Ensure wsl.exe outputs UTF-8 cleanly in both PowerShell 5.1 and 7+.
$env:WSL_UTF8 = "1"

$ScriptRoot = Split-Path -Parent $MyInvocation.MyCommand.Path
$RepoRoot = $ScriptRoot
$ProvisionScript = Join-Path $ScriptRoot "scripts\provision.sh"
$TemplatesDir = Join-Path $ScriptRoot "templates"

# ---------------------------------------------------------------- helpers
function Write-Header {
    param([string]$Text)
    Write-Host ""
    Write-Host "================================================================" -ForegroundColor Cyan
    Write-Host "  $Text" -ForegroundColor Cyan
    Write-Host "================================================================" -ForegroundColor Cyan
}

function Write-Info {
    param([string]$Text)
    Write-Host "[INFO]  $Text" -ForegroundColor Cyan
}

function Write-Ok {
    param([string]$Text)
    Write-Host "[OK]    $Text" -ForegroundColor Green
}

function Write-Warn {
    param([string]$Text)
    Write-Host "[WARN]  $Text" -ForegroundColor Yellow
}

function Write-Err {
    param([string]$Text)
    Write-Host "[ERR]   $Text" -ForegroundColor Red
}

function Read-Default {
    param(
        [string]$Prompt,
        [string]$Default = ""
    )
    if ($Default -ne "") {
        $reply = Read-Host "$Prompt [$Default]"
    } else {
        $reply = Read-Host "$Prompt"
    }
    if ([string]::IsNullOrWhiteSpace($reply)) {
        return $Default
    }
    return $reply.Trim()
}

function Read-YesNo {
    param(
        [string]$Prompt,
        [bool]$Default = $false
    )
    $hint = if ($Default) { "Y/n" } else { "y/N" }
    while ($true) {
        $reply = Read-Host "$Prompt [$hint]"
        if ([string]::IsNullOrWhiteSpace($reply)) {
            return $Default
        }
        switch ($reply.Trim().ToLowerInvariant()) {
            "y"   { return $true }
            "yes" { return $true }
            "n"   { return $false }
            "no"  { return $false }
            default { Write-Warn "Please answer y or n." }
        }
    }
}

function ConvertFrom-SecureStringPlain {
    param([System.Security.SecureString]$Secure)
    if ($null -eq $Secure) { return "" }
    $bstr = [System.Runtime.InteropServices.Marshal]::SecureStringToBSTR($Secure)
    try {
        return [System.Runtime.InteropServices.Marshal]::PtrToStringBSTR($bstr)
    } finally {
        [System.Runtime.InteropServices.Marshal]::ZeroFreeBSTR($bstr)
    }
}

function Read-PasswordConfirmed {
    param([string]$Prompt = "Linux password for user")
    while ($true) {
        $p1 = Read-Host $Prompt -AsSecureString
        $s1 = ConvertFrom-SecureStringPlain $p1
        if ([string]::IsNullOrEmpty($s1)) {
            Write-Warn "Password cannot be empty."
            continue
        }
        $p2 = Read-Host "Confirm password" -AsSecureString
        $s2 = ConvertFrom-SecureStringPlain $p2
        if ($s1 -ceq $s2) {
            return $p1
        }
        Write-Warn "Passwords did not match. Please try again."
    }
}

function Clean-WslLines {
    param([string[]]$Lines)
    $out = @()
    foreach ($line in $Lines) {
        if ($null -eq $line) { continue }
        $clean = ($line -replace "`0", "").Trim()
        if ($clean -ne "") {
            $out += $clean
        }
    }
    return $out
}

function Get-ExistingWslDistros {
    try {
        $raw = & wsl.exe --list --quiet 2>$null
        return Clean-WslLines $raw
    } catch {
        return @()
    }
}

function Test-WslInstallFlag {
    param([string]$Flag)
    try {
        $helpText = (& wsl.exe --help 2>&1 | Out-String) -replace "`0", ""
        return ($helpText -match [regex]::Escape($Flag))
    } catch {
        return $false
    }
}

function Update-WslConfig {
    param(
        [string]$Processors,
        [string]$Memory
    )
    if ([string]::IsNullOrWhiteSpace($Processors) -and [string]::IsNullOrWhiteSpace($Memory)) {
        return $false
    }

    $configPath = Join-Path $env:USERPROFILE ".wslconfig"
    if ($DryRun) {
        Write-Info "[dry-run] Would update $configPath ([wsl2] processors=$Processors memory=$Memory)"
        return $true
    }

    if (Test-Path $configPath) {
        $stamp = Get-Date -Format "yyyyMMdd-HHmmss"
        $backupPath = "$configPath.$stamp.bak"
        Copy-Item -Path $configPath -Destination $backupPath -Force
        Write-Info "Backed up existing .wslconfig to $backupPath"
        $lines = Get-Content -Path $configPath
    } else {
        $lines = @()
    }

    $result = New-Object System.Collections.Generic.List[string]
    $inWsl2 = $false
    $seenWsl2 = $false
    $setProc = [string]::IsNullOrWhiteSpace($Processors)
    $setMem = [string]::IsNullOrWhiteSpace($Memory)

    foreach ($line in $lines) {
        if ($line -match '^\s*\[([^\]]+)\]\s*$') {
            if ($inWsl2) {
                if (-not $setProc) { $result.Add("processors=$Processors"); $setProc = $true }
                if (-not $setMem)  { $result.Add("memory=$Memory");         $setMem = $true }
            }
            $secName = $Matches[1].Trim().ToLowerInvariant()
            $inWsl2 = ($secName -eq "wsl2")
            if ($inWsl2) { $seenWsl2 = $true }
            $result.Add($line)
            continue
        }

        if ($inWsl2 -and (-not $setProc) -and ($line -match '^\s*processors\s*=')) {
            $result.Add("processors=$Processors")
            $setProc = $true
            continue
        }
        if ($inWsl2 -and (-not $setMem) -and ($line -match '^\s*memory\s*=')) {
            $result.Add("memory=$Memory")
            $setMem = $true
            continue
        }
        $result.Add($line)
    }

    if ($inWsl2) {
        if (-not $setProc) { $result.Add("processors=$Processors"); $setProc = $true }
        if (-not $setMem)  { $result.Add("memory=$Memory");         $setMem = $true }
    } elseif (-not $seenWsl2) {
        if ($result.Count -gt 0 -and $result[$result.Count - 1] -ne "") {
            $result.Add("")
        }
        $result.Add("[wsl2]")
        if (-not $setProc) { $result.Add("processors=$Processors") }
        if (-not $setMem)  { $result.Add("memory=$Memory") }
    }

    $utf8NoBom = New-Object System.Text.UTF8Encoding($false)
    [System.IO.File]::WriteAllLines($configPath, $result, $utf8NoBom)
    Write-Ok "Updated $configPath"
    return $true
}

function Copy-FileLfToWsl {
    param(
        [string]$DistroName,
        [string]$SourcePath,
        [string]$DestPath,
        [switch]$Executable
    )
    $content = [System.IO.File]::ReadAllText($SourcePath)
    $lfContent = $content -replace "`r`n", "`n"
    $bytes = [System.Text.Encoding]::UTF8.GetBytes($lfContent)
    $b64 = [System.Convert]::ToBase64String($bytes)

    $destDir = ($DestPath -replace '/[^/]+$', '')
    $chmodCmd = if ($Executable) { "chmod 0755 '$DestPath'" } else { "chmod 0644 '$DestPath'" }
    $cmd = "mkdir -p '$destDir' && tr -d '\r\n' | base64 -d > '$DestPath' && $chmodCmd"

    $b64 | & wsl.exe -d $DistroName -u root -- bash -c $cmd
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to copy $SourcePath into WSL ($DestPath)"
    }
}

function Copy-BinaryFileToWsl {
    param(
        [string]$DistroName,
        [string]$SourcePath,
        [string]$DestPath
    )
    $bytes = [System.IO.File]::ReadAllBytes($SourcePath)
    $b64 = [System.Convert]::ToBase64String($bytes)

    $destDir = ($DestPath -replace '/[^/]+$', '')
    $cmd = "mkdir -p '$destDir' && chmod 0755 '$destDir' && tr -d '\r\n' | base64 -d > '$DestPath' && chmod 0644 '$DestPath'"

    $b64 | & wsl.exe -d $DistroName -u root -- bash -c $cmd
    if ($LASTEXITCODE -ne 0) {
        throw "Failed to copy binary file $SourcePath into WSL ($DestPath)"
    }
}

function New-RepoZipArchive {
    param(
        [string]$SourceDir,
        [string]$ZipPath,
        [string[]]$OnlyRelativePaths = @(),
        [switch]$IncludeGit
    )
    Add-Type -AssemblyName System.IO.Compression
    Add-Type -AssemblyName System.IO.Compression.FileSystem

    if (Test-Path $ZipPath) { Remove-Item -Path $ZipPath -Force }

    $rootFull = [System.IO.Path]::GetFullPath($SourceDir).TrimEnd('\', '/')
    $skipDirs = if ($IncludeGit) {
        @('.venv', 'node_modules', '__pycache__')
    } else {
        @('.git', '.venv', 'node_modules', '__pycache__')
    }

    $fs = [System.IO.File]::Open($ZipPath, [System.IO.FileMode]::Create)
    $zip = New-Object System.IO.Compression.ZipArchive($fs, [System.IO.Compression.ZipArchiveMode]::Create, $false)
    $fileCount = 0
    try {
        $filesToAdd = @()
        if ($OnlyRelativePaths.Count -gt 0) {
            foreach ($rel in $OnlyRelativePaths) {
                $full = Join-Path $rootFull $rel
                if (Test-Path -Path $full -PathType Leaf) {
                    $filesToAdd += Get-Item -LiteralPath $full -Force
                }
            }
        } else {
            $filesToAdd = Get-ChildItem -LiteralPath $rootFull -Recurse -File -Force
        }

        foreach ($f in $filesToAdd) {
            $fullPath = $f.FullName
            if (-not $fullPath.StartsWith($rootFull, [System.StringComparison]::OrdinalIgnoreCase)) { continue }
            $relPath = $fullPath.Substring($rootFull.Length).TrimStart('\', '/')
            $entryName = $relPath -replace '\\', '/'

            $segments = $entryName -split '/'
            $skip = $false
            foreach ($seg in $segments) {
                if ($skipDirs -contains $seg) { $skip = $true; break }
            }
            if ($IncludeGit -and $entryName -like '.git/*.lock') { $skip = $true }
            if ($skip) { continue }

            [System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $fullPath, $entryName) | Out-Null
            $fileCount++
        }
    } finally {
        $zip.Dispose()
        $fs.Dispose()
    }
    return $fileCount
}

function Stage-SetupScriptsToWsl {
    param(
        [string]$DistroName,
        [string]$StageRoot,
        [string]$SourceRepoDir
    )
    $extraArgs = @()
    $tmpLocal = Join-Path ([System.IO.Path]::GetTempPath()) ("create-wsl-repo-" + [System.Guid]::NewGuid().ToString("N"))
    New-Item -ItemType Directory -Path $tmpLocal -Force | Out-Null

    try {
        $gitCmd = Get-Command git.exe -ErrorAction SilentlyContinue
        $usedBundle = $false

        if (($null -ne $gitCmd) -and (Test-Path (Join-Path $SourceRepoDir ".git"))) {
            & git.exe -C $SourceRepoDir rev-parse --verify HEAD 2>$null | Out-Null
            if ($LASTEXITCODE -eq 0) {
                $bundleLocal = Join-Path $tmpLocal "setup-scripts.bundle"
                & git.exe -C $SourceRepoDir bundle create $bundleLocal --all 2>$null | Out-Null
                if ($LASTEXITCODE -eq 0 -and (Test-Path $bundleLocal)) {
                    $bundleWsl = "$StageRoot/setup-scripts.bundle"
                    Copy-BinaryFileToWsl -DistroName $DistroName -SourcePath $bundleLocal -DestPath $bundleWsl
                    $extraArgs += @("--setup-scripts-bundle", $bundleWsl)
                    $usedBundle = $true

                    $remoteUrl = (& git.exe -C $SourceRepoDir remote get-url origin 2>$null | Select-Object -First 1)
                    if (-not [string]::IsNullOrWhiteSpace($remoteUrl)) {
                        $extraArgs += @("--setup-scripts-remote", $remoteUrl.Trim())
                    }
                    $branch = (& git.exe -C $SourceRepoDir rev-parse --abbrev-ref HEAD 2>$null | Select-Object -First 1)
                    if (-not [string]::IsNullOrWhiteSpace($branch) -and $branch.Trim() -ne "HEAD") {
                        $extraArgs += @("--setup-scripts-branch", $branch.Trim())
                    }

                    # Also overlay any local uncommitted/untracked files so new scripts are copied too.
                    $dirtyRel = @()
                    $statusLines = & git.exe -C $SourceRepoDir status --porcelain --untracked-files=all 2>$null
                    foreach ($sl in $statusLines) {
                        if ([string]::IsNullOrWhiteSpace($sl) -or $sl.Length -lt 4) { continue }
                        $xy = $sl.Substring(0, 2)
                        if ($xy -match 'D') { continue }
                        $pathPart = $sl.Substring(3).Trim().Trim('"')
                        if ($pathPart -match ' -> ') {
                            $pathPart = ($pathPart -split ' -> ')[-1].Trim('"')
                        }
                        if ($pathPart -ne "") { $dirtyRel += $pathPart }
                    }
                    if ($dirtyRel.Count -gt 0) {
                        $overlayZip = Join-Path $tmpLocal "setup-scripts-overlay.zip"
                        $cnt = New-RepoZipArchive -SourceDir $SourceRepoDir -ZipPath $overlayZip -OnlyRelativePaths $dirtyRel
                        if ($cnt -gt 0) {
                            $zipWsl = "$StageRoot/setup-scripts-overlay.zip"
                            Copy-BinaryFileToWsl -DistroName $DistroName -SourcePath $overlayZip -DestPath $zipWsl
                            $extraArgs += @("--setup-scripts-zip", $zipWsl)
                        }
                    }
                }
            }
        }

        if (-not $usedBundle) {
            $fullZip = Join-Path $tmpLocal "setup-scripts.zip"
            $hasDotGit = Test-Path (Join-Path $SourceRepoDir ".git")
            $cnt = New-RepoZipArchive -SourceDir $SourceRepoDir -ZipPath $fullZip -IncludeGit:$hasDotGit
            if ($cnt -gt 0) {
                $zipWsl = "$StageRoot/setup-scripts.zip"
                Copy-BinaryFileToWsl -DistroName $DistroName -SourcePath $fullZip -DestPath $zipWsl
                $extraArgs += @("--setup-scripts-zip", $zipWsl)
            }
        }
    } finally {
        if (Test-Path $tmpLocal) {
            Remove-Item -Path $tmpLocal -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    return $extraArgs
}

# ---------------------------------------------------------------- preflight
if (-not (Test-Path $ProvisionScript) -or -not (Test-Path $TemplatesDir)) {
    Write-Err "Missing scripts/provision.sh or templates/ alongside create-wsl.ps1."
    exit 1
}

if (-not $DryRun) {
    $wslCmd = Get-Command wsl.exe -ErrorAction SilentlyContinue
    if ($null -eq $wslCmd) {
        Write-Err "wsl.exe was not found. Please enable/install WSL2 on Windows first."
        exit 1
    }
}

# ---------------------------------------------------------------- wizard / inputs
Write-Header "create-wsl: WSL2 Setup Wizard"

$existingDistros = if ($DryRun) { @() } else { Get-ExistingWslDistros }
$supportsNameFlag = if ($DryRun) { $true } else { Test-WslInstallFlag "--name" }
$supportsLocationFlag = if ($DryRun) { $true } else { Test-WslInstallFlag "--location" }

# 1. Base WSL distro
if ([string]::IsNullOrWhiteSpace($BaseDistro)) {
    if ($NonInteractive) {
        $BaseDistro = "kali-linux"
    } else {
        Write-Host "Popular base distros: kali-linux (default), Debian, Ubuntu-24.04, Ubuntu" -ForegroundColor Gray
        Write-Host "Type 'list' to view all distros from 'wsl --list --online'." -ForegroundColor Gray
        while ($true) {
            $choice = Read-Default "Base WSL distro" "kali-linux"
            if ($choice.ToLowerInvariant() -eq "list") {
                & wsl.exe --list --online
                continue
            }
            $BaseDistro = $choice
            break
        }
    }
}

# 2. WSL instance name
if ([string]::IsNullOrWhiteSpace($Name)) {
    $defaultName = $BaseDistro
    if ($NonInteractive) {
        $Name = $defaultName
    } else {
        while ($true) {
            $candidate = Read-Default "WSL instance name" $defaultName
            if ($candidate -notmatch '^[A-Za-z0-9._-]+$') {
                Write-Warn "Name may only contain letters, numbers, '.', '_', and '-'."
                continue
            }
            if ($existingDistros -contains $candidate) {
                Write-Warn "A WSL instance named '$candidate' already exists. Choose another name."
                continue
            }
            $Name = $candidate
            break
        }
    }
} else {
    if ($Name -notmatch '^[A-Za-z0-9._-]+$') {
        Write-Err "Invalid WSL name '$Name'."
        exit 1
    }
    if ((-not $DryRun) -and ($existingDistros -contains $Name)) {
        Write-Err "A WSL instance named '$Name' already exists."
        exit 1
    }
}

# 3. Linux username & password
$defaultUser = ($env:USERNAME -replace '[^a-zA-Z0-9_-]', '').ToLowerInvariant()
if ([string]::IsNullOrWhiteSpace($defaultUser) -or ($defaultUser -notmatch '^[a-z_]')) {
    $defaultUser = "dev"
}
if ([string]::IsNullOrWhiteSpace($Username)) {
    if ($NonInteractive) {
        $Username = $defaultUser
    } else {
        while ($true) {
            $u = Read-Default "Linux username" $defaultUser
            if ($u -notmatch '^[a-z_][a-z0-9_-]{0,31}$' -or $u -eq "root") {
                Write-Warn "Username must be lowercase Linux identifier (not 'root')."
                continue
            }
            $Username = $u
            break
        }
    }
}

$UserPasswordSecure = $null
if (-not $DryRun) {
    $UserPasswordSecure = Read-PasswordConfirmed "Linux password for '$Username'"
}

# 4. Update distro
$doUpdate = -not $SkipUpdate
if (-not $NonInteractive -and -not $SkipUpdate) {
    $doUpdate = Read-YesNo "Update distro packages to latest version?" $true
}

# 5. Shell choice
if ([string]::IsNullOrWhiteSpace($Shell)) {
    if ($NonInteractive) {
        $Shell = "zsh"
    } else {
        while ($true) {
            $s = (Read-Default "Default shell (zsh or bash)" "zsh").ToLowerInvariant()
            if ($s -eq "zsh" -or $s -eq "bash") {
                $Shell = $s
                break
            }
            Write-Warn "Enter 'zsh' or 'bash'."
        }
    }
}

# 6. SSH key
$doSshKey = $false
if ($CreateSshKey) {
    $doSshKey = $true
} elseif ($NoSshKey) {
    $doSshKey = $false
} elseif (-not $NonInteractive) {
    $doSshKey = Read-YesNo "Generate an ed25519 SSH key (for GitLab/GitHub)?" $true
}

$SshPassphraseSecure = $null
if ($doSshKey -and -not $NonInteractive) {
    if ([string]::IsNullOrWhiteSpace($SshComment)) {
        $SshComment = Read-Default "SSH key comment" "$Username@$Name"
    }
    if (Read-YesNo "Protect SSH key with a passphrase?" $false) {
        $SshPassphraseSecure = Read-PasswordConfirmed "SSH key passphrase"
    }
} elseif ($doSshKey -and [string]::IsNullOrWhiteSpace($SshComment)) {
    $SshComment = "$Username@$Name"
}

# 7. CPU & Memory limits (.wslconfig)
$hostCpus = [Environment]::ProcessorCount
if ($hostCpus -lt 1) { $hostCpus = 1 }
if (-not $NonInteractive) {
    Write-Host ""
    Write-Host "WSL2 resource limits (leave blank to keep WSL defaults)." -ForegroundColor Gray
    Write-Host "Note: CPU/memory limits live in %UserProfile%\.wslconfig and apply globally to all WSL2 distros." -ForegroundColor Yellow

    if ([string]::IsNullOrWhiteSpace($MaxCpu)) {
        while ($true) {
            $cpuIn = Read-Default "Max CPU cores (1-$hostCpus, blank = default)" ""
            if ([string]::IsNullOrWhiteSpace($cpuIn)) { break }
            $parsed = 0
            if ([int]::TryParse($cpuIn, [ref]$parsed) -and $parsed -ge 1 -and $parsed -le $hostCpus) {
                $MaxCpu = "$parsed"
                break
            }
            Write-Warn "Enter a whole number between 1 and $hostCpus, or leave blank."
        }
    }

    if ([string]::IsNullOrWhiteSpace($MaxMemory)) {
        while ($true) {
            $memIn = Read-Default "Max memory (e.g. 8GB, 16GB, 4096MB; blank = default)" ""
            if ([string]::IsNullOrWhiteSpace($memIn)) { break }
            if ($memIn -match '^\d+(MB|GB)$') {
                $MaxMemory = $memIn.ToUpperInvariant()
                break
            }
            Write-Warn "Use format like 8GB or 4096MB, or leave blank."
        }
    }

    # 8. Custom WSL storage location
    if ([string]::IsNullOrWhiteSpace($StoragePath)) {
        $StoragePath = Read-Default "Custom WSL storage folder (e.g. D:\WSL\$Name; blank = default WSL storage)" ""
    }
}

# Validate custom name/location against installed wsl.exe version
if ((-not $DryRun) -and ($Name -ne $BaseDistro) -and (-not $supportsNameFlag)) {
    Write-Err "Your installed wsl.exe does not support '--name'. Run 'wsl --update' in an elevated terminal and re-run this script."
    exit 1
}
if ((-not $DryRun) -and (-not [string]::IsNullOrWhiteSpace($StoragePath)) -and (-not $supportsLocationFlag)) {
    Write-Err "Your installed wsl.exe does not support '--location'. Run 'wsl --update' in an elevated terminal and re-run this script."
    exit 1
}

# 9. Docker & PlatformIO prompts
$doDocker = [bool]$WithDocker
$doPio = [bool]$WithPio
if (-not $NonInteractive) {
    Write-Host ""
    if (-not $WithDocker) {
        $doDocker = Read-YesNo "Install native Docker Engine + CLI inside WSL (no Docker Desktop)?" $false
    }
    if (-not $WithPio) {
        $doPio = Read-YesNo "Install PlatformIO (pio) via uv + udev rules + serial groups?" $false
    }
}

# 10. Core apps (enabled by default, optional customize)
$doChrome      = -not $WithoutChrome
$doGo           = -not $WithoutGo
$doPythonUv     = -not $WithoutPythonUv
$doNode         = -not $WithoutNode
$doTerraform    = -not $WithoutTerraform
$doAws         = -not $WithoutAws
$doClaude      = -not $WithoutClaude
$doKiro        = -not $WithoutKiro
$doAntigravity = -not $WithoutAntigravity
$doCodex        = -not $WithoutCodex
$doCode         = -not $WithoutCode
$doSetupScripts = -not $WithoutSetupScripts

if (-not $NonInteractive) {
    Write-Host ""
    Write-Host "Default core apps:" -ForegroundColor Gray
    Write-Host "  Chrome, Go, Python+uv (auto-venv), Node (fnm LTS), Terraform, AWS CLI, Claude, Kiro, Antigravity, Codex, VS Code" -ForegroundColor Gray
    Write-Host "  Plus copying this setup-scripts repo into ~/setup-scripts inside the new WSL" -ForegroundColor Gray
    if (Read-YesNo "Customize which core apps to install?" $false) {
        $doChrome       = Read-YesNo "  Install Google Chrome?" $doChrome
        $doGo           = Read-YesNo "  Install Go?" $doGo
        $doPythonUv     = Read-YesNo "  Install Python + uv (with auto-venv)?" $doPythonUv
        $doNode         = Read-YesNo "  Install Node.js (via fnm, Active LTS)?" $doNode
        $doTerraform    = Read-YesNo "  Install Terraform?" $doTerraform
        $doAws          = Read-YesNo "  Install AWS CLI v2?" $doAws
        $doClaude       = Read-YesNo "  Install Claude CLI?" $doClaude
        $doKiro         = Read-YesNo "  Install Kiro CLI?" $doKiro
        $doAntigravity  = Read-YesNo "  Install Antigravity CLI (agy)?" $doAntigravity
        $doCodex        = Read-YesNo "  Install Codex CLI?" $doCodex
        $doCode         = Read-YesNo "  Configure VS Code CLI (prefers Windows interop)?" $doCode
        $doSetupScripts = Read-YesNo "  Copy this setup-scripts repo into ~/setup-scripts?" $doSetupScripts
    }

    # 11. Optional version pinning
    if (Read-YesNo "Pin specific tool versions instead of 'latest'?" $false) {
        if ($doGo)        { $GoVersion        = Read-Default "  Go version (e.g. 1.24.2)" $GoVersion }
        if ($doPythonUv)  { $PythonVersion    = Read-Default "  Python version (e.g. 3.13)" $PythonVersion }
        if ($doPythonUv -or $doPio) { $UvVersion = Read-Default "  uv version (e.g. 0.6.14)" $UvVersion }
        if ($doNode)      { $NodeVersion      = Read-Default "  Node.js version (e.g. lts, 26, 24)" $NodeVersion }
        if ($doTerraform) { $TerraformVersion = Read-Default "  Terraform version (e.g. 1.11.4)" $TerraformVersion }
        if ($doAws)       { $AwsVersion       = Read-Default "  AWS CLI v2 version (e.g. 2.24.0)" $AwsVersion }
        if ($doClaude)    { $ClaudeVersion    = Read-Default "  Claude CLI version (or stable/latest)" $ClaudeVersion }
        if ($doKiro)      { $KiroVersion      = Read-Default "  Kiro CLI version (e.g. 3.0.0)" $KiroVersion }
        if ($doCodex)     { $CodexVersion     = Read-Default "  Codex CLI version" $CodexVersion }
        if ($doPio)       { $PioVersion       = Read-Default "  PlatformIO version (e.g. 6.2.0)" $PioVersion }
    }
}

# ---------------------------------------------------------------- summary & confirm
Write-Header "Planned WSL Configuration"
Write-Host "  WSL Name:      $Name"
Write-Host "  Base Distro:   $BaseDistro"
Write-Host "  Username:      $Username"
Write-Host "  Shell:         $Shell (with automatic WSL tab title)"
Write-Host "  Distro Update: $(if ($doUpdate) { 'Yes' } else { 'No' })"
Write-Host "  SSH Key:       $(if ($doSshKey) { "Yes ($SshComment)" } else { 'No' })"
Write-Host "  Max CPU:       $(if ($MaxCpu) { "$MaxCpu cores (.wslconfig)" } else { 'WSL default' })"
Write-Host "  Max Memory:    $(if ($MaxMemory) { "$MaxMemory (.wslconfig)" } else { 'WSL default' })"
Write-Host "  Storage Path:  $(if ($StoragePath) { $StoragePath } else { 'WSL default' })"
Write-Host "  Native Docker: $(if ($doDocker) { 'Yes (Docker CE via systemd)' } else { 'No' })"
Write-Host "  PlatformIO:    $(if ($doPio) { "Yes ($PioVersion)" } else { 'No' })"
Write-Host "  Setup Scripts: $(if ($doSetupScripts) { "Yes (copy '$RepoRoot' -> ~/setup-scripts)" } else { 'No' })"

$enabledApps = @()
if ($doChrome)      { $enabledApps += "chrome(latest)" }
if ($doGo)          { $enabledApps += "go($GoVersion)" }
if ($doPythonUv)    { $enabledApps += "python($PythonVersion)+uv($UvVersion)+auto-venv" }
if ($doNode)        { $enabledApps += "node($NodeVersion via fnm)" }
if ($doTerraform)   { $enabledApps += "terraform($TerraformVersion)" }
if ($doAws)         { $enabledApps += "aws($AwsVersion)" }
if ($doClaude)      { $enabledApps += "claude($ClaudeVersion)" }
if ($doKiro)        { $enabledApps += "kiro($KiroVersion)" }
if ($doAntigravity) { $enabledApps += "antigravity(latest)" }
if ($doCodex)       { $enabledApps += "codex($CodexVersion)" }
if ($doCode)        { $enabledApps += "code(interop/cli)" }
Write-Host "  Apps:          $(if ($enabledApps.Count -gt 0) { $enabledApps -join ', ' } else { 'None' })"
Write-Host ""

if (-not $NonInteractive) {
    if (-not (Read-YesNo "Proceed with creating and provisioning '$Name'?" $true)) {
        Write-Info "Cancelled by user."
        exit 0
    }
}

# ---------------------------------------------------------------- step 1: .wslconfig
$wslConfigUpdated = Update-WslConfig -Processors $MaxCpu -Memory $MaxMemory

# ---------------------------------------------------------------- step 2: install WSL distro
Write-Header "Installing WSL Distribution: $Name ($BaseDistro)"

$installArgs = @("--install", "-d", $BaseDistro, "--no-launch", "--web-download")
if ($supportsNameFlag) {
    $installArgs += @("--name", $Name)
}
if (-not [string]::IsNullOrWhiteSpace($StoragePath)) {
    if (-not $DryRun -and -not (Test-Path $StoragePath)) {
        New-Item -ItemType Directory -Path $StoragePath -Force | Out-Null
    }
    $installArgs += @("--location", $StoragePath)
}

if ($DryRun) {
    Write-Info "[dry-run] wsl.exe $($installArgs -join ' ')"
} else {
    Write-Info "Running: wsl.exe $($installArgs -join ' ')"
    & wsl.exe @installArgs
    if ($LASTEXITCODE -ne 0) {
        Write-Err "wsl --install failed with exit code $LASTEXITCODE."
        exit $LASTEXITCODE
    }
    Write-Ok "WSL distro '$Name' installed."
}

# ---------------------------------------------------------------- step 3: create Linux user & password
Write-Header "Creating Linux User: $Username"

if ($DryRun) {
    Write-Info "[dry-run] Would create user '$Username', add to sudo group, and set password via stdin."
} else {
    $createUserCmd = @"
set -euo pipefail
if ! getent group sudo >/dev/null 2>&1; then
    groupadd sudo
fi
if ! id -u '$Username' >/dev/null 2>&1; then
    useradd -m -s /bin/bash -G sudo '$Username'
else
    usermod -aG sudo '$Username'
fi
"@
    $createUserCmd = $createUserCmd -replace "`r`n", "`n"
    & wsl.exe -d $Name -u root -- bash -c $createUserCmd
    if ($LASTEXITCODE -ne 0) {
        Write-Err "Failed to create Linux user '$Username'."
        exit $LASTEXITCODE
    }

    $plainPw = ConvertFrom-SecureStringPlain $UserPasswordSecure
    try {
        "${Username}:${plainPw}" | & wsl.exe -d $Name -u root -- bash -c "tr -d '\r' | chpasswd"
        if ($LASTEXITCODE -ne 0) {
            Write-Err "Failed to set password for '$Username'."
            exit $LASTEXITCODE
        }
    } finally {
        $plainPw = $null
    }
    Write-Ok "User '$Username' created with sudo access."
}

# ---------------------------------------------------------------- step 4: stage & run provision.sh
Write-Header "Provisioning Inside WSL: $Name"

$provArgs = @(
    "--user", $Username,
    "--shell", $Shell,
    "--go-version", $GoVersion,
    "--python-version", $PythonVersion,
    "--uv-version", $UvVersion,
    "--node-version", $NodeVersion,
    "--terraform-version", $TerraformVersion,
    "--aws-version", $AwsVersion,
    "--claude-version", $ClaudeVersion,
    "--kiro-version", $KiroVersion,
    "--codex-version", $CodexVersion,
    "--pio-version", $PioVersion
)
if (-not $doUpdate)      { $provArgs += "--no-update" }
if ($doSshKey)           { $provArgs += @("--create-ssh-key", "--ssh-comment", $SshComment) }
if ($doDocker)           { $provArgs += "--with-docker" }      else { $provArgs += "--without-docker" }
if ($doPio)              { $provArgs += "--with-pio" }         else { $provArgs += "--without-pio" }
if ($doChrome)           { $provArgs += "--with-chrome" }      else { $provArgs += "--without-chrome" }
if ($doGo)               { $provArgs += "--with-go" }          else { $provArgs += "--without-go" }
if ($doPythonUv)         { $provArgs += "--with-python-uv" }   else { $provArgs += "--without-python-uv" }
if ($doNode)             { $provArgs += "--with-node" }        else { $provArgs += "--without-node" }
if ($doTerraform)        { $provArgs += "--with-terraform" }   else { $provArgs += "--without-terraform" }
if ($doAws)              { $provArgs += "--with-aws" }         else { $provArgs += "--without-aws" }
if ($doClaude)           { $provArgs += "--with-claude" }      else { $provArgs += "--without-claude" }
if ($doKiro)             { $provArgs += "--with-kiro" }        else { $provArgs += "--without-kiro" }
if ($doAntigravity)      { $provArgs += "--with-antigravity" } else { $provArgs += "--without-antigravity" }
if ($doCodex)            { $provArgs += "--with-codex" }         else { $provArgs += "--without-codex" }
if ($doCode)             { $provArgs += "--with-code" }          else { $provArgs += "--without-code" }
if ($doSetupScripts)     { $provArgs += "--with-setup-scripts" } else { $provArgs += "--without-setup-scripts" }

if ($DryRun) {
    Write-Info "[dry-run] Would stage provision.sh + templates$(if ($doSetupScripts) { ' + setup-scripts repo' } else { '' }) into /tmp/create-wsl-stage and run:"
    Write-Info "[dry-run]   /tmp/create-wsl-stage/scripts/provision.sh $($provArgs -join ' ')"
} else {
    $stageRoot = "/tmp/create-wsl-stage"
    Copy-FileLfToWsl -DistroName $Name -SourcePath $ProvisionScript -DestPath "$stageRoot/scripts/provision.sh" -Executable
    Copy-FileLfToWsl -DistroName $Name -SourcePath (Join-Path $ScriptRoot "scripts\update.sh") -DestPath "$stageRoot/scripts/update.sh" -Executable
    Copy-FileLfToWsl -DistroName $Name -SourcePath (Join-Path $ScriptRoot "scripts\install-tools.sh") -DestPath "$stageRoot/scripts/install-tools.sh" -Executable
    Copy-FileLfToWsl -DistroName $Name -SourcePath (Join-Path $TemplatesDir "zshrc") -DestPath "$stageRoot/templates/zshrc"
    Copy-FileLfToWsl -DistroName $Name -SourcePath (Join-Path $TemplatesDir "auto-venv.sh") -DestPath "$stageRoot/templates/auto-venv.sh"
    Copy-FileLfToWsl -DistroName $Name -SourcePath (Join-Path $TemplatesDir "bashrc-snippet.sh") -DestPath "$stageRoot/templates/bashrc-snippet.sh"
    Copy-FileLfToWsl -DistroName $Name -SourcePath (Join-Path $TemplatesDir "helpers.sh") -DestPath "$stageRoot/templates/helpers.sh"

    if ($doSetupScripts) {
        Write-Info "Transferring local setup-scripts repo ('$RepoRoot') into WSL..."
        $repoStageArgs = Stage-SetupScriptsToWsl -DistroName $Name -StageRoot $stageRoot -SourceRepoDir $RepoRoot
        if ($repoStageArgs.Count -gt 0) {
            $provArgs += $repoStageArgs
        }
    }

    $oldWslEnv = $env:WSLENV
    $plainSshPass = ""
    try {
        if ($null -ne $SshPassphraseSecure) {
            $plainSshPass = ConvertFrom-SecureStringPlain $SshPassphraseSecure
            $env:SSH_KEY_PASSPHRASE = $plainSshPass
            if ([string]::IsNullOrEmpty($env:WSLENV)) {
                $env:WSLENV = "SSH_KEY_PASSPHRASE"
            } else {
                $env:WSLENV = "$($env:WSLENV):SSH_KEY_PASSPHRASE"
            }
        }

        & wsl.exe -d $Name -u root -- "$stageRoot/scripts/provision.sh" @provArgs
        $provExit = $LASTEXITCODE
    } finally {
        Remove-Item Env:SSH_KEY_PASSPHRASE -ErrorAction SilentlyContinue
        $plainSshPass = $null
        if ($null -eq $oldWslEnv) {
            Remove-Item Env:WSLENV -ErrorAction SilentlyContinue
        } else {
            $env:WSLENV = $oldWslEnv
        }
        & wsl.exe -d $Name -u root -- rm -rf "$stageRoot" 2>$null
    }

    if ($provExit -ne 0) {
        Write-Warn "Provisioning finished with one or more failed steps (exit code $provExit). Review the summary above."
    } else {
        Write-Ok "Provisioning completed cleanly."
    }

    # Restart distro so /etc/wsl.conf (systemd=true and default user) takes effect immediately.
    Write-Info "Restarting '$Name' so /etc/wsl.conf (systemd + default user) takes effect..."
    & wsl.exe --terminate $Name
}

# ---------------------------------------------------------------- next steps
Write-Header "Done! Next Steps"
Write-Host "  1. Open your new WSL:"
Write-Host "       wsl -d $Name" -ForegroundColor Green
if ($wslConfigUpdated) {
    Write-Host "  2. Apply your new .wslconfig CPU/memory limits (restarts all WSL2 distros):"
    Write-Host "       wsl --shutdown" -ForegroundColor Yellow
}
if ($doDocker) {
    Write-Host "  * Verify native Docker inside WSL (no Docker Desktop needed):"
    Write-Host "       docker info && docker compose version" -ForegroundColor Green
}
if ($doPio) {
    Write-Host "  * PlatformIO USB flashing from Windows uses usbipd-win:"
    Write-Host "       winget install dorssel.usbipd-win" -ForegroundColor Gray
    Write-Host "       usbipd list && usbipd attach --wsl $Name --busid <BUSID>" -ForegroundColor Gray
}
Write-Host ""
