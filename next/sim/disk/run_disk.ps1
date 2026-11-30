# Disk controller testbench (tb_disk.sv): x68k_disk + firmware against an SD card model with a FAT image.
#   powershell -ExecutionPolicy Bypass -File next\sim\disk\run_disk.ps1 [-Fat fat32|fat16] [-Netlist]
# Needs the firmware (next/fw/build.sh) and the card images (make_card_image.py fat32 / fat16).
# -Netlist: the post-synthesis netlist from synth_disk_netlist.tcl.
param([string]$Fat = 'fat32', [switch]$Netlist, [switch]$Trace)
$ErrorActionPreference = 'Stop'
$next = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$viv  = if ($env:XILINX_VIVADO) { $env:XILINX_VIVADO } else {
  Split-Path -Parent (Split-Path -Parent (Get-Command vivado.bat -ErrorAction Stop).Source) }
$work = Join-Path $next $(if ($Netlist) { 'build\sim_disk_netlist' } else { 'build\sim_disk_rtl' })
New-Item -ItemType Directory -Force $work | Out-Null
$card  = "$next\build\sim_disk\card_$Fat.hex".Replace('\', '/')   # xsim's plusargs lose backslashes
$quark = "$next\third_party\learn-fpga\FemtoRV\RTL\PROCESSOR\femtorv32_quark.v"

Push-Location $work
try {
  if ($Netlist) {
    cmd /c "`"$viv\bin\xvlog.bat`" $work\x68k_disk_funcsim.v 2>&1" | Select-String -Pattern 'ERROR' | Select-Object -First 20
    if ($LASTEXITCODE) { throw 'xvlog (netlist) failed' }
    cmd /c "`"$viv\bin\xvlog.bat`" --sv -d NETLIST $PSScriptRoot\tb_disk.sv 2>&1" | Select-String -Pattern 'ERROR' | Select-Object -First 20
    if ($LASTEXITCODE) { throw 'xvlog (testbench) failed' }
  } else {
    # FemtoRV uses some names before declaring them: compiled as plain Verilog, relaxed. BENCH: its own simulation
    # initialisation (the shift counter and x0, which the FPGA zeroes at power-up)
    cmd /c "`"$viv\bin\xvlog.bat`" --relax -d BENCH $quark 2>&1" | Select-String -Pattern 'ERROR' | Select-Object -First 20
    if ($LASTEXITCODE) { throw 'xvlog (FemtoRV) failed' }
    $tr = if ($Trace) { '-d TRACE' } else { '' }
    cmd /c "`"$viv\bin\xvlog.bat`" --sv $tr $next\rtl\x68k_disk.sv $PSScriptRoot\tb_disk.sv 2>&1" |
      Select-String -Pattern 'ERROR' | Select-Object -First 20
    if ($LASTEXITCODE) { throw 'xvlog failed' }
  }
  cmd /c "`"$viv\bin\xvlog.bat`" `"$viv\data\verilog\src\glbl.v`" 2>&1" | Out-Null
  cmd /c "`"$viv\bin\xelab.bat`" --relax -L unisims_ver -L secureip --timescale 1ns/1ps --debug off tb_disk glbl -s tb 2>&1" |
    Select-String -Pattern 'ERROR' | Select-Object -First 20
  if ($LASTEXITCODE) { throw 'xelab failed' }
  cmd /c "`"$viv\bin\xsim.bat`" tb -R -testplusarg `"CARD=$card`" 2>&1" |
    Select-String -Pattern '^(card|FAIL|PASSED|FAILED|ok |.*(mount slot|released|cpu ))'
} finally {
  Pop-Location
}
