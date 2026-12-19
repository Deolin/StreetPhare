@echo off
rem Construction du graphe OTP (OSM + GTFS TEC/SNCB) sous Windows, sans Docker.
rem Prérequis : Java >= 25 et otp-shaded-2.10.0.jar dans server\otp\.
rem Usage : build-graph.bat   (sortie : server\otp\data\graph.obj)
setlocal
set "JAVA_EXE=%JAVA_HOME%\bin\java.exe"
if not exist "%JAVA_EXE%" set "JAVA_EXE=C:\Java\jdk-25.0.5.1+2\bin\java.exe"
if not exist "%JAVA_EXE%" (
  echo [ERREUR] Java 25+ introuvable. Definir JAVA_HOME ou installer Temurin 25.
  exit /b 1
)
cd /d "%~dp0data" || exit /b 1
"%JAVA_EXE%" -Xmx8g -jar "..\otp-shaded-2.10.0.jar" --build --save .
