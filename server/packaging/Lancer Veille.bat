@echo off
rem Lance le serveur Veille. Laissez cette fenetre ouverte.
chcp 65001 >nul
title Veille
"%~dp0bin\veille_server.exe"
