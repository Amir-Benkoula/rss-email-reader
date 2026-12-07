# Veille

Lecteur personnel de **flux RSS** et de **newsletters Outlook**, en application
Flutter pour le **web** et **Android**.

```
┌──────────────────────┐        ┌──────────────────────────────┐
│  App Flutter         │  HTTP  │  Serveur Dart (server/)      │──► sites (RSS / Atom)
│  web + Android       │◄──────►│  API + SQLite                │
│  (app/)              │  JSON  │  rafraîchit toutes les 20 min│──► Microsoft Graph (Outlook)
└──────────────────────┘        └──────────────────────────────┘
```

Le serveur est indispensable :

- un navigateur ne peut pas lire directement la plupart des flux RSS (CORS) ;
- il garde la connexion Outlook et récupère les nouveautés même quand l'app est
  fermée ;
- l'état lu / non lu et les favoris sont communs au web et au téléphone.

## Ce que fait la première version

- **Flux RSS** : RSS 2.0, RSS 1.0 et Atom (y compris les chaînes YouTube).
  Import OPML : les dossiers deviennent des catégories. Export OPML via
  `GET /api/opml`. On peut aussi ajouter un flux à la main, avec l'adresse du
  flux ou simplement celle du site (le flux est détecté automatiquement).
- **Newsletters** : le serveur lit un dossier Outlook (par défaut
  `Newsletters`) et crée une source par expéditeur. Les pixels de suivi et les
  scripts sont retirés.
- **Lecture** : lu / non lu, favoris, « tout marquer comme lu », filtres par
  source, catégorie ou type.
- **Affichage** :
  - écran large : trois colonnes (sources, liste, article) ;
  - tablette : deux colonnes ;
  - téléphone : une colonne, l'article s'ouvre en plein écran.
- **Raccourcis clavier** (web) : `j` / `k` article suivant / précédent, `s`
  favori, `m` lu / non lu, `r` rafraîchir.
- **Premier import** : les articles de plus de 7 jours arrivent déjà marqués
  comme lus, pour ne pas crouler sous l'historique.

## Essayer sans rien installer

À chaque push, GitHub Actions ([`.github/workflows/build.yml`](.github/workflows/build.yml))
lance les tests, puis construit :

- `veille-android.apk`, l'app Android ;
- `veille-serveur-windows.zip`, `veille-serveur-macos.zip` et
  `veille-serveur-linux.zip` : le serveur avec l'app web, prêt à lancer d'un
  double-clic.

Ces fichiers sont déposés dans un **brouillon de release « Build de test »**
(onglet *Releases* du dépôt), visible seulement des personnes qui ont accès en
écriture au dépôt. Chaque build remplace le précédent.

1. Sur l'ordinateur : extrayez le zip du serveur et suivez son `LISEZMOI.txt`.
   Au premier lancement, le serveur demande un mot de passe puis affiche son
   adresse sur le réseau local, par exemple `http://192.168.1.20:8080`.
2. Sur le téléphone, connecté au même Wi-Fi : installez l'APK (autorisez
   l'installation depuis le navigateur ou le gestionnaire de fichiers), puis
   saisissez cette adresse et le mot de passe.

L'ordinateur doit rester allumé, le serveur lancé, pendant que vous utilisez
l'app.

## Démarrer en local

Prérequis : [Flutter](https://docs.flutter.dev/get-started/install), qui fournit
aussi Dart.

### 1. Le serveur

```bash
cd server
dart pub get
dart run   # demande un mot de passe au premier lancement, puis écoute sur http://localhost:8080
```

Le mot de passe est enregistré dans `server/.env`. Ce fichier règle aussi le
reste de la configuration (voir plus bas et [`.env.example`](server/.env.example)).

Pour les newsletters, il faut aussi renseigner `MS_CLIENT_ID` et
`MS_CLIENT_SECRET` : voir [docs/outlook.md](docs/outlook.md).

### 2. L'app web

Le plus simple est de construire l'app et de la faire servir par le serveur :

```bash
cd app
flutter build web --no-web-resources-cdn
# dans server/.env : WEB_DIR=../app/build/web, puis relancer le serveur
```

Ouvrez ensuite http://localhost:8080 et connectez-vous avec `APP_PASSWORD`.

En développement, utilisez plutôt
`flutter run -d chrome --dart-define=API_URL=http://localhost:8080`.

### 3. L'app Android

```bash
cd app
flutter run                  # sur un émulateur ou un téléphone branché
flutter build apk --release  # APK à installer
```

Sur l'écran de connexion, indiquez l'adresse du serveur :

- depuis l'émulateur : `http://10.0.2.2:8080` ;
- depuis un téléphone sur le même Wi-Fi : `http://<IP-du-PC>:8080`.

L'app accepte le HTTP non chiffré, pour joindre un serveur du réseau local ;
l'écran de connexion prévient si une adresse en `http://` n'est pas locale.
Une fois le serveur hébergé, utilisez son adresse en `https://`.

Les APK de release sont signés avec une clé de debug (celle de la machine qui
les construit) : suffisant pour tester, pas pour le Play Store.

L'identifiant Android est `com.example.veille_app`. Changez-le
(`android/app/build.gradle.kts`) avant toute publication sur le Play Store.

## Configuration du serveur

Tout se règle dans le fichier `.env` placé à côté du serveur (`server/.env` en
développement), voir [`server/.env.example`](server/.env.example). Les chemins
relatifs partent de ce dossier.

| Variable | Rôle |
| --- | --- |
| `APP_PASSWORD` | Mot de passe de l'app (obligatoire, 8 caractères minimum). |
| `PUBLIC_URL` | Adresse publique du serveur ; sert à construire l'adresse de retour Outlook. |
| `PORT`, `HOST` | Port (8080) et interface d'écoute (`0.0.0.0` : tout le réseau local). |
| `DB_PATH` | Fichier SQLite (par défaut `data/veille.db`). |
| `REFRESH_MINUTES` | Fréquence de rafraîchissement (20 par défaut). |
| `MS_CLIENT_ID`, `MS_CLIENT_SECRET`, `MS_TENANT` | Application Microsoft pour Outlook. |
| `OUTLOOK_FOLDER` | Dossier Outlook lu par défaut (modifiable dans l'app). |
| `WEB_DIR` | Build web Flutter à servir (par défaut, le dossier `web/` à côté du serveur s'il existe). |
| `CORS_ORIGINS` | Origines supplémentaires autorisées (localhost l'est toujours). |

## Hébergement (à décider)

Le serveur a besoin de :

- un **disque persistant** pour le fichier SQLite ;
- du **HTTPS** ;
- de quoi exécuter Dart, ou le serveur compilé avec
  `dart build cli -t bin/veille_server.dart` (dossiers `bin/` et `lib/`, comme
  dans les paquets construits par GitHub Actions).

Options possibles :

- un petit VPS ;
- Fly.io ou Railway, avec un volume ;
- un Raspberry Pi à la maison derrière Cloudflare Tunnel.

Une fois l'adresse choisie, mettez à jour `PUBLIC_URL` et ajoutez la nouvelle
adresse de retour dans l'application Microsoft.

## Structure

```
server/   API Dart (shelf + SQLite), lecture des flux, synchronisation Outlook
  bin/               point d'entrée (veille_server.dart)
  lib/src/feeds/     analyse RSS/Atom, OPML, téléchargement
  lib/src/outlook/   OAuth Microsoft + Microsoft Graph
  packaging/         lanceurs et LISEZMOI du paquet prêt à lancer
  test/              tests (dart test)
app/      application Flutter (web + Android)
  lib/api/           client de l'API
  lib/state/         session et état du lecteur
  lib/ui/            écrans
docs/     guides (configuration Outlook)
.github/  build automatique (tests, APK, paquets du serveur)
```

Tests : `cd server && dart test`, puis `cd app && flutter test`.
