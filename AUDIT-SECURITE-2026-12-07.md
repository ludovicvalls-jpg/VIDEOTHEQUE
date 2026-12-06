# Audit de sécurité : Ma Vidéothèque (nuit du 6 au 7 décembre 2026)

## En bref

Le site était déjà bien protégé sur l'essentiel :
- un visiteur non connecté ne peut rien lire ni rien écrire ;
- aucun membre ne peut se nommer admin ;
- les messages privés, les prêts et les notifications des autres sont illisibles ;
- les réponses du quiz sont bien cachées.

J'ai trouvé et corrigé **trois vrais problèmes** :

1. **Injection de code (XSS) via le texte des membres** : une quarantaine d'endroits affichaient sans protection un texte écrit par un membre. Exemples : pseudo, titre de film, coups de cœur, bons plans, wantlist, @mentions, notifications. Un membre malveillant pouvait choisir un pseudo piégé pour exécuter du code chez tous ceux qui ouvraient la page Membres ou le classement, et agir à leur place (envoyer des messages, supprimer leurs films…). **Corrigé dans le site.**
2. **Edge Functions ouvertes à tous** : l'option « Verify JWT » laisse passer la clé publique du site (elle aussi est un JWT). N'importe qui sur Internet pouvait donc appeler `codes-barres` (recherches EAN-DB payantes, quotas Brave et eBay) et `prix-ebay`. **Corrigé dans le code ; il faut redéployer.**
3. **Usurpation de pseudo** : dans « Mon profil », on pouvait prendre le pseudo d'un autre membre, ou un pseudo de n'importe quelle forme. **Corrigé dans le site, avec une règle à ajouter en base (script 29).**

## Ce que tu dois faire (dans l'ordre)

| # | Où | Quoi | Durée |
|---|----|------|-------|
| 1 | Supabase → Edge Functions | **Redéployer les 4 fonctions** (`codes-barres`, `prix-ebay`, `actus-cine`, `bons-plans-web`) avec le code du dépôt, comme lors de leur installation. Tant que ce n'est pas fait, elles restent ouvertes à tous. | 10 min |
| 2 | Supabase → SQL Editor | Exécuter `supabase/2026-12-07_29_durcissement_securite.sql` (types de notifications, longueur des textes, pseudos uniques). Ne modifie aucune donnée. | 1 min |
| 3 | Supabase → SQL Editor | Exécuter `supabase/2026-12-07_28_audit_securite_LECTURE.sql` (lecture seule) et **me coller le résultat** : je vérifierai les règles d'accès des tables qui ne sont pas dans le dépôt (voir plus bas). | 2 min |
| 4 | GitHub (après mon commit) | Pousser les corrections pour que Vercel les mette en ligne. | — |
| 5 | Comptes | Activer la **double authentification (2FA)** sur tes comptes **Supabase, GitHub, Vercel et Gmail**. C'est le risque n° 1 : quelqu'un qui prend un de ces comptes contrôle tout le site, quelles que soient les protections du code. | 10 min |
| 6 | Supabase → Authentication | Les réglages de la liste ci-dessous. | 10 min |
| 7 | Après le script 27 | Exécuter `2026-12-06_27_avatar_par_defaut.sql` si ce n'est pas fait (la table `reglages` manquait encore cette nuit). | 1 min |

### Réglages Supabase à vérifier (Authentication)

- **Confirm email** : activé (sinon on peut créer des comptes avec l'adresse d'un autre).
- **Minimum password length = 8** (le site l'exige déjà, mais l'API accepte 6 si ce n'est pas réglé).
- **Leaked password protection** (refuse les mots de passe déjà fuités) : sur l'offre Pro seulement.
- **URL Configuration** : *Site URL* = ton adresse Vercel, et dans *Redirect URLs* seulement tes propres adresses (pas de `*`).
- **Rate limits** : garder les valeurs par défaut, ou les baisser (inscriptions et e-mails par heure).
- **CAPTCHA** (Attack Protection, Cloudflare Turnstile gratuit) : fortement conseillé avant l'ouverture au public, contre les robots qui créent des comptes à la chaîne. Il faut aussi l'ajouter dans le site : je peux le faire, il te faudra juste créer la clé Turnstile.
- **Sauvegardes** : sur l'offre gratuite, aucune sauvegarde téléchargeable n'est garantie. Avant l'ouverture, passer en Pro (sauvegardes quotidiennes) ou faire un export régulier. Une sauvegarde est la seule vraie protection si quelque chose tourne mal.

## Ce que j'ai testé et ce qui va bien

Tous les tests ont été faits sans modifier aucune donnée.

**Visiteur non connecté** (avec la seule clé publique) :
- les 33 tables et la vue d'activité sont refusées (« permission denied ») ;
- les fonctions SQL sont refusées ;
- l'envoi d'un fichier dans le stockage des cartes est refusé.
- Seule la *liste* des images de cartes est visible. C'est sans gravité : ce sont les images publiques de l'album.

**Membre connecté** (testé avec ton compte admin) :
- invisibles : les messages entre deux autres membres, les notifications des autres, leurs prêts, leurs blocages et leurs parties de quiz ;
- la question du quiz du jour reste illisible (seuls les jours passés le sont) ;
- les profils ne contiennent ni e-mail ni donnée sensible.

**Dans les scripts SQL du dépôt** :
- un déclencheur empêche de se nommer admin ;
- les bons plans des autres ne sont modifiables que pour les votes ;
- les notifications doivent venir de l'expéditeur réel ;
- les fonctions « security definer » des scripts vérifient toutes qui appelle, ont un `search_path` fixé, et les fonctions internes du quiz sont interdites d'appel direct.

**Clés secrètes** : la seule clé du dépôt est la clé publique « anon », prévue pour être visible. Les clés eBay, EAN-DB et Brave sont bien dans les secrets Supabase.

## Corrections faites cette nuit (fichiers modifiés, pas encore commités)

### `index.html`

**Injection de code (XSS).** Tous les textes venant d'un membre passent maintenant par `escHtml`, en particulier :
- pages Membres, Classement, Derniers ajouts, Coups de cœur, Wantlist du Market, Bons plans (titre, marchand) ;
- liste des @mentions, propriétaires d'un film, notifications (« type » piégé possible) ;
- prix sur la fiche d'un film, annotations, aperçus TMDB et Giphy.

**Pseudos dans les `onclick`.** Deux endroits glissaient un pseudo dans du code `onclick`. L'encodage HTML n'y protège pas, car le navigateur le décode avant d'exécuter le code. Le pseudo passe maintenant en JSON.

**Flux Letterboxd.** Le flux était transformé en HTML, ce qui exécutait du code même hors de l'écran (via `onerror`). Il est désormais lu avec `DOMParser`, qui n'exécute rien.

**Pseudo.**
- Il fait 3 à 30 caractères (lettres, chiffres, `_`), à l'inscription comme dans « Mon profil », et ne peut pas être celui d'un autre membre.
- Si le pseudo choisi à l'inscription est déjà pris, un numéro est ajouté à la première connexion.
- Un ancien pseudo hors de ces règles est conservé tant que son propriétaire ne le change pas.

### Les 4 Edge Functions

- Chacune vérifie que l'appelant est un vrai membre connecté (`membreConnecte`).
- `codes-barres` limite en plus à 120 recherches par heure et par membre.

### `vercel.json` (en-têtes)

- `frame-ancestors 'none'` : personne ne peut afficher le site dans un cadre pour piéger les clics.
- Images en https uniquement : plus d'images `http://` de n'importe quel serveur.
- `upgrade-insecure-requests`.

### Nouveaux scripts SQL

- `2026-12-07_28_audit_securite_LECTURE.sql` : liste toutes les règles d'accès, les droits, les fonctions, les vues et le stockage.
- `2026-12-07_29_durcissement_securite.sql` :
  - types de notifications limités aux 6 connus ;
  - longueur maximale des messages, posts, commentaires, pseudos, titres… (toutes les données actuelles sont largement dedans : le pseudo le plus long fait 14 caractères, le titre le plus long 93) ;
  - pseudos uniques.

J'ai vérifié après les corrections que tout s'affiche normalement, sans erreur dans la console : accueil, rayon (363 films), membres, derniers ajouts, market, bons plans, Le Mur, classement, coups de cœur, notifications, fiche membre et album.

## Ce qui reste à vérifier ou à décider

1. **Règles d'accès des tables d'origine** (collection, profils, messages, posts, wantlist, commentaires des films, cartes, stockage des cartes…). Elles ont été créées dans le tableau de bord et ne sont pas dans le dépôt. Je ne peux pas les tester avec un compte admin, puisque les règles admin laissent tout passer. Le script 28 me les montrera. Points précis à contrôler :
   - un membre ne peut modifier ou supprimer que **ses** films, sa wantlist, ses posts, ses commentaires ;
   - un message ne peut être envoyé qu'en son propre nom (`from_user_id = auth.uid()`) ;
   - seul un admin peut créer, modifier ou supprimer les **cartes** et leurs images ;
   - la règle d'ajout des cartes « film » vérifie bien que le membre a le film.
2. **« Collection privée »** : aujourd'hui ce réglage ne fait que *masquer* la collection dans le site. La base laisse n'importe quel membre la lire par l'API. Si « privée » doit vraiment vouloir dire privée, il faut changer la règle de lecture de `collection`, ainsi que la vue `public_activity`. Aucun membre n'a de collection privée pour l'instant. À décider.
3. **Pas de compte de test non-admin** : pour tester les règles comme un vrai membre, il faudrait un second compte (que tu crées toi-même). Je pourrais alors vérifier en direct ce qu'il peut modifier chez les autres.
4. **CAPTCHA à l'inscription** : voir plus haut.
5. **Clé Giphy** : clé de démonstration à remplacer par la tienne (déjà noté dans ta liste « ouverture au public »).
6. **Limites connues, acceptables** :
   - la CSP garde `'unsafe-inline'` pour les scripts, parce que le site utilise des `onclick` dans le HTML ; les corrections XSS ci-dessus sont la vraie protection ;
   - un membre peut mettre l'adresse d'une image hébergée chez lui comme avatar, et voir ainsi les adresses IP de ceux qui l'affichent : c'est courant sur ce genre de site ;
   - la clé TMDB est visible, ce qui est normal et sans risque (lecture seule, gratuite).

## Suite : lecture du résultat du script 28 (règles d'accès)

Confirmé : les scripts 27 et 29 sont bien exécutés, le RLS est activé sur les 32 tables, et un simple membre ne peut modifier ou supprimer que **ses** films, sa wantlist, ses posts, ses commentaires, ses votes ; un message ne s'envoie qu'en son nom ; seul un admin gère les cartes et leurs images ; la règle des cartes « film » vérifie bien que le membre a le film.

Trois failles et deux trous de modération restaient : corrigés par **`supabase/2026-12-07_31_regles_acces_corrections.sql`** (à exécuter) :

1. **Faux messages** : le destinataire d'un message pouvait en modifier le texte ou l'expéditeur, donc fabriquer un message « de » n'importe qui (et s'en servir pour laisser un faux avis, ou comme fausse preuve). → seul « lu » peut changer.
2. **Cartes gratuites** : un membre pouvait transformer une de ses cartes en n'importe quelle autre, même légendaire ou spéciale. → seul « booster ouvert » peut changer.
3. **Votes truqués des bons plans** : n'importe qui pouvait mettre 9 999 🔥 sur un bon plan. → la base recalcule les compteurs à partir des vrais votes, un par membre. (Les compteurs actuels se corrigent seuls au prochain vote sur chaque bon plan.)
4. Un membre bloqué pouvait encore envoyer des notifications (mentions…). → refusé comme les messages.
5. Un admin ne pouvait pas supprimer le post ou la note de film d'un autre (la suppression était ignorée sans message). → c'est possible.
6. `search_path` fixé sur les dernières fonctions qui n'en avaient pas.

Sans gravité, laissé tel quel : le stockage des cartes est public en lecture (ce sont les images de l'album) ; la vue `public_activity` ne montre que les collections publiques.
