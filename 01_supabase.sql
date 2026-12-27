-- REPLAY — instalação/atualização no mesmo projeto do ReLeitura.
-- Execute este script inteiro no SQL Editor. Ele não altera objetos sem
-- o prefixo replay_. A tabela antiga replay_libraries, se existir, é preservada.
begin;

create table if not exists public.replay_estado (
  user_id uuid primary key references auth.users(id) on delete cascade,
  dados jsonb not null default '{"titulos":[],"metas":[],"listas":[],"configuracoes":{},"extra":{}}'::jsonb,
  extra jsonb not null default '{}'::jsonb,
  version bigint not null default 1 check (version >= 1),
  updated_at timestamptz not null default now(),
  constraint replay_estado_dados_objeto check (jsonb_typeof(dados) = 'object')
);

create table if not exists public.replay_titulos (
  user_id uuid not null references auth.users(id) on delete cascade,
  titulo_id text not null,
  titulo text not null,
  tipo text,
  status text,
  generos text,
  extra jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (user_id,titulo_id)
);

create table if not exists public.replay_assistidos (
  user_id uuid not null references auth.users(id) on delete cascade,
  titulo_id text not null,
  inicio text,
  fim text,
  exibicoes integer not null default 0,
  extra jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (user_id,titulo_id)
);

create table if not exists public.replay_watchlist (
  user_id uuid not null references auth.users(id) on delete cascade,
  titulo_id text not null,
  extra jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (user_id,titulo_id)
);

create table if not exists public.replay_avaliacoes (
  user_id uuid not null references auth.users(id) on delete cascade,
  titulo_id text not null,
  nota numeric,
  resenha text,
  extra jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (user_id,titulo_id)
);

create table if not exists public.replay_exibicoes (
  user_id uuid not null references auth.users(id) on delete cascade,
  titulo_id text not null,
  evento_id text not null,
  tipo text,
  inicio text,
  fim text,
  local text,
  extra jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (user_id,titulo_id,evento_id)
);

create table if not exists public.replay_listas (
  user_id uuid not null references auth.users(id) on delete cascade,
  lista_id text not null,
  nome text,
  extra jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (user_id,lista_id)
);

create table if not exists public.replay_metas (
  user_id uuid not null references auth.users(id) on delete cascade,
  meta_id text not null,
  extra jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now(),
  primary key (user_id,meta_id)
);

create table if not exists public.replay_estatisticas (
  user_id uuid primary key references auth.users(id) on delete cascade,
  total_titulos integer not null default 0,
  total_exibicoes integer not null default 0,
  total_sono integer not null default 0,
  total_reassistidas integer not null default 0,
  extra jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

create table if not exists public.replay_configuracoes (
  user_id uuid primary key references auth.users(id) on delete cascade,
  extra jsonb not null default '{}'::jsonb,
  updated_at timestamptz not null default now()
);

create index if not exists replay_titulos_status_idx on public.replay_titulos(user_id,status);
create index if not exists replay_exibicoes_fim_idx on public.replay_exibicoes(user_id,fim);

-- RLS: cada tabela tem quatro policies exclusivas para o próprio usuário.
-- Não toca em tabelas, índices ou policies do ReLeitura.
do $replay_rls$
declare nome text;
begin
  foreach nome in array array[
    'replay_estado','replay_titulos','replay_assistidos','replay_watchlist',
    'replay_avaliacoes','replay_exibicoes','replay_listas','replay_metas',
    'replay_estatisticas','replay_configuracoes'
  ] loop
    execute format('alter table public.%I enable row level security', nome);
    execute format('revoke all on table public.%I from public, anon, authenticated', nome);
    execute format('grant select, insert, update, delete on table public.%I to authenticated', nome);
    execute format('drop policy if exists %I on public.%I', nome||'_select_own', nome);
    execute format('create policy %I on public.%I for select to authenticated using ((select auth.uid()) = user_id)', nome||'_select_own', nome);
    execute format('drop policy if exists %I on public.%I', nome||'_insert_own', nome);
    execute format('create policy %I on public.%I for insert to authenticated with check ((select auth.uid()) = user_id)', nome||'_insert_own', nome);
    execute format('drop policy if exists %I on public.%I', nome||'_update_own', nome);
    execute format('create policy %I on public.%I for update to authenticated using ((select auth.uid()) = user_id) with check ((select auth.uid()) = user_id)', nome||'_update_own', nome);
    execute format('drop policy if exists %I on public.%I', nome||'_delete_own', nome);
    execute format('create policy %I on public.%I for delete to authenticated using ((select auth.uid()) = user_id)', nome||'_delete_own', nome);
  end loop;
end;
$replay_rls$;

-- Função interna. Reconstrói as projeções relacionais de UM usuário.
-- Não é exposta a visitantes: apenas o proprietário do banco e a RPC
-- controlada abaixo podem chamá-la.
create or replace function public.replay_projetar_estado(p_user_id uuid, p_dados jsonb)
returns void
language plpgsql
security invoker
set search_path = ''
as $replay_project$
declare
  titulos jsonb := coalesce(p_dados->'titulos','[]'::jsonb);
  outros_listas jsonb := coalesce(p_dados->'listas','[]'::jsonb);
  metas jsonb := coalesce(p_dados->'metas','[]'::jsonb);
begin
  if p_user_id is null or jsonb_typeof(titulos) <> 'array'
     or jsonb_typeof(outros_listas) <> 'array' or jsonb_typeof(metas) <> 'array'
     or jsonb_typeof(coalesce(p_dados->'configuracoes','{}'::jsonb)) <> 'object'
  then raise exception 'Formato inválido do estado RePlay'; end if;
  if exists (
    select 1 from jsonb_array_elements(titulos) as t(item)
    where jsonb_typeof(item) <> 'object' or coalesce(item->>'id','') = ''
      or coalesce(item->>'title','') = ''
      or jsonb_typeof(coalesce(item->'events','[]'::jsonb)) <> 'array'
  ) then raise exception 'Títulos inválidos no estado RePlay'; end if;
  if exists (
    select 1 from jsonb_array_elements(titulos) as t(item)
    group by item->>'id' having count(*) > 1
  ) then raise exception 'Há títulos com identificadores duplicados'; end if;

  delete from public.replay_titulos where user_id=p_user_id;
  delete from public.replay_assistidos where user_id=p_user_id;
  delete from public.replay_watchlist where user_id=p_user_id;
  delete from public.replay_avaliacoes where user_id=p_user_id;
  delete from public.replay_exibicoes where user_id=p_user_id;
  delete from public.replay_listas where user_id=p_user_id;
  delete from public.replay_metas where user_id=p_user_id;
  delete from public.replay_estatisticas where user_id=p_user_id;
  delete from public.replay_configuracoes where user_id=p_user_id;

  insert into public.replay_titulos(user_id,titulo_id,titulo,tipo,status,generos,extra)
  select p_user_id,item->>'id',item->>'title',item->>'type',item->>'status',item->>'genre',item
  from jsonb_array_elements(titulos) t(item);

  insert into public.replay_exibicoes(user_id,titulo_id,evento_id,tipo,inicio,fim,local,extra)
  select p_user_id,t.item->>'id',
    coalesce(nullif(ev.item->>'id',''),md5((t.item->>'id')||':'||ev.ord::text)),
    ev.item->>'kind',ev.item->>'startDate',ev.item->>'date',ev.item->>'venue',ev.item
  from jsonb_array_elements(titulos) t(item)
  cross join lateral jsonb_array_elements(coalesce(t.item->'events','[]'::jsonb)) with ordinality ev(item,ord);

  insert into public.replay_assistidos(user_id,titulo_id,inicio,fim,exibicoes,extra)
  select p_user_id,t.item->>'id',t.item->>'startedAt',t.item->>'endedAt',
    (select count(*)::integer from public.replay_exibicoes e
     where e.user_id=p_user_id and e.titulo_id=t.item->>'id' and e.tipo='watch'),t.item
  from jsonb_array_elements(titulos) t(item)
  where t.item->>'status'='Concluído' or exists (
    select 1 from public.replay_exibicoes e where e.user_id=p_user_id
    and e.titulo_id=t.item->>'id' and e.tipo='watch'
  );

  insert into public.replay_watchlist(user_id,titulo_id,extra)
  select p_user_id,item->>'id',item from jsonb_array_elements(titulos) t(item)
  where item->>'status'='Quero assistir';

  insert into public.replay_avaliacoes(user_id,titulo_id,nota,resenha,extra)
  select p_user_id,item->>'id',
    case when jsonb_typeof(item->'rating')='number' then (item->>'rating')::numeric else null end,
    coalesce(item->>'notes',''),item
  from jsonb_array_elements(titulos) t(item)
  where (jsonb_typeof(item->'rating')='number' and item->>'rating'<>'0')
     or coalesce(item->>'notes','')<>'';

  insert into public.replay_listas(user_id,lista_id,nome,extra)
  select p_user_id,'sistema:'||l.id,l.nome,jsonb_build_object('titulos',
    coalesce((select jsonb_agg(t.item->>'id') from jsonb_array_elements(titulos) t(item)
      where case l.id
        when 'favoritos' then t.item->>'favorite'='true'
        when 'dormir' then t.item->>'sleep'='true'
        when 'cinema' then t.item->>'type'='Filme' and
          (t.item->>'cinemaSeen'='true' or exists(select 1 from public.replay_exibicoes e where e.user_id=p_user_id and e.titulo_id=t.item->>'id' and e.tipo='watch' and e.local='cinema'))
        when 'assistindo' then t.item->>'status'='Assistindo'
        when 'estante' then t.item->>'status'='Concluído'
        when 'quero_assistir' then t.item->>'status'='Quero assistir'
        when 'reassistidas' then t.item->>'activeRewatch'='true' or
          (select count(*) from public.replay_exibicoes e where e.user_id=p_user_id and e.titulo_id=t.item->>'id' and e.tipo='watch')>1
          or exists(select 1 from public.replay_exibicoes e where e.user_id=p_user_id and e.titulo_id=t.item->>'id' and e.tipo='watch' and e.extra->>'rewatch'='true')
        else false end),'[]'::jsonb))
  from (values ('favoritos','Favoritos'),('dormir','Para dormir'),('cinema','Cinema'),
    ('assistindo','Minha mesa'),('estante','Estante de fitas'),
    ('quero_assistir','Quero assistir'),('reassistidas','Reassistidas')) l(id,nome);

  insert into public.replay_listas(user_id,lista_id,nome,extra)
  select p_user_id,'personalizada:'||ord::text,coalesce(item->>'nome',item->>'title','Lista personalizada'),item
  from jsonb_array_elements(outros_listas) with ordinality t(item,ord);

  insert into public.replay_metas(user_id,meta_id,extra)
  select p_user_id,ord::text,item
  from jsonb_array_elements(metas) with ordinality t(item,ord);

  insert into public.replay_estatisticas(user_id,total_titulos,total_exibicoes,total_sono,total_reassistidas,extra)
  select p_user_id,jsonb_array_length(titulos),
    (select count(*)::integer from public.replay_exibicoes e where e.user_id=p_user_id and e.tipo='watch'),
    (select count(*)::integer from public.replay_exibicoes e where e.user_id=p_user_id and e.tipo='sleep'),
    (select coalesce(sum(greatest(a.n-1,0)+case when a.n>0 and a.primeiro_rewatch then 1 else 0 end),0)::integer
     from (select count(*)::integer n,
       coalesce((array_agg(e.item->>'rewatch' order by e.ord))[1]='true',false) primeiro_rewatch
       from jsonb_array_elements(titulos) t(item)
       cross join lateral jsonb_array_elements(coalesce(t.item->'events','[]'::jsonb)) with ordinality e(item,ord)
       where e.item->>'kind'='watch' group by t.item->>'id') a),
    jsonb_build_object('filmes',(select count(*) from jsonb_array_elements(titulos) t(item) where item->>'type'='Filme'),
       'series',(select count(*) from jsonb_array_elements(titulos) t(item) where item->>'type'='Série'),
       'animes',(select count(*) from jsonb_array_elements(titulos) t(item) where item->>'type'='Anime'),
       'concluidos',(select count(*) from jsonb_array_elements(titulos) t(item) where item->>'status'='Concluído'),
       'cinema',(select count(*) from public.replay_exibicoes e where e.user_id=p_user_id and e.tipo='watch' and e.local='cinema'));

  insert into public.replay_configuracoes(user_id,extra)
  values(p_user_id,coalesce(p_dados->'configuracoes','{}'::jsonb));
end;
$replay_project$;

revoke all on function public.replay_projetar_estado(uuid,jsonb) from public,anon,authenticated;

-- RPC atômica com controle de versão (evita sobrescrever alterações de outro PC/celular).
-- O ID nunca é aceito do navegador: vem exclusivamente de auth.uid().
create or replace function public.replay_salvar_estado(p_dados jsonb,p_version bigint,p_extra jsonb default '{}'::jsonb)
returns bigint
language plpgsql
security definer
set search_path = ''
as $replay_save$
declare uid uuid := auth.uid(); nova_version bigint;
begin
  if uid is null then raise exception 'Autenticação obrigatória' using errcode='42501'; end if;
  if p_dados is null or jsonb_typeof(p_dados)<>'object'
     or not (p_dados ? 'titulos') or p_version is null or p_version<0
     or p_extra is null or jsonb_typeof(p_extra)<>'object'
  then raise exception 'Estado RePlay inválido'; end if;
  if pg_column_size(p_dados)>10000000 then raise exception 'Backup acima do limite de 10 MB'; end if;
  if p_version=0 then
    insert into public.replay_estado(user_id,dados,extra,version,updated_at) values(uid,p_dados,p_extra,1,now())
    on conflict(user_id) do nothing returning version into nova_version;
  else
    update public.replay_estado set dados=p_dados,extra=p_extra,version=version+1,updated_at=now()
    where user_id=uid and version=p_version returning version into nova_version;
  end if;
  if nova_version is null then raise exception 'REPLAY_CONFLICT: dados atualizados em outro dispositivo' using errcode='40001'; end if;
  perform public.replay_projetar_estado(uid,p_dados);
  return nova_version;
end;
$replay_save$;

revoke all on function public.replay_salvar_estado(jsonb,bigint,jsonb) from public,anon,authenticated;
grant execute on function public.replay_salvar_estado(jsonb,bigint,jsonb) to authenticated;

-- Migração segura da versão antiga: apenas se a tabela replay_libraries existir.
-- Nenhuma linha antiga é alterada ou apagada. Estado novo existente tem prioridade.
do $replay_migration$
declare reg record;
begin
  if to_regclass('public.replay_libraries') is not null then
    for reg in execute
      'insert into public.replay_estado(user_id,dados,version,updated_at)
       select user_id,jsonb_build_object(''titulos'',data,''metas'',''[]''::jsonb,''listas'',''[]''::jsonb,''configuracoes'',''{}''::jsonb,''extra'',''{}''::jsonb),1,now()
       from public.replay_libraries where jsonb_typeof(data)=''array''
       on conflict(user_id) do nothing returning user_id,dados'
    loop
      perform public.replay_projetar_estado(reg.user_id,reg.dados);
    end loop;
  end if;
end;
$replay_migration$;

commit;
