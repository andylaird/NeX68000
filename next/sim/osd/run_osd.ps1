# Overlay testbench (tb_osd.sv): x68k_osd on a synthetic display.
#   powershell -ExecutionPolicy Bypass -File next\sim\osd\run_osd.ps1
$ErrorActionPreference = 'Stop'
$next = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$viv  = if ($env:XILINX_VIVADO) { $env:XILINX_VIVADO } else {
  Split-Path -Parent (Split-Path -Parent (Get-Command vivado.bat -ErrorAction Stop).Source) }
$work = Join-Path $next 'build\sim_osd'
New-Item -ItemType Directory -Force $work | Out-Null
Push-Location $work
try {
  cmd /c "`"$viv\bin\xvlog.bat`" --sv $next\rtl\x68k_osd.sv $PSScriptRoot\tb_osd.sv 2>&1" |
    Select-String -Pattern 'ERROR' | Select-Object -First 20
  if ($LASTEXITCODE) { throw 'xvlog failed' }
  cmd /c "`"$viv\bin\xelab.bat`" --timescale 1ns/1ps --debug off tb_osd -s tb 2>&1" |
    Select-String -Pattern 'ERROR' | Select-Object -First 20
  if ($LASTEXITCODE) { throw 'xelab failed' }
  cmd /c "`"$viv\bin\xsim.bat`" tb -R 2>&1" | Select-String -Pattern '^(FAIL|PASSED|FAILED|ERROR)'
} finally {
  Pop-Location
}
