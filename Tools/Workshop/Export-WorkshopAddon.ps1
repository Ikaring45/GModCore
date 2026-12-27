#Requires -Version 5.1
[CmdletBinding(DefaultParameterSetName = 'Local')]
param(
    [Parameter(Mandatory)][ValidatePattern('\A[1-9][0-9]{0,19}\z')][string]$WorkshopID,
    [Parameter(Mandatory)][ValidateNotNullOrEmpty()][string]$OutputDirectory,
    [Parameter(Mandatory, ParameterSetName = 'Local')][string]$WorkshopDirectory,
    [Parameter(Mandatory, ParameterSetName = 'Download')][switch]$Download,
    [Parameter(ParameterSetName = 'Download')][string]$SteamCmdPath
)

$ErrorActionPreference = 'Stop'
[UInt64]$numericID = 0
if (-not [UInt64]::TryParse($WorkshopID, [ref]$numericID)) { throw 'Invalid Workshop ID.' }
$outputRoot = $ExecutionContext.SessionState.Path.GetUnresolvedProviderPathFromPSPath($OutputDirectory)
$destination = [IO.Path]::Combine($outputRoot, "$WorkshopID.gma")
if (Test-Path -LiteralPath $destination) { throw "Refusing to overwrite $destination" }

if ($PSCmdlet.ParameterSetName -eq 'Download') {
    if (-not $Download) { throw 'Downloading requires -Download.' }
    if (-not $SteamCmdPath) {
        $SteamCmdPath = (Get-Command steamcmd.exe -CommandType Application | Select-Object -First 1).Source
    }
    $exe = Get-Item -LiteralPath $SteamCmdPath
    if ($exe.PSIsContainer -or $exe.Name -ne 'steamcmd.exe') { throw 'Specify the path to steamcmd.exe.' }
    Push-Location -LiteralPath $exe.DirectoryName
    try {
        & $exe.FullName '+login' 'anonymous' '+workshop_download_item' '4000' $WorkshopID 'validate' '+quit'
        if ($LASTEXITCODE -ne 0) { throw "SteamCMD exited with code $LASTEXITCODE." }
    } finally { Pop-Location }
    $WorkshopDirectory = Join-Path $exe.DirectoryName 'steamapps\workshop\content\4000'
}

$folder = Join-Path $WorkshopDirectory $WorkshopID
if (-not (Test-Path -LiteralPath $folder -PathType Container)) {
    throw "Workshop item unavailable in $folder. Some items require an existing Steam subscription."
}
$candidates = @(foreach ($file in Get-ChildItem -LiteralPath $folder -File) {
    if ($file.Length -lt 18 -or ($file.Attributes -band [IO.FileAttributes]::ReparsePoint)) { continue }
    $stream = $file.OpenRead()
    try {
        $head = New-Object byte[] 13
        if ($stream.Read($head, 0, 13) -ne 13) { continue }
        $magic = [Text.Encoding]::ASCII.GetString($head, 0, 4)
        if ($magic -eq 'GMAD' -and $head[4] -eq 3 -and $file.Length -ge 33) {
            [pscustomobject]@{ Path = $file.FullName; Format = 'GMAD v3' }
        } elseif ($head[0] -eq 0x5d -and $head[1] -eq 0 -and $head[2] -eq 0 -and
                  [BitConverter]::ToUInt32($head, 1) -ge 65536) {
            # Workshop files commonly use an LZMA-alone stream with no GMAD magic at offset 0.
            [pscustomobject]@{ Path = $file.FullName; Format = 'LZMA candidate (compressed, unverified)' }
        }
    } finally { $stream.Dispose() }
})
if ($candidates.Count -ne 1) {
    throw "Expected one GMAD or LZMA archive in $folder. Found $($candidates.Count)."
}
$item = $candidates[0]
[void][IO.Directory]::CreateDirectory($outputRoot)
[IO.File]::Copy($item.Path, $destination, $false)
if ($item.Format -ne 'GMAD v3') { Write-Warning 'The archive remains compressed. Its unpacked contents have not been verified.' }
$hash = [Security.Cryptography.SHA256]::Create()
$stream = [IO.File]::OpenRead($destination)
try { $digest = [BitConverter]::ToString($hash.ComputeHash($stream)).Replace('-', '') }
finally { $stream.Dispose(); $hash.Dispose() }
[pscustomobject]@{
    WorkshopID = $WorkshopID
    Format = $item.Format
    Path = $destination
    SHA256 = $digest
}
