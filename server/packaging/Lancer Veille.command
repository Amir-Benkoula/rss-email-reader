#!/bin/sh
# Lance le serveur Veille. Laissez cette fenêtre ouverte.
cd "$(dirname "$0")" || exit 1
# Retire la quarantaine posée sur les fichiers téléchargés, sans quoi macOS
# refuse de charger les bibliothèques du serveur.
xattr -dr com.apple.quarantine . 2>/dev/null
exec ./bin/veille_server
