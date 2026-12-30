# carTerm for Windows (technical-design.md §23.13): in PowerShell,
#   irm https://github.com/LiLinos/carTerm/releases/latest/download/install.ps1 | iex
# It runs in the Linux that Windows has (WSL2); all of it is in ~/.carterm there. In Windows it is
# in the Start menu and among the startup apps, and nothing has to be allowed by an administrator.
# CARTERM_DISTRO: in which Linux, if not in the default one.
& {
  $ErrorActionPreference = 'Stop'
  $from = '@FROM@'
  $env:WSL_UTF8 = '1'
  $zh = (Get-UICulture).Name -like 'zh*'
  # What is not ASCII is written as \u...: how PowerShell 5 reads this file is not known.
  function text($z, $e) { if ($zh) { [regex]::Unescape($z) } else { $e } }
  function stop($z, $e) { Write-Host (text $z $e) -ForegroundColor Yellow }

  $all = @()
  if (Get-Command wsl.exe -ErrorAction SilentlyContinue) {
    $ErrorActionPreference = 'Continue'
    $all = @(wsl.exe -l -v 2>$null | Select-String '^\s*(\*?)\s+(\S+)\s+\S+\s+([12])\s*$' | ForEach-Object { $_.Matches[0] })
  }
  $which = $all | Where-Object { if ($env:CARTERM_DISTRO) { $_.Groups[2].Value -eq $env:CARTERM_DISTRO } else { $_.Groups[1].Value } } | Select-Object -First 1
  if (!$all) {
    return stop '要先有 WSL2。用管理员身份打开 PowerShell，运行 wsl --install，重启电脑，再回来运行这条命令。' 'WSL2 is needed first. Open PowerShell as administrator, run wsl --install, restart the computer, then run this again.'
  }
  if (!$which) { return stop "没有名叫 $env:CARTERM_DISTRO 的 Linux。" "There is no Linux called $env:CARTERM_DISTRO." }
  $name = $which.Groups[2].Value
  if ($name -like 'docker-desktop*' -or $name -like 'podman-*') {
    return stop "默认的 $name 是给容器用的。先运行 wsl --install Ubuntu 装一个 Linux，再 wsl --set-default Ubuntu。" "The default one, $name, is for containers. Install a Linux with wsl --install Ubuntu, then run wsl --set-default Ubuntu."
  }
  if ($which.Groups[3].Value -ne '2') {
    return stop "$name 用的是 WSL1，先运行 wsl --set-version $name 2。" "$name uses WSL1. Run wsl --set-version $name 2 first."
  }
  Write-Host (text "装到 $name 里…" "Installing in $name...")
  $speaks = if ($zh) { 'zh_CN.UTF-8' } else { 'en_US.UTF-8' }
  wsl.exe -d $name --cd ~ --exec env LC_MESSAGES=$speaks sh -c "if command -v curl >/dev/null; then curl -fsSL $from/install.sh; else wget -qO- $from/install.sh; fi | sh"
}
