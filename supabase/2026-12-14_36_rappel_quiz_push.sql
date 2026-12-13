-- Rappel quotidien du quiz par notification push
-- À exécuter une fois dans Supabase → SQL Editor, APRÈS 2026-12-14_34_notifications_push.sql
-- et l'installation de la fonction notifications-push (notice 2026-12-14_35).
--
-- Chaque jour à 17 h UTC (18 h à Paris l'hiver, 19 h l'été), la base appelle la fonction
-- notifications-push avec {type: 'RAPPEL_QUIZ'} : elle prévient les membres abonnés aux
-- notifications qui n'ont pas encore joué le quiz du jour (série 🔥 en jeu mise en avant).
-- profiles.rappel_quiz = false : le membre ne veut pas de ce rappel (case dans le quiz des Extras).
--
-- ⚠️ AVANT D'EXÉCUTER : remplacer COLLE_ICI_TON_SECRET plus bas par la valeur du secret
-- PUSH_WEBHOOK_SECRET (la même que dans l'en-tête x-push-secret des webhooks).
-- Ne pas enregistrer ce fichier avec le vrai secret dans le dépôt.

alter table public.profiles add column if not exists rappel_quiz boolean not null default true;

create extension if not exists pg_cron;
create extension if not exists pg_net;

-- (Re)programme la tâche : relancer ce script remplace l'ancienne version
select cron.unschedule(jobid) from cron.job where jobname = 'rappel-quiz-du-jour';
select cron.schedule(
  'rappel-quiz-du-jour',
  '0 17 * * *',
  $$
  select net.http_post(
    url := 'https://enykcstuektwkflccyae.supabase.co/functions/v1/notifications-push',
    headers := jsonb_build_object('Content-Type', 'application/json', 'x-push-secret', 'COLLE_ICI_TON_SECRET'),
    body := jsonb_build_object('type', 'RAPPEL_QUIZ'),
    timeout_milliseconds := 30000
  );
  $$
);

-- Vérification : la tâche doit apparaître
select jobname, schedule from cron.job where jobname = 'rappel-quiz-du-jour';
