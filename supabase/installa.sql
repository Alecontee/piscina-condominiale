-- INSTALLAZIONE COMPLETA dell'archivio della piscina.
-- 1) Sostituisci LA-TUA-EMAIL in fondo con l'email che userai per entrare come amministratore.
-- 2) Incolla tutto in Supabase > SQL Editor > New query e premi Run.

-- Piscina condominiale: archivio, regole di accesso e funzioni.
-- Si esegue una volta nel progetto Supabase (SQL Editor). Ripeterlo non fa danni.

-- ---------------------------------------------------------------------------
-- Persone invitate e ruoli
-- ---------------------------------------------------------------------------
create table if not exists public.utenti (
  email       text primary key check (email = lower(email)),
  nome        text not null default '',
  ruolo       text not null check (ruolo in ('condomino', 'operatore', 'admin')),
  famiglia_id text,
  creato      timestamptz not null default now()
);

-- Ruolo di chi sta usando il sito (null = non invitato)
create or replace function public.mio_ruolo() returns text
language sql stable security definer set search_path = public as $$
  select ruolo from public.utenti where email = lower(coalesce(auth.jwt() ->> 'email', ''))
$$;
create or replace function public.is_invitato() returns boolean language sql stable as $$ select public.mio_ruolo() is not null $$;
create or replace function public.is_staff()    returns boolean language sql stable as $$ select coalesce(public.mio_ruolo() in ('operatore', 'admin'), false) $$;
create or replace function public.is_admin()    returns boolean language sql stable as $$ select coalesce(public.mio_ruolo() = 'admin', false) $$;

-- ---------------------------------------------------------------------------
-- Dati del sito: ogni tabella contiene documenti JSON (id + dati)
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['impostazioni', 'pubblico', 'avvisi', 'letture', 'interventi', 'famiglie', 'accessi'] loop
    execute format('create table if not exists public.%I (
      id         text primary key,
      dati       jsonb not null default ''{}''::jsonb,
      aggiornato timestamptz not null default now()
    )', t);
    execute format('alter table public.%I enable row level security', t);
  end loop;
end $$;

create index if not exists letture_ts on public.letture ((dati ->> 'ts') desc);

create or replace function public.tocca_aggiornato() returns trigger language plpgsql as $$
begin new.aggiornato := now(); return new; end $$;
do $$
declare t text;
begin
  foreach t in array array['impostazioni', 'pubblico', 'avvisi', 'letture', 'interventi', 'famiglie', 'accessi'] loop
    execute format('drop trigger if exists aggiornato on public.%I', t);
    execute format('create trigger aggiornato before update on public.%I for each row execute function public.tocca_aggiornato()', t);
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Regole di accesso
--   condomini invitati: leggono Home (impostazioni, pubblico, avvisi, letture)
--   operatori: in più manutenzione, ingressi, bacheca; leggono le famiglie
--   amministratore: tutto, compresi famiglie, impostazioni e invitati
-- ---------------------------------------------------------------------------
alter table public.utenti enable row level security;

do $$
declare r record;
begin
  for r in select policyname, tablename from pg_policies where schemaname = 'public'
    and tablename in ('utenti', 'impostazioni', 'pubblico', 'avvisi', 'letture', 'interventi', 'famiglie', 'accessi') loop
    execute format('drop policy %I on public.%I', r.policyname, r.tablename);
  end loop;
end $$;

create policy "io e admin leggono" on public.utenti for select using (email = lower(coalesce(auth.jwt() ->> 'email', '')) or public.is_admin());
create policy "admin gestisce"     on public.utenti for all    using (public.is_admin()) with check (public.is_admin());

create policy "invitati leggono" on public.impostazioni for select using (public.is_invitato());
create policy "admin scrive"     on public.impostazioni for all    using (public.is_admin()) with check (public.is_admin());

create policy "invitati leggono" on public.pubblico for select using (public.is_invitato());
create policy "staff scrive"     on public.pubblico for all    using (public.is_staff()) with check (public.is_staff());

create policy "invitati leggono" on public.avvisi for select using (public.is_invitato());
create policy "staff scrive"     on public.avvisi for all    using (public.is_staff()) with check (public.is_staff());

create policy "invitati leggono" on public.letture for select using (public.is_invitato());
create policy "staff scrive"     on public.letture for all    using (public.is_staff()) with check (public.is_staff());

create policy "staff legge e scrive" on public.interventi for all using (public.is_staff()) with check (public.is_staff());
create policy "staff legge e scrive" on public.accessi    for all using (public.is_staff()) with check (public.is_staff());

create policy "staff legge"  on public.famiglie for select using (public.is_staff());
create policy "admin scrive" on public.famiglie for all    using (public.is_admin()) with check (public.is_admin());

-- La famiglia del condomino collegato (per mostrargli le sue tessere)
create or replace function public.mia_famiglia() returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', f.id) || f.dati
  from public.famiglie f join public.utenti u on u.famiglia_id = f.id
  where u.email = lower(coalesce(auth.jwt() ->> 'email', ''))
$$;

-- ---------------------------------------------------------------------------
-- Aggiornamenti in tempo reale
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['impostazioni', 'pubblico', 'avvisi', 'letture', 'interventi', 'famiglie', 'accessi', 'utenti'] loop
    begin
      execute format('alter publication supabase_realtime add table public.%I', t);
    exception when duplicate_object then null;
    end;
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- Immagine della Home (archivio file pubblico, solo l'amministratore carica)
-- ---------------------------------------------------------------------------
insert into storage.buckets (id, name, public) values ('immagini', 'immagini', true)
on conflict (id) do update set public = true;

drop policy if exists "admin carica immagini" on storage.objects;
drop policy if exists "admin modifica immagini" on storage.objects;
drop policy if exists "admin elimina immagini" on storage.objects;
create policy "admin carica immagini"   on storage.objects for insert with check (bucket_id = 'immagini' and public.is_admin());
create policy "admin modifica immagini" on storage.objects for update using (bucket_id = 'immagini' and public.is_admin());
create policy "admin elimina immagini"  on storage.objects for delete using (bucket_id = 'immagini' and public.is_admin());

-- ---------------------------------------------------------------------------
-- Permessi di base per il sito (le regole sopra decidono poi chi vede cosa)
-- ---------------------------------------------------------------------------
grant usage on schema public to anon, authenticated;
grant select, insert, update, delete on all tables in schema public to authenticated;
grant execute on all functions in schema public to anon, authenticated;

-- Dati portati dal sito precedente: impostazioni, orari della Bacheca e regolamento.
-- Si esegue una volta, dopo schema.sql.
insert into public.impostazioni (id, dati) values ('piscina', '{"capienza": 50, "ccMax": 0.4, "clMax": 1.5, "clMin": 0.5, "etaAccomp": 14, "immagine": {"id": null, "url": "img/piscina.jpg", "pos": "center"}, "maxOspiti": 1, "nome": "Piscina condominiale", "oreMax": 12, "phMax": 7.8, "phMin": 7.2, "taMax": 31, "taMin": 27}'::jsonb)
  on conflict (id) do update set dati = excluded.dati;
insert into public.pubblico (id, dati) values
  ('bacheca', '{"aggiornato": "2026-11-22T20:18:29.078Z", "fer": {"a": "20:00", "da": "11:00"}, "festivi": true, "motivo": "", "riposo": "", "s1": "2027-06-07", "s2": "2027-09-05", "stato": "aperta", "we": {"a": "20:00", "da": "10:00"}}'::jsonb),
  ('regolamento', '{"aggiornato": "2026-11-22T19:39:00.975Z", "testo": "Doccia obbligatoria prima di entrare in vasca.\nCuffia obbligatoria in acqua.\nVietato portare oggetti di vetro e consumare cibo a bordo vasca.\nVietato correre sul bordo e tuffarsi.\nI minori di 14 anni entrano solo accompagnati da un adulto.\nOgni famiglia può portare al massimo 1 ospite al giorno, da registrare all''ingresso.\nRispettare gli orari di apertura e le indicazioni degli operatori."}'::jsonb)
  on conflict (id) do update set dati = excluded.dati;

-- ===========================================================================
-- Turni, mansioni e acquisti (supabase/turni-riservata.sql)
-- ===========================================================================
-- Piscina condominiale: turni e mansioni dei bagnini, acquisti riservati agli amministratori.
-- BOZZA DA RIVEDERE: non è ancora stata eseguita su Supabase.
-- Quando il sito userà le nuove sezioni, si esegue una volta nel SQL Editor del progetto,
-- dopo schema.sql. Ripeterla non fa danni.
--
-- Cosa protegge davvero i dati: queste regole (RLS), non la grafica.
-- Nascondere un pulsante o una sezione nel sito non basta: chi ha la chiave pubblica
-- potrebbe chiedere i dati direttamente al database. Con le regole qui sotto il database
-- risponde solo a chi ha il ruolo giusto.
--
--   turni     operatori e amministratori leggono, solo gli amministratori scrivono
--   mansioni  operatori e amministratori leggono, solo gli amministratori scrivono
--   acquisti  solo amministratori (lettura e scrittura)
--
-- La tabella "interventi" (manutenzione straordinaria) è già in schema.sql, con operatori
-- e amministratori che leggono e scrivono: il sito la usa nella sezione Manutenzione straordinaria.

-- ---------------------------------------------------------------------------
-- Tabelle, stesso formato delle altre (id + dati JSON)
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['turni', 'mansioni', 'acquisti'] loop
    execute format('create table if not exists public.%I (
      id         text primary key,
      dati       jsonb not null default ''{}''::jsonb,
      aggiornato timestamptz not null default now()
    )', t);
    execute format('alter table public.%I enable row level security', t);
    execute format('drop trigger if exists aggiornato on public.%I', t);
    execute format('create trigger aggiornato before update on public.%I for each row execute function public.tocca_aggiornato()', t);
  end loop;
end $$;

create index if not exists turni_data on public.turni ((dati ->> 'data'));

-- ---------------------------------------------------------------------------
-- Regole di accesso
-- ---------------------------------------------------------------------------
do $$
declare p record;
begin
  for p in select policyname, tablename from pg_policies
    where schemaname = 'public' and tablename in ('turni', 'mansioni', 'acquisti') loop
    execute format('drop policy %I on public.%I', p.policyname, p.tablename);
  end loop;
end $$;

create policy "staff legge"  on public.turni for select using (public.is_staff());
create policy "admin scrive" on public.turni for all    using (public.is_admin()) with check (public.is_admin());

create policy "staff legge"  on public.mansioni for select using (public.is_staff());
create policy "admin scrive" on public.mansioni for all    using (public.is_admin()) with check (public.is_admin());

create policy "solo admin" on public.acquisti for all using (public.is_admin()) with check (public.is_admin());

grant select, insert, update, delete on public.turni, public.mansioni, public.acquisti to authenticated;
revoke all on public.turni, public.mansioni, public.acquisti from anon;

-- ---------------------------------------------------------------------------
-- Aggiornamenti in tempo reale (rispettano le stesse regole)
-- ---------------------------------------------------------------------------
do $$
declare t text;
begin
  foreach t in array array['turni', 'mansioni', 'acquisti'] loop
    begin
      execute format('alter publication supabase_realtime add table public.%I', t);
    exception when duplicate_object then null;
    end;
  end loop;
end $$;

-- ---------------------------------------------------------------------------
-- FACOLTATIVO, da decidere: bacheca degli operatori
-- Oggi gli operatori possono cambiare tutta la tabella "pubblico" (orari, regolamento,
-- informazioni). Nell'anteprima orari, regolamento e informazioni li cambiano solo gli
-- amministratori. Per farlo rispettare anche dal database, togliere i commenti qui sotto.
-- Gli operatori conservano "bacheca" (serve all'SOS guasti per chiudere la piscina)
-- e "presenze" (il contatore degli ingressi): su quella riga potrebbero ancora
-- cambiare gli orari passando dal database, a meno di separare lo stato aperta/chiusa
-- in una riga a parte.
-- ---------------------------------------------------------------------------
-- drop policy if exists "staff scrive" on public.pubblico;
-- create policy "admin scrive" on public.pubblico for all
--   using (public.is_admin()) with check (public.is_admin());
-- create policy "operatori: stato e presenze" on public.pubblico for all
--   using (public.is_staff() and id in ('bacheca', 'presenze'))
--   with check (public.is_staff() and id in ('bacheca', 'presenze'));

-- ===========================================================================
-- Più piscine (supabase/multi-piscina.sql)
-- ===========================================================================
-- Piscina condominiale: gestione di più piscine.
-- Si esegue una volta nel SQL Editor del progetto, dopo schema.sql e turni-riservata.sql.
-- Ripeterla non fa danni.
--
-- Cosa fa:
--   1. crea la tabella "piscine" e la tabella "utenti_piscine" (chi è assegnato a quale piscina);
--   2. crea la «piscina 1» con il nome di oggi e il meteo su Milano;
--   3. aggiunge la colonna piscina_id a tutte le tabelle dei dati e la riempie con «piscina 1»:
--      nessun dato viene cancellato o modificato, ogni riga viene solo assegnata alla piscina 1;
--   4. la chiave di ogni tabella diventa (piscina_id, id): due piscine possono avere
--      ognuna il proprio documento "impostazioni/piscina", "pubblico/bacheca", ecc.;
--   5. assegna alla piscina 1 tutte le persone invitate che non sono amministratori;
--   6. riscrive le regole di accesso (RLS) tenendo conto della piscina.
--
-- Regole di accesso dopo la migrazione:
--   amministratore  tutte le piscine, tutto (come oggi)
--   operatore       solo le piscine a cui è assegnato, con gli stessi permessi di oggi
--   condomino       solo la propria piscina, in lettura come oggi
-- Una piscina con dati dentro non si può cancellare dal database (on delete restrict):
-- dal sito si può solo archiviare.

begin;

-- ---------------------------------------------------------------------------
-- 1. Piscine e assegnazioni
-- ---------------------------------------------------------------------------
create table if not exists public.piscine (
  id      text primary key,
  nome    text not null,
  dati    jsonb not null default '{}'::jsonb,   -- indirizzo, luogo, lat, lon
  attiva  boolean not null default true,
  creato  timestamptz not null default now()
);
alter table public.piscine enable row level security;

create table if not exists public.utenti_piscine (
  email      text not null references public.utenti(email) on delete cascade on update cascade,
  piscina_id text not null references public.piscine(id) on delete cascade,
  creato     timestamptz not null default now(),
  primary key (email, piscina_id)
);
create index if not exists utenti_piscine_piscina on public.utenti_piscine (piscina_id);
alter table public.utenti_piscine enable row level security;

-- ---------------------------------------------------------------------------
-- 2. La piscina di oggi diventa la «piscina 1»
-- ---------------------------------------------------------------------------
insert into public.piscine (id, nome, dati)
select 'piscina-1',
       coalesce(nullif((select dati ->> 'nome' from public.impostazioni where id = 'piscina' limit 1), ''), 'Piscina condominiale'),
       '{"indirizzo": "", "luogo": "Milano", "lat": 45.4642, "lon": 9.19}'::jsonb
on conflict (id) do nothing;

-- ---------------------------------------------------------------------------
-- 3-4. piscina_id su tutte le tabelle dei dati, chiave (piscina_id, id)
-- ---------------------------------------------------------------------------
do $$
declare t text; pk_cols int;
begin
  foreach t in array array['impostazioni', 'pubblico', 'avvisi', 'letture', 'interventi', 'famiglie', 'accessi', 'turni', 'mansioni', 'acquisti'] loop
    execute format('alter table public.%I add column if not exists piscina_id text', t);
    execute format('update public.%I set piscina_id = ''piscina-1'' where piscina_id is null', t);
    execute format('alter table public.%I alter column piscina_id set not null', t);
    if not exists (select 1 from pg_constraint where conname = t || '_piscina_fk' and conrelid = format('public.%I', t)::regclass) then
      execute format('alter table public.%I add constraint %I foreign key (piscina_id) references public.piscine(id) on delete restrict', t, t || '_piscina_fk');
    end if;
    select coalesce(array_length(conkey, 1), 0) into pk_cols from pg_constraint
      where contype = 'p' and conrelid = format('public.%I', t)::regclass;
    if coalesce(pk_cols, 0) <> 2 then
      execute format('alter table public.%I drop constraint if exists %I', t, t || '_pkey');
      execute format('alter table public.%I add constraint %I primary key (piscina_id, id)', t, t || '_pkey');
    end if;
  end loop;
end $$;

drop index if exists public.letture_ts;
create index if not exists letture_piscina_ts on public.letture (piscina_id, (dati ->> 'ts') desc);
drop index if exists public.turni_data;
create index if not exists turni_piscina_data on public.turni (piscina_id, (dati ->> 'data'));

-- ---------------------------------------------------------------------------
-- 5. Le persone già invitate (non amministratori) restano nella piscina 1
-- ---------------------------------------------------------------------------
insert into public.utenti_piscine (email, piscina_id)
select email, 'piscina-1' from public.utenti where ruolo <> 'admin'
on conflict do nothing;

-- ---------------------------------------------------------------------------
-- 6. Funzioni per le regole di accesso
-- ---------------------------------------------------------------------------
-- La persona collegata vede questa piscina? (amministratori: tutte)
create or replace function public.vede_piscina(p text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_admin() or exists (
    select 1 from public.utenti_piscine up join public.utenti u on u.email = up.email
    where up.email = lower(coalesce(auth.jwt() ->> 'email', '')) and up.piscina_id = p)
$$;
-- La persona collegata lavora in questa piscina? (operatore assegnato o amministratore)
create or replace function public.staff_piscina(p text) returns boolean
language sql stable security definer set search_path = public as $$
  select public.is_admin() or (public.mio_ruolo() = 'operatore' and public.vede_piscina(p))
$$;

-- La famiglia del condomino collegato, nella piscina indicata (o nella sua, se una sola)
drop function if exists public.mia_famiglia();
create or replace function public.mia_famiglia(p text default null) returns jsonb
language sql stable security definer set search_path = public as $$
  select jsonb_build_object('id', f.id) || f.dati
  from public.famiglie f
  join public.utenti u on u.famiglia_id = f.id
  join public.utenti_piscine up on up.email = u.email and up.piscina_id = f.piscina_id
  where u.email = lower(coalesce(auth.jwt() ->> 'email', ''))
    and (p is null or f.piscina_id = p)
  order by f.piscina_id
  limit 1
$$;

-- Riepilogo per la home «Scegli la piscina»: una riga per ogni piscina che la persona vede.
-- Gira con i permessi di chi la chiama (security invoker): le regole di accesso valgono anche qui.
create or replace function public.riepilogo_piscine() returns table (
  id text, nome text, dati jsonb, attiva boolean,
  cfg jsonb, bacheca jsonb, presenze jsonb, lettura jsonb, guasti jsonb, interventi jsonb
)
language sql stable security invoker set search_path = public as $$
  select p.id, p.nome, p.dati, p.attiva,
    (select i.dati from public.impostazioni i where i.piscina_id = p.id and i.id = 'piscina'),
    (select x.dati from public.pubblico x where x.piscina_id = p.id and x.id = 'bacheca'),
    (select x.dati from public.pubblico x where x.piscina_id = p.id and x.id = 'presenze'),
    (select l.dati from public.letture l where l.piscina_id = p.id order by l.dati ->> 'ts' desc nulls last limit 1),
    coalesce((select jsonb_agg(a.dati || jsonb_build_object('id', a.id)) from public.avvisi a
      where a.piscina_id = p.id and a.dati ->> 'tipo' = 'guasto' and coalesce(a.dati ->> 'stato', '') <> 'risolto'), '[]'::jsonb),
    coalesce((select jsonb_agg(n.dati || jsonb_build_object('id', n.id)) from public.interventi n
      where n.piscina_id = p.id and coalesce(n.dati ->> 'stato', '') <> 'completato'), '[]'::jsonb)
  from public.piscine p
  order by p.creato, p.nome
$$;

-- ---------------------------------------------------------------------------
-- Regole di accesso (sostituiscono quelle di schema.sql e turni-riservata.sql)
-- ---------------------------------------------------------------------------
do $$
declare r record;
begin
  for r in select policyname, tablename from pg_policies where schemaname = 'public'
    and tablename in ('piscine', 'utenti_piscine', 'impostazioni', 'pubblico', 'avvisi', 'letture', 'interventi', 'famiglie', 'accessi', 'turni', 'mansioni', 'acquisti') loop
    execute format('drop policy %I on public.%I', r.policyname, r.tablename);
  end loop;
end $$;

create policy "chi la vede legge" on public.piscine for select using (public.vede_piscina(id));
create policy "admin gestisce"    on public.piscine for all    using (public.is_admin()) with check (public.is_admin());

create policy "io e admin leggono" on public.utenti_piscine for select using (email = lower(coalesce(auth.jwt() ->> 'email', '')) or public.is_admin());
create policy "admin gestisce"     on public.utenti_piscine for all    using (public.is_admin()) with check (public.is_admin());

create policy "invitati leggono" on public.impostazioni for select using (public.vede_piscina(piscina_id));
create policy "admin scrive"     on public.impostazioni for all    using (public.is_admin()) with check (public.is_admin());

create policy "invitati leggono" on public.pubblico for select using (public.vede_piscina(piscina_id));
create policy "staff scrive"     on public.pubblico for all    using (public.staff_piscina(piscina_id)) with check (public.staff_piscina(piscina_id));

create policy "invitati leggono" on public.avvisi for select using (public.vede_piscina(piscina_id));
create policy "staff scrive"     on public.avvisi for all    using (public.staff_piscina(piscina_id)) with check (public.staff_piscina(piscina_id));

create policy "invitati leggono" on public.letture for select using (public.vede_piscina(piscina_id));
create policy "staff scrive"     on public.letture for all    using (public.staff_piscina(piscina_id)) with check (public.staff_piscina(piscina_id));

create policy "staff legge e scrive" on public.interventi for all using (public.staff_piscina(piscina_id)) with check (public.staff_piscina(piscina_id));
create policy "staff legge e scrive" on public.accessi    for all using (public.staff_piscina(piscina_id)) with check (public.staff_piscina(piscina_id));

create policy "staff legge"  on public.famiglie for select using (public.staff_piscina(piscina_id));
create policy "admin scrive" on public.famiglie for all    using (public.is_admin()) with check (public.is_admin());

create policy "staff legge"  on public.turni for select using (public.staff_piscina(piscina_id));
create policy "admin scrive" on public.turni for all    using (public.is_admin()) with check (public.is_admin());

create policy "staff legge"  on public.mansioni for select using (public.staff_piscina(piscina_id));
create policy "admin scrive" on public.mansioni for all    using (public.is_admin()) with check (public.is_admin());

create policy "solo admin" on public.acquisti for all using (public.is_admin()) with check (public.is_admin());

-- ---------------------------------------------------------------------------
-- Permessi e aggiornamenti in tempo reale
-- ---------------------------------------------------------------------------
grant select, insert, update, delete on public.piscine, public.utenti_piscine to authenticated;
revoke all on public.piscine, public.utenti_piscine from anon;
grant execute on function public.vede_piscina(text), public.staff_piscina(text), public.mia_famiglia(text), public.riepilogo_piscine() to authenticated;

do $$
declare t text;
begin
  foreach t in array array['piscine', 'utenti_piscine'] loop
    begin
      execute format('alter publication supabase_realtime add table public.%I', t);
    exception when duplicate_object then null;
    end;
  end loop;
end $$;

commit;

-- Primo amministratore (le altre persone le aggiungi poi dal sito, in Impostazioni)
insert into public.utenti (email, nome, ruolo) values (lower('LA-TUA-EMAIL'), 'Amministratore', 'admin')
  on conflict (email) do update set ruolo = 'admin';
