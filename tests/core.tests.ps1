#requires -Version 5.1
<#
    Offline regression tests for core.ps1. Run from anywhere:
        powershell -NoProfile -ExecutionPolicy Bypass -File tests\core.tests.ps1

    Loads the functions out of core.ps1 without starting it, replaces the
    network calls with fixtures, and works in a temporary folder.
#>
$ErrorActionPreference = 'Stop'
$corePath = Join-Path (Split-Path -Parent $PSScriptRoot) 'core.ps1'
$ast = [Management.Automation.Language.Parser]::ParseFile($corePath, [ref]$null, [ref]$null)
$isFunction = { param($node) $node -is [Management.Automation.Language.FunctionDefinitionAst] }
. ([scriptblock]::Create((($ast.FindAll($isFunction, $false) | ForEach-Object { $_.Extent.Text }) -join "`n")))
. ([scriptblock]::Create(($ast.EndBlock.Statements | Where-Object { $_.Extent.Text -like '$OldWebhookDefault*' }).Extent.Text))

# The digits in the folder name check that paths never leak into version detection.
$work = Join-Path ([IO.Path]::GetTempPath()) "mcss-tests-$PID"
$ServerRoot = Join-Path $work '1.12.2-9 server'
$ConfigPath = Join-Path $ServerRoot 'config\StartupScript.json'
$JavaRequirementsCachePath = Join-Path $ServerRoot 'config\JavaRequirements.json'
$ConfigVersion = 3
$CoreVersion = 'v0.0.0'
$UserAgent = 'tests'

$script:failed = 0
$script:passed = 0
function Assert-Equal {
    param([string]$Name, $Actual, $Expected)
    if ("$Actual" -ceq "$Expected") { $script:passed++; return }
    $script:failed++
    Write-Host "FAIL $Name`n     expected <$Expected>`n     actual   <$Actual>" -ForegroundColor Red
}
function New-File { param([string]$RelativePath) [void](New-Item -ItemType File -Path (Join-Path $ServerRoot $RelativePath) -Force) }
function Reset-Server {
    Set-Location ([IO.Path]::GetTempPath())
    if (Test-Path $work) { Remove-Item $work -Recurse -Force }
    [void](New-Item -ItemType Directory -Path (Join-Path $ServerRoot 'config') -Force)
    Set-Location $ServerRoot
}
function Write-Host { param([Parameter(Position = 0)]$Object, $ForegroundColor, [switch]$NoNewline) if ("$Object" -like 'FAIL*') { [Console]::WriteLine($Object) } }

$fixtures = @{
    'https://piston-meta.mojang.com/mc/game/version_manifest_v2.json' = '{"versions":[{"id":"26.4-rc-1","type":"snapshot","url":"u:26.4"},{"id":"26.1.2","type":"release","url":"u:26.1.2"},{"id":"1.21.1","type":"release","url":"u:1.21.1"},{"id":"1.20.4","type":"release","url":"u:1.20.4"},{"id":"1.16.5","type":"release","url":"u:1.16.5"},{"id":"1.12.2","type":"release","url":"u:1.12.2"}]}'
    'u:26.1.2' = '{"javaVersion":{"majorVersion":25},"downloads":{"server":{"url":"v","sha1":"abc","size":5}}}'
    'u:1.21.1' = '{"javaVersion":{"majorVersion":21}}'
    'u:1.20.4' = '{"javaVersion":{"majorVersion":17}}'
    'u:1.16.5' = '{"javaVersion":{"majorVersion":8}}'
    'u:1.12.2' = '{"javaVersion":{"majorVersion":8}}'
    'https://fill.papermc.io/v3/projects/paper' = '{"versions":{"26.4":["26.4.1","26.4-rc-2"],"1.21":["1.21.4"]}}'
    'https://fill.papermc.io/v3/projects/paper/versions/26.4.1/builds/latest' = '{"channel":"ALPHA","downloads":{"server:default":{"name":"paper-26.4.1-3.jar","checksums":{"sha256":"aa"},"size":1,"url":"p"}}}'
    'https://fill.papermc.io/v3/projects/paper/versions/1.21.4/builds/latest' = '{"channel":"STABLE","downloads":{"server:default":{"name":"paper-1.21.4-232.jar","checksums":{"sha256":"bb"},"size":1,"url":"p"}}}'
    'https://meta.fabricmc.net/v2/versions/game' = '[{"version":"26.4.1-rc-1","stable":false},{"version":"26.1.2","stable":true},{"version":"1.21.1","stable":true}]'
    'https://meta.fabricmc.net/v2/versions/loader' = '[{"version":"0.21.0","stable":false},{"version":"0.20.1","stable":true}]'
    'https://meta.fabricmc.net/v2/versions/installer' = '[{"version":"2.0.1","stable":true}]'
    'https://maven.neoforged.net/api/maven/versions/releases/net/neoforged/neoforge' = '{"versions":["0.25w14craftmine.3-beta","21.1.76","21.1.77","21.1.78-beta","26.1.2.5-beta"]}'
}
function Invoke-RestMethod {
    param([string]$Uri, $TimeoutSec, $UserAgent)
    if ($Uri -like '*.sha256') { return ('a' * 64) + "`n" }
    if (-not $fixtures.ContainsKey($Uri)) { throw "no fixture for $Uri" }
    return $fixtures[$Uri] | ConvertFrom-Json
}

try {
    # Forge and NeoForge detection
    foreach ($case in @(
            @('neoforged\neoforge\21.1.77', '1.21.1', 21), @('neoforged\neoforge\20.4.237', '1.20.4', 17),
            @('neoforged\neoforge\21.0.10-beta', '1.21', 21), @('neoforged\neoforge\26.1.0.5', '26.1', 25),
            @('neoforged\neoforge\26.1.2.5', '26.1.2', 25), @('neoforged\forge\1.20.1-47.1.79', '1.20.1', 17),
            @('minecraftforge\forge\1.20.1-47.2.0', '1.20.1', 17))) {
        Reset-Server
        New-File "libraries\net\$($case[0])\win_args.txt"
        New-File 'user_jvm_args.txt'
        $version = (Get-McVersionDetection (Get-ForgeInstall) 'unused').Version
        Assert-Equal "$($case[0]) Minecraft version" $version $case[1]
        Assert-Equal "$($case[0]) Java" (Get-RequiredJavaMajor $version) $case[2]
    }
    Reset-Server
    New-File 'user_jvm_args.txt'
    foreach ($v in '1.20.1-47.2.0', '1.20.1-47.10.0') { New-File "libraries\net\minecraftforge\forge\$v\win_args.txt" }
    Assert-Equal 'newest Forge wins without run.bat' (Get-ForgeInstall).Name 'Forge 1.20.1-47.10.0'
    Set-Content 'run.bat' 'java @user_jvm_args.txt @libraries/net/minecraftforge/forge/1.20.1-47.2.0/win_args.txt %*'
    Assert-Equal 'run.bat names the active Forge' (Get-ForgeInstall).Name 'Forge 1.20.1-47.2.0'

    # Fabric detection
    Reset-Server
    Assert-Equal 'current Fabric jar name' (Get-ServerType 'fabric-server-mc.1.21.1-loader.0.16.5-launcher.1.0.1.jar').Type 'fabric'
    Add-Type -AssemblyName System.IO.Compression, System.IO.Compression.FileSystem
    $zip = [IO.Compression.ZipFile]::Open((Join-Path $ServerRoot 'server.jar'), 'Create')
    $writer = New-Object IO.StreamWriter($zip.CreateEntry('version.json').Open())
    $writer.Write('{"id":"1.21.4"}'); $writer.Close(); $zip.Dispose()
    Assert-Equal 'fabric-server-launch version comes from server.jar' (Get-McVersionDetection (Get-ServerType 'fabric-server-launch.jar') 'fabric-server-launch.jar').Version '1.21.4'

    # Java requirements
    Reset-Server
    Assert-Equal 'cache holds several versions' ((('1.16.5', '1.12.2', '1.20.4', '1.16.5', '1.12.2', '1.20.4') | ForEach-Object { Get-RequiredJavaMajor $_ }) -join ',') '8,8,17,8,8,17'
    Set-Content $JavaRequirementsCachePath '[{"value":[{"version":"1.16.5","majorVersion":8}],"Count":1},{"version":"1.20.4","majorVersion":17}]'
    Assert-Equal 'cache damaged by v2.3.4 recovers' "$(Get-RequiredJavaMajor 1.16.5),$(Get-RequiredJavaMajor 1.20.4)" '8,17'
    Assert-Equal 'old servers have a newest Java' "$(Get-MaxJavaMajor 1.12.2 forge-1.12.2.jar),$(Get-MaxJavaMajor 1.16.5 forge-1.16.5.jar),$(Get-MaxJavaMajor 1.16.5 paper.jar),$(Get-MaxJavaMajor 1.21.1 x)" '8,11,16,'

    # Memory
    foreach ($case in @(@('4', 4096), @('4G', 4096), @('4gb', 4096), @('1.5G', 1536), @('4096', 4096), @('4096M', 4096), @(' 6 g ', 6144), @('0', 0), @('four', ''), @('99999999999G', ''))) {
        Assert-Equal "memory '$($case[0])'" (Convert-RamToMB $case[0]) $case[1]
    }
    Assert-Equal 'suggested heap for 8, 16 and 32G' "$(Get-SuggestedRamMB 8092 $null),$(Get-SuggestedRamMB 16284 $null),$(Get-SuggestedRamMB 32694 $null)" '3072,6144,8192'
    Assert-Equal 'suggested heap fits free memory' (Get-SuggestedRamMB 32694 4700) 3584
    Assert-Equal 'G1 regions follow heap size' "$((Get-G1Flags 8192) -match 'RegionSize=8M'),$((Get-G1Flags 12288) -match 'RegionSize=16M')" 'True,True'

    # Launch arguments and webhook text
    $config = [pscustomobject]@{ jvmFlags = '-Da=1  -Dlog="C:\My Dir\l.xml"'; iniRam = '1G'; maxRam = '2G'; gui = $false; serverType = 'plain'; serverJar = 's.jar'; mcVersion = 'V'; webhookStart = 'Survival server has started, hop on!'; webhookStop = 'Our server has stopped. Back soon' }
    Assert-Equal 'quoted flags stay whole' ((Get-LaunchArgs $config) -join '|') '-Xms1G|-Xmx2G|-Da=1|-Dlog=C:\My Dir\l.xml|-jar|s.jar|--nogui'
    Assert-Equal 'custom start text is kept' (Get-WebhookStartMessage $config) $config.webhookStart
    Assert-Equal 'custom stop text is kept' ((Get-WebhookStopMessage $config 0) -like 'Our server has stopped. Back soon*') 'True'
    foreach ($old in '```\uD83D\uDE80 The server has started.```', 'Server starting...') {
        $config.webhookStart = $old
        Assert-Equal "old default '$old' is replaced" ((Get-WebhookStartMessage $config) -like 'The server is coming online*') 'True'
    }
    Assert-Equal 'crash and clean stop look different' "$((Get-ExitState 0).Title),$((Get-ExitState 1).Title)" 'Server stopped,Server crashed'

    # Config reading
    Set-Content $ConfigPath "{`n  `"maxRam`": `"4G`"`n  `"iniRam`": `"4G`"`n}"
    $message = try { Read-Config } catch { $_.Exception.Message }
    Assert-Equal 'broken JSON names the line' ($message -match 'not valid JSON near line [23]\.') 'True'

    # Server catalogue
    Assert-Equal 'Paper versions' ((Get-InstallableVersions Paper) -join ',') '26.4.1,1.21.4'
    Assert-Equal 'Fabric versions' ((Get-InstallableVersions Fabric) -join ',') '26.1.2,1.21.1'
    Assert-Equal 'NeoForge versions' ((Get-InstallableVersions NeoForge) -join ',') '26.1.2,1.21.1'
    Assert-Equal 'Vanilla versions' ((Get-InstallableVersions Vanilla) -join ',') '26.1.2,1.21.1,1.20.4,1.16.5,1.12.2'
    Assert-Equal 'Paper stability' "$((Get-ServerBuild Paper 26.4.1).Stable),$((Get-ServerBuild Paper 1.21.4).Stable)" 'False,True'
    Assert-Equal 'Fabric uses stable loader' (Get-ServerBuild Fabric 1.21.1).File 'fabric-server-mc.1.21.1-loader.0.20.1-launcher.2.0.1.jar'
    Assert-Equal 'NeoForge prefers a release build' (Get-ServerBuild NeoForge 1.21.1).File 'neoforge-21.1.77-installer.jar'
    Assert-Equal 'NeoForge beta is flagged' (Get-ServerBuild NeoForge 26.1.2).Stable 'False'
    Assert-Equal 'Vanilla checksum' (Get-ServerBuild Vanilla 26.1.2).Algorithm 'SHA1'

    # Downloads
    Reset-Server
    function Invoke-WebRequest { param($Uri, $OutFile, [switch]$UseBasicParsing, $UserAgent) [IO.File]::WriteAllText($OutFile, 'hello') }
    $goodHash = '2cf24dba5fb0a30e26e83b2ac5b9e29e1b161e5c1fa7425e73043362938b9824'
    Save-Download -Url 'x' -Path (Join-Path $ServerRoot 'good.jar') -Hash $goodHash
    Assert-Equal 'verified download is kept' (Get-Content 'good.jar') 'hello'
    $message = try { Save-Download -Url 'x' -Path (Join-Path $ServerRoot 'bad.jar') -Hash ('0' * 64) } catch { $_.Exception.Message }
    Assert-Equal 'bad checksum is refused' "$($message -like '*checksum*'),$(Test-Path 'bad.jar'),$(Test-Path 'bad.jar.part')" 'True,False,False'

    # server.properties
    Reset-Server
    Assert-Equal 'missing file gives the default' (Get-ServerProperty 'motd' 'fallback') 'fallback'
    Set-ServerProperty 'motd' 'First'
    Assert-Equal 'setting creates the file' (Get-Content 'server.properties') 'motd=First'
    $euro = [string][char]0x20AC
    $original = [Text.Encoding]::UTF8.GetBytes("#comment $euro`nmax-players=20`nmotd=old`nlevel-name=caf$([char]0xE9)`nresource-pack=http\://x/y`n")
    [IO.File]::WriteAllBytes((Join-Path $ServerRoot 'server.properties'), $original)
    Set-ServerProperty 'motd' "A\B $euro"
    $text = [IO.File]::ReadAllText((Join-Path $ServerRoot 'server.properties'), [Text.Encoding]::UTF8).Replace("`r`n", "`n")
    Assert-Equal 'only the changed line differs' $text ([Text.Encoding]::UTF8.GetString($original).Replace('motd=old', 'motd=A\\B \u20ac'))
    Assert-Equal 'escaped value reads back' (Get-ServerProperty 'motd' '') "A\B $euro"
    Assert-Equal 'escaped colon is read' (Get-ServerProperty 'resource-pack' '') 'http://x/y'
    Assert-Equal 'UTF-8 value is read' (Get-ServerProperty 'level-name' '') "caf$([char]0xE9)"
    Assert-Equal 'similar names do not match' (Get-ServerProperty 'players' 'none') 'none'

    # Game settings prompts
    $script:answers = New-Object System.Collections.Generic.Queue[string]
    function Read-Host { param($Prompt) if ($script:answers.Count) { return $script:answers.Dequeue() } return '' }
    Reset-Server
    Set-GameSettings
    Assert-Equal 'Enter only records the whitelist' (Get-Content 'server.properties') 'white-list=true'
    foreach ($a in 'My server', 'lots', '0', '8', '4', 'n') { $script:answers.Enqueue($a) }
    Set-GameSettings
    Assert-Equal 'answers are saved, bad numbers re-asked' ((Get-Content 'server.properties') -join ',') 'white-list=false,motd=My server,max-players=8,difficulty=hard'
    Set-GameSettings
    Assert-Equal 'Enter keeps saved answers' ((Get-Content 'server.properties') -join ',') 'white-list=false,motd=My server,max-players=8,difficulty=hard'

    # Firewall
    $script:rules = @()
    function Get-NetFirewallProfile { param($Name) [pscustomobject]@{ Enabled = $script:firewallOn } }
    function Get-NetFirewallApplicationFilter { param($Program) 'filter' }
    function Get-NetFirewallRule { param([Parameter(ValueFromPipeline)]$InputObject) process { $script:rules } }
    function New-Rule { param($Action, $Profiles, $Enabled = 'True') [pscustomobject]@{ Action = $Action; Profile = $Profiles; Enabled = $Enabled; Direction = 'Inbound' } }
    $script:firewallOn = 'True'
    Assert-Equal 'no firewall rule' (Get-FirewallState 'j' 'Private') 'NoRule'
    $script:rules = @(New-Rule 'Allow' 'Domain, Private')
    Assert-Equal 'allowed on this network type' "$(Get-FirewallState 'j' 'Private'),$(Get-FirewallState 'j' 'Public'),$(Get-FirewallState 'j' 'DomainAuthenticated')" 'Allowed,NoRule,Allowed'
    $script:rules += New-Rule 'Block' 'Any'
    Assert-Equal 'a block beats an allow' (Get-FirewallState 'j' 'Private') 'Blocked'
    $script:rules = @(New-Rule 'Block' 'Any' 'False')
    Assert-Equal 'disabled rules are ignored' (Get-FirewallState 'j' 'Private') 'NoRule'
    $script:firewallOn = 'False'
    Assert-Equal 'firewall off' (Get-FirewallState 'j' 'Private') 'Off'

    # Backups
    function Get-ZipEntries {
        $zip = [IO.Compression.ZipFile]::OpenRead((Get-ChildItem 'backups\*.zip').FullName)
        try { return ($zip.Entries.FullName | Sort-Object) -join ',' } finally { $zip.Dispose() }
    }
    Reset-Server
    Assert-Equal 'no world, no world backup' (Backup-Server) 'False'
    Set-Content 'server.properties' 'level-name=my world'
    foreach ($f in 'my world\level.dat', 'my world\session.lock', 'my world\region\r.0.0.mca', 'my world_nether\DIM-1\a.mca', 'plugins\x.jar', 'config\mod.toml', 'config\java\jdk\bin\java.exe', 'logs\latest.log', 'cache\c.jar', 'my world\logs\keep.txt') { New-File $f; Set-Content $f $f }
    Assert-Equal 'world backup succeeds' (Backup-Server) 'True'
    Assert-Equal 'world backup holds the configured world only' (Get-ZipEntries) 'my world/level.dat,my world/logs/keep.txt,my world/region/r.0.0.mca,my world_nether/DIM-1/a.mca'
    Remove-Item 'backups\*'
    Set-Content $ConfigPath '{ broken'
    Assert-Equal 'full backup succeeds even with a broken config' (Backup-Server -Everything) 'True'
    Assert-Equal 'full backup skips Java, logs, caches and backups' (Get-ZipEntries) 'config/mod.toml,config/StartupScript.json,my world/level.dat,my world/logs/keep.txt,my world/region/r.0.0.mca,my world_nether/DIM-1/a.mca,plugins/x.jar,server.properties'
    Remove-Item 'backups\*'
    $lock = [IO.File]::Open((Join-Path $ServerRoot 'my world\level.dat'), 'Open', 'ReadWrite', 'None')
    Assert-Equal 'locked world fails cleanly' "$(Backup-Server),$(@(Get-ChildItem backups).Count)" 'False,0'
    $lock.Dispose()
}
finally {
    Set-Location ([IO.Path]::GetTempPath())
    if (Test-Path $work) { Remove-Item $work -Recurse -Force }
}
[Console]::WriteLine("$script:passed passed, $script:failed failed")
exit ([int]($script:failed -gt 0))
