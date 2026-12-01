# Tester le scan des codes-barres (1er décembre 2026)

Avant de coder le vrai scan (ou de payer un service), la page **`/test-codes-barres.html`**
mesure combien de boîtiers de ton rayon la base gratuite **UPCitemdb** reconnaît.
Elle passe par une fonction relais Supabase nommée **`codes-barres`** (UPCitemdb refuse
les appels directs depuis un navigateur). Son code est dans
`supabase/functions/codes-barres/index.ts`. Aucune clé n'est nécessaire.

La page n'est reliée à aucun menu du site : on l'ouvre en tapant son adresse.

## Créer la fonction (une seule fois)

1. Dans Supabase : **Edge Functions → Deploy a new function → Via Editor**.
2. Nom de la fonction : `codes-barres` (exactement, tout en minuscules, avec le tiret).
3. Effacer le code d'exemple du fichier `index.ts` et coller tout le contenu de
   `supabase/functions/codes-barres/index.ts`.
4. Cliquer sur **Deploy function**.
5. Laisser **Verify JWT** activé : seuls les membres connectés peuvent l'utiliser.

## Faire le test

1. Sur le téléphone, se connecter à Ma Vidéothèque, puis ouvrir
   `https://videotheque-tau.vercel.app/test-codes-barres.html` dans le même navigateur.
2. **📷 Scanner avec l'appareil photo** (autoriser la caméra), puis viser les codes-barres
   les uns après les autres. On peut aussi taper les chiffres sous les barres.
3. Tester une vingtaine de boîtiers variés : DVD, Blu-ray, 4K, éditions récentes et anciennes,
   steelbooks.
4. Lire le bilan en haut : ✅ film trouvé, 🟡 produit trouvé mais film non identifié,
   ❌ inconnu de la base.

## À savoir

- Formule gratuite d'UPCitemdb : **100 recherches par jour pour tout le site**
  (le compteur est affiché). Un code déjà testé n'est pas recompté tant que la fonction
  reste en mémoire.
- Les résultats restent sur le téléphone (rien n'est ajouté au rayon, rien n'est enregistré
  en base).
- `vercel.json` autorise maintenant l'appareil photo pour le site lui-même
  (`Permissions-Policy: camera=(self)`) : c'était bloqué avant.
