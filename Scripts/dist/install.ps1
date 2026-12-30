# carTerm for Windows (technical-design.md §23.13): in PowerShell,
#   irm https://github.com/LiLinos/carTerm/releases/latest/download/install.ps1 | iex
# Into %LOCALAPPDATA%\carTerm, with an entry in the Start menu, among the startup apps and in the
# list of installed apps, where it can be taken away; no administrator has to allow anything.
# Where carTerm is in a Linux of this Windows (WSL2) already, that one is updated.
# CARTERM_DISTRO: into the Linux of that name. CARTERM_DESKTOP=no: no entries, nothing in the path.
& {
  $ErrorActionPreference = 'Stop'
  $ProgressPreference = 'SilentlyContinue'
  $version = '@VERSION@'
  $from = if ($env:CARTERM_FROM) { $env:CARTERM_FROM } else { '@FROM@' }
  $files = @(@('windows-x86_64', '@windows-x86_64@'), @('windows-@PARTS@', '@parts@'))
  $zh = (Get-UICulture).Name -like 'zh*'
  # What is not ASCII is written as \u...: how PowerShell 5 reads this file is not known.
  function text($z, $e) { if ($zh) { [regex]::Unescape($z) } else { $e } }
  function stop($z, $e) { Write-Host (text $z $e) -ForegroundColor Yellow }

  $link = Join-Path ([Environment]::GetFolderPath('Programs', 'DoNotVerify')) 'carTerm.lnk'
  $name = $env:CARTERM_DISTRO
  if (!$name -and (Test-Path $link) -and (New-Object -ComObject WScript.Shell).CreateShortcut($link).Arguments -match 'wsl\.exe -d (\S+)') { $name = $Matches[1] }
  if ($name) {
    $env:WSL_UTF8 = '1'
    $ErrorActionPreference = 'Continue'
    $its = @(wsl.exe -l -v 2>$null | Select-String '^\s*\*?\s+(\S+)\s+\S+\s+([12])\s*$' | ForEach-Object { $_.Matches[0] } | Where-Object { $_.Groups[1].Value -eq $name })
    if (!$its) { return stop "没有名叫 $name 的 Linux。" "There is no Linux called $name." }
    if ($its[0].Groups[2].Value -ne '2') {
      return stop "$name 用的是 WSL1，先运行 wsl --set-version $name 2。" "$name uses WSL1. Run wsl --set-version $name 2 first."
    }
    Write-Host (text "装到 $name 里…" "Installing in $name...")
    $speaks = if ($zh) { 'zh_CN.UTF-8' } else { 'en_US.UTF-8' }
    return wsl.exe -d $name --cd ~ --exec env LC_MESSAGES=$speaks sh -c "if command -v curl >/dev/null; then curl -fsSL $from/install.sh; else wget -qO- $from/install.sh; fi | sh"
  }

  $build = [Environment]::OSVersion.Version.Build
  if ($build -lt 17763 -or ![Environment]::Is64BitOperatingSystem -or ($env:PROCESSOR_ARCHITECTURE -eq 'ARM64' -and $build -lt 22000)) {
    return stop '要 64 位的 Windows 10 1809 或更新的版本，ARM 的电脑要 Windows 11。' 'carTerm needs a 64-bit Windows 10 1809 or later, and Windows 11 on ARM.'
  }
  # Whatever an administrator's terminal starts has all rights: the tabs would. By ssh there is no other.
  $me = [Security.Principal.WindowsIdentity]::GetCurrent()
  $isHigh = ([Security.Principal.WindowsPrincipal]$me).IsInRole([Security.Principal.WindowsBuiltInRole]::Administrator)
  $isSplit = !$me.User.Value.EndsWith('-500') -and (Get-ItemProperty 'HKLM:\SOFTWARE\Microsoft\Windows\CurrentVersion\Policies\System').EnableLUA -ne 0
  if ($isHigh -and $isSplit -and !$env:SSH_CONNECTION) {
    return stop '请在普通的 PowerShell 窗口里运行，不要用管理员身份：否则标签页里的程序也都有管理员权限。' 'Please run this in an ordinary PowerShell window, not as administrator: all programs in its tabs would have those rights too.'
  }

  $all = "$env:LOCALAPPDATA\carTerm"
  $dir = "$all\install"
  if (Test-Path $dir) { Remove-Item -Recurse -Force $dir }
  $null = New-Item -ItemType Directory -Force "$dir\out"
  Push-Location $dir
  try {
    Write-Host (text "正在下载 carTerm $version…" "Downloading carTerm $version...")
    foreach ($f in $files) {
      # What comes along changes seldom, and is there already then.
      if (Test-Path "$all\bin\$($f[0] -replace '^windows-', '')") { continue }
      $url = "$from/carterm-$($f[0]).tar.gz"
      try { Invoke-WebRequest -UseBasicParsing $url -OutFile "$dir\pack" } catch { return stop "下载不了 $url" "$url cannot be downloaded" }
      if ((Get-FileHash -Algorithm SHA256 "$dir\pack").Hash -ne $f[1]) { return stop '下载的内容不对，什么都没有装。' 'What came is not what was expected; nothing was installed.' }
      # By names alone: it may not know all letters of a user's name.
      & "$env:SystemRoot\System32\tar.exe" -xzf pack -C out
      if ($LASTEXITCODE) { return stop '解不开下载的包。' 'The package cannot be unpacked.' }
    }
    # The rest is the program's own.
    & "$dir\out\bin\carterm.exe" install
    if ("$env:Path;" -notlike "*$all\bin;*") { $env:Path += ";$all\bin" }
  } finally {
    Pop-Location
    Remove-Item -Recurse -Force $dir -ErrorAction SilentlyContinue
  }
}
