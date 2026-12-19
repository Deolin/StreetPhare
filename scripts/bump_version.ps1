# scripts/bump_version.ps1
#
# Versionnement LOCAL de StreetPhare.
#
# Ce script incrémente la version dans `pubspec.yaml` SANS déclencher de
# release GitHub. C'est le pendant local du workflow GitHub
# (`scripts/set_version.sh` + `.github/workflows/release.yml`) : il garantit
# que l'exécutable compilé localement embarque une version supérieure à la
# dernière release GitHub, ce qui évite le faux message « mise à jour
# disponible » alors que la version compilée ici est la plus récente.
#
# Usage :
#   powershell -ExecutionPolicy Bypass -File scripts/bump_version.ps1 -Bump patch
#   powershell -ExecutionPolicy Bypass -File scripts/bump_version.ps1 -Version 0.5.2-alpha
#   powershell -ExecutionPolicy Bypass -File scripts/bump_version.ps1 -Bump minor -Tag
#   powershell -ExecutionPolicy Bypass -File scripts/bump_version.ps1 -Bump patch -Commit -Push
#
# Options :
#   -Bump patch|minor|major   Incrémente la composante (défaut : patch).
#   -Version "X.Y.Z[-pre]"    Force une version exacte.
#   -Prerelease "alpha"       Suffixe pré-release optionnel (ex: alpha, beta.1).
#   -Message "..."            Message de commit (utilisé avec -Commit).
#   -Commit                   Crée un commit local (pubspec.yaml).
#   -Tag                      Crée un tag local `vX.Y.Z[-pre]`.
#   -Push                     Pousse commit + tag sur origin (déclenche la release).
#   -DryRun                   Affiche les actions sans rien modifier.

param(
    [ValidateSet('patch', 'minor', 'major')]
    [string]$Bump = 'patch',

    [string]$Version = '',

    [string]$Prerelease = '',

    [string]$Message = '',

    [switch]$Commit,

    [switch]$Tag,

    [switch]$Push,

    [switch]$DryRun
)

$ErrorActionPreference = 'Stop'

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$projectRoot = Resolve-Path (Join-Path $scriptDir '..')
$pubspec = Join-Path $projectRoot 'pubspec.yaml'

if (-not (Test-Path $pubspec)) {
    Write-Error "pubspec.yaml introuvable : $pubspec"
    exit 1
}

$content = Get-Content $pubspec -Raw

$match = [regex]::Match($content, '(?m)^version:\s*(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?\+(\d+)')
if (-not $match.Success) {
    Write-Error "Impossible de lire la version dans pubspec.yaml (attendu : version: X.Y.Z[-prerelease]+BUILD)."
    exit 1
}

$curMajor = [int]$match.Groups[1].Value
$curMinor = [int]$match.Groups[2].Value
$curPatch = [int]$match.Groups[3].Value
$curPrerelease = if ($match.Groups[4].Success) { $match.Groups[4].Value } else { '' }
$curBuild = [int]$match.Groups[5].Value

$newMajor = $curMajor
$newMinor = $curMinor
$newPatch = $curPatch
$newPrerelease = $curPrerelease

if ($Version -ne '') {
    $normalized = $Version.Trim() -replace '^[vV]+', ''
    $vm = [regex]::Match($normalized, '^(\d+)\.(\d+)\.(\d+)(?:-([0-9A-Za-z.-]+))?$')
    if (-not $vm.Success) {
        Write-Error "Le paramètre -Version doit être au format X.Y.Z[-prerelease]."
        exit 1
    }
    $newMajor = [int]$vm.Groups[1].Value
    $newMinor = [int]$vm.Groups[2].Value
    $newPatch = [int]$vm.Groups[3].Value
    $newPrerelease = if ($vm.Groups[4].Success) { $vm.Groups[4].Value } else { '' }
}
else {
    switch ($Bump) {
        'major' { $newMajor++; $newMinor = 0; $newPatch = 0 }
        'minor' { $newMinor++; $newPatch = 0 }
        'patch' { $newPatch++ }
    }
}

if ($PSBoundParameters.ContainsKey('Prerelease')) {
    $newPrerelease = $Prerelease
}

if ($newPrerelease -ne '' -and $newPrerelease -notmatch '^[0-9A-Za-z][0-9A-Za-z.-]*$') {
    Write-Error "Le suffixe pré-release '$newPrerelease' est invalide."
    exit 1
}

$newBuild = $curBuild + 1
$newVersionBase = "$newMajor.$newMinor.$newPatch"
$newVersion = if ($newPrerelease -ne '') { "$newVersionBase-$newPrerelease" } else { $newVersionBase }
$newVersionLine = "version: $newVersion+$newBuild"
$gitTag = "v$newVersion"

$commitMessage = if ($Message -ne '') { $Message } else { "chore: version $newVersion" }

$curDisplay = if ($curPrerelease -ne '') { "$curMajor.$curMinor.$curPatch-$curPrerelease" } else { "$curMajor.$curMinor.$curPatch" }

Write-Host ''
Write-Host '═══ Versionnement local StreetPhare ═══' -ForegroundColor Cyan
Write-Host "  Version actuelle : ${curDisplay}+$curBuild"
Write-Host "  Nouvelle version : $newVersion+$newBuild"
Write-Host "  Tag               : $gitTag"
if ($Commit) { Write-Host "  Commit            : $commitMessage" }
Write-Host ''

if ($DryRun) {
    Write-Host '[DryRun] Aucune modification effectuée.' -ForegroundColor Yellow
    exit 0
}

Push-Location $projectRoot
try {
    $content = [regex]::Replace(
        $content,
        '(?m)^version:\s*\d+\.\d+\.\d+(?:-[0-9A-Za-z.-]+)?\+\d+',
        $newVersionLine
    )
    [System.IO.File]::WriteAllText($pubspec, $content)
    Write-Host "[1/3] pubspec.yaml -> $newVersionLine" -ForegroundColor Green

    if ($Commit -or $Tag -or $Push) {
        git add pubspec.yaml
        if ($LASTEXITCODE -ne 0) {
            throw "Échec du git add."
        }

        if ($Commit) {
            git commit -m "$commitMessage"
            if ($LASTEXITCODE -ne 0) {
                throw "Échec du commit git."
            }
            Write-Host '[2/3] Commit local créé.' -ForegroundColor Green
        }

        if ($Tag) {
            git tag "$gitTag"
            if ($LASTEXITCODE -ne 0) {
                throw "Échec de la création du tag $gitTag."
            }
            Write-Host "[3/3] Tag $gitTag créé localement." -ForegroundColor Green
        }
        elseif ($Commit) {
            Write-Host '[3/3] Aucun tag créé.' -ForegroundColor DarkGray
        }

        if ($Push) {
            git push
            if ($LASTEXITCODE -ne 0) {
                throw "Échec du git push."
            }
            if ($Tag) {
                git push origin "$gitTag"
                if ($LASTEXITCODE -ne 0) {
                    throw "Échec du git push du tag $gitTag."
                }
            }
            Write-Host '[push] Commit + tag poussés sur origin.' -ForegroundColor Green
        }
    }
}
finally {
    Pop-Location
}

Write-Host ''
Write-Host '✅ Version locale mise à jour. Recompilez (flutter build/run) pour'
Write-Host '   embarquer la nouvelle version et ne plus voir de fausse alerte.'
if (-not $Push) {
    Write-Host ''
    Write-Host 'ℹ️  Pour publier une release GitHub plus tard, poussez un tag vX.Y.Z :'
    Write-Host '   powershell -ExecutionPolicy Bypass -File scripts/release.ps1 -Version "' + $newVersion + '"'
    Write-Host '   (ou ajoutez simplement -Tag -Push à cette commande).'
}