<#  DevSync.psm1  ──────────────────────────────────────────────────
    Bidirectional add‑only sync with safe collision handling.
    ▸ Adds missing files/folders on each side
    ▸ Never overwrites anything
    ▸ Collisions (same path, diff hash or any hash missing)
        – always copy A‑version into B   (…_from‑A.*)
        – copy B‑version into A           (…_from‑B.*)
            • when ‑ReplicateBoth is supplied **OR**
            • when either side’s hash is missing
    ▸ Clones ACLs for every new item
    ▸ Built‑in ‑WhatIf / ‑Verbose / transcript
#>

function DevSync {
    [CmdletBinding(SupportsShouldProcess=$true,ConfirmImpact='Low')]
    param(
        [Parameter(Mandatory)]
        [ValidateScript({Test-Path $_ -PathType Container})]
        [string]$SourceA,

        [Parameter(Mandatory)]
        [ValidateScript({Test-Path $_ -PathType Container})]
        [string]$SourceB,

        [switch]$ReplicateBoth        # also copy B→A replicas
    )

    #── helpers ──────────────────────────────────────────────────────
    function Copy-Acl {
        param([string]$From,[string]$To)
        if ($PSCmdlet.ShouldProcess($To,'Clone ACL')) {
            try { Get-Acl $From | Set-Acl $To }
            catch { Write-Warning "ACL copy failed: $($_.Exception.Message)" }
        }
    }

    function Get-FileTable {
        <#
            Returns an array of PSCustomObjects with:
              RelPath – path relative to root
              Full    – full path
              Hash    – SHA‑256 hash or $null if hashing failed
            Any hashing failure is tolerated; the file is still listed
            but marked as "hash‑less".
        #>
        param([string]$Root)

        $results = @()

        Get-ChildItem -Path $Root -Recurse -File -ErrorAction SilentlyContinue |
            ForEach-Object {
                try {
                    $hashObj = Get-FileHash -Algorithm SHA256 -Path $_.FullName -ErrorAction Stop
                    $hashVal = $hashObj.Hash
                } catch {
                    Write-Warning "Hashing failed → treating '$($_.FullName)' as hash‑less: $($_.Exception.Message)"
                    $hashVal = $null
                }

                $results += [pscustomobject]@{
                    RelPath = $_.FullName.Substring($Root.Length).TrimStart('\')
                    Full    = $_.FullName
                    Hash    = $hashVal
                }
            }

        return $results
    }

    function Copy-Replica {
        param(
            [string]$DestRoot,
            [pscustomobject]$Row,
            [string]$Tag       # 'from-A' or 'from-B'
        )
        $alt = '{0}_{1:yyyyMMdd_HHmmss}_{2}{3}' -f
               ([IO.Path]::GetFileNameWithoutExtension($Row.RelPath)),
               (Get-Date), $Tag,
               [IO.Path]::GetExtension($Row.RelPath)

        $dest = Join-Path $DestRoot ([IO.Path]::Combine(
                     [IO.Path]::GetDirectoryName($Row.RelPath), $alt))

        New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
        Copy-Item $Row.Full $dest
        Copy-Acl  $Row.Full $dest
    }
    #─────────────────────────────────────────────────────────────────

    Set-StrictMode -Version Latest
    $ErrorActionPreference = 'Stop'
    Start-Transcript (Join-Path $env:TEMP (
        "DevSync_{0:yyyyMMdd_HHmmss}.log" -f (Get-Date)))

    $tblA = @(Get-FileTable $SourceA)
    $tblB = @(Get-FileTable $SourceB)

    #── 1  only in A  →  B ───────────────────────────────────────────
    foreach ($f in (Compare-Object $tblA $tblB -Property RelPath -PassThru |
                    Where-Object SideIndicator -eq '<=')) {
        $dest = Join-Path $SourceB $f.RelPath
        New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
        if (-not (Test-Path $dest)) { Copy-Item $f.Full $dest }
        Copy-Acl  $f.Full $dest
    }

    #── 2  only in B  →  A ───────────────────────────────────────────
    foreach ($f in (Compare-Object $tblB $tblA -Property RelPath -PassThru |
                    Where-Object SideIndicator -eq '<=')) {
        $dest = Join-Path $SourceA $f.RelPath
        New-Item -ItemType Directory -Force -Path (Split-Path $dest) | Out-Null
        if (-not (Test-Path $dest)) { Copy-Item $f.Full $dest }
        Copy-Acl  $f.Full $dest
    }

    #── 3  collision handling (hash diff OR any hash missing) ───────
    $hashB = $tblB | Group-Object RelPath -AsHashTable -AsString

    foreach ($row in $tblA) {
        if ($hashB.ContainsKey($row.RelPath)) {
            # Select first matching row from B (there is normally only one)
            $rowB = ($hashB[$row.RelPath] | Select-Object -First 1)

            $hashMissing   = ($row.Hash -eq $null -or $rowB.Hash -eq $null)
            $hashDifferent = (-not $hashMissing) -and ($row.Hash -ne $rowB.Hash)

            if ($hashMissing -or $hashDifferent) {

                # Always copy A‑version into B
                Copy-Replica -DestRoot $SourceB -Row $row -Tag 'from-A'

                # Copy B‑version back into A when:
                #   • ‑ReplicateBoth supplied   OR
                #   • either side lacks a hash
                if ($ReplicateBoth -or $hashMissing) {
                    Copy-Replica -DestRoot $SourceA -Row $rowB -Tag 'from-B'
                }
            }
        }
    }

    Stop-Transcript
    Write-Verbose 'DevSync finished — see transcript for details.'
}

Export-ModuleMember -Function DevSync
