# Next keyboard testbench (tb_nextkbd.sv): x68k_nextkbd against a key matrix model and KBCONV's handshake.
#   powershell -ExecutionPolicy Bypass -File next\sim\kbd\run_kbd.ps1
$ErrorActionPreference = 'Stop'
$next = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$viv  = if ($env:XILINX_VIVADO) { $env:XILINX_VIVADO } else {
  Split-Path -Parent (Split-Path -Parent (Get-Command vivado.bat -ErrorAction Stop).Source) }
$work = Join-Path $next 'build\sim_kbd'
New-Item -ItemType Directory -Force $work | Out-Null
Push-Location $work
try {
  cmd /c "`"$viv\bin\xvlog.bat`" --sv $next\rtl\x68k_nextkbd.sv $next\rtl\x68k_joy.sv $PSScriptRoot\tb_nextkbd.sv 2>&1" |
    Select-String -Pattern 'ERROR' | Select-Object -First 20
  if ($LASTEXITCODE) { throw 'xvlog failed' }
  cmd /c "`"$viv\bin\xelab.bat`" --timescale 1ns/1ps --debug off tb_nextkbd -s tb 2>&1" |
    Select-String -Pattern 'ERROR' | Select-Object -First 20
  if ($LASTEXITCODE) { throw 'xelab failed' }
  cmd /c "`"$viv\bin\xsim.bat`" tb -R 2>&1" | Select-String -Pattern '^(FAIL|PASSED|FAILED|ok |ERROR)'
} finally {
  Pop-Location
}
