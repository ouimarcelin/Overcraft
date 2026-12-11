# Overcraft 1.1.0 installer for Windows. No program stays running afterwards.
#   1. Copies the EffectCraft panel to %APPDATA%\EffectCraft\Scripts\ScriptUI Panels\Overcraft 1.1.0\.
#   2. Makes VectorCraft's control token (%APPDATA%\Overcraft\VectorCraft\control.token) and sets
#      VECTORCRAFT_CONTROL_PORT=7979 and VECTORCRAFT_CONTROL_TOKEN_FILE for your user
#      (skip with -SansPort). VectorCraft 0.25+ answers its port only after authentication.
#   3. Opens VectorCraft with the two plug-ins (menu commands, panel) so you can confirm them.
#   4. Copies the Blender add-on (overcraft_blender) into each Blender version's add-ons folder
#      and turns it on (Blender must be closed for that to stick).
# Usage: powershell -ExecutionPolicy Bypass -File install.ps1 [-SansPort]
param([switch]$SansPort)
$ErrorActionPreference = "Stop"
$here = Split-Path -Parent $MyInvocation.MyCommand.Path
$port = 7979

$panelDir = Join-Path $env:APPDATA "EffectCraft\Scripts\ScriptUI Panels\Overcraft 1.1.0"
New-Item -ItemType Directory -Force -Path $panelDir | Out-Null
# The panel can't find the home folder by itself: write the apps' folder into it (with /).
$root = $env:APPDATA -replace '\\', '/'
$jsx = [IO.File]::ReadAllText((Join-Path $here "Overcraft.jsx"), [Text.Encoding]::UTF8).Replace("@@ROOT@@", $root)
[IO.File]::WriteAllText((Join-Path $panelDir "Overcraft.jsx"), $jsx, (New-Object Text.UTF8Encoding $false))
Write-Host "OK EffectCraft panel: Window > Overcraft 1.1.0 > Overcraft.jsx"

# FigCraft plug-in, DesignCraft library, PhotoCraft exchange folder: the EffectCraft panel
# installs them in each app the first time it sees the app open with its port.
$oc = Join-Path $env:APPDATA "Overcraft"
foreach ($d in @("FigCraft", "DesignCraft", "PhotoCraft\out")) { New-Item -ItemType Directory -Force -Path (Join-Path $oc $d) | Out-Null }
# Left by an earlier 1.1.0 build that had two languages.
Remove-Item (Join-Path $oc "language") -ErrorAction SilentlyContinue
Copy-Item (Join-Path $here "figcraft\figcraft-plugin.json"), (Join-Path $here "figcraft\overcraft_figcraft.wasm") (Join-Path $oc "FigCraft") -Force
Copy-Item (Join-Path $here "Overcraft.dclib") (Join-Path $oc "DesignCraft") -Force
$pcToken = Join-Path $oc "PhotoCraft\control.token"
if (-not (Test-Path $pcToken) -or (Get-Item $pcToken).Length -lt 64) {
  $b = New-Object byte[] 32
  [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($b)
  [IO.File]::WriteAllText($pcToken, (-join ($b | ForEach-Object { $_.ToString("x2") })), (New-Object Text.UTF8Encoding $false))
}
icacls $pcToken /inheritance:r /grant:r "$($env:USERNAME):(R,W)" | Out-Null

$token = Join-Path $env:APPDATA "Overcraft\VectorCraft\control.token"
if (-not $SansPort) {
  New-Item -ItemType Directory -Force -Path (Split-Path $token) | Out-Null
  if (-not (Test-Path $token) -or (Get-Item $token).Length -lt 64) {
    $bytes = New-Object byte[] 32
    [Security.Cryptography.RandomNumberGenerator]::Create().GetBytes($bytes)
    $hex = -join ($bytes | ForEach-Object { $_.ToString("x2") })
    [IO.File]::WriteAllText($token, $hex, (New-Object Text.UTF8Encoding $false))
  }
  # Only this user may read it.
  icacls $token /inheritance:r /grant:r "$($env:USERNAME):(R,W)" | Out-Null
  [Environment]::SetEnvironmentVariable("VECTORCRAFT_CONTROL_PORT", "$port", "User")
  [Environment]::SetEnvironmentVariable("VECTORCRAFT_CONTROL_TOKEN_FILE", $token, "User")
  [Environment]::SetEnvironmentVariable("FIGCRAFT_CONTROL_PORT", "7981", "User")
  [Environment]::SetEnvironmentVariable("DESIGNCRAFT_CONTROL_PORT", "7983", "User")
  [Environment]::SetEnvironmentVariable("PHOTOCRAFT_CONTROL_PORT", "7985", "User")
  [Environment]::SetEnvironmentVariable("PHOTOCRAFT_CONTROL_TOKEN_FILE", $pcToken, "User")
  [Environment]::SetEnvironmentVariable("PHOTOCRAFT_AUTOMATION_WRITE_ROOT", (Join-Path $oc "PhotoCraft\out"), "User")
  [Environment]::SetEnvironmentVariable("PHOTOCRAFT_AUTOMATION_READ_ROOT", (Join-Path $oc "PhotoCraft\out"), "User")
  Write-Host "OK Control ports: VectorCraft $port, FigCraft 7981, DesignCraft 7983, PhotoCraft 7985 (from each app's next launch)"
}

# VectorCraft's executable: its install folder in the registry, else the usual places.
function Find-App($app) {
  $exe = $app.ToLower() + ".exe"
  $dirs = @()
  foreach ($root in @("HKCU:\Software\Microsoft\Windows\CurrentVersion\Uninstall",
                      "HKLM:\Software\Microsoft\Windows\CurrentVersion\Uninstall",
                      "HKLM:\Software\WOW6432Node\Microsoft\Windows\CurrentVersion\Uninstall")) {
    Get-ChildItem $root -ErrorAction SilentlyContinue | ForEach-Object {
      $loc = (Get-ItemProperty $_.PSPath -ErrorAction SilentlyContinue).InstallLocation
      if ($loc -and $loc.ToLower().Contains($app.ToLower())) { $dirs += $loc }
    }
  }
  foreach ($pf in @($env:ProgramFiles, $env:ProgramW6432, (Join-Path $env:LOCALAPPDATA "Programs"))) {
    if ($pf) { $dirs += (Join-Path $pf $app); $dirs += (Join-Path $pf "Craft Apps\$app") }
  }
  foreach ($d in $dirs) {
    foreach ($p in @((Join-Path $d $exe), (Join-Path $d "bin\$exe"))) { if (Test-Path $p) { return $p } }
  }
  return $null
}

$vc = Find-App "VectorCraft"
if ($vc) {
  $vcArgs = @()
  if (-not $SansPort) { $vcArgs += @("--control", "$port", "--control-token-file", "`"$token`"") }
  $vcArgs += "`"$(Join-Path $here 'Overcraft.wasm')`""
  $vcArgs += "`"$(Join-Path $here 'OvercraftPanel.wasm')`""
  Start-Process -FilePath $vc -WorkingDirectory (Split-Path $vc) -ArgumentList $vcArgs
  Write-Host "-> Confirm both plug-ins in VectorCraft. Restart the apps, then click Connection in the EffectCraft panel: it opens VectorCraft's Overcraft panel."
} else {
  Write-Host "VectorCraft not found: install the plug-ins later (open Overcraft.wasm and OvercraftPanel.wasm with VectorCraft)."
}
$bl = Join-Path $env:APPDATA "Blender Foundation\Blender"
$blExe = Get-ChildItem -Path "$env:ProgramFiles\Blender Foundation" -Recurse -Filter blender.exe -ErrorAction SilentlyContinue | Select-Object -First 1
$versions = @(Get-ChildItem -Path $bl -Directory -ErrorAction SilentlyContinue | Where-Object { $_.Name -match '^\d' } | ForEach-Object { $_.Name })
if ($versions.Count -eq 0 -and $blExe -and ($blExe.Directory.Name -match '(\d+\.\d+)')) { $versions = @($Matches[1]) }
if ($versions.Count -gt 0) {
  foreach ($v in $versions) {
    $dst = Join-Path $bl "$v\scripts\addons"
    New-Item -ItemType Directory -Force -Path $dst | Out-Null
    Remove-Item -Recurse -Force (Join-Path $dst "overcraft_blender") -ErrorAction SilentlyContinue
    Copy-Item -Recurse (Join-Path $here "overcraft_blender") $dst
  }
  if ($blExe) {
    & $blExe.FullName -b --python-expr "import bpy, addon_utils; addon_utils.enable('overcraft_blender', default_set=True, persistent=True); bpy.ops.wm.save_userpref()" | Out-Null
    Write-Host "Blender add-on installed and enabled: 3D Viewport > sidebar (N) > Overcraft."
  } else {
    Write-Host "Blender add-on copied: enable 'Overcraft' in Preferences > Add-ons."
  }
} else {
  Write-Host "Blender not found: install the overcraft_blender folder later (Preferences > Add-ons > Install)."
}
Write-Host "-> In EffectCraft: Settings > Scripting & Expressions > 'Allow Scripts to Write Files and Access Network'."
Write-Host "-> Then quit and restart your apps. The full guide: 'Overcraft 1.1.0 Guide.pdf' (in French: 'Guide Overcraft 1.1.0.pdf'), in this folder."
