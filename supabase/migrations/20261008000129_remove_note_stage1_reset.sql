-- Acompanhamento: (1) Retirar aceita uma observação opcional com o motivo; (2) supervisor e admin resetam o
-- Estágio 1 aberto do ativo. Rode depois de 20261008000128_quarantine_release.sql. Pode rodar de novo.
--
--   * lab_remove(p_serials, p_force, p_note): igual à migration 126; o motivo (se vier) fica no histórico ('motivo').
--   * stage1_open(p_serial): o checklist do Estágio 1 (desmontagem ou avaliação) ainda não concluído do ativo.
--   * stage1_reset(p_serial, p_note): apaga esse checklist (marcações, cronômetro e dono). O ativo fica livre: qualquer
--     pessoa bipa e começa do zero, no Estágio 1 ou direto na manutenção. Etapas concluídas ficam. O reset fica no
--     histórico do Dia Laboratório e no log do reparo (repair_events).

drop function if exists public.lab_remove(text[], boolean);

create or replace function public.lab_remove(p_serials text[], p_force boolean default false, p_note text default null)
returns table (serial text, ok boolean, reason text, previous text)
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_serial text;
  b public.lab_balloons;
  v_before text;
  v_status text;
  v_drop boolean;
  v_checklist uuid;
begin
  if not (select public.has_any_role(array['admin', 'supervisor']::public.user_role[])) then
    raise exception 'sem permissão' using errcode = '42501';
  end if;
  if coalesce(array_length(p_serials, 1), 0) = 0 then
    raise exception 'dados incompletos' using errcode = '22023';
  end if;

  for v_serial in
    select min(btrim(s)) from unnest(p_serials) s where btrim(coalesce(s, '')) <> '' group by lower(btrim(s))
  loop
    select * into b from public.lab_balloons x
     where x.serial_key = lower(v_serial) and x.status in ('pendente', 'aberto')
     for update;
    if not found then
      serial := v_serial; ok := false; reason := 'sem_balao'; previous := null;
      return next;
      continue;
    end if;
    v_checklist := (select st.id from public.repair_stages st where st.id = b.stage_id and st.status = 'em_andamento');
    if v_checklist is not null and not coalesce(p_force, false) then
      serial := v_serial; ok := false; reason := 'checklist_aberto'; previous := public.lab_name(b.technician_id);
      return next;
      continue;
    end if;

    perform 1 from public.lab_assets a where a.id = b.asset_id for update;
    -- Onde o ativo estava antes da entrega (gravado no movimento que criou o balão).
    select e.detail ->> 'status_anterior' into v_before
      from public.lab_events e
     where e.balloon_id = b.id and e.kind in ('entrega', 'direcionamento_vidro', 'redistribuicao')
     order by e.created_at, e.seq limit 1;

    v_drop := b.source = 'entrega'
      and coalesce(v_before, 'aguardando_manutencao') = 'aguardando_manutencao'
      and not exists (select 1 from public.lab_balloons o where o.asset_id = b.asset_id and o.id <> b.id)
      and not exists (select 1 from public.lab_events e where e.asset_id = b.asset_id and e.kind = 'reentrada');

    perform public.lab_log(case when v_drop then null else b.asset_id end, null, b.serial, 'retirado', b.technician_id, null,
      jsonb_build_object('por', 'supervisor', 'status', b.status, 'origem', b.source,
                         'passagem', case when v_drop then 'apagada' else 'mantida' end, 'checklist', v_checklist)
        || case when nullif(btrim(p_note), '') is null then '{}'::jsonb else jsonb_build_object('motivo', btrim(p_note)) end);
    delete from public.lab_balloons where id = b.id;

    if v_drop then
      -- O histórico fica pelo serial; a passagem some (sai de "Entraram").
      update public.lab_events set asset_id = null where asset_id = b.asset_id;
      delete from public.lab_assets where id = b.asset_id;
    else
      v_status := case b.source
        when 'vidro' then 'vidro'
        when 'redistribuicao' then 'reprovado_aguardando'
        else 'aguardando_manutencao' end;
      update public.lab_assets
         set status = v_status, technician_id = null, last_move_at = now()
       where id = b.asset_id;
    end if;

    serial := v_serial; ok := true; reason := null; previous := public.lab_name(b.technician_id);
    return next;
  end loop;
end;
$$;

revoke all on function public.lab_remove(text[], boolean, text) from public, anon;
grant execute on function public.lab_remove(text[], boolean, text) to authenticated;

create or replace function public.stage1_open(p_serial text)
returns table (stage_id uuid, stage text, status text, os_number text, technician text, started_at timestamptz)
language sql
stable
security definer
set search_path = ''
as $$
  select st.id, st.stage, st.status, so.os_number,
         coalesce(nullif(btrim(p.name), ''), p.email), st.started_at
    from public.repair_stages st
    join public.service_orders so on so.id = st.os_id
    left join public.profiles p on p.id = st.technician_id
   where (select public.has_any_role(array['admin', 'supervisor']::public.user_role[]))
     and st.serial_key = lower(btrim(coalesce(p_serial, '')))
     and st.stage in ('desmontagem', 'avaliacao')
     and st.status <> 'concluida'
   order by st.started_at desc;
$$;

revoke all on function public.stage1_open(text) from public, anon;
grant execute on function public.stage1_open(text) to authenticated;

create or replace function public.stage1_reset(p_serial text, p_note text default null)
returns integer
language plpgsql
security definer
set search_path = ''
as $$
declare
  v_key text := lower(btrim(coalesce(p_serial, '')));
  v_note text := nullif(btrim(coalesce(p_note, '')), '');
  st record;
  v_count integer := 0;
begin
  if not (select public.has_any_role(array['admin', 'supervisor']::public.user_role[])) then
    raise exception 'sem permissão' using errcode = '42501';
  end if;
  if v_key = '' then
    raise exception 'dados incompletos' using errcode = '22023';
  end if;

  for st in
    select s.id, s.os_id, s.serial, s.stage, s.status, s.technician_id, so.os_number
      from public.repair_stages s
      join public.service_orders so on so.id = s.os_id
     where s.serial_key = v_key and s.stage in ('desmontagem', 'avaliacao') and s.status <> 'concluida'
     for update of s
  loop
    insert into public.repair_events (os_id, stage_id, action, detail)
    values (st.os_id, st.id, 'estagio1_resetado',
            jsonb_build_object('etapa', st.stage, 'status', st.status, 'tecnico', st.technician_id)
              || case when v_note is null then '{}'::jsonb else jsonb_build_object('motivo', v_note) end);
    perform public.lab_log(
      (select a.id from public.lab_assets a where a.serial_key = v_key and a.exited_at is null limit 1),
      null, st.serial, 'estagio1_resetado', st.technician_id, null,
      jsonb_build_object('etapa', st.stage, 'os', st.os_number)
        || case when v_note is null then '{}'::jsonb else jsonb_build_object('motivo', v_note) end);
    delete from public.repair_stages where id = st.id;
    v_count := v_count + 1;
  end loop;

  return v_count;
end;
$$;

revoke all on function public.stage1_reset(text, text) from public, anon;
grant execute on function public.stage1_reset(text, text) to authenticated;
