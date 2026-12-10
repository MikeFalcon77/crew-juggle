# install.ps1: checks what crew-juggle needs on Windows and, with -Install,
# installs what is missing (winget). macOS and Linux: install.sh.
#
#   powershell -ExecutionPolicy Bypass -File .\install.ps1                  can this machine run the demo?
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Dev             ... and develop it
#   powershell -ExecutionPolicy Bypass -File .\install.ps1 -Dev -Install    install what is missing, after asking
#
# The demo runs on any of: Kiri, Docker (Docker Desktop, or any docker
# context), Podman. Windows PowerShell 5.1 and PowerShell 7. Keep this file
# ASCII: Windows PowerShell 5.1 reads a file without a BOM as ANSI.

[CmdletBinding(PositionalBinding = $false)]
param(
    [switch]$Dev,
    [switch]$Install,
    [switch]$Yes,
    [string]$Engine = 'auto',
    [switch]$Help,
    # Anything else: --help, -h or an unknown option (exit 2, not PowerShell's 1).
    [Parameter(ValueFromRemainingArguments = $true)]
    [string[]]$Rest
)

$ErrorActionPreference = 'Continue'
Set-StrictMode -Version 2.0

function Show-Usage {
    @'
Usage: .\install.ps1 [-Dev] [-Install] [-Yes] [-Engine auto|docker|kiri|podman]

Checks the prerequisites of crew-juggle and prints how to fix what is missing.

  -Dev       also check the development tools (Rust, Node, protoc, Python, make, ...)
  -Install   install what is missing with winget (asks first)
  -Yes       do not ask before installing
  -Engine E  container engine to check: auto (default), docker, kiri or podman
  -Help      this text

Exit code: 0 when everything required is there (warnings allowed), 1 when
something is missing, 2 for a usage error. NO_COLOR=1 turns colours off.
'@
}

if ($Rest) {
    if (@('--help', '-h', '/?', '-?') -contains $Rest[0]) { Show-Usage; exit 0 }
    [Console]::Error.WriteLine("Unknown option: $($Rest -join ' ')")
    Show-Usage
    exit 2
}
if ($Help) { Show-Usage; exit 0 }
if (@('auto', 'docker', 'kiri', 'podman') -notcontains $Engine) {
    [Console]::Error.WriteLine("-Engine must be auto, docker, kiri or podman, not '$Engine'")
    exit 2
}

$ScriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
Set-Location $ScriptDir

$IsWin = [Environment]::OSVersion.Platform -eq [PlatformID]::Win32NT
$AfterInstall = [bool]$env:CJ_AFTER_INSTALL
$UseColor = -not $env:NO_COLOR

$NodeMin = 24
$PythonMin = '3.9'
$MemMinGiB = 4
$DiskMinGiB = 10
$DemoPort = 8080

$RustChannel = 'stable'
if (Test-Path 'rust-toolchain.toml') {
    $m = Select-String -Path 'rust-toolchain.toml' -Pattern '^\s*channel\s*=\s*"([^"]+)"' | Select-Object -First 1
    if ($m) { $RustChannel = $m.Matches[0].Groups[1].Value }
}

# -------- Output --------

$script:NMiss = 0
$script:NWarn = 0
$script:ToInstall = New-Object System.Collections.ArrayList   # keys -Install can install
$script:Manual = New-Object System.Collections.ArrayList      # fixes -Install cannot do

function Write-Heading([string]$Text) {
    Write-Host ''
    if ($UseColor) { Write-Host $Text -ForegroundColor White } else { Write-Host $Text }
}

function Write-Item([string]$Status, [string]$Name, [string]$Detail) {
    $color = @{ ok = 'Green'; warn = 'Yellow'; miss = 'Red' }[$Status]
    $tag = '  ' + $Status.PadRight(5) + ' '
    if ($UseColor) { Write-Host $tag -ForegroundColor $color -NoNewline } else { Write-Host $tag -NoNewline }
    Write-Host ($Name.PadRight(16) + ' ' + $Detail)
}

function Write-Note([string]$Text) {
    $line = '        ' + ''.PadRight(16) + $Text
    if ($UseColor) { Write-Host $line -ForegroundColor DarkGray } else { Write-Host $line }
}

function Write-Fix([string]$Text) { if ($Text) { Write-Note ('fix: ' + $Text) } }

function Add-Want([string]$Key) { if (-not $script:ToInstall.Contains($Key)) { [void]$script:ToInstall.Add($Key) } }

function Ok([string]$Name, [string]$Detail) { Write-Item ok $Name $Detail }

# Missing; Key is what -Install installs.
function Miss([string]$Name, [string]$Detail, [string]$Key) {
    $script:NMiss++
    Write-Item miss $Name $Detail
    if ($Key) { Add-Want $Key; Write-Fix (Get-Fix $Key) }
}
function Warn([string]$Name, [string]$Detail, [string]$Key) {
    $script:NWarn++
    Write-Item warn $Name $Detail
    if ($Key) { Add-Want $Key; Write-Fix (Get-Fix $Key) }
}
# Missing, and -Install does not fix it.
function Miss-Manual([string]$Name, [string]$Detail, [string]$Fix) {
    $script:NMiss++
    Write-Item miss $Name $Detail
    Write-Fix $Fix
    [void]$script:Manual.Add($Fix)
}
function Warn-Manual([string]$Name, [string]$Detail, [string]$Fix) {
    $script:NWarn++
    Write-Item warn $Name $Detail
    Write-Fix $Fix
}

# -------- Helpers --------

function Find-Tool([string]$Name) {
    $c = Get-Command $Name -CommandType Application -ErrorAction SilentlyContinue | Select-Object -First 1
    if (-not $c) { return $null }
    # The Microsoft Store stubs of python.exe and python3.exe open the Store.
    if ($c.Path -like '*\WindowsApps\python*.exe') { return $null }
    return $c.Path
}

# Run a program with a time limit; returns @{ Code; Out } (stdout and stderr together).
function Invoke-Tool([string]$Path, [string[]]$ArgList, [int]$TimeoutSec = 30, [string]$WorkDir = $ScriptDir) {
    $psi = New-Object System.Diagnostics.ProcessStartInfo
    $psi.WorkingDirectory = $WorkDir
    # Quote what has spaces, quotes or cmd.exe metacharacters (a .cmd shim
    # would otherwise read the | of --format '{{.A}}|{{.B}}' as a pipe).
    $quoted = ($ArgList | ForEach-Object { if ($_ -match '[\s"|&<>^]') { '"' + ($_ -replace '"', '\"') + '"' } else { $_ } }) -join ' '
    if ($Path -match '\.(cmd|bat)$') {
        $psi.FileName = $env:ComSpec
        $psi.Arguments = '/d /c ""' + $Path + '" ' + $quoted + '"'
    } else {
        $psi.FileName = $Path
        $psi.Arguments = $quoted
    }
    $psi.UseShellExecute = $false
    $psi.RedirectStandardOutput = $true
    $psi.RedirectStandardError = $true
    $psi.CreateNoWindow = $true
    try {
        $p = [System.Diagnostics.Process]::Start($psi)
    } catch {
        return @{ Code = -1; Out = $_.Exception.Message }
    }
    $so = $p.StandardOutput.ReadToEndAsync()
    $se = $p.StandardError.ReadToEndAsync()
    if (-not $p.WaitForExit($TimeoutSec * 1000)) {
        try { $p.Kill() } catch { }
        return @{ Code = -2; Out = "no answer in $TimeoutSec s" }
    }
    $p.WaitForExit()
    return @{ Code = $p.ExitCode; Out = ($so.Result + $se.Result).Trim() }
}

function Get-Version([string]$Text) {
    $m = [regex]::Match($Text, '\d+(\.\d+)+')
    if ($m.Success) { return $m.Value }
    return ''
}

# Names differ from the parameters on purpose: PowerShell variable names
# ignore case, so $a would be the [string] parameter $A.
function Test-VersionGe([string]$Left, [string]$Right) {
    $x = $Left.Split('.'); $y = $Right.Split('.')
    $n = [Math]::Max($x.Length, $y.Length)
    for ($i = 0; $i -lt $n; $i++) {
        [int]$xi = 0; [int]$yi = 0
        if ($i -lt $x.Length) { [void][int]::TryParse($x[$i], [ref]$xi) }
        if ($i -lt $y.Length) { [void][int]::TryParse($y[$i], [ref]$yi) }
        if ($xi -gt $yi) { return $true }
        if ($xi -lt $yi) { return $false }
    }
    return $true
}

function First-Line([string]$Text) { return ($Text -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 1) }
function Last-Line([string]$Text) { return ($Text -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -Last 1) }

$HasWinget = [bool](Find-Tool 'winget')
$DockerDesktopExe = ''
if ($IsWin) { $DockerDesktopExe = Join-Path $env:ProgramFiles 'Docker\Docker\Docker Desktop.exe' }

# -------- How to install each part --------

$WingetIds = @{
    docker = 'Docker.DockerDesktop'
    podman = 'RedHat.Podman'
    compose = 'Docker.DockerCompose'
    git    = 'Git.Git'
    make   = 'ezwinports.make'
    rust   = 'Rustlang.Rustup'
    cmake  = 'Kitware.CMake'
    protoc = 'Google.Protobuf'
    node   = 'OpenJS.NodeJS.LTS'
    python = 'Python.Python.3.12'
}

$MsvcFix = 'winget install --id Microsoft.VisualStudio.2022.BuildTools -e --override "--wait --passive --add Microsoft.VisualStudio.Workload.VCTools --includeRecommended"'

function Get-WingetCmd([string]$Id) { return "winget install --id $Id -e --accept-source-agreements --accept-package-agreements" }

function Get-Fix([string]$Key) {
    switch ($Key) {
        'toolchain'      { return 'rustup toolchain install   (in this folder; reads rust-toolchain.toml)' }
        'docker-start'   { return "start Docker Desktop: & '$DockerDesktopExe'" }
        'podman-machine' { return 'podman machine init; podman machine start' }
    }
    if ($WingetIds.ContainsKey($Key)) {
        if ($IsWin) { return (Get-WingetCmd $WingetIds[$Key]) }
        return "install $Key (on macOS and Linux use ./install.sh)"
    }
    return "install $Key"
}

# -------- Container engine --------

function New-Probe([string]$Name) {
    return @{ Name = $Name; Detail = ''; Compose = ''; ComposeVer = ''; Mem = 0; Part = 'engine'; Problem = ''; Key = ''; Fix = ''; Buildx = $true; Bin = '' }
}

function Find-Kiri {
    $p = Find-Tool 'kiri'
    if ($p) { return $p }
    foreach ($c in @((Join-Path $HOME '.kiri\bin\kiri.exe'), (Join-Path $HOME '.kiri/bin/kiri'))) {
        if (Test-Path $c) { return $c }
    }
    return $null
}

# Each probe returns @(status, probe): 0 works, 1 not installed, 2 installed but not working.
function Probe-Kiri {
    $r = New-Probe 'Kiri'
    $k = Find-Kiri
    if (-not $k) { return @(1, $r) }
    $r.Bin = $k
    $ver = Get-Version (Invoke-Tool $k @('--version') 10).Out
    $st = Invoke-Tool $k @('engine', 'status') 15
    if ($st.Out -notmatch 'engine:\s*running') {
        $r.Problem = "Kiri $ver is installed, its engine is not running"
        $r.Fix = 'kiri start   (or open the Kiri app)'
        return @(2, $r)
    }
    $r.Detail = "Kiri $ver, engine running"
    $mem = Invoke-Tool $k @('info', '--format', '{{.MemTotal}}') 15
    $memVal = 0
    if ($mem.Code -eq 0 -and [long]::TryParse($mem.Out, [ref]$memVal)) { $r.Mem = $memVal }
    $cv = Invoke-Tool $k @('compose', 'version', '--short') 15
    if ($cv.Code -ne 0 -or -not (Get-Version $cv.Out)) {
        $r.Part = 'compose'; $r.Problem = 'kiri compose does not work'; $r.Fix = 'kiri doctor   (it says what to run)'
        return @(2, $r)
    }
    if (Find-Tool 'kiri') { $r.Compose = 'kiri compose' } else { $r.Compose = "& '$k' compose" }
    $r.ComposeVer = Get-Version $cv.Out
    return @(0, $r)
}

function Probe-Docker {
    $r = New-Probe 'Docker'
    $d = Find-Tool 'docker'
    if (-not $d) {
        if ($DockerDesktopExe -and (Test-Path $DockerDesktopExe)) {
            $r.Problem = 'Docker Desktop is installed, docker is not on PATH (open a new terminal, or start Docker Desktop)'
            $r.Key = 'docker-start'
            return @(2, $r)
        }
        return @(1, $r)
    }
    $ctx = (Invoke-Tool $d @('context', 'show') 10).Out
    if (-not $ctx) { $ctx = 'default' }
    $info = Invoke-Tool $d @('info', '--format', '{{.OperatingSystem}}|{{.MemTotal}}|{{.ServerVersion}}') 20
    if ($info.Code -ne 0 -or $info.Out -notmatch '\|') {
        if ($DockerDesktopExe -and (Test-Path $DockerDesktopExe) -and $ctx -match '^(default|desktop-linux)$') {
            $r.Problem = "Docker Desktop is not running (context $ctx)"
            $r.Key = 'docker-start'
        } else {
            $r.Problem = "docker (context $ctx) reaches no engine: " + (Last-Line $info.Out)
            $r.Fix = 'start your engine (Docker Desktop, Kiri, ...) or pick one: docker context use NAME'
        }
        return @(2, $r)
    }
    $parts = (First-Line $info.Out).Split('|')
    $memVal = 0
    if ([long]::TryParse($parts[1], [ref]$memVal)) { $r.Mem = $memVal }
    $os = $parts[0]
    if ($os -match 'Docker Desktop') { $kind = 'Docker Desktop' }
    elseif ($os -match 'Kiri') { $kind = 'Kiri' }
    elseif ($os -match 'Rancher') { $kind = 'Rancher Desktop' }
    else { $kind = 'Docker Engine' }
    $r.Detail = "$kind $($parts[2]), context $ctx"
    $cv = Invoke-Tool $d @('compose', 'version', '--short') 15
    if ($cv.Code -eq 0 -and (Get-Version $cv.Out)) {
        $r.Compose = 'docker compose'; $r.ComposeVer = Get-Version $cv.Out
    } else {
        $dc = Find-Tool 'docker-compose'
        $v = ''
        if ($dc) { $v = Get-Version (Invoke-Tool $dc @('version', '--short') 15).Out }
        if ($v -and (Test-VersionGe $v '2')) {
            $r.Compose = 'docker-compose'; $r.ComposeVer = $v
        } else {
            $r.Part = 'compose'; $r.Key = 'compose'
            if ($v) { $r.Problem = "docker-compose $v is Compose v1; the app needs Compose v2" }
            else { $r.Problem = 'docker compose (Compose v2) is not installed' }
            return @(2, $r)
        }
    }
    # The Dockerfile uses RUN --mount=type=cache, which needs BuildKit (buildx).
    if ((Invoke-Tool $d @('buildx', 'version') 15).Code -ne 0) { $r.Buildx = $false }
    return @(0, $r)
}

function Probe-Podman {
    $r = New-Probe 'Podman'
    $p = Find-Tool 'podman'
    if (-not $p) { return @(1, $r) }
    $ver = Get-Version (Invoke-Tool $p @('--version') 10).Out
    $mem = Invoke-Tool $p @('info', '--format', '{{.Host.MemTotal}}') 30
    if ($mem.Code -ne 0 -or $mem.Out -notmatch '^\d+$') {
        if ($IsWin) {
            $r.Problem = "Podman $ver is installed, its machine is not running"; $r.Key = 'podman-machine'
        } else {
            $r.Problem = 'podman info fails: ' + (Last-Line $mem.Out); $r.Fix = 'podman info   (see the error above)'
        }
        return @(2, $r)
    }
    $r.Mem = [long]$mem.Out
    $r.Detail = "Podman $ver"
    $cv = Invoke-Tool $p @('compose', 'version') 30
    if ($cv.Code -ne 0 -or -not (Get-Version $cv.Out)) {
        $r.Part = 'compose'; $r.Problem = 'podman compose has no provider (docker-compose or podman-compose)'; $r.Key = 'compose'
        return @(2, $r)
    }
    $r.Compose = 'podman compose'; $r.ComposeVer = Get-Version $cv.Out
    return @(0, $r)
}

$script:EngineOk = $false
$script:EngineUsed = ''
$script:ComposeCmd = ''

function Check-Engine {
    Write-Heading 'Container engine (the demo: Postgres, the server and the web app)'
    if ($Engine -eq 'auto') { $candidates = @('kiri', 'docker', 'podman') } else { $candidates = @($Engine) }
    $broken = $null
    $brokenNames = @()
    foreach ($e in $candidates) {
        switch ($e) {
            'kiri'   { $res = Probe-Kiri }
            'docker' { $res = Probe-Docker }
            'podman' { $res = Probe-Podman }
        }
        $code = $res[0]; $r = $res[1]
        if ($code -eq 0) {
            $script:EngineOk = $true; $script:EngineUsed = $e; $script:ComposeCmd = $r.Compose
            Ok 'engine' $r.Detail
            Ok 'compose' "$($r.Compose) $($r.ComposeVer)"
            if ($e -eq 'kiri' -and -not (Find-Tool 'kiri')) {
                Warn-Manual 'kiri on PATH' "kiri is at $($r.Bin)" 'kiri setup'
            }
            if (-not $r.Buildx) {
                Warn-Manual 'buildx' 'docker buildx is missing; the image build needs BuildKit' 'update Docker Desktop, or install the buildx plugin'
            }
            if ($r.Mem -gt 0) {
                $gib = [Math]::Round($r.Mem / 1GB)
                if ($r.Mem -lt ($MemMinGiB * 1GB - 256MB)) {
                    Warn-Manual 'memory' "the engine has $gib GiB; building the Rust image wants $MemMinGiB+ GiB" 'give the engine more memory in its settings (Docker Desktop: Settings > Resources; WSL2: .wslconfig)'
                } else {
                    Ok 'memory' "$gib GiB for containers"
                }
            }
            break
        } elseif ($code -eq 2) {
            $brokenNames += $e
            if (-not $broken) { $broken = $r }
        }
    }
    if (-not $script:EngineOk) {
        if ($broken) {
            # A probe that names its own fix knows -Install cannot do it.
            if ($broken.Fix) { Miss-Manual $broken.Part $broken.Problem $broken.Fix }
            else { Miss $broken.Part $broken.Problem $broken.Key }
        } else {
            switch ($Engine) {
                'kiri'   { Miss-Manual 'engine' 'Kiri is not installed' 'install the Kiri app, then run: kiri setup' }
                'podman' { Miss 'engine' 'Podman is not installed' 'podman' }
                default {
                    if ($Engine -eq 'auto') { $what = 'no container engine (Kiri, Docker or Podman)' } else { $what = 'Docker is not installed' }
                    Miss 'engine' $what 'docker'
                    Write-Note ('or Podman: ' + (Get-Fix 'podman') + '; or the Kiri app')
                }
            }
        }
    } else {
        foreach ($b in $brokenNames) { Write-Note "($b is installed but does not work; $($script:EngineUsed) is used)" }
    }
}

function Test-PortInUse([int]$Port) {
    if (Get-Command Get-NetTCPConnection -ErrorAction SilentlyContinue) {
        $c = Get-NetTCPConnection -LocalPort $Port -State Listen -ErrorAction SilentlyContinue | Select-Object -First 1
        if ($c) {
            $proc = Get-Process -Id $c.OwningProcess -ErrorAction SilentlyContinue
            if ($proc) { return "$($proc.ProcessName) (pid $($c.OwningProcess))" }
            return 'a process'
        }
        return ''
    }
    try {
        $l = New-Object System.Net.Sockets.TcpListener([System.Net.IPAddress]::Any, $Port)
        $l.Start(); $l.Stop()
        return ''
    } catch {
        return 'a process'
    }
}

function Check-Host {
    Write-Heading 'This machine'
    if ($IsWin) {
        $osName = (Get-CimInstance Win32_OperatingSystem -ErrorAction SilentlyContinue).Caption
        if (-not $osName) { $osName = 'Windows ' + [Environment]::OSVersion.Version }
        Ok 'system' "$osName ($env:PROCESSOR_ARCHITECTURE)"
    } else {
        Ok 'system' ([Environment]::OSVersion.VersionString + '  (on macOS and Linux, install.sh is the supported script)')
    }
    try {
        $root = [System.IO.Path]::GetPathRoot($ScriptDir)
        $free = (New-Object System.IO.DriveInfo($root)).AvailableFreeSpace
        $gib = [Math]::Floor($free / 1GB)
        if ($gib -lt $DiskMinGiB) {
            Warn-Manual 'disk' "$gib GiB free; images and the Rust build need $DiskMinGiB+ GiB" 'free some disk space'
        } else {
            Ok 'disk' "$gib GiB free"
        }
    } catch { }
    $user = Test-PortInUse $DemoPort
    if ($user) {
        $cc = $script:ComposeCmd; if (-not $cc) { $cc = 'docker compose' }
        Warn-Manual "port $DemoPort" "in use by $user; the demo listens on $DemoPort" "stop it (or crew-juggle is already running: $cc ps)"
    } else {
        Ok "port $DemoPort" 'free'
    }
}

# -------- Development tools --------

function Find-Msvc {
    $vswhere = Join-Path ${env:ProgramFiles(x86)} 'Microsoft Visual Studio\Installer\vswhere.exe'
    if (-not (Test-Path $vswhere)) { return '' }
    foreach ($comp in @('Microsoft.VisualStudio.Component.VC.Tools.x86.x64', 'Microsoft.VisualStudio.Component.VC.Tools.ARM64')) {
        $r = Invoke-Tool $vswhere @('-latest', '-products', '*', '-requires', $comp, '-property', 'installationPath') 30
        if ($r.Code -eq 0 -and $r.Out) { return (First-Line $r.Out) }
    }
    return ''
}

function Find-Python {
    $candidates = @(
        @{ Exe = 'py'; Pre = @('-3') },
        @{ Exe = 'python'; Pre = @() },
        @{ Exe = 'python3'; Pre = @() }
    )
    foreach ($c in $candidates) {
        $p = Find-Tool $c.Exe
        if (-not $p) { continue }
        $v = Invoke-Tool $p ($c.Pre + @('--version')) 15
        if ($v.Code -eq 0 -and (Get-Version $v.Out)) {
            return @{ Path = $p; Pre = $c.Pre; Version = (Get-Version $v.Out); Name = (@($c.Exe) + $c.Pre) -join ' ' }
        }
    }
    return $null
}

function Check-Dev {
    Write-Heading 'Development tools (-Dev)'

    $git = Find-Tool 'git'
    if ($git) { Ok 'git' (Get-Version (Invoke-Tool $git @('--version')).Out) } else { Miss 'git' 'not installed' 'git' }

    $make = Find-Tool 'make'
    if ($make) {
        $mv = First-Line (Invoke-Tool $make @('--version')).Out
        if ($mv -match 'GNU') { Ok 'make' ((Get-Version $mv) + ' (GNU)') } else { Miss 'make' "make is not GNU make: $mv" 'make' }
    } else {
        Miss 'make' 'not installed' 'make'
    }

    if ($IsWin) {
        $bash = Find-Tool 'bash'
        $gitBash = Join-Path $env:ProgramFiles 'Git\bin\bash.exe'
        if ($bash -and $bash -notlike '*\System32\bash.exe') {
            Ok 'bash' $bash
        } elseif (Test-Path $gitBash) {
            Warn-Manual 'bash' "Git Bash is at $gitBash, not on PATH; the make recipes are POSIX shell" ('add ' + (Split-Path $gitBash) + ' to PATH, or run make from Git Bash')
        } else {
            Warn-Manual 'bash' 'no POSIX shell; the make recipes need one' ('install Git for Windows (' + (Get-WingetCmd $WingetIds['git']) + ') and run make from Git Bash, or use WSL2')
        }
        Write-Note 'make ci is tested on Linux and macOS; on Windows, WSL2 with ./install.sh --dev is the smoothest way to run it.'

        $msvc = Find-Msvc
        if ($msvc) { Ok 'MSVC' $msvc }
        else { Miss-Manual 'MSVC' 'no Visual C++ build tools (Rust links with them)' $MsvcFix }
    } else {
        $cc = Find-Tool 'cc'
        if ($cc) { Ok 'C compiler' (First-Line (Invoke-Tool $cc @('--version')).Out) } else { Miss-Manual 'C compiler' 'no cc' 'install a C compiler (./install.sh --dev --install)' }
    }

    $cmake = Find-Tool 'cmake'
    if ($cmake) { Ok 'cmake' (Get-Version (Invoke-Tool $cmake @('--version')).Out) }
    else { Warn 'cmake' 'not installed; some native crates build faster or only with it' 'cmake' }

    # Rust
    $cargoBin = Join-Path $HOME '.cargo\bin'
    if (-not $IsWin) { $cargoBin = Join-Path $HOME '.cargo/bin' }
    $rustup = Find-Tool 'rustup'
    if (-not $rustup -and (Test-Path $cargoBin)) {
        $env:Path = $cargoBin + [IO.Path]::PathSeparator + $env:Path
        $rustup = Find-Tool 'rustup'
        if ($rustup) { Warn-Manual 'cargo on PATH' "$cargoBin is not on PATH" 'open a new terminal (rustup adds it to PATH)' }
    }
    if ($rustup) {
        # rustup reads rust-toolchain.toml in this folder and would install the
        # pinned toolchain on any call: ask it from the temp folder, auto-install off.
        $oldAuto = $env:RUSTUP_AUTO_INSTALL
        $env:RUSTUP_AUTO_INSTALL = '0'
        $tmpDir = [IO.Path]::GetTempPath()
        Ok 'rustup' (Get-Version (Invoke-Tool $rustup @('--version') 30 $tmpDir).Out)
        $list = (Invoke-Tool $rustup @('toolchain', 'list') 30 $tmpDir).Out
        $env:RUSTUP_AUTO_INSTALL = $oldAuto
        if ($list -match ('(?m)^' + [regex]::Escape($RustChannel) + '-')) { Ok "Rust $RustChannel" 'installed (rust-toolchain.toml)' }
        else { Miss "Rust $RustChannel" 'the toolchain of rust-toolchain.toml is not installed' 'toolchain' }
    } elseif (Find-Tool 'cargo') {
        Miss 'rustup' "cargo is there, but without rustup; the project pins Rust $RustChannel" 'rust'
    } else {
        Miss 'rust' 'Rust (rustup) is not installed' 'rust'
    }

    # protoc, with the well-known types (google/protobuf/*.proto)
    $protoc = Find-Tool 'protoc'
    if ($protoc) {
        $pv = Get-Version (Invoke-Tool $protoc @('--version')).Out
        $tmp = Join-Path ([IO.Path]::GetTempPath()) ('cj-proto-' + [Guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tmp | Out-Null
        $proto = Join-Path $tmp 't.proto'
        [IO.File]::WriteAllText($proto, "syntax = `"proto3`";`nimport `"google/protobuf/timestamp.proto`";`nmessage T { google.protobuf.Timestamp t = 1; }`n")
        $res = Invoke-Tool $protoc @("-I$tmp", "--descriptor_set_out=$(Join-Path $tmp 't.pb')", $proto) 30
        Remove-Item -Recurse -Force $tmp -ErrorAction SilentlyContinue
        if ($res.Code -eq 0) { Ok 'protoc' "$pv, with the well-known types" }
        else { Miss-Manual 'protoc' "protoc $pv cannot find google/protobuf/*.proto (the well-known types)" "use the protoc-*-win64.zip of https://github.com/protocolbuffers/protobuf/releases, unpacked whole: bin\protoc.exe needs the include folder next to bin" }
    } else {
        Miss 'protoc' 'not installed (gears crates compile .proto files)' 'protoc'
    }

    # Node
    $node = Find-Tool 'node'
    if ($node) {
        $nv = Get-Version (Invoke-Tool $node @('--version')).Out
        if (Test-VersionGe $nv "$NodeMin") { Ok 'node' $nv } else { Miss 'node' "$nv; the web app needs Node $NodeMin+" 'node' }
        $npm = Find-Tool 'npm'
        if ($npm) { Ok 'npm' (Get-Version (Invoke-Tool $npm @('--version')).Out) } else { Miss 'npm' 'not installed' 'node' }
    } else {
        Miss 'node' "not installed (the web app needs Node $NodeMin+)" 'node'
    }

    # Python (the e2e suites)
    $py = Find-Python
    if ($py) {
        if (Test-VersionGe $py.Version $PythonMin) { Ok 'python' "$($py.Version) ($($py.Name))" }
        else { Miss 'python' "$($py.Version); the e2e suites need Python $PythonMin+" 'python' }
        $venv = Invoke-Tool $py.Path ($py.Pre + @('-c', 'import venv, ensurepip')) 30
        if ($venv.Code -eq 0) { Ok 'python venv' 'works' } else { Miss-Manual 'python venv' 'python -m venv will fail (no ensurepip)' 'repair or reinstall Python from python.org with pip and the standard library' }
        if ($IsWin -and -not (Find-Tool 'python3')) {
            Write-Note 'make calls python3; on Windows pass the name: make e2e PYTHON=python'
        }
    } else {
        Miss 'python' 'not installed (the e2e suites need it)' 'python'
    }

    # make e2e calls the docker CLI. make test-integration uses testcontainers,
    # which ignores docker contexts: it takes DOCKER_HOST or the default endpoint.
    if ($script:EngineOk) {
        $d = Find-Tool 'docker'
        if ($script:EngineUsed -eq 'docker' -or ($d -and (Invoke-Tool $d @('info') 20).Code -eq 0)) {
            Ok 'docker CLI' 'reaches an engine (make e2e uses it)'
        } elseif ($script:EngineUsed -eq 'podman') {
            Warn-Manual 'docker CLI' 'make e2e calls docker' 'install the docker CLI and point it at Podman (podman machine inspect shows the pipe)'
        } else {
            Warn-Manual 'docker CLI' 'make e2e calls docker' "kiri setup --use   (puts Kiri's docker on PATH and selects its context)"
        }
        if ($env:DOCKER_HOST) {
            Ok 'testcontainers' "DOCKER_HOST=$($env:DOCKER_HOST) (make test-integration)"
        } else {
            $ep = ''
            if ($d) { $ep = First-Line (Invoke-Tool $d @('context', 'inspect', '--format', '{{.Endpoints.docker.Host}}') 15).Out }
            $defaults = @('npipe:////./pipe/docker_engine', 'unix:///var/run/docker.sock')
            if ($script:EngineUsed -eq 'docker' -and $defaults -contains $ep) {
                Ok 'testcontainers' "$ep (make test-integration)"
            } else {
                if (-not $ep) { $ep = '<your engine endpoint>' }
                Warn-Manual 'testcontainers' 'make test-integration may not find the engine (it ignores docker contexts)' "set DOCKER_HOST=$ep"
            }
        }
    }
}

# -------- Install --------

function Update-PathFromRegistry {
    if (-not $IsWin) { return }
    $machine = [Environment]::GetEnvironmentVariable('Path', 'Machine')
    $user = [Environment]::GetEnvironmentVariable('Path', 'User')
    $env:Path = ($machine, $user, (Join-Path $HOME '.cargo\bin')) -join ';'
}

function Confirm-Run([string]$Question) {
    if ($Yes) { return $true }
    if ([Console]::IsInputRedirected) {
        [Console]::Error.WriteLine('Not run: no terminal to ask on. Run again with -Yes to install without asking.')
        return $false
    }
    $a = Read-Host "$Question [y/N]"
    return ($a -match '^(y|yes)$')
}

# Returns 0 when it ran commands, 1 when one failed, 3 when it ran nothing.
function Invoke-Install {
    Write-Heading 'Install'
    if (-not $IsWin) {
        Write-Host '  -Install works on Windows only. On macOS and Linux: ./install.sh --install'
        return 3
    }
    if (-not $HasWinget) {
        Write-Host '  winget is needed to install: get "App Installer" from the Microsoft Store. Or use the fix lines above.'
        return 3
    }
    $cmds = New-Object System.Collections.ArrayList
    foreach ($k in $script:ToInstall) {
        switch ($k) {
            'toolchain'      { [void]$cmds.Add(@{ Show = 'rustup toolchain install'; Kind = 'rustup' }) }
            'docker-start'   { [void]$cmds.Add(@{ Show = "start Docker Desktop"; Kind = 'docker-start' }) }
            'podman-machine' { [void]$cmds.Add(@{ Show = 'podman machine init; podman machine start'; Kind = 'podman-machine' }) }
            default {
                if ($WingetIds.ContainsKey($k)) {
                    $id = $WingetIds[$k]
                    [void]$cmds.Add(@{ Show = (Get-WingetCmd $id); Kind = 'winget'; Id = $id })
                    if ($k -eq 'rust') { [void]$cmds.Add(@{ Show = 'rustup toolchain install'; Kind = 'rustup' }) }
                    if ($k -eq 'docker') { [void]$cmds.Add(@{ Show = 'start Docker Desktop'; Kind = 'docker-start' }) }
                    if ($k -eq 'podman') { [void]$cmds.Add(@{ Show = 'podman machine init; podman machine start'; Kind = 'podman-machine' }) }
                }
            }
        }
    }
    if ($cmds.Count -eq 0) {
        Write-Host '  Nothing here can be installed automatically. Do it yourself:'
        foreach ($m in $script:Manual) { Write-Host "    $m" }
        return 3
    }
    Write-Host '  These commands will run:'
    foreach ($c in $cmds) { Write-Host "    $($c.Show)" }
    if ($script:Manual.Count -gt 0) {
        Write-Host '  Not done by -Install (do it yourself):'
        foreach ($m in $script:Manual) { Write-Host "    $m" }
    }
    if (-not (Confirm-Run '  Run them?')) { Write-Host '  Nothing installed.'; return 3 }

    $failed = $false
    foreach ($c in $cmds) {
        Write-Host ('$ ' + $c.Show)
        switch ($c.Kind) {
            'winget' {
                & winget install --id $c.Id -e --accept-source-agreements --accept-package-agreements | Out-Host
                # -1978335189: already installed, no newer version.
                if ($LASTEXITCODE -ne 0 -and $LASTEXITCODE -ne -1978335189) { $failed = $true; Write-Host "  failed (exit $LASTEXITCODE)" }
                Update-PathFromRegistry
            }
            'rustup' {
                Update-PathFromRegistry
                $r = Find-Tool 'rustup'
                if ($r) { & $r toolchain install | Out-Host; if ($LASTEXITCODE -ne 0) { $failed = $true } }
                else { $failed = $true; Write-Host '  rustup is not on PATH yet: open a new terminal and run: rustup toolchain install' }
            }
            'docker-start' {
                if (Test-Path $DockerDesktopExe) { Start-Process $DockerDesktopExe; Write-Host '  Docker Desktop is starting; the first start can take a minute.' }
                else { Write-Host '  Docker Desktop is not installed where expected; start it from the Start menu.' }
            }
            'podman-machine' {
                $p = Find-Tool 'podman'
                if ($p) { & $p machine init 2>$null | Out-Host; & $p machine start | Out-Host; if ($LASTEXITCODE -ne 0) { $failed = $true } }
                else { $failed = $true; Write-Host '  podman is not on PATH yet: open a new terminal and run: podman machine init; podman machine start' }
            }
        }
    }
    if ($failed) { return 1 }
    return 0
}

# -------- Main --------

$mode = 'run'; if ($Dev) { $mode = 'run + dev' }
if ($AfterInstall) { $mode += ', after install' }
if ($UseColor) { Write-Host 'crew-juggle prerequisites' -ForegroundColor White -NoNewline } else { Write-Host 'crew-juggle prerequisites' -NoNewline }
Write-Host "  ($mode)"

Check-Engine
Check-Host
if ($Dev) { Check-Dev }

$installTried = $false
if ($Install -and -not $AfterInstall -and $script:ToInstall.Count -gt 0) {
    $installTried = $true
    $rc = Invoke-Install
    if ($rc -ne 3) {
        Write-Host ''
        $env:CJ_AFTER_INSTALL = '1'
        $again = @{ Engine = $Engine }
        if ($Dev) { $again['Dev'] = $true }
        & $PSCommandPath @again
        $code = $LASTEXITCODE
        Remove-Item Env:\CJ_AFTER_INSTALL -ErrorAction SilentlyContinue
        exit $code
    }
}

Write-Heading 'Summary'
$again = ''
if ($Dev) { $again += ' -Dev' }
if ($Engine -ne 'auto') { $again += " -Engine $Engine" }
if ($script:NMiss -gt 0) {
    $msg = "  $($script:NMiss) missing, $($script:NWarn) warning(s)."
    if (-not $installTried -and -not $AfterInstall -and $script:ToInstall.Count -gt 0) {
        $msg += " Install them: .\install.ps1$again -Install"
    } else {
        $msg += ' See the fix lines above.'
    }
    Write-Host $msg
    exit 1
}
$ready = '  Ready'
if ($script:NWarn -gt 0) { $ready += " ($($script:NWarn) warning(s))" }
Write-Host ($ready + '.')
Write-Host "  Start the demo:  $($script:ComposeCmd) up   then open http://localhost:$DemoPort"
if ($script:ComposeCmd -ne 'docker compose' -and (Find-Tool 'make')) {
    Write-Host "  With make:       make run COMPOSE=`"$($script:ComposeCmd)`""
}
if ($Dev) {
    if ($IsWin) { Write-Host '  Develop:         make help; for make ci (e2e uses a POSIX venv), WSL2 with ./install.sh --dev' }
    else { Write-Host '  Develop:         make help; make ci runs what CI runs' }
}
else { Write-Host '  To develop too:  .\install.ps1 -Dev' }
exit 0
