# scripts/fix_vscode_java_gradle.ps1
#
# Répare l'état persistant de l'extension VS Code « Language Support for Java »
# (redhat.java / JDT LS) quand elle affiche, sur la 1re ligne de
# `android/build.gradle.kts` :
#
#   [Java Error] Could not run phased build action using connection to Gradle
#   distribution 'https://services.gradle.org/distributions/gradle-9.5.0-bin.zip'.
#   The specified initialization script 'C:\Users\<user>\AppData\Roaming\Code\
#   User\globalStorage\redhat.java\<ancienne version>\config_win\
#   org.eclipse.osgi\<n>\0\.cp\gradle\init\init.gradle' does not exist.
#
# ── Cause ───────────────────────────────────────────────────────────────────
# JDT LS persiste, dans les préférences Buildship du projet Eclipse `android`
# (workspaceStorage\<id>\redhat.java\jdt_ws\.metadata\.plugins\
#  org.eclipse.core.resources\.projects\android\.settings\
#  org.eclipse.buildship.core.prefs), les chemins ABSOLUS des scripts d'init :
#
#   arguments=--init-script C\:\\...\\redhat.java\\<version>\\config_win\\...
#
# Ces scripts vivent dans un dossier VERSIONNÉ par la version de l'extension
# (`globalStorage\redhat.java\<version>`) que VS Code supprime à chaque mise à
# jour de redhat.java. Les chemins persistés deviennent alors invalides et
# CHAQUE synchronisation Gradle échoue (l'erreur n'a donc rien à voir avec le
# contenu de `android/build.gradle.kts`, ni avec Gradle/AGP/Flutter).
#
# ── Correctif ───────────────────────────────────────────────────────────────
# Le script réécrit ces chemins vers le dossier de la version installée.
# ⚠️ À lancer VS CODE FERMÉ : tant que le language server tourne, il réécrit
#    ces préférences avec ses arguments en mémoire (chemins obsolètes).
#
# Équivalent graphique (sans script, VS Code ouvert) : Ctrl+Shift+P →
#   « Java: Clean Java Language Server Workspace » → « Restart and delete »
# (supprime workspaceStorage\<id>\redhat.java puis réimporte le projet).
#
# Usage :
#   powershell -ExecutionPolicy Bypass -File scripts/fix_vscode_java_gradle.ps1
#   powershell -ExecutionPolicy Bypass -File scripts/fix_vscode_java_gradle.ps1 -Check   # simulation

param(
    [string]$UserDataDir = '',
    [string]$ExtensionsDir = '',
    [switch]$Check
)

$ErrorActionPreference = 'Stop'

$scriptDir = Split-Path -Parent $MyInvocation.MyCommand.Path
$projectRoot = (Resolve-Path (Join-Path $scriptDir '..')).Path.TrimEnd('\')

if ([string]::IsNullOrWhiteSpace($UserDataDir)) {
    $UserDataDir = Join-Path $env:APPDATA 'Code'
}
if ([string]::IsNullOrWhiteSpace($ExtensionsDir)) {
    $ExtensionsDir = Join-Path $env:USERPROFILE '.vscode\extensions'
}

# ── 1. Version installée de l'extension Java ────────────────────────────────
$extension = Get-ChildItem -LiteralPath $ExtensionsDir -Directory -Filter 'redhat.java-*' -ErrorAction SilentlyContinue |
    Sort-Object -Property @{
        Expression = { try { [version]($_.Name -replace '^redhat\.java-([0-9\.]+).*$', '$1') } catch { [version]'0.0.0' } }
    }, LastWriteTime -Descending |
    Select-Object -First 1

if (-not $extension) {
    Write-Error "Extension redhat.java introuvable dans '$ExtensionsDir'. Ouvrez VS Code au moins une fois avec l'extension « Language Support for Java » installée."
    exit 1
}

$extensionVersion = $extension.Name -replace '^redhat\.java-([0-9\.]+).*$', '$1'
$globalStorage = Join-Path $UserDataDir "User\globalStorage\redhat.java\$extensionVersion"

# ── 2. Dossier COURANT des scripts d'init (extrait par les bundles OSGi) ────
$initScript = Get-ChildItem -LiteralPath $globalStorage -Recurse -File -Filter 'init.gradle' -ErrorAction SilentlyContinue |
    Where-Object { $_.FullName -match '\\config_win\\org\.eclipse\.osgi\\\d+\\0\\\.cp\\gradle\\init\\init\.gradle$' } |
    Select-Object -First 1

if (-not $initScript) {
    Write-Error "Scripts d'init de JDT LS introuvables sous '$globalStorage'. Lancez VS Code une fois (projet ouvert) pour que l'extension les extraie, fermez-le, puis relancez ce script."
    exit 1
}

# Chemin relatif à `globalStorage\redhat.java` : <version>\config_win\org.eclipse.osgi\<n>\0
$initScriptPath = $initScript.FullName
$marker = 'globalStorage\redhat.java\'
$relativeDir = $initScriptPath.Substring($initScriptPath.IndexOf($marker) + $marker.Length)
$relativeDir = $relativeDir.Substring(0, $relativeDir.IndexOf('\.cp\gradle\init\init.gradle'))
# Forme échappée telle qu'écrite dans un fichier .properties Java (\\ et \:)
$escapedRelativeDir = ($relativeDir -replace '\\', '\\')

Write-Host "Extension Java     : redhat.java $extensionVersion"
Write-Host "Scripts d'init     : $relativeDir"

# ── 3. Workspaces VS Code correspondant à CE projet ────────────────────────
$workspaceStorageRoot = Join-Path $UserDataDir 'User\workspaceStorage'
$prefsFiles = @()

Get-ChildItem -LiteralPath $workspaceStorageRoot -Directory -ErrorAction SilentlyContinue | ForEach-Object {
    $workspaceJson = Join-Path $_.FullName 'workspace.json'
    if (-not (Test-Path -LiteralPath $workspaceJson)) { return }

    $raw = Get-Content -LiteralPath $workspaceJson -Raw
    $uris = @()
    try {
        $parsed = $raw | ConvertFrom-Json
        if ($parsed.folder) { $uris += [string]$parsed.folder }
        if ($parsed.workspace) {
            $parsed.workspace.folders | ForEach-Object { $uris += [string]$_.uri }
        }
    } catch {
        return
    }

    $matchesProject = $false
    foreach ($uri in $uris) {
        try {
            # VS Code encode le ':' du lecteur (file:///e%3A/projets/...) → décoder avant Uri.
            $decoded = [Uri]::UnescapeDataString($uri)
            $local = ([Uri]$decoded).LocalPath.TrimEnd('\')
            # Filet de sécurité : certains Uri rendent « /E:/... » au lieu de « E:\... ».
            $local = $local -replace '^/(?=[A-Za-z]:)', ''
            if ($local -ieq $projectRoot) { $matchesProject = $true }
        } catch { }
    }
    if (-not $matchesProject) { return }

    $eclipseProjects = Join-Path $_.FullName 'redhat.java\jdt_ws\.metadata\.plugins\org.eclipse.core.resources\.projects'
    if (-not (Test-Path -LiteralPath $eclipseProjects)) { return }

    Get-ChildItem -LiteralPath $eclipseProjects -Directory -ErrorAction SilentlyContinue | ForEach-Object {
        $prefs = Join-Path $_.FullName '.settings\org.eclipse.buildship.core.prefs'
        if (Test-Path -LiteralPath $prefs) { $prefsFiles += $prefs }
    }
}

if ($prefsFiles.Count -eq 0) {
    Write-Host "Aucune préférence Buildship trouvée pour '$projectRoot' (workspaceStorage)."
    Write-Host "→ Ouvrez le projet dans VS Code : l'extension Java recrée un état propre à sa version actuelle."
    exit 0
}

# ── 4. Réécriture des chemins `--init-script` obsolètes ─────────────────────
# Dans le .properties, un chemin ressemble à :
#   redhat.java\\1.58.0\\config_win\\org.eclipse.osgi\\57\\0
# On cible toute combinaison version / numéro de bundle OSGi.
$stalePattern = 'redhat\.java\\\\[^\\\\]+\\\\config_win\\\\org\.eclipse\.osgi\\\\\d+\\\\0'
$replacement = 'redhat.java\\' + $escapedRelativeDir
$currentTokenPrefix = 'redhat.java\\'

$fixedCount = 0
foreach ($prefsFile in $prefsFiles) {
    $text = [IO.File]::ReadAllText($prefsFile)
    # Ne retient que les chemins qui NE pointent PAS vers la version installée
    # (le motif reconnaît aussi le chemin courant : on compare le segment relatif).
    $staleMatches = @([regex]::Matches($text, $stalePattern) | Where-Object {
        (($_.Value.Substring($currentTokenPrefix.Length)) -replace '\\\\', '\') -ine $relativeDir
    })
    if ($staleMatches.Count -eq 0) {
        Write-Host "OK   $prefsFile (à jour)"
        continue
    }
    $occurrences = $staleMatches.Count

    $newText = [regex]::Replace($text, $stalePattern, $replacement)

    # Vérifie que TOUS les scripts référencés existent désormais
    $missing = @()
    foreach ($line in ($newText -split "`n")) {
        if (-not $line.StartsWith('arguments=')) { continue }
        $tokens = $line.Substring('arguments='.Length).Trim() -split ' '
        for ($i = 0; $i -lt $tokens.Count - 1; $i++) {
            if ($tokens[$i] -ne '--init-script') { continue }
            $path = $tokens[$i + 1] -replace '\\\\', '\' -replace '\\:', ':'
            if (-not (Test-Path -LiteralPath $path)) { $missing += $path }
        }
    }
    if ($missing.Count -gt 0) {
        Write-Warning "Chemins encore introuvables après correction dans $prefsFile :"
        $missing | ForEach-Object { Write-Warning "  - $_" }
        continue
    }

    if ($Check) {
        Write-Host "TODO $prefsFile ($occurrences chemin(s) obsolète(s) à réécrire)"
    } else {
        [IO.File]::WriteAllText($prefsFile, $newText)
        Write-Host "FIX  $prefsFile ($occurrences chemin(s) réécrit(s))"
    }
    $fixedCount++
}

Write-Host ''
if ($Check) {
    Write-Host "Simulation terminée : $fixedCount fichier(s) à corriger."
} elseif ($fixedCount -gt 0) {
    Write-Host "Réparation effectuée. Rechargez la fenêtre VS Code :"
    Write-Host "  Ctrl+Shift+P → « Developer: Reload Window »"
} else {
    Write-Host "Rien à réparer : les chemins persistés pointent déjà vers la version installée."
    Write-Host "Si l'erreur persiste : Ctrl+Shift+P → « Java: Clean Java Language Server Workspace »."
}
exit 0
