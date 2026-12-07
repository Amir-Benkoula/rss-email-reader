#!/bin/sh
# Lance le serveur Veille. Laissez ce terminal ouvert.
cd "$(dirname "$0")" || exit 1
exec ./bin/veille_server
