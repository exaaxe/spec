# Spec check for the AI Local Assistant server (Windows)
# Run:  irm https://raw.githubusercontent.com/exaaxe/spec/main/s.ps1 | iex
#   or: powershell -ExecutionPolicy Bypass -File .\check_specs.ps1
# Prints results and saves spec_report.txt on the Desktop.
# Does not collect computer name, user name, IP, MAC or serial numbers.

$ErrorActionPreference = 'SilentlyContinue'
$lines = New-Object System.Collections.Generic.List[string]
function Out-Line([string]$s) { $lines.Add($s); Write-Host $s }
function Out-Check([string]$mark, [string]$name, [string]$value, [string]$note) {
    $s = "{0}  {1,-15} {2}" -f $mark, $name, $value
    if ($note) { $s += "  -> $note" }
    Out-Line $s
}
$OK = '[OK]  '; $WARN = '[WARN]'; $BAD = '[BAD] '; $INFO = '[INFO]'

Out-Line "=== AI Local Assistant - server spec check ==="
Out-Line ("Checked: " + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
Out-Line ""

# ---------- GPU ----------
Out-Line "--- GPU (most important) ---"
$gpus = @()
$smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
foreach ($c in @("$env:SystemRoot\System32\nvidia-smi.exe", "$env:ProgramFiles\NVIDIA Corporation\NVSMI\nvidia-smi.exe")) { if (-not $smi -and (Test-Path $c)) { $smi = $c } }
if ($smi) {
    $raw = & $smi --query-gpu=name,memory.total,driver_version --format=csv,noheader,nounits 2>$null
    foreach ($r in $raw) {
        $p = $r -split ',\s*'
        if ($p.Count -ge 3) { $gpus += [pscustomobject]@{ Name = $p[0].Trim(); VramGB = [math]::Round([double]$p[1] / 1024, 1); Driver = $p[2].Trim() } }
    }
}
if ($gpus.Count -eq 0) {
    # No nvidia-smi: read the registry (Win32_VideoController caps VRAM at 4 GB)
    $keys = Get-ChildItem 'HKLM:\SYSTEM\ControlSet001\Control\Class\{4d36e968-e325-11ce-bfc1-08002be10318}' -ErrorAction SilentlyContinue |
        Where-Object { $_.PSChildName -match '^\d{4}$' }
    foreach ($k in $keys) {
        $v = Get-ItemProperty $k.PSPath
        if ($v.DriverDesc) {
            $mem = $v.'HardwareInformation.qwMemorySize'
            if (-not $mem) { $mem = $v.'HardwareInformation.MemorySize' }
            $gb = if ($mem) { [math]::Round([double]$mem / 1GB, 1) } else { 0 }
            $gpus += [pscustomobject]@{ Name = $v.DriverDesc; VramGB = $gb; Driver = $v.DriverVersion }
        }
    }
}
$nvidia = $gpus | Where-Object { $_.Name -match 'NVIDIA|GeForce|Quadro|RTX|Tesla|TITAN' }
if (-not $nvidia) {
    foreach ($g in $gpus) { Out-Check $INFO 'GPU' $g.Name '' }
    Out-Check $BAD 'GPU' 'No NVIDIA GPU found' 'vLLM needs an NVIDIA (CUDA) GPU; this PC cannot run the models'
} else {
    foreach ($g in $nvidia) {
        Out-Check $INFO 'GPU' $g.Name ("driver " + $g.Driver)
        if ($g.VramGB -ge 31) { Out-Check $OK 'VRAM' "$($g.VramGB) GB" 'runs every model in the plan, incl. 27B-35B' }
        elseif ($g.VramGB -ge 15) { Out-Check $WARN 'VRAM' "$($g.VramGB) GB" 'OK for 4B-12B models; 27B-35B will not fit' }
        elseif ($g.VramGB -gt 0) { Out-Check $BAD 'VRAM' "$($g.VramGB) GB" 'under 16 GB: small models only, not enough for real use' }
        else { Out-Check $WARN 'VRAM' 'unknown' 'install the NVIDIA driver and rerun, or see Task Manager > Performance > GPU' }
        if ($g.Name -match 'RTX\s*50[5-9]0\b|Blackwell') { Out-Check $OK 'Generation' 'Blackwell (RTX 50)' 'NVFP4 supported as planned' }
        else { Out-Check $WARN 'Generation' 'not RTX 50' 'no NVFP4; use AWQ/GPTQ models instead' }
    }
}
Out-Line ""

# ---------- CPU / RAM ----------
Out-Line "--- CPU and RAM ---"
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$cores = (Get-CimInstance Win32_Processor | Measure-Object NumberOfCores -Sum).Sum
$threads = (Get-CimInstance Win32_Processor | Measure-Object NumberOfLogicalProcessors -Sum).Sum
$cpuNote = if ($cores -ge 8) { '' } else { '8+ cores recommended (OCR, Qdrant, Docker also use CPU)' }
Out-Check ($(if ($cores -ge 8) { $OK } else { $WARN })) 'CPU' ("$($cpu.Name.Trim()) ($cores cores / $threads threads)") $cpuNote

$ramGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 0)
$sticks = Get-CimInstance Win32_PhysicalMemory
$slotsUsed = @($sticks).Count
$slotsAll = (Get-CimInstance Win32_PhysicalMemoryArray | Measure-Object MemoryDevices -Sum).Sum
$speed = ($sticks | Select-Object -First 1).ConfiguredClockSpeed
$ramInfo = "$ramGB GB ($slotsUsed of $slotsAll slots used, $speed MT/s)"
if ($ramGB -ge 60) { Out-Check $OK 'RAM' $ramInfo '' }
elseif ($ramGB -ge 30) { Out-Check $WARN 'RAM' $ramInfo 'usable; 64 GB recommended for fine-tuning on this PC' }
else { Out-Check $BAD 'RAM' $ramInfo 'at least 32 GB recommended' }
Out-Line ""

# ---------- Disk ----------
Out-Line "--- Disks ---"
$pdisks = Get-PhysicalDisk
foreach ($d in $pdisks) {
    $type = "$($d.MediaType)"; if ($d.BusType -eq 'NVMe') { $type = 'NVMe SSD' }
    Out-Check $INFO 'Disk' ("{0} | {1} GB | {2}" -f $d.FriendlyName, [math]::Round($d.Size / 1GB, 0), $type) ''
}
$vols = Get-Volume | Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' }
$totalFree = 0
foreach ($v in $vols) {
    $free = [math]::Round($v.SizeRemaining / 1GB, 0); $totalFree += $free
    Out-Check $INFO ("Drive " + $v.DriveLetter + ':') ("$free GB free of " + [math]::Round($v.Size / 1GB, 0) + " GB") ''
}
$hasSsd = $pdisks | Where-Object { $_.MediaType -eq 'SSD' -or $_.BusType -eq 'NVMe' }
if ($totalFree -ge 500) { Out-Check $OK 'Free space' "$totalFree GB" '' }
elseif ($totalFree -ge 200) { Out-Check $WARN 'Free space' "$totalFree GB" 'enough to start; several models exceed 100 GB, 500 GB recommended' }
else { Out-Check $BAD 'Free space' "$totalFree GB" 'need at least 200 GB for models + documents + Docker' }
if (-not $hasSsd) { Out-Check $WARN 'SSD' 'no SSD found' 'loading models from an HDD is very slow' }
Out-Line ""

# ---------- OS ----------
Out-Line "--- Operating system ---"
$os = Get-CimInstance Win32_OperatingSystem
Out-Check $INFO 'OS' ("$($os.Caption) build $($os.BuildNumber)") 'ask: can Ubuntu replace it, or must Windows stay?'
$bl = Get-BitLockerVolume -MountPoint $env:SystemDrive -ErrorAction SilentlyContinue
if ($bl) {
    $blOn = $bl.ProtectionStatus -eq 'On'
    Out-Check ($(if ($blOn) { $WARN } else { $INFO })) 'BitLocker' ($(if ($blOn) { 'ON' } else { 'off' })) ($(if ($blOn) { 'get the BitLocker recovery key before any partitioning' } else { '' }))
} else { Out-Check $INFO 'BitLocker' 'not checked' 'run PowerShell as administrator to check' }
$sb = $null; try { $sb = Confirm-SecureBootUEFI -ErrorAction Stop } catch {}
if ($sb -eq $true) { Out-Check $INFO 'Secure Boot' 'ON' 'NVIDIA driver on Ubuntu needs MOK enrollment or Secure Boot off' }
elseif ($sb -eq $false) { Out-Check $INFO 'Secure Boot' 'off' '' }
else { Out-Check $INFO 'Secure Boot' 'not checked' 'run as administrator, or PC uses legacy BIOS' }
$virt = (Get-CimInstance Win32_Processor | Select-Object -First 1).VirtualizationFirmwareEnabled
$hv = (Get-CimInstance Win32_ComputerSystem).HypervisorPresent
if ($virt -or $hv) { Out-Check $OK 'Virtualization' 'enabled' 'WSL2 + Docker possible if Windows must stay' }
else { Out-Check $WARN 'Virtualization' 'disabled' 'enable VT-x/AMD-V in BIOS to use WSL2' }
$board = Get-CimInstance Win32_BaseBoard
Out-Check $INFO 'Motherboard' ("$($board.Manufacturer) $($board.Product)") ''
Out-Line ""

# ---------- Network ----------
Out-Line "--- Network ---"
$nics = Get-NetAdapter -Physical | Where-Object { $_.Status -ne 'Not Present' }
$wiredUp = $false
foreach ($n in $nics) {
    $kind = if ($n.PhysicalMediaType -match '802\.3' -or $n.InterfaceDescription -match 'Ethernet|GbE|Realtek PCIe|Intel\(R\) Ethernet') { 'LAN' } elseif ($n.PhysicalMediaType -match 'Native 802\.11|Wireless' -or $n.InterfaceDescription -match 'Wi-?Fi|Wireless') { 'Wi-Fi' } else { 'Other' }
    if ($kind -eq 'LAN' -and $n.Status -eq 'Up') { $wiredUp = $true }
    Out-Check $INFO $kind ("$($n.InterfaceDescription) | $($n.Status) | $($n.LinkSpeed)") ''
}
if ($wiredUp) { Out-Check $OK 'LAN cable' 'connected' '' }
else { Out-Check $WARN 'LAN cable' 'not connected' 'a server should use a LAN cable, not Wi-Fi' }
Out-Line ""

Out-Line "--- Write down by hand (script cannot check) ---"
Out-Line "- PSU wattage (sticker on the power supply)"
Out-Line "- Can the PC stay on 24 hours? Is there a UPS?"
Out-Line "- Can Ubuntu replace Windows, or must Windows stay?"
Out-Line "- Who looks after the PC, and who can enter the room?"

$desk = [Environment]::GetFolderPath('Desktop')
if (-not $desk -or -not (Test-Path $desk)) { $desk = $HOME }
$report = Join-Path $desk 'spec_report.txt'
[System.IO.File]::WriteAllLines($report, $lines)
Write-Host ""
Write-Host "Saved to $report" -ForegroundColor Green
