@echo off
rem MCS-NOMAD set-up: opens the set-up menu as administrator
powershell.exe -NoProfile -ExecutionPolicy Bypass -Command "Start-Process powershell.exe -Verb RunAs -ArgumentList '-NoProfile','-ExecutionPolicy','Bypass','-NoExit','-File','\"%~dp0Setup-MCSNomad.ps1\"'"
