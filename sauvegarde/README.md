# Sauvegarde quotidienne de Ma Vidéothèque

Chaque nuit, GitHub copie toute la base Supabase (comptes des membres, collections, messages, cartes,
quiz…) et les images des cartes de l'album. Chaque copie est gardée **14 jours**.

Le fichier `sauvegarde-quotidienne.yml` tourne dans un dépôt **privé** séparé
(`VIDEOTHEQUE-sauvegardes`), jamais dans le dépôt public du site : la sauvegarde contient les messages
privés et les comptes des membres.

## Mise en place (une seule fois)

1. Sur github.com, créer un dépôt **Private** vide nommé `VIDEOTHEQUE-sauvegardes` (sans README).
2. Y mettre `sauvegarde-quotidienne.yml` dans `.github/workflows/` (Claude s'en charge).
3. Dans Supabase → bouton **Connect** (en haut) → onglet **Connection String** → **Session pooler** :
   copier l'adresse `postgresql://postgres.xxxx:[YOUR-PASSWORD]@aws-…pooler.supabase.com:5432/postgres`
   et remplacer `[YOUR-PASSWORD]` par le mot de passe de la base (Project Settings → Database ;
   « Reset database password » si tu ne l'as plus : le site n'est pas touché, il n'utilise pas ce mot de passe).
   Prendre bien **Session pooler** : l'adresse « Direct connection » ne marche pas depuis GitHub.
4. Dans le dépôt privé : **Settings → Secrets and variables → Actions → New repository secret**,
   nom `SUPABASE_DB_URL`, valeur = l'adresse de l'étape 3.
5. Onglet **Actions** → « Sauvegarde quotidienne » → **Run workflow** pour un premier essai.
   Au bout de 2 à 3 minutes : coche verte, et un fichier `sauvegarde-AAAA-MM-JJ` en bas de la page du lancement.

## Contrôle

- Une sauvegarde qui échoue = croix rouge dans l'onglet Actions, et GitHub envoie un e-mail.
- Elle échoue exprès si la table `collection` est absente de la copie.
- Place prise : les copies comptent dans le quota gratuit de GitHub (500 Mo de fichiers d'Actions
  pour un compte gratuit). Si la base grossit beaucoup, passer `retention-days` de 14 à 7.

## Contenu d'une sauvegarde

| Fichier | Contenu |
|---|---|
| `roles.sql` | les rôles de la base |
| `schema.sql` | la structure : tables, règles d'accès, fonctions, déclencheurs |
| `donnees.sql` | toutes les données, comptes des membres compris |
| `cartes/` | les images des cartes de l'album |

Les secrets des Edge Functions (eBay, EAN-DB, Brave) et les réglages du tableau de bord Supabase
(Auth, SMTP…) ne sont **pas** dans la base : les noter à part.

## Restaurer (à faire avec Claude)

Ne jamais restaurer par-dessus la base en service sans être sûr de soi : le mieux est de restaurer dans
un **nouveau projet Supabase**, de vérifier, puis de faire pointer le site dessus.

```bash
psql --single-transaction --variable ON_ERROR_STOP=1 \
  --file roles.sql --file schema.sql \
  --command 'SET session_replication_role = replica' \
  --file donnees.sql \
  --dbname "postgresql://…adresse Session pooler du NOUVEAU projet…"
```

Puis renvoyer les images de `cartes/` dans un seau de stockage public `cards`, redéployer les Edge
Functions avec leurs secrets, et changer `SUPABASE_URL` / `SUPABASE_KEY` dans `index.html`.

Pour récupérer seulement quelques lignes effacées par erreur (une collection, par exemple), pas besoin
de tout restaurer : Claude peut extraire ces lignes de `donnees.sql` et préparer un script qui ne remet
qu'elles.
