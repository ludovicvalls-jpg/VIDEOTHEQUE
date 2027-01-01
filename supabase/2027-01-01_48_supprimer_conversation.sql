-- ════════════════════════════════════════════════════════════════════════════
-- 48 · Supprimer une conversation de sa messagerie
-- ════════════════════════════════════════════════════════════════════════════
-- Supprimer une conversation la retire de MA messagerie seulement : l'autre membre garde la sienne
-- (ses messages lui appartiennent aussi, et ils peuvent servir en cas de litige sur une vente).
-- On retient donc, pour chaque membre, la date jusqu'à laquelle il a effacé une conversation : les
-- messages plus anciens ne lui sont plus montrés. Un nouveau message la fait réapparaître, sans les anciens.
--
-- Aucun message n'est effacé de la base. Script rejouable sans risque.
-- À exécuter une fois dans Supabase → SQL Editor → Run.
-- ════════════════════════════════════════════════════════════════════════════

create table if not exists public.conversations_supprimees (
  user_id   uuid not null references public.profiles(id) on delete cascade,
  membre_id uuid not null references public.profiles(id) on delete cascade,
  jusqua    timestamptz not null default now(),
  primary key (user_id, membre_id)
);

alter table public.conversations_supprimees enable row level security;

-- Chacun ne voit que les siennes ; on n'écrit que par la fonction ci-dessous (date donnée par la base)
drop policy if exists conversations_supprimees_lire on public.conversations_supprimees;
create policy conversations_supprimees_lire on public.conversations_supprimees
  for select to authenticated using (user_id = auth.uid());
revoke all on public.conversations_supprimees from anon, authenticated;
grant select on public.conversations_supprimees to authenticated;

create or replace function public.supprimer_conversation(p_membre uuid)
returns timestamptz
language plpgsql security definer set search_path = public
as $$
declare
  quand timestamptz := now();
begin
  if auth.uid() is null then raise exception 'Non connecté'; end if;
  insert into public.conversations_supprimees (user_id, membre_id, jusqua)
    values (auth.uid(), p_membre, quand)
    on conflict (user_id, membre_id) do update set jusqua = excluded.jusqua;
  -- Les messages pas encore lus ne doivent plus compter dans la pastille
  update public.messages set seen = true
    where to_user_id = auth.uid() and from_user_id = p_membre and seen is not true and created_at <= quand;
  return quand;
end $$;
revoke all on function public.supprimer_conversation(uuid) from public, anon;
grant execute on function public.supprimer_conversation(uuid) to authenticated;

-- Vérification : doit afficher « conversations_supprimees | true | 1 | 1 »
select c.relname as table_creee, c.relrowsecurity as protegee,
       (select count(*) from pg_policies where tablename = 'conversations_supprimees') as regles,
       (select count(*) from pg_proc where proname = 'supprimer_conversation') as fonction
  from pg_class c where c.oid = 'public.conversations_supprimees'::regclass;
