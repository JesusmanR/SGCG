[CmdletBinding(SupportsShouldProcess = $true)]
param(
    [ValidateSet('patch', 'minor', 'major')]
    [string]$Bump = 'patch'
)

$ErrorActionPreference = 'Stop'
$projectRoot = Split-Path -Parent $PSScriptRoot
$pubspecPath = Join-Path $projectRoot 'app\pubspec.yaml'
$content = Get-Content -LiteralPath $pubspecPath -Raw
$match = [regex]::Match($content, '(?m)^version:\s*(\d+)\.(\d+)\.(\d+)\+(\d+)\s*$')
if (-not $match.Success) {
    throw 'La versión debe seguir el formato MAJOR.MINOR.PATCH+BUILD en app/pubspec.yaml.'
}

$major = [int]$match.Groups[1].Value
$minor = [int]$match.Groups[2].Value
$patchVersion = [int]$match.Groups[3].Value
$build = [int]$match.Groups[4].Value + 1

switch ($Bump) {
    'major' { $major++; $minor = 0; $patchVersion = 0 }
    'minor' { $minor++; $patchVersion = 0 }
    'patch' { $patchVersion++ }
}

$newVersion = "$major.$minor.$patchVersion+$build"
$updated = $content.Substring(0, $match.Index) + "version: $newVersion" + $content.Substring($match.Index + $match.Length)
if ($PSCmdlet.ShouldProcess($pubspecPath, "Actualizar versión a $newVersion")) {
    [System.IO.File]::WriteAllText($pubspecPath, $updated, [System.Text.UTF8Encoding]::new($false))
    Write-Output "Versión actualizada: $newVersion"
} else {
    Write-Output "Versión propuesta: $newVersion"
}
