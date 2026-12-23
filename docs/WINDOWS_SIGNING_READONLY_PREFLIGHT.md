# Windows owner read-only signing preflight

The existing AIVEXUS Windows signing policy requires a trusted Authenticode certificate, private key availability, Code Signing EKU, valid dates, trusted chain/revocation, and explicit owner authorization of the publisher for this application. Existing Orchestrator workflows document the signing environment, but source code and secret names are **not proof** that a valid certificate is configured. Development/QA builds can be unsigned. Nothing is imported, generated or exported by this preflight.

When the owner's ASUS Windows 11 is connected, inspect only certificate **metadata** (not key bytes), from a normal PowerShell terminal. The following reads Current User and Local Machine personal certificate stores, Code Signing EKU only, and reports a public SHA256 fingerprint, useable-key flag, validity and current trust check. It does not request a private key operation, certificate export, password, administrative change or signature. Chain/revocation checks can contact configured CA endpoints; a failed check while offline is **not proof** of an invalid certificate.

```powershell
$stores = @('Cert:\CurrentUser\My','Cert:\LocalMachine\My')
foreach ($store in $stores) {
  try {
    $certs = Get-ChildItem -Path $store -CodeSigningCert -ErrorAction Stop
  } catch {
    Write-Output "Certificate metadata unavailable for $store"
    continue
  }
  foreach ($cert in $certs) {
    $chain = New-Object System.Security.Cryptography.X509Certificates.X509Chain
    $chain.ChainPolicy.RevocationMode = 'Online'
    $chain.ChainPolicy.RevocationFlag = 'ExcludeRoot'
    $chain.ChainPolicy.VerificationFlags = 'NoFlag'
    $sha = [System.Security.Cryptography.SHA256]::Create()
    try {
      $fingerprint = [BitConverter]::ToString($sha.ComputeHash($cert.RawData)).Replace('-','').ToLowerInvariant()
      try { $trusted = $chain.Build($cert) } catch { $trusted = $false }
      $codeSigningEku = @($cert.EnhancedKeyUsageList | Where-Object { $_.ObjectId.Value -eq '1.3.6.1.5.5.7.3.3' }).Count -gt 0
      [PSCustomObject]@{
        Store = $store
        CertificateSHA256 = $fingerprint
        HasPrivateKey = $cert.HasPrivateKey
        NotBefore = $cert.NotBefore
        Expires = $cert.NotAfter
        InDate = ($cert.NotBefore -le (Get-Date) -and $cert.NotAfter -gt (Get-Date))
        CodeSigningEKU = $codeSigningEku
        ChainTrustedWithOnlineRevocation = $trusted
      }
    } finally {
      $sha.Dispose()
      $chain.Dispose()
    }
  }
}
```

If an existing explicitly identified AIVEXUS Setup.exe is available, a separate read-only `Get-AuthenticodeSignature -LiteralPath <known-file>` can check the actual installer. A successful old development release is not proof of a trusted certificate. Do not copy any certificate/password to chat, export the key, request a token/PIN, or reuse its identity without checking the issuer's policy and owner authorization for AI Coder.

Also check availability of an already-installed Windows SDK SignTool (command/path metadata only). The original Inno installer signing procedure must cover application PE files, setup, uninstaller and temporary self-copies before final hash/receipt; signing just the finished Setup.exe is insufficient for the known ASUS Smart App Control block. Preserve Defender, Smart App Control and normal install consent. A self-signed certificate is not a trusted distribution certificate.

## Decision

- Existing valid trusted publisher, matching use policy and explicitly approved scope: plan a protected owner-only signing job and verify signer identity/closure on clean Windows and physical ASUS. No export or provisioning in this preflight.
- No confirmed trusted publisher: retain explicitly unsigned **QA-only** build, which may be physically tested only when normal OS protections allow it. Do not bypass blocked installation, claim signed distribution, or enable trusted production OTA. A QA artifact is not a release.
- Do not purchase a certificate, create a paid service, or publish in a store without explicit approval. Microsoft Store free signing is for Store-certified MSIX, not direct-download Inno EXE. SignPath Foundation OSS eligibility depends on licensing and open-source criteria, not merely public repository visibility; not established for this project.

Android permanent app signing is separate, uses an app-specific key, owner-controlled encrypted storage and tested backup, and does not require an Authenticode certificate. No previously used Android key is reused for this application.

Sources: [Orchestrator Windows signing requirements](https://github.com/pilialvu75-hue/Ai-orchestrator-riserva/blob/main/docs/windows-trusted-beta-signing.md), [Microsoft code signing options](https://learn.microsoft.com/en-us/windows/apps/package-and-deploy/code-signing-options).
