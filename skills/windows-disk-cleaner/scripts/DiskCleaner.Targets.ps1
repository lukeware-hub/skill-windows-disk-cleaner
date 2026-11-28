# Built-in cleanup catalog. Dot-sourced by Invoke-DiskAnalysis.ps1.
#
# Fields:
#   Key         stable id prefix
#   Scope       System | User   (User targets expand once per real profile; {U} = profile path)
#   Category    grouping for the report
#   Path        folder (or file) to clean; '*' segments allowed for app profiles
#   Include     file-name wildcards to delete (default '*')
#   MinAgeHours only files older than this are touched (protects running installers / apps)
#   Risk        Safe | Attention   (Critical items are never in the catalog)
#   Method      Files | RecycleBin | DeliveryOptimization | ComponentStore | ReportOnly
#   Note        why it is safe / what to watch
#
# Docker Desktop and WSL items are not listed here: they are discovered at analysis time by
# DiskCleaner.Containers.psm1 (methods DockerPrune, ClusterDelete, WslClean, VhdCompact).

$SysRoot = $env:SystemRoot
$SysDrv  = $env:SystemDrive
$PData   = $env:ProgramData

$DiskCleanerTargets = @(
    # ------------------------------------------------------------- system
    @{ Key='SYS-TEMP'; Scope='System'; Category='Windows temp'; Path="$SysRoot\Temp"; MinAgeHours=24; Risk='Safe'
       Note='System temp folder. Files newer than 24 h and files in use are skipped.' }
    @{ Key='SYS-WER'; Scope='System'; Category='Error reports'; Path="$PData\Microsoft\Windows\WER\ReportArchive"; MinAgeHours=0; Risk='Safe'
       Note='Already-sent Windows Error Reporting archives.' }
    @{ Key='SYS-WERQ'; Scope='System'; Category='Error reports'; Path="$PData\Microsoft\Windows\WER\ReportQueue"; MinAgeHours=24; Risk='Safe'
       Note='Queued error reports not yet sent.' }
    @{ Key='SYS-WERT'; Scope='System'; Category='Error reports'; Path="$PData\Microsoft\Windows\WER\Temp"; MinAgeHours=24; Risk='Safe'
       Note='WER scratch files.' }
    @{ Key='SYS-WUDL'; Scope='System'; Category='Windows Update'; Path="$SysRoot\SoftwareDistribution\Download"; MinAgeHours=240; Risk='Attention'
       Note='Downloaded update payloads older than 10 days. Do not run while an update is installing; Windows re-downloads if needed.' }
    @{ Key='SYS-DO'; Scope='System'; Category='Windows Update'; Path=''; Method='DeliveryOptimization'; Risk='Safe'
       Note='Delivery Optimization peer cache, removed with the native Delete-DeliveryOptimizationCache cmdlet.' }
    @{ Key='SYS-CBS'; Scope='System'; Category='Old logs'; Path="$SysRoot\Logs\CBS"; Include=@('CbsPersist_*.log','CbsPersist_*.cab','*.cab'); MinAgeHours=720; Risk='Safe'
       Note='Rotated servicing logs older than 30 days. Current CBS.log is never matched.' }
    @{ Key='SYS-DISMLOG'; Scope='System'; Category='Old logs'; Path="$SysRoot\Logs\DISM"; Include=@('*.log.bak','dism.log.*'); MinAgeHours=720; Risk='Safe'
       Note='Rotated DISM logs older than 30 days.' }
    @{ Key='SYS-MINIDUMP'; Scope='System'; Category='Crash dumps'; Path="$SysRoot\Minidump"; MinAgeHours=0; Risk='Attention'
       Note='Blue-screen minidumps. Delete only if no crash is under investigation.' }
    @{ Key='SYS-LKR'; Scope='System'; Category='Crash dumps'; Path="$SysRoot\LiveKernelReports"; Include=@('*.dmp'); MinAgeHours=0; Risk='Attention'
       Note='Live kernel dumps (GPU/driver hangs). Useful for driver troubleshooting.' }
    @{ Key='SYS-MEMDMP'; Scope='System'; Category='Crash dumps'; Path="$SysRoot\MEMORY.DMP"; MinAgeHours=0; Risk='Attention'
       Note='Full kernel memory dump of the last crash.' }
    @{ Key='SYS-RECYCLE'; Scope='System'; Category='Recycle Bin'; Path="$SysDrv\`$Recycle.Bin"; Method='RecycleBin'; Risk='Attention'
       Note='Items users deleted. Emptied with the native Clear-RecycleBin. Needs explicit approval.' }
    @{ Key='SYS-WINSXS'; Scope='System'; Category='Component store'; Path="$SysRoot\WinSxS"; Method='ComponentStore'; Risk='Attention'
       Note='Native DISM /StartComponentCleanup (no /ResetBase). Never touched by file deletion. Can take 10+ minutes.' }
    @{ Key='SYS-WINOLD'; Scope='System'; Category='Previous Windows'; Path="$SysDrv\Windows.old"; Method='ReportOnly'; Risk='Attention'
       Note='Rollback copy of the previous Windows. Remove only via Settings > System > Storage > Temporary files ("Previous Windows installation"). Removing it disables rollback.' }
    @{ Key='SYS-HIBER'; Scope='System'; Category='Info only'; Path="$SysDrv\hiberfil.sys"; Method='ReportOnly'; Risk='Critical'
       Note='Hibernation file. Never deleted. User may choose "powercfg /hibernate off" (disables Fast Startup and hibernation).' }
    @{ Key='SYS-PAGE'; Scope='System'; Category='Info only'; Path="$SysDrv\pagefile.sys"; Method='ReportOnly'; Risk='Critical'
       Note='Page file. Never deleted. Size is managed in System Properties > Advanced > Performance.' }

    # --------------------------------------------------------------- users
    @{ Key='USR-TEMP'; Scope='User'; Category='User temp'; Path='{U}\AppData\Local\Temp'; MinAgeHours=24; Risk='Safe'
       Note='Per-user %TEMP%. Files newer than 24 h and files in use are skipped.' }
    @{ Key='USR-INET'; Scope='User'; Category='Windows caches'; Path='{U}\AppData\Local\Microsoft\Windows\INetCache'; MinAgeHours=0; Risk='Safe'
       Note='WinINet / legacy IE / WebView cache.' }
    @{ Key='USR-WER'; Scope='User'; Category='Error reports'; Path='{U}\AppData\Local\Microsoft\Windows\WER'; MinAgeHours=0; Risk='Safe'
       Note='Per-user error reports.' }
    @{ Key='USR-CRASH'; Scope='User'; Category='Crash dumps'; Path='{U}\AppData\Local\CrashDumps'; MinAgeHours=0; Risk='Safe'
       Note='Application crash dumps.' }
    @{ Key='USR-THUMB'; Scope='User'; Category='Windows caches'; Path='{U}\AppData\Local\Microsoft\Windows\Explorer'; Include=@('thumbcache_*.db','iconcache_*.db'); NoRecurse=$true; MinAgeHours=0; Risk='Attention'
       Note='Thumbnail/icon cache. Rebuilt automatically; files locked by Explorer are skipped. Folders may show slower thumbnails once.' }
    @{ Key='USR-D3D'; Scope='User'; Category='GPU shader caches'; Path='{U}\AppData\Local\D3DSCache'; MinAgeHours=0; Risk='Safe'
       Note='DirectX shader cache, rebuilt on demand.' }
    @{ Key='USR-NVDX'; Scope='User'; Category='GPU shader caches'; Path='{U}\AppData\Local\NVIDIA\DXCache'; MinAgeHours=0; Risk='Safe'; Note='NVIDIA shader cache.' }
    @{ Key='USR-NVGL'; Scope='User'; Category='GPU shader caches'; Path='{U}\AppData\Local\NVIDIA\GLCache'; MinAgeHours=0; Risk='Safe'; Note='NVIDIA OpenGL cache.' }
    @{ Key='USR-AMDDX'; Scope='User'; Category='GPU shader caches'; Path='{U}\AppData\Local\AMD\DxCache'; MinAgeHours=0; Risk='Safe'; Note='AMD shader cache.' }

    # Browsers: only cache folders, never profile data (cookies, logins, history, extensions).
    @{ Key='USR-CHROME'; Scope='User'; Category='Browser caches'; Path='{U}\AppData\Local\Google\Chrome\User Data\*\Cache'; MinAgeHours=0; Risk='Safe'; Note='Chrome HTTP cache. Close Chrome for full effect.' }
    @{ Key='USR-CHROMECC'; Scope='User'; Category='Browser caches'; Path='{U}\AppData\Local\Google\Chrome\User Data\*\Code Cache'; MinAgeHours=0; Risk='Safe'; Note='Chrome compiled-JS cache.' }
    @{ Key='USR-CHROMEGPU'; Scope='User'; Category='Browser caches'; Path='{U}\AppData\Local\Google\Chrome\User Data\*\GPUCache'; MinAgeHours=0; Risk='Safe'; Note='Chrome GPU cache.' }
    @{ Key='USR-EDGE'; Scope='User'; Category='Browser caches'; Path='{U}\AppData\Local\Microsoft\Edge\User Data\*\Cache'; MinAgeHours=0; Risk='Safe'; Note='Edge HTTP cache. Close Edge for full effect.' }
    @{ Key='USR-EDGECC'; Scope='User'; Category='Browser caches'; Path='{U}\AppData\Local\Microsoft\Edge\User Data\*\Code Cache'; MinAgeHours=0; Risk='Safe'; Note='Edge compiled-JS cache.' }
    @{ Key='USR-EDGEGPU'; Scope='User'; Category='Browser caches'; Path='{U}\AppData\Local\Microsoft\Edge\User Data\*\GPUCache'; MinAgeHours=0; Risk='Safe'; Note='Edge GPU cache.' }
    @{ Key='USR-BRAVE'; Scope='User'; Category='Browser caches'; Path='{U}\AppData\Local\BraveSoftware\Brave-Browser\User Data\*\Cache'; MinAgeHours=0; Risk='Safe'; Note='Brave HTTP cache.' }
    @{ Key='USR-FFOX'; Scope='User'; Category='Browser caches'; Path='{U}\AppData\Local\Mozilla\Firefox\Profiles\*\cache2'; MinAgeHours=0; Risk='Safe'; Note='Firefox HTTP cache (local, not roaming profile).' }

    # Apps / developer tools: recoverable by re-download, but may slow next build or need network.
    @{ Key='USR-TEAMS'; Scope='User'; Category='App caches'; Path='{U}\AppData\Roaming\Microsoft\Teams\Cache'; MinAgeHours=0; Risk='Attention'; Note='Classic Teams cache. Close Teams first.' }
    @{ Key='USR-DISCORD'; Scope='User'; Category='App caches'; Path='{U}\AppData\Roaming\discord\Cache'; MinAgeHours=0; Risk='Attention'; Note='Discord HTTP cache. Close Discord first.' }
    @{ Key='USR-VSCODE'; Scope='User'; Category='App caches'; Path='{U}\AppData\Roaming\Code\Cache'; MinAgeHours=0; Risk='Attention'; Note='VS Code Electron cache.' }
    @{ Key='USR-VSCODECD'; Scope='User'; Category='App caches'; Path='{U}\AppData\Roaming\Code\CachedData'; MinAgeHours=168; Risk='Attention'; Note='VS Code cached compiled data older than 7 days.' }
    @{ Key='USR-NPM'; Scope='User'; Category='Developer caches'; Path='{U}\AppData\Local\npm-cache\_cacache'; MinAgeHours=0; Risk='Attention'; Note='npm package cache. Offline installs will need network.' }
    @{ Key='USR-PIP'; Scope='User'; Category='Developer caches'; Path='{U}\AppData\Local\pip\cache'; MinAgeHours=0; Risk='Attention'; Note='pip wheel/http cache.' }
    @{ Key='USR-YARN'; Scope='User'; Category='Developer caches'; Path='{U}\AppData\Local\Yarn\Cache'; MinAgeHours=0; Risk='Attention'; Note='Yarn v1 cache.' }
    @{ Key='USR-NUGET'; Scope='User'; Category='Developer caches'; Path='{U}\AppData\Local\NuGet\v3-cache'; MinAgeHours=0; Risk='Attention'; Note='NuGet HTTP cache (not the global packages folder).' }
    @{ Key='USR-PNPM'; Scope='User'; Category='Developer caches'; Path='{U}\AppData\Local\pnpm-cache'; MinAgeHours=0; Risk='Attention'; Note='pnpm metadata cache.' }
)
