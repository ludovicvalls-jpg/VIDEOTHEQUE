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
   `EBAY_CLIENT_ID`, `EBAY_CLIENT_SECRET`), puis la base gratuite **UPCitemdb** ;
3. le site recoupe les titres des annonces avec TMDB pour trouver le film.

## À faire une fois

1. **Script SQL** : exécuter `supabase/2026-12-01_17_scan_codes_barres.sql` dans
   Supabase → SQL Editor (table `codes_barres` + colonne `collection.barcode`).
   Sans lui, le scan marche quand même, mais sans mémoire partagée ni code-barres gardé.
2. **Fonction `codes-barres`** (déjà installée le 1er décembre 2026) : si son code change,
   Edge Functions → `codes-barres` → onglet *Code* → coller le nouveau contenu → *Deploy*.
   Laisser **Verify JWT** activé (membres connectés seulement).

## À savoir

- eBay : environ 5 000 recherches par jour, gratuites. UPCitemdb n'est interrogé que si
  eBay ne trouve rien (100 recherches par jour pour tout le site, surtout des produits US).
- Les éditions françaises absentes d'eBay restent « inconnues » au premier scan : le membre
  choisit le film à la main, et le code est ensuite reconnu pour tout le monde.
- La liste des codes scannés reste sur le téléphone (localStorage `panierScan_<id>`) tant
  qu'ils ne sont pas ajoutés.
- `vercel.json` autorise l'appareil photo pour le site (`Permissions-Policy: camera=(self)`).
