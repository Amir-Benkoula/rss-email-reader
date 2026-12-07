# Connecter Outlook

Veille lit **un dossier** de votre boîte Outlook (par défaut `Newsletters`) via
Microsoft Graph. Ce dossier peut être à la racine ou dans la boîte de
réception. Chaque expéditeur devient une source dans l'app.

L'accès demandé est en **lecture seule** :

- `Mail.Read` pour lire les mails ;
- `User.Read` pour afficher l'adresse du compte connecté ;
- `offline_access` pour continuer la synchronisation quand vous n'êtes pas
  devant l'app.

## 1. Créer l'application Microsoft (une seule fois)

1. Ouvrez le [centre d'administration Microsoft Entra](https://entra.microsoft.com)
   ou le [portail Azure](https://portal.azure.com), puis allez dans
   **App registrations** (Inscriptions d'applications) → **New registration**.
   - Avec un compte personnel (outlook.fr, hotmail…), Microsoft peut exiger un
     annuaire (« tenant »). Si le portail indique que vous n'avez accès à aucun
     annuaire, créez un compte Azure gratuit : il en crée un par défaut.
     Inscrire une application et utiliser ces permissions ne coûte rien.
2. **Name** : `Veille`.
3. **Supported account types** :
   - pour un compte personnel (outlook.fr, hotmail.com, live.fr…), choisissez
     *Accounts in any organizational directory and personal Microsoft
     accounts* et gardez `MS_TENANT=common` ;
   - ou *Personal Microsoft accounts only*, avec `MS_TENANT=consumers`.
4. **Redirect URI** : plateforme **Web**, adresse
   `http://localhost:8080/api/outlook/callback`.
   - Cette adresse est aussi affichée dans l'app, sous Réglages → Outlook.
   - Quand le serveur sera hébergé, ajoutez la nouvelle adresse,
     `https://votre-domaine/api/outlook/callback`, sous **Authentication**.
5. Une fois l'application créée, copiez l'**Application (client) ID** de la page
   *Overview* : c'est `MS_CLIENT_ID`.
6. Dans **Certificates & secrets**, cliquez sur **New client secret**, puis
   copiez la colonne **Value** (pas le *Secret ID*) : c'est `MS_CLIENT_SECRET`.
   - Le secret expire (24 mois au plus). Notez la date pour le renouveler.
7. Dans **API permissions** → **Add a permission** → **Microsoft Graph** →
   **Delegated permissions**, ajoutez `Mail.Read` et `offline_access`.
   `User.Read` est déjà présent.

## 2. Configurer le serveur

Dans le fichier `.env` du serveur (dossier `server/`, ou à côté de « Lancer
Veille » dans le paquet prêt à lancer) :

```env
MS_CLIENT_ID=00000000-0000-0000-0000-000000000000
MS_CLIENT_SECRET=la-valeur-du-secret
MS_TENANT=common
PUBLIC_URL=http://localhost:8080
OUTLOOK_FOLDER=Newsletters
```

Redémarrez ensuite le serveur. Le journal doit afficher :
`Outlook configuré, adresse de retour : …`.

## 3. Ranger les newsletters dans un dossier

Dans Outlook :

1. Créez un dossier `Newsletters`.
2. Allez dans Paramètres → Courrier → **Règles**.
3. Ajoutez une règle « De : *adresses de vos newsletters* » → « Déplacer
   vers : Newsletters ».

Vous pouvez aussi abonner directement une adresse dédiée, ou choisir un autre
dossier dans l'app.

## 4. Se connecter depuis l'app

Allez dans Réglages → **Connecter mon compte Outlook**. Une page Microsoft
s'ouvre dans le navigateur :

1. Choisissez le compte.
2. Acceptez les permissions.
3. Une page « Outlook est connecté » s'affiche ; vous pouvez fermer l'onglet.

La première synchronisation remonte 30 jours en arrière
(`OUTLOOK_INITIAL_DAYS`). Ensuite, le serveur vérifie toutes les 20 minutes,
ou immédiatement avec **Synchroniser maintenant**.

> En local, faites la connexion depuis l'ordinateur qui fait tourner le
> serveur : Microsoft renvoie vers `localhost`, qui n'existe pas du point de
> vue d'un téléphone. Une fois le serveur hébergé, la connexion marche depuis
> n'importe quel appareil.

## Dépannage

| Message | Cause probable |
| --- | --- |
| `Outlook n'est pas configuré sur le serveur` | `MS_CLIENT_ID` ou `MS_CLIENT_SECRET` absent du `.env`, ou serveur pas redémarré. |
| `AADSTS50011` (redirect URI mismatch) | L'adresse de retour déclarée chez Microsoft ne correspond pas exactement à celle affichée dans l'app. |
| `AADSTS7000215` (invalid client secret) | Vous avez copié le *Secret ID* au lieu de la *Value*, ou le secret a expiré. |
| `Le dossier Outlook « … » est introuvable` | Le dossier n'existe pas, ou il n'est ni à la racine ni dans la boîte de réception. |
| `L'accès à Outlook a expiré ou a été révoqué` | Reconnectez le compte depuis les réglages. |

## Ce qui est stocké

Le serveur conserve dans sa base SQLite :

- les jetons Microsoft ;
- une copie des newsletters du dossier.

Protégez donc le fichier `DB_PATH` et servez l'app en HTTPS une fois hébergée.
« Déconnecter » efface les jetons. Vous pouvez aussi révoquer l'accès depuis
[account.live.com/consent/Manage](https://account.live.com/consent/Manage).
