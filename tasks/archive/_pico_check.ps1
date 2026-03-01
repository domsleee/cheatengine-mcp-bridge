Get-PnpDevice | Where-Object { $_.FriendlyName -like '*Pico*' -or $_.FriendlyName -like '*CircuitPython*' -or $_.FriendlyName -like '*Board*' -or $_.FriendlyName -like '*RP2*' } | Select-Object Status, Class, FriendlyName | Format-Table -AutoSize

# Also check HID devices
Write-Output "`nHID Keyboards:"
Get-PnpDevice -Class Keyboard | Select-Object Status, FriendlyName | Format-Table -AutoSize
