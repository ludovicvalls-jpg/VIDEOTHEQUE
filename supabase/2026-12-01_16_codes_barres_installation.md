# Scan des codes-barres (1er décembre 2026)

Dans **Mon Rayon**, le bouton **📷 Scanner** (et le lien « Scanne leurs codes-barres » de la
fenêtre d'ajout) ouvre l'écran de scan : on vise les codes-barres des boîtiers les uns après
les autres, chaque film reconnu entre dans une liste, on vérifie / corrige, puis
« Ajouter N films à mon rayon ».

Pour reconnaître un code, le site cherche dans cet ordre :
1. **la mémoire partagée** des membres (table `codes_barres`) : chaque film ajouté par scan
   y est enregistré (« ce code = ce film, ce format »), et le film choisi par le plus de
   membres l'emporte ;
2. **la fonction relais `codes-barres`** (`supabase/functions/codes-barres/index.ts`) :
   annonces **eBay France** qui portent ce code-barres (mêmes secrets que `prix-ebay` :
   `EBAY_CLIENT_ID`, `EBAY_CLIENT_SECRET`), sinon les eBay voisins (Belgique, Allemagne,
   Italie, Espagne, Royaume-Uni, États-Unis), puis **EAN-DB** (ean-db.com, si eBay n'a rien
   de sûr), puis une **recherche web** du code (Brave Search API : titres des résultats des
   boutiques Fnac, Cultura, Leclerc, Gibert, Momox…, sans visiter ces sites), puis la base
   gratuite **UPCitemdb**.
   Pour les 3 premières annonces, la fonction lit aussi la fiche détaillée (titre du film,
   année, réalisateur, format : champs `fiches` de la réponse) ;
3. le site cherche d'abord le titre de la fiche (+ année) sur TMDB, sinon recoupe les titres
   des annonces avec TMDB pour trouver le film.

**Mise à jour du 2 décembre 2026** (eBay voisins + fiches détaillées) : il faut **redéployer**
la fonction `codes-barres` (voir ci-dessous). Le site marche aussi avec l'ancienne version,
mais sans ces améliorations.

## À faire une fois

1. **Script SQL** : exécuter `supabase/2026-12-01_17_scan_codes_barres.sql` dans
   Supabase → SQL Editor (table `codes_barres` + colonne `collection.barcode`).
   Sans lui, le scan marche quand même, mais sans mémoire partagée ni code-barres gardé.
2. **Fonction `codes-barres`** (déjà installée le 1er décembre 2026) : si son code change,
   Edge Functions → `codes-barres` → onglet *Code* → coller le nouveau contenu → *Deploy*.
   Laisser **Verify JWT** activé (membres connectés seulement).

3. **EAN-DB** (ajoutée le 2 décembre 2026) : compte sur https://ean-db.com (250 recherches
   offertes, puis 9 € les 5 000, seules les recherches qui trouvent un produit sont décomptées).
   Sa clé va dans Supabase → Edge Functions → **Secrets**, sous le nom `EANDB_JWT`, puis
   redéployer `codes-barres`. Sans ce secret, la fonction l'ignore. Le solde restant se voit
   sur le tableau de bord d'EAN-DB.
4. **Recherche web Brave** (ajoutée le 2 décembre 2026) : compte sur https://brave.com/api
   (formule Search, environ 5 $ de crédit offert par mois ≈ 1 000 recherches, carte bancaire
   demandée). Sa clé va dans les secrets Supabase sous le nom `BRAVE_SEARCH_KEY`, puis
   redéployer `codes-barres`. Sans ce secret, la fonction l'ignore.
- Diagnostic : la réponse de la fonction contient `eandb` et `web` (`trouve`, `inconnu`,
  `cle_refusee`, `pas_de_cle`, `limite`, `injoignable`, `non_interrogee`).

## À savoir

- eBay : environ 5 000 recherches par jour, gratuites. UPCitemdb n'est interrogé que si
  eBay ne trouve rien (100 recherches par jour pour tout le site, surtout des produits US).
- Un scan coûte jusqu'à 1 recherche eBay France, 6 recherches sur les eBay voisins (seulement
  si la France n'a rien) et 3 lectures de fiches : environ 500 codes nouveaux par jour au pire.
  Les réponses sont gardées en mémoire par la fonction, et la mémoire partagée évite de
  rappeler eBay pour un code déjà reconnu.
- Quand ça rate, le site dit pourquoi : « Code inconnu des bases » (aucune source ne connaît
  le code) ou « Produit trouvé (…) mais film non reconnu » (le titre ne correspond à aucun film).
- eBay complète ses résultats « par code-barres » avec des annonces sans rapport : la fonction
  vérifie dans la fiche de chaque annonce qu'elle porte vraiment le code, et ne garde que
  celles-là (6 annonces vérifiées en France, 3 par pays voisin). Si aucune ne le porte, le film
  proposé est marqué « à vérifier ». Un code jamais vu coûte donc jusqu'à ~30 appels eBay.
- Caméra : boutons 🔦 Lampe et 🔍 zoom quand le téléphone les permet, et petite astuce
  discrète en bas de l'image si aucun code n'est lu pendant 15 secondes.
- Les éditions françaises absentes d'eBay restent « inconnues » au premier scan : le membre
  choisit le film à la main, et le code est ensuite reconnu pour tout le monde.
- La liste des codes scannés reste sur le téléphone (localStorage `panierScan_<id>`) tant
  qu'ils ne sont pas ajoutés.
- `vercel.json` autorise l'appareil photo pour le site (`Permissions-Policy: camera=(self)`).
