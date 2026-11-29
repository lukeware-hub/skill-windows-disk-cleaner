# Built-in cleanup catalog. Dot-sourced by Invoke-DiskAnalysis.ps1.
#
# Fields:
#   Key         stable id prefix
#   Scope       System | User | Current
#               (User targets expand once per real profile, {U} = profile path; Current = only the
#               user running the analysis, e.g. dev tools resolved from that user's PATH)
#   Category    grouping for the report
#   Path        folder (or file) to clean; '*' segments allowed for app profiles
#   Include     file-name wildcards to delete (default '*')
#   MinAgeHours only files older than this are touched (protects running installers / apps)
#   Risk        Safe | Attention   (Critical items are never in the catalog)
#   Method      Files | RecycleBin | DeliveryOptimization | ComponentStore | NativeCommand | CleanMgr | ReportOnly
#   Note        why it is safe / what to watch
#   Insight     (Files) add the top sub-folders and the files newer than the cutoff to the note
#   AllowPersonal (Files) the folder lives under a profile root (e.g. {U}\.gradle\caches). Allowed only
#               inside, never equal to, a user data root, and never with Risk Safe except RootFilesOnly.
#   RootFilesOnly (Files) loose files directly in the exact profile root; NoRecurse required, and every
#               name also goes through the keep-list in DiskCleaner.Common.psm1 (Get-ProfileRootKeepList).
#               The cleanup takes Include/Exclude/MinAgeHours of these targets from this catalog, never
#               from plan.json.
#   Exclude     (Files) file-name wildcards never matched
#   IndividualApproval  the item must be approved by its own Id and name, never in a batch
#   Tool / PathArgs / CleanArgs / MeasureSub   (NativeCommand) CLI on PATH, arguments that print its
#               cache folder (read-only), arguments that clean it, and the sub-folder the clean command
#               really empties (default: the whole folder)
#   Handler     (CleanMgr) Disk Cleanup handler key under VolumeCaches (DiskCleaner.CleanMgr.psm1). The
#               cleanup takes it from this catalog by Key, never from plan.json.
#
# Admission test for every WIN-* / CM-* item (no-impact rule): the skill must never delete anything
# that impacts Windows or any application. "Impact" means any change a person or program could notice
# after the cleanup: slower boot or app start, a sign-in asked again, lost offline data, lost ability
# to roll back, reset, repair, uninstall or diagnose, or a component an app loads. Junk is only what
# Windows and apps no longer read: rotated/old logs, temp files of finished processes, caches that are
# not used for state. An item that cannot pass this test is not added. Existing items (SYS-*, USR-*,
# DEV-*, SELF-*) keep their own warnings and confirmation flow.
#
# Docker Desktop and WSL items are not listed here: they are discovered at analysis time by
# DiskCleaner.Containers.psm1 (methods DockerPrune, ClusterDelete, WslClean, VhdCompact).

$SysRoot = $env:SystemRoot
$SysDrv  = $env:SystemDrive
$PData   = $env:ProgramData

$DiskCleanerTargets = @(
    # ------------------------------------------------------------- system
    @{ Key='SYS-TEMP'; Scope='System'; Category='Windows temp'; Path="$SysRoot\Temp"; MinAgeHours=24; Risk='Safe'; Insight=$true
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
    @{ Key='USR-TEMP'; Scope='User'; Category='User temp'; Path='{U}\AppData\Local\Temp'; MinAgeHours=24; Risk='Safe'; Insight=$true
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
    @{ Key='USR-NPX'; Scope='User'; Category='Developer caches'; Path='{U}\AppData\Local\npm-cache\_npx'; MinAgeHours=24; Risk='Attention'
       Note='Packages fetched by npx (not touched by "npm cache clean"). The next npx run downloads them again.' }
    @{ Key='USR-NPMLOGS'; Scope='User'; Category='Developer caches'; Path='{U}\AppData\Local\npm-cache\_logs'; MinAgeHours=24; Risk='Safe'
       Note='npm debug logs older than 24 h.' }
    @{ Key='USR-PLAYWRIGHT'; Scope='User'; Category='Developer caches'; Path='{U}\AppData\Local\ms-playwright'; MinAgeHours=0; Risk='Attention'
       Note='Playwright browser builds. "npx playwright install" downloads them again (hundreds of MB per browser); Playwright tests fail offline until then.' }
    @{ Key='USR-CYPRESS'; Scope='User'; Category='Developer caches'; Path='{U}\AppData\Local\Cypress\Cache'; MinAgeHours=0; Risk='Attention'
       Note='Cypress app binaries. The next "npm install" or "npx cypress install" downloads them again; Cypress fails offline until then.' }
    @{ Key='USR-GRADLE'; Scope='User'; Category='Developer caches'; Path='{U}\.gradle\caches'; MinAgeHours=0; Risk='Attention'; AllowPersonal=$true
       Note='Gradle dependency and build caches. The next build downloads every dependency again and is slower; run "gradle --stop" first so no daemon holds files.' }

    # Native dev-cache tools (current user only). Offered only when the tool is on PATH and its cache
    # folder exists and is not empty. The tool cleans its own cache (Go module files are read-only, so
    # file-by-file deletion would fail). Size is measured read-only; the cleanup measures before/after.
    @{ Key='DEV-UV'; Scope='Current'; Category='Developer caches'; Method='NativeCommand'; Risk='Attention'
       Tool='uv'; PathArgs=@('cache', 'dir'); CleanArgs=@('cache', 'clean')
       Note='uv package cache, cleaned with "uv cache clean". The next uv sync/install downloads packages again. uv waits while another uv process holds the cache.' }
    @{ Key='DEV-NPMCACHE'; Scope='Current'; Category='Developer caches'; Method='NativeCommand'; Risk='Attention'
       Tool='npm'; PathArgs=@('config', 'get', 'cache'); CleanArgs=@('cache', 'clean', '--force'); MeasureSub='_cacache'
       Note='npm package cache, cleaned with "npm cache clean --force". That command empties _cacache only, so the size shown is _cacache; _npx and _logs are separate items. Offline installs need the network afterwards.' }
    @{ Key='DEV-GOBUILD'; Scope='Current'; Category='Developer caches'; Method='NativeCommand'; Risk='Attention'
       Tool='go'; PathArgs=@('env', 'GOCACHE'); CleanArgs=@('clean', '-cache')
       Note='Go build cache, cleaned with "go clean -cache". The next build recompiles everything and is slower.' }
    @{ Key='DEV-GOMOD'; Scope='Current'; Category='Developer caches'; Method='NativeCommand'; Risk='Attention'
       Tool='go'; PathArgs=@('env', 'GOMODCACHE'); CleanArgs=@('clean', '-modcache')
       Note='Go module cache. Its files are read-only, so only "go clean -modcache" removes them. The next build downloads modules again; offline builds fail until then.' }
    @{ Key='DEV-PNPMSTORE'; Scope='Current'; Category='Developer caches'; Method='NativeCommand'; Risk='Attention'
       Tool='pnpm'; PathArgs=@('store', 'path'); CleanArgs=@('store', 'prune')
       Note='pnpm content store, pruned with "pnpm store prune". Only packages no project references are removed, so the real gain is usually lower than the store size.' }

    # Profile root (C:\Users\<u>): loose files only, through the narrow RootFilesOnly gate.
    @{ Key='USR-ATOMICTMP'; Scope='User'; Category='Profile root leftovers'; Path='{U}'; NoRecurse=$true; RootFilesOnly=$true; AllowPersonal=$true
       Include=@('.claude.json.tmp.*', '.claude.json.*.tmp'); MinAgeHours=24; Risk='Safe'
       Note='Orphaned atomic-write temp copies of .claude.json left by Claude Code, older than 24 h. The real .claude.json is never matched.' }
    @{ Key='USR-ROOTSCRATCH'; Scope='User'; Category='Profile root leftovers'; Path='{U}'; NoRecurse=$true; RootFilesOnly=$true; AllowPersonal=$true
       IndividualApproval=$true; MinAgeHours=168; Risk='Attention'
       Include=@('*.txt', '*.log', '*.out', '*.err', '*.tsv', '*.sha', '*.tar', '.claude.json.bak*', '.claude.json.backup-*')
       Note='Loose scratch files directly in the profile folder (logs, outputs, dumps, old .claude.json backups), older than 7 days, usually left by agents and scripts. Config files, shell histories and documents are never matched. Approve individually after reading the file list.' }

    # ------------------------------------------------- windows junk (no-impact rule)
    # Each folder has a matching narrow entry in Get-DeletionAllowlist (DiskCleaner.Common.psm1); the
    # per-file gate enforces it at cleanup time. Keys with several folders repeat once per folder.
    foreach ($svc in 'ServiceProfiles\LocalService', 'ServiceProfiles\NetworkService', 'System32\config\systemprofile') {
        @{ Key='WIN-SVCTEMP'; Scope='System'; Category='Windows temp'; Path="$SysRoot\$svc\AppData\Local\Temp"; MinAgeHours=24; Risk='Safe'
           Note='Temp folders of Windows services.' }
    }
    foreach ($sub in 'WindowsUpdate', 'MoSetup', 'NetSetup', 'SIH', 'waasmedic', 'DPX', 'WinREAgent', 'PITR', 'SetupDiag') {
        @{ Key='WIN-LOGS'; Scope='System'; Category='Old logs'; Path="$SysRoot\Logs\$sub"; Include=@('*.log','*.etl','*.txt','*.cab'); MinAgeHours=720; Risk='Safe'
           Note='Old Windows setup/update logs Windows no longer reads.' }
    }
    @{ Key='WIN-PANTHER'; Scope='System'; Category='Old logs'; Path="$SysRoot\Panther"; Include=@('*.log','*.etl','*.txt'); Exclude=@('*.xml'); MinAgeHours=720; Risk='Safe'
       Note='Setup logs of past upgrades. Unattend files (*.xml) are never matched.' }
    @{ Key='WIN-SETUPAPI'; Scope='System'; Category='Old logs'; Path="$SysRoot\INF"; Include=@('setupapi.*.log')
       Exclude=@('setupapi.dev.log','setupapi.app.log','setupapi.setup.log','setupapi.offline.log'); NoRecurse=$true; MinAgeHours=720; Risk='Safe'
       Note='Rotated driver-install logs. The live setupapi logs are never matched.' }
    @{ Key='WIN-DEBUG'; Scope='System'; Category='Old logs'; Path="$SysRoot\Debug"; Include=@('*.log','*.bak'); NoRecurse=$true; MinAgeHours=720; Risk='Safe'
       Note='Old debug logs.' }
    @{ Key='WIN-RDPCACHE'; Scope='User'; Category='Windows caches'; Path='{U}\AppData\Local\Microsoft\Terminal Server Client\Cache'; MinAgeHours=24; Risk='Safe'
       Note='Remote Desktop image cache; files of an open session are locked and skipped.' }
    @{ Key='WIN-ELEVDIAG'; Scope='User'; Category='Windows temp'; Path='{U}\AppData\Local\ElevatedDiagnostics'; MinAgeHours=24; Risk='Safe'
       Note='Leftovers of finished Windows troubleshooters.' }
    @{ Key='WIN-BURN'; Scope='User'; Category='Windows temp'; Path='{U}\AppData\Local\Microsoft\Windows\Burn\Burn'; MinAgeHours=24; Risk='Safe'
       Note='Files staged for a disc burn that never happened.' }
    # Store apps: web cache and temp only, never LocalCache/LocalState/Settings. System packages are
    # denied by Get-StorePackageDenyList (allowlist) and skipped by the analysis.
    foreach ($sub in 'AC\INetCache', 'AC\Temp', 'TempState') {
        @{ Key='WIN-STORETEMP'; Scope='User'; Category='Store apps'; Path="{U}\AppData\Local\Packages\*\$sub"; MinAgeHours=24; Risk='Attention'
           Note='Store app web cache and temp (Windows may delete TempState itself). The app re-downloads web content; nothing it needs to run or sign in lives here. Close the app for full effect.' }
    }

    # Native Disk Cleanup handlers (cleanmgr /sagerun), offered only when the handler key exists. All
    # approved CM-* items run together in one cleanmgr run; see DiskCleaner.CleanMgr.psm1.
    # 'Windows Upgrade Log Files' is not offered: it removes setup logs Windows uses to troubleshoot,
    # with no age limit (fails the no-impact rule; WIN-LOGS / WIN-PANTHER cover them after 30 days).
    # The handler key 'Temporary Setup Files' is setupcln.dll (Windows upgrade staging), not this item.
    @{ Key='CM-SETUPTMP'; Scope='System'; Category='Windows temp'; Path=''; Method='CleanMgr'; Handler='Active Setup Temp Folders'; Risk='Safe'
       Note='Files left in msdownld.tmp by setup programs that are no longer running, removed by the native Disk Cleanup handler "Active Setup Temp Folders" (shown as "Temporary Setup Files").' }

    # This skill's own run folders. The current run is never touched.
    @{ Key='SELF-RUNS'; Scope='Current'; Category='Disk cleaner logs'; Path="$env:LOCALAPPDATA\WindowsDiskCleaner\runs"; MinAgeHours=168; Risk='Safe'
       Note='Plans, reports and audit logs of earlier runs of this skill, older than 7 days. The current run folder is excluded.' }
)
