$port = New-Object System.IO.Ports.SerialPort 'COM5', 115200
$port.ReadTimeout = 2000
$port.Open()

# Ctrl+C twice to interrupt
$port.Write([byte[]]@(3), 0, 1)
Start-Sleep -Milliseconds 300
$port.Write([byte[]]@(3), 0, 1)
Start-Sleep -Milliseconds 500

$data = ""
try { $data = $port.ReadExisting() } catch {}
Write-Output "After Ctrl+C: [$data]"

# Ctrl+D for soft reboot
$port.Write([byte[]]@(4), 0, 1)
Start-Sleep -Milliseconds 2000

try { $data = $port.ReadExisting() } catch {}
Write-Output "After Ctrl+D: [$data]"

$port.Close()
