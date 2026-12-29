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


## Commission the first Windows Aggiorna channel (not commissioned)

The native shell can receive an independently reviewed update session. It does not derive trust from an old unsigned install, a manifest, environment variables, a first download, or another app. A visible desktop Aggiorna action opens the maintenance page; an absent channel or untrusted installed identity leaves the check disabled. Opening the page only reads local metadata and, for an explicitly commissioned session, verifies the installed native identity. No network request is made before the owner explicitly checks.

1. Establish an owner-approved **existing** trusted Authenticode publisher and confirm issuance/use policy, valid Code Signing EKU, chain/revocation, timestamping and private-key availability without exporting keys. If none is already available, stop at unsigned QA. Do not invent a signer pin.
2. Build the first signed baseline from the exact qualified source, preserve Inno AppId `196F552C-AD0D-42C5-9D10-3464E08E9C0B`, per-user install location and secure draft namespace. Sign the actual executable/bundled PE files, setup and uninstaller/temporary self-copies as required, then verify every actual binary, timestamp, identity and final hash. Review redistribution notices and approved distribution audience.
3. For the existing unsigned predecessor, use a separately owner-approved **manual** signed bootstrap installer through normal Windows consent; this is not trusted OTA. Verify the signed installed app's exact product, GUID marker, numeric and textual version and signer pin; confirm saved drafts survive, launch succeeds and no Windows security is weakened.
4. Before commissioning native install transport, close the existing staged-path substitution and predecessor check/launch race documented in `CoderWindowsNativeUpdatePort.launchBound`: qualify protected staging ownership/ACL, atomic or independently reverified installer handoff and an installer-side predecessor/version binding. Do not enable the host just because the signer is present. Verify failed/cancelled installation does not advance installed identity.
5. If the owner separately approves the first public release distribution for this already-public repository, use the existing exact `CoderPublicGitHubFeed` contract: lightweight source tag `v<version>+<build>`, prerelease, signed `AIVEXUS-AI-Coder-<version>-x64-Setup.exe`, exact version/build/target/signer, native bytes/hash, matching repository/owner/release/asset IDs and immutable source commit. Attach and verify installer first, then the closed `ai-coder-windows-beta.json` manifest last. No borrowed feeds or credentials. A dedicated owner-only feed instead requires separately commissioned owner authentication and reviewed exact HTTPS origin.
6. Only a source-reviewed commissioned host may construct the matching feed, native port and protected staging session, then supply it to the native shell. Start with signed baseline N; check availability explicitly, show verified N+1, obtain download/install consent, verify OS-trusted installation and actual version after relaunch. Repeat N+1→N+2 on both clean and physical ASUS, with saved drafts intact. Test invalid signer, unknown identity, stale version, mismatched digest, cancellation and no channel as fail-closed. A workflow artifact or a synthetic test is not a real release.
