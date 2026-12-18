param(
    [string]$BundleRoot=(Join-Path $PSScriptRoot '../resources/cortex'),
    [string]$Destination
)
$ErrorActionPreference='Stop'
$bundle=(Resolve-Path -LiteralPath $BundleRoot).Path
# Resolve expected payloads from this checkout, never from a supplied offline folder.
$catalogPath=(Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../resources/cortex/catalog.json')).Path
$catalog=Get-Content -Raw -LiteralPath $catalogPath | ConvertFrom-Json
$samPath=(Resolve-Path -LiteralPath (Join-Path $PSScriptRoot '../modules/spatial_intelligence/models/sam3-pack-manifest.json')).Path
$artifacts=@($catalog.mobile_sam.encoder,$catalog.mobile_sam.decoder,$catalog.mobile_sam.windows_runtime,$catalog.qwen.model)+@($catalog.qwen.runtime_files)
$artifacts += @($catalog.mobile_sam.windows_runtime.dependencies)
$artifacts += @($catalog.delivery_files)
$sam=Get-Content -Raw -LiteralPath $samPath | ConvertFrom-Json
foreach($member in $sam.members) {
    $artifacts += [pscustomobject]@{path=($catalog.sam3.directory+'/'+$member.path);bytes=$member.bytes;sha256=$member.sha256}
}
if($catalog.qwen.runtime_files.Count -eq 0) { throw 'The pinned Qwen CPU runtime is missing from the catalog.' }
$total=[long]0
function Get-CortexHash([string]$Path) {
    $stream=[IO.File]::OpenRead($Path)
    $hash=[Security.Cryptography.SHA256]::Create()
    try { return ([BitConverter]::ToString($hash.ComputeHash($stream))).Replace('-','').ToLowerInvariant() }
    finally { $hash.Dispose(); $stream.Dispose() }
}
$artifacts += @(
    [pscustomobject]@{path='catalog.json';bytes=(Get-Item $catalogPath).Length;sha256=(Get-CortexHash $catalogPath)}
    [pscustomobject]@{path=$catalog.sam3.manifest;bytes=(Get-Item $samPath).Length;sha256=(Get-CortexHash $samPath)}
)
function Test-CortexMember([string]$Directory, $Artifact) {
    $path=$Directory
    foreach($part in $Artifact.path.Split('/')) {
        if($part -in @('', '.', '..') -or $part.Contains(':') -or $part.Contains('\')) { throw 'Invalid Cortex path.' }
        $path=Join-Path $path $part
        $node=Get-Item -LiteralPath $path -Force
        if($node.Attributes -band [IO.FileAttributes]::ReparsePoint) { throw ('Unexpected link in '+$Artifact.path) }
    }
    if($node.PSIsContainer -or $node.Length -ne $Artifact.bytes -or (Get-CortexHash $path) -ne $Artifact.sha256) {
        throw ('Cortex integrity failure: '+$Artifact.path)
    }
}
$known=@{}
foreach($artifact in $artifacts) {
    if($known.ContainsKey($artifact.path)) { throw ('Duplicate member: '+$artifact.path) }
    $known[$artifact.path]=$true
    Test-CortexMember $bundle $artifact
    $total += $artifact.bytes
}
if ($Destination) {
    $output=[IO.Path]::GetFullPath($Destination)
    if(Test-Path -LiteralPath $output) { throw 'Choose a new directory for the portable Cortex pack.' }
    $parent=Split-Path -Parent $output
    [IO.Directory]::CreateDirectory($parent) | Out-Null
    $stage=Join-Path $parent ('.cortex-staging-'+[guid]::NewGuid().ToString('N'))
    [IO.Directory]::CreateDirectory($stage) | Out-Null
    foreach($artifact in $artifacts) {
        $path=Join-Path $stage $artifact.path
        [IO.Directory]::CreateDirectory((Split-Path -Parent $path)) | Out-Null
        [IO.File]::Copy((Join-Path $bundle $artifact.path),$path,$false)
        Test-CortexMember $stage $artifact
    }
    foreach($directory in @('models','runtimes')) {
        [IO.File]::WriteAllText((Join-Path (Join-Path $stage $directory) '.gdignore'),'')
    }
    [IO.Directory]::Move($stage,$output)
}
Write-Output ('Verified {0} pinned files including models, runtimes and notices; {1:N2} GiB. No inference started.' -f $artifacts.Count,($total/1GB))
