# macOS port discovery: the REAL ConvertFrom-AiHelperIoreg (from the package under test) against macOS-style `ioreg -p IOService
# -l -w0` trees: other serial devices before and after the board, two boards, a board picked by its USB serial number.
param([Parameter(Mandatory)][string]$UsbScript)
$ErrorActionPreference = 'Stop'
$script:fail = 0
function Check([string]$name, $got, $want) {
  if ("$got" -ceq "$want") { Write-Host "  ok    $name  -> '$got'" }
  else { Write-Host "  FAIL  $name  got '$got' want '$want'"; $script:fail++ }
}
. $UsbScript

# one USB device of an ioreg tree, with the serial-port node (IOCalloutDevice) a few levels below it
function New-IoregDevice([int]$Indent, [string]$Name, [int]$Vid, [int]$Prod, [string]$Serial, [string]$Callout) {
  $p = ' ' * $Indent
  $l = @("$p+-o $Name  <class IOUSBHostDevice, id 0x1000, registered, matched, active, busy 0 (3 ms), retain 30>",
         "$p| {", "$p|   `"USB Serial Number`" = `"$Serial`"", "$p|   `"idProduct`" = $Prod", "$p|   `"idVendor`" = $Vid", "$p| }", "$p|")
  $l += "$p  +-o AppleUSBHostCompositeDevice  <class AppleUSBHostCompositeDevice, id 0x1001, retain 8>"
  $l += "$p  +-o $Name  <class IOUSBHostInterface, id 0x1002, retain 9>"
  $l += "$p    | {", "$p    |   `"bInterfaceClass`" = 2", "$p    | }"
  $l += "$p    +-o AppleUSBACMControl  <class AppleUSBACMControl, id 0x1003, retain 6>"
  $l += "$p      +-o AppleUSBACMData  <class AppleUSBACMData, id 0x1004, retain 6>"
  $l += "$p        +-o IOModemSerialStreamSync  <class IOModemSerialStreamSync, id 0x1005, retain 8>"
  $l += "$p          | {", "$p          |   `"IOCalloutDevice`" = `"$Callout`"", "$p          |   `"IODialinDevice`" = `"$($Callout -replace '/cu\.', '/tty.')`"", "$p          | }"
  return $l
}
$head = @('+-o Root  <class IORegistryEntry, id 0x100000100, retain 35>', '  +-o AppleARMPE  <class AppleARMPE, id 0x100000110, retain 20>')
$decoy    = New-IoregDevice 4 'USB-Serial Controller' 4292 60000 '0001' '/dev/cu.usbserial-0001'    # a CP210x: not our board
$boardA   = New-IoregDevice 4 'USB JTAG/serial debug unit' 12346 4097 '34:CD:B0:D1:2E:5C' '/dev/cu.usbmodem1101'
$boardB   = New-IoregDevice 4 'USB JTAG/serial debug unit' 12346 4097 'AA:BB:CC:00:00:02' '/dev/cu.usbmodem2201'
$otherEsp = New-IoregDevice 4 'ESP32-S2' 12346 2 'S2' '/dev/cu.usbmodem3301'                          # Espressif vendor, another product

Write-Host 'macOS port discovery (ConvertFrom-AiHelperIoreg)'
Check 'a decoy serial device, then the board'  (ConvertFrom-AiHelperIoreg ($head + $decoy + $boardA) '') '/dev/cu.usbmodem1101'
Check 'no board plugged in'                    (ConvertFrom-AiHelperIoreg ($head + $decoy + $otherEsp) '') ''
Check 'two boards: the first one wins'         (ConvertFrom-AiHelperIoreg ($head + $boardA + $boardB) '') '/dev/cu.usbmodem1101'
Check 'two boards: pick the second by serial'  (ConvertFrom-AiHelperIoreg ($head + $boardA + $boardB) 'AABBCC000002') '/dev/cu.usbmodem2201'
Check 'two boards: pick the first by serial'   (ConvertFrom-AiHelperIoreg ($head + $boardA + $boardB) '34CDB0D12E5C') '/dev/cu.usbmodem1101'
Check 'the serial of a board that is not there' (ConvertFrom-AiHelperIoreg ($head + $boardA + $boardB) 'FFFFFFFFFFFF') ''
Check 'a board after another Espressif device' (ConvertFrom-AiHelperIoreg ($head + $decoy + $boardA + $otherEsp + $boardB) 'AABBCC000002') '/dev/cu.usbmodem2201'
Check 'an empty ioreg'                         (ConvertFrom-AiHelperIoreg @() '') ''

if ($script:fail) { Write-Host "ioreg-test: $($script:fail) check(s) failed."; exit 1 }
Write-Host 'ioreg-test: all passed'
exit 0
