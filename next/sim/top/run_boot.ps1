# Boot simulation of the whole board top (tb_next_boot.sv).
#   powershell -ExecutionPolicy Bypass -File next\sim\top\run_boot.ps1 [-Ms N] [-Netlist] [-NoCompile]
#   -Netlist  the post-synthesis netlist from synth_sim_netlist.tcl (the pre-board check); otherwise the RTL, through
#             the project scripts from make_boot_sim.tcl (upstream's HDL has constructs xsim rejects; see the doc)
# Needs the card folder from next/tools/make_card.py.
param([int]$Ms = 10, [switch]$Netlist, [switch]$NoCompile)
$ErrorActionPreference = 'Stop'
$next = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$proj = Split-Path -Parent $next
$viv  = if ($env:XILINX_VIVADO) { $env:XILINX_VIVADO } else {
  Split-Path -Parent (Split-Path -Parent (Get-Command vivado.bat -ErrorAction Stop).Source) }
$env:PATH = "$viv\bin;$env:PATH"
$show = '^(loaded|FAIL|PASSED|FAILED|reset vector|----|     |.*(bus |progress|vsync|CPU out))'

if ($Netlist) {
  $xs  = Join-Path $next 'build\sim_boot_netlist'
  $net = "$xs\x68k_next_top_funcsim.v"
  if (-not (Test-Path $net)) { throw "run synth_sim_netlist.tcl first" }
  if (-not $NoCompile) {
    cmd /c "cd /d `"$xs`" && xvlog.bat $net $viv\data\verilog\src\glbl.v 2>&1" | Select-String -Pattern 'ERROR' | Select-Object -First 20
    if ($LASTEXITCODE) { throw 'xvlog (netlist) failed' }
    cmd /c "cd /d `"$xs`" && xvlog.bat --sv -d NETLIST $proj\sramtest\sim\sram_model.sv $PSScriptRoot\tb_next_boot.sv 2>&1" |
      Select-String -Pattern 'ERROR' | Select-Object -First 20
    if ($LASTEXITCODE) { throw 'xvlog (testbench) failed' }
    cmd /c "cd /d `"$xs`" && xelab.bat --mt auto --debug off -L unisims_ver -L secureip --timescale 1ps/1ps --snapshot boot tb_next_boot glbl -log elaborate.log 2>&1" |
      Select-String -Pattern 'ERROR' | Select-Object -First 20
    if ($LASTEXITCODE) { throw 'xelab (netlist) failed' }
  }
} else {
  $xs = Join-Path $next 'build\sim_boot\boot_sim.sim\sim_1\behav\xsim'
  if (-not (Test-Path "$xs\compile.bat")) { throw "run make_boot_sim.tcl first" }
  # fx68k loads its microcode from the working directory
  Copy-Item "$proj\synth\build\microrom.mem", "$proj\synth\build\nanorom.mem" $xs -Force
  if (-not $NoCompile) {
    cmd /c "cd /d `"$xs`" && .\compile.bat 2>&1" | Select-String -Pattern 'ERROR|error:' | Select-Object -First 30
    if ($LASTEXITCODE) { throw 'compile failed (see compile.log)' }
    cmd /c "cd /d `"$xs`" && xelab --relax --mt auto --debug off -L xil_defaultlib -L altera_mf -L unisims_ver -L unimacro_ver -L secureip --snapshot boot xil_defaultlib.tb_next_boot xil_defaultlib.glbl -log elaborate.log 2>&1" |
      Select-String -Pattern 'ERROR' | Select-Object -First 30
    if ($LASTEXITCODE) { throw 'elaborate failed (see elaborate.log)' }
  }
}
cmd /c "cd /d `"$xs`" && xsim boot -R -testplusarg `"MS=$Ms`" -log boot.log 2>&1" | Select-String -Pattern $show
