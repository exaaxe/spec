# เช็กสเปกเครื่องว่าพอสำหรับ AI Local Assistant ไหม (Windows)
# รัน:  powershell -ExecutionPolicy Bypass -File .\check_specs.ps1
# ผลจะขึ้นบนจอ และบันทึกเป็นไฟล์ spec_report.txt ไว้ข้างสคริปต์ ส่งไฟล์นี้ให้ทีมได้เลย
# ไม่เก็บชื่อเครื่อง ชื่อผู้ใช้ IP หรือเลขซีเรียล

$ErrorActionPreference = 'SilentlyContinue'
$lines = New-Object System.Collections.Generic.List[string]
function Out-Line([string]$s) { $lines.Add($s); Write-Host $s }
function Out-Check([string]$mark, [string]$name, [string]$value, [string]$note) {
    $s = "{0}  {1,-14} {2}" -f $mark, $name, $value
    if ($note) { $s += "  -> $note" }
    Out-Line $s
}
$OK = '[OK]  '; $WARN = '[WARN]'; $BAD = '[BAD] '; $INFO = '[INFO]'

Out-Line "=== เช็กสเปกเครื่องสำหรับ AI Local Assistant ==="
Out-Line ("วันที่ตรวจ: " + (Get-Date -Format 'yyyy-MM-dd HH:mm'))
Out-Line ""

# ---------- GPU ----------
Out-Line "--- การ์ดจอ (สำคัญที่สุด) ---"
$gpus = @()
$smi = Get-Command nvidia-smi -ErrorAction SilentlyContinue
if (-not $smi -and (Test-Path "$env:SystemRoot\System32\nvidia-smi.exe")) { $smi = "$env:SystemRoot\System32\nvidia-smi.exe" }
if ($smi) {
    $raw = & $smi --query-gpu=name,memory.total,driver_version --format=csv,noheader,nounits 2>$null
    foreach ($r in $raw) {
        $p = $r -split ',\s*'
        if ($p.Count -ge 3) { $gpus += [pscustomobject]@{ Name = $p[0].Trim(); VramGB = [math]::Round([double]$p[1] / 1024, 1); Driver = $p[2].Trim() } }
    }
}
if ($gpus.Count -eq 0) {
    # ไม่มี nvidia-smi: อ่านจาก registry (Win32_VideoController บอก VRAM ได้สูงสุดแค่ 4 GB)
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
$nvidia = $gpus | Where-Object { $_.Name -match 'NVIDIA' }
if (-not $nvidia) {
    foreach ($g in $gpus) { Out-Check $INFO 'GPU' $g.Name '' }
    Out-Check $BAD 'GPU' 'ไม่พบการ์ด NVIDIA' 'vLLM ต้องใช้การ์ด NVIDIA (CUDA) ใช้เครื่องนี้รันโมเดลไม่ได้'
} else {
    foreach ($g in $nvidia) {
        Out-Check $INFO 'GPU' $g.Name ("ไดรเวอร์ " + $g.Driver)
        if ($g.VramGB -ge 31) { Out-Check $OK 'VRAM' "$($g.VramGB) GB" 'รันโมเดลได้ครบตามแผน รวมรุ่น 27B-35B' }
        elseif ($g.VramGB -ge 15) { Out-Check $WARN 'VRAM' "$($g.VramGB) GB" 'พอสำหรับโมเดล 4B-12B ส่วนรุ่น 27B-35B ไม่พอ ต้องตัดออกจาก benchmark' }
        elseif ($g.VramGB -gt 0) { Out-Check $BAD 'VRAM' "$($g.VramGB) GB" 'ต่ำกว่า 16 GB รันได้แค่โมเดลเล็ก ไม่พอสำหรับใช้งานจริง' }
        else { Out-Check $WARN 'VRAM' 'อ่านไม่ได้' 'ติดตั้งไดรเวอร์ NVIDIA แล้วรันใหม่ หรือดูใน Task Manager > Performance > GPU' }
        if ($g.Name -match 'RTX\s*50\d\d|RTX PRO|Blackwell') { Out-Check $OK 'รุ่น' 'Blackwell (RTX 50)' 'ใช้ NVFP4 ได้ตามแผน' }
        else { Out-Check $WARN 'รุ่น' 'ไม่ใช่ RTX 50' 'ใช้ NVFP4 ไม่ได้ ต้องเปลี่ยนไปใช้ AWQ/GPTQ แทน' }
    }
}
Out-Line ""

# ---------- CPU / RAM ----------
Out-Line "--- CPU และ RAM ---"
$cpu = Get-CimInstance Win32_Processor | Select-Object -First 1
$cores = (Get-CimInstance Win32_Processor | Measure-Object NumberOfCores -Sum).Sum
$threads = (Get-CimInstance Win32_Processor | Measure-Object NumberOfLogicalProcessors -Sum).Sum
$cpuNote = if ($cores -ge 8) { '' } else { 'แนะนำ 8 คอร์ขึ้นไป (OCR, Qdrant, Docker ใช้ CPU ด้วย)' }
Out-Check ($(if ($cores -ge 8) { $OK } else { $WARN })) 'CPU' ("$($cpu.Name.Trim()) ($cores คอร์ / $threads เธรด)") $cpuNote

$ramGB = [math]::Round((Get-CimInstance Win32_ComputerSystem).TotalPhysicalMemory / 1GB, 0)
$sticks = Get-CimInstance Win32_PhysicalMemory
$slotsUsed = @($sticks).Count
$slotsAll = (Get-CimInstance Win32_PhysicalMemoryArray | Measure-Object MemoryDevices -Sum).Sum
$speed = ($sticks | Select-Object -First 1).ConfiguredClockSpeed
$ramInfo = "$ramGB GB (ใช้ $slotsUsed จาก $slotsAll สล็อต, $speed MT/s)"
if ($ramGB -ge 60) { Out-Check $OK 'RAM' $ramInfo '' }
elseif ($ramGB -ge 30) { Out-Check $WARN 'RAM' $ramInfo 'พอใช้ แนะนำ 64 GB ถ้าจะ fine-tune บนเครื่องนี้' }
else { Out-Check $BAD 'RAM' $ramInfo 'แนะนำอย่างน้อย 32 GB' }
Out-Line ""

# ---------- Disk ----------
Out-Line "--- ดิสก์ ---"
$pdisks = Get-PhysicalDisk
foreach ($d in $pdisks) {
    $type = "$($d.MediaType)"; if ($d.BusType -eq 'NVMe') { $type = 'NVMe SSD' }
    Out-Check $INFO 'ดิสก์' ("{0} · {1} GB · {2}" -f $d.FriendlyName, [math]::Round($d.Size / 1GB, 0), $type) ''
}
$vols = Get-Volume | Where-Object { $_.DriveLetter -and $_.DriveType -eq 'Fixed' }
$totalFree = 0
foreach ($v in $vols) {
    $free = [math]::Round($v.SizeRemaining / 1GB, 0); $totalFree += $free
    Out-Check $INFO ("ไดรฟ์ " + $v.DriveLetter + ':') ("ว่าง $free จาก " + [math]::Round($v.Size / 1GB, 0) + " GB") ''
}
$hasSsd = $pdisks | Where-Object { $_.MediaType -eq 'SSD' -or $_.BusType -eq 'NVMe' }
if ($totalFree -ge 500) { Out-Check $OK 'พื้นที่ว่าง' "$totalFree GB" '' }
elseif ($totalFree -ge 200) { Out-Check $WARN 'พื้นที่ว่าง' "$totalFree GB" 'พอเริ่มได้ แต่โมเดลหลายตัวรวมกันเกิน 100 GB แนะนำ 500 GB' }
else { Out-Check $BAD 'พื้นที่ว่าง' "$totalFree GB" 'ไม่พอ ต้องมีอย่างน้อย 200 GB สำหรับโมเดล + เอกสาร + Docker' }
if (-not $hasSsd) { Out-Check $WARN 'SSD' 'ไม่พบ SSD' 'โหลดโมเดลจาก HDD จะช้ามาก' }
Out-Line ""

# ---------- OS ----------
Out-Line "--- ระบบปฏิบัติการ ---"
$os = Get-CimInstance Win32_OperatingSystem
Out-Check $INFO 'OS' ("$($os.Caption) build $($os.BuildNumber)") 'ต้องถามว่าลง Ubuntu ทับ หรือต้องเก็บ Windows ไว้'
$bl = Get-BitLockerVolume -MountPoint $env:SystemDrive -ErrorAction SilentlyContinue
if ($bl) {
    $blOn = $bl.ProtectionStatus -eq 'On'
    Out-Check ($(if ($blOn) { $WARN } else { $INFO })) 'BitLocker' ($(if ($blOn) { 'เปิดอยู่' } else { 'ปิด' })) ($(if ($blOn) { 'ถ้าจะแบ่งพาร์ทิชันลง Ubuntu ต้องมีรหัสกู้คืน BitLocker ก่อน' } else { '' }))
} else { Out-Check $INFO 'BitLocker' 'ตรวจไม่ได้' 'ต้องเปิด PowerShell แบบ Run as administrator' }
$sb = $null; try { $sb = Confirm-SecureBootUEFI -ErrorAction Stop } catch {}
if ($sb -eq $true) { Out-Check $INFO 'Secure Boot' 'เปิด' 'ลงไดรเวอร์ NVIDIA บน Ubuntu ต้องลงทะเบียน MOK หรือปิด Secure Boot' }
elseif ($sb -eq $false) { Out-Check $INFO 'Secure Boot' 'ปิด' '' }
else { Out-Check $INFO 'Secure Boot' 'ตรวจไม่ได้' 'ต้องรันแบบ administrator หรือเครื่องเป็น Legacy BIOS' }
$virt = (Get-CimInstance Win32_Processor | Select-Object -First 1).VirtualizationFirmwareEnabled
$hv = (Get-CimInstance Win32_ComputerSystem).HypervisorPresent
if ($virt -or $hv) { Out-Check $OK 'Virtualization' 'เปิด' 'ใช้ WSL2 + Docker ได้ ถ้าต้องเก็บ Windows' }
else { Out-Check $WARN 'Virtualization' 'ปิด' 'ถ้าจะใช้ WSL2 ต้องเปิด VT-x/AMD-V ใน BIOS' }
$board = Get-CimInstance Win32_BaseBoard
Out-Check $INFO 'เมนบอร์ด' ("$($board.Manufacturer) $($board.Product)") ''
Out-Line ""

# ---------- Network ----------
Out-Line "--- เครือข่าย ---"
$nics = Get-NetAdapter -Physical | Where-Object { $_.Status -ne 'Not Present' }
$wiredUp = $false
foreach ($n in $nics) {
    $kind = if ($n.PhysicalMediaType -match '802\.3' -or $n.InterfaceDescription -match 'Ethernet|GbE|Realtek PCIe|Intel\(R\) Ethernet') { 'สาย LAN' } elseif ($n.PhysicalMediaType -match 'Native 802\.11|Wireless' -or $n.InterfaceDescription -match 'Wi-?Fi|Wireless') { 'Wi-Fi' } else { 'อื่น ๆ' }
    if ($kind -eq 'สาย LAN' -and $n.Status -eq 'Up') { $wiredUp = $true }
    Out-Check $INFO $kind ("$($n.InterfaceDescription) · $($n.Status) · $($n.LinkSpeed)") ''
}
if ($wiredUp) { Out-Check $OK 'LAN' 'ต่อสายอยู่' '' }
else { Out-Check $WARN 'LAN' 'ไม่ได้ต่อสาย LAN' 'เซิร์ฟเวอร์ควรต่อสาย ไม่ควรใช้ Wi-Fi' }
Out-Line ""

Out-Line "--- จดเองเพิ่ม (สคริปต์ตรวจไม่ได้) ---"
Out-Line "- PSU กี่วัตต์ (ดูสติกเกอร์ข้างพาวเวอร์ซัพพลาย)"
Out-Line "- เปิดเครื่องทิ้งไว้ 24 ชม. ได้ไหม มี UPS ไหม"
Out-Line "- ลง Ubuntu ทับได้ไหม หรือต้องเก็บ Windows ไว้"
Out-Line "- ใครดูแลเครื่อง และใครเข้าห้องได้บ้าง"

$report = Join-Path $PSScriptRoot 'spec_report.txt'
if (-not $PSScriptRoot) { $report = Join-Path (Get-Location) 'spec_report.txt' }
[System.IO.File]::WriteAllLines($report, $lines, (New-Object System.Text.UTF8Encoding($true)))
Write-Host ""
Write-Host "บันทึกผลไว้ที่ $report" -ForegroundColor Green
