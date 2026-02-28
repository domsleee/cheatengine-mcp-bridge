Add-Type -TypeDefinition "using System;using System.Runtime.InteropServices;public class W{[DllImport(""user32.dll"")]public static extern bool SetForegroundWindow(IntPtr h);}" -Language CSharp
[W]::SetForegroundWindow([IntPtr]11864174)
