# DMA channel equivalence: upstream dma1ch vs the one-adder patch (next/tools/patch_dma1ch.py).
#   powershell -ExecutionPolicy Bypass -File next\sim\dma\run_dma_equiv.ps1 [-Trials N]
param([int]$Trials = 3000)
$ErrorActionPreference = 'Stop'
$next = Split-Path -Parent (Split-Path -Parent $PSScriptRoot)
$proj = Split-Path -Parent $next
$viv  = if ($env:XILINX_VIVADO) { $env:XILINX_VIVADO } else {
  Split-Path -Parent (Split-Path -Parent (Get-Command vivado.bat -ErrorAction Stop).Source) }
$work = Join-Path $next 'build\sim_dma'
New-Item -ItemType Directory -Force $work | Out-Null

$orig = "$proj\upstream\rtl\DMAC\dma1ch.vhd"
$pat  = "$work\dma1ch_patched.vhd"
$new  = "$work\dma1ch_new.vhd"
python -I "$proj\next\tools\patch_dma1ch.py" $orig $pat
if ($LASTEXITCODE) { throw 'patch failed' }
# same design under another entity name, so both can be elaborated together
(Get-Content $pat -Raw) -replace '\bdma1ch\b', 'dma1ch_new' | Set-Content -Encoding ascii $new

Push-Location $work
try {
  cmd /c "`"$viv\bin\xvhdl.bat`" $proj\upstream\rtl\LIB\g_srff.vhd $orig $new 2>&1"
  if ($LASTEXITCODE) { throw 'xvhdl failed' }
  cmd /c "`"$viv\bin\xvlog.bat`" --sv $PSScriptRoot\tb_dma1ch_equiv.sv 2>&1"
  if ($LASTEXITCODE) { throw 'xvlog failed' }
  cmd /c "`"$viv\bin\xelab.bat`" --debug typical tb_dma1ch_equiv -s tb 2>&1"
  if ($LASTEXITCODE) { throw 'xelab failed' }
  cmd /c "`"$viv\bin\xsim.bat`" tb -R -testplusarg `"TRIALS=$Trials`" 2>&1"
} finally {
  Pop-Location
}
