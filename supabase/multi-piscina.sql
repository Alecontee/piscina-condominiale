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
