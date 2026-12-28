# usage-cred.ps1 - ulozeni/cteni cookie ve Windows Credential Manageru.
# Zamerne ASCII (zadna diakritika), aby ho PS 5.1 cetl spravne i bez BOM.
#
#   write:  ... -Mode write -Target "nazev"   (hodnota jako base64 na stdin)
#   read:   ... -Mode read  -Target "nazev"   (hodnota vraci jako base64 na stdout)
#
# Hodnota se predava jako base64, aby prosla rourou bez poskozeni kodovani.
# Tenhle skript tajemstvi vypisuje jen pri -Mode read a jen na stdout (interni
# roura pro poller) - nikam ho neuklada v otevrene podobe.

[CmdletBinding()]
param(
    [Parameter(Mandatory)][ValidateSet('write', 'read')][string]$Mode,
    [Parameter(Mandatory)][string]$Target
)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.Runtime.InteropServices;

namespace ClaudeCred {
  [StructLayout(LayoutKind.Sequential, CharSet=CharSet.Unicode)]
  public struct CREDENTIAL {
    public uint Flags; public uint Type; public string TargetName; public string Comment;
    public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
    public uint CredentialBlobSize; public IntPtr CredentialBlob; public uint Persist;
    public uint AttributeCount; public IntPtr Attributes; public string TargetAlias; public string UserName;
  }

  public static class Api {
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern bool CredWriteW(ref CREDENTIAL cred, uint flags);
    [DllImport("advapi32.dll", CharSet=CharSet.Unicode, SetLastError=true)]
    public static extern bool CredReadW(string target, uint type, uint flags, out IntPtr credential);
    [DllImport("advapi32.dll", SetLastError=true)]
    public static extern void CredFree(IntPtr cred);
  }
}
'@

$TYPE_GENERIC = 1
$PERSIST_LOCAL_MACHINE = 2

switch ($Mode) {
    'write' {
        $b64 = [Console]::In.ReadToEnd().Trim()
        $bytes = [Convert]::FromBase64String($b64)
        $ptr = [System.Runtime.InteropServices.Marshal]::AllocHGlobal($bytes.Length)
        try {
            [System.Runtime.InteropServices.Marshal]::Copy($bytes, 0, $ptr, $bytes.Length)
            $cred = New-Object ClaudeCred.CREDENTIAL
            $cred.Type = $TYPE_GENERIC
            $cred.TargetName = $Target
            $cred.CredentialBlobSize = $bytes.Length
            $cred.CredentialBlob = $ptr
            $cred.Persist = $PERSIST_LOCAL_MACHINE
            $cred.UserName = 'claude-usage-tray'
            if (-not [ClaudeCred.Api]::CredWriteW([ref]$cred, 0)) {
                throw "CredWrite selhalo: $([System.Runtime.InteropServices.Marshal]::GetLastWin32Error())"
            }
        }
        finally {
            [System.Runtime.InteropServices.Marshal]::FreeHGlobal($ptr)
            [Array]::Clear($bytes, 0, $bytes.Length)
        }
    }
    'read' {
        $out = [IntPtr]::Zero
        if (-not [ClaudeCred.Api]::CredReadW($Target, $TYPE_GENERIC, 0, [ref]$out)) {
            $err = [System.Runtime.InteropServices.Marshal]::GetLastWin32Error()
            if ($err -eq 1168) { exit 2 }   # ERROR_NOT_FOUND
            throw "CredRead selhalo: $err"
        }
        $bytes = $null
        try {
            $cred = [System.Runtime.InteropServices.Marshal]::PtrToStructure($out, [Type][ClaudeCred.CREDENTIAL])
            $bytes = New-Object byte[] $cred.CredentialBlobSize
            [System.Runtime.InteropServices.Marshal]::Copy($cred.CredentialBlob, $bytes, 0, $cred.CredentialBlobSize)
            [Console]::Out.Write([Convert]::ToBase64String($bytes))
        }
        finally {
            [ClaudeCred.Api]::CredFree($out)
            if ($null -ne $bytes) { [Array]::Clear($bytes, 0, $bytes.Length) }
        }
    }
}
