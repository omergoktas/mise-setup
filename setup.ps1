# mise-setup, https://github.com/omergoktas/mise-setup
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Ömer Göktaş

# Installs mise on Windows and makes PowerShell and bash load it, in
# Windows PowerShell 5.1 and PowerShell 7.
#
#   irm https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.ps1 | iex
#
# It sets MISE_DATA_DIR, MISE_CACHE_DIR and MISE_SHIMS_DIR in the user
# environment, downloads mise's release zip from GitHub, checks it against
# that release's SHASUMS256.txt, puts mise.exe and mise-shim.exe in
# ~\.local\bin, puts that folder and mise's shims folder first on the user
# Path, adds mise's activation to the PowerShell profile and to ~\.bashrc,
# and lets the current user run their own scripts. Running it again changes
# nothing that is already in place.
#
# Environment variables:
#   MISE_VERSION       install this release, such as 2026.11.10 or v2026.11.10,
#                      instead of the newest one
#   MISE_INSTALL_PATH  path of mise.exe (default: ~\.local\bin\mise.exe)
#   MISE_SETUP_PROJECT a GitHub repository, owner/name, optionally with
#                      @branch or @commit, to download into the current folder,
#                      which must be empty, and to run `mise bootstrap` in
#   GITHUB_TOKEN       a token for a private MISE_SETUP_PROJECT

& {
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue'
  Set-StrictMode -Version 3.0

  $homeDir = $HOME
  $profilePath = $PROFILE
  $userEnvKey = 'HKCU:\Environment'

  function Say([string] $Message) { Write-Host "mise-setup: $Message" }
  function Fail([string] $Message) { throw "mise-setup: error: $Message" }

  # Windows PowerShell 5.1 uses TLS 1.0 and 1.1 by default on older systems.
  try {
    [Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12
  } catch { }

  if ($PSVersionTable.PSVersion.Major -ge 6 -and -not $IsWindows) {
    Fail 'this script is for Windows; use setup.sh on macOS and Linux'
  }

  # The machine's own processor, whatever this PowerShell runs as. Started
  # from an x64 program on an ARM64 Windows, such as Git Bash on GitHub's
  # windows-11-arm runner, PowerShell runs emulated as x64, and then .NET's
  # OSArchitecture and PROCESSOR_ARCHITECTURE say x64 too. So Windows'
  # IsWow64Process2 decides first, which names the machine's own processor
  # for every process, then the system-wide PROCESSOR_ARCHITECTURE in the
  # registry.
  function Get-Arch {
    $arch = $null
    try {
      if (-not ('MiseSetup.Machine' -as [type])) {
        Add-Type -Namespace MiseSetup -Name Machine -MemberDefinition '[DllImport("kernel32.dll", SetLastError=true)] public static extern bool IsWow64Process2(IntPtr process, out ushort processMachine, out ushort nativeMachine);'
      }
      $processMachine = [uint16]0
      $nativeMachine = [uint16]0
      if ([MiseSetup.Machine]::IsWow64Process2([Diagnostics.Process]::GetCurrentProcess().Handle, [ref]$processMachine, [ref]$nativeMachine)) {
        # IMAGE_FILE_MACHINE_AMD64 and IMAGE_FILE_MACHINE_ARM64.
        if ($nativeMachine -eq 0x8664) { $arch = 'AMD64' } elseif ($nativeMachine -eq 0xAA64) { $arch = 'ARM64' }
      }
    } catch { }
    if (-not $arch) {
      try {
        $arch = [string](Get-ItemProperty -LiteralPath 'HKLM:\SYSTEM\CurrentControlSet\Control\Session Manager\Environment' -Name PROCESSOR_ARCHITECTURE).PROCESSOR_ARCHITECTURE
      } catch { }
    }
    if (-not $arch) {
      try { $arch = [string][Runtime.InteropServices.RuntimeInformation]::OSArchitecture } catch { }
    }
    if (-not $arch) {
      $arch = if ($env:PROCESSOR_ARCHITEW6432) { $env:PROCESSOR_ARCHITEW6432 } else { $env:PROCESSOR_ARCHITECTURE }
    }
    switch -Regex ($arch) {
      '^(X64|AMD64)$' { return 'x64' }
      '^ARM64$' { return 'arm64' }
      default { Fail "unsupported architecture: $arch (mise publishes no Windows program for it)" }
    }
  }

  function Get-Text([string] $Url) {
    $content = (Invoke-WebRequest -UseBasicParsing -Uri $Url).Content
    # GitHub serves release files as binary data, which comes back as bytes.
    if ($content -is [byte[]]) { return [Text.Encoding]::UTF8.GetString($content) }
    return [string]$content
  }

  # Returns the version to install: MISE_VERSION without its leading "v", or
  # else the newest release, read from where GitHub's "latest" page redirects.
  # The newest release is GitHub's newest.
  function Resolve-Version {
    if ($env:MISE_VERSION) {
      $version = $env:MISE_VERSION.TrimStart('v')
    } else {
      try {
        $response = Invoke-WebRequest -UseBasicParsing -Method Head -Uri 'https://github.com/jdx/mise/releases/latest'
      } catch { Fail "could not find mise's newest release on GitHub: $_" }
      # Windows PowerShell 5.1 keeps the address it ended at in ResponseUri,
      # PowerShell 7 in RequestMessage.
      $base = $response.BaseResponse
      $url = if ($base.PSObject.Properties['ResponseUri']) { [string]$base.ResponseUri } else { [string]$base.RequestMessage.RequestUri }
      $version = ($url -split '/tag/v')[-1]
    }
    if ($version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+$') { Fail "not a mise version: $version" }
    return $version
  }

  function Get-InstalledVersion([string] $Exe) {
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { return $null }
    try {
      $out = & $Exe version 2>$null | Select-Object -First 1
      if ($out) { return (([string]$out -split ' ')[0].TrimStart('v')) -replace '-DEBUG$', '' }
    } catch { }
    return $null
  }

  # Sets variable $Name of the user environment, and of this window, to $Value.
  function Set-UserVariable([string] $Name, [string] $Value) {
    Set-Item -Path "env:$Name" -Value $Value
    $key = Get-Item -LiteralPath $userEnvKey
    if ([string]$key.GetValue($Name, $null, 'DoNotExpandEnvironmentNames') -ceq $Value) {
      Say "user environment has $Name = $Value"
      return $false
    }
    Set-ItemProperty -LiteralPath $userEnvKey -Name $Name -Type String -Value $Value
    Say "set $Name = $Value in the user environment"
    return $true
  }

  # Puts $Dirs at the front of the
  # user Path, leaving out the ones it holds already, and writes the registry
  # itself, so %VARIABLES% already in Path stay as they are.
  function Add-ToUserPath([string[]] $Dirs) {
    $key = Get-Item -LiteralPath $userEnvKey
    $raw = [string]$key.GetValue('Path', '', 'DoNotExpandEnvironmentNames')
    $parts = @($raw -split ';' | Where-Object { $_ })
    $norm = @($parts | ForEach-Object { $_.TrimEnd('\') })
    $added = @($Dirs | Where-Object { $norm -notcontains $_.TrimEnd('\') })
    # Update this window first, so mise works in it at once.
    foreach ($d in $Dirs) { if (($env:Path -split ';') -notcontains $d) { $env:Path = "$d;$env:Path" } }
    if ($added.Count -eq 0) {
      Say "user Path has $($Dirs -join ' and ')"
      return $false
    }
    Set-ItemProperty -LiteralPath $userEnvKey -Name Path -Type ExpandString -Value (($added + $parts) -join ';')
    foreach ($d in $added) { Say "added to the user Path: $d" }
    return $true
  }

  # Tells running programs that the user environment
  # changed, so programs started afterwards get it without a new sign-in.
  function Send-EnvironmentChange {
    try {
      if (-not ('MiseSetup.Native' -as [type])) {
        Add-Type -Namespace MiseSetup -Name Native -MemberDefinition '[DllImport("user32.dll", SetLastError=true, CharSet=CharSet.Auto)] public static extern IntPtr SendMessageTimeout(IntPtr hWnd, uint Msg, UIntPtr wParam, string lParam, uint fuFlags, uint uTimeout, out UIntPtr lpdwResult);'
      }
      $result = [UIntPtr]::Zero
      [void][MiseSetup.Native]::SendMessageTimeout([IntPtr]0xffff, 0x1A, [UIntPtr]::Zero, 'Environment', 2, 5000, [ref]$result)
    } catch { }
  }

  # Downloads the release zip, checks it, and
  # copies mise.exe to $InstallPath with every other program of the zip,
  # mise-shim.exe, beside it, since mise copies mise-shim.exe from there.
  function Install-Mise([string] $InstallPath) {
    $version = Resolve-Version
    $arch = Get-Arch
    $installDir = Split-Path -Parent $InstallPath

    $existing = Get-InstalledVersion $InstallPath
    if ($existing -eq $version) {
      Say "mise $version is already installed in $InstallPath"
      return
    }
    if ($existing -and -not $env:MISE_VERSION -and $existing -match '^[0-9]+\.[0-9]+\.[0-9]+$' -and [version]$existing -gt [version]$version) {
      Say "mise $existing in $InstallPath is newer than $version, keeping it"
      return
    }

    $asset = "mise-v$version-windows-$arch.zip"
    $base = "https://github.com/jdx/mise/releases/download/v$version"
    $work = Join-Path ([IO.Path]::GetTempPath()) ('mise-setup-' + [Guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $work | Out-Null
    try {
      $sums = $null
      try { $sums = Get-Text "$base/SHASUMS256.txt" } catch { Fail "could not download the checksums of mise ${version}: $_" }
      $expected = $null
      foreach ($line in ($sums -split "`r?`n")) {
        $f = $line.Trim() -split '\s+'
        if ($f.Count -eq 2 -and $f[0] -match '^[0-9a-fA-F]{64}$') {
          $name = $f[1].TrimStart('*')
          if ($name -eq $asset -or $name -eq "./$asset") { $expected = $f[0]; break }
        }
      }
      if (-not $expected) { Fail "mise $version lists no checksum for $asset, refusing to install it unchecked" }

      Say "downloading $asset"
      $zip = Join-Path $work $asset
      try { Invoke-WebRequest -UseBasicParsing -Uri "$base/$asset" -OutFile $zip } catch { Fail "could not download $base/${asset}: $_" }
      $actual = (Get-FileHash -LiteralPath $zip -Algorithm SHA256).Hash
      if ($actual -ne $expected.ToUpperInvariant()) { Fail "checksum mismatch for ${asset}: expected $($expected.ToUpperInvariant()), got $actual" }

      $extract = Join-Path $work 'x'
      Expand-Archive -LiteralPath $zip -DestinationPath $extract -Force
      $binDir = Join-Path $extract 'mise\bin'
      if (-not (Test-Path -LiteralPath (Join-Path $binDir 'mise.exe'))) { Fail "$asset holds no mise\bin\mise.exe" }

      New-Item -ItemType Directory -Path $installDir -Force | Out-Null
      $targets = @{ 'mise.exe' = $InstallPath }
      foreach ($exe in Get-ChildItem -LiteralPath $binDir -Filter '*.exe') {
        if ($exe.Name -ne 'mise.exe') { $targets[$exe.Name] = Join-Path $installDir $exe.Name }
      }
      foreach ($name in $targets.Keys) {
        $dest = $targets[$name]
        $old = $null
        if (Test-Path -LiteralPath $dest) {
          # A running program cannot be overwritten but can be renamed. Keep
          # it until the new one is in place, so a failed copy leaves mise.
          $old = "$dest.old-$PID"
          Move-Item -LiteralPath $dest -Destination $old -Force
        }
        try {
          Copy-Item -LiteralPath (Join-Path $binDir $name) -Destination $dest -Force
        } catch {
          if ($old) { Move-Item -LiteralPath $old -Destination $dest -Force -ErrorAction SilentlyContinue }
          throw
        }
        if ($old) { Remove-Item -LiteralPath $old -Force -ErrorAction SilentlyContinue }
      }
    } finally {
      Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
    Say "installed mise $version in $InstallPath"
  }

  # Copies folder $From's contents into folder $To. A symbolic link in it,
  # which mise unpacks from the archive as a link Copy-Item cannot read when it
  # names a folder, becomes a text file that holds the link's target, as Git
  # for Windows checks a link out unless symbolic links are turned on, which
  # needs no administrator rights.
  function Copy-Tree([string] $From, [string] $To) {
    foreach ($item in Get-ChildItem -LiteralPath $From -Force) {
      $dest = Join-Path $To $item.Name
      if ($item.Attributes -band [IO.FileAttributes]::ReparsePoint) {
        $target = @($item.Target) -join ''
        if (-not $target -and $item.PSObject.Properties['LinkTarget']) { $target = [string]$item.LinkTarget }
        if (-not $target) { Fail "could not read the target of the link $($item.FullName)" }
        [IO.File]::WriteAllText($dest, $target)
      } elseif ($item.PSIsContainer) {
        New-Item -ItemType Directory -Path $dest -Force | Out-Null
        Copy-Tree $item.FullName $dest
      } else {
        Copy-Item -LiteralPath $item.FullName -Destination $dest -Force
      }
    }
  }

  # Downloads the project $Spec names, owner/name with an optional @branch or
  # @commit, into the current folder, which must be empty, and runs
  # `mise bootstrap` there. mise downloads and unpacks GitHub's archive of it
  # itself, as a tool of its http backend, with GITHUB_TOKEN for a private
  # repository. It does so in throwaway folders, so nothing of it stays among
  # mise's tools and a later run downloads it anew. A throwaway shims folder
  # is among them: an install makes the shims folder hold the shims of the
  # data folder's tools alone and deletes every other shim, so with the real
  # shims folder, which MISE_SHIMS_DIR or a shims_dir setting of mise's names
  # whatever the data folder, it would delete every real shim.
  function Get-Project([string] $Exe, [string] $Spec) {
    $repo, $ref = $Spec -split '@', 2
    if ($repo -notmatch '^[^/]+/[^/]+$') { Fail "MISE_SETUP_PROJECT must be owner/name, optionally with @branch or @commit: $Spec" }
    $here = (Get-Location).ProviderPath
    if (Get-ChildItem -LiteralPath $here -Force | Select-Object -First 1) {
      Fail "$here is not empty; run this in an empty folder to download $repo into it"
    }
    # With a token, GitHub's API, which serves private repositories too;
    # without one, the website's archive, since the API allows only 60 requests
    # an hour without a token, counted per address, which a shared network or
    # a CI runner uses up quickly.
    $version = 'default'
    if ($ref) { $version = $ref -replace '/', '-' }
    if ($env:GITHUB_TOKEN) {
      $url = "https://api.github.com/repos/$repo/tarball"
      if ($ref) { $url = "$url/$ref" }
    } else {
      $url = "https://github.com/$repo/archive/$(if ($ref) { $ref } else { 'HEAD' }).tar.gz"
    }
    $tool = "http:mise-setup-project[url=$url,format=tar.gz]@$version"
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('mise-setup-' + [guid]::NewGuid())
    $saved = @{}
    foreach ($name in 'MISE_DATA_DIR', 'MISE_CACHE_DIR', 'MISE_STATE_DIR', 'MISE_SHIMS_DIR') {
      $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }
    try {
      $env:MISE_DATA_DIR = "$tmp\data"; $env:MISE_CACHE_DIR = "$tmp\cache"; $env:MISE_STATE_DIR = "$tmp\state"
      $env:MISE_SHIMS_DIR = "$tmp\shims"
      if ($ref) { Say "downloading $repo at $ref into $here" } else { Say "downloading $repo into $here" }
      & $Exe install -q $tool
      if ($LASTEXITCODE -ne 0) { Fail "could not download $Spec; for a private repository, set GITHUB_TOKEN" }
      $source = & $Exe where $tool | Select-Object -Last 1
      Copy-Tree $source $here
    } finally {
      foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
      Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
    Say "running mise bootstrap in $here"
    $env:MISE_TRUSTED_CONFIG_PATHS = $here
    try {
      & $Exe bootstrap --yes
      if ($LASTEXITCODE -ne 0) { Fail "mise bootstrap failed in $here" }
    } finally {
      Remove-Item Env:MISE_TRUSTED_CONFIG_PATHS -ErrorAction SilentlyContinue
    }
  }

  # Adds line $Text to file $File unless the file has it already as a whole
  # line. The line goes in on a line of its own, even when the file lacks a
  # final newline, and ends with LF alone.
  function Add-Line([string] $File, [string] $Text) {
    $shown = $File.Replace($homeDir, '~')
    if ((Test-Path -LiteralPath $File) -and @(Get-Content -LiteralPath $File) -ccontains $Text) {
      Say "$shown has: $Text"
      return
    }
    $value = $Text
    if ((Test-Path -LiteralPath $File) -and (Get-Content -LiteralPath $File -Raw) -match '[^\n]\z') { $value = "`n$value" }
    Add-Content -NoNewline -LiteralPath $File -Value "$value`n"
    Say "added to ${shown}: $Text"
  }

  # The three folder variables, so mise keeps its tools in ~\.local\share\mise,
  # its cache in ~\.cache\mise and its shims in ~\.local\share\mise\bin, as on
  # macOS and Linux. mise names its shims folder shims; bin lets a program
  # that looks for bin\bash.exe beside the git it finds, as Claude Code does,
  # find mise's bash shim there, and the folder is the same from the first
  # run, whatever a shims_dir setting of mise's says, which loses to the
  # variable.
  $shimsDir = "$homeDir\.local\share\mise\bin"
  $changed = Set-UserVariable 'MISE_DATA_DIR' "$homeDir\.local\share\mise"
  $changed = (Set-UserVariable 'MISE_CACHE_DIR' "$homeDir\.cache\mise") -or $changed
  $changed = (Set-UserVariable 'MISE_SHIMS_DIR' $shimsDir) -or $changed

  $installPath = $env:MISE_INSTALL_PATH
  if (-not $installPath) { $installPath = Join-Path $homeDir '.local\bin\mise.exe' }
  $installPath = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($installPath)
  if (Test-Path -LiteralPath $installPath -PathType Container) {
    Fail "MISE_INSTALL_PATH '$installPath' is a folder; set it to a file path, such as '$(Join-Path $installPath 'mise.exe')'"
  }
  Install-Mise $installPath

  # mise's folder and its shims folder first on the user Path, so every
  # program finds mise and the tools it installs.
  $pathDirs = @((Split-Path -Parent $installPath), $shimsDir)
  $changed = (Add-ToUserPath $pathDirs) -or $changed
  if ($changed) { Send-EnvironmentChange }

  # Lets PowerShell run the user's own profile, which Windows' default policy refuses.
  if ((Get-ExecutionPolicy -Scope CurrentUser) -eq 'RemoteSigned') {
    Say 'execution policy of the current user is RemoteSigned'
  } else {
    try {
      Set-ExecutionPolicy -Scope CurrentUser RemoteSigned -Force
    } catch {
      # A PowerShell started with -ExecutionPolicy reports an error even
      # though the setting took effect; only a setting that did not is one.
      if ((Get-ExecutionPolicy -Scope CurrentUser) -ne 'RemoteSigned') { throw }
    }
    Say 'set the execution policy of the current user to RemoteSigned'
  }

  # PowerShell's activation, in the profile of the PowerShell this runs in,
  # without the warning Windows PowerShell 5.1 prints for its missing
  # directory-change hook.
  if (-not (Test-Path -LiteralPath $profilePath)) { New-Item -ItemType File -Path $profilePath -Force | Out-Null }
  Add-Line $profilePath '$env:MISE_PWSH_CHPWD_WARNING = 0; (& mise activate pwsh) | Out-String | Invoke-Expression'

  # Bash's activation, for interactive shells alone, in ~\.bashrc.
  # niubash 1.5.1 reads ~\.bashrc directly in interactive and login shells
  # with NIU_RC_POLICY=bashrc-fallback and no ~\.niubashrc (by default it
  # reads ~\.niubashrc alone), and Git for Windows creates its own
  # ~\.bash_profile loading ~\.bashrc when none exists.
  Add-Line "$homeDir\.bashrc" 'if [[ $- == *i* ]]; then eval "$(mise activate bash)"; fi'

  # GitHub Actions starts each step of a job anew and reads neither the user's
  # environment nor a profile, but between steps it reads two files that
  # GITHUB_PATH and GITHUB_ENV name: each line of the first goes in front of
  # PATH, and each NAME=value line of the second into the environment. So in a
  # GitHub Actions job the same folders and variables also go there, for the
  # job's later steps, bash and PowerShell alike. Anywhere else this does
  # nothing.
  if ($env:GITHUB_ACTIONS -eq 'true') {
    if ($env:GITHUB_PATH) { foreach ($d in $pathDirs) { Add-Line $env:GITHUB_PATH $d } }
    if ($env:GITHUB_ENV) {
      Add-Line $env:GITHUB_ENV "MISE_DATA_DIR=$homeDir\.local\share\mise"
      Add-Line $env:GITHUB_ENV "MISE_CACHE_DIR=$homeDir\.cache\mise"
      Add-Line $env:GITHUB_ENV "MISE_SHIMS_DIR=$shimsDir"
    }
  }

  if ($env:MISE_SETUP_PROJECT) { Get-Project $installPath $env:MISE_SETUP_PROJECT }

  Say 'done; open a new terminal to use mise'
}
