# Installer les « Actus ciné » (2 décembre 2026)

Les **📰 Actus ciné** (onglet « Actus », menu ☰, barre du bas sur téléphone, carte dans
Les Extras + bloc « À la une » sur l'accueil) affichent les derniers articles d'**Écran Large**,
**Première**, **Franceinfo**, **DVDClassik** et **DigitalCiné**, plus un coin **🩸 Horreur** (rubrique horreur d'Écran Large et
**Horreur Québec**). Blu-ray.com (en anglais) a été retiré le 2 décembre 2026, AlloCiné (trop de feuilletons et de séries) le 30 décembre 2026. Elles passent par une fonction
relais Supabase nommée **`actus-cine`**, dont le code est dans
`supabase/functions/actus-cine/index.ts`.

Aucune clé n'est nécessaire : ces flux RSS sont publics. Seuls le titre, quelques lignes
de résumé, l'image et le lien sont repris ; l'article complet se lit sur le site d'origine
(nouvel onglet).

## Créer la fonction (une seule fois)

1. Dans Supabase : **Edge Functions → Deploy a new function → Via Editor**.
2. Nom de la fonction : `actus-cine` (exactement, tout en minuscules, avec le tiret).
3. Effacer le code d'exemple du fichier `index.ts` et coller tout le contenu de
   `supabase/functions/actus-cine/index.ts`.
4. Cliquer sur **Deploy function**.
5. Laisser **Verify JWT** activé. Les membres connectés reçoivent toutes les actus ; un visiteur de la
   page d'accueil publique n'en reçoit que 6 (`pourVisiteur`).

**Après une mise à jour du code** (par exemple l'ajout de l'horreur et le retrait de
Blu-ray.com), il faut redéployer : Edge Functions → `actus-cine` → onglet *Code* → coller
le nouveau contenu → *Deploy*.

## Tester

Ouvrir le site, se connecter : le bloc **📰 À la une** apparaît sur l'accueil (sous les
nouveautés des membres), et **Les Extras → Actus ciné** liste les articles avec des filtres
par source. Tant que la fonction n'est pas installée, le bloc ne s'affiche simplement pas.

## À savoir

- Les flux sont relus au plus toutes les 30 minutes (côté fonction), et le site garde la
  liste 10 minutes en mémoire.
- 15 articles par source au plus, de moins de 14 jours, triés du plus récent au plus ancien.
- DigitalCiné : seulement sa rubrique 4K / Blu-ray / DVD, gardée 45 jours car elle publie peu.
  Les jeux-concours et les simples fiches de films ne sont jamais repris (`EXCLUS_TITRE`, `EXCLUS_LIEN`).
- Le flux de Première a une date d'origine fausse : la vraie date est lue dans son texte.
  Il n'a pas de vrai résumé (titre + image seulement). Sa case « paywall » ne veut rien dire
  (les articles vérifiés sont en accès libre) : elle est ignorée.
- Les flux horreur (Écran Large horreur, Horreur Québec) n'ont pas d'images : la fonction
  lit l'image de partage sur la page de chaque article (5 pages à la fois, 8 secondes au plus),
  et la garde en mémoire. Les vignettes arrivent donc au fil des rafraîchissements.
- Ajouter une source : une ligne dans `SOURCES` de la fonction (flux RSS, domaine des liens)
  et son nom dans `ACTUS_SOURCES` de `index.html`.
