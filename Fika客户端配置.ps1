<#
.SYNOPSIS
    Fika 客户端一键配置
.DESCRIPTION
    粘贴房主给的分享链接，自动把服务器地址写入 SPT 启动器，无需手动填写。
    支持 fika://IP:端口?udp=端口 或直接粘贴 IP:端口。
.PARAMETER Link
    分享链接。不填则自动读取剪贴板。
.PARAMETER SptPath
    SPT 根目录。默认自动向上查找。
#>
[CmdletBinding()]
param(
    [string]$Link,
    [string]$SptPath,
    [switch]$InstallFika,
    [switch]$HealthCheck
)

$ErrorActionPreference = 'Stop'

function Resolve-SptPaths {
    param([string]$Hint)

    $candidates = @()
    if ($Hint) { $candidates += $Hint }
    if ($PSScriptRoot) { $candidates += $PSScriptRoot }
    try {
        $selfExe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
        $leaf = ''
        if ($selfExe) { $leaf = Split-Path $selfExe -Leaf }
        if ($leaf -and $leaf -notmatch '^(powershell|pwsh)(\.exe)?$') {
            $candidates += (Split-Path $selfExe -Parent)
        }
    }
    catch { }
    $candidates += (Get-Location).Path

    foreach ($start in $candidates) {
        if (-not (Test-Path -LiteralPath $start)) { continue }
        $dir = (Resolve-Path -LiteralPath $start).Path

        if (Test-Path -LiteralPath (Join-Path $dir 'SPT_Runtime\SPT.Server.exe')) {
            return [pscustomobject]@{ RootDir = $dir; RuntimeDir = (Join-Path $dir 'SPT_Runtime') }
        }
        if (Test-Path -LiteralPath (Join-Path $dir 'SPT.Server.exe')) {
            return [pscustomobject]@{ RootDir = (Split-Path $dir -Parent); RuntimeDir = $dir }
        }

        $cur = $dir
        while ($true) {
            if (Test-Path -LiteralPath (Join-Path $cur 'SPT_Runtime\SPT.Server.exe')) {
                return [pscustomobject]@{ RootDir = $cur; RuntimeDir = (Join-Path $cur 'SPT_Runtime') }
            }
            $parent = Split-Path $cur -Parent
            if (-not $parent -or $parent -eq $cur) { break }
            $cur = $parent
        }
    }
    return $null
}

function Clear-Screen {
    try { Clear-Host } catch { }
}

function Read-JsonFile {
    param([string]$Path)
    $raw = Get-Content -LiteralPath $Path -Raw -Encoding UTF8
    $clean = [regex]::Replace($raw, '(?m)^\s*//.*$', '')
    $clean = [regex]::Replace($clean, ',(\s*[}\]])', '$1')
    return ($clean | ConvertFrom-Json)
}

function Save-JsonFile {
    param([string]$Path, $Object)
    if (Test-Path -LiteralPath $Path) {
        Copy-Item -LiteralPath $Path -Destination ($Path + '.bak') -Force
    }
    $json = $Object | ConvertTo-Json -Depth 30
    [System.IO.File]::WriteAllText($Path, $json, (New-Object System.Text.UTF8Encoding($false)))
}

function Parse-FikaLink {
    param([string]$Text)
    if (-not $Text) { return $null }
    $Text = $Text.Trim()

    # fika://host:port?udp=xxxx
    if ($Text -match 'fika://([^:/\s]+):(\d{1,5})(?:\?udp=(\d{1,5}))?') {
        $udp = 0
        if ($matches[3]) { $udp = [int]$matches[3] }
        return [pscustomobject]@{
            Host    = $matches[1]
            TcpPort = [int]$matches[2]
            UdpPort = $udp
        }
    }

    # 直接粘贴 host:port
    if ($Text -match '([0-9a-zA-Z\.\-]+):(\d{1,5})') {
        return [pscustomobject]@{
            Host    = $matches[1]
            TcpPort = [int]$matches[2]
            UdpPort = 0
        }
    }

    return $null
}

function Read-CfgFile {
    param([string]$Path)
    $lines = @(Get-Content -LiteralPath $Path -Encoding UTF8)
    $entries = @()
    $cat = 'General'
    for ($i = 0; $i -lt $lines.Count; $i++) {
        $l = $lines[$i]
        if ($l -match '^\s*\[(.+?)\]\s*$') { $cat = $Matches[1].Trim(); continue }
        if ($l -match '^\s*[#;]') { continue }
        if ($l -match '^\s*([^=]+?)\s*=\s*(.*)$') {
            $entries += [pscustomobject]@{ Index = $i; Category = $cat; Key = $Matches[1].Trim(); Value = $Matches[2].Trim() }
        }
    }
    return $entries
}

function Set-FikaCfgValue {
    param([string]$Path, [string]$Key, [string]$Value)
    $entry = (Read-CfgFile -Path $Path | Where-Object { $_.Category -eq 'Network' -and $_.Key -eq $Key } | Select-Object -First 1)
    if (-not $entry) { return $false }

    $bytes = [System.IO.File]::ReadAllBytes($Path)
    $hasBom = ($bytes.Length -ge 3 -and $bytes[0] -eq 0xEF -and $bytes[1] -eq 0xBB -and $bytes[2] -eq 0xBF)
    $raw = [System.IO.File]::ReadAllText($Path, [System.Text.Encoding]::UTF8)
    $parts = [regex]::Split($raw, "(`r`n|`n)")
    $idx = $entry.Index * 2
    if ($idx -ge $parts.Count) { return $false }
    $parts[$idx] = ($entry.Key + ' = ' + $Value)
    Copy-Item -LiteralPath $Path -Destination ($Path + '.bak') -Force
    [System.IO.File]::WriteAllText($Path, (-join $parts), (New-Object System.Text.UTF8Encoding($hasBom)))
    return $true
}

function Sync-FikaClientConfig {
    param([string]$ForceIp = '', [int]$UdpPort)

    $path = Join-Path $script:RootDir 'BepInEx\config\com.fika.core.cfg'
    if (-not (Test-Path -LiteralPath $path)) {
        return [pscustomobject]@{ Ok = $false; Message = '未找到 com.fika.core.cfg，请先启动一次游戏生成配置。' }
    }

    $ok = @()
    $ok += (Set-FikaCfgValue -Path $path -Key 'Force IP' -Value $ForceIp)
    if ($UdpPort -gt 0) {
        $ok += (Set-FikaCfgValue -Path $path -Key 'UDP Port' -Value ([string]$UdpPort))
    }
    $ok += (Set-FikaCfgValue -Path $path -Key 'Use NAT Punching' -Value 'false')
    $ok += (Set-FikaCfgValue -Path $path -Key 'Use Fika NAT Punch Server' -Value 'false')
    $ok += (Set-FikaCfgValue -Path $path -Key 'Use Port Mapping' -Value 'false')

    $failed = @($ok | Where-Object { -not $_ }).Count
    if ($failed -eq 0) {
        $msg = 'Fika 设置已同步：Force IP=' + $(if ($ForceIp) { $ForceIp } else { '空' })
        if ($UdpPort -gt 0) { $msg += ('，UDP端口=' + $UdpPort) }
        $msg += '，NAT穿透/UPnP 已关闭'
        return [pscustomobject]@{ Ok = $true; Message = $msg }
    }
    return [pscustomobject]@{ Ok = $false; Message = ('有 ' + $failed + ' 项写入失败，可能配置文件被游戏占用。') }
}

function Start-SptLauncher {
    $exe = Join-Path $script:RuntimeDir 'SPT.Launcher.exe'
    if (-not (Test-Path -LiteralPath $exe)) {
        return [pscustomobject]@{ Ok = $false; Message = ('找不到 SPT.Launcher.exe：' + $exe) }
    }
    if (Get-Process -Name 'SPT.Launcher' -ErrorAction SilentlyContinue) {
        return [pscustomobject]@{ Ok = $true; Message = 'SPT 启动器已在运行。' }
    }
    try {
        Start-Process -FilePath $exe -WorkingDirectory $script:RuntimeDir
        Start-Sleep -Seconds 1
        return [pscustomobject]@{ Ok = $true; Message = 'SPT 启动器已启动。' }
    }
    catch {
        return [pscustomobject]@{ Ok = $false; Message = ('启动启动器失败：' + $_.Exception.Message) }
    }
}

# ============================================================
# Fika 本体安装（内嵌包）
# ============================================================
# __FIKA_PAYLOAD__
$script:FikaPayloadBase64 = ''

function Install-FikaPayload {
    if (-not $script:FikaPayloadBase64) {
        return [pscustomobject]@{ Ok = $false; Message = '当前是脚本版，未内嵌 Fika 包；请使用打包后的 exe。' }
    }

    $tmp = Join-Path $env:TEMP ('fikapkg_' + [guid]::NewGuid().ToString('N'))
    try {
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        $zip = Join-Path $tmp 'p.zip'
        [System.IO.File]::WriteAllBytes($zip, [Convert]::FromBase64String($script:FikaPayloadBase64))

        $x = Join-Path $tmp 'x'
        Expand-Archive -LiteralPath $zip -DestinationPath $x -Force

        if (Test-Path -LiteralPath (Join-Path $x 'BepInEx')) {
            Copy-Item -LiteralPath (Join-Path $x 'BepInEx') -Destination $script:RootDir -Recurse -Force
        }
        if (Test-Path -LiteralPath (Join-Path $x 'SPT_Runtime')) {
            Get-ChildItem -LiteralPath (Join-Path $x 'SPT_Runtime') -Force | ForEach-Object {
                Copy-Item -LiteralPath $_.FullName -Destination $script:RuntimeDir -Recurse -Force
            }
        }
        return [pscustomobject]@{ Ok = $true; Message = 'Fika 本体已安装（客户端 + 服务端 + Headless）。' }
    }
    catch {
        return [pscustomobject]@{ Ok = $false; Message = ('安装失败：' + $_.Exception.Message) }
    }
    finally {
        Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Add-LauncherServer {
    param([string]$Address, [string]$Name)

    $path = Join-Path $script:RuntimeDir 'user\Launcher\LauncherSettings.json'
    if (-not (Test-Path -LiteralPath $path)) {
        return [pscustomobject]@{ Ok = $false; Message = '找不到启动器配置：' + $path }
    }

    $ls = Read-JsonFile -Path $path
    $entries = @()
    $found = $false

    foreach ($s in @($ls.Servers)) {
        if ($null -eq $s) { continue }
        if ($s.IpAddress -eq $Address) {
            $entries += [pscustomobject]@{ Name = $Name; IpAddress = $Address; ServerId = $s.ServerId }
            $found = $true
        }
        else {
            $entries += [pscustomobject]@{ Name = $s.Name; IpAddress = $s.IpAddress; ServerId = $s.ServerId }
        }
    }

    if (-not $found) {
        $entries += [pscustomobject]@{
            Name      = $Name
            IpAddress = $Address
            ServerId  = [DateTimeOffset]::UtcNow.ToUnixTimeSeconds().ToString()
        }
    }

    $ls | Add-Member -NotePropertyName Servers -NotePropertyValue $entries -Force
    Save-JsonFile -Path $path -Object $ls
    return [pscustomobject]@{ Ok = $true; Message = $(if ($found) { '已更新已有条目' } else { '已添加新条目' }) }
}

# ============================================================
# 体检 / 启动器清理
# ============================================================
function Ensure-ClientPaths {
    if (-not $script:ToolDir) {
        $script:ToolDir = $PSScriptRoot
        try {
            $selfExe = [System.Diagnostics.Process]::GetCurrentProcess().MainModule.FileName
            $leaf = ''
            if ($selfExe) { $leaf = Split-Path $selfExe -Leaf }
            if ($leaf -and $leaf -notmatch '^(powershell|pwsh)(\.exe)?$') { $script:ToolDir = Split-Path $selfExe -Parent }
        }
        catch { }
        if (-not $script:ToolDir) { $script:ToolDir = (Get-Location).Path }
    }
    if ($script:RootDir -and $script:RuntimeDir) { return $true }
    $paths = Resolve-SptPaths -Hint $SptPath
    if (-not $paths) { return $false }
    $script:RootDir = $paths.RootDir
    $script:RuntimeDir = $paths.RuntimeDir
    return $true
}

function Ensure-Crc32Type {
    if ('FikaTool.Crc32' -as [type]) { return }
    Add-Type -TypeDefinition @'
using System;
using System.IO;
namespace FikaTool {
    public static class Crc32 {
        static readonly uint[] Table = CreateTable();
        static uint[] CreateTable() {
            var t = new uint[256];
            for (uint i = 0; i < 256; i++) {
                uint c = i;
                for (int k = 0; k < 8; k++) { c = ((c & 1) != 0) ? (0xEDB88320u ^ (c >> 1)) : (c >> 1); }
                t[i] = c;
            }
            return t;
        }
        public static string ComputeHex(string path) {
            uint crc = 0xFFFFFFFFu;
            using (var fs = File.OpenRead(path)) {
                var buf = new byte[65536];
                int n;
                while ((n = fs.Read(buf, 0, buf.Length)) > 0) {
                    for (int i = 0; i < n; i++) { crc = Table[(int)((crc ^ buf[i]) & 0xFF)] ^ (crc >> 8); }
                }
            }
            crc ^= 0xFFFFFFFFu;
            return crc.ToString("X8");
        }
    }
}
'@
}

function Get-FileCrc32 {
    param([string]$Path)
    Ensure-Crc32Type
    return [FikaTool.Crc32]::ComputeHex($Path)
}

function Get-LauncherSettingsPath { return (Join-Path $script:RuntimeDir 'user\Launcher\LauncherSettings.json') }

function Get-LauncherServers {
    $p = Get-LauncherSettingsPath
    if (-not (Test-Path -LiteralPath $p)) { return @() }
    try { $j = Read-JsonFile -Path $p; return @($j.Servers) } catch { return @() }
}

function Save-LauncherServers {
    param($Servers)
    $p = Get-LauncherSettingsPath
    if (-not (Test-Path -LiteralPath $p)) { return $false }
    try {
        $j = Read-JsonFile -Path $p
        $j | Add-Member -NotePropertyName Servers -NotePropertyValue @($Servers) -Force
        Save-JsonFile -Path $p -Object $j
        return $true
    }
    catch { return $false }
}

function Remove-DuplicateLauncherEntries {
    param([string]$KeepAddress)

    $p = Get-LauncherSettingsPath
    if (-not (Test-Path -LiteralPath $p)) {
        return [pscustomobject]@{ Ok = $false; Removed = 0; Left = 0; Message = '找不到启动器配置。' }
    }

    $servers = @(Get-LauncherServers)
    $best = @{}
    $order = @()
    $removed = 0

    foreach ($s in $servers) {
        if ($null -eq $s) { continue }
        $key = ([string]$s.IpAddress).Trim().ToLower()
        if (-not $key) { continue }
        if (-not $best.ContainsKey($key)) {
            $best[$key] = $s
            $order += $key
        }
        elseif ([string]$s.ServerId -gt [string]$best[$key].ServerId) {
            $best[$key] = $s
            $removed++
        }
        else { $removed++ }
    }

    $out = @()
    foreach ($k in $order) { $out += $best[$k] }

    if ($KeepAddress) {
        $kept = @()
        foreach ($s in $out) {
            $n = [string]$s.Name
            if ($n -like 'Fika 联机*' -and ([string]$s.IpAddress) -ne $KeepAddress) { $removed++; continue }
            $kept += $s
        }
        $out = $kept
    }

    if ($removed -gt 0) {
        if (-not (Save-LauncherServers -Servers $out)) {
            return [pscustomobject]@{ Ok = $false; Removed = 0; Left = $out.Count; Message = '写入启动器失败。' }
        }
    }

    return [pscustomobject]@{
        Ok      = $true
        Removed = $removed
        Left    = $out.Count
        Message = $(if ($removed -gt 0) { '已清理 ' + $removed + ' 个重复/过期条目' } else { '没有需要清理的条目' })
    }
}

function Get-FikaCfgValue {
    param([string]$Key)
    $p = Join-Path $script:RootDir 'BepInEx\config\com.fika.core.cfg'
    if (-not (Test-Path -LiteralPath $p)) { return $null }
    $e = Read-CfgFile -Path $p | Where-Object { $_.Category -eq 'Network' -and $_.Key -eq $Key } | Select-Object -First 1
    if ($e) { return [string]$e.Value }
    return $null
}

function Test-TcpPort {
    param([string]$HostName, [int]$Port, [int]$TimeoutMs = 5000)
    $client = New-Object System.Net.Sockets.TcpClient
    try {
        $iar = $client.BeginConnect($HostName, $Port, $null, $null)
        if (-not $iar.AsyncWaitHandle.WaitOne($TimeoutMs)) { return $false }
        $client.EndConnect($iar)
        return $true
    }
    catch { return $false }
    finally { $client.Close() }
}

function Compare-ModList {
    param([string]$ListPath)

    $missing = @()
    $diff = @()
    $checked = 0
    $root = Join-Path $script:RootDir 'BepInEx\plugins'

    foreach ($line in @(Get-Content -LiteralPath $ListPath -Encoding UTF8 -ErrorAction SilentlyContinue)) {
        if (-not $line -or $line.StartsWith('#')) { continue }
        $parts = $line -split "`t"
        if ($parts.Count -lt 5 -or $parts[0] -ne 'client') { continue }
        $checked++
        $rel = $parts[1]
        $want = $parts[3]
        $local = Join-Path $root $rel
        if (-not (Test-Path -LiteralPath $local)) {
            $missing += $rel
            continue
        }
        try {
            $crc = Get-FileCrc32 -Path $local
            if ($want -and $crc -ne $want) { $diff += ($rel + '（' + $crc + ' ≠ ' + $want + '）') }
        }
        catch { }
    }

    return [pscustomobject]@{ Checked = $checked; Missing = $missing; Diff = $diff }
}

function Invoke-ClientHealthCheck {
    if (-not (Ensure-ClientPaths)) {
        Write-Host ' 未能定位 SPT 目录。' -ForegroundColor Red
        return
    }

    Clear-Screen
    Write-Host ('=' * 56) -ForegroundColor DarkCyan
    Write-Host ' 一键体检' -ForegroundColor Cyan
    Write-Host ('=' * 56) -ForegroundColor DarkCyan
    Write-Host (' SPT 目录：' + $script:RootDir) -ForegroundColor DarkGray
    Write-Host ''

    $rows = @()

    $need = ''
    $core = Join-Path $script:RuntimeDir 'SPT_Data\configs\core.json'
    if (Test-Path -LiteralPath $core) {
        try { $need = [string](Read-JsonFile -Path $core).compatibleTarkovVersion } catch { }
    }
    $eft = ''
    try { $eft = [string](Get-Item -LiteralPath (Join-Path $script:RootDir 'EscapeFromTarkov.exe')).VersionInfo.FileVersion } catch { }
    if (-not $eft) {
        $rows += [pscustomobject]@{ Name = 'EFT'; Status = 'FAIL'; Detail = '找不到 EscapeFromTarkov.exe' }
    }
    elseif ($need -and $eft -ne $need) {
        $rows += [pscustomobject]@{ Name = 'EFT 版本'; Status = 'WARN'; Detail = ('本机 ' + $eft + '，房主要求 ' + $need) }
    }
    else {
        $rows += [pscustomobject]@{ Name = 'EFT 版本'; Status = 'OK'; Detail = ($eft + $(if ($need) { '（符合）' } else { '' })) }
    }

    $sptVer = ''
    try { $sptVer = [string](Get-Item -LiteralPath (Join-Path $script:RuntimeDir 'SPT.Server.dll')).VersionInfo.FileVersion } catch { }
    if ($sptVer) { $rows += [pscustomobject]@{ Name = 'SPT'; Status = 'OK'; Detail = $sptVer } }
    else { $rows += [pscustomobject]@{ Name = 'SPT'; Status = 'FAIL'; Detail = '找不到 SPT.Server.dll' } }

    $coreDll = Join-Path $script:RootDir 'BepInEx\plugins\Fika\Fika.Core.dll'
    if (Test-Path -LiteralPath $coreDll) {
        $fv = ''
        try { $fv = [string](Get-Item -LiteralPath $coreDll).VersionInfo.FileVersion } catch { }
        $rows += [pscustomobject]@{ Name = 'Fika 客户端'; Status = 'OK'; Detail = $fv }
    }
    else {
        $rows += [pscustomobject]@{ Name = 'Fika 客户端'; Status = 'FAIL'; Detail = '未安装（重新运行本程序可自动安装）' }
    }

    $headlessDll = Join-Path $script:RootDir 'BepInEx\plugins\Fika\Fika.Headless.dll'
    $hlVer = ''
    if (Test-Path -LiteralPath $headlessDll) { try { $hlVer = [string](Get-Item -LiteralPath $headlessDll).VersionInfo.FileVersion } catch { } }
    $rows += [pscustomobject]@{ Name = 'Fika Headless'; Status = 'OK'; Detail = $(if ($hlVer) { $hlVer } else { '未安装（可选）' }) }

    $cfgPath = Join-Path $script:RootDir 'BepInEx\config\com.fika.core.cfg'
    $parsed = $null
    if ($Link) { $parsed = Parse-FikaLink -Text $Link }
    if (-not $parsed) {
        try {
            $clip = Get-Clipboard -Raw -ErrorAction Stop
            if ($clip -and ($clip -match 'fika://' -or $clip -match '\d+\.\d+\.\d+\.\d+:\d+')) { $parsed = Parse-FikaLink -Text $clip }
        }
        catch { }
    }

    if (-not (Test-Path -LiteralPath $cfgPath)) {
        $rows += [pscustomobject]@{ Name = 'Fika 配置'; Status = 'FAIL'; Detail = '缺失（先启动一次游戏生成）' }
    }
    else {
        $force = Get-FikaCfgValue -Key 'Force IP'
        $udp = Get-FikaCfgValue -Key 'UDP Port'
        $nat = Get-FikaCfgValue -Key 'Use NAT Punching'
        $fnat = Get-FikaCfgValue -Key 'Use Fika NAT Punch Server'
        $upnp = Get-FikaCfgValue -Key 'Use Port Mapping'
        $bad = @()
        if ($parsed) {
            if ($force -ne $parsed.Host) { $bad += ('Force IP=' + $force + '，链接是 ' + $parsed.Host) }
            $expectUdp = $(if ($parsed.UdpPort -gt 0) { $parsed.UdpPort } else { $parsed.TcpPort })
            if ($udp -ne [string]$expectUdp) { $bad += ('UDP Port=' + $udp + '，链接是 ' + $expectUdp) }
        }
        if ($nat -ne 'false') { $bad += ('NAT=' + $nat) }
        if ($fnat -ne 'false') { $bad += ('FikaNAT=' + $fnat) }
        if ($upnp -ne 'false') { $bad += ('UPnP=' + $upnp) }
        if ($bad.Count -eq 0) { $rows += [pscustomobject]@{ Name = 'Fika 配置'; Status = 'OK'; Detail = ('Force IP=' + $force + '，UDP Port=' + $udp) } }
        else { $rows += [pscustomobject]@{ Name = 'Fika 配置'; Status = 'WARN'; Detail = ($bad -join '；') } }
    }

    $servers = @(Get-LauncherServers)
    $dupExtra = 0
    if ($servers.Count -gt 0) {
        $groups = @($servers | Group-Object -Property IpAddress)
        $dupExtra = $servers.Count - $groups.Count
    }
    if ($dupExtra -gt 0) {
        $rows += [pscustomobject]@{ Name = '启动器条目'; Status = 'WARN'; Detail = ([string]$servers.Count + ' 个，其中 ' + $dupExtra + ' 个重复') }
    }
    else {
        $rows += [pscustomobject]@{ Name = '启动器条目'; Status = 'OK'; Detail = ([string]$servers.Count + ' 个') }
    }

    if ($parsed) {
        $addr = $parsed.Host + ':' + $parsed.TcpPort
        $exists = @(Get-LauncherServers | Where-Object { $null -ne $_ -and ([string]$_.IpAddress).Trim() -eq $addr }).Count -gt 0
        if ($exists) { $rows += [pscustomobject]@{ Name = '房主服务器'; Status = 'OK'; Detail = $addr } }
        else { $rows += [pscustomobject]@{ Name = '房主服务器'; Status = 'WARN'; Detail = ('启动器里没有 ' + $addr) } }

        if (Test-TcpPort -HostName $parsed.Host -Port $parsed.TcpPort) {
            $rows += [pscustomobject]@{ Name = 'TCP 连通'; Status = 'OK'; Detail = ($addr + ' 可达') }
        }
        else {
            $rows += [pscustomobject]@{ Name = 'TCP 连通'; Status = 'WARN'; Detail = ($addr + ' 不可达（房主没开服或 FRP 掉线）') }
        }
    }

    $listPath = Join-Path $script:ToolDir 'Mod清单.txt'
    if (-not $listPath -or -not (Test-Path -LiteralPath $listPath)) {
        $rows += [pscustomobject]@{ Name = 'Mod 清单'; Status = 'WARN'; Detail = '未找到 Mod清单.txt（房主可导出后发给你）' }
    }
    else {
        $cmp = Compare-ModList -ListPath $listPath
        if ($cmp.Missing.Count -eq 0 -and $cmp.Diff.Count -eq 0) {
            $rows += [pscustomobject]@{ Name = 'Mod 比对'; Status = 'OK'; Detail = ('核对 ' + $cmp.Checked + ' 个文件全部一致') }
        }
        else {
            $detail = @()
            if ($cmp.Missing.Count -gt 0) { $detail += ('缺少 ' + $cmp.Missing.Count + ' 个：' + (($cmp.Missing | Select-Object -First 3) -join '，')) }
            if ($cmp.Diff.Count -gt 0) { $detail += ('不一致 ' + $cmp.Diff.Count + ' 个：' + (($cmp.Diff | Select-Object -First 2) -join '，')) }
            $rows += [pscustomobject]@{ Name = 'Mod 比对'; Status = 'FAIL'; Detail = ($detail -join '；') }
        }
    }

    $okCount = 0
    $warnCount = 0
    $failCount = 0
    foreach ($r in $rows) {
        $color = 'White'
        switch ($r.Status) {
            'OK' { $color = 'Green'; $okCount++ }
            'WARN' { $color = 'Yellow'; $warnCount++ }
            default { $color = 'Red'; $failCount++ }
        }
        Write-Host ('  [' + $r.Status.PadRight(4) + '] ' + $r.Name.PadRight(14) + ' ' + $r.Detail) -ForegroundColor $color
    }

    Write-Host ''
    Write-Host ('  正常 ' + $okCount + ' 项，警告 ' + $warnCount + ' 项，失败 ' + $failCount + ' 项') -ForegroundColor $(if ($failCount -gt 0) { 'Red' } elseif ($warnCount -gt 0) { 'Yellow' } else { 'Green' })

    Write-Host ''
    if (Confirm-ClientAction '是否自动修复配置（写入 Force IP / UDP 端口 / 补启动器条目 / 清理重复）？') {
        if ($parsed) {
            $expectUdp = $(if ($parsed.UdpPort -gt 0) { $parsed.UdpPort } else { $parsed.TcpPort })
            $c = Sync-FikaClientConfig -ForceIp $parsed.Host -UdpPort $expectUdp
            Write-Host ('  ' + $c.Message) -ForegroundColor $(if ($c.Ok) { 'Green' } else { 'Yellow' })
            $a = Add-LauncherServer -Address ($parsed.Host + ':' + $parsed.TcpPort) -Name ('Fika 联机 (' + $parsed.TcpPort + ')')
            Write-Host ('  ' + $a.Message) -ForegroundColor $(if ($a.Ok) { 'Green' } else { 'Yellow' })
            $d = Remove-DuplicateLauncherEntries -KeepAddress ($parsed.Host + ':' + $parsed.TcpPort)
            Write-Host ('  ' + $d.Message) -ForegroundColor $(if ($d.Ok) { 'Green' } else { 'Yellow' })
        }
        else {
            $c = Sync-FikaClientConfig -ForceIp '' -UdpPort 0
            Write-Host ('  ' + $c.Message) -ForegroundColor $(if ($c.Ok) { 'Green' } else { 'Yellow' })
        }
        Write-Host '  修改后请完全退出游戏再重新进。' -ForegroundColor Yellow
    }
}

function Confirm-ClientAction {
    param([string]$Message)
    Write-Host ''
    Write-Host $Message -ForegroundColor Yellow
    $v = $null
    try { $v = Read-Host '  确认请输入 y' } catch { return $false }
    if ($null -eq $v) { return $false }
    $a = ([string]$v).Trim().ToLower()
    return ($a -eq 'y' -or $a -eq 'yes')
}

function Read-ClientChoice {
    param([string]$Prompt = '请选择')
    Write-Host ''
    Write-Host ($Prompt + ' > ') -ForegroundColor Green -NoNewline
    $v = Read-Host
    if ($null -eq $v) { return '' }
    return ([string]$v).Trim()
}

function Write-Item {
    param([string]$Key, [string]$Text)
    Write-Host ('  [' + $Key + '] ') -ForegroundColor Yellow -NoNewline
    Write-Host $Text -ForegroundColor White
}

function Pause-Client {
    Write-Host ''
    Write-Host '按回车键继续...' -ForegroundColor DarkGray -NoNewline
    [void](Read-Host)
}

# ============================================================
# 入口
# ============================================================
function Invoke-QuickConfig {
Clear-Screen
Write-Host ('=' * 56) -ForegroundColor DarkCyan
Write-Host ' Fika 客户端一键配置' -ForegroundColor Cyan
Write-Host ('=' * 56) -ForegroundColor DarkCyan

$paths = Resolve-SptPaths -Hint $SptPath
if (-not $paths) {
    Write-Host ''
    Write-Host ' 未能定位 SPT 目录。' -ForegroundColor Red
    Write-Host ' 请把本程序放在 SPT 根目录，或用 -SptPath 指定。' -ForegroundColor Yellow
    Write-Host ''
    Pause-Client
    return
}

$script:RootDir = $paths.RootDir
$script:RuntimeDir = $paths.RuntimeDir
Write-Host (' SPT 目录：' + $script:RootDir) -ForegroundColor DarkGray

if ($InstallFika) {
    $r = Install-FikaPayload
    if ($r.Ok) {
        Write-Host ('[成功] ' + $r.Message) -ForegroundColor Green
    }
    else {
        Write-Host ('[失败] ' + $r.Message) -ForegroundColor Red
    }
    Pause-Client
    return
}

# 未安装 Fika 时自动安装内嵌包
$coreDll = Join-Path $script:RootDir 'BepInEx\plugins\Fika\Fika.Core.dll'
if (-not (Test-Path -LiteralPath $coreDll)) {
    Write-Host ''
    Write-Host ' 未检测到 Fika，正在自动安装...' -ForegroundColor Yellow
    $ir = Install-FikaPayload
    if ($ir.Ok) {
        Write-Host (' [成功] ' + $ir.Message) -ForegroundColor Green
        Write-Host ' 安装完成后请重启游戏。' -ForegroundColor Yellow
    }
    else {
        Write-Host (' [提示] ' + $ir.Message) -ForegroundColor Yellow
    }
}

# 取链接：参数 > 剪贴板 > 手动
$text = ''
if ($Link) {
    $text = $Link
    Write-Host ' 使用参数传入的链接。' -ForegroundColor DarkGray
}
else {
    try {
        $clip = Get-Clipboard -Raw -ErrorAction Stop
        if ($clip -and ($clip -match 'fika://' -or $clip -match '\d+\.\d+\.\d+\.\d+:\d+')) {
            $text = $clip
            Write-Host ' 已从剪贴板读取到链接。' -ForegroundColor DarkGray
        }
    }
    catch { }
}

if (-not $text) {
    Write-Host ''
    Write-Host ' 请粘贴房主给的分享链接（形如 fika://1.2.3.4:44921?udp=44921）：' -ForegroundColor Yellow
    $text = ([string](Read-Host ' 链接')).Trim()
}

$parsed = Parse-FikaLink -Text $text
if (-not $parsed) {
    Write-Host ''
    Write-Host ' 无法识别链接。请确认复制完整。' -ForegroundColor Red
    Write-Host ''
    Pause-Client
    return
}

$address = $parsed.Host + ':' + $parsed.TcpPort

Write-Host ''
Write-Host (' 识别到服务器：' + $address) -ForegroundColor Green
if ($parsed.UdpPort -gt 0) {
    Write-Host (' 游戏端口    ：' + $parsed.UdpPort) -ForegroundColor Green
}

# 启动器运行时写配置可能被覆盖
if (Get-Process -Name 'SPT.Launcher' -ErrorAction SilentlyContinue) {
    Write-Host ''
    Write-Host ' 提示：SPT 启动器正在运行，请先关闭它再继续，否则配置会被覆盖。' -ForegroundColor Yellow
    Write-Host ' 关闭后按回车继续，或直接关闭本窗口。' -ForegroundColor DarkGray
    [void](Read-Host)
}

Write-Host ''
Write-Host (' 将写入启动器服务器列表：' + $address) -ForegroundColor White
$ans = ([string](Read-Host ' 回车确认，输入 n 取消')).Trim().ToLower()
if ($ans -eq 'n') {
    Write-Host ' 已取消。' -ForegroundColor DarkGray
    Read-Host '按回车退出'
    exit 0
}

$name = 'Fika 联机 (' + $parsed.TcpPort + ')'
$r = Add-LauncherServer -Address $address -Name $name
$parsedUdp = $(if ($parsed.UdpPort -gt 0) { $parsed.UdpPort } else { $parsed.TcpPort })
$c = Sync-FikaClientConfig -ForceIp $parsed.Host -UdpPort $parsedUdp

Write-Host ''
if ($r.Ok) {
    Write-Host (' [成功] 启动器服务器列表：' + $r.Message + ' -> ' + $address) -ForegroundColor Green
}
else {
    Write-Host (' [失败] 启动器配置：' + $r.Message) -ForegroundColor Red
}

if ($c.Ok) {
    Write-Host (' [成功] ' + $c.Message) -ForegroundColor Green
}
else {
    Write-Host (' [失败] ' + $c.Message) -ForegroundColor Yellow
}

if ($r.Ok) {
    Write-Host ''
    Write-Host ' 下一步：' -ForegroundColor DarkCyan
    Write-Host '   1. 如果游戏正在运行，请完全退出后重新启动（设置才会生效）' -ForegroundColor Gray
    Write-Host '   2. 打开 SPT 启动器' -ForegroundColor Gray
    Write-Host ('   3. 在服务器列表里选择「' + $name + '」并登录') -ForegroundColor Gray
    Write-Host '   4. 进游戏后在 Fika 界面刷新，看到房间即可加入' -ForegroundColor Gray

    Write-Host ''
    Write-Host ' 正在启动 SPT 启动器...' -ForegroundColor DarkGray
    $lr = Start-SptLauncher
    Write-Host (' ' + $lr.Message) -ForegroundColor $(if ($lr.Ok) { 'Green' } else { 'Yellow' })
}

Write-Host ''
Pause-Client
}



# ============================================================
# Mod 管理（sp-mod.com）  # __CLIENT_MODMGMT_INJECTED__
# ============================================================
$script:SpModApi = 'https://sp-mod.com/api/v0'

function Write-Bar {
    param([string]$Text = '')
    Write-Host ('=' * 56) -ForegroundColor DarkCyan
    if ($Text) { Write-Host (' ' + $Text) -ForegroundColor Cyan }
}

function Read-Text { param([string]$Prompt) return (Read-ClientText $Prompt) }
function Read-Choice { param([string]$Prompt = '请选择') return (Read-ClientChoice $Prompt) }
function Pause-Screen { Pause-Client }
function Confirm-Action { param([string]$Message) return (Confirm-ClientAction $Message) }

function Invoke-SpModApi {
    param([string]$Path)

    try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }

    $url = $script:SpModApi + $Path
    try {
        $resp = Invoke-WebRequest -Uri $url -UseBasicParsing -TimeoutSec 30 -Headers @{ 'Accept' = 'application/json'; 'User-Agent' = 'FikaHelper' }
        $json = [string]$resp.Content | ConvertFrom-Json
        if ($json.success -eq $false) {
            return [pscustomobject]@{ Ok = $false; Data = $null; Message = '接口返回失败' }
        }
        return [pscustomobject]@{ Ok = $true; Data = $json; Message = '' }
    }
    catch {
        return [pscustomobject]@{ Ok = $false; Data = $null; Message = ('请求失败：' + $_.Exception.Message) }
    }
}

function Format-Downloads {
    param($Count)
    $n = 0
    try { $n = [long]$Count } catch { return '0' }
    if ($n -ge 1000000) { return ([math]::Round($n / 1000000.0, 1).ToString() + 'M') }
    if ($n -ge 1000) { return ([math]::Round($n / 1000.0, 1).ToString() + 'K') }
    return ([string]$n)
}

function Get-SpModList {
    param([string]$NameFilter = '', [switch]$Hot)

    $query = '?per_page=20'
    if ($NameFilter) {
        $query += '&filter%5Bname%5D=' + [uri]::EscapeDataString($NameFilter)
    }
    if ($Hot) { $query += '&sort=-downloads' }

    $r = Invoke-SpModApi -Path ('/mods' + $query)
    if (-not $r.Ok) { return $r }

    $list = @()
    foreach ($m in @($r.Data.data)) {
        $list += [pscustomobject]@{
            Id        = [int]$m.id
            Name      = [string]$m.name
            Guid      = [string]$m.guid
            Slug      = [string]$m.slug
            Teaser    = [string]$m.teaser
            Downloads = [long]$m.downloads
            Fika      = [bool]$m.fika_compatibility
        }
    }
    return [pscustomobject]@{ Ok = $true; Data = $list; Message = '' }
}

function Get-SpModVersions {
    param([int]$ModId)
    $r = Invoke-SpModApi -Path ('/mod/' + $ModId + '/versions')
    if (-not $r.Ok) { return $r }

    $list = @()
    foreach ($v in @($r.Data.data)) {
        $list += [pscustomobject]@{
            Version    = [string]$v.version
            Link       = [string]$v.link
            Size       = [long]$v.content_length
            SptVersion = ([string]$v.spt_version_constraint).Trim()
            Published  = [string]$v.published_at
        }
    }
    return [pscustomobject]@{ Ok = $true; Data = $list; Message = '' }
}

function Install-SpModPackage {
    param([string]$Url, [string]$ModName, [string]$Slug)

    $tmpRoot = Join-Path $env:TEMP ('spmod_' + [guid]::NewGuid().ToString('N'))
    New-Item -ItemType Directory -Path $tmpRoot -Force | Out-Null
    $zip = Join-Path $tmpRoot 'mod.zip'

    try {
        Write-Host '  正在下载...' -ForegroundColor DarkGray
        try { [Net.ServicePointManager]::SecurityProtocol = [Net.SecurityProtocolType]::Tls12 } catch { }
        Invoke-WebRequest -Uri $Url -OutFile $zip -UseBasicParsing -TimeoutSec 300 -Headers @{ 'User-Agent' = 'Mozilla/5.0' }

        $size = (Get-Item -LiteralPath $zip).Length
        if ($size -lt 1000) { throw '下载内容过小，可能不是有效压缩包。' }

        $extract = Join-Path $tmpRoot 'x'
        New-Item -ItemType Directory -Path $extract -Force | Out-Null
        try {
            Expand-Archive -LiteralPath $zip -DestinationPath $extract -Force
        }
        catch {
            throw '解压失败，可能不是 zip 格式。'
        }

        $hasBepInEx = Test-Path -LiteralPath (Join-Path $extract 'BepInEx')
        $hasUserMods = Test-Path -LiteralPath (Join-Path $extract 'user\mods')
        $hasSptRuntime = Test-Path -LiteralPath (Join-Path $extract 'SPT_Runtime')

        if ($hasBepInEx -or $hasSptRuntime -or $hasUserMods) {
            Write-Host '  检测到完整包结构，正在合并到 SPT 目录...' -ForegroundColor DarkGray
            if ($hasBepInEx) {
                Copy-Item -LiteralPath (Join-Path $extract 'BepInEx') -Destination $script:RootDir -Recurse -Force
            }
            if ($hasSptRuntime) {
                Get-ChildItem -LiteralPath (Join-Path $extract 'SPT_Runtime') -Force | ForEach-Object {
                    Copy-Item -LiteralPath $_.FullName -Destination $script:RuntimeDir -Recurse -Force
                }
            }
            if ($hasUserMods) {
                $dst = Join-Path $script:RuntimeDir 'user\mods'
                if (-not (Test-Path -LiteralPath $dst)) { New-Item -ItemType Directory -Path $dst -Force | Out-Null }
                Get-ChildItem -LiteralPath (Join-Path $extract 'user\mods') -Force | ForEach-Object {
                    Copy-Item -LiteralPath $_.FullName -Destination $dst -Recurse -Force
                }
            }
            return [pscustomobject]@{ Ok = $true; Message = '安装完成（已按包内目录结构合并）。' }
        }

        # 散装包：整个内容作为一个服务端 mod
        $safeName = $Slug
        if (-not $safeName) { $safeName = ($ModName -replace '[^\w\-\.]', '_') }
        $target = Join-Path $script:RuntimeDir ('user\mods\' + $safeName)
        if (Test-Path -LiteralPath $target) {
            Remove-Item -LiteralPath $target -Recurse -Force
        }
        Move-Item -LiteralPath $extract -Destination $target
        return [pscustomobject]@{ Ok = $true; Message = ('已安装到：' + $target) }
    }
    catch {
        return [pscustomobject]@{ Ok = $false; Message = $_.Exception.Message }
    }
    finally {
        Remove-Item -LiteralPath $tmpRoot -Recurse -Force -ErrorAction SilentlyContinue
    }
}

function Select-AndInstallMod {
    param($Mod)

    Clear-Screen
    Write-Bar ('安装 Mod：' + $Mod.Name)
    Write-Host ('  GUID     : ' + $(if ($Mod.Guid) { $Mod.Guid } else { '(未知)' })) -ForegroundColor DarkGray
    Write-Host ('  下载量   : ' + (Format-Downloads $Mod.Downloads)) -ForegroundColor DarkGray
    Write-Host ('  Fika 兼容: ' + $(if ($Mod.Fika) { '是' } else { '否/未知' })) -ForegroundColor DarkGray
    if ($Mod.Teaser) { Write-Host ('  简介     : ' + $Mod.Teaser) -ForegroundColor Gray }

    Write-Host ''
    Write-Host '  正在获取版本...' -ForegroundColor DarkGray
    $vr = Get-SpModVersions -ModId $Mod.Id
    if (-not $vr.Ok) {
        Write-Host ('  获取版本失败：' + $vr.Message) -ForegroundColor Red
        Pause-Screen; return
    }
    $versions = @($vr.Data)
    if ($versions.Count -eq 0) {
        Write-Host '  该 Mod 没有可用版本。' -ForegroundColor Yellow
        Pause-Screen; return
    }

    $i = 1
    foreach ($v in $versions | Select-Object -First 10) {
        $sizeText = if ($v.Size -gt 0) { [math]::Round($v.Size / 1MB, 2).ToString() + ' MB' } else { '未知' }
        Write-Host ('  [{0}] {1,-12} SPT: {2,-12} {3}' -f $i, $v.Version, $(if ($v.SptVersion) { $v.SptVersion } else { '任意' }), $sizeText) -ForegroundColor White
        $i++
    }
    Write-Host ''
    $pick = Read-Choice '选择版本序号（回车取消）'
    $idx = 0
    if (-not [int]::TryParse($pick, [ref]$idx) -or $idx -lt 1 -or $idx -gt ([Math]::Min(10, $versions.Count))) { return }

    $ver = $versions[$idx - 1]
    if (-not (Confirm-Action ('确认安装 ' + $Mod.Name + ' ' + $ver.Version + ' ？'))) { return }

    $r = Install-SpModPackage -Url $ver.Link -ModName $Mod.Name -Slug $Mod.Slug
    Write-Host ''
    if ($r.Ok) { Write-Host ('  [成功] ' + $r.Message) -ForegroundColor Green }
    else { Write-Host ('  [失败] ' + $r.Message) -ForegroundColor Red }
    Write-Host '  服务端 Mod 需重启服务端生效；客户端插件需重启游戏生效。' -ForegroundColor DarkGray
    Pause-Screen
}

function Show-SpModSearch {
    Clear-Screen
    Write-Bar '搜索 Mod'
    Write-Host '  直接回车可浏览下载量最高的 Mod。' -ForegroundColor DarkGray
    $key = Read-Text '  关键词（名称）'

    Write-Host ''
    Write-Host '  正在查询 sp-mod.com...' -ForegroundColor DarkGray
    $r = Get-SpModList -NameFilter $key -Hot:([string]::IsNullOrWhiteSpace($key))
    if (-not $r.Ok) {
        Write-Host ('  查询失败：' + $r.Message) -ForegroundColor Red
        Pause-Screen; return
    }
    $mods = @($r.Data)
    if ($mods.Count -eq 0) {
        Write-Host '  没有找到结果。' -ForegroundColor Yellow
        Pause-Screen; return
    }

    Clear-Screen
    Write-Bar '搜索结果'
    Write-Host ('  {0,-4} {1,-46} {2,-10} {3}' -f '序号', '名称', '下载量', 'Fika') -ForegroundColor DarkCyan
    Write-Host ('  ' + ('-' * 72)) -ForegroundColor DarkGray
    $i = 1
    foreach ($m in $mods) {
        $name = $m.Name
        if ($name.Length -gt 44) { $name = $name.Substring(0, 44) }
        $fika = if ($m.Fika) { '[兼容]' } else { '' }
        Write-Host ('  {0,-4} {1,-46} {2,-10} {3}' -f $i, $name, (Format-Downloads $m.Downloads), $fika) -ForegroundColor White
        $i++
    }
    Write-Host ''
    Write-Item 'B' '返回'
    $pick = Read-Choice '输入序号查看并安装'
    if ($pick -eq 'b' -or $pick -eq '') { return }

    $idx = 0
    if ([int]::TryParse($pick, [ref]$idx) -and $idx -ge 1 -and $idx -le $mods.Count) {
        Select-AndInstallMod -Mod $mods[$idx - 1]
    }
}

function Get-InstalledMods {
    $list = @()

    $modsDir = Join-Path $script:RuntimeDir 'user\mods'
    $disabledDir = Join-Path $script:RuntimeDir 'user\mods-disabled'
    foreach ($pair in @(@($modsDir, $true), @($disabledDir, $false))) {
        $dir = $pair[0]; $enabled = $pair[1]
        if (-not (Test-Path -LiteralPath $dir)) { continue }
        foreach ($d in (Get-ChildItem -LiteralPath $dir -Directory -ErrorAction SilentlyContinue | Sort-Object Name)) {
            $size = 0
            Get-ChildItem -LiteralPath $d.FullName -Recurse -File -ErrorAction SilentlyContinue | ForEach-Object { $size += $_.Length }
            $list += [pscustomobject]@{
                Kind    = '服务端'
                Name    = $d.Name
                Path    = $d.FullName
                Enabled = $enabled
                Size    = $size
            }
        }
    }

    $pluginDir = Join-Path $script:RootDir 'BepInEx\plugins'
    if (Test-Path -LiteralPath $pluginDir) {
        foreach ($f in (Get-ChildItem -LiteralPath $pluginDir -Recurse -File -ErrorAction SilentlyContinue | Where-Object { $_.Extension -eq '.dll' -or $_.Name -like '*.dll.disabled' } | Sort-Object Name)) {
            if ($f.Name -eq 'Fika.Core.dll') { continue }
            $list += [pscustomobject]@{
                Kind    = '客户端'
                Name    = $f.Name
                Path    = $f.FullName
                Enabled = ($f.Extension -eq '.dll')
                Size    = $f.Length
            }
        }
    }

    return $list
}

function Show-InstalledMods {
    while ($true) {
        Clear-Screen
        Write-Bar '已安装 Mod / 插件'
        $mods = @(Get-InstalledMods)
        if ($mods.Count -eq 0) {
            Write-Host '  （没有可管理的 Mod）' -ForegroundColor DarkGray
            Pause-Screen; return
        }

        Write-Host ('  {0,-4} {1,-6} {2,-42} {3,-8} {4}' -f '序号', '类型', '名称', '状态', '大小') -ForegroundColor DarkCyan
        Write-Host ('  ' + ('-' * 76)) -ForegroundColor DarkGray
        $i = 1
        foreach ($m in $mods) {
            $name = $m.Name
            if ($name.Length -gt 40) { $name = $name.Substring(0, 40) }
            $state = if ($m.Enabled) { '启用' } else { '禁用' }
            Write-Host ('  {0,-4} {1,-6} {2,-42} {3,-8} {4}' -f $i, $m.Kind, $name, $state, ([math]::Round($m.Size / 1MB, 2).ToString() + 'M')) -ForegroundColor $(if ($m.Enabled) { 'White' } else { 'DarkGray' })
            $i++
        }

        Write-Host ''
        Write-Item 'B' '返回'
        $pick = Read-Choice '输入序号切换启用/禁用，输入 D 删除'
        if ($pick -eq 'b' -or $pick -eq '') { return }

        if ($pick -eq 'd' -or $pick -eq 'D') {
            $delIdx = Read-Choice '请输入要删除的序号'
            $di = 0
            if ([int]::TryParse($delIdx, [ref]$di) -and $di -ge 1 -and $di -le $mods.Count) {
                $target = $mods[$di - 1]
                if (Confirm-Action ('确认删除 ' + $target.Name + ' ？（会移到 mods-backup 或 plugins-backup）')) {
                    try {
                        if ($target.Kind -eq '服务端') {
                            $backup = Join-Path $script:RuntimeDir 'user\mods-backup'
                            if (-not (Test-Path -LiteralPath $backup)) { New-Item -ItemType Directory -Path $backup -Force | Out-Null }
                            Move-Item -LiteralPath $target.Path -Destination (Join-Path $backup ((Get-Date -Format 'yyyyMMdd-HHmmss') + '_' + $target.Name)) -Force
                        }
                        else {
                            $backup = Join-Path $script:RootDir 'BepInEx\plugins-backup'
                            if (-not (Test-Path -LiteralPath $backup)) { New-Item -ItemType Directory -Path $backup -Force | Out-Null }
                            Move-Item -LiteralPath $target.Path -Destination (Join-Path $backup $target.Name) -Force
                        }
                        Write-Host '  已移到备份目录。' -ForegroundColor Green
                    }
                    catch {
                        Write-Host ('  删除失败：' + $_.Exception.Message) -ForegroundColor Red
                    }
                    Start-Sleep -Seconds 1
                }
            }
            continue
        }

        $idx = 0
        if (-not [int]::TryParse($pick, [ref]$idx) -or $idx -lt 1 -or $idx -gt $mods.Count) { continue }
        $m = $mods[$idx - 1]

        try {
            if ($m.Kind -eq '服务端') {
                $targetDir = Join-Path $script:RuntimeDir ('user\' + $(if ($m.Enabled) { 'mods-disabled' } else { 'mods' }))
                if (-not (Test-Path -LiteralPath $targetDir)) { New-Item -ItemType Directory -Path $targetDir -Force | Out-Null }
                Move-Item -LiteralPath $m.Path -Destination (Join-Path $targetDir $m.Name) -Force
            }
            else {
                if ($m.Enabled) {
                    Move-Item -LiteralPath $m.Path -Destination ($m.Path + '.disabled') -Force
                }
                else {
                    $plain = $m.Path.Substring(0, $m.Path.Length - '.disabled'.Length)
                    if (Test-Path -LiteralPath $plain) {
                        Write-Host '  同名 dll 已存在，请先处理冲突。' -ForegroundColor Red
                        Start-Sleep -Seconds 1
                        continue
                    }
                    Move-Item -LiteralPath $m.Path -Destination $plain -Force
                }
            }
            Write-Host ('  已' + $(if ($m.Enabled) { '禁用' } else { '启用' }) + '：' + $m.Name) -ForegroundColor Green
        }
        catch {
            Write-Host ('  操作失败：' + $_.Exception.Message) -ForegroundColor Red
        }
        Start-Sleep -Seconds 1
    }
}

# ============================================================
# 本地 Mod 导入
# ============================================================
function Get-7zExe {
    foreach ($p in @('C:\Program Files\7-Zip\7z.exe', 'C:\Program Files (x86)\7-Zip\7z.exe')) {
        if (Test-Path -LiteralPath $p) { return $p }
    }
    $cmd = Get-Command 7z -ErrorAction SilentlyContinue
    if ($cmd) { return $cmd.Source }
    return $null
}

function Resolve-ModPackageRoot {
    param([string]$Dir)

    $markers = @('BepInEx', 'user', 'SPT_Runtime', 'EscapeFromTarkov_Data')
    foreach ($m in $markers) {
        if (Test-Path -LiteralPath (Join-Path $Dir $m)) { return $Dir }
    }

    $children = @(Get-ChildItem -LiteralPath $Dir -Directory -ErrorAction SilentlyContinue)
    if ($children.Count -eq 1) {
        $one = $children[0].FullName
        foreach ($m in $markers) {
            if (Test-Path -LiteralPath (Join-Path $one $m)) { return $one }
        }
        return $one
    }
    return $Dir
}

function Copy-ModTree {
    param([string]$Source, [string]$Destination, [string]$SkipPrefix = '')

    $count = 0
    foreach ($f in @(Get-ChildItem -LiteralPath $Source -Recurse -File -ErrorAction SilentlyContinue)) {
        $rel = $f.FullName.Substring($Source.Length).TrimStart('\')
        if ($SkipPrefix -and $rel.StartsWith($SkipPrefix, [StringComparison]::OrdinalIgnoreCase)) { continue }
        $dst = Join-Path $Destination $rel
        $dstDir = Split-Path $dst -Parent
        if ($dstDir -and -not (Test-Path -LiteralPath $dstDir)) { New-Item -ItemType Directory -Path $dstDir -Force | Out-Null }
        Copy-Item -LiteralPath $f.FullName -Destination $dst -Force
        $count++
    }
    return $count
}

function Install-ModPackageDirectory {
    param([string]$Dir, [string]$Name)

    $root = Resolve-ModPackageRoot -Dir $Dir
    $installed = 0
    $targets = @()

    foreach ($d in @('BepInEx', 'user', 'EscapeFromTarkov_Data')) {
        $src = Join-Path $root $d
        if (Test-Path -LiteralPath $src) {
            $skip = ''
            if ($d -eq 'BepInEx') { $skip = 'config\' }
            $installed += Copy-ModTree -Source $src -Destination (Join-Path $script:RootDir $d) -SkipPrefix $skip
            $targets += $d
        }
    }

    $srcRt = Join-Path $root 'SPT_Runtime'
    if (Test-Path -LiteralPath $srcRt) {
        $installed += Copy-ModTree -Source $srcRt -Destination $script:RuntimeDir
        $targets += 'SPT_Runtime'
    }

    if ($targets.Count -eq 0) {
        $dlls = @(Get-ChildItem -LiteralPath $root -Recurse -File -Filter '*.dll' -ErrorAction SilentlyContinue)
        if (Test-Path -LiteralPath (Join-Path $root 'package.json')) {
            $dst = Join-Path $script:RuntimeDir ('user\mods\' + $Name)
            $installed += Copy-ModTree -Source $root -Destination $dst
            $targets += ('user\mods\' + $Name)
        }
        elseif ($dlls.Count -gt 0) {
            $dst = Join-Path $script:RootDir ('BepInEx\plugins\' + $Name)
            $installed += Copy-ModTree -Source $root -Destination $dst
            $targets += ('BepInEx\plugins\' + $Name)
        }
        else {
            return [pscustomobject]@{ Ok = $false; Files = 0; Targets = @(); Message = '没有识别到 BepInEx / user / SPT_Runtime / dll。' }
        }
    }

    return [pscustomobject]@{ Ok = $true; Files = $installed; Targets = $targets; Message = ('已安装 ' + $installed + ' 个文件 → ' + ($targets -join '，')) }
}

function Read-ClientText {
    param([string]$Prompt)
    $v = $null
    try { $v = Read-Host $Prompt } catch { return '' }
    if ($null -eq $v) { return '' }
    return ([string]$v).Trim()
}

function Import-LocalMods {
    if (-not (Ensure-ClientPaths)) {
        Write-Host ' 未能定位 SPT 目录。' -ForegroundColor Red
        Pause-Client
        return
    }

    Clear-Screen
    Write-Host ('=' * 56) -ForegroundColor DarkCyan
    Write-Host ' 导入本地 Mod' -ForegroundColor Cyan
    Write-Host ('=' * 56) -ForegroundColor DarkCyan
    Write-Host '  支持 zip / 7z / rar，或解压后的 Mod 文件夹。' -ForegroundColor DarkGray
    Write-Host '  填一个文件夹时，会自动扫描里面的压缩包。' -ForegroundColor DarkGray
    Write-Host ''

    if (Get-Process -Name 'EscapeFromTarkov' -ErrorAction SilentlyContinue) {
        Write-Host '  游戏正在运行，请先完全退出游戏再导入。' -ForegroundColor Red
        Pause-Client
        return
    }

    $inputPath = Read-ClientText ' Mod 路径（压缩包或文件夹）'
    if (-not $inputPath) { return }
    $inputPath = $inputPath.Trim('"').Trim("'")
    if (-not (Test-Path -LiteralPath $inputPath)) {
        Write-Host '  路径不存在。' -ForegroundColor Red
        Pause-Client
        return
    }

    $items = @()
    $item = Get-Item -LiteralPath $inputPath
    if ($item.PSIsContainer) {
        $archives = @(Get-ChildItem -LiteralPath $item.FullName -File -ErrorAction SilentlyContinue |
            Where-Object { $_.Extension -match '^\.(zip|7z|rar)$' })
        foreach ($f in $archives) {
            $items += [pscustomobject]@{ Path = $f.FullName; Name = [IO.Path]::GetFileNameWithoutExtension($f.Name); Kind = 'archive' }
        }
        if ($items.Count -eq 0) {
            $items += [pscustomobject]@{ Path = $item.FullName; Name = $item.Name; Kind = 'folder' }
        }
    }
    else {
        $items += [pscustomobject]@{ Path = $item.FullName; Name = [IO.Path]::GetFileNameWithoutExtension($item.Name); Kind = 'archive' }
    }

    Write-Host ''
    Write-Host ('  找到 ' + $items.Count + ' 个 Mod：') -ForegroundColor White
    foreach ($i in $items) { Write-Host ('    - ' + (Split-Path $i.Path -Leaf)) -ForegroundColor Gray }

    if (-not (Confirm-ClientAction '确认导入？同名文件会被覆盖，BepInEx\config 会保留。')) { return }

    $sevenZip = Get-7zExe
    $ok = 0
    $fail = 0

    foreach ($i in $items) {
        Write-Host ''
        Write-Host ('  正在处理：' + (Split-Path $i.Path -Leaf)) -ForegroundColor Cyan
        $tmp = Join-Path $env:TEMP ('fikamod_' + [guid]::NewGuid().ToString('N'))
        New-Item -ItemType Directory -Path $tmp -Force | Out-Null
        try {
            if ($i.Kind -eq 'folder') {
                $r = Install-ModPackageDirectory -Dir $i.Path -Name $i.Name
            }
            elseif ($i.Path -match '\.zip$') {
                Expand-Archive -LiteralPath $i.Path -DestinationPath $tmp -Force
                $r = Install-ModPackageDirectory -Dir $tmp -Name $i.Name
            }
            elseif ($sevenZip) {
                $out = & $sevenZip x $i.Path ('-o' + $tmp) '-y' 2>&1
                if ($LASTEXITCODE -ne 0) { throw ('解压失败：' + (($out | Select-Object -First 3) -join ' ')) }
                $r = Install-ModPackageDirectory -Dir $tmp -Name $i.Name
            }
            else {
                $r = [pscustomobject]@{ Ok = $false; Files = 0; Targets = @(); Message = ('没有 7-Zip，无法解压 ' + [IO.Path]::GetExtension($i.Path)) }
            }

            if ($r.Ok) {
                Write-Host ('    [OK] ' + $r.Message) -ForegroundColor Green
                $ok++
            }
            else {
                Write-Host ('    [失败] ' + $r.Message) -ForegroundColor Red
                $fail++
            }
        }
        catch {
            Write-Host ('    [失败] ' + $_.Exception.Message) -ForegroundColor Red
            $fail++
        }
        finally {
            Remove-Item -LiteralPath $tmp -Recurse -Force -ErrorAction SilentlyContinue
        }
    }

    Write-Host ''
    Write-Host ('  完成：成功 ' + $ok + ' 个，失败 ' + $fail + ' 个') -ForegroundColor $(if ($fail -gt 0) { 'Yellow' } else { 'Green' })
    if ($ok -gt 0) {
        Write-Host '  请完全退出游戏再重新进。Mod 必须和房主完全一致，否则会被 Fika 拒绝。' -ForegroundColor Yellow
    }
    Pause-Client
}

# ============================================================
# Mod 管理菜单
# ============================================================
function Show-ClientHotMods {
    Clear-Screen
    Write-Bar '热门 Mod'
    Write-Host '  正在查询...' -ForegroundColor DarkGray
    $r = Get-SpModList -Hot
    if (-not $r.Ok) {
        Write-Host ('  查询失败：' + $r.Message) -ForegroundColor Red
        Pause-Client
        return
    }
    $mods = @($r.Data)
    if ($mods.Count -eq 0) {
        Write-Host '  无数据。' -ForegroundColor Yellow
        Pause-Client
        return
    }
    $i = 1
    foreach ($m in $mods) {
        $name = $m.Name
        if ($name.Length -gt 44) { $name = $name.Substring(0, 44) }
        Write-Host ('  [{0}] {1,-46} {2,-8} {3}' -f $i, $name, (Format-Downloads $m.Downloads), $(if ($m.Fika) { '[兼容]' } else { '' })) -ForegroundColor White
        $i++
    }
    Write-Host ''
    Write-Item 'B' '返回'
    $pick = Read-ClientChoice '输入序号安装'
    if ($pick -eq 'b' -or $pick -eq '') { return }
    $idx = 0
    if ([int]::TryParse($pick, [ref]$idx) -and $idx -ge 1 -and $idx -le $mods.Count) {
        Select-AndInstallMod -Mod $mods[$idx - 1]
    }
}

function Show-ClientModManager {
    while ($true) {
        if (-not (Ensure-ClientPaths)) {
            Write-Host ' 未能定位 SPT 目录。' -ForegroundColor Red
            Pause-Client
            return
        }

        Clear-Screen
        Write-Bar 'Mod 管理（sp-mod.com）'
        Write-Host '  客户端插件装到 BepInEx\plugins，服务端 Mod 装到 user\mods' -ForegroundColor DarkGray
        Write-Host ''
        Write-Item '1' '搜索 Mod 并安装'
        Write-Item '2' '浏览热门 Mod'
        Write-Item '3' '管理已安装的 Mod / 插件'
        Write-Item '4' '导入本地 Mod（zip / 7z / rar / 文件夹）'
        Write-Item '0' '返回主菜单'
        $c = Read-ClientChoice '请选择'

        switch ($c) {
            '1' { Show-SpModSearch }
            '2' { Show-ClientHotMods }
            '3' { Show-InstalledMods }
            '4' { Import-LocalMods }
            '0' { return }
            default { Start-Sleep -Milliseconds 200 }
        }
    }
}

# ============================================================
# 关于
# ============================================================
function Show-About {
    if (-not (Ensure-ClientPaths)) {
        Write-Host ' 未能定位 SPT 目录。' -ForegroundColor Red
        Pause-Client
        return
    }

    Clear-Screen
    Write-Bar '关于'

    $fikaVer = ''
    try { $fikaVer = [string](Get-Item -LiteralPath (Join-Path $script:RootDir 'BepInEx\plugins\Fika\Fika.Core.dll')).VersionInfo.FileVersion } catch { }
    $hlVer = ''
    try { $hlVer = [string](Get-Item -LiteralPath (Join-Path $script:RootDir 'BepInEx\plugins\Fika\Fika.Headless.dll')).VersionInfo.FileVersion } catch { }

    Write-Host '  Fika 联机助手 - 客户端配置' -ForegroundColor Cyan
    Write-Host '  版本     : v2.8.1'
    Write-Host '  作者     : Fika 联机助手' -ForegroundColor Yellow
    Write-Host ''
    Write-Host ('  Fika     : ' + $(if ($fikaVer) { $fikaVer } else { '未安装' }))
    Write-Host ('  Headless : ' + $(if ($hlVer) { $hlVer } else { '未安装' }))
    Write-Host ''
    Write-Host ('  SPT 目录 : ' + $script:RootDir) -ForegroundColor DarkGray
    Write-Host ('  工具目录 : ' + $script:ToolDir) -ForegroundColor DarkGray
    Write-Host ''
    Write-Host '  仅供朋友之间联机使用，请勿商用。' -ForegroundColor DarkGray
    Pause-Client
}

function Show-ClientMenu {
    Clear-Screen
    Write-Host ('=' * 56) -ForegroundColor DarkCyan
    Write-Host ' Fika 客户端配置 v2.8.1' -ForegroundColor Cyan
    Write-Host ('=' * 56) -ForegroundColor DarkCyan
    if ($script:RootDir) { Write-Host (' SPT 目录：' + $script:RootDir) -ForegroundColor DarkGray }
    Write-Host ''
    Write-Host '  [1] 一键配置（粘贴房主分享链接）' -ForegroundColor Yellow
    Write-Host '  [2] 一键体检（版本 / 配置 / 连通性 / Mod 比对）' -ForegroundColor Yellow
    Write-Host '  [3] 清理启动器重复 / 过期条目' -ForegroundColor Yellow
    Write-Host '  [4] Mod 管理（搜索 / 安装 / 启停 / 删除 / 导入）' -ForegroundColor Yellow
    Write-Host '  [5] 关于' -ForegroundColor Yellow
    Write-Host '  [0] 退出' -ForegroundColor Yellow
}

function Show-LauncherCleanup {
    if (-not (Ensure-ClientPaths)) {
        Write-Host ' 未能定位 SPT 目录。' -ForegroundColor Red
        Pause-Client
        return
    }

    Clear-Screen
    Write-Host ('=' * 56) -ForegroundColor DarkCyan
    Write-Host ' 清理启动器条目' -ForegroundColor Cyan
    Write-Host ('=' * 56) -ForegroundColor DarkCyan

    $servers = @(Get-LauncherServers)
    if ($servers.Count -eq 0) {
        Write-Host '  启动器里没有任何服务器条目。' -ForegroundColor DarkGray
        Pause-Client
        return
    }

    foreach ($s in $servers) {
        Write-Host ('    ' + [string]$s.Name + '  ->  ' + [string]$s.IpAddress) -ForegroundColor Gray
    }

    $parsed = $null
    if ($Link) { $parsed = Parse-FikaLink -Text $Link }
    if (-not $parsed) {
        try {
            $clip = Get-Clipboard -Raw -ErrorAction Stop
            if ($clip -and ($clip -match 'fika://' -or $clip -match '\d+\.\d+\.\d+\.\d+:\d+')) { $parsed = Parse-FikaLink -Text $clip }
        }
        catch { }
    }

    $keep = ''
    if ($parsed) { $keep = $parsed.Host + ':' + $parsed.TcpPort }

    Write-Host ''
    if ($keep) {
        Write-Host ('  将保留当前链接：' + $keep) -ForegroundColor White
        Write-Host '  同时删除其他「Fika 联机」旧地址。' -ForegroundColor Gray
    }
    else {
        Write-Host '  未获取到当前链接，只清理完全重复的地址。' -ForegroundColor Gray
    }

    if (-not (Confirm-ClientAction '确认清理？')) { return }

    $r = Remove-DuplicateLauncherEntries -KeepAddress $keep
    Write-Host ''
    Write-Host ('  ' + $r.Message) -ForegroundColor $(if ($r.Ok) { 'Green' } else { 'Red' })
    Pause-Client
}

if (-not (Ensure-ClientPaths)) {
    Write-Host ''
    Write-Host ' 未能定位 SPT 目录。' -ForegroundColor Red
    Write-Host ' 请把本程序放在 SPT 根目录，或用 -SptPath 指定。' -ForegroundColor Yellow
    Write-Host ''
    Read-Host '按回车退出'
    exit 1
}

if ($HealthCheck) {
    Invoke-ClientHealthCheck
    exit 0
}

if ($Link) {
    Invoke-QuickConfig
    exit 0
}

while ($true) {
    Show-ClientMenu
    $choice = Read-ClientChoice '请选择'
    switch ($choice) {
        '1' { Invoke-QuickConfig }
        '2' { Invoke-ClientHealthCheck; Pause-Client }
        '3' { Show-LauncherCleanup }
        '4' { Show-ClientModManager }
        '5' { Show-About }
        '0' { return }
        default { Start-Sleep -Milliseconds 200 }
    }
}
