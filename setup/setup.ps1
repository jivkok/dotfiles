param (
  [string]$dotfiles = $(if ($env:DOTFILES) { $env:DOTFILES } else { "$HOME\dotfiles" })
)

function InstallChocolatey() {
  if (!(Test-Path Env:ChocolateyInstall)) {
    Write-Output 'Installing Chocolatey ...'
    Set-ExecutionPolicy Bypass -Scope Process -Force; [System.Net.ServicePointManager]::SecurityProtocol = [System.Net.ServicePointManager]::SecurityProtocol -bor 3072; iex ((New-Object System.Net.WebClient).DownloadString('https://community.chocolatey.org/install.ps1'))
    Write-Output 'Installing Chocolatey done.'
    # Make sure this session sees where Chocolatey was installed (package checks below depend on it)
    if (!(Test-Path Env:ChocolateyInstall)) {
      $env:ChocolateyInstall = [Environment]::GetEnvironmentVariable('ChocolateyInstall', 'Machine')
    }
    Write-Output ''
  }
}

function InstallChocolateyPackage($package, $source) {
  $action = if (Test-Path "$Env:ChocolateyInstall\lib\$package") {"upgrade"} Else {"install"}
  if ($null -eq $source) {
    $source = 'https://community.chocolatey.org/api/v2'
  }

  & choco "$action" --yes "$package" -source "$source"
}

function Get-CurrentDirectory {
  $thisName = $MyInvocation.MyCommand.Name
  [IO.Path]::GetDirectoryName((Get-Content function:$thisName).File)
}

function New-Shortcut($ShortcutPath, $TargetPath, $Arguments, $IconLocation) {
  $WshShell = New-Object -comObject WScript.Shell
  $Shortcut = $WshShell.CreateShortcut($ShortcutPath)
  $Shortcut.TargetPath = $TargetPath
  $Shortcut.Arguments = $Arguments
  $Shortcut.IconLocation = $IconLocation
  $Shortcut.Save()
}

function PinToTaskBar($filePath) {
  if (!(Test-Path $filePath)) {
    Write-Warning "$filePath does not exist."
    return
  }

  $folder = Split-Path $filePath -Parent
  $fileName = Split-Path $filePath -Leaf

  $shellApp = New-Object -c Shell.Application
  $folderItem = $shellApp.Namespace($folder).ParseName($fileName)
  $folderItem.InvokeVerb('taskbarpin')
}

function CreateDirectorySymlink($folder, $srcPath, $destPath) {
  if (!(Test-Path "$srcPath\$folder")) {
    Write-Warning "$srcPath\$folder does not exist."
    return
  }

  if (Test-Path "$destPath\$folder") {
    if (Test-Path "$destPath\$folder.BACKUP") { cmd /c "rd $destPath\$folder.BACKUP" }
    Rename-Item "$destPath\$folder" "$destPath\$folder.BACKUP" -Force
  }

  cmd /c "mklink /D $destPath\$folder $srcPath\$folder"
}

function CreateFileSymlink($file, $srcPath, $destPath) {
  if (!(Test-Path "$srcPath\$file")) {
    Write-Warning "$srcPath\$file does not exist."
    return
  }

  if (Test-Path "$destPath\$file") {
    if (Test-Path "$destPath\$file.BACKUP") { Remove-Item "$destPath\$file.BACKUP" -Force }
    Rename-Item "$destPath\$file" "$destPath\$file.BACKUP" -Force
  }

  cmd /c "mklink $destPath\$file $srcPath\$file"
}

function Write-PsmuxConfig($dotfiles) {
  # psmux (the Windows tmux replacement) reads ~/.psmux.conf. It is generated, not
  # linked: psmux does not expand $HOME, %USERPROFILE% or any other variable in
  # `%hidden DOTFILES=...`, so the absolute path must be written literally.
  # The repo is assumed to be at the home root (~/dotfiles): the status bar in
  # tmux/tmux.windows.conf hardcodes %USERPROFILE%/dotfiles too.
  # Idempotent; an existing file with different content is kept as .BACKUP.
  $expected = Join-Path $HOME 'dotfiles'
  if ($dotfiles.TrimEnd('\', '/') -ne $expected) {
    Write-Warning "psmux config assumes the repo is at $expected, but it is at $dotfiles. The tmux status bar will not find its helper."
  }

  $target = Join-Path $HOME '.psmux.conf'
  $content = @(
    "%hidden DOTFILES=`"$($dotfiles.Replace('\', '/'))`""
    '%hidden TMUX_PLATFORM=windows'
    'source-file "$DOTFILES/tmux/.tmux.conf"'
  ) -join "`n"
  $content += "`n"

  if (Test-Path $target) {
    if ((Get-Content $target -Raw) -ceq $content) { return }
    Copy-Item $target "$target.BACKUP" -Force
  }

  Write-Output "Writing $target"
  [IO.File]::WriteAllText($target, $content, [Text.UTF8Encoding]::new($false))
}

function Write-StarshipConfig($dotfiles) {
  # Assemble starship/generated/*.toml with bin/configure_starship.sh, using the bash that ships with Git for Windows.
  # Idempotent (the script rewrites only changed files). Without bash, SetEnv.ps1 keeps the native prompt.
  $bash = $null
  $candidates = @(
    "${Env:ProgramW6432}\Git\bin\bash.exe",
    "${Env:ProgramFiles}\Git\bin\bash.exe",
    "${Env:ProgramFiles(x86)}\Git\bin\bash.exe",
    "${Env:LOCALAPPDATA}\Programs\Git\bin\bash.exe")
  foreach ($candidate in $candidates) {
    if ($candidate -and (Test-Path $candidate)) { $bash = $candidate; break }
  }
  if (-not $bash) {
    # Fall back to the git on PATH (e.g. a custom install dir): <root>\cmd\git.exe -> <root>\bin\bash.exe
    $git = Get-Command git -ErrorAction SilentlyContinue
    if ($git) {
      $guess = Join-Path (Split-Path (Split-Path $git.Source)) 'bin\bash.exe'
      if (Test-Path $guess) { $bash = $guess }
    }
  }
  if (-not $bash) {
    Write-Warning 'Git bash not found: Starship config not generated; the native prompt will be used.'
    return
  }
  Write-Output 'Generating Starship configs'
  & $bash -c "'$($dotfiles.Replace('\', '/'))/bin/configure_starship.sh'"
  if ($LASTEXITCODE -ne 0) { Write-Warning "configure_starship.sh failed (exit $LASTEXITCODE); the native prompt will be used." }
}

function EnsureNerdFont($files) {
  # Nerd Font files (non-Mono Inconsolata) come from the jivkok/fonts GitHub repo.
  # Idempotent: skipped when all files are already in $dotfiles\fonts. Non-fatal.
  $fontsDir = Join-Path $dotfiles 'fonts'
  $missing = $files | Where-Object { -not (Test-Path (Join-Path $fontsDir $_)) }
  if (-not $missing) { return }
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor 3072
    New-Item -ItemType Directory -Force -Path $fontsDir | Out-Null
    foreach ($f in $missing) {
      Invoke-WebRequest -UseBasicParsing -Uri "https://raw.githubusercontent.com/jivkok/fonts/main/$f" -OutFile (Join-Path $fontsDir $f)
    }
  }
  catch {
    Write-Warning "Could not fetch the Nerd Font: $_"
  }
}

function InstallFont($fontFileName) {
  $fontPath = [IO.Path]::Combine($dotfiles, 'fonts', $fontFileName)
  if (!(Test-Path $fontPath)) {
    Write-Warning "$fontPath not found (run bin/configure_fonts.sh or add the file to the fonts repo); skipping."
    return
  }
  $ssfFonts = 0x14
  $Shell = New-Object -ComObject Shell.Application
  $SystemFontsFolder = $Shell.Namespace($ssfFonts)
  $SystemFontsPath = $SystemFontsFolder.Self.Path
  
  $targetPath = Join-Path $SystemFontsPath $fontFileName
  if(Test-Path $targetPath) {
    Remove-Item $targetPath -Force
    Copy-Item $fontPath $targetPath -Force
  } else {
    $SystemFontsFolder.CopyHere($fontPath)
  }
}

$isAdmin = [System.Security.Principal.WindowsPrincipal]::new([System.Security.Principal.WindowsIdentity]::GetCurrent()).IsInRole('Administrators')
if(-not $isAdmin)
{
  $params = @{
    FilePath = 'powershell'
    Verb = 'RunAs'
    Wait = $true
    PassThru = $true
    ArgumentList = @(
      "-ExecutionPolicy ByPass"
      "-File `"$PSCommandPath`""
      "-dotfiles `"$dotfiles`""
    )
  }
  $elevated = Start-Process @params
  Exit $elevated.ExitCode
}

try {
  # Workaround for not having Git on the path right after install
  $Env:Path += ";$ProgramW6432\Git\cmd;$ProgramFiles(x86)\Git\cmd"

  # Packages

  InstallChocolatey

  InstallChocolateyPackage 'pwsh' # Latest Powershell
  # InstallChocolateyPackage 'console2' # when no Windows Terminal is available
  InstallChocolateyPackage 'microsoft-windows-terminal'

  InstallChocolateyPackage 'git' # Source code control
  InstallChocolateyPackage 'poshgit' # Git helpers for Powershell
  InstallChocolateyPackage 'lazygit' # Terminal UI for git
  InstallChocolateyPackage 'psmux' # tmux replacement for Windows (reads ~/.psmux.conf)
  InstallChocolateyPackage 'python' # Python 3 - runs bin/tmux-helper.py (tmux status bar, session save/restore)
  InstallChocolateyPackage 'kdiff3' # diff/merge. Also: git-cola, smartgit, gitkraken
  InstallChocolateyPackage 'jivkok.GitConfig' 'http://www.myget.org/F/jivkok-chocolatey'

  # Terminal prompt themes: https://ohmyposh.dev. Not used at the moment - I have created a simple theme in place.

  InstallChocolateyPackage 'bat' # cat-clone enhanced (syntax highlighting, etc.)
  InstallChocolateyPackage 'yazi' # Terminal file manager, Vim-inspired, like Ranger
  InstallChocolateyPackage 'ripgrep' # Command-line regex text search tool, like grep
  InstallChocolateyPackage 'zoxide' # replacement for cd, inspired by z. It remembers most-frequently-used directories and uses it for navigation.
  InstallChocolateyPackage 'fzf' # CLI text fuzzy finder
  InstallChocolateyPackage 'starship' # Cross-shell prompt (windows/SetEnv.ps1 falls back to the native prompt without it)
  Set-PSRepository -Name PSGallery -InstallationPolicy Trusted
  Install-Module PSFzf -Scope CurrentUser

  InstallChocolateyPackage 'vscode' # Code/markup/text editor

  # find git.exe
  $git_exe = 'git.exe'
  if ($null -eq (Get-Command $git_exe -ErrorAction SilentlyContinue)) {
    if (Test-Path "${Env:ProgramW6432}\Git\bin\git.exe") {
      $git_exe = "${Env:ProgramW6432}\Git\bin\git.exe"
    }
    elseif (Test-Path "${Env:ProgramFiles(x86)}\Git\bin\git.exe") {
      $git_exe = "${Env:ProgramFiles(x86)}\Git\bin\git.exe"
    }
    else {
      throw 'Could not find git.exe'
    }
  }

  Write-Output 'Pulling latest dotfiles'
  if (Test-Path "$dotfiles\.git") {
    . $git_exe -C $dotfiles pull --quiet --prune --recurse-submodules 2> $null
    . $git_exe -C $dotfiles submodule init --quiet 2> $null
    . $git_exe -C $dotfiles submodule update --quiet --remote --recursive 2> $null
  }
  else {
    if (Test-Path $dotfiles) {
      if (Test-Path "$dotfiles.BACKUP") { Remove-Item "$dotfiles.BACKUP" -Recurse -Force }
      Rename-Item $dotfiles "$dotfiles.BACKUP" -Force
    }
    . $git_exe clone --quiet --recursive https://github.com/jivkok/dotfiles.git $dotfiles 2> $null
  }

  # Persist the repo location for new sessions (user level) and the current one
  if ($env:DOTFILES -ne $dotfiles) {
    Write-Output "Setting DOTFILES=$dotfiles"
    [Environment]::SetEnvironmentVariable('DOTFILES', $dotfiles, 'User')
    $env:DOTFILES = $dotfiles
  }

  Write-PsmuxConfig $dotfiles
  Write-StarshipConfig $dotfiles

  $dotfileswindows = Join-Path $dotfiles "windows"
  if (!(Test-Path $dotfileswindows)) {
    throw "Required directory not found: $dotfileswindows"
  }

  # Add environment setup script to Powershell profile. TODO: consider doing it for both Windows Powershell and Powershell Core
  $setenvcmd = '. ' + $([IO.Path]::Combine($dotfiles, 'windows', 'SetEnv.ps1')).Replace("$HOME", '$HOME')
  if (Test-Path $PROFILE) {
    if ($null -eq $(Select-String -Path $PROFILE -Pattern 'SetEnv.ps1' -SimpleMatch)) {
      Write-Output "Adding '$setenvcmd' to $PROFILE"
      Add-Content $PROFILE ("`n" + $setenvcmd)
    }
  }
  else {
    New-Item -Path $PROFILE -ItemType "file" -Force -Value $setenvcmd
  }

  # Write-Output "Desktop shortcut (and taskbar pin): $Home\Desktop\Shell.lnk ==> $Env:ChocolateyInstall\bin\Console.exe"
  # New-Shortcut "$Home\Desktop\Shell.lnk" "$Env:ChocolateyInstall\bin\Console.exe" "-c $windowsPath\console.xml" "cmd.exe,0"
  # PinToTaskBar "$Home\Desktop\Shell.lnk"

  # Write-Output 'Creating symlinks'
  # CreateFileSymlink 'AutoHotkey.ahk' $windowsPath "$Home\Documents"

  # System configuration
  Import-Module (Join-Path $dotfileswindows BoxStarter.psm1)
  Disable-ShutdownTracker
  Disable-InternetExplorerESC
  Set-ExplorerOptions -showHidenFilesFoldersDrives $true -showProtectedOSFiles $true -showFileExtensions $true
  # Enable-RemoteDesktop
  # Set-TaskbarSmall
  # Restart-Explorer

  # Fonts
  Write-Output 'Installing font "Inconsolata-g for Powerline"'
  InstallFont 'Inconsolata-g for Powerline.otf'
  # Nerd Font (prompt icons: OS, Git), non-Mono flavor. Select "Inconsolata Nerd Font" in Windows Terminal / VS Code.
  Write-Output 'Installing font "Inconsolata Nerd Font"'
  EnsureNerdFont @('InconsolataNerdFont-Regular.ttf', 'InconsolataNerdFont-Bold.ttf')
  InstallFont 'InconsolataNerdFont-Regular.ttf'
  InstallFont 'InconsolataNerdFont-Bold.ttf'

  # Environment variables
  Write-Output 'Setting environment variable _NT_SYMBOL_PATH'
  [Environment]::SetEnvironmentVariable("_NT_SYMBOL_PATH", "srv*C:\Symbols*http://referencesource.microsoft.com/symbols*http://srv.symbolsource.org/pdb/Public*http://msdl.microsoft.com/download/symbols", "User")

  Write-Output 'Done.'
  Write-Output ''
}
catch {
  Write-Error "$_"
  throw
}
