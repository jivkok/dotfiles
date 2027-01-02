$env:PLINK_PROTOCOL = "ssh"
$env:EDITOR = "Notepad"
if (Get-Command bat -ErrorAction SilentlyContinue) { $env:PAGER = "bat" }

# Aliases

function .. { Push-Location .. }
function ... { Push-Location ..\.. }
function .... { Push-Location ..\..\.. }
function l { Get-ChildItem -Name $args }
function ll { Get-ChildItem -Force $args }
function n { notepad $args }
function qg { Start-Process "https://www.google.com/search?q=$([uri]::EscapeDataString("$args"))" }
function b { msbuild $args }
function x { exit }
Set-Alias e code
Set-Alias g git
Set-Alias lg lazygit
Set-Alias t psmux
Set-Alias gup Update-GitRepos

function fs {
    if (!$args) {
        Write-Output 'Usage: fs <pattern> <path>'
        return;
    }
    $pattern = $args[0]
    $path = Split-Path -Path $args[0] -Parent
    if ($args.length -gt 1) {
        $path = $args[1]
    }
    else {
        $path = '.\*.*'
    }
    Get-ChildItem -Path $path -Recurse | Select-String -pattern $pattern
}

function ff {
    if (!$args) {
        Get-ChildItem -Recurse | Select-Object Fullname
        return;
    }
    $path = Split-Path -Path $args[0] -Parent
    if ($path.length -eq 0) {
        $path = '.'
    }
    $filter = Split-Path -Path $args[0] -Leaf
    if ($filter.length -eq 0) {
        $filter = '*.*'
    }
    Get-ChildItem -Path $path -Filter $filter -Recurse | Select-Object Fullname
}

function envs {
    Get-ChildItem Env: | Sort-Object Name | ForEach-Object {
        "{0}={1}" -f $_.Name, $_.Value
    }
}

# Prompt

# Match sh/prompt-separator.sh. Use code points for Windows PowerShell 5.1.
$env:DOTFILES_PROMPT_SEPARATOR = if ($env:REX_BLOCK) {
    [char]::ConvertFromUtf32(0xF165D)
} elseif ($env:SSH_CONNECTION -or $env:SSH_CLIENT -or $env:SSH_TTY) {
    [char]0x21C4
} else {
    '@'
}

function ShortenPath([string] $path) {
    $loc = $path.Replace($HOME, '~')
    return $loc
}

function prompt {
    $originalLASTEXITCODE = $LASTEXITCODE

    $colorDelimiter = [ConsoleColor]::Gray
    $colorNames = [ConsoleColor]::DarkYellow
    $colorLocation = [ConsoleColor]::DarkGreen

    # Window Title
    $host.UI.RawUI.WindowTitle = "$env:USERNAME @ $env:COMPUTERNAME : $(Get-Location)"

    # Core text
    Write-Host
    Write-Host "$env:USERNAME" -NoNewline -ForegroundColor $colorNames
    Write-Host " $env:DOTFILES_PROMPT_SEPARATOR " -NoNewline
    Write-Host ([net.dns]::GetHostName()) -NoNewline -ForegroundColor $colorNames
    Write-Host " : " -NoNewline -ForegroundColor $colorDelimiter
    # Show provider name if it is not the file system
    if ($pwd.Provider.Name -ne "FileSystem") {
        Write-Host "[" -NoNewline -ForegroundColor $colorDelimiter
        Write-Host (Get-Location).Provider.Name -NoNewline -ForegroundColor $colorDelimiter
        Write-Host "] " -NoNewline -ForegroundColor $colorDelimiter
    }
    Write-Host (ShortenPath (Get-Location).Path) -NoNewline -ForegroundColor $colorLocation

    # poshgit
    if (Test-Path Function:\Write-VcsStatus) {
        Write-VcsStatus
        $global:LASTEXITCODE = $originalLASTEXITCODE
    }

    Write-Host -f $colorDelimiter

    # Check for elevated prompt
    $wid = [System.Security.Principal.WindowsIdentity]::GetCurrent()
    $prp = new-object System.Security.Principal.WindowsPrincipal($wid)
    $adm = [System.Security.Principal.WindowsBuiltInRole]::Administrator
    $IsAdmin = $prp.IsInRole($adm)
    if ($IsAdmin) {
        Write-Host "#" -NoNewline -ForegroundColor $colorDelimiter
    }
    else {
        Write-Host ">" -NoNewline -ForegroundColor $colorDelimiter
    }

    return ' '
}

# Starship prompt (primary). The native `prompt` function above stays as the fallback:
# it remains in place when starship, the generated config or the init fails.
# Config selection mirrors starship/select.sh: DOTFILES_PROMPT_PROFILE (session) > ~\.config\dotfiles\prompt-profile (machine) > default.
# Syntax must stay valid in Windows PowerShell 5.1 (avoid PowerShell 7-only operators).
function Get-StarshipConfigPath {
    $root = if ($env:DOTFILES) { $env:DOTFILES } else { Split-Path -Parent $PSScriptRoot }
    $profileName = $env:DOTFILES_PROMPT_PROFILE
    if (-not $profileName) {
        $machineFile = Join-Path $HOME '.config\dotfiles\prompt-profile'
        if (Test-Path $machineFile) { $profileName = (Get-Content $machineFile -TotalCount 1) }
    }
    if ($profileName -notmatch '^[A-Za-z0-9_-]+$') { $profileName = 'default' }
    foreach ($name in @($profileName, 'default')) {
        $path = Join-Path $root "starship\generated\left-$name.toml"
        if (Test-Path $path) { return $path }
    }
    return $null
}

# Called by starship before each prompt: keeps the native prompt's window title
# (the elevation marker comes from DOTFILES_ELEVATED, set above). Must not touch $LASTEXITCODE.
$script:StarshipTitlePrefix = "$env:USERNAME @ $env:COMPUTERNAME : "
function Invoke-Starship-PreCommand {
    $host.UI.RawUI.WindowTitle = $script:StarshipTitlePrefix + (Get-Location)
}

if (Get-Command starship -ErrorAction SilentlyContinue) {
    # An explicit user STARSHIP_CONFIG (one we did not export) wins.
    if ((-not $env:STARSHIP_CONFIG) -or ($env:STARSHIP_CONFIG -eq $env:DOTFILES_STARSHIP_CONFIG)) {
        $starshipConfig = Get-StarshipConfigPath
        if ($starshipConfig) {
            $env:STARSHIP_CONFIG = $starshipConfig
            $env:DOTFILES_STARSHIP_CONFIG = $starshipConfig
        }
    }
    if ($env:STARSHIP_CONFIG -and (Test-Path $env:STARSHIP_CONFIG)) {
        $wid = [System.Security.Principal.WindowsIdentity]::GetCurrent()
        $prp = New-Object System.Security.Principal.WindowsPrincipal($wid)
        if ($prp.IsInRole([System.Security.Principal.WindowsBuiltInRole]::Administrator)) {
            $env:DOTFILES_ELEVATED = '1'
        }
        try {
            Invoke-Expression (& starship init powershell --print-full-init | Out-String)
            $global:DotfilesStarshipActive = $true
        }
        catch {
            Write-Warning "Starship init failed, using the native prompt: $_"
        }
    }
}

# VS

if (Test-Path "${env:ProgramFiles}\Microsoft Visual Studio\2022\Enterprise\Common7\Tools\VsDevCmd.bat") {
    Write-Output 'Setting VS 2022 environment ...'
    $vsEnvFile = "${env:ProgramFiles}\Microsoft Visual Studio\2022\Enterprise\Common7\Tools\VsDevCmd.bat"
}
elseif (Test-Path "${env:ProgramFiles}\Microsoft Visual Studio\2022\Professional\Common7\Tools\VsDevCmd.bat") {
    Write-Output 'Setting VS 2022 environment ...'
    $vsEnvFile = "${env:ProgramFiles}\Microsoft Visual Studio\2022\Professional\Common7\Tools\VsDevCmd.bat"
}
elseif (Test-Path "${env:ProgramFiles}\Microsoft Visual Studio\2022\Community\Common7\Tools\VsDevCmd.bat") {
    Write-Output 'Setting VS 2022 environment ...'
    $vsEnvFile = "${env:ProgramFiles}\Microsoft Visual Studio\2022\Community\Common7\Tools\VsDevCmd.bat"
}
elseif (Test-Path "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2019\Enterprise\Common7\Tools\VsDevCmd.bat") {
    Write-Output 'Setting VS 2019 environment ...'
    $vsEnvFile = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2019\Enterprise\Common7\Tools\VsDevCmd.bat"
}
elseif (Test-Path "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2019\Professional\Common7\Tools\VsDevCmd.bat") {
    Write-Output 'Setting VS 2019 environment ...'
    $vsEnvFile = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2019\Professional\Common7\Tools\VsDevCmd.bat"
}
elseif (Test-Path "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2019\Community\Common7\Tools\VsDevCmd.bat") {
    Write-Output 'Setting VS 2019 environment ...'
    $vsEnvFile = "${env:ProgramFiles(x86)}\Microsoft Visual Studio\2019\Community\Common7\Tools\VsDevCmd.bat"
}
elseif (Test-Path "${env:ProgramFiles(x86)}\Microsoft Visual Studio 15.0\Common7\Tools\VsDevCmd.bat") {
    Write-Output 'Setting VS 2017 environment ...'
    $vsEnvFile = "${env:ProgramFiles(x86)}\Microsoft Visual Studio 15.0\Common7\Tools\VsDevCmd.bat"
}
elseif (Test-Path "${env:ProgramFiles(x86)}\Microsoft Visual Studio 14.0\Common7\Tools\VsDevCmd.bat") {
    Write-Output 'Setting VS 2015 environment ...'
    $vsEnvFile = "${env:ProgramFiles(x86)}\Microsoft Visual Studio 14.0\Common7\Tools\VsDevCmd.bat"
}
elseif (Test-Path "${env:ProgramFiles(x86)}\Microsoft Visual Studio 12.0\Common7\Tools\VsDevCmd.bat") {
    Write-Output 'Setting VS 2013 environment ...'
    $vsEnvFile = "${env:ProgramFiles(x86)}\Microsoft Visual Studio 12.0\Common7\Tools\VsDevCmd.bat"
}
elseif (Test-Path "${env:ProgramFiles(x86)}\Microsoft Visual Studio 11.0\Common7\Tools\VsDevCmd.bat") {
    Write-Output 'Setting VS 2012 environment ...'
    $vsEnvFile = "${env:ProgramFiles(x86)}\Microsoft Visual Studio 11.0\Common7\Tools\VsDevCmd.bat"
}
if ($vsEnvFile) {
    cmd /c "`"$vsEnvFile`" & set" |
    ForEach-Object {
        if ($_ -match "(.*?)=(.*)") {
            Set-Item -force -path "ENV:\$($matches[1])" -value "$($matches[2])"
        }
    }
}

# FZF

if ((Get-Module -ListAvailable -Name "PSFzf") -and !(Get-Module -Name "PSFzf")) {
    Remove-PSReadlineKeyHandler 'Ctrl+r'
    Remove-PSReadlineKeyHandler 'Ctrl+t'
    Import-Module PSFzf
}

function fsf {
    & rg --color=always --line-number --no-heading --smart-case @args |
    fzf --ansi `
        --color "hl:-1:underline,hl+:-1:underline:reverse" `
        --delimiter : `
        --preview 'bat --color=always {1} --highlight-line {2}' `
        --preview-window 'up,60%,border-bottom,+{2}+3/3,~3' `
        --bind "enter:become(code -g {1}:{2})"
}

# Fast directory switching with zoxide
if (Get-Command zoxide -ErrorAction SilentlyContinue) {
  Invoke-Expression (& {
    $hook = if ($PSVersionTable.PSVersion.Major -lt 6) { 'prompt' } else { 'pwd' }
    (zoxide init --hook $hook powershell | Out-String)
  })
}

# Custom settings
if (Test-Path "$Home\profile.ps1") {
    . "$Home\profile.ps1"
}
# posh-git (may be imported by the local profile) stays for completion; once Starship is active it renders Git status
if ($global:DotfilesStarshipActive -and (Get-Variable GitPromptSettings -Scope Global -ErrorAction SilentlyContinue)) {
    $global:GitPromptSettings.EnablePromptStatus = $false
}

function Update-GitRepos {
    [CmdletBinding()]
    param (
        [Parameter(Position = 0)]
        [string]$Path = "."
    )

    $Path = (Resolve-Path -LiteralPath $Path -ErrorAction Stop).Path

    $updated = 0
    $failed = 0
    $pruned = 0

    Write-Host "`nScanning: $Path" -ForegroundColor Cyan

    foreach ($folder in (Get-ChildItem -LiteralPath $Path -Directory -Force)) {
        $repo = $folder.FullName

        if (-not (Test-Path -LiteralPath (Join-Path $repo ".git"))) {
            continue
        }

        Write-Host "`n[REPO] $($folder.Name)" -ForegroundColor Cyan

        try {
            # Fetch all remotes and prune remote-tracking branches
            Write-Host "  Fetching and pruning remotes..." -ForegroundColor Yellow
            git -C $repo fetch --all --prune

            if ($LASTEXITCODE -ne 0) {
                throw "Git fetch failed."
            }

            # Pull latest changes
            Write-Host "  Pulling latest changes..." -ForegroundColor Yellow
            git -C $repo pull --ff-only

            if ($LASTEXITCODE -ne 0) {
                throw "Git pull failed."
            }

            # Find local branches whose upstream no longer exists
            $branches = git -C $repo for-each-ref `
                --format="%(refname:short)|%(upstream:track)" refs/heads

            foreach ($entry in $branches) {
                $branch, $tracking = $entry -split '\|', 2

                if ($tracking -eq '[gone]') {
                    Write-Host "  Pruning local branch: $branch" `
                        -ForegroundColor Yellow

                    git -C $repo branch -d -- $branch

                    if ($LASTEXITCODE -eq 0) {
                        $pruned++
                    }
                    else {
                        Write-Host "  [WARN] Could not delete: $branch" `
                            -ForegroundColor Magenta
                    }
                }
            }

            Write-Host "  [OK] Repository updated." -ForegroundColor Green
            $updated++
        }
        catch {
            Write-Host "  [FAILED] $_" -ForegroundColor Red
            $failed++
        }
    }

    Write-Host "`n========== Summary ==========" -ForegroundColor Cyan
    Write-Host "Repositories updated:  $updated" -ForegroundColor Green
    Write-Host "Repositories failed:   $failed" -ForegroundColor $(if ($failed -gt 0) { "Red" } else { "Green" })
    Write-Host "Local branches pruned: $pruned" -ForegroundColor Green
}
