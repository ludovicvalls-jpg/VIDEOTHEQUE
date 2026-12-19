# Installer « Repérés sur le web » dans Bons Plans (8 novembre 2026)

Le bloc **🌐 Repérés sur le web** de la section Bons Plans affiche les promos
Blu-ray, 4K et DVD publiées sur Dealabs (Amazon, Fnac, Leclerc…). Il passe
par une fonction relais Supabase nommée **`bons-plans-web`**, dont le code est
dans `supabase/functions/bons-plans-web/index.ts`.

Aucune clé n'est nécessaire : les flux RSS de Dealabs sont publics.

## Créer la fonction (une seule fois)

1. Dans Supabase : **Edge Functions → Deploy a new function → Via Editor**.
2. Nom de la fonction : `bons-plans-web` (exactement, tout en minuscules).
3. Effacer le code d'exemple du fichier `index.ts` et coller tout le contenu de
   `supabase/functions/bons-plans-web/index.ts`.
4. Cliquer sur **Deploy function**.
5. Laisser **Verify JWT** activé : seuls les membres connectés peuvent l'utiliser.

## Tester

Ouvrir le site, se connecter, aller dans **🔥 Bons Plans** : le bandeau orange
« Repérés sur le web » apparaît au-dessus des bons plans des membres. Tant que
la fonction n'est pas installée, le bandeau ne s'affiche simplement pas.

## À savoir

- Les flux sont relus au plus toutes les 30 minutes, puis gardés en mémoire.
- Seuls les bons plans de moins de 21 jours sont affichés.
- Historique (15 décembre 2026) : exécuter `supabase/2026-12-15_41_bons_plans_historique.sql`
  puis redéployer la fonction. Chaque bon plan lu est alors gardé dans la table
  `bons_plans_web` : 3 semaines visibles (400 au plus) au lieu des 1 à 2 derniers jours.
  Sans la table, la fonction se contente des flux (40 au plus).
- Chaque carte renvoie vers la page Dealabs du bon plan.

## Alerte wantlist (15 décembre 2026)

Prévient un membre quand un bon plan Dealabs correspond à un film de sa wantlist
(même titre, et même format si la wantlist en précise un).

1. Avoir exécuté le script 41 (historique).
2. Ouvrir `supabase/2026-12-15_42_alerte_wantlist_bons_plans.sql`, remplacer
   `COLLE_ICI_TON_SECRET` par la valeur du secret `PUSH_WEBHOOK_SECRET` (le même que
   dans le script 36 du rappel du quiz), puis l'exécuter dans le SQL Editor.
3. Redéployer les fonctions `bons-plans-web` et `notifications-push`.

## Alerte wantlist par membre (19 décembre 2026)

Tous les bons plans de la rubrique (21 jours) sont comparés aux wantlists à chaque passage :
un membre qui ajoute un film à sa wantlist alors que le bon plan est déjà là est prévenu
(30 minutes au plus), une seule fois par bon plan.

1. Exécuter `supabase/2026-12-19_43_alerte_wantlist_par_membre.sql` dans le SQL Editor.
2. Redéployer la fonction `bons-plans-web`.
