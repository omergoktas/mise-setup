# mise-setup, https://github.com/omergoktas/mise-setup
# SPDX-License-Identifier: MIT
# Copyright (c) 2026 Ömer Göktaş

# Installs mise on Windows and makes PowerShell and bash load it, in
# Windows PowerShell 5.1 and PowerShell 7.
#
#   irm https://raw.githubusercontent.com/omergoktas/mise-setup/master/setup.ps1 | iex
#
# It sets MISE_DATA_DIR (~\.local\share\mise), MISE_CACHE_DIR (~\.cache\mise)
# and MISE_SHIMS_DIR (~\.local\share\mise\bin) in the user environment,
# downloads mise's release zip from GitHub, checks it against that release's
# SHASUMS256.txt, puts mise.exe and mise-shim.exe in ~\.local\bin (fixed
# locations; MISE_INSTALL_PATH is not used), puts that folder and mise's shims
# folder first on the user Path, adds mise's activation to the PowerShell
# profile and to ~\.bashrc, and lets the current user run their own scripts.
# Running it again changes nothing that is already in place.
#
# Environment variables:
#   MISE_VERSION       install this release, such as 2026.11.10 or v2026.11.10,
#                      instead of the newest one that is old enough
#   MISE_SETUP_MINIMUM_RELEASE_AGE
#                      how old the newest release must be to be installed,
#                      instead of MISE_VERSION, as a whole number with s, m,
#                      h, d or w, such as 24h, the default
#   MISE_SETUP_CONFIG  a repository on github.com, owner/name or
#                      https://github.com/owner/name, optionally with @ and a
#                      branch, tag or commit, to install into ~\.config\mise
#                      (which must be absent or empty), run `mise bootstrap`
#                      for, and replace with a git checkout if git is available
#   MISE_SETUP_PROJECT a repository on github.com, written the same way, to
#                      download into the current folder (which must be empty)
#                      and run `mise bootstrap` for that project alone
#   GITHUB_TOKEN       a token for a private MISE_SETUP_CONFIG or
#                      MISE_SETUP_PROJECT

& {
  $ErrorActionPreference = 'Stop'
  # PowerShell 7 would otherwise record an error for every program run that
  # fails on purpose, such as a download before its fallback.
  $PSNativeCommandUseErrorActionPreference = $false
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

  # Run by mise-setup's GitHub action, which starts the copy in its own folder.
  $inAction = [bool]$env:GITHUB_ACTION_PATH -and [bool]$PSCommandPath -and
    [IO.Path]::GetFullPath($PSCommandPath) -eq [IO.Path]::GetFullPath((Join-Path $env:GITHUB_ACTION_PATH 'setup.ps1'))
  foreach ($name in 'MISE_VERSION', 'MISE_SETUP_MINIMUM_RELEASE_AGE', 'MISE_SETUP_CONFIG', 'MISE_SETUP_PROJECT', 'GITHUB_TOKEN') {
    $value = [Environment]::GetEnvironmentVariable($name, 'Process')
    if ($value) { $value = $value.Trim() }
    [Environment]::SetEnvironmentVariable($name, $(if ($value) { $value } else { $null }), 'Process')
  }

  # The name of option $Name as its user set it: an input of mise-setup's
  # GitHub action, or an environment variable.
  function Get-OptionName([string] $Name) {
    if (-not $inAction) { return $Name }
    return @{ MISE_VERSION = 'version'; MISE_SETUP_MINIMUM_RELEASE_AGE = 'minimum-release-age'; MISE_SETUP_CONFIG = 'config'; MISE_SETUP_PROJECT = 'project'; GITHUB_TOKEN = 'github-token' }[$Name]
  }

  if ($env:MISE_VERSION -and $env:MISE_SETUP_MINIMUM_RELEASE_AGE) {
    Fail "set $(Get-OptionName 'MISE_VERSION') or $(Get-OptionName 'MISE_SETUP_MINIMUM_RELEASE_AGE'), not both: the age picks a release only when no version is set"
  }

  # The machine's own processor, whatever this PowerShell runs as. Started
  # from an x64 program on an ARM64 Windows, such as Git Bash on GitHub's
  # windows-11-arm runner, PowerShell runs emulated as x64, and then .NET's
  # OSArchitecture and PROCESSOR_ARCHITECTURE say x64 too. So Windows'
  # IsWow64Process2 decides, which names the machine's own processor for
  # every process, and where it is missing the system-wide
  # PROCESSOR_ARCHITECTURE in the registry.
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
    switch -Regex ($arch) {
      '^AMD64$' { return 'x64' }
      '^ARM64$' { return 'arm64' }
      default { Fail "unsupported architecture: $arch (mise-setup supports AMD64 and ARM64)" }
    }
  }

  # Runs Invoke-WebRequest with the parameters given and tries again up to
  # three more times after any error, 1, 2 and 4 seconds apart, since GitHub
  # now and then answers with a passing error, such as status 618. Windows
  # PowerShell 5.1 has no retry option of its own. An answer that takes
  # longer than 30 seconds to begin counts as such an error, and so does a
  # download that stalls after it began: in PowerShell 7.4 and newer once it
  # receives nothing for 30 seconds, through -OperationTimeoutSeconds, and in
  # Windows PowerShell 5.1 after 300 seconds, .NET's ReadWriteTimeout, since
  # -TimeoutSec limits only the wait for the answer.
  function Invoke-Download([hashtable] $Params) {
    if ((Get-Command Invoke-WebRequest).Parameters.ContainsKey('OperationTimeoutSeconds')) { $Params.OperationTimeoutSeconds = 30 }
    for ($try = 1; ; $try++) {
      try { return Invoke-WebRequest -UseBasicParsing -TimeoutSec 30 @Params }
      catch {
        if ($try -ge 4) { throw }
        Start-Sleep -Seconds ([int][math]::Pow(2, $try - 1))
      }
    }
  }

  function Get-Text([string] $Url) {
    $content = (Invoke-Download @{ Uri = $Url }).Content
    # GitHub serves release files as binary data, which comes back as bytes.
    if ($content -is [byte[]]) { return [Text.Encoding]::UTF8.GetString($content) }
    return [string]$content
  }

  # Returns the version to install: MISE_VERSION without its leading "v", or
  # else the newest release that came out at least the minimum release age
  # ago, 24 hours by default, as mise's own install script picks it, so a
  # release that turns out broken in its first day never reaches a new
  # machine. mise's site lists every release with the time it came out, one
  # line of "v<version><tab><Unix time>" each, in releases.tsv.
  function Resolve-Version {
    if ($env:MISE_VERSION) {
      $version = $env:MISE_VERSION
      if ($version.StartsWith('v')) { $version = $version.Substring(1) }
      if ($version -notmatch '^[0-9]+\.[0-9]+\.[0-9]+\z') { Fail "not a mise version: $version" }
      return $version
    }
    $age = $env:MISE_SETUP_MINIMUM_RELEASE_AGE
    if (-not $age) { $age = '24h' }
    if ($age -cnotmatch '^([0-9]+)([smhdw])\z') {
      Fail "not a minimum release age: $age (write a whole number with s, m, h, d or w, such as 24h)"
    }
    $seconds = [int64]$Matches[1] * @{ s = 1; m = 60; h = 3600; d = 86400; w = 604800 }[$Matches[2]]
    $cutoff = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds() - $seconds
    $index = $null
    try { $index = Get-Text 'https://mise.jdx.dev/releases.tsv' } catch { Fail "could not download mise's list of releases, https://mise.jdx.dev/releases.tsv: $_" }
    $newest = $null
    foreach ($line in ($index -split "`r?`n")) {
      if (-not $line.Trim()) { continue }
      $fields = $line -split "`t"
      if ($fields.Count -ne 2 -or $fields[0] -notmatch '^v([0-9]+\.[0-9]+\.[0-9]+)$') {
        Fail "mise's list of releases holds a line that names no version: $line"
      }
      $version = $Matches[1]
      if ($fields[1] -notmatch '^[0-9]+$') { Fail "mise's list of releases gives no time for v$version" }
      if ([int64]$fields[1] -le $cutoff -and ($null -eq $newest -or [version]$version -gt [version]$newest)) { $newest = $version }
    }
    if (-not $newest) { Fail "no mise release is $age old yet; set $(Get-OptionName 'MISE_VERSION'), or a shorter $(Get-OptionName 'MISE_SETUP_MINIMUM_RELEASE_AGE')" }
    Say "mise $newest is the newest release that is at least $age old"
    return $newest
  }

  function Get-InstalledVersion([string] $Exe) {
    # Windows PowerShell 5.1 throws under Stop when a program with its error
    # output redirected writes any, such as mise's note of a newer release.
    $ErrorActionPreference = 'Continue'
    if (-not (Test-Path -LiteralPath $Exe -PathType Leaf)) { return $null }
    try {
      $out = & $Exe version 2>$null | Select-Object -First 1
      if ($out) { return ([string]$out -split ' ')[0].TrimStart('v') }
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
          if ($f[1] -eq $asset -or $f[1] -eq "./$asset") { $expected = $f[0]; break }
        }
      }
      if (-not $expected) { Fail "mise $version lists no checksum for $asset, refusing to install it unchecked" }

      Say "downloading $asset"
      $zip = Join-Path $work $asset
      try { Invoke-Download @{ Uri = "$base/$asset"; OutFile = $zip } | Out-Null } catch { Fail "could not download $base/${asset}: $_" }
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

  # Runs mise with $MiseArgs and returns its exit code, under Continue: under
  # Stop, a host that turns a program's error output into errors, as
  # PowerShell remoting and the ISE do, would end the script at mise's first
  # progress line.
  function Invoke-Mise([string] $Exe, [string[]] $MiseArgs) {
    $ErrorActionPreference = 'Continue'
    try { & $Exe @MiseArgs | Out-Host } catch { return 1 }
    return $LASTEXITCODE
  }

  # Installs archive $Tool, a tool of mise's http backend, in throwaway folder
  # $Tmp, with token $Token alone, so no other token variable of mise's wins
  # over it, or with none when $Token is empty. Locked mode, which a caller
  # may set for the bootstrap, would refuse the archive, since no lock file
  # lists it.
  function Install-Archive([string] $Exe, [string] $Tmp, [string] $Tool, [string] $Token) {
    $saved = @{}
    foreach ($name in 'GITHUB_TOKEN', 'GH_TOKEN', 'GITHUB_API_TOKEN', 'MISE_GITHUB_TOKEN', 'MISE_LOCKED') {
      $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
      [Environment]::SetEnvironmentVariable($name, $null, 'Process')
    }
    try {
      $env:MISE_LOCKED = '0'
      if ($Token) { $env:GITHUB_TOKEN = $Token }
      return ((Invoke-Mise $Exe @('-C', $Tmp, 'install', '-q', $Tool)) -eq 0)
    } finally {
      foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
    }
  }

  # Downloads GitHub's archive for $Spec (owner/name or
  # https://github.com/owner/name, optionally with @ and a branch, tag or
  # commit) into $Dest using mise's own http backend so no git or tar is
  # needed. Runs in throwaway folders (data, cache, state, shims, config and
  # ceiling path), so nothing stays among mise's tools, a later run downloads
  # it anew, and no existing global or parent mise.toml can interfere. A
  # throwaway shims folder is among them: an install makes the shims folder
  # hold the shims of the data folder's tools alone and deletes every other
  # shim, so with the real shims folder, which MISE_SHIMS_DIR or a shims_dir
  # setting of mise's names whatever the data folder, it would delete every
  # real shim.
  function Get-RepoArchive([string] $Exe, [string] $VarName, [string] $Spec, [string] $Dest) {
    $option = Get-OptionName $VarName
    $rest = $Spec
    if ($rest.StartsWith('https://github.com/')) {
      $rest = $rest.Substring('https://github.com/'.Length)
    } elseif ($rest -match '://') {
      Fail "$option names a repository outside github.com, and mise-setup downloads from github.com alone: $Spec"
    }
    $usage = "$option must be owner/name or https://github.com/owner/name, optionally with @ and a branch, tag or commit: $Spec"
    if ($rest.EndsWith('@')) { Fail $usage }
    $repo, $ref = $rest -split '@', 2
    if ($repo.EndsWith('.git')) { $repo = $repo.Substring(0, $repo.Length - 4) }
    if ($repo -notmatch '^[A-Za-z0-9-]+/[A-Za-z0-9._-]+\z') { Fail $usage }
    if ($ref -and $ref -notmatch '^[A-Za-z0-9._/+@-]+\z') {
      Fail "$option names a branch, tag or commit with a character that cannot go into a download address: $ref"
    }
    $what = $repo
    if ($ref) { $what = "$repo at $ref" }
    $tmp = Join-Path ([IO.Path]::GetTempPath()) ('mise-setup-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmp -Force | Out-Null
    $saved = @{}
    foreach ($name in 'MISE_DATA_DIR', 'MISE_CACHE_DIR', 'MISE_STATE_DIR', 'MISE_SHIMS_DIR', 'MISE_CONFIG_DIR', 'MISE_GLOBAL_CONFIG_FILE', 'MISE_CEILING_PATHS') {
      $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }
    try {
      $env:MISE_DATA_DIR = "$tmp\data"; $env:MISE_CACHE_DIR = "$tmp\cache"; $env:MISE_STATE_DIR = "$tmp\state"
      $env:MISE_SHIMS_DIR = "$tmp\shims"; $env:MISE_CONFIG_DIR = "$tmp\config"
      $env:MISE_GLOBAL_CONFIG_FILE = "$tmp\config\config.toml"; $env:MISE_CEILING_PATHS = $tmp
      Say "downloading $what into $($Dest.Replace($homeDir, '~'))"
      # With a token, GitHub's API, which serves private repositories too;
      # without one, or when the token cannot read the repository, the
      # website's archive, since the API allows only 60 requests an hour
      # without a token, counted per address, which a shared network or a CI
      # runner uses up quickly.
      $tool = $null
      if ($env:GITHUB_TOKEN) {
        $url = "https://api.github.com/repos/$repo/tarball"
        if ($ref) { $url = "$url/$ref" }
        $candidate = "http:mise-setup-api[url=$url,format=tar.gz]@archive"
        if (Install-Archive $Exe $tmp $candidate $env:GITHUB_TOKEN) {
          $tool = $candidate
        } else {
          Say "the token could not download $repo; trying GitHub's public archive"
        }
      }
      if (-not $tool) {
        $archive = 'HEAD'
        if ($ref) { $archive = $ref }
        $candidate = "http:mise-setup-archive[url=https://github.com/$repo/archive/$archive.tar.gz,format=tar.gz]@archive"
        if (Install-Archive $Exe $tmp $candidate '') { $tool = $candidate }
      }
      if (-not $tool) {
        if ($env:GITHUB_TOKEN) {
          $hint = "and that the token in $(Get-OptionName 'GITHUB_TOKEN') can read it"
          if ($inAction) { $hint += ", as the job's own token can with contents: read" }
          Fail "could not download $what; check that it exists $hint"
        }
        Fail "could not download $what; check that it exists, or, for a private repository, set $(Get-OptionName 'GITHUB_TOKEN') to a token that can read it"
      }
      # mise prints UTF-8, which PowerShell would read in the console's code page.
      $consoleEncoding = [Console]::OutputEncoding
      try {
        [Console]::OutputEncoding = New-Object Text.UTF8Encoding $false
        $source = & { $ErrorActionPreference = 'Continue'; & $Exe -C $tmp where $tool } | Select-Object -Last 1
      } finally {
        [Console]::OutputEncoding = $consoleEncoding
      }
      if ($LASTEXITCODE -ne 0 -or -not $source) { Fail "mise did not say where it put $repo" }
      Copy-Tree $source $Dest
    } finally {
      foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
      Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
    return @{ Repo = $repo; Ref = $ref }
  }

  # Runs git through mise's global config environment (so a git installed by
  # global bootstrap is found before any system git) with GITHUB_TOKEN supplied
  # in memory via a credential helper when set, never written into .git/config.
  # The helper reads the token from the environment and holds no double quote,
  # which Windows PowerShell 5.1 passes to a program unescaped.
  function Invoke-ConfigGit([string] $Exe, [string] $ConfigDir, [string] $RunDir, [string[]] $GitArgs) {
    $saved = @{}
    foreach ($name in 'MISE_CONFIG_DIR', 'MISE_GLOBAL_CONFIG_FILE', 'MISE_CEILING_PATHS', 'GIT_TERMINAL_PROMPT') {
      $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }
    $prevEap = $ErrorActionPreference
    try {
      $env:MISE_CONFIG_DIR = $ConfigDir
      Remove-Item Env:MISE_GLOBAL_CONFIG_FILE -ErrorAction SilentlyContinue
      $env:MISE_CEILING_PATHS = $RunDir
      $env:GIT_TERMINAL_PROMPT = '0'
      $ErrorActionPreference = 'Continue'
      if ($env:GITHUB_TOKEN) {
        $helper = '!f() { test $1 = get && echo username=x-access-token && echo password=$GITHUB_TOKEN; }; f'
        & $Exe -C $RunDir exec -- git -c credential.helper= -c "credential.https://github.com.helper=$helper" @GitArgs 2>$null | Out-Null
      } else {
        & $Exe -C $RunDir exec -- git @GitArgs 2>$null | Out-Null
      }
      return ($LASTEXITCODE -eq 0)
    } catch {
      return $false
    } finally {
      $ErrorActionPreference = $prevEap
      foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
    }
  }

  # Installs the global mise config $Spec names into ~\.config\mise, runs
  # `mise bootstrap` for that global config alone, and replaces it with a real
  # git checkout when git is available (from the bootstrapped config or the
  # system).
  function Get-Config([string] $Exe, [string] $Spec) {
    $configDir = Join-Path $homeDir '.config\mise'
    $shown = $configDir.Replace($homeDir, '~')
    if (Test-Path -LiteralPath $configDir -PathType Leaf) {
      Fail "$shown exists and is not a folder"
    }
    if ((Test-Path -LiteralPath $configDir -PathType Container) -and (Get-ChildItem -LiteralPath $configDir -Force | Select-Object -First 1)) {
      Fail "$shown already exists and is not empty; remove it first to set up $Spec there"
    }
    New-Item -ItemType Directory -Path $configDir -Force | Out-Null
    $info = Get-RepoArchive $Exe 'MISE_SETUP_CONFIG' $Spec $configDir
    $repo = $info.Repo
    $ref = $info.Ref

    $work = Join-Path ([IO.Path]::GetTempPath()) ('mise-setup-' + [guid]::NewGuid())
    $runDir = Join-Path $work 'run'
    New-Item -ItemType Directory -Path $runDir -Force | Out-Null
    $saved = @{}
    foreach ($name in 'MISE_CONFIG_DIR', 'MISE_GLOBAL_CONFIG_FILE', 'MISE_CEILING_PATHS') {
      $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }
    try {
      $env:MISE_CONFIG_DIR = $configDir
      Remove-Item Env:MISE_GLOBAL_CONFIG_FILE -ErrorAction SilentlyContinue
      $env:MISE_CEILING_PATHS = $runDir
      Say "running mise bootstrap for $shown"
      if ((Invoke-Mise $Exe @('-C', $runDir, 'bootstrap', '--yes')) -ne 0) { Fail "mise bootstrap failed for $shown" }
    } finally {
      foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
    }

    try {
      if (Invoke-ConfigGit $Exe $configDir $runDir @('--version')) {
        $cloneUrl = "https://github.com/$repo.git"
        $cloneDir = Join-Path $work 'clone'
        # git writes the repository straight into the folder, so every file
        # mise bootstrap added stays, and the checkout then makes the tracked
        # files the commit's. A clone's .git folder could not be moved there on
        # GitHub's windows-2022 runners.
        $gitDir = Join-Path $configDir '.git'
        $separate = "--separate-git-dir=$gitDir"
        $mode = $null
        if ($ref) { Say "converting $shown to a git checkout of $repo at $ref" } else { Say "converting $shown to a git checkout of $repo" }
        if (-not $ref) {
          if (Invoke-ConfigGit $Exe $configDir $runDir @('clone', '-q', '--no-checkout', $separate, $cloneUrl, $cloneDir)) { $mode = 'reset' }
        } elseif (Invoke-ConfigGit $Exe $configDir $runDir @('clone', '-q', '--no-checkout', $separate, '--branch', $ref, $cloneUrl, $cloneDir)) {
          $mode = 'reset'
        } else {
          Remove-Item -LiteralPath $cloneDir, $gitDir -Recurse -Force -ErrorAction SilentlyContinue
          if (Invoke-ConfigGit $Exe $configDir $runDir @('clone', '-q', '--no-checkout', $separate, $cloneUrl, $cloneDir)) { $mode = 'detach' }
        }
        if ($mode) {
          $checkout = @('-C', $configDir, 'reset', '-q', '--hard')
          if ($mode -eq 'detach') { $checkout = @('-C', $configDir, 'checkout', '-q', '-f', '--detach', $ref) }
          if (Invoke-ConfigGit $Exe $configDir $runDir $checkout) {
            $mode = 'done'
          } else {
            Remove-Item -LiteralPath $gitDir -Recurse -Force -ErrorAction SilentlyContinue
          }
        }
        if ($mode -ne 'done') { Say "warning: could not make $shown a git checkout of $cloneUrl; keeping it as a plain copy" }
      } else {
        Say "keeping $shown as a plain copy (git is not installed)"
      }
    } finally {
      Remove-Item -LiteralPath $work -Recurse -Force -ErrorAction SilentlyContinue
    }
  }

  # Downloads the project $Spec names into the current folder, which must be
  # empty, and runs `mise bootstrap` for that project alone, isolated from any
  # global or parent mise.toml.
  function Get-Project([string] $Exe, [string] $Spec) {
    $here = (Get-Location).ProviderPath
    if (Get-ChildItem -LiteralPath $here -Force | Select-Object -First 1) {
      if ($inAction) {
        Fail "the job's workspace, $here, is not empty, so $Spec cannot be downloaded into it; set project: '' when the job checks the repository out itself"
      }
      Fail "$here is not empty; run this in an empty folder to download $Spec into it"
    }
    [void](Get-RepoArchive $Exe 'MISE_SETUP_PROJECT' $Spec $here)
    $tmpCfg = Join-Path ([IO.Path]::GetTempPath()) ('mise-setup-' + [guid]::NewGuid())
    New-Item -ItemType Directory -Path $tmpCfg -Force | Out-Null
    $saved = @{}
    foreach ($name in 'MISE_CONFIG_DIR', 'MISE_GLOBAL_CONFIG_FILE', 'MISE_CEILING_PATHS', 'MISE_TRUSTED_CONFIG_PATHS') {
      $saved[$name] = [Environment]::GetEnvironmentVariable($name, 'Process')
    }
    try {
      $env:MISE_CONFIG_DIR = $tmpCfg
      $env:MISE_GLOBAL_CONFIG_FILE = "$tmpCfg\config.toml"
      # mise reads no file in the ceiling folder itself, so the ceiling is the
      # project's parent, which keeps every parent's mise.toml out.
      $env:MISE_CEILING_PATHS = Split-Path -Parent $here
      $env:MISE_TRUSTED_CONFIG_PATHS = $here
      Say "running mise bootstrap in $here"
      if ((Invoke-Mise $Exe @('bootstrap', '--yes')) -ne 0) { Fail "mise bootstrap failed in $here" }
    } finally {
      foreach ($name in $saved.Keys) { [Environment]::SetEnvironmentVariable($name, $saved[$name], 'Process') }
      Remove-Item -LiteralPath $tmpCfg -Recurse -Force -ErrorAction SilentlyContinue
    }
  }

  # Adds line $Text to file $File unless the file has it already as a whole
  # line. The line goes in on a line of its own, even when the file lacks a
  # final newline, and ends with LF alone. It is written in the file's own
  # UTF-16 or UTF-32 when its byte order mark says so, as a profile that
  # Windows PowerShell 5.1's > or Out-File made is, and as UTF-8 without a
  # mark otherwise, which GitHub reads GITHUB_PATH and GITHUB_ENV as.
  function Add-Line([string] $File, [string] $Text) {
    $shown = $File.Replace($homeDir, '~')
    $value = $Text
    $encoding = New-Object Text.UTF8Encoding $false
    if (Test-Path -LiteralPath $File) {
      $reader = New-Object IO.StreamReader($File, $true)
      try { $content = $reader.ReadToEnd(); $found = $reader.CurrentEncoding } finally { $reader.Dispose() }
      if (($content -split "`r?`n") -ccontains $Text) {
        Say "$shown has: $Text"
        return
      }
      if ($found -is [Text.UnicodeEncoding] -or $found -is [Text.UTF32Encoding]) { $encoding = $found }
      if ($content -match '[^\n]\z') { $value = "`n$value" }
    }
    [IO.File]::AppendAllText($File, "$value`n", $encoding)
    Say "added to ${shown}: $Text"
  }

  # The three folder variables, so mise keeps its tools in ~\.local\share\mise,
  # its cache in ~\.cache\mise and its shims in ~\.local\share\mise\bin, as on
  # macOS and Linux. mise names its shims folder shims; bin matches the
  # standard executable folder name expected by tools that look for sibling
  # binaries beside a shim on Path, and the folder is the same from the first
  # run, whatever a shims_dir setting of mise's says, which loses to the
  # variable.
  $shimsDir = "$homeDir\.local\share\mise\bin"
  $changed = Set-UserVariable 'MISE_DATA_DIR' "$homeDir\.local\share\mise"
  $changed = (Set-UserVariable 'MISE_CACHE_DIR' "$homeDir\.cache\mise") -or $changed
  $changed = (Set-UserVariable 'MISE_SHIMS_DIR' $shimsDir) -or $changed

  $installPath = Join-Path $homeDir '.local\bin\mise.exe'
  Install-Mise $installPath

  # mise's folder and its shims folder first on the user Path, so every
  # program finds mise and the tools it installs.
  $pathDirs = @((Split-Path -Parent $installPath), $shimsDir)
  $changed = (Add-ToUserPath $pathDirs) -or $changed
  if ($changed) { Send-EnvironmentChange }

  # Lets PowerShell run the user's own profile, which Windows' default policy
  # refuses. The first scope -List names with a policy decides; Process is
  # left out, since it lasts only as long as this PowerShell.
  $decider = Get-ExecutionPolicy -List |
    Where-Object { "$($_.Scope)" -ne 'Process' -and "$($_.ExecutionPolicy)" -ne 'Undefined' } |
    Select-Object -First 1
  if ($decider -and "$($decider.Scope)" -in 'MachinePolicy', 'UserPolicy') {
    Say "Group Policy sets the execution policy to $($decider.ExecutionPolicy) ($($decider.Scope)), leaving it"
  } elseif ($decider -and "$($decider.ExecutionPolicy)" -in 'RemoteSigned', 'Unrestricted', 'Bypass') {
    Say "execution policy is $($decider.ExecutionPolicy) ($($decider.Scope)), which runs the profile"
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
  # Git for Windows creates its own ~\.bash_profile loading ~\.bashrc when
  # none exists.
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

  if ($env:MISE_SETUP_CONFIG) { Get-Config $installPath $env:MISE_SETUP_CONFIG }
  if ($env:MISE_SETUP_PROJECT) { Get-Project $installPath $env:MISE_SETUP_PROJECT }

  # GitHub's powershell steps end with the exit code of the last program run,
  # which may be a git call that was allowed to fail.
  $global:LASTEXITCODE = 0
  if ($env:GITHUB_ACTIONS -eq 'true') { Say "done; the job's later steps find mise" } else { Say 'done; open a new terminal to use mise' }
}
