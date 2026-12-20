# iris-dev on native Windows, in one step and without admin rights. In PowerShell, in the
# project's folder (a git repository), naming the skill packs the project uses (legacy, interop):
#
#   $env:IRIS_DEV_PACKS='legacy'; powershell -ExecutionPolicy Bypass -c "irm https://raw.githubusercontent.com/intersystems-ib/iris-dev/main/install.ps1 | iex"
#
# 1. Git for Windows. Claude Code runs iris-dev's hooks in its Git Bash; without it, in PowerShell,
#    where they fail. When none is found, the latest release is installed for the current user,
#    its installer checked against the sha256 GitHub publishes for it. CLAUDE_CODE_GIT_BASH_PATH
#    is set for the user, so that Claude Code finds that Git Bash wherever it is.
# 2. Claude Code, with its own installer, when the claude command is missing.
# 3. In a git repository: the intersystems-ib marketplace, iris-dev and the packs named, at
#    project scope (the README's Install section), and iris-dev's tools right away (setup.sh in
#    Git Bash: iris-interop-dev, jq, uv and a Python), so that the first session starts with
#    everything in place. A pack's own tools install at its first session.
#
# Everything it does is idempotent: run it again after a failure. The environment variables below
# change what it uses:
#   IRIS_DEV_PACKS         the skill packs to install, comma-separated: legacy, interop (default none)
#   IRIS_DEV_PROJECT       the project folder (default: the current folder)
#   IRIS_DEV_MARKETPLACE   the marketplace source (default: intersystems-ib/iris-dev), for tests
#   IRIS_DEV_FORCE_GIT     1: install Git for Windows even when there is one, for tests
$ProgressPreference = 'SilentlyContinue'  # Invoke-WebRequest in PowerShell 5.1 is slow with it
[Net.ServicePointManager]::SecurityProtocol = [Net.ServicePointManager]::SecurityProtocol -bor [Net.SecurityProtocolType]::Tls12

function Install-IrisDev {
  $marketplace = if ($env:IRIS_DEV_MARKETPLACE) { $env:IRIS_DEV_MARKETPLACE } else { 'intersystems-ib/iris-dev' }
  $plugin = 'iris-dev@intersystems-ib'
  $packs = @()
  foreach ($p in ("$env:IRIS_DEV_PACKS" -split '[,; ]+' | Where-Object { $_ })) {
    switch ($p.ToLowerInvariant()) {
      'legacy' { $packs += 'iris-legacy@intersystems-ib' }
      'interop' { $packs += 'iris-interop-skills@intersystems-ib' }
      default { Say 'failed' "IRIS_DEV_PACKS: '$p' is not a pack (legacy, interop)"; return 1 }
    }
  }
  $project = if ($env:IRIS_DEV_PROJECT) { $env:IRIS_DEV_PROJECT } else { (Get-Location).Path }
  $failed = @()

  # 1. Git for Windows
  $bash = Find-GitBash
  if ($bash -and $env:IRIS_DEV_FORCE_GIT -ne '1') {
    Say 'ok' "Git Bash $bash"
  } else {
    try {
      Install-GitForWindows
      $bash = Find-GitBash -PerUser
      if (-not $bash) { $bash = Find-GitBash }
      if (-not $bash) { throw 'the installer ran, but there is no bash.exe where it installs' }
      Say 'installed' "Git for Windows, for this user: $bash"
    } catch {
      Say 'failed' "Git for Windows: $_"
      Say '' 'Install it from https://git-scm.com/downloads/win, then run this again.'
      return 1
    }
  }
  if ($env:CLAUDE_CODE_GIT_BASH_PATH -ne $bash) {
    [Environment]::SetEnvironmentVariable('CLAUDE_CODE_GIT_BASH_PATH', $bash, 'User')
    $env:CLAUDE_CODE_GIT_BASH_PATH = $bash
    Say 'set' "CLAUDE_CODE_GIT_BASH_PATH=$bash (user environment)"
  }

  # 2. Claude Code
  $claude = Find-Claude
  if ($claude) {
    Say 'ok' "Claude Code $claude"
  } else {
    # In a child process: the installer's own exit must not end this script.
    & powershell.exe -NoProfile -ExecutionPolicy Bypass -Command 'irm https://claude.ai/install.ps1 | iex' | Out-Host
    $claude = Find-Claude
    if (-not $claude) {
      Say 'failed' 'Claude Code: see https://code.claude.com/docs/en/setup'
      return 1
    }
    Say 'installed' "Claude Code $claude"
  }
  # Claude Code's installer leaves its folder off the PATH on some machines and asks for it to be
  # added by hand: add it for the user.
  $dir = Split-Path -Parent $claude
  $userPath = [Environment]::GetEnvironmentVariable('Path', 'User')
  if (-not (($userPath -split ';') | Where-Object { $_.TrimEnd('\') -ieq $dir.TrimEnd('\') })) {
    [Environment]::SetEnvironmentVariable('Path', (@($userPath.TrimEnd(';'), $dir) | Where-Object { $_ }) -join ';', 'User')
    Say 'set' "PATH: $dir added (user environment)"
  }

  # 3. iris-dev and the packs, in the project
  if (-not (Test-Path -LiteralPath (Join-Path $project '.git'))) {
    Say 'skipped' "iris-dev: $project is not a git repository. Run this again in the project's folder."
    Done $project $false
    return 0
  }
  # Both commands are idempotent: a marketplace or plugin already there is left as it is.
  Push-Location -LiteralPath $project
  try {
    & $claude plugin marketplace add $marketplace --scope project | Out-Host
    if ($LASTEXITCODE -ne 0) { $failed += 'marketplace' }
    & $claude plugin install $plugin --scope project | Out-Host
    if ($LASTEXITCODE -ne 0) { $failed += 'plugin' }
    foreach ($pk in $packs) {
      & $claude plugin install $pk --scope project | Out-Host
      if ($LASTEXITCODE -ne 0) { $failed += $pk }
    }
  } finally {
    Pop-Location
  }

  # The tools, now rather than at the first session start: setup.sh of the plugin as installed for
  # this project, with the plugin data directory Claude Code gives it.
  $config = if ($env:CLAUDE_CONFIG_DIR) { $env:CLAUDE_CONFIG_DIR } else { Join-Path $HOME '.claude' }
  $setup = Find-PluginSetup (Join-Path $config 'plugins') $plugin $project
  if (-not $setup) {
    $failed += 'tools'
    Say 'failed' 'iris-dev''s tools: no scripts\setup.sh in the installed plugin'
  } else {
    $env:CLAUDE_PLUGIN_DATA = Join-Path $config 'plugins\data\iris-dev-intersystems-ib'
    $env:CLAUDE_PROJECT_DIR = $project
    & $bash ($setup -replace '\\', '/') | Out-Host
    if ($LASTEXITCODE -ne 0) { $failed += 'tools' }
  }

  if ($failed.Count -gt 0) {
    Say 'failed' ("{0}. Fix what is shown above and run this again; it keeps what is done." -f ($failed -join ', '))
    return 1
  }
  Done $project $true
  return 0
}

function Say($state, $what) { Write-Host ('{0,-10} {1}' -f $state, $what) }

function Done($project, $installed) {
  Write-Host ''
  Write-Host 'Open a new terminal (it reads the PATH and CLAUDE_CODE_GIT_BASH_PATH again), then:'
  Write-Host "  cd `"$project`""
  Write-Host '  claude'
  if ($installed) { Write-Host 'and, in a project not set up yet, ask Claude: /iris-dev:bootstrap' }
}

# Find-GitBash: the bash.exe of Git for Windows, as Claude Code's own search would find it, or the
# per-user install's (-PerUser), or $null.
function Find-GitBash([switch]$PerUser) {
  $candidates = @()
  if (-not $PerUser) {
    # The variable as this process has it, then as a later run of this script set it for the user.
    $candidates += $env:CLAUDE_CODE_GIT_BASH_PATH, [Environment]::GetEnvironmentVariable('CLAUDE_CODE_GIT_BASH_PATH', 'User')
    $git = Get-Command git.exe -ErrorAction SilentlyContinue | Select-Object -First 1
    if ($git) {
      # ...\Git\cmd\git.exe or ...\Git\mingw64\bin\git.exe -> ...\Git\bin\bash.exe
      $dir = Split-Path -Parent $git.Source
      foreach ($up in 1..3) {
        $dir = Split-Path -Parent $dir
        if ($dir) { $candidates += (Join-Path $dir 'bin\bash.exe') }
      }
    }
    $candidates += (Join-Path $env:ProgramFiles 'Git\bin\bash.exe')
    if (${env:ProgramFiles(x86)}) { $candidates += (Join-Path ${env:ProgramFiles(x86)} 'Git\bin\bash.exe') }
  }
  $candidates += (Join-Path $env:LOCALAPPDATA 'Programs\Git\bin\bash.exe')
  foreach ($c in $candidates) {
    if ($c -and (Test-Path -LiteralPath $c -PathType Leaf)) { return (Resolve-Path -LiteralPath $c).Path }
  }
  return $null
}

# Install-GitForWindows: the latest 64-bit release, for the current user (no admin rights), into
# %LOCALAPPDATA%\Programs\Git, checked against the sha256 digest GitHub publishes for the asset.
# The folder is given explicitly: the installer would otherwise reuse an earlier install's.
function Install-GitForWindows {
  $ErrorActionPreference = 'Stop'
  $release = Invoke-RestMethod -Uri 'https://api.github.com/repos/git-for-windows/git/releases/latest' `
    -Headers @{ 'User-Agent' = 'iris-dev-install'; 'Accept' = 'application/vnd.github+json' }
  $asset = $release.assets | Where-Object { $_.name -match '^Git-[0-9.]+-64-bit\.exe$' } | Select-Object -First 1
  if (-not $asset) { throw "no 64-bit installer in release $($release.tag_name)" }
  $sha = "$($asset.digest)" -replace '^sha256:', ''
  if ($sha -notmatch '^[0-9a-fA-F]{64}$') { throw "GitHub publishes no sha256 for $($asset.name)" }
  $exe = Join-Path $env:TEMP $asset.name
  Say 'download' "$($asset.name) ($($release.tag_name))"
  Invoke-WebRequest -Uri $asset.browser_download_url -OutFile $exe -UseBasicParsing
  if ((Get-FileHash -Algorithm SHA256 -LiteralPath $exe).Hash -ne $sha) {
    Remove-Item -LiteralPath $exe -ErrorAction SilentlyContinue
    throw "checksum mismatch: $($asset.name)"
  }
  $dir = Join-Path $env:LOCALAPPDATA 'Programs\Git'
  $p = Start-Process -FilePath $exe -Wait -PassThru -ArgumentList @(
    '/VERYSILENT', '/NORESTART', '/NOCANCEL', '/SP-', '/SUPPRESSMSGBOXES', '/CURRENTUSER', ('/DIR="{0}"' -f $dir))
  Remove-Item -LiteralPath $exe -ErrorAction SilentlyContinue
  if ($p.ExitCode -ne 0) { throw "the installer exited with code $($p.ExitCode)" }
}

function Find-Claude {
  $c = Get-Command claude -ErrorAction SilentlyContinue | Select-Object -First 1
  if ($c) { return $c.Source }
  $p = Join-Path $HOME '.local\bin\claude.exe'  # where Claude Code's installer puts it
  if (Test-Path -LiteralPath $p -PathType Leaf) { return $p }
  return $null
}

# Find-PluginSetup PLUGINS PLUGIN PROJECT: setup.sh of the plugin's install for PROJECT, from
# installed_plugins.json (a plugin from a folder marketplace loads in place, others from the cache).
function Find-PluginSetup($plugins, $plugin, $project) {
  try {
    $entries = @((Get-Content -Raw -LiteralPath (Join-Path $plugins 'installed_plugins.json') | ConvertFrom-Json).plugins.$plugin)
    $norm = { param($p) "$p".TrimEnd('\', '/').Replace('\', '/').ToLowerInvariant() }
    $mine = @($entries | Where-Object { (& $norm $_.projectPath) -eq (& $norm $project) }) + $entries
    foreach ($e in $mine) {
      if (-not $e.installPath) { continue }
      $f = Join-Path $e.installPath 'scripts\setup.sh'
      if (Test-Path -LiteralPath $f -PathType Leaf) { return $f }
    }
  } catch { }
  $f = Get-ChildItem -Path (Join-Path $plugins 'cache\intersystems-ib\iris-dev') -Filter setup.sh -Recurse -ErrorAction SilentlyContinue |
    Sort-Object LastWriteTime -Descending | Select-Object -First 1
  if ($f) { return $f.FullName }
  return $null
}

$rc = Install-IrisDev
if ($rc -ne 0) { Write-Host 'iris-dev: not fully installed.' }
# Run as a file, the exit code says how it went; through iex, exit would close the user's window.
if ($PSCommandPath) { exit $rc }
