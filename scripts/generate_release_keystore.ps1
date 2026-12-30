# scripts/generate_release_keystore.ps1
#
# Génère une clé de signature release STABLE pour StreetPhare (Android).
#
# Pourquoi : Android n'accepte de mettre à jour une application (sans
# désinstallation) que si le nouvel APK est signé avec le MÊME certificat que
# la version installée. Sans clé stable, chaque build (local ou runner CI)
# utilise un keystore de debug différent → INSTALL_FAILED_UPDATE_INCOMPATIBLE
# (« conflit avec une application existante ») → l'utilisateur doit désinstaller
# et perd ses configurations.
#
# Le script :
#   1. génère `android/app/streetphare-release.jks` (RSA 2048, 10000 jours) ;
#   2. écrit `android/key.properties` (utilisé automatiquement par Gradle) ;
#   3. affiche les valeurs à copier dans les secrets GitHub Actions.
#
# Les deux fichiers sont ignorés par git (android/.gitignore).
# ⚠️  SAUVEGARDEZ-LES : sans cette clé, plus aucune mise à jour « en place »
#     n'est possible pour les utilisateurs existants.
#
# Usage :
#   powershell -ExecutionPolicy Bypass -File scripts/generate_release_keystore.ps1
#   powershell -ExecutionPolicy Bypass -File scripts/generate_release_keystore.ps1 -Alias streetphare -Force

param(
    [string]$Alias = 'streetphare',
    [string]$Dname = 'CN=StreetPhare, OU=Mobile, O=StreetPhare, L=Fleurus, C=BE',
    [int]$ValidityDays = 10000,
    [string]$OutJks = '',
    [switch]$Force
)

$ErrorActionPreference = 'Stop'

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$projectRoot = Resolve-Path (Join-Path $scriptDir '..')
$androidDir = Join-Path $projectRoot 'android'
if ([string]::IsNullOrWhiteSpace($OutJks)) {
    $OutJks = Join-Path $androidDir 'app\streetphare-release.jks'
}
$keyProps = Join-Path $androidDir 'key.properties'

if ((Test-Path $OutJks) -or (Test-Path $keyProps)) {
    if (-not $Force) {
        Write-Error "Un keystore ($OutJks) ou android/key.properties existe déjà. Utilisez -Force pour régénérer (⚠️ casse la continuité des mises à jour)."
        exit 1
    }
}

# ── Localisation de keytool ─────────────────────────────────────────────────
$candidates = @()
if ($env:JAVA_HOME) { $candidates += (Join-Path $env:JAVA_HOME 'bin\keytool.exe') }
$cmd = Get-Command keytool -ErrorAction SilentlyContinue
if ($cmd) { $candidates += $cmd.Source }
$candidates += @(
    'C:\Program Files\Android\Android Studio1\jbr\bin\keytool.exe',
    'C:\Program Files\Android\Android Studio\jbr\bin\keytool.exe',
    'C:\Java\jdk-25.0.5.1+2\bin\keytool.exe'
)
$keytool = $candidates | Where-Object { $_ -and (Test-Path $_) } | Select-Object -First 1
if (-not $keytool) {
    Write-Error "keytool introuvable. Installez un JDK ou définissez JAVA_HOME."
    exit 1
}

# ── Mot de passe aléatoire (jamais affiché) ─────────────────────────────────
$seed = New-Object byte[] 18
$rng = [System.Security.Cryptography.RandomNumberGenerator]::Create()
$rng.GetBytes($seed)
$rng.Dispose()
$password = ([Convert]::ToBase64String($seed) -replace '\+', 'A' -replace '/', 'B' -replace '=', '')

New-Item -ItemType Directory -Force -Path (Split-Path $OutJks) | Out-Null
if (Test-Path $OutJks) { Remove-Item -LiteralPath $OutJks -Force }

Write-Host "Génération du keystore : $OutJks"
# `keytool -v` écrit sa progression sur stderr : sous Windows PowerShell 5.1,
# avec ErrorActionPreference='Stop', cela déclencherait une NativeCommandError.
# On capture la sortie (stderr inclus) et on se base sur le code de retour.
$prevEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$keytoolOutput = & $keytool -genkeypair -v `
    -keystore $OutJks `
    -alias $Alias `
    -keyalg RSA -keysize 2048 `
    -validity $ValidityDays `
    -storepass $password -keypass $password `
    -dname $Dname `
    -storetype PKCS12 2>&1
$keytoolExit = $LASTEXITCODE
$ErrorActionPreference = $prevEap
$keytoolOutput | ForEach-Object { "   $_" }
if ($keytoolExit -ne 0) {
    Write-Error "Échec de keytool ($keytoolExit)."
    exit 1
}

# ── Configuration Gradle (android/key.properties, non versionnée) ───────────
$storeFileRel = 'app/streetphare-release.jks'
$propsContent = @"
storeFile=$storeFileRel
storePassword=$password
keyAlias=$Alias
keyPassword=$password
"@
[IO.File]::WriteAllText($keyProps, $propsContent, [Text.UTF8Encoding]::new($false))

# ── Empreinte SHA-256 du certificat ─────────────────────────────────────────
# C'est l'identité de la clé de release : elle doit être reportée dans
# `.github/workflows/verify-signing.yml` (variable STREETPHARE_CERT_SHA256) pour
# que le workflow de contrôle valide les secrets GitHub.
$prevEap = $ErrorActionPreference
$ErrorActionPreference = 'Continue'
$listOutput = (& $keytool -list -v -keystore $OutJks -storepass $password -alias $Alias 2>&1) -join "`n"
$ErrorActionPreference = $prevEap
$fpMatch = [regex]::Match($listOutput, 'SHA256:\s*([0-9A-Fa-f:]+)')
$fingerprint = if ($fpMatch.Success) { ($fpMatch.Groups[1].Value -replace ':', '').ToUpperInvariant() } else { '(illisible)' }

Write-Host ''
Write-Host '✅ Clé de signature release générée.'
Write-Host "   Keystore : $OutJks"
Write-Host "   Config   : $keyProps (ignoré par git)"
Write-Host "   Empreinte SHA-256 du certificat : $fingerprint"
Write-Host '   ↳ à reporter dans .github/workflows/verify-signing.yml'
Write-Host '     (variable STREETPHARE_CERT_SHA256, et docs/SIGNING.md)'
Write-Host ''
Write-Host '⚠️  SAUVEGARDEZ ces 2 fichiers en lieu sûr (hors dépôt) : sans cette clé,'
Write-Host '    plus aucune mise à jour « en place » n''est possible (il faudrait'
Write-Host '    désinstaller chez tous les utilisateurs).'
Write-Host ''
Write-Host 'Secrets GitHub à ajouter (Settings → Secrets and variables → Actions) :'
Write-Host '  STREETPHARE_KEYSTORE_BASE64   :'
Write-Host "      [Convert]::ToBase64String([IO.File]::ReadAllBytes('$OutJks')) | Set-Clipboard"
Write-Host '  STREETPHARE_KEYSTORE_PASSWORD :'
Write-Host '      (Select-String -Path android\key.properties -Pattern "^storePassword=").Line.Substring(14) | Set-Clipboard'
Write-Host "  STREETPHARE_KEY_ALIAS         : $Alias"
Write-Host '  STREETPHARE_KEY_PASSWORD      :'
Write-Host '      (Select-String -Path android\key.properties -Pattern "^keyPassword=").Line.Substring(12) | Set-Clipboard'
