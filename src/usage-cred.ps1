# usage-cred.ps1 - ulozi cookie do Windows Credential Manageru (cte ji odtamtud tray).
# Zamerne ASCII (zadna diakritika), aby ho PS 5.1 cetl spravne i bez BOM.
#
#   ... -File usage-cred.ps1 -Target "nazev"   (hodnota jako base64 na stdin)
#
# Hodnota se predava jako base64, aby prosla rourou bez poskozeni kodovani.

param([Parameter(Mandatory)][string]$Target)

Set-StrictMode -Version Latest
$ErrorActionPreference = 'Stop'

Add-Type -TypeDefinition @'
using System;
using System.ComponentModel;
using System.Runtime.InteropServices;

public static class Cred {
  [StructLayout(LayoutKind.Sequential, CharSet = CharSet.Unicode)]
  struct CREDENTIAL {
    public int Flags, Type; public string TargetName, Comment; public System.Runtime.InteropServices.ComTypes.FILETIME LastWritten;
    public int BlobSize; public IntPtr Blob; public int Persist, AttributeCount; public IntPtr Attributes; public string TargetAlias, UserName;
  }
  [DllImport("advapi32.dll", CharSet = CharSet.Unicode, SetLastError = true)]
  static extern bool CredWriteW(ref CREDENTIAL cred, int flags);

  public static void Write(string target, byte[] value) {
    var pin = GCHandle.Alloc(value, GCHandleType.Pinned);
    try {
      var cred = new CREDENTIAL {
        Type = 1,      // CRED_TYPE_GENERIC
        Persist = 2,   // CRED_PERSIST_LOCAL_MACHINE
        TargetName = target, UserName = "claude-usage-tray",
        Blob = pin.AddrOfPinnedObject(), BlobSize = value.Length
      };
      if (!CredWriteW(ref cred, 0)) throw new Win32Exception(Marshal.GetLastWin32Error());
    }
    finally { Array.Clear(value, 0, value.Length); pin.Free(); }
  }
}
'@

[Cred]::Write($Target, [Convert]::FromBase64String([Console]::In.ReadToEnd().Trim()))
