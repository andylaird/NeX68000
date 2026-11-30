# MIDI controller testbench (tb_midi.sv): x68k_midi.sv (midiori's reduced YM3802, as em3802): registers, the serial
# output, interrupts and vectors, the general timer, break, active sensing.
#   powershell -ExecutionPolicy Bypass -File next\sim\midi\run_midi.ps1
$ErrorActionPreference = 'Stop'
$next = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$viv  = if ($env:XILINX_VIVADO) { $env:XILINX_VIVADO } else {
  Split-Path -Parent (Split-Path -Parent (Get-Command vivado.bat -ErrorAction Stop).Source) }
$work = Join-Path $next 'build\sim_midi'
New-Item -ItemType Directory -Force $work | Out-Null
Push-Location $work
try {
  cmd /c "`"$viv\bin\xvlog.bat`" --sv $next\rtl\x68k_midi.sv $PSScriptRoot\tb_midi.sv 2>&1" |
    Select-String -Pattern 'ERROR' | Select-Object -First 20
  if ($LASTEXITCODE) { throw 'xvlog failed' }
  cmd /c "`"$viv\bin\xelab.bat`" --timescale 1ns/1ps --debug off tb_midi -s tb 2>&1" |
    Select-String -Pattern 'ERROR' | Select-Object -First 20
  if ($LASTEXITCODE) { throw 'xelab failed' }
  cmd /c "`"$viv\bin\xsim.bat`" tb -R 2>&1" | Select-String -Pattern '^(FAIL|PASSED|FAILED|ok |ERROR)'
} finally {
  Pop-Location
}
