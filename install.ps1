$ErrorActionPreference = 'Stop'
$repository = if ($env:NIBL_GITHUB_REPOSITORY) { $env:NIBL_GITHUB_REPOSITORY } else { 'So1uss/nibl-dist' }
$installDirectory = Join-Path $env:LOCALAPPDATA 'Nibl'
$startupDirectory = [Environment]::GetFolderPath('Startup')
$startupShortcut = Join-Path $startupDirectory 'Nibl.lnk'
$uninstall = $args -contains '--uninstall' -or $args -contains '-Uninstall' -or $env:NIBL_INSTALL_ACTION -eq 'uninstall'

function Get-GitHubHeaders {
  $headers = @{
    Accept = 'application/vnd.github+json'
    'X-GitHub-Api-Version' = '2022-11-28'
    'User-Agent' = 'Nibl-Windows-Installer'
  }
  $token = $env:GH_TOKEN
  if (-not $token) { $token = $env:GITHUB_TOKEN }
  if (-not $token -and (Get-Command gh -ErrorAction SilentlyContinue)) {
    $token = (& gh auth token 2>$null | Out-String).Trim()
  }
  if ($token) { $headers.Authorization = "Bearer $token" }
  return $headers
}

if ($uninstall) {
  if (Test-Path $startupShortcut) { Remove-Item -LiteralPath $startupShortcut -Force }
  $uninstaller = Join-Path $installDirectory 'uninstall.exe'
  if (Test-Path $uninstaller) {
    $process = Start-Process -FilePath $uninstaller -ArgumentList '/S' -Wait -PassThru
    if ($process.ExitCode -ne 0) { throw "Ошибка удаления N\bl / N\bl uninstaller exited with code $($process.ExitCode)." }
  }
  if (Test-Path $installDirectory) { Remove-Item -LiteralPath $installDirectory -Recurse -Force }
  Write-Output 'N\bl удалён / N\bl removed.'
  return
}

$headers = Get-GitHubHeaders
$releaseUrl = "https://api.github.com/repos/$repository/releases/latest"
$release = Invoke-RestMethod -Uri $releaseUrl -Headers $headers
$installerAsset = $release.assets | Where-Object { $_.name -like 'NiblWin-*.exe' } | Select-Object -First 1
if (-not $installerAsset) { throw "В последнем выпуске $repository не найден установщик NSIS .exe / No NSIS .exe asset was found in the latest release of $repository." }

$installerPath = Join-Path ([System.IO.Path]::GetTempPath()) "nibl-$($release.tag_name)-setup.exe"
Invoke-WebRequest -Uri $installerAsset.browser_download_url -Headers $headers -OutFile $installerPath
$arguments = "/S /D=$installDirectory"
$process = Start-Process -FilePath $installerPath -ArgumentList $arguments -Wait -PassThru
Remove-Item -LiteralPath $installerPath -Force -ErrorAction SilentlyContinue
if ($process.ExitCode -ne 0) { throw "Ошибка установки N\bl / N\bl installer exited with code $($process.ExitCode)." }

$application = Join-Path $installDirectory 'nibl.exe'
if (-not (Test-Path $application)) { throw "N\bl установлен, но файл $application не найден / N\bl was installed, but $application was not found." }
$shell = New-Object -ComObject WScript.Shell
$shortcut = $shell.CreateShortcut($startupShortcut)
$shortcut.TargetPath = $application
$shortcut.WorkingDirectory = $installDirectory
$shortcut.IconLocation = $application
$shortcut.Save()
Write-Output "N\bl установлен в $installDirectory и добавлен в автозагрузку / N\bl installed to $installDirectory and added to Windows startup."
