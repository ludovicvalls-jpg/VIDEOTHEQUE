# Notifications push : installation

Les membres qui acceptent reçoivent une notification sur leur téléphone ou leur ordinateur, même site fermé :
nouveau message, mention, commentaire, cœur reçu, bon plan, film de leur wantlist disponible.
L'icône de l'appli installée affiche en plus une pastille avec le nombre de choses non lues
(Android, ordinateur, iPhone avec l'appli installée).

Côté membre : cloche 🔔 → « Activer », ou la petite ligne de l'accueil. Sur iPhone, il faut d'abord
installer l'appli sur l'écran d'accueil (iOS 16.4 ou plus récent).

## 1. Script SQL

Dans Supabase → SQL Editor, exécuter `supabase/2026-12-14_34_notifications_push.sql`
(table `push_abonnements` + fonction `push_abonner`).

## 2. Secrets

Supabase → Edge Functions → Secrets (« Manage secrets ») : ajouter

| Nom | Valeur |
|---|---|
| `VAPID_PUBLIC_KEY` | la clé publique (la même que `PUSH_CLE_PUBLIQUE` dans `index.html`) |
| `VAPID_PRIVATE_KEY` | la clé privée |
| `VAPID_SUBJECT` | `mailto:` suivi d'une adresse e-mail de contact |
| `PUSH_WEBHOOK_SECRET` | un long mot de passe au hasard (le même qu'à l'étape 4) |

Les clés ont été générées le 14 décembre 2026 et remises à part : elles ne sont **jamais** dans ce dépôt.
Si la clé privée est perdue : générer une nouvelle paire, changer `PUSH_CLE_PUBLIQUE` dans `index.html`
et les deux secrets ; chaque membre devra réactiver les notifications.

## 3. Edge Function (à faire AVANT les webhooks)

Supabase → Edge Functions → « Deploy a new function » → « Via Editor », effacer le code d'exemple,
coller le contenu de `supabase/functions/notifications-push/index.ts`,
nommer la fonction **`notifications-push`**, déployer.
Puis dans ses réglages (Details), **désactiver « Enforce JWT Verification »** (ce sont les webhooks qui l'appellent,
pas un membre ; elle vérifie elle-même l'en-tête secret).

## 4. Deux Database Webhooks

Supabase → **Integrations → Database Webhooks** (plus dans « Database ») ; la première fois, accepter
l'activation (installe l'extension pg_net). Onglet Webhooks → « Create a new hook », deux fois
(tables du schéma **public**, pas `realtime.messages`), Method POST, Timeout 5000 :

| | Hook 1 | Hook 2 |
|---|---|---|
| Name | `push_notifications` | `push_messages` |
| Table | `notifications` | `messages` |
| Events | Insert | Insert |
| Type | Supabase Edge Functions | Supabase Edge Functions |
| Function | `notifications-push` | `notifications-push` |
| HTTP Headers | `x-push-secret` = le secret de l'étape 2 | idem |

## 5. Tester

Se connecter sur le site **en ligne** (https, les notifications ne marchent pas en local),
cloche → « Activer », accepter. Depuis un autre compte, envoyer un message à ce compte, site fermé
ou dans un autre onglet : la notification doit arriver. En cas de souci : Edge Functions →
`notifications-push` → Logs.
