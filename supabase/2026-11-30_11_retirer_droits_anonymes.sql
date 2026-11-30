-- Retirer tous les droits des visiteurs non connectés (rôle anon) — 30 novembre 2026
-- La vérification après le script 10 montrait encore les droits par défaut de Supabase
-- (SELECT, INSERT, UPDATE, DELETE, TRUNCATE…) pour anon sur 14 tables. Les règles RLS
-- filtraient déjà, mais le site ne fait aucune requête avant connexion : anon n'a besoin de rien.
-- On retire aussi aux membres connectés les droits que l'API n'utilise jamais
-- (TRUNCATE ignore les règles RLS, TRIGGER, REFERENCES).
-- À exécuter en une fois dans Supabase > SQL Editor.

begin;

-- Tables et vues existantes
revoke all on all tables in schema public from anon;
revoke all on all sequences in schema public from anon;
revoke truncate, trigger, references on all tables in schema public from authenticated;

-- Tables créées plus tard : plus de droits automatiques pour anon
alter default privileges for role postgres in schema public revoke all on tables from anon;
alter default privileges for role postgres in schema public revoke all on sequences from anon;
alter default privileges for role postgres in schema public revoke truncate, trigger, references on tables from authenticated;

commit;

-- Vérification : les deux listes doivent être VIDES
-- select table_name, privilege_type from information_schema.role_table_grants
-- where grantee = 'anon' and table_schema = 'public' order by 1;
-- select table_name, privilege_type from information_schema.role_table_grants
-- where grantee = 'authenticated' and table_schema = 'public'
--   and privilege_type in ('TRUNCATE','TRIGGER','REFERENCES') order by 1;
