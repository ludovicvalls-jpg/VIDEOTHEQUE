-- ============================================================
-- Alerte wantlist sur les bons plans du web (15 décembre 2026)
-- ============================================================
-- Quand un bon plan Dealabs correspond à un film de la wantlist d'un membre (même titre,
-- et même format si la wantlist en précise un), la fonction « bons-plans-web » lui envoie
-- une notification de type 'bon_plan_web' (cloche du site + push sur son téléphone).
--
-- À exécuter APRÈS le script 41 (table bons_plans_web), dans Supabase :
-- SQL Editor → New query → coller → Run. Puis redéployer les fonctions
-- bons-plans-web et notifications-push.

-- 1. Chaque bon plan n'est examiné qu'une fois
alter table public.bons_plans_web add column if not exists alerte_faite boolean not null default false;

-- 2. Nouveau type de notification (en gardant les types déjà connus)
alter table public.notifications drop constraint if exists notifications_type_connu;
alter table public.notifications add constraint notifications_type_connu
  check (type is null or type in ('mention', 'note_comment', 'new_deal', 'wantlist_match', 'reaction', 'commentaire', 'bon_plan_web')) not valid;

-- 3. Ces notifications n'ont pas d'expéditeur (elles viennent du site lui-même)
alter table public.notifications alter column from_user_id drop not null;

-- 4. Seule la fonction (clé de service) peut créer une notification 'bon_plan_web' :
--    un membre ne doit pas pouvoir en fabriquer une fausse avec un lien piégé.
create or replace function public.notif_bon_plan_reservee()
returns trigger language plpgsql security definer set search_path = public as $$
begin
  -- (marquer la notification comme lue reste permis : seul un changement de type est vérifié)
  if new.type = 'bon_plan_web' and coalesce(auth.role(), '') <> 'service_role'
     and (tg_op = 'INSERT' or old.type is distinct from new.type) then
    raise exception 'Notification réservée au site';
  end if;
  return new;
end $$;

drop trigger if exists notif_bon_plan_reservee on public.notifications;
create trigger notif_bon_plan_reservee before insert or update on public.notifications
  for each row execute function public.notif_bon_plan_reservee();

notify pgrst, 'reload schema';

-- 5. Relire Dealabs toutes les 30 minutes, même si personne n'ouvre la page Bons Plans
--    (sinon les alertes attendraient la visite d'un membre).
--    ⚠️ Remplacer COLLE_ICI_TON_SECRET par le même secret que dans le script 36 (rappel du quiz),
--    c'est-à-dire la valeur de PUSH_WEBHOOK_SECRET dans Edge Functions → Secrets.
--    La clé « anon » ci-dessous est la clé publique du site (déjà visible dans index.html) :
--    elle sert seulement à passer la vérification « Verify JWT » de la fonction.
create extension if not exists pg_cron;
create extension if not exists pg_net;

select cron.unschedule(jobid) from cron.job where jobname = 'bons-plans-alertes';
select cron.schedule(
  'bons-plans-alertes',
  '*/30 * * * *',
  $$
  select net.http_post(
    url := 'https://enykcstuektwkflccyae.supabase.co/functions/v1/bons-plans-web',
    headers := jsonb_build_object(
      'Content-Type', 'application/json',
      'Authorization', 'Bearer eyJhbGciOiJIUzI1NiIsInR5cCI6IkpXVCJ9.eyJpc3MiOiJzdXBhYmFzZSIsInJlZiI6ImVueWtjc3R1ZWt0d2tmbGNjeWFlIiwicm9sZSI6ImFub24iLCJpYXQiOjE3ODMwMTUyNDMsImV4cCI6MjA5ODU5MTI0M30.dVNdkZpj96cobRQgQCbNW4PjGbTWSbUtGHtogaJeGMo',
      'x-push-secret', 'COLLE_ICI_TON_SECRET'),
    body := '{}'::jsonb,
    timeout_milliseconds := 30000
  );
  $$
);

-- Vérification : doit répondre « true » (colonne ajoutée)
select exists (select 1 from information_schema.columns
  where table_schema = 'public' and table_name = 'bons_plans_web' and column_name = 'alerte_faite') as colonne_ok;
