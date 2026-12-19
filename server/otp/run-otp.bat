@echo off
rem Démarre le serveur OTP (graphe pré-construit) sur 0.0.0.0:8080.
rem Prérequis : avoir lancé build-graph.bat (data\graph.obj existe).
rem Caddy proxifie https://streetphare.ddns.net/otp -> 127.0.0.1:8080.
setlocal
set "JAVA_EXE=%JAVA_HOME%\bin\java.exe"
if not exist "%JAVA_EXE%" set "JAVA_EXE=C:\Java\jdk-25.0.5.1+2\bin\java.exe"
if not exist "%JAVA_EXE%" (
  echo [ERREUR] Java 25+ introuvable. Definir JAVA_HOME ou installer Temurin 25.
  exit /b 1
)
cd /d "%~dp0data" || exit /b 1
rem Ne rien faire si un serveur OTP écoute déjà sur le port 8080.
netstat -an | findstr /R /C:":8080 .*LISTENING" >nul && (
  echo [INFO] OTP ecoute deja sur le port 8080.
  exit /b 0
)
if not exist "graph.obj" (
  echo [ERREUR] graph.obj absent : lancer d'abord build-graph.bat.
  exit /b 1
)
"%JAVA_EXE%" -Xmx8g -jar "..\otp-shaded-2.10.0.jar" --load .
