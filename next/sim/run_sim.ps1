# Simulate the SRAM memory subsystem with Vivado's simulator (xsim): see tb_sram_mem.sv.
#   powershell -ExecutionPolicy Bypass -File next\sim\run_sim.ps1 [-Netlist]
# -Netlist simulates the post-synthesis netlist (written by next/synth_mem.tcl) instead of the RTL.
# Vivado: $env:XILINX_VIVADO, or the one on the PATH.
param([switch]$Netlist)
$ErrorActionPreference = 'Stop'
$root = Split-Path -Parent $PSScriptRoot
$viv  = if ($env:XILINX_VIVADO) { $env:XILINX_VIVADO } else {
  Split-Path -Parent (Split-Path -Parent (Get-Command vivado.bat -ErrorAction Stop).Source) }
$work = Join-Path $root $(if ($Netlist) { 'build\sim_netlist' } else { 'build\sim' })
New-Item -ItemType Directory -Force $work | Out-Null

$dut = if ($Netlist) { @("$root\build\synth_mem\x68k_sram_mem_netlist.v") }
       else { @("$root\rtl\x68k_sram_phy.sv", "$root\rtl\x68k_sram_mem.sv") }
$src = (@($dut) + @("$root\..\sramtest\sim\sram_model.sv", "$root\sim\tb_sram_mem.sv")) -join ' '
Write-Host "DUT: $($dut -join ', ')"

Push-Location $work
try {
  cmd /c "`"$viv\bin\xvlog.bat`" --sv $src 2>&1"
  if ($LASTEXITCODE) { throw 'xvlog failed' }
  cmd /c "`"$viv\bin\xvlog.bat`" `"$viv\data\verilog\src\glbl.v`" 2>&1"
  if ($LASTEXITCODE) { throw 'xvlog glbl failed' }
  cmd /c "`"$viv\bin\xelab.bat`" -L unisims_ver -L secureip --timescale 1ps/1ps --debug off tb_sram_mem glbl -s tb 2>&1"
  if ($LASTEXITCODE) { throw 'xelab failed' }
  cmd /c "`"$viv\bin\xsim.bat`" tb -R 2>&1"
} finally {
  Pop-Location
}
