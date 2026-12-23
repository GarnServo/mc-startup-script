#requires -Version 5.1
<#
    mc-startup-script core
    ---------------------------------------------------------------
    This file is bootstrapped and invoked by START.bat. It should
    not normally be run standalone, though it will work if you set
    $ScriptRoot manually below.

    Repo: https://github.com/GarnServo/mc-startup-script
#>

$ErrorActionPreference = 'Stop'
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
$CoreVersion = 'v2.5.0'
$ConfigVersion = 3
$RepoSlug = 'GarnServo/mc-startup-script'
$UserAgent = "mc-startup-script/$($CoreVersion.TrimStart('v'))"

$ScriptRoot = Split-Path -Parent $PSCommandPath           # ...\config
$ServerRoot = Split-Path -Parent $ScriptRoot               # server root, one level up
$ConfigPath = Join-Path $ScriptRoot 'StartupScript.json'
$JavaRequirementsCachePath = Join-Path $ScriptRoot 'JavaRequirements.json'
Set-Location $ServerRoot
Remove-Variable ScriptRoot

#region Helpers

function Write-Good { param($Message) Write-Host $Message -ForegroundColor Green }
function Write-Warn2 { param($Message) Write-Host $Message -ForegroundColor Yellow }
function Write-Bad { param($Message) Write-Host $Message -ForegroundColor Red }
function Write-Rule { Write-Host ('-' * 64) -ForegroundColor DarkGray }
function Write-Section {
    param([string]$Title, [string]$Subtitle)
    Write-Host ""
    Write-Host ("  {0}" -f $Title.ToUpper()) -ForegroundColor Cyan
    if ($Subtitle) { Write-Host ("  {0}" -f $Subtitle) -ForegroundColor DarkGray }
    Write-Rule
}
function Write-Brand {
    param([string]$Title = 'MINECRAFT SERVER CONTROL')
    Clear-Host
    Write-Host ""
    Write-Host ("  {0}" -f $Title) -ForegroundColor Cyan
    Write-Host ("  mc-startup-script {0}" -f $CoreVersion) -ForegroundColor DarkGray
    Write-Rule
}
function Write-StatusRow {
    param([string]$Label, [string]$Value, [ConsoleColor]$Color = [ConsoleColor]::White)
    Write-Host ("  {0,-16}" -f $Label) -ForegroundColor DarkGray -NoNewline
    Write-Host $Value -ForegroundColor $Color
}
function Read-YesNo {
    param([string]$Prompt, [bool]$Default = $false)
    $hint = if ($Default) { '[Y/n]' } else { '[y/N]' }
    $answer = Read-Host ("  {0} {1}" -f $Prompt, $hint)
    if ([string]::IsNullOrWhiteSpace($answer)) { return $Default }
    return $answer.Trim() -match '^(?i:y|yes)$'
}
function Read-Choice {
    param([string]$Prompt, [string[]]$Options, [int]$Default = 0)
    for ($i = 0; $i -lt $Options.Count; $i++) {
        Write-Host ("    [{0}] {1}{2}" -f ($i + 1), $Options[$i], $(if ($i -eq $Default) { '  (default)' } else { '' })) -ForegroundColor White
    }
    while ($true) {
        $raw = Read-Host ("  {0} [1-{1}]" -f $Prompt, $Options.Count)
        if ([string]::IsNullOrWhiteSpace($raw)) { return $Default }
        if ($raw -match '^\s*\d{1,3}\s*$' -and [int]$raw -ge 1 -and [int]$raw -le $Options.Count) { return [int]$raw - 1 }
        Write-Warn2 "  Enter a number from 1 to $($Options.Count)."
    }
}
# Single source of truth for how an exit code is described, so the console
# output and the Discord webhook never disagree with each other.
function Get-ExitState {
    param([int]$ExitCode)
    if ($ExitCode -eq 0) {
        return [PSCustomObject]@{
            Label = 'stopped normally'; Message = 'The server has stopped normally.'; Color = [ConsoleColor]::Green
            Icon = [string][char]0x26AA; Title = 'Server stopped'; EmbedColor = 9807270
        }
    }
    return [PSCustomObject]@{
        Label = 'crashed'; Message = 'The server has crashed.'; Color = [ConsoleColor]::Red
        Icon = [char]::ConvertFromUtf32(0x1F534); Title = 'Server crashed'; EmbedColor = 15548997
    }
}

# Counts down, and returns $true at once if a key is pressed. KeyAvailable
# throws when input is redirected, so unattended runs just wait.
function Wait-ForKeyPress {
    param([int]$Seconds, [string]$Label)
    try { while ([Console]::KeyAvailable) { [void][Console]::ReadKey($true) } } catch {}
    for ($remaining = $Seconds; $remaining -gt 0; $remaining--) {
        Write-Host ("`r  {0} in {1,2}s. Press any key for the menu. " -f $Label, $remaining) -ForegroundColor Yellow -NoNewline
        for ($i = 0; $i -lt 10; $i++) {
            $pressed = $false
            try {
                if ([Console]::KeyAvailable) { [void][Console]::ReadKey($true); $pressed = $true }
            }
            catch {}
            if ($pressed) { Write-Host ""; return $true }
            Start-Sleep -Milliseconds 100
        }
    }
    Write-Host ""
    return $false
}

function Get-GcLabel {
    param([string]$JvmFlags)
    if (-not $JvmFlags) { return 'JVM default' }
    if ($JvmFlags -match 'UseZGC') { return 'ZGC' }
    if ($JvmFlags -match 'UseG1GC') { return 'G1GC' }
    if ($JvmFlags -match 'UseShenandoahGC') { return 'Shenandoah' }
    return 'Custom'
}
function Show-ServerDashboard {
    param($Config, [int]$RestartCount, [int]$JavaMajor)
    Write-Brand
    Write-Host "  SERVER STATUS" -ForegroundColor Cyan
    Write-Rule
    Write-StatusRow 'Server' $Config.serverJar
    Write-StatusRow 'Type' ("{0}{1}" -f $Config.serverType, $(if ($Config.mcVersion) { "  |  MC $($Config.mcVersion)" } else { '' }))
    Write-StatusRow 'Memory' "$($Config.iniRam) initial  |  $($Config.maxRam) max"
    Write-StatusRow 'Java' ("Java {0}" -f $JavaMajor)
    Write-StatusRow 'GC' (Get-GcLabel -JvmFlags $Config.jvmFlags)
    Write-StatusRow 'Auto-restart' $(if ($Config.autoRestart) { 'Enabled' } else { 'Ask on exit' }) $(if ($Config.autoRestart) { 'Green' } else { 'Yellow' })
    Write-StatusRow 'Restarts' $RestartCount
    Write-Host ""
    Write-Host "  Launching server..." -ForegroundColor Green
    Write-Host "  Server output will appear below." -ForegroundColor DarkGray
    Write-Host ""
}

# Compare version numbers numerically so v1.10.0 sorts after v1.9.0.
function Compare-ScriptVersion {
    param([string]$A, [string]$B)
    $an = ($A.TrimStart('v') -split '\.') | ForEach-Object { [int]($_ -replace '\D', '0') }
    $bn = ($B.TrimStart('v') -split '\.') | ForEach-Object { [int]($_ -replace '\D', '0') }
    $len = [Math]::Max($an.Count, $bn.Count)
    for ($i = 0; $i -lt $len; $i++) {
        $x = if ($i -lt $an.Count) { $an[$i] } else { 0 }
        $y = if ($i -lt $bn.Count) { $bn[$i] } else { 0 }
        if ($x -gt $y) { return 1 }
        if ($x -lt $y) { return -1 }
    }
    return 0
}
#endregion

#region Minecraft and Java requirements
# Used when Mojang metadata is unavailable. Keep this for older installs and
# unusual server versions that are not present in the official manifest.
function Get-FallbackJavaMajor {
    param([string]$McVersion)
    if (-not $McVersion) { return $null }
    $parts = ($McVersion -split '\.') | ForEach-Object { [int]($_ -replace '\D', '0') }
    while ($parts.Count -lt 3) { $parts += 0 }
    $maj, $min, $pat = $parts[0], $parts[1], $parts[2]

    # Year-based releases.
    if ($maj -ge 26) { return 25 }

    # Older 1.x releases.
    if ($maj -eq 1 -and $min -ge 21) { return 21 }
    if ($maj -eq 1 -and $min -eq 20 -and $pat -ge 5) { return 21 }
    if ($maj -eq 1 -and $min -eq 20) { return 17 }
    if ($maj -eq 1 -and $min -eq 19) { return 17 }
    if ($maj -eq 1 -and $min -eq 18) { return 17 }
    if ($maj -eq 1 -and $min -eq 17) { return 17 }
    return 8
}

# Newest Java that older servers are known to run on. $null means no limit.
# Only drives a warning, because some builds do run on newer Java.
function Get-MaxJavaMajor {
    param([string]$McVersion, [string]$ServerJar)
    if ($McVersion -notmatch '^1\.(\d+)') { return $null }
    $minor = [int]$Matches[1]
    if ($minor -ge 17) { return $null }
    if ($ServerJar -notmatch '(?i)forge') { return 16 }
    if ($minor -le 12) { return 8 }
    return 11
}

function Get-RequiredJavaMajor {
    param([string]$McVersion)
    if (-not $McVersion) { return $null }

    try {
        $cache = @()
        if (Test-Path $JavaRequirementsCachePath) {
            # Windows PowerShell emits a JSON array as one object, so assign it
            # before filtering. Entries without a version are from that old bug.
            $parsed = Get-Content $JavaRequirementsCachePath -Raw | ConvertFrom-Json
            $cache = @($parsed | Where-Object { $_.version })
            $cached = $cache | Where-Object { $_.version -eq $McVersion } | Select-Object -First 1
            if ($cached -and [int]$cached.majorVersion -gt 0) { return [int]$cached.majorVersion }
        }

        $manifest = Invoke-RestMethod -Uri 'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json' -TimeoutSec 8
        $entry = $manifest.versions | Where-Object { $_.id -eq $McVersion } | Select-Object -First 1
        if ($entry -and $entry.url) {
            $metadata = Invoke-RestMethod -Uri $entry.url -TimeoutSec 8
            if ($metadata.javaVersion.majorVersion) {
                $cache = @($cache | Where-Object { $_.version -ne $McVersion })
                $cache += [PSCustomObject]@{
                    version      = $McVersion
                    majorVersion = [int]$metadata.javaVersion.majorVersion
                    checkedAt    = (Get-Date).ToUniversalTime().ToString('o')
                }
                $cache | ConvertTo-Json -Depth 4 | Set-Content -Path $JavaRequirementsCachePath -Encoding UTF8
                return [int]$metadata.javaVersion.majorVersion
            }
        }
    }
    catch {
        # A network failure should never prevent a known version from starting.
    }

    return Get-FallbackJavaMajor -McVersion $McVersion
}
#endregion

#region Server detection

function Find-CandidateJars {
    Get-ChildItem -Path $ServerRoot -Filter '*.jar' -File |
    Where-Object { $_.Name -notmatch '(?i)installer' } |
    Sort-Object LastWriteTime -Descending
}

# Read version.json without extracting the whole jar.
function Get-McVersionFromJar {
    param([string]$JarPath)
    try {
        Add-Type -AssemblyName System.IO.Compression.FileSystem -ErrorAction SilentlyContinue
        $zip = [System.IO.Compression.ZipFile]::OpenRead($JarPath)
        try {
            $entry = $zip.Entries | Where-Object { $_.FullName -eq 'version.json' }
            if (-not $entry) { return $null }
            $reader = New-Object System.IO.StreamReader($entry.Open())
            $json = $reader.ReadToEnd() | ConvertFrom-Json
            $reader.Close()
            return $json.id
        }
        finally { $zip.Dispose() }
    }
    catch { return $null }
}

# Modern Forge and NeoForge installs have no runnable jar. They launch from an
# argument file in libraries, and run.bat names the active one.
function Get-ForgeInstall {
    if (-not (Test-Path (Join-Path $ServerRoot 'user_jvm_args.txt'))) { return $null }
    $argFiles = @(Get-ChildItem -Path (Join-Path $ServerRoot 'libraries') -Filter 'win_args.txt' -File -Recurse -ErrorAction SilentlyContinue)
    if ($argFiles.Count -eq 0) { return $null }

    $active = $null
    $runBat = Join-Path $ServerRoot 'run.bat'
    if (Test-Path $runBat) {
        $runText = ([string](Get-Content $runBat -Raw)).Replace('/', '\')
        $prefixLength = $ServerRoot.TrimEnd('\').Length + 1
        $active = $argFiles | Where-Object { $runText.Contains($_.FullName.Substring($prefixLength)) } | Select-Object -First 1
    }
    if (-not $active) {
        # Pad the numbers so 47.10.0 sorts above 47.2.0.
        $active = $argFiles | Sort-Object { [regex]::Replace($_.Directory.Name, '\d+', { param($m) $m.Value.PadLeft(8, '0') }) } -Descending | Select-Object -First 1
    }

    $loader = if ($active.FullName -match '\\neoforged\\') { 'NeoForge' } else { 'Forge' }
    return @{ Type = 'forge'; ArgFile = $active.FullName; Name = "$loader $($active.Directory.Name)" }
}

function Get-ServerType {
    param([string]$JarPath)
    if ((Split-Path -Leaf $JarPath) -match '(?i)^fabric-server') {
        return @{ Type = 'fabric'; ArgFile = $null }
    }
    return @{ Type = 'plain'; ArgFile = $null }
}

# NeoForge encodes the Minecraft version: 21.1.77 is 1.21.1, 26.1.2.5 is 26.1.2.
function ConvertFrom-NeoForgeVersion {
    param([string]$Version)
    if ($Version -notmatch '^(\d+)\.(\d+)\.(\d+)') { return $null }
    $parts = if ([int]$Matches[1] -ge 26) { @($Matches[1], $Matches[2], $Matches[3]) } else { @('1', $Matches[1], $Matches[2]) }
    if ($parts[2] -eq '0') { $parts = $parts[0..1] }
    return $parts -join '.'
}

function Get-DetectedMcVersion {
    param($ServerType, [string]$JarPath)
    return (Get-McVersionDetection -ServerType $ServerType -JarPath $JarPath).Version
}

function Get-McVersionDetection {
    param($ServerType, [string]$JarPath)
    switch ($ServerType.Type) {
        'plain' {
            $v = Get-McVersionFromJar -JarPath $JarPath
            if ($v) { return [PSCustomObject]@{ Version = $v; Source = 'metadata' } }
            # Fall back to the jar filename when version.json is unavailable.
            if ((Split-Path -Leaf $JarPath) -match '(\d+\.\d+(\.\d+)?)') {
                return [PSCustomObject]@{ Version = $Matches[1]; Source = 'filename' }
            }
            return [PSCustomObject]@{ Version = $null; Source = 'unknown' }
        }
        'fabric' {
            if ((Split-Path -Leaf $JarPath) -match 'mc\.(\d+\.\d+(\.\d+)?)') {
                return [PSCustomObject]@{ Version = $Matches[1]; Source = 'filename' }
            }
            # fabric-server-launch.jar starts the vanilla jar beside it.
            $vanillaJar = 'server.jar'
            $properties = Join-Path $ServerRoot 'fabric-server-launcher.properties'
            if ((Test-Path $properties) -and ([string](Get-Content $properties -Raw)) -match '(?m)^\s*serverJar\s*=\s*(.+?)\s*$') { $vanillaJar = $Matches[1] }
            $v = Get-McVersionFromJar -JarPath (Join-Path $ServerRoot $vanillaJar)
            if ($v) { return [PSCustomObject]@{ Version = $v; Source = 'metadata' } }
            return [PSCustomObject]@{ Version = $null; Source = 'unknown' }
        }
        'forge' {
            $folder = Split-Path -Leaf (Split-Path -Parent $ServerType.ArgFile)
            # Forge folders start with the Minecraft version: 1.20.1-47.2.0.
            if ($folder -match '^(\d+\.\d+(\.\d+)?)-\d') {
                return [PSCustomObject]@{ Version = $Matches[1]; Source = 'argfile' }
            }
            $v = ConvertFrom-NeoForgeVersion $folder
            return [PSCustomObject]@{ Version = $v; Source = $(if ($v) { 'argfile' } else { 'unknown' }) }
        }
    }
    return [PSCustomObject]@{ Version = $null; Source = 'unknown' }
}
#endregion

#region Downloads

function Invoke-Api {
    param([string]$Url)
    # Assigning first makes Windows PowerShell return arrays item by item.
    $response = Invoke-RestMethod -Uri $Url -UserAgent $UserAgent -TimeoutSec 15
    return $response
}

# Downloads to a .part file, and only moves it into place once the hash matches.
function Save-Download {
    param([string]$Url, [string]$Path, [string]$Hash, [string]$Algorithm = 'SHA256', [long]$Size)
    $partial = "$Path.part"
    $sizeLabel = if ($Size) { " ($([Math]::Round($Size / 1MB))M)" } else { '' }
    Write-Host "  Downloading $(Split-Path -Leaf $Path)$sizeLabel..." -ForegroundColor DarkGray
    $ProgressPreference = 'SilentlyContinue'   # the progress bar slows Windows PowerShell downloads
    try {
        Invoke-WebRequest -Uri $Url -OutFile $partial -UseBasicParsing -UserAgent $UserAgent
        if ($Hash -and (Get-FileHash -Path $partial -Algorithm $Algorithm).Hash -ne $Hash) {
            throw "$(Split-Path -Leaf $Path) failed its checksum, so it was discarded."
        }
        Move-Item -Path $partial -Destination $Path -Force
    }
    finally { if (Test-Path $partial) { Remove-Item $partial -Force } }
}

# Release versions of Minecraft that a project supports, newest first.
function Get-InstallableVersions {
    param([string]$Project)
    $versions = switch ($Project) {
        'Paper' { (Invoke-Api 'https://fill.papermc.io/v3/projects/paper').versions.PSObject.Properties | ForEach-Object { $_.Value } }
        'Fabric' { Invoke-Api 'https://meta.fabricmc.net/v2/versions/game' | Where-Object { $_.stable } | ForEach-Object { $_.version } }
        'NeoForge' { Get-NeoForgeVersions | ForEach-Object { ConvertFrom-NeoForgeVersion $_ } }
        'Vanilla' { (Invoke-Api 'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json').versions | Where-Object { $_.type -eq 'release' } | ForEach-Object { $_.id } }
    }
    return $versions | Where-Object { $_ -match '^\d+(\.\d+)+$' } | Select-Object -Unique
}

function Get-NeoForgeVersions {
    $list = @((Invoke-Api 'https://maven.neoforged.net/api/maven/versions/releases/net/neoforged/neoforge').versions)
    [array]::Reverse($list)
    return $list
}

# The newest build for a Minecraft version, and whether its project calls it stable.
function Get-ServerBuild {
    param([string]$Project, [string]$McVersion)
    switch ($Project) {
        'Paper' {
            $build = Invoke-Api "https://fill.papermc.io/v3/projects/paper/versions/$McVersion/builds/latest"
            $file = $build.downloads.'server:default'
            return @{ Url = $file.url; File = $file.name; Hash = $file.checksums.sha256; Algorithm = 'SHA256'; Size = $file.size; Stable = ($build.channel -in 'STABLE', 'RECOMMENDED') }
        }
        'Fabric' {
            $loader = (Invoke-Api 'https://meta.fabricmc.net/v2/versions/loader' | Where-Object { $_.stable } | Select-Object -First 1).version
            $installer = (Invoke-Api 'https://meta.fabricmc.net/v2/versions/installer' | Where-Object { $_.stable } | Select-Object -First 1).version
            # Fabric builds this jar on request and publishes no checksum for it.
            return @{ Url = "https://meta.fabricmc.net/v2/versions/loader/$McVersion/$loader/$installer/server/jar"; File = "fabric-server-mc.$McVersion-loader.$loader-launcher.$installer.jar"; Stable = $true }
        }
        'NeoForge' {
            $builds = @(Get-NeoForgeVersions | Where-Object { (ConvertFrom-NeoForgeVersion $_) -eq $McVersion })
            $version = @($builds | Where-Object { $_ -match '^[\d.]+$' }) + $builds | Select-Object -First 1
            $url = "https://maven.neoforged.net/releases/net/neoforged/neoforge/$version/neoforge-$version-installer.jar"
            $hash = ([string](Invoke-Api "$url.sha256")).Trim()
            if ($hash -notmatch '^[0-9a-fA-F]{64}$') { throw 'NeoForge did not return a checksum for its installer.' }
            return @{ Url = $url; File = "neoforge-$version-installer.jar"; Hash = $hash; Algorithm = 'SHA256'; Stable = ($version -match '^[\d.]+$') }
        }
        'Vanilla' {
            $entry = (Invoke-Api 'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json').versions | Where-Object { $_.id -eq $McVersion } | Select-Object -First 1
            $file = (Invoke-Api $entry.url).downloads.server
            if (-not $file) { throw "Mojang has no server download for Minecraft $McVersion." }
            return @{ Url = $file.url; File = "minecraft_server.$McVersion.jar"; Hash = $file.sha1; Algorithm = 'SHA1'; Size = $file.size; Stable = $true }
        }
    }
}

# Asks what to install and installs it. Returns a server like Select-Server
# does, or $null if the user cancels or the download fails.
function Install-Server {
    param([string]$CurrentVersion)
    $projects = 'Paper', 'Fabric', 'NeoForge', 'Vanilla'
    $choice = Read-Choice -Prompt 'Which kind?' -Options @(
        'Paper - faster than vanilla, supports plugins'
        'Fabric - mods'
        'NeoForge - mods and most large modpacks'
        'Vanilla - the official Mojang server'
        'Cancel'
    )
    if ($choice -eq 4) { return $null }
    $project = $projects[$choice]

    try {
        Write-Host "  Checking available versions..." -ForegroundColor DarkGray
        $versions = @(Get-InstallableVersions -Project $project)
        if ($versions.Count -eq 0) { throw "No $project versions were found." }

        # Suggest the newest version that has a stable build.
        $default = $versions[0]
        foreach ($version in ($versions | Select-Object -First 6)) {
            if ((Get-ServerBuild -Project $project -McVersion $version).Stable) { $default = $version; break }
        }
        Write-Host "  Newest: $(($versions | Select-Object -First 8) -join ', ')" -ForegroundColor DarkGray
        do {
            $mcVersion = ([string](Read-Host "  Minecraft version [$default]")).Trim()
            if (-not $mcVersion) { $mcVersion = $default }
            $known = $versions -contains $mcVersion
            if (-not $known) { Write-Warn2 "  $project has no server for Minecraft '$mcVersion'." }
        } while (-not $known)

        if ($CurrentVersion -and (Compare-ScriptVersion $mcVersion $CurrentVersion) -lt 0) {
            Write-Warn2 "  That is older than your current $CurrentVersion. Older versions can damage or refuse newer worlds."
            if (-not (Read-YesNo -Prompt 'Continue anyway?' -Default $false)) { return $null }
        }

        $build = Get-ServerBuild -Project $project -McVersion $mcVersion
        if (-not $build.Stable) {
            Write-Warn2 "  $project only has experimental builds for $mcVersion so far."
            if (-not (Read-YesNo -Prompt 'Use an experimental build?' -Default $false)) { return $null }
        }
        $path = Join-Path $ServerRoot $build.File
        if ($project -eq 'NeoForge') {
            $java = Resolve-Java -McVersion $mcVersion -ServerJar $build.File
            Save-Download -Url $build.Url -Path $path -Hash $build.Hash -Algorithm $build.Algorithm
            Write-Host "  Running the NeoForge installer. This can take a few minutes..." -ForegroundColor DarkGray
            & $java.Path -jar $build.File --installServer | Out-Host
            if ($LASTEXITCODE -ne 0) { throw "The NeoForge installer failed with exit code $LASTEXITCODE." }
            Remove-Item $path -Force
            $forge = Get-ForgeInstall
            if (-not $forge) { throw 'The NeoForge installer finished, but no installation was found.' }
            Write-Good "  $($forge.Name) installed"
            return @{ Name = $forge.Name; Type = $forge }
        }

        Save-Download -Url $build.Url -Path $path -Hash $build.Hash -Algorithm $build.Algorithm -Size $build.Size
        Write-Good "  $($build.File) installed"
        return @{ Name = $build.File; Type = (Get-ServerType -JarPath $path) }
    }
    catch {
        Write-Bad "  Could not install the server: $($_.Exception.Message)"
        return $null
    }
}

# Puts a portable Java in config\java, so it needs no admin rights and does not
# touch other programs. Returns the java.exe path, or $null on failure.
function Install-Java {
    param([int]$Major)
    if ($Major -eq 16) { $Major = 17 }   # Temurin has no Java 16, and 17 runs the same servers
    $javaRoot = Join-Path (Split-Path -Parent $ConfigPath) 'java'
    $zipPath = Join-Path $javaRoot "java-$Major.zip"
    $staging = Join-Path $javaRoot "java-$Major.new"
    try {
        $release = Invoke-Api "https://api.adoptium.net/v3/assets/latest/$Major/hotspot?architecture=x64&image_type=jre&os=windows&vendor=eclipse" | Select-Object -First 1
        if (-not $release) { throw "Eclipse Temurin has no Java $Major download for Windows." }
        $package = $release.binary.package
        [void](New-Item -ItemType Directory -Path $javaRoot -Force)
        Save-Download -Url $package.link -Path $zipPath -Hash $package.checksum -Size $package.size

        if (Test-Path $staging) { Remove-Item $staging -Recurse -Force }
        Add-Type -AssemblyName System.IO.Compression.FileSystem
        [System.IO.Compression.ZipFile]::ExtractToDirectory($zipPath, $staging)
        $folder = Get-ChildItem $staging -Directory | Select-Object -First 1
        $target = Join-Path $javaRoot $folder.Name
        if (-not (Test-Path $target)) { Move-Item $folder.FullName $target }
        return Join-Path $target 'bin\java.exe'
    }
    catch {
        Write-Bad "  Could not install Java: $($_.Exception.Message)"
        return $null
    }
    finally {
        foreach ($leftover in $zipPath, $staging) { if (Test-Path $leftover) { Remove-Item $leftover -Recurse -Force } }
    }
}
#endregion

#region Java runtime discovery

function Get-JavaMajorVersion {
    param([string]$JavaExe)
    try {
        # Java writes its version to stderr; capture it without PowerShell's
        # native-command error conversion.
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $JavaExe
        $psi.Arguments = '-version'
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $process = New-Object System.Diagnostics.Process
        $process.StartInfo = $psi
        [void]$process.Start()
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        $process.Dispose()
        $out = "$stdout`n$stderr"
        if ($out -match 'version "(\d+)(\.(\d+))?') {
            $first = [int]$Matches[1]
            if ($first -eq 1 -and $Matches[3]) { return [int]$Matches[3] }  # old "1.8.0_xxx" style
            return $first
        }
    }
    catch {}
    return $null
}

function Find-InstalledJavaRuntimes {
    $candidates = New-Object System.Collections.Generic.List[string]

    # Check PATH and JAVA_HOME first.
    $onPath = Get-Command java -ErrorAction SilentlyContinue
    if ($onPath) { $candidates.Add($onPath.Source) }

    if ($env:JAVA_HOME) {
        $p = Join-Path $env:JAVA_HOME 'bin\java.exe'
        if (Test-Path $p) { $candidates.Add($p) }
    }

    # Scan common install roots without relying on vendor names.
    $roots = @(
        (Join-Path (Split-Path -Parent $ConfigPath) "java"),   # installed by this script
        "$env:ProgramFiles",
        "${env:ProgramFiles(x86)}",
        "$env:LocalAppData\Programs",
        "$env:LocalAppData\JetBrains"   # IDE-bundled JDKs, sometimes the only JDK on a dev machine
    ) | Where-Object { $_ -and (Test-Path $_) }

    foreach ($root in $roots) {
        Get-ChildItem -Path $root -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            $vendorDir = $_.FullName
            # Some vendors add a version folder below the vendor directory.
            Get-ChildItem -Path $vendorDir -Filter 'bin' -Directory -Recurse -Depth 2 -ErrorAction SilentlyContinue | ForEach-Object {
                $p = Join-Path $_.FullName 'java.exe'
                if (Test-Path $p) { $candidates.Add($p) }
            }
        }
    }

    # Include runtimes bundled with the official Minecraft Launcher.
    $mcLauncherRoot = Join-Path $env:LocalAppData 'Packages\Microsoft.4297127D64EC9AF_8wekyb3d8bbwe\LocalCache\Local\runtime'
    if (Test-Path $mcLauncherRoot) {
        Get-ChildItem -Path $mcLauncherRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
            Get-ChildItem -Path $_.FullName -Filter 'java.exe' -Recurse -ErrorAction SilentlyContinue | ForEach-Object {
                $candidates.Add($_.FullName)
            }
        }
    }

    # Check common machine and user registry locations.
    $regRoots = @(
        'HKLM:\SOFTWARE\JavaSoft\JDK',
        'HKLM:\SOFTWARE\JavaSoft\Java Runtime Environment',
        'HKLM:\SOFTWARE\WOW6432Node\JavaSoft\JDK',
        'HKLM:\SOFTWARE\Eclipse Adoptium\JDK',
        'HKLM:\SOFTWARE\Microsoft\JDK',
        'HKCU:\SOFTWARE\JavaSoft\JDK'
    )
    foreach ($regRoot in $regRoots) {
        if (Test-Path $regRoot) {
            Get-ChildItem $regRoot -ErrorAction SilentlyContinue | ForEach-Object {
                $javaHome = (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).JavaHome
                if ($javaHome) {
                    $p = Join-Path $javaHome 'bin\java.exe'
                    if (Test-Path $p) { $candidates.Add($p) }
                }
            }
        }
    }

    $candidates | Select-Object -Unique | ForEach-Object {
        $major = Get-JavaMajorVersion -JavaExe $_
        if ($major) { [PSCustomObject]@{ Path = $_; Major = $major } }
    } | Sort-Object Major -Unique
}

function Select-BestJava {
    param([int]$RequiredMajor, $Installed)
    $ok = @($Installed | Where-Object { $_.Major -ge $RequiredMajor } | Sort-Object Major)
    if ($ok.Count -eq 0) { return $null }
    return $ok[0]   # closest version that still satisfies the minimum
}

# Find a Java for this server, asking for a path only when none fits.
function Resolve-Java {
    param([string]$McVersion, [string]$ServerJar)
    $required = Get-RequiredJavaMajor -McVersion $McVersion
    if (-not $required) {
        Write-Warn2 "  Java version check skipped; using the java command on PATH."
        $onPath = Get-Command java -ErrorAction SilentlyContinue
        if ($onPath) { return [PSCustomObject]@{ Path = $onPath.Source; Major = (Get-JavaMajorVersion -JavaExe $onPath.Source) } }
        $required = 8
    }

    $installed = Find-InstalledJavaRuntimes
    $java = Select-BestJava -RequiredMajor $required -Installed $installed
    if (-not $java) {
        Write-Bad "  No installed Java runtime satisfies Java $required+."
        if ($installed) {
            Write-Host "  Found on this system:" -ForegroundColor White
            $installed | ForEach-Object { Write-Host "    Java $($_.Major)  $($_.Path)" -ForegroundColor DarkGray }
        }
        else {
            Write-Host "  No Java installation found in the usual locations." -ForegroundColor White
        }
        Write-Host ""
        if (Read-YesNo -Prompt "Download Java for this server? (Eclipse Temurin, only used here)" -Default $true) {
            $javaExe = Install-Java -Major $required
            if ($javaExe) { $java = [PSCustomObject]@{ Path = $javaExe; Major = (Get-JavaMajorVersion -JavaExe $javaExe) } }
        }
    }
    if (-not $java) {
        $manualPath = ([string](Read-Host "  Paste a java.exe path if it is installed elsewhere (or leave blank to exit)")).Trim('" ')
        if (-not $manualPath -or -not (Test-Path $manualPath)) {
            Write-Bad "  Install Java $required (for example, https://adoptium.net) and re-run this script."
            exit 1
        }
        $java = [PSCustomObject]@{ Path = $manualPath; Major = (Get-JavaMajorVersion -JavaExe $manualPath) }
        if ($java.Major -lt $required) {
            Write-Bad "  Java $($java.Major) does not meet the Java $required+ requirement."
            exit 1
        }
    }

    Write-Good "  Java $($java.Major) ready"
    Write-Host "  $($java.Path)" -ForegroundColor DarkGray
    $max = Get-MaxJavaMajor -McVersion $McVersion -ServerJar $ServerJar
    if ($max -and $java.Major -gt $max) {
        Write-Warn2 "  Minecraft $McVersion may not start on Java $($java.Major). If it fails, install Java $required."
    }
    return $java
}
#endregion

#region Memory

function Get-TotalSystemRamMB {
    try {
        $bytes = (Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory
        return [Math]::Round($bytes / 1MB)
    }
    catch { return $null }
}

# What can be allocated right now: the lower of free RAM and free commit space.
function Get-FreeSystemRamMB {
    try {
        $os = Get-CimInstance Win32_OperatingSystem
        return [Math]::Floor([Math]::Min($os.FreePhysicalMemory, $os.FreeVirtualMemory) / 1KB)
    }
    catch { return $null }
}

# The full heap is claimed at launch, so leave room for Windows and the game.
function Get-SuggestedRamMB {
    param([int]$TotalMB, $FreeMB)
    $target = [Math]::Min(8192, $TotalMB * 0.4)
    if ($FreeMB) { $target = [Math]::Min($target, $FreeMB * 0.8) }
    return [int][Math]::Max(1024, [Math]::Floor($target / 512) * 512)
}

function Format-RamMB {
    param([int]$MB)
    if ($MB -ge 1024 -and ($MB % 1024) -eq 0) { return "$($MB / 1024)G" }
    return "${MB}M"
}

# Accepts 4G, 4GB, 1.5G, 4096M, or a bare number. Small bare numbers mean GB.
function Convert-RamToMB {
    param([string]$Text)
    if ($Text -notmatch '^\s*(\d{1,7}(?:\.\d+)?)\s*(?:([MG])B?)?\s*$') { return $null }
    $unit = $Matches[2]
    $number = [double]::Parse($Matches[1], [Globalization.CultureInfo]::InvariantCulture)
    if ($unit -eq 'G' -or (-not $unit -and $number -lt 512)) { $number *= 1024 }
    return [int][Math]::Min([Math]::Round($number), [int]::MaxValue)
}
#endregion

#region Game settings

function Get-ServerProperty {
    param([string]$Name, [string]$Default)
    $path = Join-Path $ServerRoot 'server.properties'
    if (-not (Test-Path $path)) { return $Default }
    $value = $null
    foreach ($line in [System.IO.File]::ReadAllLines($path, [System.Text.Encoding]::UTF8)) {
        if ($line -cmatch "^\s*$([regex]::Escape($Name))\s*[=:]\s*(.*)$") { $value = $Matches[1] }
    }
    if ($null -eq $value) { return $Default }
    return [regex]::Replace($value, '\\(?:u([0-9a-fA-F]{4})|(.))', {
            param($m)
            if ($m.Groups[1].Success) { return [string][char][Convert]::ToInt32($m.Groups[1].Value, 16) }
            if ($m.Groups[2].Value -ceq 'n') { return "`n" }
            return $m.Groups[2].Value
        })
}

# Changes one setting and leaves every other line as it was. Latin-1 maps each
# byte to one character, so text in any encoding survives the round trip.
function Set-ServerProperty {
    param([string]$Name, [string]$Value)
    $path = Join-Path $ServerRoot 'server.properties'
    $latin1 = [System.Text.Encoding]::GetEncoding(28591)
    $escaped = [regex]::Replace($Value.Replace('\', '\\'), '[^\x20-\x7E]', { param($m) '\u{0:x4}' -f [int][char]$m.Value })
    $lines = @(if (Test-Path $path) { [System.IO.File]::ReadAllLines($path, $latin1) })
    $found = $false
    for ($i = 0; $i -lt $lines.Count; $i++) {
        if ($lines[$i] -cmatch "^\s*$([regex]::Escape($Name))\s*[=:]") { $lines[$i] = "$Name=$escaped"; $found = $true }
    }
    if (-not $found) { $lines += "$Name=$escaped" }
    [System.IO.File]::WriteAllLines($path, [string[]]$lines, $latin1)
}

# Enter keeps the current value. Minecraft fills in any setting left out.
function Set-GameSettings {
    $name = Get-ServerProperty 'motd' 'A Minecraft Server'
    $in = Read-Host "  Name shown in the server list [$name]"
    if (-not [string]::IsNullOrWhiteSpace($in)) { Set-ServerProperty 'motd' $in.Trim() }

    $players = Get-ServerProperty 'max-players' '20'
    while ($true) {
        $in = ([string](Read-Host "  Maximum players [$players]")).Trim()
        if (-not $in) { break }
        if ($in -match '^\d{1,4}$' -and [int]$in -ge 1) { Set-ServerProperty 'max-players' ([int]$in); break }
        Write-Warn2 '  Enter a number of 1 or more.'
    }

    $levels = 'peaceful', 'easy', 'normal', 'hard'
    $current = [Math]::Max(0, [array]::IndexOf($levels, (Get-ServerProperty 'difficulty' 'easy').ToLower()))
    $choice = Read-Choice -Prompt 'Difficulty' -Options 'Peaceful', 'Easy', 'Normal', 'Hard' -Default $current
    if ($choice -ne $current) { Set-ServerProperty 'difficulty' $levels[$choice] }

    # Newer Minecraft versions turn the whitelist on when this is missing and
    # older ones leave it off, so always write the answer.
    $whitelist = (Get-ServerProperty 'white-list' 'true') -eq 'true'
    $whitelist = Read-YesNo -Prompt 'Only let in players you approve (whitelist)?' -Default $whitelist
    Set-ServerProperty 'white-list' $whitelist.ToString().ToLower()
    if ($whitelist) { Write-WhitelistHelp }
}

function Write-WhitelistHelp {
    Write-Host "  Nobody can join until you add them, and that includes you. While the server is" -ForegroundColor White
    Write-Host "  running, type this in its window for each player:" -ForegroundColor White
    Write-Host "    whitelist add PlayerName" -ForegroundColor Cyan
}
#endregion

#region Joining

# The network adapter that leads to the router, or $null when offline.
function Get-LanConnection {
    foreach ($adapter in [System.Net.NetworkInformation.NetworkInterface]::GetAllNetworkInterfaces()) {
        if ($adapter.OperationalStatus -ne 'Up') { continue }
        $ip = $adapter.GetIPProperties()
        $gateway = $ip.GatewayAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' -and "$($_.Address)" -ne '0.0.0.0' } | Select-Object -First 1
        $address = $ip.UnicastAddresses | Where-Object { $_.Address.AddressFamily -eq 'InterNetwork' } | Select-Object -First 1
        if ($gateway -and $address) {
            return [PSCustomObject]@{ Address = "$($address.Address)"; Gateway = "$($gateway.Address)"; Index = $ip.GetIPv4Properties().Index }
        }
    }
    return $null
}

# What Windows Firewall does with connections to this Java: Off, Allowed,
# Blocked, NoRule, or Unknown when it can't be read. Reads only.
function Get-FirewallState {
    param([string]$JavaExe, [string]$Category)
    try {
        $firewallProfile = if ($Category -eq 'DomainAuthenticated') { 'Domain' } else { $Category }
        if ("$((Get-NetFirewallProfile -Name $firewallProfile -ErrorAction Stop).Enabled)" -eq 'False') { return 'Off' }
        $rules = @(Get-NetFirewallApplicationFilter -Program $JavaExe -ErrorAction SilentlyContinue | Get-NetFirewallRule |
            Where-Object { "$($_.Enabled)" -eq 'True' -and "$($_.Direction)" -eq 'Inbound' -and "$($_.Profile)" -match "Any|$firewallProfile" })
    }
    catch { return 'Unknown' }
    if ($rules | Where-Object { "$($_.Action)" -eq 'Block' }) { return 'Blocked' }   # a block beats any allow
    if ($rules) { return 'Allowed' }
    return 'NoRule'
}

function Show-JoinHelp {
    param($Config)
    Write-Section 'How friends can join' 'The server must be running for anyone to join.'
    $port = Get-ServerProperty 'server-port' '25565'
    $suffix = if ($port -eq '25565') { '' } else { ":$port" }   # Minecraft assumes 25565
    $boundTo = Get-ServerProperty 'server-ip' ''
    $lan = Get-LanConnection

    Write-StatusRow 'On this PC' "$(if ($boundTo) { $boundTo } else { 'localhost' })$suffix" Cyan
    if ($boundTo) {
        Write-Warn2 "  server.properties has server-ip=$boundTo, so only that address works."
        Write-Warn2 '  Clear server-ip unless you set it on purpose.'
    }
    if (-not $lan) {
        Write-Warn2 '  This PC is not connected to a network, so nobody else can join.'
        return
    }
    Write-StatusRow 'Same network' "$($lan.Address)$suffix" Cyan

    if ((Get-ServerProperty 'white-list' '') -eq 'true') {
        Write-Host ""
        Write-Warn2 '  The whitelist is on.'
        Write-WhitelistHelp
    }

    Write-Host ""
    $category = try { "$((Get-NetConnectionProfile -InterfaceIndex $lan.Index -ErrorAction Stop).NetworkCategory)" } catch { 'Public' }
    if ($category -eq 'Public') {
        Write-Warn2 '  Windows treats this network as Public. If it is your home network, set it to'
        Write-Warn2 '  Private first (Settings > Network & internet), then open this page again.'
    }
    switch (Get-FirewallState -JavaExe $Config.javaPath -Category $category) {
        'Allowed' { Write-Good '  Windows Firewall lets other players reach this server.' }
        'Off' { Write-Good '  Windows Firewall is off, so it will not stop other players.' }
        'Blocked' {
            Write-Bad '  Windows Firewall is blocking this server.'
            Write-Host "  Search Start for 'Allow an app through Windows Firewall' and tick $category for:" -ForegroundColor White
            Write-Host "    $($Config.javaPath)" -ForegroundColor DarkGray
        }
        'NoRule' {
            Write-Warn2 '  Windows Firewall has not been told about this Java yet.'
            Write-Host "  When Windows asks after the server starts, allow it on $category networks." -ForegroundColor White
        }
        default { Write-Warn2 '  Windows Firewall settings could not be read.' }
    }

    Write-Host ""
    Write-Host '  For friends elsewhere, your router has to forward the port:' -ForegroundColor White
    Write-Host "    1. Open your router's page, usually http://$($lan.Gateway)" -ForegroundColor White
    Write-Host "    2. Forward TCP port $port to $($lan.Address), port $port" -ForegroundColor White
    Write-Host '    3. Give your friends your public address' -ForegroundColor White
    Write-Host '  Some internet providers share one address between homes. Forwarding cannot work' -ForegroundColor DarkGray
    Write-Host '  there, so ask your provider for a public IPv4 address.' -ForegroundColor DarkGray
    if ((Get-ServerProperty 'white-list' '') -ne 'true') {
        Write-Warn2 '  Turn on the whitelist first (Settings > Game settings). Strangers scan for open servers.'
    }
    Write-Host ""
    if (Read-YesNo -Prompt 'Look up your public address now? (asks api.ipify.org)' -Default $false) {
        try {
            $public = "$(Invoke-Api 'https://api.ipify.org')".Trim()
            if ($public -notmatch '^\d{1,3}(\.\d{1,3}){3}$') { throw 'unexpected reply' }
            Write-StatusRow 'Public address' "$public$suffix" Cyan
            Write-Host '  Only share it with people you trust. It can change when your router restarts.' -ForegroundColor DarkGray
        }
        catch { Write-Warn2 "  Could not look it up: $($_.Exception.Message)" }
    }
}
#endregion

#region Setup wizard

# Returns the server's name (its jar, or the Forge version) and its type.
function Select-Server {
    while ($true) {
        $forge = Get-ForgeInstall
        $names = @(if ($forge) { $forge.Name }) + @(Find-CandidateJars | ForEach-Object { $_.Name })
        if ($names.Count -eq 0) {
            Write-Warn2 "  No server was found in this folder yet."
            if (Get-ChildItem -Path $ServerRoot -Filter '*installer*.jar' -File) {
                Write-Host "  To use the Forge or NeoForge installer here, run it, choose 'Install server'" -ForegroundColor White
                Write-Host "  and this folder, then start this script again." -ForegroundColor White
            }
        }

        $choice = Read-Choice -Prompt 'Which server?' -Options ($names + @('Download a server for me', 'Enter a filename', 'Exit'))
        if ($forge -and $choice -eq 0) { return @{ Name = $forge.Name; Type = $forge } }
        if ($choice -lt $names.Count) { $serverJar = $names[$choice] }
        elseif ($choice -eq $names.Count) {
            $server = Install-Server
            if ($server) { return $server }
            continue
        }
        elseif ($choice -eq $names.Count + 1) {
            $serverJar = Read-Host "  Filename of your server .jar"
            if (-not $serverJar) { continue }
            if ($serverJar -notlike '*.jar') { $serverJar += '.jar' }
            if (-not (Test-Path (Join-Path $ServerRoot $serverJar))) {
                Write-Bad "  File `"$serverJar`" was not found."
                continue
            }
        }
        else { exit 0 }
        return @{ Name = $serverJar; Type = (Get-ServerType -JarPath $serverJar) }
    }
}

function Save-Config {
    param($Config)
    $Config | ConvertTo-Json -Depth 5 | Set-Content -Path $ConfigPath -Encoding UTF8
}

function Get-ConfigJvmPlan {
    param($Config)
    return Get-OptimalJvmPlan -JavaExe $Config.javaPath -JavaMajor (Get-JavaMajorVersion -JavaExe $Config.javaPath) `
        -HeapMB (Convert-RamToMB $Config.maxRam) -TotalRamMB (Get-TotalSystemRamMB)
}

function Set-MemorySetting {
    param($Config)
    $totalRam = Get-TotalSystemRamMB
    $freeRam = $null
    $defaultMB = Convert-RamToMB $Config.maxRam
    if ($totalRam) {
        $freeRam = Get-FreeSystemRamMB
        $suggested = Get-SuggestedRamMB -TotalMB $totalRam -FreeMB $freeRam
        $freeLabel = if ($freeRam) { "  |  $([Math]::Round($freeRam/1024,1))G free now" } else { '' }
        Write-StatusRow 'System memory' "$([Math]::Round($totalRam/1024,1))G$freeLabel  |  suggested max $(Format-RamMB $suggested)"
        if (-not $defaultMB -or $defaultMB -gt ($totalRam * 0.8)) { $defaultMB = $suggested }
    }
    do {
        $prompt = if ($defaultMB) { "  Maximum RAM [$(Format-RamMB $defaultMB)]" } else { "  Maximum RAM (e.g. 4G)" }
        $in = Read-Host $prompt
        $maxRamMB = if ([string]::IsNullOrWhiteSpace($in)) { $defaultMB } else { Convert-RamToMB $in }
        if (-not $maxRamMB) { Write-Bad "  Enter a value like 4G or 4096M." }
        elseif ($totalRam -and $maxRamMB -gt ($totalRam * 0.8)) {
            Write-Bad "  That exceeds 80% of system RAM. Choose a lower value."
            $maxRamMB = $null
        }
    } while (-not $maxRamMB)
    if ($freeRam -and $maxRamMB -gt $freeRam) {
        Write-Warn2 "  Only $([Math]::Round($freeRam/1024,1))G is free right now. The server may fail to start until you close other programs."
    }

    $in = Read-Host "  Initial RAM [$(Format-RamMB $maxRamMB)]"
    $iniRamMB = if ([string]::IsNullOrWhiteSpace($in)) { $maxRamMB } else { Convert-RamToMB $in }
    if (-not $iniRamMB -or $iniRamMB -gt $maxRamMB) {
        Write-Warn2 "  Initial RAM must be a valid value no larger than the maximum. Using $(Format-RamMB $maxRamMB)."
        $iniRamMB = $maxRamMB
    }
    $Config.maxRam = Format-RamMB $maxRamMB
    $Config.iniRam = Format-RamMB $iniRamMB
}

function Set-JvmFlagsSetting {
    param($Config)
    Write-Host "  Calculated works out G1GC vs generational ZGC (and tunes it) from your" -ForegroundColor DarkGray
    Write-Host "  Java version, CPU cores, and allocated RAM." -ForegroundColor DarkGray
    $flagChoice = Read-Choice -Prompt 'Choose an option' -Options @(
        'Calculated - work out the optimal flags for this hardware'
        'Custom - paste your own JVM flags'
        'Skip - no extra flags, just the JVM defaults'
    )
    $Config.jvmFlags = $null
    switch ($flagChoice) {
        0 {
            $plan = Get-ConfigJvmPlan -Config $Config
            Write-Good "  $($plan.GC)"
            Write-Host "  $($plan.Reason)" -ForegroundColor DarkGray
            if ($plan.Flags) {
                Write-Host "  $($plan.Flags)" -ForegroundColor DarkGray
                $Config.jvmFlags = $plan.Flags
            }
        }
        1 {
            $flags = Read-Host "  Paste your JVM flags (heap flags are added automatically - don't include -Xms/-Xmx)"
            if ($flags) { $Config.jvmFlags = $flags }
        }
        2 { Write-Host "  No extra JVM flags - the JVM will use its own defaults." -ForegroundColor DarkGray }
    }
}

function Set-WebhookSetting {
    param($Config)
    $Config.webhookUrl = $null
    if (-not (Read-YesNo -Prompt 'Enable Discord start/stop notifications?' -Default $false)) { return }
    $url = ([string](Read-Host "  Discord webhook URL")).Trim()
    if (-not $url) { return }
    if ($url -notmatch '^https://([a-z]+\.)?discord(app)?\.com/api/webhooks/\d+/' -and
        -not (Read-YesNo -Prompt "That doesn't look like a Discord webhook URL. Use it anyway?" -Default $false)) { return }
    $Config.webhookUrl = $url
    Write-Good "  Start and stop messages enabled."
    Write-Warn2 "  Note: a webhook URL works like a password - anyone who has it can post to"
    Write-Warn2 "  that channel. It's saved in plain text in StartupScript.json; don't share"
    Write-Warn2 "  that file or commit it anywhere public."
}

function Show-ConfigSummary {
    param($Config)
    Write-StatusRow 'Server' $Config.serverJar
    Write-StatusRow 'Type' ("{0}{1}" -f $Config.serverType, $(if ($Config.mcVersion) { "  |  MC $($Config.mcVersion)" } else { '' }))
    Write-StatusRow 'Java' $Config.javaPath
    Write-StatusRow 'Memory' "$($Config.iniRam) initial  |  $($Config.maxRam) max"
    Write-StatusRow 'JVM flags' $(if ($Config.jvmFlags) { Get-GcLabel -JvmFlags $Config.jvmFlags } else { 'None (JVM defaults)' })
    Write-StatusRow 'Auto-restart' $(if ($Config.autoRestart) { 'Enabled' } else { 'Disabled' })
    Write-StatusRow 'GUI' $(if ($Config.gui) { 'Enabled' } else { 'Disabled' })
    Write-StatusRow 'Webhook' $(if ($Config.webhookUrl) { 'Configured' } else { 'Not configured' })
}

function Edit-Settings {
    param($Config)
    while ($true) {
        Write-Section 'Settings' 'Each change is saved straight away.'
        Show-ConfigSummary -Config $Config
        Write-Host ""
        $choice = Read-Choice -Prompt 'Change which setting?' -Default 7 -Options @(
            'Server file', 'Memory', 'JVM flags', 'Auto-restart (switch on/off)', 'Server GUI window (switch on/off)', 'Discord notifications',
            'Game settings (name, players, difficulty, whitelist)', 'Done')
        Write-Host ""
        switch ($choice) {
            0 { Set-ServerSetting -Config $Config -Server (Select-Server) }
            1 {
                # Calculated flags depend on the heap size. Custom flags are left alone.
                $wasCalculated = $Config.jvmFlags -and $Config.jvmFlags -eq (Get-ConfigJvmPlan -Config $Config).Flags
                Set-MemorySetting -Config $Config
                if ($wasCalculated) {
                    $plan = Get-ConfigJvmPlan -Config $Config
                    $Config.jvmFlags = $plan.Flags
                    Write-Good "  JVM flags recalculated for this memory size: $($plan.GC)"
                }
            }
            2 { Set-JvmFlagsSetting -Config $Config }
            3 { $Config.autoRestart = -not $Config.autoRestart }
            4 { $Config.gui = -not $Config.gui }
            5 { Set-WebhookSetting -Config $Config }
            6 { Set-GameSettings }
            7 { return }
        }
        Save-Config -Config $Config
    }
}

function Invoke-SetupWizard {
    $Host.UI.RawUI.WindowTitle = 'Minecraft server setup'
    Write-Brand -Title 'MINECRAFT SERVER SETUP'
    Write-Host "  Let's get your server ready to launch." -ForegroundColor White
    $config = [PSCustomObject]@{
        configVersion = $ConfigVersion
        serverJar     = $null
        serverType    = $null
        mcVersion     = $null
        javaPath      = $null
        maxRam        = $null
        iniRam        = $null
        autoRestart   = $false
        gui           = $false
        webhookUrl    = $null
        webhookStart  = $null
        webhookStop   = $null
        jvmFlags      = $null   # null/empty = no extra flags
    }

    Write-Section '1 / 6  Server file' 'Choose the server to run, or download one.'
    $server = Select-Server
    $config.serverJar = $server.Name
    $config.serverType = $server.Type.Type

    Write-Section '2 / 6  Runtime check' 'Detecting server type, Minecraft version, and Java.'
    $versionInfo = Get-McVersionDetection -ServerType $server.Type -JarPath (Join-Path $ServerRoot $server.Name)
    $config.mcVersion = $versionInfo.Version
    Write-StatusRow 'Server type' $config.serverType
    if ($config.mcVersion) {
        Write-StatusRow 'Minecraft' "$($config.mcVersion)  (Java $(Get-RequiredJavaMajor -McVersion $config.mcVersion)+)"
        if ($versionInfo.Source -eq 'filename') {
            Write-Warn2 '  Version was inferred from the filename; metadata was not available.'
        }
    }
    else { Write-Warn2 '  Minecraft version could not be detected from this jar.' }
    $config.javaPath = (Resolve-Java -McVersion $config.mcVersion -ServerJar $config.serverJar).Path

    Write-Section '3 / 6  Memory' 'Choose how much RAM the server may use.'
    Set-MemorySetting -Config $config

    Write-Section '4 / 6  JVM flags' 'Choose how the garbage collector is tuned.'
    Set-JvmFlagsSetting -Config $config

    Write-Section '5 / 6  Server behavior' 'Set restart, GUI, and notification preferences.'
    $config.autoRestart = Read-YesNo -Prompt 'Auto-restart after a stop or crash?' -Default $false
    $config.gui = Read-YesNo -Prompt 'Enable the server GUI window?' -Default $false
    Set-WebhookSetting -Config $config

    Write-Section '6 / 6  Game settings' 'Press Enter to keep a value. The rest are in server.properties.'
    Set-GameSettings

    Write-Section 'Review' 'Confirm these settings before saving.'
    Show-ConfigSummary -Config $config
    Write-Host ""
    if (-not (Read-YesNo -Prompt 'Save this configuration? (n = change individual settings)' -Default $true)) {
        Edit-Settings -Config $config
    }
    Save-Config -Config $config
    Write-Section 'Setup complete' 'Your server is ready for launch.'
    Write-Good "  Configuration saved"
    Write-Host "  $ConfigPath" -ForegroundColor DarkGray
    Write-Host "  Tip: edit that file directly to fine-tune JVM flags or custom webhook text." -ForegroundColor DarkGray
    Start-Sleep -Seconds 1
    return $config
}
#endregion

#region EULA

function Confirm-Eula {
    $eulaPath = Join-Path $ServerRoot 'eula.txt'
    if (Test-Path $eulaPath) {
        $content = Get-Content $eulaPath -Raw
        if ($content -match 'eula\s*=\s*true') { return }
    }
    Write-Brand -Title 'MINECRAFT EULA'
    Write-Host "  Running this server requires accepting Mojang's EULA." -ForegroundColor White
    Write-Host "  https://aka.ms/MinecraftEULA" -ForegroundColor Cyan
    Write-Host ""
    if (-not (Read-YesNo -Prompt "Do you accept Mojang's EULA?" -Default $false)) {
        Write-Bad "  EULA not accepted. Exiting."
        exit 1
    }
    @(
        "#By changing the setting below to TRUE you are indicating your agreement to the EULA (https://aka.ms/MinecraftEULA)."
        "#Accepted via mc-startup-script setup."
        "eula=true"
    ) | Set-Content -Path $eulaPath -Encoding ASCII
}
#endregion

#region JVM flags

# Sourced from current (2026) Minecraft-server JVM-tuning consensus across
# multiple independent guides, cross-checked against the relevant JEPs:
#   - G1GC tuned with "Aikar's flags" remains the well-tested default
#     under ~12GB heap, and is the only sane choice below Java 21 (ZGC
#     is non-generational there, which isn't suitable for MC's
#     allocation pattern).
#   - Generational ZGC (JEP 439, default since JEP 474/JDK 23) trades
#     ~15-30% more memory and some throughput for near-zero pause
#     times, and starts paying for that overhead around a 12GB+ heap.
#     It's a concurrent collector, so it also needs CPU headroom - a
#     2 vCPU box starves the main tick thread trying to run it.
#   - JEP 490 (JDK 24) removed non-generational ZGC entirely. The
#     -XX:+ZGenerational opt-in flag is only meaningful on Java 21-23;
#     omit it on 24+ rather than risk passing a possibly-removed flag.
#   - Aikar's guide uses a larger young generation and region size for
#     larger heaps, from about 12GB.

function Get-G1Flags {
    param([int]$HeapMB)
    $sizing = if ($HeapMB -ge 12288) {
        '-XX:G1NewSizePercent=40 -XX:G1MaxNewSizePercent=50 -XX:G1HeapRegionSize=16M -XX:G1ReservePercent=15 -XX:InitiatingHeapOccupancyPercent=20'
    }
    else {
        '-XX:G1NewSizePercent=30 -XX:G1MaxNewSizePercent=40 -XX:G1HeapRegionSize=8M -XX:G1ReservePercent=20 -XX:InitiatingHeapOccupancyPercent=15'
    }
    return "-XX:+UseG1GC -XX:+ParallelRefProcEnabled -XX:MaxGCPauseMillis=200 -XX:+UnlockExperimentalVMOptions -XX:+DisableExplicitGC -XX:+AlwaysPreTouch $sizing -XX:G1HeapWastePercent=5 -XX:G1MixedGCCountTarget=4 -XX:G1MixedGCLiveThresholdPercent=90 -XX:G1RSetUpdatingPauseTimePercent=5 -XX:SurvivorRatio=32 -XX:+PerfDisableSharedMem -XX:MaxTenuringThreshold=1"
}
function Get-ZgcFlags {
    param([int]$JavaMajor)
    $base = '-XX:+UseZGC -XX:+AlwaysPreTouch -XX:+DisableExplicitGC -XX:+UnlockExperimentalVMOptions'
    if ($JavaMajor -ge 21 -and $JavaMajor -le 23) { return "$base -XX:+ZGenerational" }
    return $base   # Java 24+: generational is the only mode - no flag needed, and the flag may not exist
}

# Dry-runs a candidate flag set against the *actual* installed JVM before
# committing to it - catches a build that's missing a GC (some minimal or
# older JREs), or a flag removed in a newer Java release, rather than
# discovering it when the real server jar fails to start.
function Test-JvmFlagsSupported {
    param([string]$JavaExe, [string[]]$Flags)
    try {
        $psi = New-Object System.Diagnostics.ProcessStartInfo
        $psi.FileName = $JavaExe
        $psi.Arguments = (($Flags + '-version') -join ' ')
        $psi.UseShellExecute = $false
        $psi.CreateNoWindow = $true
        $psi.RedirectStandardOutput = $true
        $psi.RedirectStandardError = $true
        $process = New-Object System.Diagnostics.Process
        $process.StartInfo = $psi
        [void]$process.Start()
        $stdout = $process.StandardOutput.ReadToEnd()
        $stderr = $process.StandardError.ReadToEnd()
        $process.WaitForExit()
        $exitCode = $process.ExitCode
        $process.Dispose()
        $combined = ($stdout + $stderr)
        $bad = $combined -match 'Unrecognized VM option|Error occurred during initialization|Could not create the Java Virtual Machine'
        if ($exitCode -ne 0 -or $bad) {
            $oneLine = ($combined.Trim() -replace '\r?\n', ' | ')
            Write-Warn2 "    validation: exit $exitCode - $oneLine"
        }
        return ($exitCode -eq 0) -and (-not $bad)
    }
    catch {
        Write-Warn2 "    validation threw: $($_.Exception.Message)"
        return $false
    }
}

function Get-OptimalJvmPlan {
    param([string]$JavaExe, [int]$JavaMajor, [int]$HeapMB, [int]$TotalRamMB)

    $cores = [Environment]::ProcessorCount
    $heapGB = [Math]::Round($HeapMB / 1024, 1)

    # ZGC needs 15-30% more memory than the heap alone for the same
    # workload - make sure there's realistic headroom above the heap on
    # total system RAM before recommending it, not just enough to launch.
    $zgcMemoryHeadroomOk = (-not $TotalRamMB) -or ($TotalRamMB -ge ($HeapMB * 1.3 + 2048))
    $zgcEligible = ($JavaMajor -ge 21) -and ($heapGB -ge 12) -and ($cores -ge 4) -and $zgcMemoryHeadroomOk

    if ($zgcEligible) {
        $flags = Get-ZgcFlags -JavaMajor $JavaMajor
        $gcName = 'Generational ZGC'
        $reason = "Java $JavaMajor, ${heapGB}G heap, $cores logical cores - enough heap and CPU headroom for ZGC's concurrent collection to be worth its overhead."
    }
    else {
        $flags = Get-G1Flags -HeapMB $HeapMB
        $gcName = 'G1GC (Aikar-tuned)'
        $reason =
        if ($JavaMajor -lt 21) { "Java $JavaMajor - generational ZGC needs Java 21+, so G1 is the right call here." }
        elseif ($heapGB -lt 12) { "${heapGB}G heap is under the ~12G point where ZGC starts paying for its overhead - G1 wins below that." }
        elseif ($cores -lt 4) { "$cores logical cores isn't enough headroom for a concurrent collector without starving the main tick - G1 is the safer choice." }
        else { "Not enough memory headroom above the ${heapGB}G heap for ZGC's overhead - G1 is the safer choice." }
    }

    if (-not (Test-JvmFlagsSupported -JavaExe $JavaExe -Flags ($flags -split ' '))) {
        Write-Warn2 "  $gcName flags weren't accepted by this Java install - falling back to plain G1GC."
        $flags = '-XX:+UseG1GC'
        $gcName = 'G1GC (JVM default tuning)'
        $reason = "The calculated flags weren't recognized by this specific Java build, so this falls back to plain G1 with no extra tuning."
        if (-not (Test-JvmFlagsSupported -JavaExe $JavaExe -Flags @('-XX:+UseG1GC'))) {
            $flags = ''
            $gcName = 'JVM default'
            $reason = "Couldn't validate any GC flags against this Java install - using the JVM's own defaults."
        }
    }

    return [PSCustomObject]@{ Flags = $flags; GC = $gcName; Reason = $reason }
}
#endregion

#region Backups

function Get-WorldFolders {
    $level = Get-ServerProperty 'level-name' 'world'
    return $level, "${level}_nether", "${level}_the_end" | ForEach-Object { Join-Path $ServerRoot $_ } |
    Where-Object { Test-Path $_ -PathType Container }
}

# Everything needed to rebuild the server. Leaves out what is recreated or
# downloaded again, and the backups themselves.
function Get-ServerFiles {
    $javaFolder = Join-Path (Split-Path -Parent $ConfigPath) 'java\'
    Get-ChildItem $ServerRoot -Force | Where-Object { $_.Name -notin 'backups', 'logs', 'crash-reports', 'cache' } | ForEach-Object {
        if ($_.PSIsContainer) { Get-ChildItem $_.FullName -Recurse -File -Force } else { $_ }
    } | Where-Object { -not $_.FullName.StartsWith($javaFolder, [StringComparison]::OrdinalIgnoreCase) }
}

# Asks what to back up. Returns $false only if a backup was wanted and failed.
function Invoke-BackupMenu {
    param([string]$SkipLabel)
    switch (Read-Choice -Prompt 'Back up what?' -Options 'The world', 'Everything (world, plugins, mods and settings)', $SkipLabel) {
        0 { return Backup-Server }
        1 { return Backup-Server -Everything }
        2 { return $true }
    }
}

# Zips the server into backups. Returns $true only when the archive is complete.
function Backup-Server {
    param([switch]$Everything)
    $folders = @(Get-WorldFolders)
    if (-not $Everything -and $folders.Count -eq 0) {
        Write-Warn2 '  There is no world to back up yet.'
        return $false
    }

    $backupDir = Join-Path $ServerRoot 'backups'
    $target = Join-Path $backupDir ("{0}-{1}.zip" -f $(if ($Everything) { 'server' } else { 'world' }), (Get-Date -Format 'yyyyMMdd-HHmmss'))
    $partial = "$target.part"
    $zip = $null
    try {
        [void](New-Item -ItemType Directory -Path $backupDir -Force)
        $files = @($(if ($Everything) { Get-ServerFiles } else { $folders | ForEach-Object { Get-ChildItem $_ -Recurse -File -Force } }) |
            Where-Object { $_.Name -ne 'session.lock' })
        $totalBytes = [long]($files | Measure-Object Length -Sum).Sum
        try { $freeBytes = (New-Object System.IO.DriveInfo ([System.IO.Path]::GetPathRoot($ServerRoot))).AvailableFreeSpace }
        catch { $freeBytes = [long]::MaxValue }   # network paths have no DriveInfo
        if ($freeBytes -lt $totalBytes) { throw "not enough disk space ($([Math]::Round($totalBytes / 1GB, 1))G needed)" }

        Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
        $zip = [System.IO.Compression.ZipFile]::Open($partial, [System.IO.Compression.ZipArchiveMode]::Create)
        $prefixLength = $ServerRoot.TrimEnd('\').Length + 1
        $doneBytes = 0
        $lastPercent = -1
        foreach ($file in $files) {
            $entryName = $file.FullName.Substring($prefixLength).Replace('\', '/')
            [void][System.IO.Compression.ZipFileExtensions]::CreateEntryFromFile($zip, $file.FullName, $entryName, [System.IO.Compression.CompressionLevel]::Fastest)
            $doneBytes += $file.Length
            $percent = [int][Math]::Floor(100 * $doneBytes / [Math]::Max(1, $totalBytes))
            if ($percent -ne $lastPercent) {
                Write-Host ("`r  Backing up... {0,3}%" -f $percent) -ForegroundColor DarkGray -NoNewline
                $lastPercent = $percent
            }
        }
        $zip.Dispose()
        $zip = $null
        $hasWebhook = (Test-Path $ConfigPath) -and (Get-Content $ConfigPath -Raw) -match '"webhookUrl"\s*:\s*"h'
        Move-Item $partial $target
        Write-Host ""
        Write-Good "  Backup saved: backups\$(Split-Path -Leaf $target) ($([Math]::Ceiling((Get-Item $target).Length / 1MB))M)"
        if ($Everything) {
            Write-Host "  To restore it, unzip into a new empty folder and run START.bat there." -ForegroundColor DarkGray
            if ($hasWebhook) { Write-Warn2 '  It includes your Discord webhook URL, so do not share this file.' }
        }
        else {
            Write-Host "  To restore it, stop the server, move the world folder away, and unzip into this folder." -ForegroundColor DarkGray
        }
        return $true
    }
    catch {
        Write-Host ""
        Write-Bad "  Backup failed: $($_.Exception.Message)"
        return $false
    }
    finally {
        if ($zip) { $zip.Dispose() }
        if (Test-Path $partial) { Remove-Item $partial -Force }
    }
}
#endregion

#region Launch command

function Get-LaunchArgs {
    param($Config)

    # $null/empty means no extra flags at all (the "skip" wizard choice) -
    # jvmFlags is always an explicit, fully-formed decision made at setup
    # time now, not a silent built-in default.
    # Split on spaces outside quotes, so -Dlog="C:\My Dir\x.xml" stays whole.
    $jvmFlags = @([regex]::Matches([string]$Config.jvmFlags, '(?:[^\s"]|"[^"]*")+') | ForEach-Object { $_.Value.Replace('"', '') })
    $heap = @("-Xms$($Config.iniRam)", "-Xmx$($Config.maxRam)")
    $guiFlag = if ($Config.gui) { @() } else { @('--nogui') }

    switch ($Config.serverType) {
        'forge' {
            $argFileRel = Resolve-Path (Get-ForgeInstall).ArgFile -Relative
            return $heap + $jvmFlags + @('@user_jvm_args.txt', "@$argFileRel") + $guiFlag
        }
        default {
            # Plain and Fabric servers run as executable jars.
            return $heap + $jvmFlags + @('-jar', $Config.serverJar) + $guiFlag
        }
    }
}
#endregion

#region Discord webhook

function Send-WebhookMessage {
    param([string]$Url, [string]$Message, [string]$Title, [int]$Color)
    if (-not $Url -or -not $Message) { return }
    try {
        $payload = @{
            username = 'Minecraft Server'
            embeds   = @(@{
                    title       = $Title
                    description = $Message
                    color       = $Color
                    footer      = @{ text = "mc-startup-script $CoreVersion" }
                    timestamp   = (Get-Date).ToUniversalTime().ToString('o')
                })
        } | ConvertTo-Json -Depth 5
        $payloadBytes = [System.Text.Encoding]::UTF8.GetBytes($payload)
        Invoke-RestMethod -Uri $Url -Method Post -ContentType 'application/json; charset=utf-8' `
            -Body $payloadBytes -TimeoutSec 10 | Out-Null
    }
    catch {
        Write-Warn2 "Webhook notification failed: $($_.Exception.Message)"
    }
}

# Matches only the untouched default messages that older versions saved.
$OldWebhookDefault = '(?i)^[`\s]*(?:\\u[0-9a-f]{4}|[^\x00-\x7F])*\s*(?:the )?server (?:starting\.\.\.|has started\.|has stopped\.)[`\s]*$'

function Get-WebhookStartMessage {
    param($Config)
    if ($Config.webhookStart -and $Config.webhookStart -notmatch $OldWebhookDefault) {
        return $Config.webhookStart
    }
    return "The server is coming online.`n`n**Server**  ``$($Config.serverJar)```n**Minecraft**  ``$($Config.mcVersion)```n**Memory**  ``$($Config.maxRam)``"
}

function Get-WebhookStopMessage {
    param($Config, [int]$ExitCode)
    $exitState = Get-ExitState -ExitCode $ExitCode
    $state = $exitState.Label
    if ($Config.webhookStop -and $Config.webhookStop -notmatch $OldWebhookDefault) {
        return "$($Config.webhookStop)`n`n**Status**  ``$state```n**Exit code**  ``$ExitCode``"
    }
    return "$($exitState.Message)`n`n**Server**  ``$($Config.serverJar)```n**Exit code**  ``$ExitCode``"
}
#endregion

#region Self-update

function Invoke-SelfUpdateCheck {
    param([switch]$Interactive)
    try {
        $release = Invoke-RestMethod -Uri "https://api.github.com/repos/$RepoSlug/releases/latest" -TimeoutSec 8
    }
    catch {
        if ($Interactive) { Write-Warn2 "Could not check for updates (offline or rate-limited). Continuing with $CoreVersion." }
        return
    }
    if (-not $release.tag_name) { return }

    if ($release.tag_name -notmatch '^v\d+\.\d+\.\d+$') {
        if ($Interactive) { Write-Warn2 "  Latest release tag '$($release.tag_name)' has an unexpected format - skipping update check for safety." }
        return
    }

    if ((Compare-ScriptVersion $release.tag_name $CoreVersion) -le 0) {
        if ($Interactive) { Write-Host "  mc-startup-script is up to date ($CoreVersion)." -ForegroundColor DarkGray }
        return
    }

    if (-not $Interactive) {
        # Auto-restart loops run unattended - never block them on a prompt.
        # Just flag it; the next interactive launch will offer to install.
        Write-Warn2 "  Update available ($CoreVersion -> $($release.tag_name)) - will offer to install next time this is run interactively."
        return
    }

    Write-Section 'Update available' "$CoreVersion  ->  $($release.tag_name)"
    if ($release.body) {
        # release.body is also free text - strip control/escape characters
        # before it hits the console, since a crafted release description
        # could otherwise use terminal escape sequences to spoof output.
        $cleanBody = $release.body -replace '[\x00-\x08\x0B\x0C\x0E-\x1F]', ''
        ($cleanBody -split "`r?`n" | Where-Object { $_.Trim() } | Select-Object -First 4) | ForEach-Object {
            Write-Host "  $_" -ForegroundColor DarkGray
        }
        Write-Host ""
    }
    if (-not (Read-YesNo -Prompt 'Download and install it now?' -Default $true)) { return }

    $batAsset = $release.assets | Where-Object { $_.name -eq 'START.bat' }
    $coreAsset = $release.assets | Where-Object { $_.name -eq 'core.ps1' }
    if (-not $batAsset -or -not $coreAsset) {
        Write-Warn2 "  The release is missing START.bat or core.ps1. Update skipped."
        return
    }
    # GitHub computes and exposes a SHA256 digest for every release asset automatically (assets[].digest, "sha256:<hex>")
    if (-not $batAsset.digest -or -not $coreAsset.digest) {
        Write-Bad "  GitHub hasn't published a checksum for one of these assets yet - refusing to update without integrity verification."
        return
    }

    # Swap files from a separate process after this script exits. Updating a
    # running batch file in place can leave cmd.exe reading the wrong offset.
    $updaterBatPath = Join-Path $ServerRoot 'Updater.bat'
    $updaterPs1Path = Join-Path $ServerRoot 'Updater.ps1'

    $updaterScript = @'
param($BatUrl, $CoreUrl, $BatDigest, $CoreDigest)
[Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12
function Test-Checksum {
    param($FilePath, $ExpectedDigest)
    if (-not $ExpectedDigest) { return $false }   # strict mode: no digest = fail closed
    $expected = $ExpectedDigest -replace '^sha256:', ''
    $actual = (Get-FileHash -Path $FilePath -Algorithm SHA256).Hash
    return ($actual -ieq $expected)
}
try {
    Invoke-WebRequest -Uri $BatUrl  -OutFile 'START.bat.new'        -UseBasicParsing
    Invoke-WebRequest -Uri $CoreUrl -OutFile 'config\core.ps1.new'  -UseBasicParsing
    if (-not (Test-Checksum 'START.bat.new' $BatDigest))        { throw 'START.bat checksum mismatch - refusing to install' }
    if (-not (Test-Checksum 'config\core.ps1.new' $CoreDigest)) { throw 'core.ps1 checksum mismatch - refusing to install' }
    Move-Item -Force 'START.bat.new' 'START.bat'
    Move-Item -Force 'config\core.ps1.new' 'config\core.ps1'
} catch {
    Write-Host "Update failed: $($_.Exception.Message)" -ForegroundColor Red
    Remove-Item 'START.bat.new','config\core.ps1.new' -Force -ErrorAction SilentlyContinue
    exit 1
}
'@
    $updaterScript | Set-Content -Path $updaterPs1Path -Encoding UTF8

    @"
@echo off
title Updating mc-startup-script to $($release.tag_name)...
powershell -NoProfile -ExecutionPolicy Bypass -File "Updater.ps1" -BatUrl "$($batAsset.browser_download_url)" -CoreUrl "$($coreAsset.browser_download_url)" -BatDigest "$($batAsset.digest)" -CoreDigest "$($coreAsset.digest)"
if errorlevel 1 (
    del "Updater.ps1" >nul 2>&1
    pause
    exit /b 1
)
del "Updater.ps1"
start "" "START.bat"
del "%~f0"
"@ | Set-Content -Path $updaterBatPath -Encoding ASCII

    Write-Good "  Downloading $($release.tag_name) and restarting..."
    Start-Sleep -Seconds 1
    Start-Process -FilePath $updaterBatPath -WorkingDirectory $ServerRoot
    exit 0
}
#endregion

#region Main loop

function Import-LegacyConfig {
    $legacyPath = Join-Path (Split-Path -Parent $ConfigPath) 'StartupScript.conf'
    if ((Test-Path $ConfigPath) -or -not (Test-Path $legacyPath)) { return $null }

    try {
        $values = @{}
        foreach ($line in (Get-Content $legacyPath)) {
            if ($line -match '^\s*([^#][^=]*)=(.*)$') { $values[$Matches[1].Trim()] = $Matches[2].Trim() }
        }
        if (-not $values.serverName -or -not (Test-Path (Join-Path $ServerRoot $values.serverName))) { return $null }

        $serverJar = $values.serverName
        $serverType = Get-ForgeInstall
        if (-not $serverType) { $serverType = Get-ServerType -JarPath (Join-Path $ServerRoot $serverJar) }
        $mcVersion = Get-DetectedMcVersion -ServerType $serverType -JarPath (Join-Path $ServerRoot $serverJar)
        $javaPath = $null
        $requiredJava = Get-RequiredJavaMajor -McVersion $mcVersion
        if ($requiredJava) {
            $bestJava = Select-BestJava -RequiredMajor $requiredJava -Installed (Find-InstalledJavaRuntimes)
            if ($bestJava) { $javaPath = $bestJava.Path }
        }
        else {
            $onPath = Get-Command java -ErrorAction SilentlyContinue
            if ($onPath) { $javaPath = $onPath.Source }
        }
        if (-not $javaPath) { return $null }

        $config = [PSCustomObject]@{
            configVersion = $ConfigVersion
            serverJar     = $serverJar
            serverType    = $serverType.Type
            mcVersion     = $mcVersion
            javaPath      = $javaPath
            maxRam        = $values.maxRam
            iniRam        = $values.iniRam
            autoRestart   = ($values.autoRestart -match '^(?i:true|yes|y|1)$')
            gui           = ($values.GUI -match '^(?i:true|yes|y|1)$')
            webhookUrl    = $values.webhookURL
            webhookStart  = $values.webhookMessageStart
            webhookStop   = $values.webhookMessageStop
            jvmFlags      = $null
        }
        $config | ConvertTo-Json -Depth 5 | Set-Content -Path $ConfigPath -Encoding UTF8
        Write-Good '  Existing v1 settings imported successfully.'
        return $config
    }
    catch {
        Write-Warn2 '  The old configuration could not be imported. Starting setup instead.'
        return $null
    }
}

function Read-Config {
    $text = [string](Get-Content $ConfigPath -Raw -Encoding UTF8)
    try { $cfg = $text | ConvertFrom-Json }
    catch {
        $where = ''
        if ($_.Exception.Message -match '\((\d+)\):') {
            $offset = [Math]::Min([int]$Matches[1], $text.Length)
            $where = " near line $(($text.Substring(0, $offset) -split "`n").Count)"
        }
        throw "config\StartupScript.json is not valid JSON$where. Look for a missing comma or quote."
    }
    if (-not $cfg) { throw 'config\StartupScript.json is empty. Delete it to run setup again.' }
    foreach ($name in 'serverJar', 'serverType', 'mcVersion', 'javaPath') {
        if (-not $cfg.PSObject.Properties[$name]) { $cfg | Add-Member -NotePropertyName $name -NotePropertyValue $null }
    }
    return $cfg
}

function Get-Config {
    if (-not (Test-Path $ConfigPath)) {
        $legacy = Import-LegacyConfig
        if ($legacy) { return $legacy }
        return Invoke-SetupWizard
    }
    $cfg = Read-Config
    if ($cfg.configVersion -ne $ConfigVersion) {
        Write-Warn2 "Config schema is outdated - running setup again."
        Start-Sleep -Seconds 1
        return Invoke-SetupWizard
    }
    return $cfg
}

# Points the config at a server and refreshes only what depends on it, so
# memory, flags, webhook and restart choices survive.
function Set-ServerSetting {
    param($Config, $Server)
    $serverChanged = $Server.Name -ne $Config.serverJar
    $Config.serverJar = $Server.Name
    $Config.serverType = $Server.Type.Type

    $detected = Get-McVersionDetection -ServerType $Server.Type -JarPath (Join-Path $ServerRoot $Server.Name)
    $versionChanged = $false
    # A filename is only a guess, so it never overrides the version of a jar that has not changed.
    if ($serverChanged -or ($detected.Version -and $detected.Source -ne 'filename')) {
        $versionChanged = $detected.Version -ne $Config.mcVersion
        $Config.mcVersion = $detected.Version
    }

    $javaMajor = if ($Config.javaPath -and (Test-Path $Config.javaPath)) { Get-JavaMajorVersion -JavaExe $Config.javaPath }
    if (-not $javaMajor -or ($versionChanged -and $javaMajor -lt (Get-RequiredJavaMajor -McVersion $Config.mcVersion))) {
        Write-Warn2 '  The saved Java is missing or too old for this server. Finding another.'
        $Config.javaPath = (Resolve-Java -McVersion $Config.mcVersion -ServerJar $Config.serverJar).Path
    }
}

# Server and Java updates move files. Runs before every launch to follow them.
function Update-Config {
    param($Config)
    $before = $Config | ConvertTo-Json -Depth 5
    $server = $null
    if ($Config.serverType -eq 'forge') {
        $forge = Get-ForgeInstall
        if ($forge) { $server = @{ Name = $forge.Name; Type = $forge } }
    }
    elseif ($Config.serverJar -and (Test-Path (Join-Path $ServerRoot $Config.serverJar))) {
        $server = @{ Name = $Config.serverJar; Type = (Get-ServerType -JarPath $Config.serverJar) }
    }
    if (-not $server) {
        Write-Warn2 "  Server '$($Config.serverJar)' is no longer here. Choose its replacement; your other settings are kept."
        $server = Select-Server
    }
    Set-ServerSetting -Config $Config -Server $server

    if (($Config | ConvertTo-Json -Depth 5) -ne $before) {
        Save-Config -Config $Config
        Write-Good '  Configuration updated. Your other settings were kept.'
        Start-Sleep -Seconds 3
    }
    return $Config
}

function Update-Server {
    param($Config)
    if ((Get-WorldFolders) -and -not (Invoke-BackupMenu -SkipLabel 'Nothing, continue without a backup')) {
        if (-not (Read-YesNo -Prompt 'Continue without a backup?' -Default $false)) { return }
    }
    $server = Install-Server -CurrentVersion $Config.mcVersion
    if (-not $server) { return }
    Set-ServerSetting -Config $Config -Server $server
    Save-Config -Config $Config
}

# Returns when the user chooses to start the server.
function Show-MainMenu {
    param($Config, [int]$Default = 0)
    $Host.UI.RawUI.WindowTitle = 'Minecraft server menu'
    while ($true) {
        Write-Section 'Menu'
        Show-ConfigSummary -Config $Config
        Write-Host ""
        $choice = Read-Choice -Prompt 'Choose an option' -Default $Default -Options @(
            'Start the server', 'Settings', 'Update or change the server', 'Back up', 'How friends can join', 'Open the server folder', 'Exit')
        Write-Host ""
        switch ($choice) {
            0 { return }
            1 { Edit-Settings -Config $Config }
            2 { Update-Server -Config $Config }
            3 { [void](Invoke-BackupMenu -SkipLabel 'Cancel') }
            4 { Show-JoinHelp -Config $Config }
            5 { Invoke-Item $ServerRoot }
            6 { exit 0 }
        }
    }
}
# START.bat pauses on a failing exit code, so the message stays readable.
trap {
    Write-Host ""
    Write-Bad "  $($_.Exception.Message)"
    # Our own throws explain themselves. Anything else needs a line to report.
    if ($_.FullyQualifiedErrorId -ne $_.Exception.Message) {
        Write-Host "  (core.ps1 line $($_.InvocationInfo.ScriptLineNumber))" -ForegroundColor DarkGray
    }
    exit 1
}

$Host.UI.RawUI.WindowTitle = 'mc-startup-script'
Invoke-SelfUpdateCheck -Interactive
$firstRun = -not (Test-Path $ConfigPath)
$config = Get-Config
Confirm-Eula
if (-not $firstRun -and (Wait-ForKeyPress -Seconds 3 -Label 'Starting the server')) { Show-MainMenu -Config $config }
$restartCount = 0
$restartTimestamps = New-Object System.Collections.Generic.List[datetime]

while ($true) {
    $config = Update-Config -Config $config
    $javaMajor = Get-JavaMajorVersion -JavaExe $config.javaPath
    $launchArgs = Get-LaunchArgs -Config $config
    $Host.UI.RawUI.WindowTitle = "$($config.serverJar) | Restarts: $restartCount"

    Show-ServerDashboard -Config $config -RestartCount $restartCount -JavaMajor $javaMajor

    Send-WebhookMessage -Url $config.webhookUrl -Message (Get-WebhookStartMessage -Config $config) `
        -Title "$([char]::ConvertFromUtf32(0x1F7E2)) Server starting" -Color 5763719

    & $config.javaPath @launchArgs
    $exitCode = $LASTEXITCODE

    $exitState = Get-ExitState -ExitCode $exitCode
    Send-WebhookMessage -Url $config.webhookUrl -Message (Get-WebhookStopMessage -Config $config -ExitCode $exitCode) `
        -Title "$($exitState.Icon) $($exitState.Title)" -Color $exitState.EmbedColor
    Write-Section $exitState.Title "Process exited with code $exitCode."
    Write-Host ("  {0}" -f $exitState.Message) -ForegroundColor $exitState.Color
    # Pick up edits made while the server was running.
    try {
        $reloaded = Read-Config
        if ($reloaded.configVersion -ne $ConfigVersion) { throw 'config\StartupScript.json has a different configVersion.' }
        $config = $reloaded
    }
    catch {
        Write-Warn2 "  $($_.Exception.Message) Keeping the previous settings."
        Start-Sleep -Seconds 3
    }

    $restartCount++
    if (-not $config.autoRestart) {
        Show-MainMenu -Config $config -Default 6
        Invoke-SelfUpdateCheck -Interactive
        continue
    }

    # Pause after repeated failures so a broken server does not restart forever.
    $now = Get-Date
    $restartTimestamps.Add($now)
    while ($restartTimestamps[0] -le $now.AddMinutes(-5)) { $restartTimestamps.RemoveAt(0) }
    $delay = 5
    if ($restartTimestamps.Count -ge 5) {
        Write-Bad "  Server has stopped $($restartTimestamps.Count) times in 5 minutes. Pausing to prevent a crash loop."
        $delay = 60
    }
    if (Wait-ForKeyPress -Seconds $delay -Label 'Restarting') { Show-MainMenu -Config $config }
    Invoke-SelfUpdateCheck
}
#endregion